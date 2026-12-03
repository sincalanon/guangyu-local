import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoyu/data/services/local_server_client.dart';
import 'package:xiaoyu/data/services/local_server_protocol.dart';
import 'package:xiaoyu/data/services/openai_chat.dart';
import 'package:xiaoyu/domain/conversation_ports.dart';
import 'package:xiaoyu/domain/model_source.dart';
import 'package:xiaoyu/domain/models.dart';

import '../../support/offline.dart';

class FakeSocket implements LocalSocket {
  final incoming = StreamController<dynamic>();
  final sent = <Object>[];
  bool closed = false;
  void Function(Map<String, dynamic> json)? onJson;
  @override
  Stream<dynamic> get messages => incoming.stream;
  @override
  void add(Object data) {
    sent.add(data);
    if (data is String) onJson?.call(jsonDecode(data) as Map<String, dynamic>);
  }

  @override
  Future<void> close() async {
    closed = true;
    await incoming.close();
  }

  List<Map<String, dynamic>> get json => [
    for (final s in sent)
      if (s is String) jsonDecode(s) as Map<String, dynamic>,
  ];
}

const character = Character(
  id: 'c1',
  name: '小遇',
  persona: 'p',
  voice: 'Serena',
);

void main() {
  test('binary frames round-trip with the Python wire format', () {
    final packed = packLocalFrame(
      LocalFrameKind.audioClip,
      Uint8List.fromList([1, 2, 3]),
      {'id': 'a', 'format': 'wav'},
    );
    // kind byte + big-endian header length, as struct.pack(">BI") in Python.
    expect(packed[0], 2);
    final header = utf8.encode(jsonEncode({'id': 'a', 'format': 'wav'}));
    expect(packed.sublist(1, 5), [0, 0, 0, header.length]);
    final frame = unpackLocalFrame(packed);
    expect(frame.kind, LocalFrameKind.audioClip);
    expect(frame.header, {'id': 'a', 'format': 'wav'});
    expect(frame.payload, [1, 2, 3]);
    final mic = unpackLocalFrame(
      packLocalFrame(LocalFrameKind.micPcm, Uint8List(2)),
    );
    expect(mic.header, isEmpty);
    expect(() => unpackLocalFrame(Uint8List(3)), throwsFormatException);
  });

  test('normalizes LAN server addresses', () {
    expect(
      normalizeServerUrl('192.168.1.10:8765').toString(),
      'http://192.168.1.10:8765',
    );
    expect(
      normalizeServerUrl(' http://pc.local:8765/ ').toString(),
      'http://pc.local:8765',
    );
    expect(normalizeServerUrl(''), isNull);
    expect(normalizeServerUrl('ftp://x'), isNull);
  });

  group('LocalServerBackend', () {
    late FakeSocket socket;
    late Uri connected;
    late LocalServerBackend backend;

    setUp(() {
      socket = FakeSocket();
      backend = LocalServerBackend(
        const ModelSourceSettings(
          source: ModelSource.localServer,
          localServerUrl: '192.168.1.10:8765',
          localToken: 't0k',
          localBackend: LocalLlmBackend.llamacpp,
        ),
        connect: (uri) async {
          connected = uri;
          return socket;
        },
      );
      socket.onJson = (json) {
        if (json['type'] == 'hello') {
          socket.incoming.add(
            jsonEncode({
              'type': 'ready',
              'avatar': 'musetalk',
              'fps': 20,
              'llm': {'backend': 'llamacpp', 'ready': true},
            }),
          );
        }
      };
    });

    test('hello selects the llama.cpp backend and reports video', () async {
      final ready = await backend.open(
        character,
        photo: Uint8List.fromList([7]),
      );
      expect(
        connected.toString(),
        'ws://192.168.1.10:8765/ws/session?token=t0k',
      );
      final hello = socket.json.first;
      expect(hello['type'], 'hello');
      expect(hello['llm_backend'], 'llamacpp');
      expect(hello['image_b64'], base64Encode([7]));
      expect(ready.video, isTrue);
      expect(ready.fps, 20);
      await backend.close();
      expect(socket.closed, isTrue);
    });

    test(
      'chat deltas, TTS clips and avatar frames are demultiplexed',
      () async {
        await backend.open(character);
        final reply = backend.chat.reply(const [
          ChatTurn('user', '你好'),
        ], requestId: 'r1').join();
        socket.incoming
          ..add(jsonEncode({'type': 'llm_delta', 'id': 'r1', 'delta': '你'}))
          ..add(jsonEncode({'type': 'llm_delta', 'id': 'r1', 'delta': '好'}))
          ..add(jsonEncode({'type': 'llm_done', 'id': 'r1'}));
        expect(await reply, '你好');

        final frames = <AvatarFrame>[];
        final sub = backend.avatar.frames.listen(frames.add);
        final clip = backend.synthesizer.synthesize(
          'r1-0',
          '你好。',
          voice: 'Serena',
        );
        socket.incoming
          ..add(
            packLocalFrame(LocalFrameKind.audioClip, Uint8List(10), {
              'id': 'r1-0',
              'format': 'wav',
              'duration': 0.5,
              'frames_pending': true,
              'fps': 20,
            }),
          )
          ..add(
            packLocalFrame(LocalFrameKind.videoFrame, Uint8List(3), {
              'id': 'r1-0',
              'index': 0,
            }),
          );
        final result = await clip;
        expect(result!.duration, const Duration(milliseconds: 500));
        expect(result.framesPending, isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(frames.single.clipId, 'r1-0');
        final tts = socket.json.firstWhere((j) => j['type'] == 'tts');
        expect(tts['avatar'], isTrue);
        expect(tts['voice'], 'Serena');

        backend.recognizer.addAudio(Uint8List(4));
        final mic = unpackLocalFrame(socket.sent.last as Uint8List);
        expect(mic.kind, LocalFrameKind.micPcm);
        await sub.cancel();
        await backend.close();
      },
    );

    test('server errors fail the matching chat request', () async {
      await backend.open(character);
      final reply = backend.chat.reply(const [
        ChatTurn('user', 'x'),
      ], requestId: 'r2').join();
      socket.incoming.add(
        jsonEncode({'type': 'error', 'id': 'r2', 'code': 'llmFailed'}),
      );
      await expectLater(reply, throwsA(isA<AppFailure>()));
      await backend.close();
    });

    test('socket loss is reported once as localServerLost', () async {
      await backend.open(character);
      final failures = <String>[];
      final sub = backend.failures.listen(failures.add);
      await socket.incoming.close();
      await Future<void>.delayed(Duration.zero);
      expect(failures, ['localServerLost']);
      await sub.cancel();
      await backend.close();
    });

    test('LLM not ready rejects the call before it connects', () async {
      socket.onJson = (json) {
        if (json['type'] == 'hello') {
          socket.incoming.add(
            jsonEncode({
              'type': 'ready',
              'avatar': 'static',
              'llm': {'ready': false, 'detail': 'loading'},
            }),
          );
        }
      };
      await expectLater(
        backend.open(character),
        throwsA(
          isA<AppFailure>().having(
            (e) => e.code,
            'code',
            'localLlmUnavailable',
          ),
        ),
      );
      await backend.close();
    });
  });

  test('health check parses the 测试连接 response', () async {
    final dio = Dio()
      ..httpClientAdapter = MemoryAdapter((options) {
        expect(options.uri.path, '/health');
        expect(options.uri.queryParameters['backend'], 'ollama');
        return jsonBody({
          'ok': true,
          'llm': {'backend': 'ollama', 'model': 'qwen2.5:7b', 'ready': true},
          'asr': {'backend': 'faster_whisper', 'ready': true},
          'tts': {'backend': 'cosyvoice', 'ready': true},
          'avatar': {'backend': 'static', 'video': false},
        });
      });
    final health = await LocalServerApi(client: dio).check(
      const ModelSourceSettings(
        source: ModelSource.localServer,
        localServerUrl: '10.0.0.2:8765',
        localBackend: LocalLlmBackend.ollama,
      ),
    );
    expect(health.ok, isTrue);
    expect(health.llmModel, 'qwen2.5:7b');
    expect(health.asr, 'faster_whisper');
    expect(health.video, isFalse);
  });

  test(
    'OpenAI-compatible chat streams SSE deltas with the bearer key',
    () async {
      late RequestOptions seen;
      final dio = Dio()
        ..httpClientAdapter = MemoryAdapter((options) {
          seen = options;
          final sse = [
            'data: {"choices":[{"delta":{"content":"你"}}]}',
            'data: {"choices":[{"delta":{"content":"好"}}]}',
            'data: [DONE]',
          ].join('\n\n');
          return ResponseBody.fromString(sse, 200);
        });
      final model = OpenAiChatModel(
        const ModelSourceSettings(
          source: ModelSource.openAiCompatible,
          openAiBaseUrl: 'http://127.0.0.1:1234/v1',
          openAiModel: 'qwen2.5-7b-instruct',
          openAiKey: 'sk-test',
        ),
        client: dio,
      );
      final text = await model.reply(const [
        ChatTurn('user', 'hi'),
      ], requestId: 'x').join();
      expect(text, '你好');
      expect(seen.uri.toString(), 'http://127.0.0.1:1234/v1/chat/completions');
      expect(seen.headers['Authorization'], 'Bearer sk-test');
      expect((seen.data as Map)['model'], 'qwen2.5-7b-instruct');
    },
  );
}
