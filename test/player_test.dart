import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:music_mobile/data/words.dart';
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/data/music_api.dart';
import 'package:music_mobile/data/settings.dart';
import 'package:music_mobile/data/sponsorblock.dart';
import 'package:music_mobile/player/player.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

Future<void> settle([int ms = 60]) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => useLanguage('en-US'));
  late FakeAudio audio;
  late FakeApi api;
  late Player player;
  late List<String> played;
  late List<String> said;
  late Settings settings;
  late FakeSponsor sponsor;
  late SharedPreferences prefs;
  final songs = [song('a'), song('b'), song('c')];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    audio = useFakeAudio();
    final made = await makePlayer(prefs, onPlayed: (Track t) => played.add(t.id));
    (api, settings, sponsor, player) = (made.api, made.settings, made.sponsor, made.player);
    played = [];
    said = [];
    player.messages.listen(said.add);
  });

  test('plays, looks up the next song ahead, and goes on at the end of each', () async {
    await player.playAll(songs);
    await settle();
    expect((player.playing, player.loading, player.current!.id), (true, false, 'a'));
    expect(api.asked, ['a', 'b'], reason: 'the next one is ready');
    audio.last!.emit(ProcessingStateMessage.completed);
    await settle();
    expect(player.current!.id, 'b');
    expect(audio.loaded, ['a', 'b']);
    expect(played, ['a', 'b']);
    expect(api.asked, ['a', 'b', 'c'], reason: "b's address wasn't asked for twice");
  });

  test('files are asked for in a way the server sends fast, and HLS lists are not', () async {
    await player.playAll([song('a')]);
    expect(audio.headers!['Range'], 'bytes=0-');
    api.hls = true;
    await player.playAll([song('b')]);
    expect(audio.headers!.containsKey('Range'), false);
  });

  test('once a song plays well the next is loaded, and skipping to it loads nothing', () async {
    await player.playAll(songs);
    await settle();
    expect(audio.loaded, ['a']);
    await player.seek(const Duration(seconds: 6));
    await settle(150);
    expect(audio.loaded, ['a', 'b']);
    expect(player.current!.id, 'a');
    await player.skipToNext();
    await settle();
    expect((player.current!.id, player.playing, player.loading), ('b', true, false));
    expect(audio.loaded, ['a', 'b']);
  });

  test('to save data the next song is not loaded early', () async {
    settings.saveData = true;
    await player.playAll(songs);
    await player.seek(const Duration(seconds: 6));
    await settle(150);
    expect(audio.loaded, ['a']);
  });

  test('at the end of the queue it goes on with songs like the last', () async {
    api.more = [song('a'), song('r1'), song('r2')];
    await player.playWithRadio(song('a'));
    await settle();
    expect(player.tracks.map((t) => t.id), ['a', 'r1', 'r2']);
  });

  test('with nothing more to play it stops, and Play starts it again', () async {
    await player.playAll([song('a')]);
    await settle();
    audio.last!.emit(ProcessingStateMessage.completed);
    await settle();
    expect(player.playing, false);
    await player.play();
    expect(player.playing, true);
  });

  test('an address that stopped working gets a fresh one', () async {
    audio.brokenOnce.add('a');
    await player.playAll(songs);
    await settle();
    expect((player.current!.id, player.playing, player.loading), ('a', true, false));
    expect(api.asked.where((x) => x == 'a').length, 2);
    expect(said, isEmpty);
    expect(played, ['a']);
  });

  test("a song that can't be played is skipped, and the listener is told", () async {
    api.failing['a'] = const MusicException('Not available.');
    await player.playAll(songs);
    await settle();
    expect(player.current!.id, 'b');
    expect(said, [
      tr('status-track-failed', {'title': 'a', 'reason': 'Not available.'}),
    ]);
  });

  test('a refusal passes, and the song plays after all', () async {
    api.failing['a'] = const Refusal('403');
    unawaited(player.playAll(songs));
    await settle();
    expect((player.loading, player.playing), (true, true));
    expect(said, isEmpty);
    api.failing.clear();
    await settle(1800);
    expect((player.current!.id, player.loading, player.playing), ('a', false, true));
    expect(said, isEmpty);
  });

  test('paused while it waits to try again, it stays paused', () async {
    api.failing['a'] = const Refusal('403');
    unawaited(player.playAll(songs));
    await settle();
    await player.pause();
    api.failing.clear();
    await settle(1800);
    expect((player.current!.id, player.loading, player.playing), ('a', false, false));
  });

  test('with the connection gone it stays on the song, and Play goes on with it', () async {
    for (final t in songs) {
      api.failing[t.id] = http.ClientException('no network');
    }
    await player.playAll(songs);
    await settle(6200);
    expect((player.current!.id, player.playing, player.loading), ('a', false, false));
    expect(said, [
      tr('status-track-failed', {'title': 'a', 'reason': tr('backend-unreachable')}),
    ]);
    api.failing.clear();
    await player.play();
    await settle();
    expect((player.current!.id, player.playing), ('a', true));
  });

  test('without a connection it gives up rather than run through the queue', () async {
    final many = [for (var i = 0; i < 20; i++) song('s$i')];
    for (final t in many) {
      api.failing[t.id] = const MusicException('Offline.');
    }
    await player.playAll(many);
    await settle();
    expect((player.playing, player.loading, player.index), (false, false, 2));
  });

  test('of two quick taps the second plays', () async {
    final first = player.playAll([song('x')]);
    final second = player.playAll([song('y')]);
    await Future.wait([first, second]);
    await settle();
    expect(player.current!.id, 'y');
    expect(audio.loaded.last, 'y');
    expect(played, ['y']);
  });

  test('a phone call pauses it, and the end of the call resumes it', () async {
    await player.playAll(songs);
    await settle();
    audio.last!.outside(playing: false);
    await settle(500);
    expect(player.playing, false);
    expect(player.playbackState.value.playing, false);
    audio.last!.outside(playing: true);
    await settle(500);
    expect(player.playing, true);
  });

  test('the notification has the song, and stays up between songs', () async {
    final states = <PlaybackState>[];
    player.playbackState.listen(states.add);
    await player.playAll(songs);
    await settle();
    states.clear();
    await player.skipToNext();
    await settle();
    expect(player.mediaItem.value!.title, 'b');
    expect(states.every((s) => s.playing), true);
    expect(states.any((s) => s.processingState == AudioProcessingState.idle), false);
  });

  test('after a restart the queue is there, paused where it was', () async {
    await player.playAll(songs, start: 1);
    await settle();
    await player.seek(const Duration(seconds: 42));
    await player.pause();
    final again = (await makePlayer(prefs)).player;
    expect((again.current!.id, again.tracks.length, again.playing), ('b', 3, false));
    expect(again.position.inSeconds, 42);
    final before = audio.loaded.length;
    await again.play();
    await settle();
    expect(audio.loaded.length, before + 1);
    expect((again.playing, again.position.inSeconds), (true, 42));
  });

  test('loud songs are turned down, quiet ones left, unless turned off', () async {
    api.loudness = 6;
    await player.playAll(songs);
    await settle();
    expect(audio.last!.volume, closeTo(0.5, 0.01));
    settings.leveling = Leveling.off;
    await settle();
    expect(audio.last!.volume, 1);
    settings.leveling = Leveling.normal;
    api.loudness = -6;
    await player.playAll([song('q')]);
    await settle();
    expect(audio.last!.volume, 1);
  });

  test("parts that aren't music are jumped over, if they were marked on this cut", () async {
    const length = Duration(minutes: 3, seconds: 20);
    sponsor.found = const [Segment(Duration.zero, Duration(seconds: 12), length)];
    await player.playAll(songs);
    await settle(100);
    expect(player.position.inSeconds, 12);
    sponsor.found = const [Segment(Duration.zero, Duration(seconds: 12), Duration(minutes: 5))];
    await player.skipToNext();
    await settle(100);
    expect(player.position.inSeconds, 0);
  });

  test('the sleep timer can wait for the end of the song', () async {
    await player.playAll(songs);
    await settle();
    player.sleepIn(null, afterSong: true);
    audio.last!.emit(ProcessingStateMessage.completed);
    await settle();
    expect((player.playing, player.current!.id, player.sleepAfterSong), (false, 'b', false));
    expect(audio.loaded, ['a']);
    await player.play();
    await settle();
    expect(audio.loaded, ['a', 'b']);
  });

  test('without autoplay the music ends with the queue', () async {
    settings.autoplay = false;
    api.more = [song('r1')];
    await player.playWithRadio(song('a'));
    await settle();
    audio.last!.emit(ProcessingStateMessage.completed);
    await settle();
    expect((player.tracks.length, player.playing), (1, false));
  });

  test('the equalizer reaches the phone, as set before and while a song plays', () async {
    settings
      ..gains = [5, 0, 0, 0, -20]
      ..equalizer = true;
    await player.playAll(songs);
    await settle();
    expect(audio.last!.gains, {0: 5, 1: 0, 2: 0, 3: 0, 4: -15});
    settings.gains = [1, 2, 3, 4, 5];
    await settle();
    expect(audio.last!.gains, {0: 1, 1: 2, 2: 3, 3: 4, 4: 5});
  });

  test('screens share one position stream', () async {
    expect(player.positions, player.positions);
    await player.playAll(songs);
    final got = <Duration>[];
    final sub = player.positions.listen(got.add);
    await settle(500);
    await sub.cancel();
    final n = got.length;
    expect(n, inInclusiveRange(1, 4));
    await settle(300);
    expect(got.length, n);
  });
}
