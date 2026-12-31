import 'package:flutter/material.dart';

import '../data/models.dart';
import 'app.dart';
import 'common.dart';
import 'home_page.dart';

/// All of a row: a grid when it's one list of albums, playlists or artists, else rows.
class ShelfPage extends StatelessWidget {
  const ShelfPage({super.key, required this.title, required this.link});
  final String title;
  final PageLink link;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: Loaded<Shelf>(
      known: () => Services.of(context).api.known(() => Services.of(context).api.page(link)),
      load: () => Services.of(context).api.page(link),
      builder: (_, shelves) => shelves.length == 1 && shelves.single.tracks.isEmpty
          ? CollectionGrid(shelves.single.collections)
          : ListView(padding: const EdgeInsets.only(bottom: 24), children: [for (final s in shelves) ShelfRow(s)]),
    ),
  );
}

class CollectionGrid extends StatelessWidget {
  const CollectionGrid(this.items, {super.key});
  final List<Collection> items;

  @override
  Widget build(BuildContext context) {
    final text = ArtCard.textHeight(context);
    return LayoutBuilder(
      builder: (_, box) {
        final columns = (box.maxWidth / 180).floor().clamp(2, 6);
        final width = (box.maxWidth - 32 - 14 * (columns - 1)) / columns;
        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: 14,
            mainAxisSpacing: 14,
            mainAxisExtent: width + text,
          ),
          itemCount: items.length,
          itemBuilder: (context, i) {
            final c = items[i];
            return ArtCard(
              art: c.art(400),
              title: c.title,
              subtitle: c.subtitle,
              round: c.kind == Kind.artist,
              onTap: () => openCollection(context, c),
            );
          },
        );
      },
    );
  }
}

class CollectionTile extends StatelessWidget {
  const CollectionTile(this.item, {super.key});
  final Collection item;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Cover(item.art(120), size: 52, radius: item.kind == Kind.artist ? 26 : 5),
    title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: Text(item.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
    onTap: () => openCollection(context, item),
  );
}
