import 'load_log.dart';
import 'models.dart';
import 'music_api.dart';
import 'taste.dart';
import 'words.dart';

/// Home for this listener: YouTube Music's own suggestions around the songs they like,
/// before the rows it shows everyone, which come in the order of their taste.
class ForYou {
  ForYou(this._api, this._taste);
  final MusicApi _api;
  final Taste _taste;

  Future<HomeFeed> home() async {
    Object? wrong;
    final everyone = _api.home().then<HomeFeed?>(
      (f) => f,
      onError: (Object e) {
        wrong = e;
        return null;
      },
    );
    final mine = await _mine().catchError((Object e) {
      noteLoad('for you: $e');
      return const <Shelf>[];
    });
    final feed = await everyone;
    if (feed == null && mine.isEmpty) throw wrong!;
    final all = HomeFeed(feed?.chips ?? const [], [...mine, ..._taste.order(feed?.shelves ?? const [])]);
    // Not half a page over a whole one.
    if (feed != null) await _api.keepHome(all);
    return all;
  }

  Future<List<Shelf>> _mine() async {
    final seeds = _taste.seeds(4);
    if (seeds.isEmpty) return const [];
    Future<List<T>> or<T>(Future<List<T>> f) => f.catchError((Object e) {
      noteLoad('for you: $e');
      return <T>[];
    });
    final related = Future.wait([for (final t in seeds) or(_api.related(t.id))]);
    final radios = Future.wait([for (final t in seeds.take(2)) or(_api.radio(t.id))]);
    final pages = Future.wait([
      for (final t in seeds.take(2))
        if (t.artistId case final id?) or(_api.artist(id).then((a) => a.shelves)),
    ]);
    final (near, lists, artists) = (await related, await radios, await pages);

    Shelf? row(List<Shelf> of, Kind k) => of.where((s) => s.collections.firstOrNull?.kind == k).firstOrNull;
    List<Track> songs(List<Shelf> of) => of.where((s) => s.tracks.isNotEmpty).firstOrNull?.tracks ?? const [];

    final out = <Shelf>[];
    final picks = _taste.rank([...lists, for (final n in near) songs(n)], most: 20);
    if (picks.isNotEmpty) out.add(Shelf(title: tr('nav-quick-picks'), tracks: picks));
    final shown = {for (final t in picks) t.id};

    // "You might also like", under the song it's for.
    final because = [
      for (final (i, n) in near.take(2).indexed)
        if (n.where((s) => s.tracks.isNotEmpty).firstOrNull case final s?)
          Shelf(title: s.title, strap: seeds[i].title, tracks: _taste.rank([s.tracks], without: shown, most: 16)),
    ];
    Shelf? mixed(Kind k, List<List<Collection>> first) {
      final rows = [for (final n in near) ?row(n, k)];
      final cards = _inTurn([...first, for (final r in rows) r.collections]).take(14).toList();
      return cards.isEmpty || rows.isEmpty ? null : Shelf(title: rows.first.title, collections: cards);
    }

    // YouTube Music's own playlists with these artists, before anyone's.
    final official = [
      for (final page in artists)
        [
          for (final s in page)
            for (final c in s.collections)
              if (c.browseId.startsWith('VLRDCLAK')) c,
        ],
    ];
    final albums = [for (final n in near.take(2)) ?row(n, Kind.album)];
    for (final s in [
      mixed(Kind.playlist, official),
      because.firstOrNull,
      mixed(Kind.artist, const []),
      albums.firstOrNull,
      because.elementAtOrNull(1),
      albums.elementAtOrNull(1),
    ]) {
      if (s != null && (s.tracks.length > 3 || s.collections.isNotEmpty)) out.add(s);
    }
    return out;
  }

  /// The first of each, then the second of each, and so on, everything once.
  static List<Collection> _inTurn(List<List<Collection>> lists) {
    final seen = <String>{};
    return [
      for (var i = 0; lists.any((l) => i < l.length); i++)
        for (final l in lists)
          if (i < l.length && seen.add(l[i].browseId)) l[i],
    ];
  }
}
