import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart' show ProcessingStateMessage;
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/data/music_api.dart';
import 'package:music_mobile/data/preset.dart';
import 'package:music_mobile/data/recognize.dart';
import 'package:music_mobile/data/scrobble.dart';
import 'package:music_mobile/data/spotify.dart';
import 'package:music_mobile/data/words.dart';
import 'package:music_mobile/player/cast.dart';
import 'package:music_mobile/player/jam.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

Track hit(String title, String artist, [int? seconds, String? id]) => Track(
  id: id ?? title,
  title: title,
  artist: artist,
  duration: seconds == null ? null : Duration(seconds: seconds),
);
SpotifyTrack wanted(String name, List<String> artists, [int? seconds]) =>
    SpotifyTrack(name, artists, seconds == null ? null : Duration(seconds: seconds));

/// The relay's part of a jam (ytm-rs's `server/README.md`), on this computer.
Future<HttpServer> relay() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final rooms = <String, List<(String, String, WebSocket)>>{};
  Map<String, dynamic>? state;
  server.listen((r) async {
    final room = r.uri.pathSegments.last;
    final all = rooms.putIfAbsent(room, () => []);
    final create = r.uri.queryParameters['create'] == '1';
    final ws = await WebSocketTransformer.upgrade(r);
    int now() => DateTime.now().millisecondsSinceEpoch;
    if (!create && all.isEmpty) {
      ws.add(jsonEncode({'t': 'error', 'code': 'not_found', 'msg': 'no such room'}));
      return ws.close(4004);
    }
    final me = ('m${all.length}', r.uri.queryParameters['name']!, ws);
    all.add(me);
    List<Object> list() => [
      for (final m in all) {'id': m.$1, 'name': m.$2},
    ];
    ws.add(
      jsonEncode({
        't': 'welcome', 'you': me.$1, 'host': all.first.$1, 'control': false, 'queue': true, //
        'members': list(), 'now': now(), 'state': state, 'tick': null,
      }),
    );
    for (final m in all) {
      if (m != me) m.$3.add(jsonEncode({'t': 'members', 'host': all.first.$1, 'members': list()}));
    }
    ws.listen((text) {
      if (text == 'ping') return;
      final m = jsonDecode(text as String) as Map<String, dynamic>;
      switch (m['t']) {
        case 'state' || 'tick' || 'control' || 'end':
          m['ts'] = now();
          if (m['t'] == 'end') m['t'] = 'ended';
          if (m['t'] == 'state') state = m;
          for (final o in all) {
            if (o != me) o.$3.add(jsonEncode(m));
          }
        case 'req':
          all.first.$3.add(jsonEncode({'t': 'req', 'from': me.$1, 'name': me.$2, 'cmd': m['cmd']}));
      }
    });
  });
  return server;
}

