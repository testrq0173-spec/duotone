// The outside services, asked for real: `flutter test --run-skipped test/live_features_test.dart`.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_mobile/data/lyrics.dart';
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/data/music_api.dart';
import 'package:music_mobile/data/recognize.dart';
import 'package:music_mobile/data/spotify.dart';
import 'package:music_mobile/data/translate.dart';
import 'package:music_mobile/player/jam.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

const espresso = Track(
  id: 'eVli-tstM5E',
  title: 'Espresso',
  artist: 'Sabrina Carpenter',
  duration: Duration(minutes: 2, seconds: 56),
);

void main() {
  const skip = 'asks real services';
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'a public Spotify playlist, and its songs on YouTube Music',
    () async {
      final s = Spotify(await SharedPreferences.getInstance());
      final list = await s.read(spotifyId('https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=x'));
      // ignore: avoid_print
      print('${list.name}: ${list.tracks.length}, first ${list.tracks.first.name} ${list.tracks.first.artists}');
      expect(list.tracks.length, greaterThan(20));
      final api = MusicApi(region: 'US');
      var sure = 0;
      for (final t in list.tracks.take(6)) {
        final m = bestMatch((await api.songsInEnglish('${t.name} ${t.artists.first}')).take(5).toList(), t);
        if (m?.$2 ?? false) sure++;
      }
      expect(sure, greaterThanOrEqualTo(4));
    },
    skip: skip,
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'lyrics word by word, translated and in Latin letters',
    () async {
      final l = await LyricsApi().of(espresso);
      // ignore: avoid_print
      print('${l?.source}: ${l?.lines.length} lines, by word ${l?.byWord}');
      expect(l!.byWord, true);
      final t = Translator();
      final hi = await t.of('a', [for (final x in l.lines.take(6)) x.text], 'hi');
      // ignore: avoid_print
      print(hi.translated);
      expect(hi.translated.whereType<String>().length, greaterThan(3));
      final r = await t.of('b', ['तुम ही हो', 'अब तुम ही हो', 'ज़िंदगी अब तुम ही हो'], 'en');
      // ignore: avoid_print
      print('${r.latin} ${r.translated}');
      expect(r.latin.whereType<String>(), isNotEmpty);
    },
    skip: skip,
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'a song heard is recognized',
    () async {
      final api = MusicApi(region: 'US');
      final s = await api.stream(espresso.id);
      final dir = Directory.systemTemp.createTempSync('duotone_shazam');
      addTearDown(() => dir.deleteSync(recursive: true));
      final out = File('${dir.path}/a.raw');
      final r = await Process.run('ffmpeg', [
        '-v', 'error', '-user_agent', s.userAgent, '-ss', '40', '-t', '10', '-i', '${s.url}', //
        '-ac', '1', '-ar', '16000', '-f', 's16le', out.path,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final watch = Stopwatch()..start();
      final sig = Signature(Int16List.sublistView(out.readAsBytesSync()));
      // ignore: avoid_print
      print('${sig.bands.map((b) => b.length)} peaks in ${watch.elapsedMilliseconds} ms');
      final heard = await Shazam().identify(sig);
      // ignore: avoid_print
      print(heard);
      expect(heard!.title, 'Espresso');
    },
    skip: skip,
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'podcasts, and a song with its video',
    () async {
      final api = MusicApi(region: 'US');
      final shows = await api.search('science podcast', SearchKind.podcasts);
      expect(shows.collections.first.kind, Kind.podcast);
      final episodes = await api.collection(shows.collections.first);
      // ignore: avoid_print
      print('${shows.collections.first.title}: ${episodes.length}, ${episodes.first.title} ${episodes.first.duration}');
      expect(episodes.first.episode, true);
      expect((await api.search('science', SearchKind.episodes)).tracks, isNotEmpty);
      final chip = (await api.home()).chips.where((c) => c.podcasts).firstOrNull;
      // ignore: avoid_print
      print('chip: ${chip?.title}');
      final v = await api.videoOf(espresso);
      // ignore: avoid_print
      print('video: ${v?.id} ${v?.title}');
      expect(v, isNotNull);
      final p = await api.picture(v!.id, 720);
      // ignore: avoid_print
      print('picture: hls ${p?.hls}');
      expect(p, isNotNull);
      final list = await api.collection(const Collection(browseId: 'MPREb_4pL8gzRtw1p', title: '', subtitle: ''));
      final info = api.about(const Collection(browseId: 'MPREb_4pL8gzRtw1p', title: '', subtitle: ''))!;
      expect(list.first.artist, info.by);
      expect(list.first.plays, contains('plays'));
      final hindi = MusicApi(region: 'IN')..language = 'hi';
      final same = await hindi.collection(const Collection(browseId: 'MPREb_4pL8gzRtw1p', title: '', subtitle: ''));
      final top = (await hindi.search('Espresso Sabrina Carpenter', SearchKind.songs)).tracks.first;
      // ignore: avoid_print
      print('${same.first.artist} | ${same.first.plays} | ${top.artist} | ${top.album} | ${top.plays}');
      expect(same.first.artist, 'Eminem');
      expect(top.artist, contains('Sabrina'));
      // ignore: avoid_print
      print(jsonEncode([list.length, info.title, info.kind, info.by, info.about.length]));
    },
    skip: skip,
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'two phones hear the same song over the real relay',
    () async {
      useFakeAudio();
      final prefs = await SharedPreferences.getInstance();
      final (one, two) = (await makePlayer(prefs), await makePlayer(prefs));
      one.settings.autoplay = false;
      final (a, b) = (Jam(one.player, one.settings), Jam(two.player, two.settings));
      Future<void> until(bool Function() yes) async {
        for (var i = 0; i < 100 && !yes(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(yes(), true);
      }

      await one.player.playAll([espresso]);
      await a.start();
      await until(() => a.hosting);
      await b.join(a.code!);
      await until(() => two.player.current?.id == espresso.id && two.player.playing);
      expect(b.members.length, 2);
      b.leave();
      a.leave();
      await one.player.pause();
      await two.player.pause();
    },
    skip: skip,
    timeout: const Timeout(Duration(seconds: 40)),
  );
}
