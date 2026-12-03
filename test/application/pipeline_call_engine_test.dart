import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoyu/application/call_coordinator.dart';
import 'package:xiaoyu/application/engines/pipeline_call_engine.dart';
import 'package:xiaoyu/domain/call_engine.dart';
import 'package:xiaoyu/domain/conversation_ports.dart';
import 'package:xiaoyu/domain/model_source.dart';
import 'package:xiaoyu/domain/models.dart';

import 'call_coordinator_test.dart' as fake;

const character = Character(
  id: 'local-character',
  name: '小遇',
  persona: '温柔的朋友',
  greeting: '',
);
const local = ModelSourceSettings(
  source: ModelSource.localServer,
  localServerUrl: '192.168.1.10:8765',
);

class FakeChat implements ChatModel {
  final requests = <List<ChatTurn>>[];
  final cancelled = <String>[];
  List<String> reply_ = ['你好呀。', '今天', '过得怎么样？'];
  Completer<void>? gate;
  @override
  Stream<String> reply(
    List<ChatTurn> messages, {
    required String requestId,
  }) async* {
    requests.add(messages);
    if (gate != null) await gate!.future;
    for (final part in reply_) {
      yield part;
    }
  }

  @override
  Future<void> cancel(String requestId) async => cancelled.add(requestId);
}

class FakeRecognizer implements SpeechRecognizer {
  final transcriptsController = StreamController<Transcript>.broadcast(
    sync: true,
  );
  final activity = StreamController<bool>.broadcast(sync: true);
  final audio = <Uint8List>[];
  @override
  Stream<Transcript> get transcripts => transcriptsController.stream;
  @override
  Stream<bool> get speechActivity => activity.stream;
  @override
  void addAudio(Uint8List pcm16) => audio.add(pcm16);
}

class FakeTts implements SpeechSynthesizer {
  final texts = <String>[];
  int cancels = 0;
  bool frames = false;
  void Function(String id)? onClip;
  @override
  Future<SpeechClip?> synthesize(
    String id,
    String text, {
    String? voice,
  }) async {
    texts.add(text);
    onClip?.call(id);
    return SpeechClip(
      id: id,
      bytes: Uint8List(4),
      format: 'wav',
      duration: const Duration(milliseconds: 10),
      framesPending: frames,
      fps: 20,
    );
  }

  @override
  void cancelAll() => cancels++;
}

class FakeAvatar implements AvatarRenderer {
  final controller = StreamController<AvatarFrame>.broadcast(sync: true);
  @override
  bool get rendersVideo => true;
  @override
  Stream<AvatarFrame> get frames => controller.stream;
}

class FakeBackend implements ConversationBackend {
  FakeBackend({this.withVoice = true, this.video = false});
  final bool withVoice, video;
  final chatModel = FakeChat();
  final asr = FakeRecognizer();
  final tts = FakeTts();
  final avatarRenderer = FakeAvatar();
  final failuresController = StreamController<String>.broadcast(sync: true);
  int opens = 0, closes = 0;
  Uint8List? photo;
  Object? openError;
  @override
  SpeechRecognizer? get recognizer => withVoice ? asr : null;
  @override
  ChatModel get chat => chatModel;
  @override
  SpeechSynthesizer? get synthesizer => withVoice ? tts : null;
  @override
  AvatarRenderer? get avatar => video ? avatarRenderer : null;
  @override
  Stream<String> get failures => failuresController.stream;
  @override
  Future<PipelineReady> open(Character character, {Uint8List? photo}) async {
    opens++;
    this.photo = photo;
    if (openError != null) throw openError!;
    return PipelineReady(video: video, fps: 20);
  }

  @override
  Future<void> close() async => closes++;
}

class FakeMic implements MicrophoneStream {
  final controller = StreamController<Uint8List>.broadcast(sync: true);
  int starts = 0, stops = 0;
  @override
  Future<Stream<Uint8List>> start() async {
    starts++;
    return controller.stream;
  }

  @override
  Future<void> stop() async => stops++;
  @override
  Future<void> dispose() async {}
}

class FakePlayer implements ClipPlayer {
  final played = <String>[];
  int stops = 0;
  bool muted = false;
  Duration delay = Duration.zero;
  @override
  Future<void> play(SpeechClip clip, {void Function()? onStarted}) async {
    played.add(clip.id);
    onStarted?.call();
    if (delay > Duration.zero) await Future<void>.delayed(delay);
  }

  @override
  Future<void> stop() async => stops++;
  @override
  Future<void> setMuted(bool muted) async => this.muted = muted;
  @override
  Future<void> dispose() async {}
}

