// What the kept pages save. Run: flutter test --run-skipped test/live_cache_test.dart
@Skip('asks the live service')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/data/music_api.dart';
import 'package:music_mobile/data/page_cache.dart';

void main() {
  test('pages the first time, and again after a restart', () async {
    final folder = Directory.systemTemp.createTempSync('duotone_live');
    final api = MusicApi(pages: PageCache(folder));
    final home = await api.home();
    final lists = home.shelves.expand((s) => s.collections).toList();
    final covers = {
      for (final s in home.shelves) ...[for (final c in s.collections) c.artUrl, for (final t in s.tracks) t.artUrl],
    };
    stdout.writeln('home: ${covers.length} different covers');
    final list = lists.firstWhere((c) => c.kind == Kind.playlist);
    final found = await api.search('Arijit Singh', SearchKind.artists);
    final pages = <String, Future<Object?> Function(MusicApi)>{
      'playlist': (a) => a.collection(list),
      'artist': (a) => a.artist(found.collections.first.browseId),
      'charts': (a) => a.charts(),
      'moods': (a) => a.moods(),
      'search': (a) => a.search('kesariya', SearchKind.songs),
    };
    for (final MapEntry(key: name, value: open) in pages.entries) {
      final w = Stopwatch()..start();
      await open(api);
      final first = w.elapsedMilliseconds;
      await Future<void>.delayed(const Duration(milliseconds: 700));
      final later = MusicApi(pages: PageCache(folder));
      w.reset();
      final known = await later.known(() => open(later));
      stdout.writeln('$name: $first ms, then ${w.elapsedMilliseconds} ms');
      expect(known, isNotNull, reason: name);
    }
    final size = folder.listSync().whereType<File>().fold(0, (n, f) => n + f.lengthSync());
    stdout.writeln('${folder.listSync().length} pages in ${size >> 10} kB');
    folder.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 1)));
}
