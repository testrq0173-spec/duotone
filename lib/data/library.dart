import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../player/jam.dart' show isVideoId, jamTrack, peerTrack;
import 'models.dart';

/// Liked and recently played songs, playlists, saved albums and artists, and past
/// searches, kept on this phone.
///
/// Likes and playlists can be the same on the listener's other devices (`Connect`). Each
/// like, playlist and song in one has the time it last changed, and of two versions the
/// later stands. What's taken away stays as a note of when, or another device would bring
/// it back. The PC's end, which this has to agree with, is `src/shared.rs` there.
class Library extends ChangeNotifier {
  Library(this._prefs)
    : _recent = _read(_prefs, 'recent', Track.fromJson),
      _saved = _read(_prefs, 'saved', Collection.fromJson),
      _searches = _prefs.getStringList('searches') ?? [] {
    _load();
  }

  final SharedPreferences _prefs;
  final List<Track> _recent;
  final List<Collection> _saved;
  final List<String> _searches;

  /// What was liked, by id, and the playlists, deleted ones too.
  final _likes = <String, Mark>{};
  final _lists = <String, OwnPlaylist>{};
  List<Track> _liked = const [];
  List<OwnPlaylist> _playlists = const [];

  /// The latest time anything here has: a change made here is later, whatever the clock says.
  int _last = 0;

  /// Told what was changed here, for the other devices.
  void Function(Map<String, dynamic> changes)? onNews;

  /// Told of a song liked or unliked here.
  void Function(Track t, bool on)? onLike;

  List<Track> get liked => List.unmodifiable(_liked);
  List<Track> get recent => List.unmodifiable(_recent);
  List<OwnPlaylist> get playlists => List.unmodifiable(_playlists);
  List<Collection> get saved => List.unmodifiable(_saved);
  List<String> get searches => List.unmodifiable(_searches);

  bool isLiked(Track t) => _likes[t.id]?.track != null;

  void toggleLike(Track t) {
    final on = !isLiked(t);
    _likes[t.id] = Mark(_now(), on ? t : null);
    _changed(likes: [t.id]);
    onLike?.call(t, on);
  }

  bool isSaved(Collection c) => _saved.contains(c);

  void toggleSaved(Collection c) {
    if (!_saved.remove(c)) _saved.insert(0, c);
    _prefs.setString('saved', jsonEncode([for (final c in _saved) c.toJson()]));
    notifyListeners();
  }

  OwnPlaylist newPlaylist(String name, [List<Track> tracks = const []]) {
    final at = _now();
    final p = OwnPlaylist(id: '$at${Random().nextInt(1 << 24).toRadixString(16)}', name: name, at: at);
    for (final t in tracks) {
      p.songs.putIfAbsent(t.id, () => Mark(_now(), t));
    }
    p._tidy();
    _lists[p.id] = p;
    _changed(lists: [p]);
    return p;
  }

  /// False if the song is in it already.
  bool addTo(OwnPlaylist p, Track t) {
    if (p.songs[t.id]?.track != null) return false;
    _set(p, () => p.songs[t.id] = Mark(_now(), t));
    return true;
  }

  void removeFrom(OwnPlaylist p, Track t) => _set(p, () => p.songs[t.id] = Mark(_now(), null));

  void moveIn(OwnPlaylist p, int from, int to) => _set(p, () {
    p._order.insert(to, p._order.removeAt(from));
    p.ordered = _now();
  });

  void rename(OwnPlaylist p, String name) => _set(p, () {
    p
      ..name = name
      ..named = _now();
  });

  void deletePlaylist(OwnPlaylist p) => _set(p, () {
    p
      ..gone = true
      ..named = _now()
      ..songs.clear();
  });

  void _set(OwnPlaylist p, void Function() change) {
    if (p.gone) return;
    change();
    p._tidy();
    _changed(lists: [p]);
  }

  int _now() => _last = max(_last + 1, DateTime.now().millisecondsSinceEpoch);

  void _changed({List<String> likes = const [], List<OwnPlaylist> lists = const []}) {
    _keep();
    onNews?.call({
      'likes': {for (final id in likes) id: _likes[id]!.toJson(jamTrack)},
      'lists': {for (final p in lists) p.id: p.toJson(jamTrack)},
    });
  }

