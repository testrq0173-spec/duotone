import 'dart:math';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../data/preset.dart';
import '../data/words.dart';
import '../player/player.dart';
import 'app.dart';
import 'common.dart';
import 'look.dart';
import 'now_playing.dart';
import 'theme_icon.dart';

/// ytm-rs's player bar at phone size: the song's progress along its top edge, then the
/// song, its heart, and the controls. Tap or swipe up for the whole player.
class PlayerBar extends StatelessWidget {
  const PlayerBar({super.key, this.onLyrics});

  /// Under the lyrics: puts them away again.
  final VoidCallback? onLyrics;

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    final player = s.player;
    final g = Glass.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([player, s.library]),
      builder: (context, _) {
        final track = player.current;
        if (track == null) return const SizedBox.shrink();
        final open = onLyrics ?? () => openNowPlaying(context);
        final p = g.preset;
        final accent = Theme.of(context).colorScheme.primary;
        final icons = Theme.of(context).colorScheme.onSurface.withValues(alpha: p.iconAlpha);
        final line = Padding(
          padding: EdgeInsets.symmetric(horizontal: max(p.progressInset, p.floats ? p.barRadius * 0.7 : 0)),
          child: _Progress(player: player, preset: p, accent: accent),
        );
        final below = p.progressAt == BarAt.bottom;
        final content = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!below) line,
            Padding(
              padding: EdgeInsets.fromLTRB(p.floats ? 10 : 12, 8, 4, 8),
              child: Row(
                children: [
                  Cover(track.art(120), size: p.barThumb, radius: p.barThumbRadius),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SongTitle(track, size: p.barTitle - 0.5, weight: p.barTitleWeight),
                        const SizedBox(height: 2),
                        Text(
                          track.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: p.barByline - 1,
                            fontWeight: g.weight(FontWeight.w400),
                            color: g.dim.withValues(alpha: p.barBylineAlpha),
                          ),
                        ),
                      ],
                    ),
                  ),
                  LikeButton(track),
                  if (onLyrics != null)
                    IconButton(
                      tooltip: tr('ui-previous'),
                      icon: ThemeIcon('previous', Lucide.skipBack, size: 21, color: icons),
                      onPressed: player.skipToPrevious,
                    ),
                  PlayButton(player: player, size: 40),
                  IconButton(
                    tooltip: tr('ui-next'),
                    icon: ThemeIcon('next', Lucide.skipForward, size: 21, color: icons),
                    onPressed: player.skipToNext,
                  ),
                ],
              ),
            ),
            if (below) line,
          ],
        );
        final own = g.light ? null : p.barColor;
        final double alpha = p.floats
            ? max(p.barAlpha, 0.35)
            : onLyrics != null
            ? p.barAlpha * 0.6
            : own == null
            ? 0.18 * p.barAlpha
            : 0;
        final shape = BorderRadius.circular(p.floats ? p.barRadius : 0);
        final bar = Material(
          color: own?.withValues(alpha: alpha) ?? g.panel(alpha),
          shape: RoundedRectangleBorder(
            borderRadius: shape,
            side: p.floats ? BorderSide(color: g.glass(max(p.barEdge, 0.08))) : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              // The cover, blurred along the whole bar.
              if (p.barCover > 0 && track.artUrl != null)
                Positioned.fill(
                  child: Opacity(
                    opacity: p.barCover,
                    child: ImageFiltered(
                      imageFilter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                      child: Cover(track.art(120), radius: 0),
                    ),
                  ),
                ),
              GestureDetector(
                onVerticalDragEnd: (d) {
                  if (onLyrics == null && (d.primaryVelocity ?? 0) < -200) open();
                },
                child: InkWell(onTap: open, child: content),
              ),
            ],
          ),
        );
        return p.floats ? Padding(padding: EdgeInsets.fromLTRB(p.barMargin, 4, p.barMargin, 6), child: bar) : bar;
      },
    );
  }
}

/// How far the song is, as the theme draws it.
class _Progress extends StatelessWidget {
  const _Progress({required this.player, required this.preset, required this.accent});
  final Player player;
  final Preset preset;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final colors = preset.progress(accent);
    // White lines are for dark bars.
    final played = Glass.of(context).light ? [accent] : colors;
    final round = BorderRadius.circular(preset.progressRadius);
    return StreamBuilder(
      stream: player.positions,
      builder: (_, _) {
        final total = player.duration.inMilliseconds;
        final done = total == 0 ? 0.0 : (player.position.inMilliseconds / total).clamp(0.0, 1.0);
        return Container(
          height: preset.progressHeight.clamp(2, 6),
          alignment: AlignmentDirectional.centerStart,
          decoration: BoxDecoration(color: Glass.of(context).glass(preset.progressTrack), borderRadius: round),
          child: FractionallySizedBox(
            widthFactor: done,
            heightFactor: 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: played.length == 1 ? played.single : null,
                gradient: played.length > 1 ? LinearGradient(colors: played) : null,
                borderRadius: round,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Play or pause in a disc of the text's color, with a ring around it while loading.
class PlayButton extends StatelessWidget {
  const PlayButton({super.key, required this.player, required this.size});
  final Player player;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final g = Glass.of(context);
    final look = g.preset.play;
    final accent = Services.of(context).settings.accentControls || look == PlayLook.accent;
    final bare = !accent && look != PlayLook.disc;
    final icon = size * (bare && look == PlayLook.bare ? 0.8 : 0.58) * g.preset.playScale;
    return Stack(
      alignment: Alignment.center,
      children: [
        IconButton(
          tooltip: tr(player.playing ? 'ui-pause' : 'ui-play'),
          style: IconButton.styleFrom(
            backgroundColor: bare
                ? (look == PlayLook.ghost ? g.glass(0.1) : Colors.transparent)
                : accent
                ? scheme.primary
                : scheme.onSurface,
            side: bare && look == PlayLook.ghost ? BorderSide(color: g.glass(0.2)) : null,
            foregroundColor: bare
                ? scheme.onSurface
                : accent
                ? scheme.onPrimary
                : Glass.of(context).light
                ? Colors.white
                : const Color(0xFF0C0A0E),
            fixedSize: Size.square(size),
            minimumSize: Size.square(size),
            padding: EdgeInsets.zero,
          ),
          icon: Icon(player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: min(icon, size * 0.95)),
          onPressed: player.toggle,
        ),
        if (player.loading && player.playing)
          IgnorePointer(
            child: SizedBox.square(
              dimension: size,
              child: CircularProgressIndicator(strokeWidth: 2.5, color: scheme.primary),
            ),
          ),
      ],
    );
  }
}
