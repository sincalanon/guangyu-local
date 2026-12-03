import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../domain/conversation_ports.dart';
import '../../domain/model_source.dart';
import '../../domain/models.dart';
import 'local_server_protocol.dart';

/// Minimal socket surface so tests can replace `dart:io` WebSocket.
abstract interface class LocalSocket {
  Stream<dynamic> get messages;
  void add(Object data);
  Future<void> close();
}

class _IoLocalSocket implements LocalSocket {
  _IoLocalSocket(this._ws);
  final WebSocket _ws;
  @override
  Stream<dynamic> get messages => _ws;
  @override
  void add(Object data) => _ws.add(data);
  @override
  Future<void> close() => _ws.close();
}

typedef LocalSocketConnector = Future<LocalSocket> Function(Uri uri);

Future<LocalSocket> connectIoLocalSocket(Uri uri) async {
  final ws = await WebSocket.connect(uri.toString())
      .timeout(const Duration(seconds: 8));
  ws.pingInterval = const Duration(seconds: 10);
  return _IoLocalSocket(ws);
}

/// Result of the 测试连接 button.
class LocalServerHealth {
  const LocalServerHealth({
    required this.ok,
    required this.llmBackend,
    required this.llmModel,
    required this.llmDetail,
    required this.asr,
    required this.tts,
    required this.avatar,
    required this.video,
    required this.latencyMs,
  });
  final bool ok, video;
  final String llmBackend, llmModel, llmDetail, asr, tts, avatar;
  final int latencyMs;

  factory LocalServerHealth.fromJson(Json j, int latencyMs) {
    Json part(String key) => j[key] is Map ? jsonObject(j[key]) : const {};
    String backend(Json p) => p['ready'] == false
        ? '${p['backend'] ?? '-'} ✕'
        : '${p['backend'] ?? '-'}';
    final llm = part('llm');
    final avatar = part('avatar');
    return LocalServerHealth(
      ok: j['ok'] == true,
      llmBackend: '${llm['backend'] ?? ''}',
      llmModel: '${llm['model'] ?? ''}',
      llmDetail: '${llm['detail'] ?? ''}',
      asr: backend(part('asr')),
      tts: backend(part('tts')),
      avatar: '${avatar['backend'] ?? 'static'}',
      video: avatar['video'] == true,
      latencyMs: latencyMs,
    );
  }
}

/// HTTP checks for the local server (no WebSocket, no models touched).
class LocalServerApi {
  LocalServerApi({Dio? client})
    : _dio =
          client ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 5),
              receiveTimeout: const Duration(seconds: 15),
            ),
          );
  final Dio _dio;

  Future<LocalServerHealth> check(ModelSourceSettings settings) async {
    final base = normalizeServerUrl(settings.localServerUrl);
    if (base == null) throw const AppFailure('localServerMissing');
    final started = Stopwatch()..start();
    try {
      final response = await _dio.getUri<Object?>(
        base.replace(
          path: '${base.path}/health',
          queryParameters: {
            if (settings.localBackend != LocalLlmBackend.auto)
              'backend': settings.localBackend.wireValue,
            if (settings.localToken.isNotEmpty) 'token': settings.localToken,
          },
        ),
      );
      final data = response.data;
      final json = data is String ? jsonDecode(data) : data;
      return LocalServerHealth.fromJson(
        jsonObject(json),
        started.elapsedMilliseconds,
      );
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        throw const AppFailure('unauthorized', status: 401);
      }
      throw const AppFailure('localServerUnreachable');
    } on FormatException {
      throw const AppFailure('localServerUnreachable');
    } on AppFailure {
      throw const AppFailure('localServerUnreachable');
    }
  }

  void dispose() => _dio.close();
}

/// All four pipeline stages served by `local_server/` over one WebSocket.
class LocalServerBackend implements ConversationBackend {
  LocalServerBackend(
    this.settings, {
    LocalSocketConnector? connect,
    this.readyTimeout = const Duration(seconds: 90),
  }) : _connect = connect ?? connectIoLocalSocket;

  final ModelSourceSettings settings;
  final LocalSocketConnector _connect;
  final Duration readyTimeout;
  LocalSocket? _socket;
  StreamSubscription<dynamic>? _incoming;
  Completer<Json>? _ready;
  bool _closing = false, _video = false;
  final _failures = StreamController<String>.broadcast();
  late final _LocalRecognizer _recognizer = _LocalRecognizer(this);
  late final _LocalChat _chat = _LocalChat(this);
  late final _LocalSynthesizer _synth = _LocalSynthesizer(this);
  late final _LocalAvatar _avatar = _LocalAvatar();

