import 'dart:async';
import 'dart:math';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../data/library.dart';
import '../data/load_log.dart';
import '../data/models.dart';
import '../data/page_cache.dart';
import '../data/preset.dart';
import '../data/words.dart';
import 'app.dart';
import 'artist_page.dart';
import 'collection_page.dart';
import 'look.dart';

String clock(Duration d) {
  final s = (d.inSeconds % 60).toString().padLeft(2, '0');
  final m = d.inMinutes % 60;
  return d.inHours > 0 ? '${d.inHours}:${m.toString().padLeft(2, '0')}:$s' : '$m:$s';
}

/// The covers on the phone. Home alone has a few hundred, and the package keeps 200 unless told.
final covers = CacheManager(Config('covers', stalePeriod: const Duration(days: 60), maxNrOfCacheObjects: 3000));

class Cover extends StatelessWidget {
  const Cover(this.url, {super.key, this.size, this.radius});
  final String? url;

  /// Null fills the space it's given.
  final double? size;

  /// Null is the theme's, for small ones.
  final double? radius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final empty = ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: Center(child: Icon(Lucide.music, color: scheme.onSurfaceVariant)),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius ?? Glass.of(context).thumb),
      child: SizedBox(
        width: size,
        height: size,
        child: url == null
            ? empty
            : CachedNetworkImage(
                imageUrl: url!,
                cacheManager: covers,
                // No larger in memory than it's shown, so that more of them stay there.
                memCacheHeight: size == null ? null : (size! * MediaQuery.devicePixelRatioOf(context)).ceil(),
                fit: BoxFit.cover,
                fadeInDuration: const Duration(milliseconds: 150),
                placeholder: (_, _) => ColoredBox(color: scheme.surfaceContainerHighest),
                errorWidget: (_, _, _) => empty,
              ),
      ),
    );
  }
}

class TrackTile extends StatelessWidget {
  const TrackTile(
    this.track, {
    super.key,
    required this.onTap,
    this.remove,
    this.hold = true,
    this.number,
    this.picked,
  });
  final Track track;

  /// Its place on an album, in place of the cover.
  final int? number;

  /// Whether it's among the songs picked, while picking.
  final bool? picked;

  /// An extra item in the menu that takes the song off this list.
  final (String, VoidCallback)? remove;

  /// Holding the song opens its menu, unless holding it drags it.
  final bool hold;
  final VoidCallback onTap;

