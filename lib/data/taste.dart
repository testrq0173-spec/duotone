import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'load_log.dart';
import 'models.dart';

/// How a song went with the listener so far.
class Heard {
  Heard(this.track, this.at, {this.plays = 0, this.skips = 0});
  final Track track;

  /// The last time, in ms.
  int at;
  double plays;
  double skips;
}

/// What the listener likes, from what they play through, skip and like. It stays on this
/// phone. The PC app has the same in `src/taste.rs`.
class Taste extends ChangeNotifier {
  Taste(this._prefs, {this.liked = _none, List<Track> recent = const [], DateTime Function()? now, Random? random})
    : _now = now ?? DateTime.now,
      _random = random ?? Random() {
    final kept = _prefs.getString('taste');
    try {
      for (final j in jsonDecode(kept ?? '[]') as List) {
        final t = Track.fromJson(j['t'] as Map<String, dynamic>);
        _songs[t.id] = Heard(
          t,
          j['at'] as int,
          plays: (j['p'] as num).toDouble(),
          skips: (j['s'] as num).toDouble(),
        );
      }
    } catch (e) {
      noteLoad('taste: $e');
    }
    // From before it was kept: what was played lately is all there is to go by.
    if (kept == null) {
      final at = _now().millisecondsSinceEpoch;
      for (final (i, t) in recent.indexed) {
        if (!t.episode) _songs[t.id] = Heard(t, at - i * 3600 * 1000, plays: 1);
      }
    }
  }

  static List<Track> _none() => const [];

  final SharedPreferences _prefs;
  final DateTime Function() _now;
  final Random _random;

  /// The liked songs, the latest first.
  final List<Track> Function() liked;

  final _songs = <String, Heard>{};
  static const _most = 600;

  /// Goes up with everything learnt.
  int version = 0;

  bool get isEmpty => _songs.isEmpty && liked().isEmpty;

  /// Whether [t] is likely heard again: it's liked, or was heard through before.
  bool returnsTo(Track t) => (_songs[t.id]?.plays ?? 0) >= 1 || liked().any((l) => l.id == t.id);

  /// [t] was heard up to [part] of its length. [skipped]: the listener went on to the next.
  void heard(Track t, double part, {bool skipped = false}) {
    if (t.episode) return;
    final early = skipped && part < 0.35;
    if (!early && part < 0.35) return; // Something else was picked, which says little.
    final h = _songs[t.id] ??= Heard(t, 0);
    h.at = _now().millisecondsSinceEpoch;
    if (early) {
      h.skips += 1;
    } else {
      h.plays += part > 0.7 ? 1 : 0.5;
      // Skipped before, but not this time.
      h.skips = max(0, h.skips - 0.5);
    }
    if (_songs.length > _most) {
      final oldest = _songs.values.reduce((a, b) => a.at < b.at ? a : b);
      _songs.remove(oldest.track.id);
    }
    _changed();
  }

  /// A song was liked or unliked.
  void likesChanged() {
    version++;
    notifyListeners();
  }

  void _changed() {
    version++;
    _prefs.setString(
      'taste',
      jsonEncode([
        for (final h in _songs.values) {'t': h.track, 'at': h.at, 'p': h.plays, 's': h.skips},
      ]),
    );
    notifyListeners();
  }

  double _fade(int at, double halfDays) =>
      pow(0.5, max(0, _now().millisecondsSinceEpoch - at) / (halfDays * 86400000)).toDouble();

  static List<String> names(String artists) => [
    for (final n in artists.toLowerCase().split(RegExp(r',|&| • ')))
      if (n.trim().isNotEmpty) n.trim(),
  ];

  Map<String, double> _artists = const {};
  int _artistsOf = -1;

  /// From -1 (always skipped) to 1 (a favorite), by name in lower case.
  Map<String, double> get _affinity {
    if (_artistsOf == version) return _artists;
    final sum = <String, double>{};
    void add(Track t, double v) {
      for (final (i, n) in names(t.artist).indexed) {
        sum[n] = (sum[n] ?? 0) + (i == 0 ? v : v / 2);
      }
    }

    for (final h in _songs.values) {
      add(h.track, (min(h.plays, 5) - 1.5 * h.skips) * _fade(h.at, 21));
    }
    for (final (i, t) in liked().take(300).indexed) {
      add(t, 2 / (1 + i / 50));
    }
    _artistsOf = version;
    return _artists = sum.map((n, v) => MapEntry(n, v / (v.abs() + 3)));
  }

  /// How much the listener takes to [artists], the names in a song's or card's line.
  double likes(String artists) {
    final all = _affinity;
    final found = [for (final n in names(artists)) ?all[n]];
    return found.isEmpty ? 0 : found.reduce((a, b) => a.abs() > b.abs() ? a : b);
  }