  @override
  SpeechRecognizer get recognizer => _recognizer;
  @override
  ChatModel get chat => _chat;
  @override
  SpeechSynthesizer get synthesizer => _synth;
  @override
  AvatarRenderer get avatar => _avatar;
  @override
  Stream<String> get failures => _failures.stream;

  void _send(Object data) {
    final socket = _socket;
    if (socket == null || _closing) return;
    socket.add(data is Map ? jsonEncode(data) : data);
  }

  @override
  Future<PipelineReady> open(Character character, {Uint8List? photo}) async {
    final base = normalizeServerUrl(settings.localServerUrl);
    if (base == null) throw const AppFailure('localServerMissing');
    final uri = base.replace(
      scheme: base.scheme == 'https' ? 'wss' : 'ws',
      path: '${base.path}/ws/session',
      queryParameters: settings.localToken.isEmpty
          ? null
          : {'token': settings.localToken},
    );
    try {
      _socket = await _connect(uri);
    } on Object {
      throw const AppFailure('localServerUnreachable');
    }
    final ready = _ready = Completer<Json>();
    _incoming = _socket!.messages.listen(
      _onMessage,
      onError: (_) => _lost(),
      onDone: _lost,
      cancelOnError: true,
    );
    _send({
      'type': 'hello',
      'character': {
        'id': character.id,
        'name': character.name,
        'voice': character.voice,
      },
      if (settings.localVideo && photo != null)
        'image_b64': base64Encode(photo),
      'want_video': settings.localVideo,
      if (settings.localBackend != LocalLlmBackend.auto)
        'llm_backend': settings.localBackend.wireValue,
      if (settings.localModel.trim().isNotEmpty)
        'llm_model': settings.localModel.trim(),
    });
    final Json json;
    try {
      json = await ready.future.timeout(readyTimeout);
    } on TimeoutException {
      throw const AppFailure('localServerUnreachable');
    }
    final llm = json['llm'] is Map
        ? jsonObject(json['llm'])
        : const <String, dynamic>{};
    if (llm['ready'] == false) throw const AppFailure('localLlmUnavailable');
    _video = json['avatar'] != null && json['avatar'] != 'static';
    _avatar.video = _video;
    return PipelineReady(
      video: _video,
      fps: (json['fps'] as num?)?.toInt() ?? 0,
      note: '${json['avatar_reason'] ?? ''}',
    );
  }

  void _onMessage(dynamic message) {
    if (message is String) {
      final Object? decoded;
      try {
        decoded = jsonDecode(message);
      } on FormatException {
        return;
      }
      if (decoded is! Map) return;
      final json = Map<String, dynamic>.from(decoded);
      switch (json['type']) {
        case 'ready':
          if (_ready?.isCompleted == false) _ready!.complete(json);
        case 'vad':
          _recognizer.activity(json['speaking'] == true);
        case 'asr':
          _recognizer.transcript(json);
        case 'llm_delta' || 'llm_done':
          _chat.onEvent(json);
        case 'tts_done':
          _synth.done('${json['id']}');
        case 'avatar_mode':
          _video = json['mode'] != 'static';
          _avatar.video = _video;
        case 'error':
          final id = json['id']?.toString();
          final code = '${json['code'] ?? 'other'}';
          if (id != null) {
            _chat.fail(id, code);
            _synth.done(id);
          } else if (_ready?.isCompleted == false) {
            _ready!.completeError(AppFailure(code));
          }
      }
    } else if (message is List<int>) {
      final LocalFrame frame;
      try {
        frame = unpackLocalFrame(
          message is Uint8List ? message : Uint8List.fromList(message),
        );
      } on FormatException {
        return;
      }
      final id = '${frame.header['id'] ?? ''}';
      if (frame.kind == LocalFrameKind.audioClip) {
        _synth.clip(
          SpeechClip(
            id: id,
            bytes: frame.payload,
            format: '${frame.header['format'] ?? 'wav'}',
            duration: Duration(
              milliseconds: (((frame.header['duration'] as num?) ?? 0) * 1000)
                  .round(),
            ),
            framesPending: frame.header['frames_pending'] == true,
            fps: (frame.header['fps'] as num?)?.toInt() ?? 0,
          ),
        );
      } else if (frame.kind == LocalFrameKind.videoFrame) {
        _avatar.add(
          AvatarFrame(
            id,
            (frame.header['index'] as num?)?.toInt() ?? 0,
            frame.payload,
          ),
        );
      }
    }
  }