  /// A row's height at the size the listener reads in.
  static double heightOf(BuildContext context) =>
      max(Glass.of(context).preset.rowHeight + 2, 22 + MediaQuery.textScalerOf(context).scale(14) * 2.75);

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    final player = s.player;
    final scheme = Theme.of(context).colorScheme;
    final g = Glass.of(context);
    final p = g.preset;
    final byline = TextStyle(
      fontSize: 13,
      fontWeight: g.weight(FontWeight.w400),
      color: g.dim.withValues(alpha: p.rowByline),
    );
    return ListenableBuilder(
      listenable: Listenable.merge([player, s.downloads]),
      builder: (context, _) {
        final playing = player.current == track;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Material(
            color: picked == true
                ? g.glass(0.1)
                : !playing
                ? Colors.transparent
                : p.rowPlayingAccent
                ? scheme.primary.withValues(alpha: p.rowPlaying)
                : g.glass(p.rowPlaying),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(p.rowRadius),
              side: p.rowLine > 0 ? BorderSide(color: g.glass(p.rowLine)) : BorderSide.none,
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              onLongPress: hold && picked == null ? () => showTrackMenu(context, track, remove: remove) : null,
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: heightOf(context)),
                child: Row(
                  children: [
                    if (p.rowBar > 0)
                      Container(width: p.rowBar, height: 26, color: playing ? scheme.primary : Colors.transparent),
                    SizedBox(width: p.rowPad),
                    if (picked case final p?)
                      SizedBox(
                        width: 42,
                        child: Icon(
                          p ? Icons.check_circle_rounded : Icons.circle_outlined,
                          size: 22,
                          color: p ? scheme.primary : g.dim,
                        ),
                      )
                    else if (number case final n?)
                      SizedBox(
                        width: 30,
                        child: Text(
                          '$n',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 14, color: playing ? scheme.primary : g.dim),
                        ),
                      )
                    else
                      Cover(track.art(120), size: p.rowThumb + 2, radius: p.rowThumbRadius),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SongTitle(track, size: 14.5, color: playing ? scheme.primary : null),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              if (s.downloads.isSaved(track))
                                Padding(
                                  padding: const EdgeInsets.only(right: 5),
                                  child: Icon(
                                    Lucide.download,
                                    size: 13,
                                    color: scheme.primary,
                                    semanticLabel: tr('ui-downloaded'),
                                  ),
                                )
                              else if (s.downloads.isPending(track))
                                Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: SizedBox.square(
                                    dimension: 12,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      value: s.downloads.now == track ? s.downloads.progress : 0,
                                      backgroundColor: g.glass(0.15),
                                    ),
                                  ),
                                ),
                              Expanded(
                                child: Text(
                                  [track.artist, ?track.plays].join(' • '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: byline,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (track.duration case final d?)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(start: 10),
                        child: Text(clock(d), style: byline),
                      ),
                    if (picked == null)
                      IconButton(
                        tooltip: '${tr('ui-song-options')}: ${track.title}',
                        icon: RotatedBox(
                          quarterTurns: p.dotsAcross ? 1 : 0,
                          child: Icon(Lucide.ellipsis, size: 18, color: g.dim),
                        ),
                        onPressed: () => showTrackMenu(context, track, remove: remove),
                      )
                    else
                      const SizedBox(width: 14),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A song's title, with the E of explicit ones after it.
class SongTitle extends StatelessWidget {
  const SongTitle(
    this.track, {
    super.key,
    required this.size,
    this.color,
    this.weight = FontWeight.w600,
    this.centered = false,
  });
  final bool centered;
  final Track track;
  final double size;
  final Color? color;
  final FontWeight weight;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: centered ? MainAxisAlignment.center : MainAxisAlignment.start,
    children: [
      Flexible(
        child: Text(
          track.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: size, fontWeight: Glass.of(context).weight(weight), color: color),
        ),
      ),
      if (track.explicit)
        Padding(
          padding: const EdgeInsets.only(left: 5),
          child: Icon(Icons.explicit_rounded, size: size + 1.5, semanticLabel: 'E'),
        ),
    ],
  );
}

/// A mood or a kind to pick, on glass; the one picked is solid.
class GlassChip extends StatelessWidget {
  const GlassChip({super.key, required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = scheme.onSurface;
    final p = g.preset;
    final look = p.chips;
    // As the theme has them, picked and not.
    final (fill, ink) = !selected
        ? (g.glass(p.chipFill), g.light ? text : p.chipText ?? text)
        : (g.light ? null : p.chipPicked(scheme.primary)) ??
              switch (look) {
                ChipLook.accent => (scheme.primary, scheme.onPrimary),
                ChipLook.tonal => (g.glass(0.2), scheme.primary),
                ChipLook.ghost => (g.glass(0.2), text),
                _ => (text, g.light ? Colors.white : const Color(0xFF0C0A0E)),
              };
    final edge = selected && look == ChipLook.outline ? 0.0 : p.chipEdge;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: fill,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(g.preset.chip),
          side: edge > 0 ? BorderSide(color: g.glass(edge)) : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            child: Text(
              label,
              style: TextStyle(fontSize: 13.5, fontWeight: g.weight(p.chipWeight), color: ink),
            ),
          ),
        ),
      ),
    );
  }
}

class LikeButton extends StatelessWidget {
  const LikeButton(this.track, {super.key, this.size = 21});
  final Track track;
  final double size;

  @override
  Widget build(BuildContext context) {
    final library = Services.of(context).library;
    return ListenableBuilder(
      listenable: library,
      builder: (context, _) {
        final liked = library.isLiked(track);
        return IconButton(
          tooltip: tr(liked ? 'ui-unlike' : 'ui-like-song'),
          icon: liked
              ? Icon(Icons.favorite_rounded, size: size + 1, color: Theme.of(context).colorScheme.primary)
              : Icon(Lucide.heart, size: size),
          onPressed: () => library.toggleLike(track),
        );
      },
    );
  }
}

void say(BuildContext context, String message) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(message), duration: const Duration(seconds: 3)));

