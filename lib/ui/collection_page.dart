import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../data/models.dart';
import '../data/words.dart';
import 'app.dart';
import 'artist_page.dart';
import 'common.dart';
import 'look.dart';
import 'settings_page.dart' show fieldLook;

class CollectionPage extends StatelessWidget {
  const CollectionPage({super.key, required this.collection});
  final Collection collection;

  @override
  Widget build(BuildContext context) {
    final api = Services.of(context).api;
    final c = collection;
    return Scaffold(
      appBar: AppBar(actions: [SaveButton(c)]),
      body: Loaded<Track>(
        known: () => api.known(() => api.collection(c)),
        load: () => api.collection(c),
        empty: tr('nav-empty'),
        builder: (_, tracks) {
          final info = api.about(c) ?? const CollectionInfo();
          final show = c.kind == Kind.podcast;
          return TrackList(
            tracks: tracks,
            kind: tr(
              c.isAlbum
                  ? 'ui-album'
                  : show
                  ? 'ui-podcast'
                  : 'transfer-playlist',
            ),
            title: info.title.isEmpty ? c.title : info.title,
            by: info.by.isEmpty ? c.subtitle : info.by,
            onBy: info.byId == null
                ? null
                : () => openCollection(context, Collection(browseId: info.byId!, title: info.by, subtitle: '')),
            about: info.about,
            album: c.isAlbum,
            episodes: show,
            art: sizedArt(info.artUrl ?? c.artUrl ?? tracks.first.artUrl, 600),
            link:
                'https://music.youtube.com/${c.browseId.startsWith('VL') ? 'playlist?list=${c.browseId.substring(2)}' : 'browse/${c.browseId}'}',
          );
        },
      ),
    );
  }
}

enum _Sort {
  custom('ui-custom-order'),
  title('ui-title'),
  artist('ui-artist'),
  album('ui-album'),
  duration('ui-duration');

  const _Sort(this.key);
  final String key;
}

/// ytm-rs's list page: the cover, what it is and by whom, then Play, Shuffle and the rest,
/// Sort and Find, and the songs.
class TrackList extends StatefulWidget {
  const TrackList({
    super.key,
    required this.tracks,
    required this.title,
    this.kind = '',
    this.by = '',
    this.onBy,
    this.about = '',
    this.art,
    this.icon,
    this.album = false,
    this.episodes = false,
    this.link,
    this.onMove,
    this.remove,
  });
  final List<Track> tracks;
  final String title;

  /// "Album", over the title.
  final String kind;
  final String by;
  final VoidCallback? onBy;
  final String about;
  final String? art;

  /// Stands in for a cover.
  final IconData? icon;

  /// Its songs are numbered, and share the cover above them.
  final bool album;
  final bool episodes;
  final String? link;

  /// Lets songs be dragged to another place.
  final void Function(int from, int to)? onMove;

  /// What taking a song off this list is called, and does.
  final (String, void Function(Track))? remove;

  @override
  State<TrackList> createState() => _TrackListState();
}

class _TrackListState extends State<TrackList> {
  String _find = '';
  _Sort _sort = _Sort.custom;
  bool _more = false;

  /// The songs picked, while picking.
  Set<Track>? _picked;

  List<Track> get _shown {
    final q = _find.toLowerCase();
    final all = [
      for (final t in widget.tracks)
        if (q.isEmpty || '${t.title} ${t.artist} ${t.album ?? ''}'.toLowerCase().contains(q)) t,
    ];
    int by(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());
    return switch (_sort) {
      _Sort.custom => all,
      _Sort.title => all..sort((a, b) => by(a.title, b.title)),
      _Sort.artist => all..sort((a, b) => by(a.artist, b.artist)),
      _Sort.album => all..sort((a, b) => by(a.album ?? '', b.album ?? '')),
      _Sort.duration => all..sort((a, b) => (a.duration ?? Duration.zero).compareTo(b.duration ?? Duration.zero)),
    };
  }

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    final shown = _shown;
    final picked = _picked;
    final move = widget.onMove;
    final moving = move != null && _find.isEmpty && _sort == _Sort.custom && picked == null;
    Widget tile(int i) {
      final t = shown[i];
      return TrackTile(
        t,
        key: ValueKey('${t.id} $i'),
        number: widget.album ? i + 1 : null,
        hold: !moving,
        picked: picked?.contains(t),
        onTap: picked == null
            ? () => s.player.playAll(shown, start: i)
            : () => setState(() => picked.remove(t) || picked.add(t)),
        remove: switch (widget.remove) {
          (final label, final act) => (label, () => act(t)),
          null => null,
        },
      );
    }

