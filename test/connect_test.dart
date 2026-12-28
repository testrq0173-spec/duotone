import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/data/library.dart';
import 'package:music_mobile/data/settings.dart';
import 'package:music_mobile/data/words.dart';
import 'package:music_mobile/player/connect.dart';
import 'package:music_mobile/player/play_queue.dart';
import 'package:music_mobile/player/player.dart';
import 'package:music_mobile/ui/app.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

/// Two copies of the app on one network (this computer), over real sockets.
Future<({Player player, Connect connect, Settings settings, Library library})> _device(String name, int port) async {
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.resetStatic();
  SharedPreferences.setMockInitialValues({'autoplay': false});
  final prefs = await SharedPreferences.getInstance();
  final m = await makePlayer(prefs);
  final library = Library(prefs);
  return (player: m.player, connect: Connect(m.player, m.settings, prefs, name: name, findPort: port, library: library), settings: m.settings, library: library);
}

Future<void> _until(bool Function() ok, String what) async {
  final end = DateTime.now().add(const Duration(seconds: 12));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('never: $what');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

Track _song(int i) => Track(
  id: 'song${'$i'.padLeft(7, '0')}',
  title: 'Song $i',
  artist: 'Someone',
  duration: const Duration(minutes: 3, seconds: 20),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFonts);
  setUpAll(() => useLanguage('en-US'));
  setUp(() {
    HttpOverrides.global = null;
    JustAudioPlatform.instance = FakeAudio();
  });

  test('one device finds, is let in by, plays on and steers another', () async {
    const port = 26591;
    final a = await _device('A', port);
    final b = await _device('B', port);
    addTearDown(a.connect.dispose);
    addTearDown(b.connect.dispose);
    final songs = [for (var i = 0; i < 4; i++) _song(i)];
    await a.player.playAll(songs);

    await _until(() => a.connect.devices.any((d) => d.name == 'B'), 'A sees B');
    final there = a.connect.devices.single;
    expect(there.ready, isFalse);

    // Turned down, then let in.
    await a.connect.pick(there);
    await _until(() => b.connect.asking.isNotEmpty, 'B is asked');
    expect(b.connect.asking.single.name, 'A');
    // Both show the same code.
    expect(b.connect.asking.single.code, matches(r'^\d{3} \d{3}$'));
    await _until(() => there.code == b.connect.asking.firstOrNull?.code, 'the same code');
    b.connect.answer(yes: false);
    await _until(() => a.connect.waiting == null, 'A hears no');
    expect(a.player.away, isFalse);
    expect(b.player.current, isNull);

    await a.connect.pick(there);
    await _until(() => b.connect.asking.isNotEmpty, 'B is asked again');
    b.connect.answer(yes: true);

    // The music moves over.
    await _until(() => b.player.playing && !b.player.loading, 'B plays');
    await _until(() => a.player.away && a.player.playing && !a.player.loading, 'A shows it');
    expect(b.player.tracks.map((t) => t.title), songs.map((t) => t.title));

    // Every control does what it says, there.
    await a.player.skipToNext();
    await _until(() => b.player.index == 1 && a.player.index == 1, 'next');
    await a.player.jumpTo(3);
    await _until(() => b.player.index == 3 && a.player.current?.title == 'Song 3', 'jump');
    await a.player.pause();
    await _until(() => !b.player.playing && !a.player.playing, 'pause');
    await a.player.seek(const Duration(seconds: 90));
    await _until(() => a.player.position == const Duration(seconds: 90), 'seek');
    await a.player.play();
    await _until(() => b.player.playing && a.player.playing, 'play');
    a.player.queueLast(_song(9));
    await _until(() => b.player.tracks.length == 5, 'queue');
    expect(b.player.index, 3);
    a.player.cycleRepeat();
    await _until(() => b.player.repeatMode == Repeat.all, 'repeat');
    await a.player.playAll([_song(7), _song(8)], start: 1);
    await _until(() => b.player.current?.title == 'Song 8' && !a.player.loading, 'another list');

    // What's done on B itself shows on A.
    await b.player.skipToPrevious();
    await b.player.jumpTo(0);
    await _until(() => a.player.current?.title == 'Song 7', 'A follows');

    // And back.
    await a.connect.here();
    await _until(() => !b.player.playing, 'B stops');
    expect(a.player.away, isFalse);
    await _until(() => a.player.playing && !a.player.loading, 'A goes on');
    expect(a.player.current?.title, 'Song 7');
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('likes and playlists become the same, only where both want that', () async {
    const port = 26596;
    final a = await _device('A', port);
    final b = await _device('B', port);
    addTearDown(a.connect.dispose);
    addTearDown(b.connect.dispose);
    a.library.toggleLike(_song(1));
    b.library.newPlaylist('Road', [_song(2), _song(3)]);
    await _until(() => a.connect.devices.isNotEmpty, 'A sees B');
    final there = a.connect.devices.single;
    await a.connect.pick(there);
    await _until(() => b.connect.asking.isNotEmpty, 'B is asked');
    b.connect.answer(yes: true); // Control only.
    await _until(() => there.ready, 'let in');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(b.library.liked, isEmpty);
    expect(a.library.playlists, isEmpty);

    b.connect.setSync(b.connect.devices.single, on: true);
    await _until(() => b.library.liked.length == 1 && a.library.playlists.length == 1, 'the same');
    a.library.addTo(a.library.playlists.single, _song(4));
    await _until(() => b.library.playlists.single.tracks.length == 3, 'a song added on A');
    b.library.toggleLike(_song(1));
    await _until(() => a.library.liked.isEmpty, 'a like taken away on B');

    a.connect.setSync(there, on: false);
    b.library.toggleLike(_song(5));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(a.library.liked, isEmpty);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('with nothing on here, picking a device shows what plays there', () async {
    const port = 26595;
    final a = await _device('A', port);
    final b = await _device('B', port);
    addTearDown(a.connect.dispose);
    addTearDown(b.connect.dispose);
    await b.player.playAll([_song(5), _song(6)]);
    await _until(() => a.connect.devices.isNotEmpty, 'A sees B');
    await a.connect.pick(a.connect.devices.single);
    await _until(() => b.connect.asking.isNotEmpty, 'B is asked');
    b.connect.answer(yes: true);
    await _until(() => a.player.away && a.player.current?.title == 'Song 5', 'A shows it');
    expect(a.player.playing, isTrue);
    expect(b.player.playing, isTrue);
    await a.player.skipToNext();
    await _until(() => b.player.current?.title == 'Song 6' && a.player.current?.title == 'Song 6', 'next');
  });

  test('nothing is told or done before the answer', () async {
    const port = 26592;
    final a = await _device('A', port);
    addTearDown(a.connect.dispose);
    await a.player.playAll([_song(1)]);
    final b = await _device('B', port);
    addTearDown(b.connect.dispose);
    await _until(() => b.connect.devices.isNotEmpty, 'B sees A');
    await b.connect.pick(b.connect.devices.single);
    await _until(() => a.connect.asking.isNotEmpty, 'A is asked');
    expect(b.connect.devices.single.track, isNull);
    expect(b.player.away, isFalse);
    expect(a.player.playing, isTrue);
  });

  test('switched off, it is not there', () async {
    const port = 26593;
    final a = await _device('A', port);
    final b = await _device('B', port);
    addTearDown(a.connect.dispose);
    addTearDown(b.connect.dispose);
    await _until(() => a.connect.devices.isNotEmpty, 'A sees B');
    a.settings.connect = false;
    await _until(() => a.connect.devices.isEmpty, 'A sees no one');
  });

  testWidgets('the list of devices, and the question on the other one', (tester) async {
    const port = 26594;
    tester.view
      ..physicalSize = const Size(780, 1688)
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    // Real time, for the network.
    final (s, b) = (await tester.runAsync(() async {
      final b = await _device('Living room PC', port);
      await b.player.playAll([_song(5)]);
      // ignore: invalid_use_of_visible_for_testing_member
      SharedPreferences.resetStatic();
      SharedPreferences.setMockInitialValues({'autoplay': false});
      final prefs = await SharedPreferences.getInstance();
      final made = await makePlayer(prefs);
      final connect = Connect(made.player, made.settings, prefs, name: 'My phone', findPort: port);
      return (services(made, prefs, Library(prefs), connect: connect), b);
    }))!;
    await tester.pumpWidget(DuotoneApp(services: s));
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => _until(() => s.connect.devices.isNotEmpty, 'found'));
    await tester.pump();
    // Nothing plays here, so there's no player bar to open it from.
    await tester.tap(find.byTooltip('Play on'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Duotone on your devices'), findsOneWidget);

    // As a tap does, on the network's own time.
    await tester.runAsync(() async {
      await s.connect.pick(s.connect.devices.single);
      await _until(() => b.connect.asking.isNotEmpty, 'asked');
    });
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Allow it on Living room PC, if it shows'), findsOneWidget);
    await tester.runAsync(() async => b.connect.answer(yes: true));
    await tester.runAsync(() => _until(() => s.player.away && s.player.current != null, 'shown here'));
    await tester.pump(const Duration(milliseconds: 300));
    // What it plays is in the bar, and its volume under the list.
    expect(find.text('Song 5'), findsWidgets);
    expect(find.byType(Slider), findsOneWidget);
    if (Platform.environment['SHOTS'] case final to?) {
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('$to/phone.png'));
    }

    // The other way round: the phone is asked.
    Navigator.of(tester.element(find.byType(Slider))).pop();
    await tester.pump(const Duration(seconds: 1));
    final (c, there) = (await tester.runAsync(() async {
      final c = await _device('Kitchen PC', port);
      await _until(() => c.connect.devices.any((d) => d.name == 'My phone'), 'C sees the phone');
      final there = c.connect.devices.firstWhere((d) => d.name == 'My phone');
      await c.connect.pick(there);
      await _until(() => s.connect.asking.isNotEmpty, 'the phone is asked');
      return (c, there);
    }))!;
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Let Kitchen PC control Duotone here?'), findsOneWidget);
    if (Platform.environment['SHOTS'] case final to?) {
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('$to/phone_ask.png'));
    }
    await tester.tap(find.text("It's mine"));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.runAsync(() => _until(() => there.ready, 'let in'));

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      for (final d in [s.connect, b.connect, c.connect]) {
        d.dispose();
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    // The look for Chromecast speakers ends partly in real time, partly in the test's.
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump(const Duration(minutes: 1));
    }
  }, timeout: const Timeout(Duration(seconds: 60)));
}
