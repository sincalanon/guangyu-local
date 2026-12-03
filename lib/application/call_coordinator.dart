import 'dart:async';
import 'dart:typed_data';

import '../domain/call_engine.dart';
import '../domain/call_ports.dart';
import '../domain/model_source.dart';
import '../domain/models.dart';
import 'engines/pipeline_call_engine.dart';
import 'engines/vidu_realtime_engine.dart';

/// Builds a pipeline engine for a non-cloud model source.
typedef PipelineEngineFactory = PipelineCallEngine Function(
  CallStateHost host,
  ModelSourceSettings source,
);

/// Application-level owner of the one active call on this device (ADR-08).
///
/// The coordinator holds the call snapshot every page listens to and routes
/// commands to the engine running the current call:
/// * [ViduRealtimeEngine] — cloud mode (Vidu S2-Avatar realtime + Agora).
/// * [PipelineCallEngine] — local server / OpenAI-compatible mode, composed of
///   separate ASR, LLM, TTS and avatar providers.
class CallCoordinator implements CallStateHost, CallEngine {
  CallCoordinator({
    required LiveApi api,
    required CallPersistence store,
    required Signaling Function(Credential, String) signalFactory,
    required RtcSession Function() rtcFactory,
    required Future<bool> Function() microphonePermission,
    Duration preparationTimeout = const Duration(seconds: 45),
    List<Duration> queryDelays = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
    ],
    this.pipelineFactory,
  }) {
    cloud = ViduRealtimeEngine(
      host: this,
      api: api,
      store: store,
      signalFactory: signalFactory,
      rtcFactory: rtcFactory,
      microphonePermission: microphonePermission,
      preparationTimeout: preparationTimeout,
      queryDelays: queryDelays,
    );
  }

  late final ViduRealtimeEngine cloud;
  final PipelineEngineFactory? pipelineFactory;
  PipelineCallEngine? _pipeline;
  final _changes = StreamController<CallSnapshot>.broadcast();

  @override
  CallSnapshot snapshot = const CallSnapshot();
  Stream<CallSnapshot> get changes => _changes.stream;

  @override
  void emit(CallSnapshot next) {
    snapshot = next;
    if (!_changes.isClosed) _changes.add(next);
  }

  CallEngine get _active => _pipeline ?? cloud;

  @override
  Duration get elapsed => _active.elapsed;

  /// Native RTC session of a cloud call; null for pipeline calls.
  RtcSession? get rtc => _pipeline == null ? cloud.rtc : null;

  /// Lip-sync frames of a pipeline call (null = show the character photo).
  Stream<Uint8List?>? get avatarFrames => _pipeline?.avatarFrames;

  /// Starts a cloud (Vidu) call. Signature unchanged from the original app.
  Future<void> start(
    Character character,
    Credential credential,
    String profileId,
  ) {
    if (snapshot.active) return cloud.start(character, credential, profileId);
    _retirePipeline();
    return cloud.start(character, credential, profileId);
  }

  /// Starts a call on the local server or an OpenAI-compatible endpoint.
  Future<void> startPipeline(
    Character character,
    ModelSourceSettings source,
    String profileId,
  ) async {
    if (snapshot.active) return;
    final factory = pipelineFactory;
    if (factory == null || source.usesCloud) {
      throw const AppFailure('modelSourceUnavailable');
    }
    _retirePipeline();
    final engine = _pipeline = factory(this, source);
    await engine.start(character, profileId);
  }

  void _retirePipeline() {
    final old = _pipeline;
    _pipeline = null;
    if (old != null) unawaited(old.dispose());
  }

  @override
  Future<void> end([String reason = 'user_end']) => _active.end(reason);
  @override
  Future<void> sendText(String text) => _active.sendText(text);
  @override
  void sendAction(String text) => _active.sendAction(text);
  @override
  void interrupt() => _active.interrupt();
  @override
  Future<void> mute() => _active.mute();
  @override
  Future<void> togglePlayback() => _active.togglePlayback();
  @override
  Future<void> setRoute(String route) => _active.setRoute(route);
  @override
  Future<void> changeVoice(String voice) => _active.changeVoice(voice);

  /// Platform end/billing confirmation for cloud calls.
  Future<bool> reconcile(String callId, String liveId, Credential credential) =>
      cloud.reconcile(callId, liveId, credential);

  @override
  Future<void> dispose() async {
    await end('app_exit');
    await _pipeline?.dispose();
    await _changes.close();
  }
}
