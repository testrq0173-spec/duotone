// The screens at phone size, with large text too, where a layout that doesn't fit fails.
// `flutter test --update-goldens test/screens_test.dart` writes pictures of them.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_mobile/data/preset.dart';
import 'package:music_mobile/data/words.dart';
import 'package:music_mobile/data/library.dart';
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/ui/look.dart';
import 'package:music_mobile/ui/app.dart';
import 'package:music_mobile/ui/settings_page.dart';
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
    testWidgets('explore, artists, own playlists and settings$name', (tester) async {
      final s = await open(tester, text: text);
      Future<void> shot(String n) async {
        if (autoUpdateGoldenFiles) await expectLater(find.byType(MaterialApp), matchesGoldenFile('shots/$n$name.png'));
      }

      Future<void> tap(Finder f) async {
        await tester.tap(f);
        await step(tester);
      }

      await tap(find.text(tr('nav-explore')));
      await tester.ensureVisible(find.text(tr('nav-mood-genres')));
      await tap(find.text(tr('nav-mood-genres')));
      await tap(find.text('Bollywood'));
      expect(find.text('Trending playlists'), findsOneWidget);

      await tap(find.text(tr('nav-explore')));
      await tap(find.text(tr('nav-search-music')));
      await tester.enterText(find.byType(TextField), 'ari');
      await step(tester);
      await tap(find.text('ari suggested'));
      await tester.ensureVisible(find.text(tr('nav-artists')));
      await tap(find.text(tr('nav-artists')));
      await tap(find.text('Found artist'));
      expect(find.text('Top songs'), findsOneWidget);
      await shot('artist');

      await tap(find.byTooltip(tr('ui-save-library')));
      expect(s.library.saved.single.title, 'Found artist');
      await tester.scrollUntilVisible(
        find.byTooltip('${tr('ui-song-options')}: A song with quite a long name, number 0'),
        150,
        scrollable: down.last,
      );
      await tap(find.byTooltip('${tr('ui-song-options')}: A song with quite a long name, number 0'));
      await tap(find.text(tr('ui-add-playlist')));
      await tap(find.text(tr('ui-new-playlist')));
      await tester.enterText(find.byType(TextField).last, 'Road trip');
      await tap(find.text(tr('ui-done')));
      expect(s.library.playlists.single.tracks.single.id, 'r0');

      await tap(find.text(tr('nav-library')));
      await tap(find.text('Road trip'));
      expect(find.textContaining(tr('status-songs', {'count': 1})), findsOneWidget);
      await shot('own_playlist');

      await tap(find.text(tr('settings-home')));
      await tap(find.byTooltip(tr('settings-title')));
      await shot('settings');
      for (final (i, key) in [
        'settings-playback', 'settings-sound', 'settings-equalizer', 'settings-lyrics', 'settings-music-videos', //
        'settings-content', 'settings-themes', 'settings-appearance', 'settings-connections', 'settings-general',
        'settings-downloads', 'settings-about',
      ].indexed) {
        await tester.scrollUntilVisible(find.text(tr(key)), 150, scrollable: down.last);
        await tap(find.text(tr(key)));
        await shot('settings_${i + 1}');
        // To its end, so that every row is laid out.
        await tester.drag(down.last, const Offset(0, -3000));
        await step(tester);
        await tap(find.byTooltip(tr('nav-back')));
      }
      // A search over all of them turns one on from where it is.
      await tester.drag(down.last, const Offset(0, 3000));
      await step(tester);
      await tester.enterText(find.byType(TextField), tr('settings-crossfade-songs'));
      await step(tester);
      await tap(find.byType(GlassSwitch).first);
      expect(s.settings.crossfade, true);
      await tap(find.byTooltip(tr('ui-close')));

      await tap(find.byTooltip(tr('nav-listen-together')));
      expect(find.text(tr('jam-start-button')), findsOneWidget);
      await shot('jam');
      await tester.runAsync(s.player.pause);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('equalizer$name', (tester) async {
      final s = await open(tester, text: text);
      await tester.pumpWidget(
        MaterialApp(
          theme: duotoneTheme(themes.first, Colors.red, light: false, accentControls: false),
          home: Scaffold(
            body: ListenableBuilder(
              listenable: s.settings,
              builder: (_, _) => SingleChildScrollView(
                child: EqualizerBands(hz: const [60, 230, 910, 3600, 14000], min: -15, max: 15, settings: s.settings),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Bass boost'));
      await step(tester);
      expect(s.settings.equalizer, true);
      expect(s.settings.gains, [6.0, 4.0, 0.0, 0.0, 0.0]);
      expect(find.text('6.0 dB'), findsOneWidget);
      await tester.runAsync(s.player.pause);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }
}