  void _keep() {
    _sort();
    _prefs.setString(
      'shared',
      jsonEncode({
        'likes': {for (final e in _likes.entries) e.key: e.value.toJson((t) => t.toJson())},
        'lists': {for (final p in _lists.values) p.id: p.toJson((t) => t.toJson())},
      }),
    );
    notifyListeners();
  }

  void _sort() {
    int by(int a, int b, String x, String y) => a != b ? b.compareTo(a) : x.compareTo(y);
    final all = _likes.entries.where((e) => e.value.track != null).toList()
      ..sort((a, b) => by(a.value.at, b.value.at, a.key, b.key));
    _liked = [for (final e in all) e.value.track!];
    _playlists = _lists.values.where((p) => !p.gone).toList()..sort((a, b) => by(a.made, b.made, a.id, b.id));
  }

  void _load() {
    try {
      if (_prefs.getString('shared') case final String kept) {
        final j = jsonDecode(kept) as Map<String, dynamic>;
        for (final MapEntry(:key, :value) in (j['likes'] as Map<String, dynamic>).entries) {
          _likes[key] = Mark.fromJson(value as Map<String, dynamic>, Track.fromJson)!;
        }
        for (final MapEntry(:key, :value) in (j['lists'] as Map<String, dynamic>).entries) {
          _lists[key] = OwnPlaylist.fromJson(key, value as Map<String, dynamic>, Track.fromJson);
        }
      } else {
        _bringOver();
      }
    } catch (e) {
      debugPrint('library: $e');
    }
    _last = [
      0,
      for (final m in _likes.values) m.at,
      for (final p in _lists.values) ...[p.named, p.ordered, for (final m in p.songs.values) m.at],
    ].reduce(max);
    _sort();
  }

