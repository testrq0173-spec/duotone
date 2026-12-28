// Pictures of the screens with what YouTube Music has today, covers included:
// `flutter test --run-skipped --update-goldens test/live_shots_test.dart`.
@Skip('Needs the network')
library;

import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_mobile/data/settings.dart';
import 'package:music_mobile/data/words.dart';
import 'package:music_mobile/ui/collection_page.dart';
import 'package:music_mobile/data/library.dart';
import 'package:music_mobile/data/lyrics.dart';
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/data/music_api.dart';
import 'package:music_mobile/ui/app.dart';
import 'package:music_mobile/ui/backdrop.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

class _Today extends FakeApi {
  _Today(this.feed, this.releases, this.tracks, this.info);
  final List<Track> tracks;
  final CollectionInfo info;
  @override
  Future<List<Track>> collection(Collection c) async => tracks;
  @override
  CollectionInfo? about(Collection c) => info;
  final HomeFeed feed;
  final List<Shelf> releases;
  @override
  Future<HomeFeed> home([String? params]) async => feed;
  @override
  Future<List<Shelf>> newReleases() async => releases;
}

class _Words extends LyricsApi {
  _Words(this.words);
  final Lyrics? words;
  @override
  Future<Lyrics?> of(Track t, {String? source}) async => words;
}

void main() {
  setUpAll(loadFonts);

  testWidgets('today', (tester) async {
    HttpOverrides.global = null;
    final folder = Directory.systemTemp.createTempSync('duotone_shots').path;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => folder,
    );
    tester.view
      ..physicalSize = const Size(780, 1688)
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    useFakeAudio();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    // Fetched first: a widget test's own clock would hold the answers up.
    final (api, songs, words, list) = (await tester.runAsync(() async {
      final live = MusicApi(region: 'US');
      final feed = await live.home();
      final found = await live.search('Espresso Sabrina Carpenter', SearchKind.songs);
      final songs = found.tracks.take(5).toList();
      final words = await LyricsApi(plain: live.lyrics).of(songs.first);
      stdout.writeln('${feed.chips.map((c) => c.title)} ${feed.shelves.map((s) => '${s.strap}/${s.title}')}');
      stdout.writeln('lyrics: ${words?.source}, ${words?.lines.length} lines, by word: ${words?.byWord}');
      final releases = await live.newReleases();
      // The covers too, into the app's image cache.
      Future<void> load(String? url) async {
        if (url == null) return;
        final done = Completer<void>();
        void end() => done.isCompleted ? null : done.complete();
        CachedNetworkImageProvider(url)
            .resolve(ImageConfiguration.empty)
            .addListener(ImageStreamListener((_, _) => end(), onError: (_, _) => end()));
        await done.future.timeout(const Duration(seconds: 15), onTimeout: () {});
      }

      await Future.wait([
        load(songs.first.art(120)),
        load(songs.first.art(800)),
        for (final s in feed.shelves.take(3)) ...[
          for (final c in s.collections.take(3)) load(c.art(400)),
          for (final t in s.tracks.take(8)) load(t.art(s.collections.isEmpty ? 120 : 400)),
        ],
        for (final c in releases.first.collections.take(6)) load(c.art(400)),
      ]);
      const list = Collection(browseId: 'MPREb_4pL8gzRtw1p', title: 'Revival', subtitle: '');
      final tracks = await live.collection(list);
      final info = live.about(list)!;
      await load(sizedArt(info.artUrl, 600));
      return (_Today(feed, releases, tracks, info), songs, words, list);
    }))!;
    final library = Library(prefs);
    final made = await makePlayer(prefs, api: api, onPlayed: library.played);
    final s = services(made, prefs, library, words: _Words(words));
    await tester.pumpWidget(DuotoneApp(services: s));
    Future<void> wait(int seconds) async {
      for (var i = 0; i < seconds * 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    Future<void> shot(String n) => expectLater(find.byType(MaterialApp), matchesGoldenFile('shots/live_$n.png'));
    await tester.runAsync(() => made.player.playAll(songs));
    await wait(5);
    expect(
      Theme.of(tester.element(find.text(tr('settings-home')))).colorScheme.primary,
      isNot(Artwork.red),
      reason: "the app takes the song's color",
    );
    await shot('home');
    await tester.tap(find.text(made.player.current!.title).last);
    await wait(3);
    await shot('playing');
    await tester.tap(find.byTooltip(tr('settings-lyrics')));
    await wait(2);
    await tester.runAsync(() => made.player.seek(const Duration(seconds: 62)));
    await wait(2);
    await shot('lyrics');
    await tester.tap(find.byTooltip(tr('ui-close-now-playing')));
    await wait(1);
    await tester.tap(find.text(tr('nav-explore')));
    await wait(3);
    await shot('explore');
    s.settings.look = Look.light;
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator).last)
          .push(MaterialPageRoute<void>(builder: (_) => CollectionPage(collection: list))),
    );
    await wait(3);
    await shot('list_light');
    s.settings.look = Look.dark;
    await wait(1);
    await shot('list');
    await tester.runAsync(made.player.pause);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });
}