/// Opens an album, playlist or artist over the tab it's on.
void openCollection(BuildContext context, Collection c) => Navigator.push(
  context,
  MaterialPageRoute<void>(
    builder: (_) => c.kind == Kind.artist ? ArtistScreen(artist: c) : CollectionPage(collection: c),
  ),
);

void showTrackMenu(BuildContext context, Track track, {VoidCallback? onLeave, (String, VoidCallback)? remove}) {
  final s = Services.of(context);
  final navigator = Navigator.of(context);
  void tell(String m) => say(navigator.context, m);
  void open(String id, String title) {
    onLeave?.call();
    // From the full player, the page goes on the tab under it.
    final target = onLeave == null ? navigator.context : currentTab();
    if (target != null) openCollection(target, Collection(browseId: id, title: title, subtitle: '', artUrl: null));
  }

  showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    builder: (sheet) {
      Widget item(IconData icon, String label, VoidCallback act) => ListTile(
        leading: Glass.of(sheet).preset.menuIconRight ? null : Icon(icon),
        trailing: Glass.of(sheet).preset.menuIconRight ? Icon(icon) : null,
        title: Text(label),
        onTap: () {
          Navigator.pop(sheet);
          act();
        },
      );
      final liked = s.library.isLiked(track);
      final kept = s.downloads.isSaved(track);
      final pending = s.downloads.isPending(track);
      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Cover(track.art(120), size: 48),
                title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(track.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              const Divider(height: 1),
              item(Lucide.radio, tr('player-start-radio'), () => s.player.playWithRadio(track)),
              item(Icons.playlist_play_rounded, tr('player-play-next'), () {
                s.player.queueNext(track);
                tell(tr('status-playing-next'));
              }),
              item(Lucide.listMusic, tr('ui-add-queue'), () {
                s.player.queueLast(track);
                tell(tr('status-added-queue'));
              }),
              item(Lucide.listPlus, tr('ui-add-playlist'), () => showAddToPlaylist(navigator.context, [track])),
              item(
                liked ? Icons.favorite_rounded : Lucide.heart,
                tr(liked ? 'ui-unlike' : 'ui-like-song'),
                () => s.library.toggleLike(track),
              ),
              if (kept)
                item(Lucide.trash, tr('own-remove-download'), () => s.downloads.remove(track))
              else if (pending)
                item(Lucide.x, tr('ui-cancel-download'), () => s.downloads.remove(track))
              else
                item(Lucide.download, tr('settings-download'), () {
                  s.downloads.add([track]);
                  tell(tr('status-downloading', {'title': track.title}));
                }),
              item(Lucide.link, tr('ui-share'), () {
                SharePlus.instance.share(ShareParams(uri: Uri.parse('https://music.youtube.com/watch?v=${track.id}')));
              }),
              if (track.artistId case final id?)
                item(Lucide.user, tr('player-go-to-artist'), () => open(id, track.artist)),
              if (track.albumId case final id?)
                item(Lucide.disc, tr('player-go-to-album'), () => open(id, track.album ?? '')),
              if (remove case (final label, final act)?) item(Lucide.listMinus, label, act),
            ],
          ),
        ),
      );
    },
  );
}

/// The page in front on the current tab. Set by the shell.
BuildContext? Function() currentTab = () => null;

void showAddToPlaylist(BuildContext context, List<Track> tracks) {
  final library = Services.of(context).library;
  void add(OwnPlaylist p) {
    final added = tracks.where((t) => library.addTo(p, t)).length;
    say(
      context,
      added == 0
          ? tr('status-not-added-duplicates', {'count': tracks.length, 'title': p.name})
          : tr('own-added-to', {'title': p.name}),
    );
  }

  showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Lucide.plus),
              title: Text(tr('ui-new-playlist')),
              onTap: () async {
                Navigator.pop(sheet);
                final name = await askName(context, tr('ui-new-playlist'));
                if (name != null) add(library.newPlaylist(name));
              },
            ),
            for (final p in library.playlists)
              ListTile(
                leading: Cover(p.tracks.firstOrNull?.art(120), size: 44),
                title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(songCount(p.tracks.length)),
                onTap: () {
                  Navigator.pop(sheet);
                  add(p);
                },
              ),
          ],
        ),
      ),
    ),
  );
}