  /// From versions before 1.2, which had no times: in the order they were.
  void _bringOver() {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final (i, t) in _read(_prefs, 'liked', Track.fromJson).indexed) {
      _likes[t.id] = Mark(now - i, t);
    }
    final old = _read(_prefs, 'playlists', (j) => j);
    for (final (i, j) in old.indexed) {
      final p = OwnPlaylist(id: '${j['id']}', name: '${j['name']}', at: now - i);
      for (final (n, t) in (j['tracks'] as List).indexed) {
        final track = Track.fromJson(t as Map<String, dynamic>);
        p.songs[track.id] = Mark(now - i + n, track);
      }
      _lists[p.id] = p.._tidy();
    }
  }

  // ---- The same on other devices

  static String _sum(Iterable<String> parts) =>
      sha256.convert(utf8.encode(parts.join())).toString().substring(0, 32);

  static Iterable<String> _marks(Map<String, Mark> m) => [
    for (final id in m.keys.toList()..sort()) '$id ${m[id]!.at} ${m[id]!.track == null ? 0 : 1}\n',
  ];

  static String _sumOf(OwnPlaylist p) => _sum([
    '${p.made} ${p.named} ${p.ordered} ${p.gone ? 1 : 0}\n${p._order.join(' ')}\n',
    ..._marks(p.songs),
  ]);

  /// What this library has, in short: two that say the same are the same.
  Map<String, dynamic> have() => {
    'likes': _sum(_marks(_likes)),
    'lists': {for (final p in _lists.values) p.id: _sumOf(p)},
  };

  /// What one that has [theirs] could lack, in parts no message is too long for.
  List<Map<String, dynamic>> beyond(Map<String, dynamic> theirs) {
    final has = theirs['lists'] is Map ? theirs['lists'] as Map : const {};
    return parts({
      'likes': {
        if (theirs['likes'] != _sum(_marks(_likes)))
          for (final e in _likes.entries) e.key: e.value.toJson(jamTrack),
      },
      'lists': {
        for (final p in _lists.values)
          if (has[p.id] != _sumOf(p)) p.id: p.toJson(jamTrack),
      },
    });
  }

  static const _atOnce = 400;

  static List<Map<String, dynamic>> parts(Map<String, dynamic> all) {
    final out = <Map<String, dynamic>>[];
    final likes = (all['likes'] as Map<String, dynamic>).entries.toList();
    for (var i = 0; i < likes.length; i += _atOnce) {
      out.add({'likes': Map.fromEntries(likes.skip(i).take(_atOnce)), 'lists': <String, dynamic>{}});
    }
    var part = <String, dynamic>{};
    var n = 0;
    for (final MapEntry(:key, :value) in (all['lists'] as Map<String, dynamic>).entries) {
      final songs = ((value as Map)['songs'] as Map).length;
      if (n > 0 && n + songs > _atOnce) {
        out.add({'likes': <String, dynamic>{}, 'lists': part});
        part = {};
        n = 0;
      }
      n += songs + 1;
      part[key] = value;
    }
    if (part.isNotEmpty) out.add({'likes': <String, dynamic>{}, 'lists': part});
    return out;
  }

  /// Another device could send anything.
  static Map<String, Mark> _clean(Object? marks) => {
    if (marks is Map<String, dynamic>)
      for (final MapEntry(:key, :value) in marks.entries.take(10000))
        if (isVideoId(key) && value is Map<String, dynamic>)
          if (Mark.fromJson(value, peerTrack) case final m? when m.track == null || m.track!.id == key) key: m,
  };

  static Map<String, Mark> _join(Map<String, Mark> ours, Map<String, Mark> theirs) {
    final news = <String, Mark>{};
    for (final MapEntry(:key, value: m) in theirs.entries) {
      final o = ours[key];
      // The later stands; of two at once, the one that's still there.
      if (o == null || m.at > o.at || m.at == o.at && m.track != null && o.track == null) {
        ours[key] = news[key] = m;
      }
    }
    return news;
  }

  /// Takes in what another device has, and gives what that changed here.
  Map<String, dynamic>? takeIn(Map<String, dynamic> theirs) {
    final likes = _join(_likes, _clean(theirs['likes']));
    final lists = <OwnPlaylist>[];
    final all = theirs['lists'];
    for (final MapEntry(:key, :value) in (all is Map<String, dynamic> ? all : const <String, dynamic>{}).entries) {
      if (!RegExp(r'^[A-Za-z0-9]{1,40}$').hasMatch(key) || value is! Map<String, dynamic>) continue;
      final p = OwnPlaylist.fromJson(key, {...value, 'songs': const <String, dynamic>{}}, peerTrack)
        ..songs.addAll(_clean(value['songs']))
        .._order = [for (final id in (value['order'] as List? ?? const []).take(10000)) '$id']
        ..name = _plain('${value['name']}')
        .._tidy();
      final o = _lists[key];
      if (o == null) {
        if (_lists.length >= 2000) continue;
        lists.add(_lists[key] = p);
        continue;
      }
      final was = _sumOf(o);
      o.made = min(o.made, p.made);
      if (_later((p.named, p.gone ? 1 : 0, p.name), (o.named, o.gone ? 1 : 0, o.name))) {
        o
          ..named = p.named
          ..gone = p.gone
          ..name = p.name;
      }
      _join(o.songs, p.songs);
      if (p.ordered > o.ordered || p.ordered == o.ordered && _after(p._order, o._order)) {
        o
          ..ordered = p.ordered
          .._order = p._order;
      }
      o._tidy();
      if (_sumOf(o) != was) lists.add(o);
    }
    if (likes.isEmpty && lists.isEmpty) return null;
    for (final m in likes.values) {
      _last = max(_last, m.at);
    }
    for (final p in lists) {
      _last = [_last, p.named, p.ordered, for (final m in p.songs.values) m.at].reduce(max);
    }
    _keep();
    return {
      'likes': {for (final e in likes.entries) e.key: e.value.toJson(jamTrack)},
      'lists': {for (final p in lists) p.id: p.toJson(jamTrack)},
    };
  }

  static String _plain(String s) {
    final t = s.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]'), '');
    return t.length > 200 ? String.fromCharCodes(t.runes.take(200)) : t;
  }

  static bool _later((int, int, String) a, (int, int, String) b) =>
      a.$1 != b.$1 ? a.$1 > b.$1 : (a.$2 != b.$2 ? a.$2 > b.$2 : a.$3.compareTo(b.$3) > 0);

  static bool _after(List<String> a, List<String> b) {
    for (var i = 0; i < a.length && i < b.length; i++) {
      final by = a[i].compareTo(b[i]);
      if (by != 0) return by > 0;
    }
    return a.length > b.length;
  }

  void played(Track t) {
    _recent
      ..remove(t)
      ..insert(0, t);
    if (_recent.length > 100) _recent.removeLast();
    _save('recent', _recent);
  }

  void searched(String q) {
    _searches
      ..remove(q)
      ..insert(0, q);
    if (_searches.length > 12) _searches.removeLast();
    _prefs.setStringList('searches', _searches);
    notifyListeners();
  }

  void forgetSearch(String q) {
    _searches.remove(q);
    _prefs.setStringList('searches', _searches);
    notifyListeners();
  }

  void _save(String key, List<Track> tracks) {
    _prefs.setString(key, jsonEncode([for (final t in tracks) t.toJson()]));
    notifyListeners();
  }

  static List<T> _read<T>(SharedPreferences p, String key, T Function(Map<String, dynamic>) parse) {
    try {
      return [for (final j in jsonDecode(p.getString(key) ?? '[]') as List) parse(j as Map<String, dynamic>)];
    } catch (e) {
      debugPrint('library: $key: $e');
      return [];
    }
  }
}

