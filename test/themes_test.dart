// The screens at phone size, with large text too, where a layout that doesn't fit fails.
// `flutter test --update-goldens test/screens_test.dart` writes pictures of them.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_mobile/data/preset.dart';
import 'package:music_mobile/data/settings.dart';
import 'package:music_mobile/data/words.dart';
import 'package:music_mobile/data/library.dart';
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/ui/app.dart';
import 'package:music_mobile/ui/look.dart';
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

  testWidgets('every theme, light and dark, in a language read from the right', (tester) async {
    final s = await open(tester);
    await tester.runAsync(() => s.player.playAll([song('a')]));
    await step(tester);
    await tester.tap(find.text('Artist of a').last);
    await step(tester);
    for (final p in themes) {
      s.settings.theme = p.id;
      for (final l in [Look.light, Look.dark]) {
        s.settings.look = l;
        await step(tester);
        expect(tester.takeException(), null, reason: p.name);
      }
      if (autoUpdateGoldenFiles && const {'spinning-record', 'fluent', 'apple-music'}.contains(p.id)) {
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('shots/theme_${p.id}.png'));
      }
    }
    await tester.tap(find.byTooltip(tr('ui-close-now-playing')));
    await step(tester);
    await tester.runAsync(() async {
      s.settings.language = 'ar';
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await step(tester);
    expect(find.text(tr('nav-library')), findsOneWidget);
    expect(tr('nav-library'), isNot('Library'));
    expect(Directionality.of(tester.element(find.text(tr('nav-library')))), TextDirection.rtl);
    if (autoUpdateGoldenFiles) await expectLater(find.byType(MaterialApp), matchesGoldenFile('shots/arabic.png'));
    await tester.runAsync(() => useLanguage('en-US'));
    await tester.runAsync(s.player.pause);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  test('what a theme leaves out is as in ytm-rs, not as in its default theme', () async {
    final p = themeById('spotifont');
    expect(p.accent, const Color(0xFFFF0033));
    expect((p.pages, p.solid, p.dim), (Behind.solid, const Color(0xFF030303), const Color(0xFFAAAAAA)));
    expect((p.card, p.thumb, p.panel, p.barAlpha, p.lyricFont), (3, 2, 8, 1, 'Figtree'));
    expect((p.lineAway(-1, byWord: true), p.lineAway(3, byWord: true)), ((0.5, 5.0), (1.0, 0.0)));
    expect(themeById('clarity-theme').floats, true);
    expect(themeById('burn').lyricColor(Colors.white, Colors.white), const Color(0xFFD9485F));
    expect(themeById('material3').text, const Color(0xFFF1DEDC));
    expect(themeById('apple-music').drawings.keys, containsAll(['home', 'next', 'previous']));
  });

  testWidgets('a theme picked in Settings restyles the pages, the bar and the lyrics', (tester) async {
    final s = await open(tester);
    s.settings.accent = Accent.coral;
    await tester.runAsync(() => s.player.playAll([song('a')]));
    await step(tester);
    await tester.tap(find.byTooltip(tr('settings-title')));
    await step(tester);
    await tester.tap(find.text(tr('settings-themes')));
    await step(tester);
    await tester.scrollUntilVisible(find.text('Material 3'), 200, scrollable: down.last);
    await tester.ensureVisible(find.text('Material 3'));
    await step(tester);
    await tester.tap(find.text('Material 3'));
    await step(tester);
    expect(s.settings.theme, 'material3');
    // The sheet it was picked on changes with it.
    final sheet = Theme.of(tester.element(find.text('Material 3'))).extension<Glass>()!.sheet;
    expect(sheet, const Color(0xFF271D1C));
    await tester.tap(find.byTooltip(tr('ui-close')));
    await step(tester);
    final home = Theme.of(tester.element(find.text(tr('settings-home'))));
    expect(home.colorScheme.primary, const Color(0xFFFFB4A9), reason: "the theme's accent, not the one picked before");
    expect(home.colorScheme.onSurface, const Color(0xFFF1DEDC));
    expect(home.textTheme.bodyMedium!.fontFamily, 'Google Sans Flex');
    expect(home.extension<Glass>()!.base, const Color(0xFF1A1110));

    // Each theme's pages, player and lyrics are laid out without a fault.
    await tester.tap(find.text('Artist of a').last);
    await step(tester);
    await tester.tap(find.byTooltip(tr('settings-lyrics')));
    await step(tester);
    for (final p in themes) {
      s.settings.theme = p.id;
      await step(tester);
      expect(tester.takeException(), null, reason: p.name);
    }
    await tester.runAsync(s.player.pause);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('the player fits a phone on its side', (tester) async {
    final s = await open(tester, size: const Size(740, 360));
    await tester.runAsync(() => s.player.playAll([song('a')]));
    await step(tester);
    await tester.tap(find.text('Artist of a').last);
    await step(tester);
    expect(find.byTooltip(tr('ui-close-now-playing')), findsOneWidget);
    await tester.runAsync(s.player.pause);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
