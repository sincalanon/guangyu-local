import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';

import '../../domain/conversation_ports.dart';
import '../../domain/models.dart';

/// Device microphone as PCM16 16 kHz mono via the `record` package.
/// Echo cancellation keeps the companion's own voice out of the ASR input.
class RecordMicrophone implements MicrophoneStream {
  AudioRecorder? _recorder;

  @override
  Future<Stream<Uint8List>> start() async {
    await stop();
    final recorder = _recorder = AudioRecorder();
    try {
      return await recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 16000,
          numChannels: 1,
          echoCancel: true,
          noiseSuppress: true,
          autoGain: true,
          iosConfig: IosRecordConfig(
            categoryOptions: [
              IosAudioCategoryOption.defaultToSpeaker,
              IosAudioCategoryOption.allowBluetooth,
              IosAudioCategoryOption.allowBluetoothA2DP,
            ],
          ),
        ),
      );
    } on Object {
      _recorder = null;
      await recorder.dispose();
      throw const AppFailure('microphoneDenied');
    }
  }

  @override
  Future<void> stop() async {
    final recorder = _recorder;
    _recorder = null;
    if (recorder == null) return;
    try {
      await recorder.stop();
    } finally {
      await recorder.dispose();
    }
  }

  @override
  Future<void> dispose() => stop();
}

/// Plays one synthesized clip at a time from a private temp file.
class AudioClipPlayer implements ClipPlayer {
  AudioClipPlayer({this.temp});
  final Directory? temp;
  AudioPlayer? _player;
  Completer<void>? _playing;
  bool _muted = false;
  int _counter = 0;

  static final _context = AudioContext(
    android: const AudioContextAndroid(
      contentType: AndroidContentType.speech,
      usageType: AndroidUsageType.voiceCommunication,
      audioFocus: AndroidAudioFocus.gain,
    ),
    // Recording continues while the reply plays, so the session must allow both.
    iOS: AudioContextIOS(
      category: AVAudioSessionCategory.playAndRecord,
      options: const {
        AVAudioSessionOptions.defaultToSpeaker,
        AVAudioSessionOptions.allowBluetooth,
        AVAudioSessionOptions.allowBluetoothA2DP,
      },
    ),
  );

  @override
  Future<void> play(SpeechClip clip, {void Function()? onStarted}) async {
    await stop();
    final dir = temp ?? Directory.systemTemp;
    final file = File(
      p.join(dir.path, 'xiaoyu-clip-${_counter++ % 4}.${clip.format}'),
    );
    await file.writeAsBytes(clip.bytes, flush: true);
    final player = _player ??= AudioPlayer();
    final done = _playing = Completer<void>();
    final completion = player.onPlayerComplete.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    try {
      await player.setVolume(_muted ? 0 : 1);
      await player.play(
        DeviceFileSource(
          file.path,
          mimeType: clip.format == 'mp3' ? 'audio/mpeg' : 'audio/wav',
        ),
        ctx: _context,
      );
      onStarted?.call();
      // Guard against a missing completion event on some devices.
      await done.future.timeout(
        clip.duration + const Duration(seconds: 3),
        onTimeout: () {},
      );
    } finally {
      await completion.cancel();
      if (identical(_playing, done)) _playing = null;
    }
  }

  @override
  Future<void> stop() async {
    final done = _playing;
    _playing = null;
    await _player?.stop();
    if (done != null && !done.isCompleted) done.complete();
  }

  @override
  Future<void> setMuted(bool muted) async {
    _muted = muted;
    await _player?.setVolume(muted ? 0 : 1);
  }

  @override
  Future<void> dispose() async {
    await stop();
    await _player?.dispose();
    _player = null;
  }
}
