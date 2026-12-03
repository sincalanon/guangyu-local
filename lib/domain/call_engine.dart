import 'models.dart';

/// Owner of the single per-device call state (ADR-08). Engines read and write
/// the snapshot through the host so the coordinator stays the one source the
/// UI listens to, whichever engine runs the call.
abstract interface class CallStateHost {
  CallSnapshot get snapshot;
  void emit(CallSnapshot next);
}

/// Commands shared by every call implementation. Starting differs per engine
/// (the cloud path needs a Vidu credential, the pipeline needs model settings),
/// so `start` lives on the concrete engines.
abstract interface class CallEngine {
  Duration get elapsed;
  Future<void> end([String reason = 'user_end']);
  Future<void> sendText(String text);
  void sendAction(String text);
  void interrupt();
  Future<void> mute();
  Future<void> togglePlayback();
  Future<void> setRoute(String route);
  Future<void> changeVoice(String voice);
  Future<void> dispose();
}
