import 'dart:async';

// The screens at phone size, with large text too, where a layout that doesn't fit fails.
// `flutter test --update-goldens test/screens_test.dart` writes pictures of them.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_mobile/data/words.dart';
import 'package:music_mobile/data/library.dart';
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/ui/app.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

/// The lists that go down the page, not the rows across it.
final down = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down);

void main() {
  setUpAll(loadFonts);

  Future<Services> open(WidgetTester tester, {double text = 1, Size size = const Size(390, 844)}) async {
    tester.view
      ..physicalSize = size * 2
      ..devicePixelRatio = 2;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    useFakeAudio();
    SharedPreferences.setMockInitialValues({
      'searches': ['arijit singh', 'lofi'],
    });
    final api = FakeApi()
      ..more = [for (var i = 0; i < 15; i++) song('r$i', 'A song with quite a long name, number $i')]
      ..shelves = [
        Shelf(title: 'Song mixes', tracks: [for (var i = 0; i < 6; i++) song('h$i', 'Mix song number $i')]),
        const Shelf(
          title: 'Trending playlists',
          collections: [
            Collection(browseId: 'VL1', title: 'Hits', subtitle: 'Many artists'),
            Collection(browseId: 'VL2', title: 'A playlist name over two lines', subtitle: 'More artists'),
          ],
        ),
      ];
    final prefs = await SharedPreferences.getInstance();
    final library = Library(prefs);
    final made = await makePlayer(prefs, api: api, onPlayed: library.played);
    final all = services(made, prefs, library);
    await tester.pumpWidget(DuotoneApp(services: all));
    await step(tester);
    return all;
  }

  for (final (name, text) in [('', 1.0), ('_large_text', 1.6)]) {
    testWidgets('a listener can find, play and read along$name', (tester) async {
      final s = await open(tester, text: text);
      Future<void> shot(String n) async {
        if (autoUpdateGoldenFiles) await expectLater(find.byType(MaterialApp), matchesGoldenFile('shots/$n$name.png'));
      }

      expect(find.text('Song mixes'), findsOneWidget);
      await tester.tap(find.text('Mix song number 0'));
      await step(tester);
      expect(s.player.current!.id, 'h0');
      expect(s.player.tracks.length, 16, reason: 'songs like it follow');
      expect(find.text(tr('nav-listen-again')), findsOneWidget);
      await shot('home');

      await tester.tap(find.text(tr('nav-search-music')));
      await step(tester);
      expect(find.text('lofi'), findsOneWidget);
      await tester.tap(find.text('lofi'));
      await step(tester);
      expect(find.textContaining('number 3'), findsOneWidget);
      await shot('search');

      await tester.tap(find.byTooltip('Next'));
      await step(tester);
      expect(s.player.current!.id, 'r0');
      await tester.tap(find.text('Artist of r0').last);
      await step(tester);
      await tester.tap(find.byTooltip(tr('ui-like-song')));
      await step(tester);
      expect(s.library.liked.single.id, 'r0');
      await shot('playing');

      await tester.tap(find.byTooltip(tr('settings-lyrics')));
      await step(tester);
      expect(find.text('Line number 1 of the song'), findsOneWidget);
      expect(find.text('Translated line 1'), findsNothing);
      await tester.tap(find.byTooltip(tr('settings-translation')));
      await tester.tap(find.byTooltip(tr('settings-romanization')));
      await step(tester);
      expect(find.text('Translated line 1'), findsOneWidget);
      expect(find.text('Latin letters'), findsOneWidget);
      await shot('lyrics');
      // Its bar puts the cover back, with all the controls.
      await tester.tap(find.text('Artist of r0').last);
      await step(tester);
      expect(find.text('Line number 1 of the song'), findsNothing);

      await tester.tap(find.byTooltip(tr('ui-queue')));
      await step(tester);
      await shot('queue');
      await tester.tapAt(const Offset(200, 60));
      await step(tester);
      await tester.tap(find.byTooltip(tr('player-sleep-timer')));
      await step(tester);
      await tester.tap(find.text(tr('player-sleep-minutes', {'minutes': 15})));
      await step(tester);
      expect(s.player.sleepAt, isNotNull);
      s.player.sleepIn(null);

      await tester.tap(find.byTooltip(tr('ui-close-now-playing')));
      await step(tester);
      await tester.tap(find.text(tr('nav-library')));
      await step(tester);
      await tester.ensureVisible(find.text(tr('nav-liked-songs')));
      await tester.tap(find.text(tr('nav-liked-songs')));
      await step(tester);
      expect(find.text(tr('nav-liked-songs')), findsNWidgets(2));
      await shot('library');

      // Back to the tab, then from the search on it to its first page.
      await tester.tap(find.text(tr('settings-home')));
      await step(tester);
      await tester.tap(find.text(tr('settings-home')));
      await step(tester);
      await tester.scrollUntilVisible(find.text('Hits'), 200, scrollable: down.first);
      await tester.drag(find.text('Trending playlists'), const Offset(0, -400));
      await step(tester);
      await tester.tap(find.text('Hits'));
      await step(tester);
      expect(find.text(tr('ui-shuffle')), findsOneWidget);
      await shot('playlist');
      // Two songs picked are put in the queue together.
      final before = s.player.tracks.length;
      await tester.ensureVisible(find.text(tr('ui-select')));
      await tester.tap(find.text(tr('ui-select')));
      await step(tester);
      final rows = find.byIcon(Icons.circle_outlined).hitTestable();
      await tester.tap(rows.at(0));
      await step(tester);
      await tester.tap(find.byIcon(Icons.circle_outlined).hitTestable().at(0));
      await step(tester);
      expect(find.text(tr('ui-selected-count', {'count': 2})), findsOneWidget);
      await shot('selecting');
      await tester.tap(find.byTooltip(tr('ui-add-queue')));
      await step(tester);
      expect(s.player.tracks.length, before + 2);
      unawaited(s.player.pause());
      await step(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }
}
