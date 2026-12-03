import 'dart:async';
import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import '../../domain/call_engine.dart';
import '../../domain/call_ports.dart';
import '../../domain/conversation_ports.dart';
import '../../domain/model_source.dart';
import '../../domain/models.dart';

/// Local / custom-API mode: one call composed from separate providers.
///
/// mic → [SpeechRecognizer] → [ChatModel] → sentence split →
/// [SpeechSynthesizer] → [ClipPlayer] (+ [AvatarRenderer] lip-sync frames).
///
/// The engine is created per call by the coordinator and owns the backend
/// connection, microphone subscription, player and frame timer until [end].
class PipelineCallEngine implements CallEngine {
  PipelineCallEngine({
    required this.host,
    required this.source,
    required this.backend,
    required this.store,
    required this.microphonePermission,
    this.microphone,
    this.player,
    this.loadPhoto,
    this.firstFrameWait = const Duration(milliseconds: 400),
  });

  final CallStateHost host;
  final ModelSourceSettings source;
  final ConversationBackend backend;
  final CallPersistence store;
  final Future<bool> Function() microphonePermission;
  final MicrophoneStream? microphone;
  final ClipPlayer? player;
  final Future<Uint8List?> Function(Character)? loadPhoto;
  final Duration firstFrameWait;

  final _frames = StreamController<Uint8List?>.broadcast();
  final _clock = Stopwatch();
  final _history = <ChatTurn>[];
  final _speech = <_QueuedSentence>[];
  final _clipFrames = <String, List<AvatarFrame?>>{};
  final _subscriptions = <StreamSubscription<Object?>>[];
  final _uuid = const Uuid();

  String? _callId;
  String? _voice;
  int _turn = 0;
  String? _activeRequest;
  bool _speaking = false, _ended = false, _muted = false;
  Future<void>? _finishing;
  Timer? _frameTimer;
  Completer<void>? _firstFrame;
  String? _framesClip;

  /// Lip-sync frames for the call surface; null means "show the photo".
  Stream<Uint8List?> get avatarFrames => _frames.stream;
  CallSnapshot get snapshot => host.snapshot;
  bool get _current => !_ended && snapshot.callId == _callId;

  void _emit(CallSnapshot next) {
    if (snapshot.callId == _callId) host.emit(next);
  }

  @override
  Duration get elapsed => _clock.elapsed;

  Future<void> start(Character character, String profileId) async {
    final callId = _callId = _uuid.v4();
    _voice = character.voice;
    host.emit(
      CallSnapshot(
        phase: CallPhase.creating,
        callId: callId,
        character: character,
        voice: character.voice,
        source: source.source,
      ),
    );
    var persisted = false;
    try {
      source.validate();
      if (character.name.trim().isEmpty || character.persona.trim().isEmpty) {
        throw const AppFailure('characterFieldsIncomplete');
      }
      final voice = backend.recognizer != null && microphone != null;
      if (voice && !await microphonePermission()) {
        throw const AppFailure('microphoneDenied');
      }
      await store.begin(
        callId,
        character,
        Credential(source.credentialScope, ''),
      );
      persisted = true;
      if (_ended) return;
      _emit(snapshot.copyWith(phase: CallPhase.initializing));
      final photo = await loadPhoto?.call(character);
      final ready = await backend.open(character, photo: photo);
      if (_ended) return;
      _subscriptions.add(backend.failures.listen(_onFailure));
      final avatar = backend.avatar;
      if (avatar != null && ready.video) {
        _subscriptions.add(avatar.frames.listen(_onFrame));
      }
      final recognizer = backend.recognizer;
      if (recognizer != null) {
        _subscriptions
          ..add(recognizer.transcripts.listen(_onTranscript))
          ..add(recognizer.speechActivity.listen(_onSpeechActivity));
        if (voice) {
          final pcm = await microphone!.start();
          _subscriptions.add(
            pcm.listen((chunk) {
              if (!_muted && !_ended) recognizer.addAudio(chunk);
            }),
          );
        }
      }
      final now = DateTime.now().toUtc();
      await store.update(callId, {'phase': 'connected', 'readyAt': now});
      _clock.start();
      _emit(
        snapshot.copyWith(
          phase: CallPhase.connected,
          controlReady: true,
          joined: true,
          published: true,
          audioReady: true,
          firstFrame: true,
          readyAt: now,
        ),
      );
      _history.add(ChatTurn('system', _systemPrompt(character)));
      if (character.greeting.trim().isNotEmpty) {
        unawaited(_respond('（开场：${character.greeting.trim()}）'));
      }
    } on Object catch (e) {
      final code = e is AppFailure ? e.code : 'localServerUnreachable';
      _emit(snapshot.copyWith(error: code));
      if (persisted) {
        await _finish('start_failed', failed: true);
      } else {
        _ended = true;
        _emit(snapshot.copyWith(phase: CallPhase.failed));
      }
    }
  }