  /// Songs to look for others from, each by another artist: the favorite of late, and some
  /// more by chance, so it isn't the same every time.
  List<Track> seeds(int count) {
    final score = <String, (Track, double)>{};
    for (final h in _songs.values) {
      score[h.track.id] = (h.track, (min(h.plays, 4) - 2 * h.skips) * _fade(h.at, 7));
    }
    for (final (i, t) in liked().take(100).indexed) {
      score[t.id] = (t, (score[t.id]?.$2 ?? 0) + 1.5 / (1 + i / 15));
    }
    final best = score.values.where((s) => s.$2 > 0).toList()..sort((a, b) => b.$2.compareTo(a.$2));
    final by = <String>{};
    final pool = [
      for (final s in best)
        if (by.add(names(s.$1.artist).firstOrNull ?? s.$1.id)) s,
    ].take(12).toList();
    final out = <Track>[];
    while (out.length < count && pool.isNotEmpty) {
      var at = _random.nextDouble() * pool.fold(0.0, (sum, s) => sum + s.$2);
      var i = 0;
      if (out.isNotEmpty) {
        while (i < pool.length - 1 && (at -= pool[i].$2) > 0) {
          i++;
        }
      }
      out.add(pool.removeAt(i).$1);
    }
    return out;
  }

  /// One list from [lists], each in the order its source thinks best and the first counting
  /// most: songs in several of them, by artists the listener likes, come first; skipped
  /// and just heard ones are left out, and an artist doesn't come twice in a row if there's
  /// another.
  List<Track> rank(List<List<Track>> lists, {Set<String> without = const {}, int most = 25}) {
    final now = _now().millisecondsSinceEpoch;
    final favorites = {for (final t in liked()) t.id};
    final score = <String, double>{};
    final songs = <String, Track>{};
    for (final (n, list) in lists.indexed) {
      for (final (i, t) in list.indexed) {
        if (without.contains(t.id)) continue;
        songs[t.id] ??= t;
        score[t.id] = (score[t.id] ?? 0) + (n == 0 ? 1 : 0.7) / (1 + i / 12);
      }
    }
    final late = <Track>[];
    for (final t in songs.values.toList()) {
      final h = _songs[t.id];
      var s = score[t.id]! + 0.6 * likes(t.artist) + (favorites.contains(t.id) ? 0.25 : 0);
      if (h != null) {
        final hours = (now - h.at) / 3600000;
        if (h.skips > h.plays || hours < 4) {
          songs.remove(t.id);
          if (h.skips <= h.plays) late.add(t);
          continue;
        }
        if (hours < 48) s -= 0.4;
      }
      score[t.id] = s;
    }
    final out = <Track>[];
    final left = songs.values.toList();
    final times = <String, int>{};
    String first(Track t) => names(t.artist).firstOrNull ?? t.id;
    while (out.length < most && left.isNotEmpty) {
      Track? best;
      var top = double.negativeInfinity;
      for (final t in left) {
        final a = first(t);
        var s = score[t.id]! - 0.08 * (times[a] ?? 0);
        if (out.isNotEmpty && first(out.last) == a) s -= 0.8;
        if (out.length > 1 && first(out[out.length - 2]) == a) s -= 0.3;
        if (s > top) (best, top) = (t, s);
      }
      left.remove(best);
      out.add(best!);
      times.update(first(best), (n) => n + 1, ifAbsent: () => 1);
    }
    // Better a song again than none.
    if (out.length < 5) out.addAll(late.take(most - out.length));
    return out;
  }

  /// Rows, and the cards in them, with the listener's artists first; else as they were.
  List<Shelf> order(List<Shelf> shelves) {
    List<T> sorted<T>(List<T> all, double Function(T) by) {
      final marked = [for (final (i, x) in all.indexed) (i, x, by(x))];
      marked.sort((a, b) => (b.$3 - a.$3).abs() > 0.05 ? b.$3.compareTo(a.$3) : a.$1.compareTo(b.$1));
      return [for (final m in marked) m.$2];
    }

    double of(Shelf s) {
      final all = [
        for (final c in s.collections.take(10)) likes('${c.title}, ${c.subtitle}'),
        for (final t in s.tracks.take(10)) likes(t.artist),
      ];
      return all.isEmpty ? 0 : all.reduce((a, b) => a + b) / all.length;
    }

    return sorted([
      for (final s in shelves)
        Shelf(
          title: s.title,
          strap: s.strap,
          more: s.more,
          tracks: sorted(s.tracks, (t) => likes(t.artist)),
          collections: sorted(s.collections, (c) => likes('${c.title}, ${c.subtitle}')),
        ),
    ], of);
  }
}