    const bottom = EdgeInsets.only(bottom: 24);
    final list = moving
        ? ReorderableListView.builder(
            padding: bottom,
            header: _header(s),
            itemCount: shown.length,
            // Held a moment, a song lifts; its menu is on the button.
            itemBuilder: (_, i) => tile(i),
            onReorderItem: move,
          )
        : ListView.builder(
            padding: bottom,
            itemCount: shown.length + 1,
            itemBuilder: (_, i) => i == 0 ? _header(s) : tile(i - 1),
          );
    return picked == null
        ? list
        : Column(
            children: [
              Expanded(child: list),
              _picking(s, picked, shown),
            ],
          );
  }

  /// What to do with the songs picked, along the bottom.
  Widget _picking(Services s, Set<Track> picked, List<Track> shown) {
    final g = Glass.of(context);
    final tracks = shown.where(picked.contains).toList();
    void done(void Function() act) {
      act();
      setState(() => _picked = null);
    }

    Widget button(String tip, IconData icon, VoidCallback act) =>
        IconButton(tooltip: tip, icon: Icon(icon, size: 19), onPressed: tracks.isEmpty ? null : () => done(act));
    return Material(
      color: g.menu,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          children: [
            IconButton(
              tooltip: tr('ui-done-selecting'),
              icon: const Icon(Lucide.x, size: 18),
              onPressed: () => setState(() => _picked = null),
            ),
            Expanded(
              child: Text(
                tr('ui-selected-count', {'count': picked.length}),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            IconButton(
              tooltip: tr(picked.length == shown.length ? 'ui-select-none' : 'ui-select-all'),
              icon: const Icon(Lucide.listChecks, size: 19),
              onPressed: () => setState(() => _picked = picked.length == shown.length ? {} : {...shown}),
            ),
            button(tr('player-play-next'), Icons.playlist_play_rounded, () => s.player.queueAll(tracks, next: true)),
            button(tr('ui-add-queue'), Lucide.listMusic, () => s.player.queueAll(tracks)),
            button(tr('ui-add-playlist'), Lucide.listPlus, () => showAddToPlaylist(context, tracks)),
            button(tr('settings-download'), Lucide.download, () => s.downloads.add(tracks)),
          ],
        ),
      ),
    );
  }

  Widget _header(Services s) {
    final theme = Theme.of(context);
    final g = Glass.of(context);
    final all = widget.tracks;
    final minutes = all.fold(Duration.zero, (d, t) => d + (t.duration ?? Duration.zero)).inMinutes;
    final art = widget.art;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, box) {
              final size = (box.maxWidth * 0.4).clamp(120.0, 220.0);
              return Row(
                children: [
                  if (art != null || widget.icon != null) ...[
                    DecoratedBox(
                      decoration: const BoxDecoration(
                        boxShadow: [BoxShadow(color: Color(0x66000000), blurRadius: 28, offset: Offset(0, 10))],
                      ),
                      child: art != null
                          ? Cover(art, size: size, radius: g.card + 2)
                          : Container(
                              width: size,
                              height: size,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(g.card + 2),
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    theme.colorScheme.primary,
                                    Color.lerp(theme.colorScheme.primary, Colors.black, 0.6)!,
                                  ],
                                ),
                              ),
                              child: Icon(widget.icon, size: size * 0.36, color: Colors.white),
                            ),
                    ),
                    const SizedBox(width: 18),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (widget.kind.isNotEmpty)
                          Text(
                            widget.kind.toUpperCase(),
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: g.dim),
                          ),
                        const SizedBox(height: 4),
                        Text(
                          widget.title,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontSize: 26 * g.preset.listTitle / 40,
                            height: 1.12,
                          ),
                        ),
                        if (widget.by.isNotEmpty)
                          InkWell(
                            onTap: widget.onBy,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 5),
                              child: Text(
                                widget.by,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 14, color: g.dim),
                              ),
                            ),
                          )
                        else
                          const SizedBox(height: 6),
                        Text(
                          [
                            widget.episodes
                                ? '${all.length} • ${tr('nav-episodes')}'
                                : tr('status-songs', {'count': all.length}),
                            if (minutes > 0) tr('player-sleep-minutes', {'minutes': minutes}),
                          ].join(' • '),
                          style: TextStyle(fontSize: 13, color: g.faint),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
          if (widget.about.isNotEmpty)
            GestureDetector(
              onTap: () => setState(() => _more = !_more),
              child: Padding(
                padding: const EdgeInsets.only(top: 14),
                child: Text.rich(
                  TextSpan(text: widget.about),
                  maxLines: _more ? null : 2,
                  overflow: _more ? null : TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, height: 1.35, color: g.dim),
                ),
              ),
            ),
          const SizedBox(height: 16),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.none,
            child: Row(
              spacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () => s.player.playAll(_shown),
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: Text(tr('ui-play')),
                ),
                _pill(Lucide.shuffle, tr('ui-shuffle'), () => s.player.playAll(all, shuffle: true)),
                if (!widget.episodes)
                  _pill(Lucide.radio, tr('ui-radio'), () => s.player.playWithRadio(([...all]..shuffle()).first)),
                _pill(Lucide.listChecks, tr('ui-select'), () => setState(() => _picked = _picked == null ? {} : null)),
                ListenableBuilder(
                  listenable: s.downloads,
                  builder: (context, _) {
                    if (all.every(s.downloads.isSaved)) return _pill(Lucide.check, tr('ui-downloaded'), null);
                    final waiting = all.where(s.downloads.isPending).length;
                    return _pill(
                      Lucide.download,
                      waiting == 0
                          ? tr('settings-download')
                          : tr('ui-download-progress', {
                              'done': all.where(s.downloads.isSaved).length,
                              'total': all.length,
                            }),
                      waiting > 0 ? null : () => s.downloads.add(all.where((t) => !s.downloads.isSaved(t)).toList()),
                    );
                  },
                ),
                _options(s),
              ],
            ),
          ),
          if (all.length > 5) ...[const SizedBox(height: 12), _finding()],
        ],
      ),
    );
  }

  Widget _finding() {
    final g = Glass.of(context);
    return Row(
      children: [
        Material(
          color: g.glass(0.08),
          borderRadius: BorderRadius.circular(g.preset.chip),
          clipBehavior: Clip.antiAlias,
          child: PopupMenuButton<_Sort>(
            tooltip: tr('ui-sort'),
            initialValue: _sort,
            onSelected: (v) => setState(() => _sort = v),
            itemBuilder: (_) => [for (final v in _Sort.values) PopupMenuItem(value: v, child: Text(tr(v.key)))],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
              child: Row(
                children: [
                  const Icon(Icons.swap_vert_rounded, size: 17),
                  const SizedBox(width: 7),
                  Text(
                    _sort == _Sort.custom ? tr('ui-sort') : tr('ui-sort-by', {'name': tr(_sort.key)}),
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: TextField(
            style: const TextStyle(fontSize: 14),
            decoration: fieldLook(context, tr('ui-find-list'), icon: Lucide.search),
            onChanged: (v) => setState(() => _find = v.trim()),
          ),
        ),
      ],
    );
  }

  Widget _pill(IconData icon, String label, VoidCallback? act) => FilledButton.icon(
    style: Glass.of(context).button
        .copyWith(padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 15))),
    onPressed: act,
    icon: Icon(icon, size: 17),
    label: Text(label),
  );

  Widget _options(Services s) => PopupMenuButton<VoidCallback>(
    tooltip: tr('ui-more-options'),
    icon: const Icon(Lucide.ellipsis, size: 19),
    onSelected: (act) => act(),
    itemBuilder: (_) => [
      PopupMenuItem(
        value: () {
          s.player.queueAll(widget.tracks, next: true);
          say(context, tr('status-playing-next'));
        },
        child: Text(tr('player-play-next')),
      ),
      PopupMenuItem(
        value: () {
          s.player.queueAll(widget.tracks);
          say(context, tr('status-added-queue'));
        },
        child: Text(tr('ui-add-queue')),
      ),
      PopupMenuItem(value: () => showAddToPlaylist(context, widget.tracks), child: Text(tr('ui-add-playlist'))),
      if (widget.link case final l?)
        PopupMenuItem(
          value: () => SharePlus.instance.share(ShareParams(uri: Uri.parse(l))),
          child: Text(tr('ui-share')),
        ),
    ],
  );
}
