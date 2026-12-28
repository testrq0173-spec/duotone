import 'dart:async';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../data/models.dart';
import 'app.dart';

/// A music video's moving picture, kept in time with its sound, which the player plays (so
/// it goes on with the screen off).
class VideoView extends StatefulWidget {
  const VideoView(this.video, {super.key, required this.or});
  final Track video;

  /// Shown until the picture is there, and instead of it when there's none.
  final Widget or;

  @override
  State<VideoView> createState() => _VideoViewState();
}

class _VideoViewState extends State<VideoView> {
  late final _player = Services.of(context).player;
  VideoPlayerController? _video;
  Timer? _sync;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    final s = Services.of(context);
    try {
      final p = await s.api.picture(widget.video.id, s.settings.videoQuality);
      if (p == null || !mounted) return;
      final v = VideoPlayerController.networkUrl(
        p.url,
        httpHeaders: {'User-Agent': p.userAgent},
        formatHint: p.hls ? VideoFormat.hls : VideoFormat.other,
        // The song keeps the phone's sound.
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
      );
      _video = v;
      await v.initialize();
      await v.setVolume(0);
      if (!mounted) return;
      _sync = Timer.periodic(const Duration(milliseconds: 500), (_) => _keep());
      _player.addListener(_keep);
      _keep();
      setState(() {});
    } catch (e) {
      debugPrint('picture: $e');
    }
  }

  void _keep() {
    final v = _video;
    if (v == null || !v.value.isInitialized) return;
    final play = _player.playing && !_player.loading;
    if (play != v.value.isPlaying) unawaited(play ? v.play() : v.pause());
    final off = v.value.position - _player.position;
    if (!v.value.isBuffering && off.abs() > const Duration(milliseconds: 350)) {
      // A little ahead, for the time finding the place takes.
      unawaited(v.seekTo(_player.position + Duration(milliseconds: play ? 150 : 0)));
    }
  }

  @override
  void dispose() {
    _sync?.cancel();
    _player.removeListener(_keep);
    unawaited(_video?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = _video;
    if (v == null || !v.value.isInitialized) return widget.or;
    return Center(
      child: AspectRatio(
        aspectRatio: v.value.aspectRatio,
        child: ClipRRect(borderRadius: BorderRadius.circular(10), child: VideoPlayer(v)),
      ),
    );
  }
}
