// Whether many songs, and home, load for several visitors, and what is said when not.
// Run: flutter test --run-skipped test/live_many_test.dart
@Skip('asks the live service')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/data/music_api.dart';

/// Null when the song's sound comes up to its end, else what was wrong.
Future<String?> _plays(http.Client c, AudioStream s) async {
  final headers = {'User-Agent': s.userAgent};
  if (!s.hls) {
    for (final at in [0, 1300000, (s.size ?? 2) - 2]) {
      if (s.size != null && at + 1 >= s.size!) continue;
      final r = await c.get(s.url, headers: {...headers, 'Range': 'bytes=$at-${at + 1}'});
      if (r.statusCode != 206) return 'file ${r.statusCode} at $at of ${s.size}';
    }
    return null;
  }
  final list = await c.get(s.url, headers: headers);
  if (list.statusCode != 200) return 'HLS list ${list.statusCode}';
  final parts = const LineSplitter().convert(list.body).where((l) => l.isNotEmpty && !l.startsWith('#')).toList();
  if (parts.isEmpty) return 'HLS list empty';
  for (final p in {parts.first, parts.last}) {
    final r = await c.get(s.url.resolve(p), headers: headers);
    if (r.statusCode != 200) return 'HLS part ${r.statusCode}';
  }
  return null;
}

void main() {
  test('many songs', () async {
    HttpOverrides.global = null;
    final client = http.Client();
    final watch = Stopwatch()..start();
    final first = MusicApi();
    final songs = <String, Track>{};
    final home = await first.home();
    for (final s in home.shelves) {
      for (final t in s.tracks) {
        songs[t.id] = t;
      }
    }
    await Future.wait([
      for (final q in ['Arijit Singh', 'Punjabi hits', 'Garba songs', 'Taylor Swift', 'bhajan', 'kids rhymes'])
        for (final kind in [SearchKind.songs, SearchKind.videos])
          first.search(q, kind).then((r) {
            for (final t in r.tracks.take(5)) {
              songs[t.id] = t;
            }
          }),
    ]);
    stdout.writeln('home: ${home.shelves.length} rows; ${songs.length} songs, ${watch.elapsedMilliseconds} ms');
    final wrong = <String, int>{};
    var ok = 0;
    final all = songs.values.toList();
    await Future.wait([
      for (var v = 0; v < 4; v++)
        () async {
          final api = MusicApi();
          try {
            final h = await api.home();
            if (h.shelves.length < 3) stdout.writeln('visitor $v: home has ${h.shelves.length} rows');
          } catch (e) {
            stdout.writeln('visitor $v: home: $e');
          }
          for (var i = v; i < all.length && watch.elapsed.inSeconds < 45; i += 4) {
            String? why;
            try {
              why = await _plays(client, await api.stream(all[i].id));
            } catch (e) {
              why = '$e';
            }
            if (why == null) {
              ok++;
            } else {
              wrong[why] = (wrong[why] ?? 0) + 1;
              stdout.writeln('visitor $v: ${all[i].title} ${all[i].id}: $why');
            }
          }
        }(),
    ]);
    stdout.writeln('played $ok, $wrong, of ${all.length} in ${watch.elapsed.inSeconds} s');
  }, timeout: const Timeout(Duration(seconds: 100)));
}