class Host implements CallStateHost {
  final states = <CallSnapshot>[];
  @override
  CallSnapshot snapshot = const CallSnapshot();
  @override
  void emit(CallSnapshot next) {
    snapshot = next;
    states.add(next);
  }
}

Future<void> settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late Host host;
  late FakeBackend backend;
  late fake.FakeStore store;
  late FakeMic mic;
  late FakePlayer player;
  late bool permission;

  PipelineCallEngine engine({
    ModelSourceSettings source = local,
    FakeBackend? custom,
    bool withAudio = true,
  }) => PipelineCallEngine(
    host: host,
    source: source,
    backend: custom ?? backend,
    store: store,
    microphonePermission: () async => permission,
    microphone: withAudio ? mic : null,
    player: withAudio ? player : null,
    loadPhoto: (_) async => Uint8List.fromList([1, 2, 3]),
  );

  setUp(() {
    host = Host();
    backend = FakeBackend();
    store = fake.FakeStore();
    mic = FakeMic();
    player = FakePlayer();
    permission = true;
  });

  test('start connects without a Vidu key and records a local call', () async {
    final e = engine();
    await e.start(character, 'profile');
    expect(host.snapshot.phase, CallPhase.connected);
    expect(host.snapshot.interactive, isTrue);
    expect(host.snapshot.source, ModelSource.localServer);
    expect(host.snapshot.liveId, isNull);
    expect(backend.photo, [1, 2, 3]);
    expect(mic.starts, 1);
    expect(store.rows.values.single['phase'], 'connected');
    await e.end();
    final row = store.rows.values.single;
    expect(row['phase'], 'ended');
    // Local calls have no platform session or bill to reconcile.
    expect(row['endConfirmed'], isTrue);
    expect(host.snapshot.phase, CallPhase.ended);
    expect(backend.closes, 1);
    expect(mic.stops, greaterThanOrEqualTo(1));
  });

  test('speech flows ASR → LLM → per-sentence TTS → player', () async {
    final e = engine();
    await e.start(character, 'profile');
    mic.controller.add(Uint8List(320));
    expect(backend.asr.audio, hasLength(1));
    backend.asr.transcriptsController.add(const Transcript('u1', '我回来了'));
    await settle();
    final sent = backend.chatModel.requests.single;
    expect(sent.first.role, 'system');
    expect(sent.first.content, contains('温柔的朋友'));
    expect(sent.last.content, '我回来了');
    expect(backend.tts.texts, ['你好呀。', '今天过得怎么样？']);
    expect(player.played, hasLength(2));
    final texts = store.texts.values.map((t) => t['text']).toList();
    expect(texts, containsAll(['我回来了', '你好呀。今天过得怎么样？']));
    await e.end();
  });

  test('muted microphone stops feeding the recognizer', () async {
    final e = engine();
    await e.start(character, 'profile');
    await e.mute();
    expect(host.snapshot.muted, isTrue);
    mic.controller.add(Uint8List(320));
    expect(backend.asr.audio, isEmpty);
    await e.end();
  });

  test('text chat and actions work in local mode', () async {
    final e = engine();
    await e.start(character, 'profile');
    await e.sendText('讲个笑话');
    e.sendAction('挥挥手');
    await settle();
    expect(backend.chatModel.requests.first.last.content, '讲个笑话');
    expect(backend.chatModel.requests.last.last.content, '（挥挥手）');
    await e.end();
  });

  test('barge-in interrupts the reply and cancels TTS', () async {
    final e = engine();
    await e.start(character, 'profile');
    final gate = backend.chatModel.gate = Completer<void>();
    unawaited(e.sendText('你好'));
    await settle();
    backend.asr.activity.add(true); // not speaking yet: no interrupt
    e.interrupt();
    expect(backend.tts.cancels, greaterThanOrEqualTo(1));
    expect(backend.chatModel.cancelled, isNotEmpty);
    gate.complete();
    await settle();
    // The cancelled turn never reaches TTS.
    expect(backend.tts.texts, isEmpty);
    await e.end();
  });

  test('custom OpenAI source is text only: no microphone or TTS', () async {
    final textOnly = FakeBackend(withVoice: false);
    final e = engine(
      source: const ModelSourceSettings(
        source: ModelSource.openAiCompatible,
        openAiBaseUrl: 'http://127.0.0.1:1234/v1',
        openAiModel: 'qwen',
      ),
      custom: textOnly,
      withAudio: false,
    );
    await e.start(character, 'profile');
    expect(host.snapshot.interactive, isTrue);
    await e.sendText('在吗');
    await settle();
    expect(textOnly.tts.texts, isEmpty);
    expect(store.texts.values.map((t) => t['text']), contains('你好呀。今天过得怎么样？'));
    await e.end();
  });

  test('missing server address fails before anything is persisted', () async {
    final e = engine(
      source: const ModelSourceSettings(source: ModelSource.localServer),
    );
    await e.start(character, 'profile');
    expect(host.snapshot.phase, CallPhase.failed);
    expect(host.snapshot.error, 'localServerMissing');
    expect(store.rows, isEmpty);
    expect(backend.opens, 0);
  });

  test('unreachable server ends the recorded call as failed', () async {
    backend.openError = const AppFailure('localServerUnreachable');
    final e = engine();
    await e.start(character, 'profile');
    expect(host.snapshot.phase, CallPhase.failed);
    expect(host.snapshot.error, 'localServerUnreachable');
    expect(store.rows.values.single['phase'], 'failed');
    expect(store.rows.values.single['endConfirmed'], isTrue);
  });

  test('microphone permission is required for voice mode', () async {
    permission = false;
    final e = engine();
    await e.start(character, 'profile');
    expect(host.snapshot.error, 'microphoneDenied');
    expect(backend.opens, 0);
  });

  test('connection loss ends the call and releases resources once', () async {
    final e = engine();
    await e.start(character, 'profile');
    backend.failuresController.add('localServerLost');
    await settle();
    expect(host.snapshot.phase, CallPhase.ended);
    expect(host.snapshot.error, 'localServerLost');
    await e.end();
    expect(backend.closes, 1);
  });

  test('lip-sync frames are shown during playback and cleared after', () async {
    final video = FakeBackend(video: true)..tts.frames = true;
    video.tts.onClip = (id) => video.avatarRenderer.controller.add(
      AvatarFrame(id, 0, Uint8List.fromList([9])),
    );
    player.delay = const Duration(milliseconds: 200);
    final frames = <Uint8List?>[];
    final e = engine(custom: video);
    final sub = e.avatarFrames.listen(frames.add);
    await e.start(character, 'profile');
    video.chatModel.reply_ = ['嗨。'];
    await e.sendText('hi');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(frames.whereType<Uint8List>().first, [9]);
    expect(frames.last, isNull); // playback finished → photo shown again
    await sub.cancel();
    await e.end();
  });

  test('takeSentences splits Chinese punctuation and keeps the tail', () {
    final buffer = StringBuffer('你好！今天天气不错。我们');
    expect(takeSentences(buffer), ['你好！', '今天天气不错。']);
    expect(buffer.toString(), '我们');
    final long = StringBuffer('${'很长的句子没有标点' * 8}，结尾');
    expect(takeSentences(long), hasLength(1));
  });

  group('coordinator routing', () {
    late CallCoordinator coordinator;
    late PipelineCallEngine created;
    setUp(() {
      coordinator = CallCoordinator(
        api: fake.FakeApi(),
        store: fake.FakeStore(),
        signalFactory: (_, _) => fake.FakeSignal(),
        rtcFactory: fake.FakeRtc.new,
        microphonePermission: () async => true,
        pipelineFactory: (h, source) => created = PipelineCallEngine(
          host: h,
          source: source,
          backend: backend,
          store: store,
          microphonePermission: () async => true,
          microphone: mic,
          player: player,
        ),
      );
    });
    tearDown(() => coordinator.dispose());

    test(
      'pipeline calls share the coordinator snapshot and commands',
      () async {
        final states = <CallSnapshot>[];
        final sub = coordinator.changes.listen(states.add);
        await coordinator.startPipeline(character, local, 'profile');
        expect(coordinator.snapshot.phase, CallPhase.connected);
        expect(coordinator.snapshot.source, ModelSource.localServer);
        expect(coordinator.rtc, isNull);
        expect(coordinator.avatarFrames, isNotNull);
        expect(identical(created.host, coordinator), isTrue);
        await coordinator.togglePlayback();
        expect(player.muted, isTrue);
        // One active call per device: a second start is ignored.
        await coordinator.startPipeline(character, local, 'profile');
        expect(backend.opens, 1);
        await coordinator.end();
        expect(coordinator.snapshot.phase, CallPhase.ended);
        expect(states.map((s) => s.phase), contains(CallPhase.connected));
        await sub.cancel();
      },
    );

    test('cloud source cannot be started through the pipeline', () async {
      await expectLater(
        coordinator.startPipeline(
          character,
          const ModelSourceSettings(),
          'profile',
        ),
        throwsA(isA<AppFailure>()),
      );
    });
  });
}