String songCount(int n) => tr('status-songs', {'count': n});

Future<String?> askName(BuildContext context, String title, [String initial = '']) =>
    showDialog<String>(context: context, builder: (_) => _NameDialog(title, initial));

class _NameDialog extends StatefulWidget {
  const _NameDialog(this.title, this.initial);
  final String title;
  final String initial;
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done() {
    final name = _text.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _text,
      autofocus: true,
      textCapitalization: TextCapitalization.sentences,
      decoration: InputDecoration(labelText: tr('dialog-name')),
      onSubmitted: (_) => _done(),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('ui-cancel'))),
      FilledButton(onPressed: _done, child: Text(tr('ui-done'))),
    ],
  );
}

/// Shows what [load] brings, a way to try again when it fails, and [empty] for nothing.
class Loaded<T> extends StatefulWidget {
  const Loaded({super.key, required this.load, required this.builder, this.empty, this.last, this.known, this.renewed});
  final Future<List<T>> Function() load;
  final Widget Function(BuildContext, List<T>) builder;
  final String? empty;

  /// What there was last time, shown until [load] is done.
  final List<T>? last;

  /// The same, where it has to be looked for.
  final Future<List<T>?> Function()? known;

  /// Tells when to load again.
  final Listenable? renewed;

  @override
  State<Loaded<T>> createState() => _LoadedState<T>();
}

class _LoadedState<T> extends State<Loaded<T>> with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  // Another tab in front doesn't mean loading again on the way back.
  @override
  bool get wantKeepAlive => true;

  late List<T>? _data = widget.last;
  Object? _error;
  bool _busy = false;

  /// What's [Loaded.known] is still being looked for, which takes a moment.
  late bool _looking = widget.known != null;

  /// After a failure it's tried again by itself, less and less often.
  Timer? _soon;
  int _failed = 0;
  static const _waits = [3, 8, 20, 45];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.renewed?.addListener(_load);
    if (_looking) unawaited(_recall());
    unawaited(_load());
  }

  Future<void> _recall() async {
    final known = await widget.known!().onError<Object>((_, _) => null);
    if (!mounted) return;
    setState(() {
      _looking = false;
      if (known != null && known.isNotEmpty) _data ??= known;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.renewed?.removeListener(_load);
    _soon?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _error != null) unawaited(_load());
    // Nobody's looking.
    if (state == AppLifecycleState.paused) _soon?.cancel();
  }

  Future<void> _load() async {
    if (_busy) return;
    _busy = true;
    _soon?.cancel();
    try {
      final data = await widget.load();
      if (!mounted) return;
      _failed = 0;
      setState(() {
        _data = data;
        _error = null;
      });
    } catch (e) {
      noteLoad('page: $e');
      if (!mounted) return;
      setState(() => _error = e);
      _soon = Timer(Duration(seconds: _waits[min(_failed++, _waits.length - 1)]), _load);
    } finally {
      _busy = false;
    }
  }

  void _again() {
    setState(() => _error = null);
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final data = _data;
    if (data != null && data.isNotEmpty) {
      return RefreshIndicator(onRefresh: () => Ask.anew.run(_load), child: widget.builder(context, data));
    }
    if (_error != null) {
      return Notice(
        icon: Icons.cloud_off_rounded,
        text: tr('nav-load-failed'),
        action: FilledButton(style: Glass.of(context).button, onPressed: _again, child: Text(tr('ui-try-again'))),
      );
    }
    if (data == null) return _looking ? const SizedBox.expand() : const Center(child: CircularProgressIndicator());
    return Notice(icon: Icons.music_off_rounded, text: widget.empty ?? tr('nav-empty'));
  }
}

/// Builds its lists anew when a setting changes what's in them.
class ByRegion extends StatelessWidget {
  const ByRegion({super.key, required this.builder});
  final Widget Function(BuildContext) builder;

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context).settings;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) => KeyedSubtree(
        key: ValueKey((s.region, s.hideExplicit, s.podcasts, s.restricted, s.hideVideos, language)),
        child: builder(context),
      ),
    );
  }
}

class Notice extends StatelessWidget {
  const Notice({super.key, required this.icon, required this.text, this.action});
  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            if (action != null) ...[const SizedBox(height: 16), action!],
          ],
        ),
      ),
    );
  }
}
