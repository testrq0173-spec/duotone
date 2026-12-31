import 'package:flutter/material.dart';

import '../data/models.dart';
import '../data/words.dart';
import 'app.dart';
import 'common.dart';
import 'home_page.dart';
import 'look.dart';
import 'shelf_page.dart';
import 'top_bar.dart';

class ExplorePage extends StatelessWidget {
  const ExplorePage({super.key});

  @override
  Widget build(BuildContext context) {
    final api = Services.of(context).api;
    return SafeArea(
      bottom: false,
      child: DefaultTabController(
        length: 3,
        child: Column(
          children: [
            const TopBar(),
            TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: [
                Tab(text: tr('nav-new-releases')),
                Tab(text: tr('nav-charts')),
                Tab(text: tr('nav-mood-genres')),
              ],
            ),
            Expanded(
              child: ByRegion(
                builder: (_) => TabBarView(
                  children: [
                    Loaded<Shelf>(
                      known: () => api.known(api.newReleases),
                      load: api.newReleases,
                      builder: (_, shelves) => CollectionGrid([for (final s in shelves) ...s.collections]),
                    ),
                    Loaded<Shelf>(
                      known: () => api.known(api.charts),
                      load: api.charts,
                      builder: (_, shelves) => ListView(
                        padding: const EdgeInsets.only(bottom: 24),
                        children: [for (final s in shelves) ShelfRow(s)],
                      ),
                    ),
                    Loaded<MoodGroup>(
                      known: () => api.known(api.moods),
                      load: api.moods,
                      builder: (_, groups) => _Moods(groups),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Moods extends StatelessWidget {
  const _Moods(this.groups);
  final List<MoodGroup> groups;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        for (final g in groups) ...[
          Padding(
            padding: const EdgeInsets.only(top: 20, bottom: 12),
            child: Text(g.title, style: theme.textTheme.titleLarge),
          ),
          LayoutBuilder(
            builder: (context, box) => Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [for (final m in g.moods) SizedBox(width: (box.maxWidth - 10) / 2, child: _Mood(m))],
            ),
          ),
        ],
      ],
    );
  }
}

/// A tile of glass with the mood's color down its side.
class _Mood extends StatelessWidget {
  const _Mood(this.mood);
  final Mood mood;

  @override
  Widget build(BuildContext context) => Material(
    color: Glass.of(context).glass(0.09),
    borderRadius: BorderRadius.circular(Glass.of(context).card),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) =>
              ShelfPage(title: mood.title, link: PageLink('FEmusic_moods_and_genres_category', mood.params)),
        ),
      ),
      child: Container(
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: Color(mood.color), width: 5)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 15),
        child: Text(
          mood.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ),
    ),
  );
}
