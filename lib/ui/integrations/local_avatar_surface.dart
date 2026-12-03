import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

/// Shows lip-sync JPEG frames from the local server over the character photo.
///
/// Frames change up to ~25 times a second, so only this widget rebuilds; the
/// call page never sees them. A null frame (between sentences, or when the GPU
/// fell back to static mode) reveals the photo underneath.
class LocalAvatarSurface extends StatefulWidget {
  const LocalAvatarSurface({
    super.key,
    required this.frames,
    required this.fallback,
  });
  final Stream<Uint8List?> frames;
  final Widget fallback;

  @override
  State<LocalAvatarSurface> createState() => _LocalAvatarSurfaceState();
}

class _LocalAvatarSurfaceState extends State<LocalAvatarSurface> {
  StreamSubscription<Uint8List?>? _subscription;
  Uint8List? _frame;

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(covariant LocalAvatarSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.frames, widget.frames)) {
      unawaited(_subscription?.cancel());
      _frame = null;
      _bind();
    }
  }

  void _bind() {
    _subscription = widget.frames.listen((frame) {
      if (mounted && !identical(frame, _frame)) setState(() => _frame = frame);
    });
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      widget.fallback,
      if (_frame != null)
        Image.memory(
          _frame!,
          key: const Key('local-avatar-frame'),
          fit: BoxFit.cover,
          gaplessPlayback: true,
          excludeFromSemantics: true,
        ),
    ],
  );
}
