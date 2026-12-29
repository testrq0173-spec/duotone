import 'package:flutter/material.dart';

import '../data/for_you.dart';
import '../data/models.dart';
import '../data/music_api.dart';
import '../data/taste.dart';
import '../data/words.dart';
import 'app.dart';
import 'common.dart';
import 'look.dart';
import 'shelf_page.dart';
import 'top_bar.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  /// The mood picked, as its chip names it.
  HomeChip? _mood;

  /// The first page's, kept so they stay while a mood loads.
  List<HomeChip> _chips = const [];

  bool _seen = false;

  /// Goes off when enough was learnt of the listener since the page was made.
  final _renewed = ValueNotifier(0);
  late Taste _taste;
  int _madeAt = 0;

  void _learnt() {
    if (_taste.version - _madeAt < 3) return;
    _madeAt = _taste.version;
    _renewed.value++;
  }

  @override
  void dispose() {
    _taste.removeListener(_learnt);
    _renewed.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_seen) return;
    _seen = true;
    _chips = Services.of(context).api.lastHome()?.chips ?? const [];
    _taste = Services.of(context).taste..addListener(_learnt);
  }

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const TopBar(),
          if (_chips.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
              child: Row(
                spacing: 8,
                children: [
                  for (final c in _chips)
                    GlassChip(
                      label: c.title,
                      selected: c.title == _mood?.title,
                      onTap: () => setState(() => _mood = c.title == _mood?.title ? null : c),
                    ),
                ],
              ),
            ),
          Expanded(
            child: ByRegion(
              builder: (_) => Loaded<Shelf>(
                key: ValueKey(_mood?.title),
                last: _mood == null ? s.api.lastHome()?.shelves : null,
                renewed: _mood == null ? _renewed : null,
                load: () async {
                  final mood = _mood;
                  _madeAt = _taste.version;
                  final feed = await (mood == null ? ForYou(s.api, _taste).home() : s.api.home(mood.params));
                  // The service has an empty page now and then; there's always something.
                  if (mood == null && feed.shelves.isEmpty) throw MusicException(tr('backend-unexpected-reply'));
                  if (mounted && mood == null && feed.chips.isNotEmpty) setState(() => _chips = feed.chips);
                  return feed.shelves;
                },
                builder: (context, shelves) => ListView(
                  padding: const EdgeInsets.only(bottom: 24),
                  children: [
                    if (_mood == null)
                      ListenableBuilder(
                        listenable: s.library,
                        builder: (context, _) => s.library.recent.isEmpty
                            ? const SizedBox.shrink()
                            : ShelfRow(
                                Shelf(title: tr('nav-listen-again'), tracks: s.library.recent.take(20).toList()),
                              ),
                      ),
                    for (final shelf in shelves) ShelfRow(shelf),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A row of cards, or for songs columns of four, as ytm-rs shows them.
class ShelfRow extends StatelessWidget {
  const ShelfRow(this.shelf, {super.key});
  final Shelf shelf;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [ShelfTitle(shelf), if (shelf.collections.isEmpty) _SongColumns(shelf.tracks) else _cards(context)],
  );

  Widget _cards(BuildContext context) {
    final player = Services.of(context).player;
    final cards = [
      for (final c in shelf.collections)
        ArtCard(
          art: c.art(400),
          title: c.title,
          subtitle: c.subtitle,
          round: c.kind == Kind.artist,
          onTap: () => openCollection(context, c),
        ),
      for (final t in shelf.tracks)
        ArtCard(
          art: t.art(400),
          title: t.title,
          subtitle: t.artist,
          onTap: () => player.playWithRadio(t),
          onMenu: () => showTrackMenu(context, t),
        ),
    ];
    return SizedBox(
      height: ArtCard.width + ArtCard.textHeight(context),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: cards.length,
        separatorBuilder: (_, _) => const SizedBox(width: 14),
        itemBuilder: (_, i) => SizedBox(width: ArtCard.width, child: cards[i]),
      ),
    );
  }
}

class _SongColumns extends StatelessWidget {
  const _SongColumns(this.tracks);
  final List<Track> tracks;

  static const _rows = 4;

  @override
  Widget build(BuildContext context) {
    final player = Services.of(context).player;
    final row = TrackTile.heightOf(context);
    final columns = (tracks.length / _rows).ceil();
    return LayoutBuilder(
      builder: (_, box) {
        // The next column shows at the edge, so it's plain there are more.
        final width = columns == 1 ? box.maxWidth : (box.maxWidth * 0.88).clamp(0.0, 380.0);
        return SizedBox(
          height: row * (tracks.length < _rows ? tracks.length : _rows),
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            physics: columns == 1 ? const NeverScrollableScrollPhysics() : null,
            itemExtent: width,
            itemCount: columns,
            itemBuilder: (_, c) => Column(
              children: [
                for (final t in tracks.skip(c * _rows).take(_rows))
                  SizedBox(
                    height: row,
                    child: TrackTile(t, onTap: () => player.playWithRadio(t)),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// A row's heading, and a button to all of it where there's more.
class ShelfTitle extends StatelessWidget {
  const ShelfTitle(this.shelf, {super.key});
  final Shelf shelf;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 8, 6),
    child: Row(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (shelf.strap case final strap?)
                  Text(
                    strap.toUpperCase(),
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Glass.of(context).dim),
                  ),
                Text(shelf.title, style: Theme.of(context).textTheme.titleLarge),
              ],
            ),
          ),
        ),
        if (shelf.more case final more?)
          TextButton(
            onPressed: () => more.browseId.startsWith('VL')
                ? openCollection(
                    context,
                    Collection(
                      browseId: more.browseId,
                      title: shelf.title,
                      subtitle: '',
                      artUrl: shelf.tracks.firstOrNull?.artUrl,
                    ),
                  )
                : Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => ShelfPage(title: shelf.title, link: more),
                    ),
                  ),
            child: Text(tr('nav-show-all')),
          ),
      ],
    ),
  );
}

/// An album, playlist, artist or song: its cover, and its name under it.
class ArtCard extends StatelessWidget {
  const ArtCard({
    super.key,
    required this.art,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.onMenu,
    this.round = false,
  });
  final bool round;
  final String? art;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final VoidCallback? onMenu;

  static const width = 156.0;

  /// Room for the text at the size the listener reads it in.
  static double textHeight(BuildContext context) => 10 + MediaQuery.textScalerOf(context).scale(14) * 4.1;

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return GestureDetector(
      onLongPress: onMenu,
      child: InkWell(
        borderRadius: BorderRadius.circular(Glass.of(context).card),
        onTap: onTap,
        child: Column(
          crossAxisAlignment: round ? CrossAxisAlignment.center : CrossAxisAlignment.start,
          children: [
            AspectRatio(aspectRatio: 1, child: Cover(art, radius: round ? 999 : Glass.of(context).card)),
            const SizedBox(height: 8),
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: round ? TextAlign.center : null,
              style: TextStyle(fontSize: 14, fontWeight: g.weight(FontWeight.w600), height: 1.25),
            ),
            const SizedBox(height: 2),
            Row(
              children: [
                Expanded(
                  child: Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: round ? TextAlign.center : null,
                    style: TextStyle(fontSize: 12.5, color: g.dim),
                  ),
                ),
                if (onMenu != null)
                  Semantics(
                    button: true,
                    label: 'More for $title',
                    child: InkResponse(
                      radius: 18,
                      onTap: onMenu,
                      child: Icon(Lucide.ellipsis, size: 16, color: g.dim),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
