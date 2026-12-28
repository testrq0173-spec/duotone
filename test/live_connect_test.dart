@Skip('needs the PC app')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_mobile/data/library.dart';
import 'package:music_mobile/player/connect.dart';
import 'package:music_mobile/player/play_queue.dart';
import 'package:music_mobile/player/player.dart';
import 'package:music_mobile/data/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

/// This phone's end with the real PC app, started on this computer beforehand:
///   YTM_DATA_DIR=<new folder> YTM_MUTE=1 YTM_CONNECT_ALLOW=1 duotone.exe   (a debug build)
///   flutter test test/live_connect_test.dart --run-skipped
/// With another copy running on this computer: YTM_CONNECT_PORT=26599 for both.
final _port = int.parse(Platform.environment['YTM_CONNECT_PORT'] ?? '26542');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the PC app plays, answers and follows', () async {
    HttpOverrides.global = null;
    useFakeAudio();
    SharedPreferences.setMockInitialValues({'autoplay': false});
    final prefs = await SharedPreferences.getInstance();
    final m = await makePlayer(prefs);
    final c = Connect(m.player, m.settings, prefs, name: 'Test phone', findPort: _port);
    addTearDown(c.dispose);
    final Player p = m.player;
    final clock = Stopwatch()..start();
    Future<void> until(bool Function() ok, String what) async {
      final start = clock.elapsed;
      while (!ok()) {
        if (clock.elapsed - start > const Duration(seconds: 25)) fail('never: $what');
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      // ignore: avoid_print
      print('${(clock.elapsed - start).inMilliseconds} ms: $what');
    }

    Track t(String id, String title, int secs) =>
        Track(id: id, title: title, artist: 'Test', duration: Duration(seconds: secs));
    final songs = [
      t('dQw4w9WgXcQ', 'Never Gonna Give You Up', 213),
      t('kJQP7kiw5Fk', 'Despacito', 282),
      t('fJ9rUzIMcZQ', 'Bohemian Rhapsody', 355),
    ];
    await p.playAll(songs);
    await until(() => c.devices.isNotEmpty, 'the PC is found');
    await c.pick(c.devices.first);
    await until(() => p.away, 'it lets the phone in');
    await until(() => p.playing && !p.loading, 'the song plays there');
    expect(p.current?.title, songs.first.title);
    final before = p.position;
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(p.position - before, greaterThan(const Duration(milliseconds: 1500)));
    await p.pause();
    await until(() => !p.playing, 'paused');
    await p.play();
    await until(() => p.playing, 'playing');
    await p.seek(const Duration(seconds: 100));
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(p.position.inSeconds, inInclusiveRange(99, 103));
    await p.skipToNext();
    await until(() => p.index == 1 && !p.loading, 'the next song plays');
    await p.jumpTo(2);
    await until(() => p.index == 2 && !p.loading, 'a song picked in the queue plays');
    p.awayVolume = 0.4;
    p.cycleRepeat();
    p.queueNext(t('9bZkp7q19f0', 'Gangnam Style', 253));
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(p.awayVolume, closeTo(0.4, 0.01));
    expect(p.repeatMode, Repeat.all);
    expect(p.tracks[3].title, 'Gangnam Style'); // Then what the PC's autoplay added.
    expect(p.index, 2);
    await c.here();
    expect(p.away, isFalse);
    expect(p.current?.title, songs.last.title);
    await until(() => !c.devices.first.playing, 'the PC stopped');
  }, timeout: const Timeout(Duration(seconds: 110)));

  /// PC_DATA: the folder given the PC app as YTM_DATA_DIR.
  test('likes and playlists become the same as the PC app has', () async {
    HttpOverrides.global = null;
    useFakeAudio();
    SharedPreferences.setMockInitialValues({'autoplay': false});
    final prefs = await SharedPreferences.getInstance();
    final m = await makePlayer(prefs);
    final library = Library(prefs);
    Track t(String id, String title) => Track(id: id, title: title, artist: 'Test');
    library
      ..toggleLike(t('dQw4w9WgXcQ', 'Never Gonna Give You Up'))
      ..newPlaylist('सफ़र', [t('kJQP7kiw5Fk', 'Despacito'), t('fJ9rUzIMcZQ', 'Bohemian Rhapsody')]);
    final c = Connect(m.player, m.settings, prefs, name: 'Test phone 3', findPort: _port, library: library);
    addTearDown(c.dispose);
    final file = File('${Platform.environment['PC_DATA']}/library.json');
    Map<String, dynamic> pc() {
      try {
        return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      } on Exception {
        return const {'likes': <String, dynamic>{}, 'lists': <String, dynamic>{}};
      }
    }

    Future<void> until(bool Function() ok, String what) async {
      final end = DateTime.now().add(const Duration(seconds: 25));
      while (!ok()) {
        if (DateTime.now().isAfter(end)) fail('never: $what');
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      // ignore: avoid_print
      print('seen: $what');
    }

    await until(() => c.devices.isNotEmpty, 'the PC is found');
    await c.pick(c.devices.first);
    await until(() => c.devices.first.ready, 'it lets the phone in');
    await until(() => (pc()['lists'] as Map).length == 1, 'the playlist is on the PC');
    expect((pc()['likes'] as Map).keys, ['dQw4w9WgXcQ']);
    final p = library.playlists.single;
    library
      ..moveIn(p, 1, 0)
      ..addTo(p, t('9bZkp7q19f0', 'Gangnam Style'));
    await until(
      () => '${((pc()['lists'] as Map)[p.id] as Map)['order']}' == '[fJ9rUzIMcZQ, kJQP7kiw5Fk, 9bZkp7q19f0]',
      'its new order and song too',
    );
    library.toggleLike(library.liked.single);
    await until(() => ((pc()['likes'] as Map)['dQw4w9WgXcQ'] as Map)['track'] == null, 'a like taken away');
  }, timeout: const Timeout(Duration(seconds: 110)));

  /// With YTM_CONNECT_PICK=16,32 and YTM_JAM_SCRIPT=19:toggle,21:toggle,23:skip,25:seek=100,27:add=9bZkp7q19f0
  test('the PC app controls the phone', () async {
    HttpOverrides.global = null;
    useFakeAudio();
    SharedPreferences.setMockInitialValues({'autoplay': false});
    final prefs = await SharedPreferences.getInstance();
    final m = await makePlayer(prefs);
    final c = Connect(m.player, m.settings, prefs, name: 'Test phone 2', findPort: _port);
    addTearDown(c.dispose);
    final Player p = m.player;
    Future<void> until(bool Function() ok, String what) async {
      final end = DateTime.now().add(const Duration(seconds: 35));
      while (!ok()) {
        if (DateTime.now().isAfter(end)) fail('never: $what');
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      // ignore: avoid_print
      print('seen: $what');
    }

    Track t(String id, String title, int secs) =>
        Track(id: id, title: title, artist: 'Test', duration: Duration(seconds: secs));
    await p.playAll([
      t('dQw4w9WgXcQ', 'Never Gonna Give You Up', 213),
      t('kJQP7kiw5Fk', 'Despacito', 282),
      t('fJ9rUzIMcZQ', 'Bohemian Rhapsody', 355),
    ]);
    await until(() => c.asking.isNotEmpty, 'the PC asks');
    c.answer(yes: true);
    await until(() => !p.playing, 'it pauses');
    await until(() => p.playing, 'it plays');
    await until(() => p.index == 1, 'it skips');
    await until(() => p.position >= const Duration(seconds: 100), 'it seeks');
    await until(() => p.tracks.length == 4, 'it adds a song');
    await until(() => !p.playing, 'it takes the music over');
    await until(() => c.devices.first.playing, 'and plays it there');
    expect(c.devices.first.track?.title, 'Despacito');
  }, timeout: const Timeout(Duration(seconds: 110)));
}
