// What home and the queue become for two different listeners.
// Run: flutter test --run-skipped test/live_for_you_test.dart
@Skip('asks the live service')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_mobile/data/for_you.dart';
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/data/music_api.dart';
import 'package:music_mobile/data/taste.dart';
import 'package:music_mobile/data/words.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('two listeners', () async {
    HttpOverrides.global = null;
    await useLanguage('en-US');
    for (final likes in [
      ['Kesariya Arijit Singh', 'Tum Hi Ho Arijit Singh', 'Raataan Lambiyan Jubin'],
      ['Blinding Lights The Weeknd', 'Levitating Dua Lipa', 'As It Was Harry Styles'],
    ]) {
      SharedPreferences.setMockInitialValues({});
      final api = MusicApi();
      final taste = Taste(await SharedPreferences.getInstance());
      for (final q in likes) {
        taste.heard((await api.search(q, SearchKind.songs)).tracks.first, 1);
      }
      final watch = Stopwatch()..start();
      final feed = await ForYou(api, taste).home();
      stdout.writeln('== $likes: ${watch.elapsedMilliseconds} ms');
      for (final s in feed.shelves) {
        stdout.writeln(
          '  [${s.strap ?? ''}] ${s.title} (${s.tracks.length + s.collections.length}): ${[...s.tracks.take(4).map((t) => '${t.title} / ${t.artist}'), ...s.collections.take(4).map((c) => c.title)].join(' | ')}',
        );
      }
      final seed = taste.seeds(1).first;
      final queue = taste.rank([await api.radio(seed.id)], without: {seed.id});
      stdout.writeln('  queue after ${seed.title}: ${queue.take(12).map((t) => '${t.title} / ${t.artist}').join(' | ')}');
    }
  }, timeout: const Timeout(Duration(seconds: 60)));
}