/// A song liked, or in a playlist, since [at] (ms since 1970); without its track, no longer.
class Mark {
  const Mark(this.at, this.track);
  final int at;
  final Track? track;

  Map<String, dynamic> toJson(Map<String, dynamic> Function(Track) write) => {
    'at': at,
    if (track case final t?) 'track': write(t),
  };

  static Mark? fromJson(Map<String, dynamic> j, Track? Function(Map<String, dynamic>) read) {
    final (at, t) = (j['at'], j['track']);
    if (at is! int || at < 0) return null;
    if (t == null) return Mark(at, null);
    final track = t is Map<String, dynamic> ? read(t) : null;
    return track == null ? null : Mark(at, track);
  }
}

/// A playlist of the listener's own.
class OwnPlaylist {
  OwnPlaylist({required this.id, required this.name, required int at}) : made = at, named = at, ordered = at;

  final String id;
  String name;

  /// When it was made, named (or deleted: [gone]) and put in order.
  int made, named, ordered;
  bool gone = false;
  final songs = <String, Mark>{};
  List<String> _order = [];

  /// Its songs, in order.
  List<Track> tracks = const [];

  /// Songs the order lacks go last, the first added first; ones no longer there go.
  void _tidy() {
    final seen = <String>{};
    _order = [
      for (final id in _order)
        if (songs[id]?.track != null && seen.add(id)) id,
    ];
    final rest = [
      for (final e in songs.entries)
        if (e.value.track != null && !seen.contains(e.key)) e,
    ]..sort((a, b) => a.value.at != b.value.at ? a.value.at.compareTo(b.value.at) : a.key.compareTo(b.key));
    _order.addAll([for (final e in rest) e.key]);
    tracks = List.unmodifiable([for (final id in _order) songs[id]!.track!]);
  }

  Map<String, dynamic> toJson(Map<String, dynamic> Function(Track) write) => {
    'name': name,
    'made': made,
    'named': named,
    'ordered': ordered,
    'gone': gone,
    'order': [..._order],
    'songs': {for (final e in songs.entries) e.key: e.value.toJson(write)},
  };

  factory OwnPlaylist.fromJson(String id, Map<String, dynamic> j, Track? Function(Map<String, dynamic>) read) {
    int time(String k) => j[k] is int ? max(0, j[k] as int) : 0;
    final p = OwnPlaylist(id: id, name: '${j['name']}', at: time('made'))
      ..named = time('named')
      ..ordered = time('ordered')
      ..gone = j['gone'] == true;
    for (final MapEntry(:key, :value) in (j['songs'] as Map<String, dynamic>? ?? const {}).entries) {
      final m = Mark.fromJson(value as Map<String, dynamic>, read);
      if (m != null) p.songs[key] = m;
    }
    if (p.songs.isNotEmpty) p._order = [for (final id in j['order'] as List) '$id'];
    return p.._tidy();
  }
}