Future<void> until(bool Function() yes) async {
  for (var i = 0; i < 300 && !yes(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(yes(), true);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every language has its texts, with nothing left unfilled', () async {
    expect(languages.length, 22);
    await useLanguage('en-US');
    final english = tr('settings-autoplay-desc');
    for (final l in languages.keys) {
      await useLanguage(l);
      for (final n in [0, 1, 2, 3, 5, 11, 21, 100]) {
        final s = tr('status-songs', {'count': n});
        expect(s, isNot(contains('{')), reason: l);
      }
      expect(tr('own-this-phone'), isNotEmpty);
      if (l != 'en-US') expect(tr('settings-autoplay-desc'), isNot(english), reason: l);
    }
    await useLanguage('en-US');
    expect(tr('status-songs', {'count': 1}), '1 song');
    expect(tr('status-songs', {'count': 5}), '5 songs');
  });

  test('all 30 themes load with a picture', () async {
    await loadThemes();
    expect(themes.length, 30);
    for (final p in themes) {
      // Every one of these reads its file.
      [p.accent, p.solid, p.dim, p.menu, p.pages, p.mode, p.font, p.lyricFont, p.lyricWeight, p.chips, p.nav];
      if (p.id == 'ytm-rs' || p.id == 'classic') continue;
      expect(File('assets/covers/${p.id}.jpg').existsSync(), true, reason: p.id);
    }
    expect(themeById('ytm-rs').accent, null);
    expect(themeById('fluent').accentControls, true);
    expect(themeById('spinning-record').record, true);
  });

  test('Spotify links, codes and tracks', () {
    const id = '37i9dQZF1DXcBWIGoYBM5M';
    for (final l in [id, 'spotify:playlist:$id', 'https://open.spotify.com/intl-de/playlist/$id?si=1']) {
      expect(spotifyId(l), id);
    }
    for (final l in ['https://evil.test/playlist/$id', 'https://open.spotify.com/album/$id', 'x']) {
      expect(() => spotifyId(l), throwsA(isA<MusicException>()));
    }
    expect(spotifyCode([1, 2, 3], 1700000000), matches(RegExp(r'^\d{6}$')));
    final t = parseSpotifyTrack({
      'itemV2': {
        'data': {
          'name': ' Song ',
          'artists': {
            'items': [
              {
                'profile': {'name': 'A'},
              },
            ],
          },
          'trackDuration': {'totalMilliseconds': 1500},
        },
      },
    })!;
    expect((t.name, t.artists.single, t.duration!.inMilliseconds), ('Song', 'A', 1500));
    expect(parseSpotifyTrack({'itemV2': null}), null);
  });

  // The cases of ytm-rs's own tests.
  test('the same song is picked, and a doubtful one said to be', () {
    void picks(SpotifyTrack t, List<Track> hits, String id, {bool sure = true}) {
      final (got, s) = bestMatch(hits, t)!;
      expect((got.id, s), (id, sure));
    }

    picks(wanted('One Dance', ['Drake', 'Wizkid', 'Kyla']), [
      hit('Passionfruit', 'Drake'),
      hit('One Dance', 'Drake, Wizkid & Kyla'),
    ], 'One Dance');
    picks(wanted('No Lie', ['Sean Paul', 'Dua Lipa']), [
      hit('No Lie (Relax Edit)', 'Release'),
      hit('No Lie', 'Sean Paul & Dua Lipa'),
    ], 'No Lie');
    picks(wanted('Numb', ['Linkin Park']), [
      hit('Numb', 'Linkin Park', null, 'first'),
      hit('Numb', 'Linkin Park', null, 'second'),
    ], 'first');
    picks(wanted('Chimp', ['Juice WRLD']), [hit('Lucid Dreams', 'Juice WRLD')], 'Lucid Dreams', sure: false);
    picks(wanted('Respect', ['Aretha Franklin'], 147), [
      hit('Respect', 'Aretha Franklin', 275, 'long'),
      hit('Respect', 'Smooth Jazz All Stars', 180, 'cover'),
      hit('Respect (Mono)', 'Aretha Franklin', 146, 'mono'),
    ], 'mono');
    picks(wanted('Mas Que Nada', ["Sergio Mendes & Brasil '66"], 159), [
      hit('Mas Que Nada', 'Styline, Raul Mendes', 275, 'styline'),
      hit('Mais Que Nada', "Sergio Mendes & Brasil '66", 159, 'real'),
    ], 'real');
    picks(wanted('夜空のイヤリング', ['Junko Yagami'], 238), [hit('夜空のイヤリング', '八神純子', 239, 'a')], 'a');
    picks(wanted('Loneliness', ['RŮDE']), [hit('Loneliness', 'Rude.')], 'Loneliness');
    picks(wanted("(Sittin' On) the Dock of the Bay", ['Otis Redding']), [
      hit("(Sittin' On) The Dock Of The Bay", 'Otis Redding', null, 'a'),
    ], 'a');
  });

  test('a signature of a tone is well formed', () {
    final samples = Int16List.fromList([
      for (var i = 0; i < 3 * shazamRate; i++)
        (((i / shazamRate * 4).floor().isEven ? 0.5 : 0) * sin(2 * pi * 1010 * i / shazamRate) * 32767).round(),
    ]);
    final s = Signature(samples);
    expect(s.bands[1], isNotEmpty, reason: '1010 Hz is in the 520 to 1450 Hz band');
    final b = s.toBinary();
    final v = ByteData.sublistView(b);
    expect(v.getUint32(0, Endian.little), 0xcafe2580);
    expect(v.getUint32(8, Endian.little), b.length - 48);
    expect(v.getUint32(4, Endian.little), crc32(Uint8List.sublistView(b, 8)));
    expect(crc32(Uint8List.fromList('123456789'.codeUnits)), 0xcbf43926);
  });

  test("Last.fm's signature, and a play counted once it was heard", () async {
    expect(lastfmSign({'b': '2', 'a': '1'}, 's'), lastfmSign({'a': '1', 'b': '2'}, 's'));
    SharedPreferences.setMockInitialValues({'brainzToken': 't', 'brainzUser': 'u', 'brainzRoot': 'http://x.test/1/'});
    final prefs = await SharedPreferences.getInstance();
    final s = Scrobbler(prefs);
    final t = song('aaaaaaaaaaa');
    s.started(t);
    // A jump ahead isn't listening.
    s.at(t, Duration.zero, const Duration(seconds: 200));
    s.at(t, const Duration(seconds: 150), const Duration(seconds: 200));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(prefs.getString('brainzQueue'), null);
    for (var i = 0; i <= 101; i++) {
      s.at(t, Duration(seconds: i), const Duration(seconds: 200));
    }
    // It can't be sent from a test, so it waits.
    await until(() => (prefs.getString('brainzQueue') ?? '').contains('aaaaaaaaaaa'));
    expect((jsonDecode(prefs.getString('brainzQueue')!) as List).length, 1);
  });

  test('a Cast message comes back as it was', () {
    final long = 'é' * 300;
    final b = encodeCast('sender-0', 'receiver-0', 'urn:x', long);
    expect(ByteData.sublistView(b).getUint32(0), b.length - 4);
    expect(decodeCast(Uint8List.sublistView(b, 4)), ('urn:x', long));
    expect(() => decodeCast(Uint8List.fromList([0x32, 0x50, 1])), throwsFormatException);
  });

  test('a speaker is served songs under its own address only', () async {
    final dir = Directory.systemTemp.createTempSync('duotone_cast');
    addTearDown(() => dir.deleteSync(recursive: true));
    final f = File('${dir.path}/a')..writeAsBytesSync(List.generate(1000, (i) => i & 255));
    final here = InternetAddress.loopbackIPv4;
    final s = await CastServer.start(here, here);
    final (url, _) = s.offer(CastSource.file(f));
    final overrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = overrides);
    final c = HttpClient();
    Future<(int, int)> get(String u, [String? range]) async {
      final q = await c.getUrl(Uri.parse(u));
      if (range != null) q.headers.set('range', range);
      final r = await q.close();
      return (r.statusCode, await r.fold(0, (n, b) => n + b.length));
    }

    expect(await get(url), (200, 1000));
    expect(await get(url, 'bytes=990-'), (206, 10));
    expect((await get('${url}x')).$1, 404);
    await s.close();
    final other = await CastServer.start(here, InternetAddress('10.1.2.3'));
    expect((await get(other.offer(CastSource.file(f)).$1)).$1, 404);
    await other.close();
    c.close();
  });

  test('only songs from YouTube are taken from others in a jam', () {
    final t = song('abcdefghijk').copyWith(artUrl: 'https://lh3.googleusercontent.com/x=w60-h60');
    final back = peerTrack(jamTrack(t))!;
    expect((back.id, back.title, back.artist, back.duration), (t.id, t.title, t.artist, t.duration));
    expect(back.artUrl, startsWith('https://lh3.googleusercontent.com/'));
    expect(peerTrack({...jamTrack(t), 'id': '../../etc'}), null);
    for (final u in ['http://i.ytimg.com/a', 'https://evil.test/a', 'https://ytimg.com.evil.test/a']) {
      expect(
        peerTrack({
          ...jamTrack(t),
          'thumbs': [
            {'url': u},
          ],
        })!.artUrl,
        null,
        reason: u,
      );
    }
  });

  group('playing', () {
    late FakeAudio audio;
    setUp(() async {
      audio = useFakeAudio();
      SharedPreferences.setMockInitialValues({});
      await useLanguage('en-US');
    });
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 40));

    test('one song fades into the next', () async {
      final m = await makePlayer(await SharedPreferences.getInstance());
      m.settings
        ..autoplay = false
        ..crossfade = true
        ..crossfadeSeconds = 1;
      await m.player.playAll([song('a'), song('b'), song('c')]);
      await settle();
      final first = audio.last!;
      // Two seconds from the end: the next one is got ready, then faded into.
      await m.player.seek(const Duration(minutes: 3, seconds: 18));
      await until(() => audio.loaded.contains('b'));
      expect(m.player.current!.id, 'a');
      await until(() => m.player.current!.id == 'b');
      final second = audio.last!;
      expect(second, isNot(same(first)));
      await until(() => second.volume > 0.3 && first.volume < 0.95);
      await until(() => second.volume == 1);
      expect(audio.loaded, ['a', 'b'], reason: 'the next song was loaded once');
      await m.player.pause();
    });

    test('without crossfade the next song is there when one ends', () async {
      final m = await makePlayer(await SharedPreferences.getInstance());
      m.settings.autoplay = false;
      await m.player.playAll([song('a'), song('b')]);
      await settle();
      final first = audio.last!;
      await m.player.seek(const Duration(minutes: 3, seconds: 15));
      await until(() => audio.loaded.contains('b'));
      await settle();
      first.emit(ProcessingStateMessage.completed);
      await until(() => m.player.current!.id == 'b' && !m.player.loading);
      expect(audio.loaded, ['a', 'b']);
      await m.player.pause();
    });

    test("a song's video plays in its place, and it goes on where it was", () async {
      final m = await makePlayer(await SharedPreferences.getInstance());
      m.settings.autoplay = false;
      m.api.video = song('v');
      await m.player.playAll([song('a')]);
      await settle();
      await m.player.seek(const Duration(seconds: 50));
      await m.player.showVideo(true);
      expect(audio.loaded.last, 'v');
      expect(m.player.video!.id, 'v');
      expect(m.player.current!.id, 'a');
      expect(audio.last!.at.inSeconds, greaterThanOrEqualTo(50));
      await m.player.showVideo(false);
      expect(audio.loaded.last, 'a');
      m.api.video = null;
      await m.player.playAll([song('b')]);
      await m.player.showVideo(true);
      expect(m.player.videoOn, false, reason: 'it has none');
      await m.player.pause();
    });

    test('an episode goes on from where it was left', () async {
      final prefs = await SharedPreferences.getInstance();
      final m = await makePlayer(prefs);
      const e = Track(id: 'e', title: 'Episode', artist: 'Show', episode: true);
      await m.player.playAll([e]);
      await settle();
      await m.player.seek(const Duration(seconds: 90));
      await m.player.pause();
      await m.player.playAll([song('a')]);
      await m.player.playAll([e]);
      expect(audio.last!.at.inSeconds, inInclusiveRange(89, 95));
      await m.player.pause();
    });

    test('a guest hears what the host plays, and asks for songs', () async {
      final overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = overrides);
      final server = await relay();
      addTearDown(() => server.close(force: true));
      final prefs = await SharedPreferences.getInstance();
      final host = await makePlayer(prefs);
      host.settings
        ..autoplay = false
        ..jamServer = 'http://127.0.0.1:${server.port}'
        ..jamName = 'Asha';
      final guest = await makePlayer(prefs);
      final (a, b) = (Jam(host.player, host.settings), Jam(guest.player, host.settings));
      host.player.onSeek = a.seeked;
      final said = <String>[];
      b.messages.listen(said.add);

      await b.join('ZZZZZZ');
      await until(() => said.isNotEmpty);
      expect(said.single, tr('jam-not-found'));

      final ids = ['aaaaaaaaaaa', 'bbbbbbbbbbb', 'ccccccccccc'];
      await a.start();
      await until(() => a.hosting);
      await host.player.playAll([song(ids[0]), song(ids[1])]);
      await b.join('see https://example.test/${a.code}');
      await until(() => b.guest && guest.player.current?.id == ids[0]);
      expect(a.members.length, 2);
      await until(() => guest.player.playing);

      await host.player.jumpTo(1);
      await until(() => guest.player.current?.id == ids[1]);

      // Not allowed until the host says so.
      await guest.player.skipToPrevious();
      expect(guest.player.current?.id, ids[1]);
      expect(said.last, tr('jam-host-only-playback'));
      a.setGuests(control: true);
      await until(() => b.guestsControl);
      await guest.player.jumpTo(0);
      await until(() => host.player.current?.id == ids[0] && guest.player.current?.id == ids[0]);

      guest.player.queueLast(song(ids[2]));
      await until(() => guest.player.tracks.length == 3);
      expect(host.player.tracks.last.id, ids[2]);
      expect(b.addedBy[ids[2]], 'Asha');

      await host.player.pause();
      await until(() => !guest.player.playing);
      a.leave();
      await until(() => b.code == null);
      expect(said.last, tr('jam-host-ended'));
      expect(guest.player.guest, null);
    });
  });
}