  String _systemPrompt(Character c) {
    final name = c.name.trim();
    return '你是「$name」。以下是角色设定，请始终保持：\n${c.persona.trim()}\n\n'
        '你正在和用户进行实时语音通话，请用自然、简短的口语回答，'
        '不要使用 Markdown、列表或表情符号。括号中的内容是用户的动作或场景提示。';
  }

  // ------------------------------------------------------------- conversation

  void _onTranscript(Transcript t) {
    if (!_current || !t.isFinal || t.text.trim().isEmpty) return;
    unawaited(store.message(_callId!, t.id, 'user', t.text, 'observed'));
    unawaited(_respond(t.text));
  }

  void _onSpeechActivity(bool speaking) {
    // Barge-in: the user talking over the reply stops it.
    if (speaking && _speaking && snapshot.interactive) interrupt();
  }

  Future<void> _respond(String userText) async {
    if (!_current) return;
    _cancelTurn();
    final turn = ++_turn;
    final requestId = '${_callId!}:$turn';
    _activeRequest = requestId;
    _history.add(ChatTurn('user', userText));
    final reply = StringBuffer();
    final pending = StringBuffer();
    var sentence = 0;
    try {
      await for (final delta in backend.chat.reply(
        List.of(_history),
        requestId: requestId,
      )) {
        if (turn != _turn || !_current) return;
        reply.write(delta);
        pending.write(delta);
        for (final s in takeSentences(pending)) {
          _enqueue(requestId, sentence++, s);
        }
      }
      if (turn != _turn || !_current) return;
      final rest = pending.toString().trim();
      if (rest.isNotEmpty) _enqueue(requestId, sentence++, rest);
      final text = reply.toString().trim();
      if (text.isNotEmpty) {
        _history.add(ChatTurn('assistant', text));
        await store.message(_callId!, requestId, 'assistant', text, 'observed');
      }
    } on Object catch (e) {
      if (turn != _turn || !_current) return;
      final partial = reply.toString().trim();
      if (partial.isNotEmpty) _history.add(ChatTurn('assistant', partial));
      _emit(snapshot.copyWith(error: e is AppFailure ? e.code : 'llmFailed'));
    } finally {
      if (_activeRequest == requestId) _activeRequest = null;
    }
  }

  void _enqueue(String requestId, int index, String text) {
    if (backend.synthesizer == null || player == null) return;
    _speech.add(_QueuedSentence('$requestId-$index', text, _turn));
    if (!_speaking) unawaited(_drainSpeech());
  }

  Future<void> _drainSpeech() async {
    final tts = backend.synthesizer!;
    _speaking = true;
    try {
      while (_speech.isNotEmpty && _current) {
        final next = _speech.removeAt(0);
        if (next.turn != _turn) continue;
        final clip = await tts.synthesize(next.id, next.text, voice: _voice);
        if (clip == null || next.turn != _turn || !_current) continue;
        if (clip.framesPending) {
          _firstFrame = Completer<void>();
          _framesClip = clip.id;
          _clipFrames.putIfAbsent(clip.id, () => []);
          if ((_clipFrames[clip.id] ?? const []).isEmpty) {
            await _firstFrame!.future.timeout(firstFrameWait, onTimeout: () {});
          }
        }
        await player!.play(
          clip,
          onStarted: () {
            if (clip.framesPending) _startFrames(clip);
          },
        );
        _stopFrames(clip.id);
      }
    } on Object catch (e) {
      if (_current) {
        _emit(snapshot.copyWith(error: e is AppFailure ? e.code : 'ttsFailed'));
      }
    } finally {
      _speaking = false;
    }
  }

  // ----------------------------------------------------------------- lip-sync

  void _onFrame(AvatarFrame frame) {
    final list = _clipFrames.putIfAbsent(frame.clipId, () => []);
    while (list.length <= frame.index) {
      list.add(null);
    }
    list[frame.index] = frame;
    if (frame.clipId == _framesClip && _firstFrame?.isCompleted == false) {
      _firstFrame!.complete();
    }
  }

  void _startFrames(SpeechClip clip) {
    _frameTimer?.cancel();
    final fps = clip.fps <= 0 ? 20 : clip.fps;
    final started = Stopwatch()..start();
    var shown = -1;
    _frameTimer = Timer.periodic(Duration(milliseconds: 1000 ~/ fps), (_) {
      final frames = _clipFrames[clip.id];
      if (frames == null || frames.isEmpty) return;
      // Frames are indexed by audio time; late frames are skipped, never queued.
      var index = started.elapsedMicroseconds * fps ~/ 1000000;
      if (index >= frames.length) index = frames.length - 1;
      while (index > shown && frames[index] == null) {
        index--;
      }
      if (index > shown && frames[index] != null) {
        shown = index;
        if (!_frames.isClosed) _frames.add(frames[index]!.jpeg);
      }
    });
  }

  void _stopFrames(String clipId) {
    _frameTimer?.cancel();
    _frameTimer = null;
    _clipFrames.remove(clipId);
    if (!_frames.isClosed) _frames.add(null);
  }

  // ----------------------------------------------------------------- commands

