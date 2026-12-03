import 'dart:typed_data';

import 'models.dart';

/// Provider abstraction for the pluggable conversation pipeline.
///
/// Each stage is a separate port so implementations can be mixed: the local
/// server provides all four, an OpenAI-compatible endpoint provides only
/// [ChatModel]. The cloud Vidu realtime path does not use these ports; it runs
/// end-to-end on the platform (see ViduRealtimeEngine).

/// One recognized utterance.
class Transcript {
  const Transcript(this.id, this.text, {this.isFinal = true});
  final String id, text;
  final bool isFinal;
}

/// ASR: microphone PCM16 (16 kHz mono) → text.
abstract interface class SpeechRecognizer {
  Stream<Transcript> get transcripts;

  /// True when the user starts speaking (used to interrupt the reply).
  Stream<bool> get speechActivity;
  void addAudio(Uint8List pcm16);
}

class ChatTurn {
  const ChatTurn(this.role, this.content);
  final String role, content;
  Json toJson() => {'role': role, 'content': content};
}

/// LLM: chat history → streamed text deltas.
abstract interface class ChatModel {
  Stream<String> reply(List<ChatTurn> messages, {required String requestId});
  Future<void> cancel(String requestId);
}

/// One synthesized sentence.
class SpeechClip {
  const SpeechClip({
    required this.id,
    required this.bytes,
    required this.format,
    required this.duration,
    this.framesPending = false,
    this.fps = 0,
  });
  final String id, format;
  final Uint8List bytes;
  final Duration duration;

  /// The avatar stage will deliver lip-sync frames for this clip.
  final bool framesPending;
  final int fps;
}

/// TTS: text → audio clip.
abstract interface class SpeechSynthesizer {
  Future<SpeechClip?> synthesize(String id, String text, {String? voice});
  void cancelAll();
}

class AvatarFrame {
  const AvatarFrame(this.clipId, this.index, this.jpeg);
  final String clipId;
  final int index;
  final Uint8List jpeg;
}

/// Avatar / lip-sync: frames for synthesized clips. When [rendersVideo] is
/// false the app shows the character photo with an idle animation instead.
abstract interface class AvatarRenderer {
  bool get rendersVideo;
  Stream<AvatarFrame> get frames;
}

class PipelineReady {
  const PipelineReady({this.video = false, this.fps = 0, this.note = ''});
  final bool video;
  final int fps;
  final String note;
}

/// A set of stage implementations that share one lifecycle (for example one
/// WebSocket to the local server).
abstract interface class ConversationBackend {
  SpeechRecognizer? get recognizer;
  ChatModel get chat;
  SpeechSynthesizer? get synthesizer;
  AvatarRenderer? get avatar;

  /// Emits an error code when the backend is lost mid-call.
  Stream<String> get failures;
  Future<PipelineReady> open(Character character, {Uint8List? photo});
  Future<void> close();
}

/// Device microphone as PCM16 16 kHz mono chunks.
abstract interface class MicrophoneStream {
  Future<Stream<Uint8List>> start();
  Future<void> stop();
  Future<void> dispose();
}

/// Plays synthesized clips one at a time.
abstract interface class ClipPlayer {
  /// Completes when the clip finished or was stopped. [onStarted] fires when
  /// audio actually begins, so lip-sync frames can be aligned.
  Future<void> play(SpeechClip clip, {void Function()? onStarted});
  Future<void> stop();
  Future<void> setMuted(bool muted);
  Future<void> dispose();
}
