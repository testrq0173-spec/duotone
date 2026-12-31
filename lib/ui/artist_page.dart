import 'package:flutter/material.dart';

import '../data/models.dart';
import '../data/words.dart';
import 'app.dart';
import 'common.dart';
import 'look.dart';
import 'home_page.dart';

class ArtistScreen extends StatelessWidget {
  const ArtistScreen({super.key, required this.artist});
  final Collection artist;

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    return Scaffold(
      appBar: AppBar(actions: [SaveButton(artist)]),
      body: Loaded<ArtistPage>(
        known: () => s.api.known(() async => [await s.api.artist(artist.browseId)]),
        load: () async => [await s.api.artist(artist.browseId)],
        builder: (context, pages) {
          final page = pages.single;
          final theme = Theme.of(context);
          final songs = page.songs;
          return ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (r) => const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.black, Colors.black, Colors.transparent],
                  stops: [0, 0.55, 1],
                ).createShader(r),
                child: AspectRatio(aspectRatio: 1.5, child: Cover(page.artUrl, radius: 0)),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      page.name.isEmpty ? artist.title : page.name,
                      style: theme.textTheme.headlineMedium?.copyWith(fontSize: 34),
                    ),
                    if (songs.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 10,
                        children: [
                          FilledButton.icon(
                            onPressed: () => s.player.playAll(songs),
                            icon: const Icon(Icons.play_arrow_rounded),
                            label: Text(tr('ui-play')),
                          ),
                          FilledButton.icon(
                            style: Glass.of(context).button,
                            onPressed: () => s.player.playAll(songs, shuffle: true),
                            icon: const Icon(Lucide.shuffle),
                            label: Text(tr('ui-shuffle')),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              for (final (i, shelf) in page.shelves.indexed)
                // The top songs are a list, as they lead the page.
                if (i == 0 && shelf.collections.isEmpty) ...[
                  ShelfTitle(shelf),
                  for (final (n, t) in shelf.tracks.indexed)
                    TrackTile(t, onTap: () => s.player.playAll(shelf.tracks, start: n)),
                ] else
                  ShelfRow(shelf),
              if (page.about case final about?)
                ExpansionTile(
                  title: Text(tr('settings-about')),
                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  children: [Text(about)],
                ),
            ],
          );
        },
      ),
    );
  }
}

/// Keeps an album, playlist or artist in the library.
class SaveButton extends StatelessWidget {
  const SaveButton(this.item, {super.key});
  final Collection item;

  @override
  Widget build(BuildContext context) {
    final library = Services.of(context).library;
    return ListenableBuilder(
      listenable: library,
      builder: (_, _) {
        final saved = library.isSaved(item);
        return IconButton(
          tooltip: tr(saved ? 'ui-remove-library' : 'ui-save-library'),
          isSelected: saved,
          icon: const Icon(Icons.bookmark_add_outlined),
          selectedIcon: Icon(Icons.bookmark_added_rounded, color: Theme.of(context).colorScheme.primary),
          onPressed: () => library.toggleSaved(item),
        );
      },
    );
  }
}