  void _cancelTurn() {
    final request = _activeRequest;
    _turn++;
    _speech.clear();
    if (request != null) unawaited(backend.chat.cancel(request));
    backend.synthesizer?.cancelAll();
    if (_speaking) unawaited(player?.stop());
    _frameTimer?.cancel();
    _clipFrames.clear();
    if (!_frames.isClosed) _frames.add(null);
  }

  void _requireInteractive() {
    if (!snapshot.interactive || !_current) {
      throw const AppFailure('notConnected');
    }
  }

  @override
  Future<void> sendText(String text) async {
    _requireInteractive();
    if (text.trim().isEmpty || text.runes.length > 1000) {
      throw const AppFailure('inputInvalid');
    }
    final id = _uuid.v4();
    await store.message(_callId!, id, 'user', text, 'sent');
    unawaited(_respond(text));
  }

  @override
  void sendAction(String text) {
    _requireInteractive();
    if (text.trim().isEmpty || text.runes.length > 200) {
      throw const AppFailure('inputInvalid');
    }
    // Local models have no motion library; the action becomes a stage cue.
    unawaited(_respond('（${text.trim()}）'));
  }

  @override
  void interrupt() {
    _requireInteractive();
    _cancelTurn();
  }

  @override
  Future<void> mute() async {
    _requireInteractive();
    _muted = !_muted;
    _emit(snapshot.copyWith(muted: _muted));
  }

  @override
  Future<void> togglePlayback() async {
    _requireInteractive();
    final value = !snapshot.playbackMuted;
    await player?.setMuted(value);
    _emit(snapshot.copyWith(playbackMuted: value));
  }

  @override
  Future<void> setRoute(String route) async {
    _requireInteractive();
    _emit(snapshot.copyWith(route: route));
  }

  @override
  Future<void> changeVoice(String voice) async {
    _requireInteractive();
    _voice = voice;
    _emit(snapshot.copyWith(voice: voice));
  }

  // ---------------------------------------------------------------- lifecycle

  void _onFailure(String code) {
    if (!_current) return;
    _emit(snapshot.copyWith(error: code));
    unawaited(_finish('connection_lost', failed: false));
  }

  @override
  Future<void> end([String reason = 'user_end']) {
    if (_callId == null || !snapshot.active || snapshot.callId != _callId) {
      return _finishing ?? Future.value();
    }
    return _finish(reason, failed: false);
  }

  Future<void> _finish(String reason, {required bool failed}) =>
      _finishing ??= _cleanup(reason, failed: failed);

  Future<void> _cleanup(String reason, {required bool failed}) async {
    final wasCurrent = snapshot.callId == _callId;
    _ended = true;
    _clock.stop();
    if (wasCurrent) _emit(snapshot.copyWith(phase: CallPhase.ending));
    _cancelTurn();
    Future<void> attempt(Future<void> Function() work) async {
      try {
        await work().timeout(const Duration(seconds: 3));
      } on Object {
        /* Continue remaining cleanup. */
      }
    }

    for (final s in _subscriptions) {
      await attempt(s.cancel);
    }
    _subscriptions.clear();
    await attempt(() async => microphone?.stop());
    await attempt(() async => player?.stop());
    await attempt(backend.close);
    final id = _callId;
    if (id != null) {
      // No platform session or billing exists; local release is the end.
      await attempt(
        () => store.update(id, {
          'phase': failed ? CallPhase.failed.name : CallPhase.ended.name,
          'endConfirmed': true,
          'releasedAt': DateTime.now().toUtc(),
          'endReason': reason,
          if (snapshot.error != null) 'error': snapshot.error,
        }),
      );
    }
    if (wasCurrent) {
      _emit(
        snapshot.copyWith(phase: failed ? CallPhase.failed : CallPhase.ended),
      );
    }
  }

  @override
  Future<void> dispose() async {
    await end('app_exit');
    await microphone?.dispose();
    await player?.dispose();
    await _frames.close();
  }
}

class _QueuedSentence {
  const _QueuedSentence(this.id, this.text, this.turn);
  final String id, text;
  final int turn;
}

final _sentenceEnd = RegExp(r'[。！？!?；;…\n]+|(?<=[.])\s');

/// Removes complete sentences from [buffer] so TTS can start before the LLM
/// finishes. Very long runs without punctuation are cut at a comma or 60 chars.
List<String> takeSentences(StringBuffer buffer) {
  var text = buffer.toString();
  final out = <String>[];
  while (true) {
    final match = _sentenceEnd.firstMatch(text);
    if (match != null) {
      final sentence = text.substring(0, match.end).trim();
      text = text.substring(match.end);
      if (sentence
          .replaceAll(RegExp(r'[\s\p{P}]', unicode: true), '')
          .isNotEmpty) {
        out.add(sentence);
      }
      continue;
    }
    if (text.runes.length > 60) {
      final comma = text.lastIndexOf(RegExp(r'[，,、]'));
      final cut = comma > 10 ? comma + 1 : 60;
      out.add(text.substring(0, cut).trim());
      text = text.substring(cut);
      continue;
    }
    break;
  }
  buffer
    ..clear()
    ..write(text);
  return out;
}
