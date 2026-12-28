import 'dart:math';

import 'package:flutter/material.dart';

import '../data/models.dart';
import '../data/preset.dart';
import '../data/words.dart';
import '../player/play_queue.dart';
import '../player/player.dart';
import 'app.dart';
import 'backdrop.dart';
import 'cast_sheet.dart';
import 'common.dart';
import 'look.dart';
import 'lyrics_view.dart';
import 'mini_player.dart';
import 'settings_page.dart';
import 'theme_icon.dart';
import 'video_view.dart';

void openNowPlaying(BuildContext context) => Navigator.of(context, rootNavigator: true).push(
  PageRouteBuilder<void>(
    pageBuilder: (_, _, _) => const NowPlaying(),
    transitionsBuilder: (_, a, _, child) => SlideTransition(
      position: a.drive(
        Tween(begin: const Offset(0, 1), end: Offset.zero).chain(CurveTween(curve: Curves.easeOutCubic)),
      ),
      child: child,
    ),
  ),
);

class NowPlaying extends StatefulWidget {
  const NowPlaying({super.key});
  @override
  State<NowPlaying> createState() => _NowPlayingState();
}

class _NowPlayingState extends State<NowPlaying> {
  bool _lyrics = false;
  Animation<double>? _opening;
  late final _covered = Services.artOf(context).covered;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final a = ModalRoute.of(context)?.animation;
    if (a == _opening) return;
    _opening?.removeStatusListener(_moved);
    _opening = a?..addStatusListener(_moved);
  }

  /// Fully open, it hides the app's own backdrop, which then needn't be drawn.
  void _moved(AnimationStatus s) => _covered.value = s.isCompleted;

  @override
  void dispose() {
    _opening?.removeStatusListener(_moved);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    final player = s.player;
    final art = Services.artOf(context);
    // Dark over the cover, whatever the pages are, as in ytm-rs.
    return ListenableBuilder(
      listenable: Listenable.merge([s.settings, art]),
      builder: (_, child) => Theme(
        data: duotoneTheme(
          s.settings.preset,
          chosenAccent(s.settings, art),
          light: false,
          accentControls: s.settings.accentControls,
        ),
        child: child!,
      ),
      child: _behind(s, player),
    );
  }

  Widget _behind(Services s, Player player) {
    return Backdrop(
      art: Services.artOf(context),
      player: player,
      settings: s.settings,
      full: true,
      child: ListenableBuilder(
        listenable: player,
        builder: (context, _) {
          final track = player.current;
          return track == null
              ? Scaffold(
                  body: Notice(icon: Lucide.music, text: tr('player-nothing-playing')),
                )
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    // Some themes put the cover itself behind everything.
                    if (s.settings.preset.mode == Behind.coverFullbleed && !s.settings.flatBackground) ...[
                      Cover(track.art(800), radius: 0),
                      ColoredBox(color: Glass.of(context).base.withValues(alpha: 1 - _fullbleed(s))),
                    ],
                    _page(context, s, track),
                  ],
                );
        },
      ),
    );
  }

  /// How bright the cover behind everything is, no more than white text can take.
  double _fullbleed(Services s) {
    final bright = Services.artOf(context).brightness;
    final level = (s.settings.preset.playingLight * s.settings.backgroundLight).clamp(0.0, 1.0);
    final shown = bright * level;
    return shown <= 0.2 ? level : level * (0.2 + 0.1 * (1 - exp(-(shown - 0.2) / 0.1))) / shown;
  }

  Widget _page(BuildContext context, Services s, Track track) {
    final player = s.player;
    final scheme = Theme.of(context).colorScheme;
    // Over a brighter backdrop than the pages': the text's own color, see-through.
    final dim = scheme.onSurface.withValues(alpha: 0.72);
    final icons = scheme.onSurface.withValues(alpha: Glass.of(context).preset.iconAlpha);
    Widget small(String tip, IconData icon, VoidCallback act, {bool on = false, String name = ''}) => IconButton(
      tooltip: tip,
      isSelected: on,
      icon: ThemeIcon(name, icon, size: 21, color: on ? scheme.primary : dim),
      onPressed: act,
    );
    final preset = Glass.of(context).preset;
    final cover = preset.record
        ? _Record(track, player)
        : LayoutBuilder(
            builder: (_, box) {
              final radius = preset.coverRadius(box.maxWidth);
              final (width, edge) = preset.coverEdge;
              return DecoratedBox(
                decoration: BoxDecoration(
                  boxShadow: [
                    if (track.artUrl != null && preset.coverShadow > 0)
                      BoxShadow(
                        color: Color.fromRGBO(0, 0, 0, preset.coverShadow),
                        blurRadius: preset.coverShadowBlur,
                        offset: Offset(0, preset.coverShadowDown),
                      ),
                  ],
                ),
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(radius),
                    border: width > 0 ? Border.all(width: width, color: Color.fromRGBO(255, 255, 255, edge)) : null,
                  ),
                  child: Cover(track.art(800), radius: radius),
                ),
              );
            },
          );
    final side = MediaQuery.orientationOf(context) == Orientation.landscape;
    final art = _lyrics
        ? LyricsView(track: track, player: player, centered: !side, key: ValueKey(track.id))
        : Center(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(28, 4, 28, 16),
              child: player.video == null
                  ? AspectRatio(aspectRatio: 1, child: cover)
                  : VideoView(
                      player.video!,
                      key: ValueKey(player.video!.id),
                      or: AspectRatio(aspectRatio: 1, child: cover),
                    ),
            ),
          );
    final controls = Padding(
      padding: const EdgeInsets.fromLTRB(28, 8, 28, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              // Balances the heart, for a title in the middle.
              if (!preset.titleLeft) const SizedBox(width: 48),
              Expanded(
                child: Column(
                  crossAxisAlignment: preset.titleLeft ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                  children: [
                    SongTitle(
                      track,
                      size: preset.title * 24 / 28,
                      weight: preset.titleWeight,
                      color: scheme.onSurface.withValues(alpha: preset.titleAlpha),
                      centered: !preset.titleLeft,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      track.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: (preset.artist * 16 / 17).clamp(14, 20),
                        fontWeight: Glass.of(context).weight(preset.artistWeight),
                        color: scheme.onSurface.withValues(alpha: 0.72 * preset.artistAlpha),
                      ),
                    ),
                  ],
                ),
              ),
              LikeButton(track, size: 24),
            ],
          ),
          const SizedBox(height: 10),
          SeekBar(player: player),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                tooltip: tr('ui-shuffle'),
                icon: Icon(Lucide.shuffle, size: 21, color: dim),
                onPressed: () {
                  player.shuffleUpcoming();
                  say(context, tr('player-shuffle-on'));
                },
              ),
              IconButton(
                tooltip: tr('ui-previous'),
                icon: ThemeIcon('previous', Lucide.skipBack, size: 28 * preset.iconScale.clamp(0.8, 1.2), color: icons),
                onPressed: player.skipToPrevious,
              ),
              PlayButton(player: player, size: 66),
              IconButton(
                tooltip: tr('ui-next'),
                icon: ThemeIcon('next', Lucide.skipForward, size: 28 * preset.iconScale.clamp(0.8, 1.2), color: icons),
                onPressed: player.skipToNext,
              ),
              IconButton(
                tooltip: switch (player.repeatMode) {
                  Repeat.off => tr('player-repeat-off'),
                  Repeat.all => tr('player-repeat-all'),
                  Repeat.one => tr('player-repeat-one'),
                },
                icon: Icon(
                  player.repeatMode == Repeat.one ? Lucide.repeatOne : Lucide.repeat,
                  size: 21,
                  color: player.repeatMode == Repeat.off ? dim : scheme.primary,
                ),
                onPressed: player.cycleRepeat,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              small(
                tr('settings-lyrics'),
                Lucide.micVocal,
                () => setState(() => _lyrics = !_lyrics),
                on: _lyrics,
                name: 'lyrics',
              ),
              small(tr('settings-playback-speed'), Icons.tune_rounded, () => showSound(context)),
              small(
                tr('player-sleep-timer'),
                Icons.bedtime_outlined,
                () => _showSleep(context, player),
                on: player.sleepAt != null || player.sleepAfterSong,
              ),
              small(tr('settings-output-device'), Lucide.cast, () => showCast(context), on: player.castingTo != null || player.away),
              small(tr('ui-queue'), Lucide.listMusic, () => _showQueue(context, player), name: 'up_next'),
            ],
          ),
        ],
      ),
    );
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: preset.showVideoSwitch && s.settings.videos && player.guest == null && !track.episode && !_lyrics
            ? _Switch(left: tr('ui-song'), right: tr('ui-video'), atRight: player.videoOn, onChanged: player.showVideo)
            : null,
        leading: IconButton(
          tooltip: tr('ui-close-now-playing'),
          icon: const Icon(Lucide.chevronDown),
          onPressed: () => Navigator.pop(context),
        ),
        actions: [
          IconButton(
            tooltip: tr('ui-song-options'),
            icon: const Icon(Lucide.ellipsis, size: 20),
            onPressed: () => showTrackMenu(context, track, onLeave: () => Navigator.pop(this.context)),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        child: OrientationBuilder(
          builder: (_, o) => o == Orientation.portrait
              ? Column(
                  children: [
                    Expanded(child: art),
                    // The lyrics have the screen, over the bar the pages have.
                    if (_lyrics) PlayerBar(onLyrics: () => setState(() => _lyrics = false)) else controls,
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: art),
                    Expanded(
                      child: Center(child: SingleChildScrollView(child: controls)),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class SeekBar extends StatefulWidget {
  const SeekBar({super.key, required this.player});
  final Player player;
  @override
  State<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<SeekBar> {
  /// Where the thumb is while it's dragged.
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final p = widget.player;
    return StreamBuilder(
      stream: p.positions,
      builder: (context, _) {
        final total = p.duration.inMilliseconds.toDouble();
        double within(double v) => v.clamp(0, total).toDouble();
        final at = _drag ?? within(p.position.inMilliseconds.toDouble());
        final preset = Glass.of(context).preset;
        final scheme = Theme.of(context).colorScheme;
        final small = Theme.of(context).textTheme.bodySmall?.copyWith(
          fontWeight: preset.timeWeight,
          color: scheme.onSurface.withValues(alpha: preset.timeAlpha),
        );
        final colors = preset.progress(scheme.primary);
        return Column(
          children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: (preset.progressHeight + 1).clamp(3, 9),
                activeTrackColor: colors.first,
                inactiveTrackColor: Glass.of(context).glass(preset.progressTrack + 0.06),
                trackShape: colors.length > 1 ? _Rainbow(colors) : null,
                thumbShape: RoundSliderThumbShape(
                  enabledThumbRadius: preset.progressThumb ? preset.progressThumbSize.clamp(5, 9) : 0,
                ),
              ),
              child: Slider(
                padding: const EdgeInsets.symmetric(vertical: 10),
                max: total == 0 ? 1 : total,
                value: at,
                secondaryTrackValue: within(p.buffered.inMilliseconds.toDouble()),
                semanticFormatterCallback: (v) => clock(Duration(milliseconds: v.round())),
                onChanged: total == 0 ? null : (v) => setState(() => _drag = v),
                onChangeEnd: (v) async {
                  await p.seek(Duration(milliseconds: v.round()));
                  if (mounted) setState(() => _drag = null);
                },
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(clock(Duration(milliseconds: at.round())), style: small),
                Text(clock(p.duration), style: small),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// What's played in a theme's several colors.
class _Rainbow extends RoundedRectSliderTrackShape {
  const _Rainbow(this.colors);
  final List<Color> colors;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
      additionalActiveTrackHeight: 0,
    );
    final track = getPreferredRect(parentBox: parentBox, offset: offset, sliderTheme: sliderTheme);
    final played = textDirection == TextDirection.ltr
        ? Rect.fromLTRB(track.left, track.top, thumbCenter.dx, track.bottom)
        : Rect.fromLTRB(thumbCenter.dx, track.top, track.right, track.bottom);
    context.canvas.drawRRect(
      RRect.fromRectAndRadius(played, Radius.circular(track.height / 2)),
      Paint()..shader = LinearGradient(colors: colors).createShader(track),
    );
  }
}

void _showQueue(BuildContext context, Player player) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      maxChildSize: 0.95,
      builder: (context, scroll) => ListenableBuilder(
        listenable: player,
        builder: (context, _) {
          final scheme = Theme.of(context).colorScheme;
          final tracks = player.tracks;
          return ReorderableListView.builder(
            scrollController: scroll,
            buildDefaultDragHandles: false,
            itemCount: tracks.length,
            onReorderItem: player.move,
            itemBuilder: (context, i) {
              final t = tracks[i];
              final playing = i == player.index;
              return Dismissible(
                key: ObjectKey(t),
                direction: playing ? DismissDirection.none : DismissDirection.endToStart,
                background: Container(
                  color: scheme.errorContainer,
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: 20),
                  child: const Icon(Lucide.trash),
                ),
                onDismissed: (_) => player.removeAt(player.tracks.indexWhere((x) => identical(x, t))),
                child: ListTile(
                  leading: Cover(t.art(120), size: 44),
                  title: Text(
                    t.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: playing ? TextStyle(color: scheme.primary, fontWeight: FontWeight.w600) : null,
                  ),
                  subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: ReorderableDragStartListener(
                    index: i,
                    child: const Padding(padding: EdgeInsets.all(12), child: Icon(Icons.drag_handle_rounded)),
                  ),
                  onTap: playing ? null : () => player.jumpTo(i),
                ),
              );
            },
          );
        },
      ),
    ),
  );
}

void _showSleep(BuildContext context, Player player) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) {
      final at = player.sleepAt;
      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(tr('player-sleep-timer'), style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text(
                  player.sleepAfterSong
                      ? tr('player-sleep-song-end')
                      : at == null
                      ? tr('player-sleep-off')
                      : TimeOfDay.fromDateTime(at).format(context),
                ),
              ),
              ListTile(
                title: Text(tr('player-sleep-song-end')),
                onTap: () {
                  player.sleepIn(null, afterSong: true);
                  Navigator.pop(context);
                },
              ),
              for (final m in const [15, 30, 45, 60])
                ListTile(
                  title: Text(tr('player-sleep-minutes', {'minutes': m})),
                  onTap: () {
                    player.sleepIn(Duration(minutes: m));
                    Navigator.pop(context);
                  },
                ),
              if (at != null || player.sleepAfterSong)
                ListTile(
                  title: Text(tr('player-sleep-off')),
                  onTap: () {
                    player.sleepIn(null);
                    Navigator.pop(context);
                  },
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// Song | Video
class _Switch extends StatelessWidget {
  const _Switch({required this.left, required this.right, required this.atRight, required this.onChanged});
  final String left;
  final String right;
  final bool atRight;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    Widget half(String text, bool on, VoidCallback act) => Semantics(
      button: true,
      selected: on,
      child: Material(
        color: on ? g.glass(g.preset.switchPicked) : Colors.transparent,
        borderRadius: BorderRadius.circular(max(2, g.preset.switchRadius - 3)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: act,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
            child: Text(
              text,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: on ? Theme.of(context).colorScheme.onSurface : g.dim,
              ),
            ),
          ),
        ),
      ),
    );
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: g.glass(g.preset.switchBack),
          borderRadius: BorderRadius.circular(g.preset.switchRadius),
          border: g.preset.switchEdge > 0 ? Border.all(color: g.glass(g.preset.switchEdge)) : null,
        ),
        child: Row(
          children: [half(left, !atRight, () => onChanged(false)), half(right, atRight, () => onChanged(true))],
        ),
      ),
    );
  }
}