  void _lost() {
    if (_closing) return;
    if (_ready?.isCompleted == false) {
      _ready!.completeError(const AppFailure('localServerUnreachable'));
    }
    _chat.failAll('localServerLost');
    _synth.failAll();
    if (!_failures.isClosed) _failures.add('localServerLost');
  }

  @override
  Future<void> close() async {
    if (_closing) return;
    _closing = true;
    _chat.failAll('cancelled');
    _synth.failAll();
    try {
      _socket?.add(jsonEncode({'type': 'end'}));
    } on Object {
      /* Socket may already be gone. */
    }
    await _incoming?.cancel();
    await _socket?.close();
    await _recognizer.close();
    await _avatar.close();
    await _failures.close();
  }
}

class _LocalRecognizer implements SpeechRecognizer {
  _LocalRecognizer(this._owner);
  final LocalServerBackend _owner;
  final _transcripts = StreamController<Transcript>.broadcast();
  final _activity = StreamController<bool>.broadcast();
  @override
  Stream<Transcript> get transcripts => _transcripts.stream;
  @override
  Stream<bool> get speechActivity => _activity.stream;
  @override
  void addAudio(Uint8List pcm16) =>
      _owner._send(packLocalFrame(LocalFrameKind.micPcm, pcm16));
  void activity(bool speaking) {
    if (!_activity.isClosed) _activity.add(speaking);
  }

  void transcript(Json json) {
    final text = '${json['text'] ?? ''}'.trim();
    if (text.isEmpty || _transcripts.isClosed) return;
    _transcripts.add(
      Transcript(
        '${json['id'] ?? text.hashCode}',
        text,
        isFinal: json['final'] != false,
      ),
    );
  }

  Future<void> close() async {
    await _transcripts.close();
    await _activity.close();
  }
}

class _LocalChat implements ChatModel {
  _LocalChat(this._owner);
  final LocalServerBackend _owner;
  final _streams = <String, StreamController<String>>{};

  @override
  Stream<String> reply(List<ChatTurn> messages, {required String requestId}) {
    final controller = StreamController<String>();
    _streams[requestId] = controller;
    _owner._send({
      'type': 'chat',
      'id': requestId,
      'messages': [for (final m in messages) m.toJson()],
    });
    return controller.stream;
  }

  @override
  Future<void> cancel(String requestId) async {
    _owner._send({'type': 'cancel', 'id': requestId});
    await _streams.remove(requestId)?.close();
  }

  void onEvent(Json json) {
    final controller = _streams[json['id']?.toString()];
    if (controller == null) return;
    if (json['type'] == 'llm_delta') {
      controller.add('${json['delta'] ?? ''}');
    } else {
      _streams.remove(json['id']?.toString());
      unawaited(controller.close());
    }
  }

  void fail(String id, String code) {
    final controller = _streams.remove(id);
    if (controller == null) return;
    controller.addError(
      AppFailure(code == 'llmFailed' ? 'llmFailed' : 'localLlmUnavailable'),
    );
    unawaited(controller.close());
  }

  void failAll(String code) {
    for (final id in _streams.keys.toList()) {
      fail(id, code);
    }
  }
}

class _LocalSynthesizer implements SpeechSynthesizer {
  _LocalSynthesizer(this._owner);
  final LocalServerBackend _owner;
  final _pending = <String, Completer<SpeechClip?>>{};

  @override
  Future<SpeechClip?> synthesize(String id, String text, {String? voice}) {
    final completer = Completer<SpeechClip?>();
    _pending[id] = completer;
    _owner._send({
      'type': 'tts',
      'id': id,
      'text': text,
      'voice': ?voice,
      'avatar': _owner._video,
    });
    return completer.future;
  }

  void clip(SpeechClip clip) {
    final completer = _pending.remove(clip.id);
    if (completer?.isCompleted == false) completer!.complete(clip);
  }

  void done(String id) {
    final completer = _pending.remove(id);
    if (completer?.isCompleted == false) completer!.complete(null);
  }

  void failAll() {
    for (final id in _pending.keys.toList()) {
      done(id);
    }
  }

  @override
  void cancelAll() {
    _owner._send({'type': 'cancel'});
    failAll();
  }
}

class _LocalAvatar implements AvatarRenderer {
  final _frames = StreamController<AvatarFrame>.broadcast();
  bool video = false;
  @override
  bool get rendersVideo => video;
  @override
  Stream<AvatarFrame> get frames => _frames.stream;
  void add(AvatarFrame frame) {
    if (!_frames.isClosed) _frames.add(frame);
  }

  Future<void> close() => _frames.close();
}
