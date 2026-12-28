import 'package:flutter/material.dart';

import '../data/library.dart';
import '../data/models.dart';
import '../data/words.dart';
import 'app.dart';
import 'collection_page.dart';
import 'common.dart';
import 'look.dart';
import 'settings_page.dart' show mb;
import 'shelf_page.dart';
import 'top_bar.dart';

class LibraryPage extends StatelessWidget {
  const LibraryPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    return SafeArea(
      bottom: false,
      child: DefaultTabController(
        length: 5,
        child: Column(
          children: [
            const TopBar(),
            TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: [
                Tab(text: tr('nav-playlists')),
                Tab(text: tr('nav-liked-songs')),
                Tab(text: tr('settings-downloads')),
                Tab(text: tr('settings-saved')),
                Tab(text: tr('nav-history')),
              ],
            ),
            Expanded(
              child: ListenableBuilder(
                listenable: Listenable.merge([s.library, s.downloads]),
                builder: (context, _) => TabBarView(
                  children: [
                    _playlists(context, s),
                    _songs(
                      s.library.liked,
                      tr('nav-liked-songs'),
                      Lucide.heart,
                      tr('nav-empty'),
                      remove: (tr('ui-unlike'), s.library.toggleLike),
                    ),
                    _downloads(s),
                    s.library.saved.isEmpty
                        ? Notice(icon: Icons.bookmark_add_outlined, text: tr('nav-empty'))
                        : ListView(children: [for (final c in s.library.saved) CollectionTile(c)]),
                    _songs(s.library.recent, tr('nav-history'), Lucide.history, tr('nav-empty')),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _playlists(BuildContext context, Services s) => ListView(
    children: [
      ListTile(
        leading: const SizedBox.square(dimension: 52, child: Icon(Lucide.plus)),
        title: Text(tr('ui-new-playlist')),
        onTap: () async {
          final name = await askName(context, tr('ui-new-playlist'));
          if (name != null) s.library.newPlaylist(name);
        },
      ),
      for (final p in s.library.playlists)
        ListTile(
          leading: Cover(p.tracks.firstOrNull?.art(120), size: 52),
          title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(songCount(p.tracks.length)),
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => OwnPlaylistPage(playlist: p))),
        ),
    ],
  );

  Widget _downloads(Services s) {
    final d = s.downloads;
    final now = d.now;
    final tracks = d.tracks;
    return Column(
      children: [
        if (now != null)
          ListTile(
            leading: Cover(now.art(120), size: 44),
            title: Text(now.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: LinearProgressIndicator(value: d.progress),
            ),
            trailing: d.waiting.isEmpty ? null : Text('+${d.waiting.length}'),
          ),
        Expanded(
          child: _songs(
            tracks,
            tr('settings-downloads'),
            Lucide.download,
            tr('nav-empty'),
            subtitle: mb(d.bytes),
            remove: (tr('own-remove-download'), (t) => d.remove(t)),
          ),
        ),
      ],
    );
  }

  Widget _songs(
    List<Track> tracks,
    String title,
    IconData icon,
    String empty, {
    String subtitle = '',
    (String, void Function(Track))? remove,
  }) => tracks.isEmpty
      ? Notice(icon: icon, text: empty)
      : Padding(
          padding: const EdgeInsets.only(top: 20),
          child: TrackList(
            tracks: tracks,
            title: title,
            kind: tr('transfer-playlist'),
            by: subtitle,
            icon: icon,
            remove: remove,
          ),
        );
}

class OwnPlaylistPage extends StatelessWidget {
  const OwnPlaylistPage({super.key, required this.playlist});
  final OwnPlaylist playlist;

  @override
  Widget build(BuildContext context) {
    final library = Services.of(context).library;
    return ListenableBuilder(
      listenable: library,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          actions: [
            PopupMenuButton<VoidCallback>(
              tooltip: tr('ui-options'),
              onSelected: (act) => act(),
              itemBuilder: (_) => [
                PopupMenuItem(value: () => _rename(context), child: Text(tr('ui-edit'))),
                PopupMenuItem(value: () => _delete(context), child: Text(tr('dialog-delete-playlist'))),
              ],
            ),
          ],
        ),
        body: playlist.tracks.isEmpty
            ? Notice(icon: Lucide.listPlus, text: tr('nav-empty'))
            : TrackList(
                tracks: List.of(playlist.tracks),
                title: playlist.name,
                kind: tr('transfer-playlist'),
                art: playlist.tracks.first.art(500),
                onMove: (from, to) => library.moveIn(playlist, from, to),
                remove: (tr('ui-remove-playlist'), (t) => library.removeFrom(playlist, t)),
              ),
      ),
    );
  }

  Future<void> _rename(BuildContext context) async {
    final library = Services.of(context).library;
    final name = await askName(context, tr('dialog-edit-playlist'), playlist.name);
    if (name != null) library.rename(playlist, name);
  }

  Future<void> _delete(BuildContext context) async {
    final library = Services.of(context).library;
    final navigator = Navigator.of(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('dialog-delete-playlist-title')),
        content: Text(playlist.name),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('ui-cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('ui-delete'))),
        ],
      ),
    );
    if (sure != true) return;
    navigator.pop();
    library.deletePlaylist(playlist);
  }
}