/// The cover on a record that turns while the song plays, once a minute.
class _Record extends StatefulWidget {
  const _Record(this.track, this.player);
  final Track track;
  final Player player;
  @override
  State<_Record> createState() => _RecordState();
}

class _RecordState extends State<_Record> with SingleTickerProviderStateMixin {
  late final _turn = AnimationController(vsync: this, duration: const Duration(minutes: 1));

  void _check() {
    final preset = Glass.of(context).preset;
    final seconds = Duration(milliseconds: (preset.recordSeconds * 1000).round());
    if (_turn.duration != seconds) {
      _turn
        ..stop()
        ..duration = seconds;
    }
    final play = (widget.player.playing || preset.recordAlways) && !MediaQuery.disableAnimationsOf(context);
    if (play && !_turn.isAnimating) _turn.repeat();
    if (!play && _turn.isAnimating) _turn.stop();
  }

  @override
  void initState() {
    super.initState();
    widget.player.addListener(_check);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _check();
  }

  @override
  void dispose() {
    widget.player.removeListener(_check);
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      shape: BoxShape.circle,
      boxShadow: [BoxShadow(color: Color(0x66000000), blurRadius: 52)],
    ),
    child: DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Color.fromRGBO(0, 0, 0, 1 - Glass.of(context).preset.coverLight),
      ),
      child: RotationTransition(turns: _turn, child: Cover(widget.track.art(800), radius: 999)),
    ),
  );
}
