import 'package:music_mobile/data/words.dart';
import 'package:music_mobile/ui/backdrop.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:flutter/painting.dart';

import 'dart:typed_data';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_mobile/data/library.dart';
import 'package:music_mobile/data/lyrics.dart';
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/data/music_api.dart';
import 'package:music_mobile/player/play_queue.dart';
import 'package:shared_preferences/shared_preferences.dart';

Track t(String id) => Track(id: id, title: id, artist: 'x');
String ids(PlayQueue q) => q.tracks.map((t) => t.id).join();
PlayQueue abcd([int at = 1]) => PlayQueue()..replace([t('a'), t('b'), t('c'), t('d')], at);

Map<String, dynamic> run(String text, [String? page]) => {
  'text': text,
  if (page != null)
    'navigationEndpoint': {
      'browseEndpoint': {
        'browseEndpointContextSupportedConfigs': {
          'browseEndpointContextMusicConfig': {'pageType': 'MUSIC_PAGE_TYPE_$page'},
        },
      },
    },
};

Map<String, dynamic> row(List<List<Map<String, dynamic>>> columns) => {
  'musicResponsiveListItemRenderer': {
    'flexColumns': [
      for (final c in columns)
        {
          'musicResponsiveListItemFlexColumnRenderer': {
            'text': {'runs': c},
          },
        },
    ],
    'playlistItemData': {'videoId': 'id1'},
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => useLanguage('en-US'));
  group('queue', () {
    test('goes on, stops at the end, and repeats as asked', () {
      final q = abcd(3);
      expect(q.following(ended: true), null);
      q.repeat = Repeat.all;
      expect(q.following(ended: true), 0);
      q.repeat = Repeat.one;
      expect(q.following(ended: true), 3);
      expect(q.following(ended: false), null, reason: 'Next leaves a repeated song');
      expect(PlayQueue().following(ended: true), null);
    });

    test('moving and removing keep the song playing', () {
      for (final (from, to) in [(0, 3), (3, 0), (1, 3), (1, 0), (2, 3), (0, 1), (2, 1)]) {
        final q = abcd()..move(from, to);
        expect(q.current!.id, 'b', reason: '$from to $to');
      }
      expect(ids(abcd()..move(0, 3)), 'bcda');
      final q = abcd()
        ..removeAt(0)
        ..removeAt(0);
      expect((ids(q), q.current!.id), ('bcd', 'b'), reason: 'the song playing stays');
    });

    test('play next, a radio without repeats, and shuffle of only what is to come', () {
      final q = abcd()..playNext(t('n'));
      expect(ids(q), 'abncd');
      expect(q.addNew([t('a'), t('z'), t('z')]), 1);
      expect(ids(q), 'abncdz');
      q.shuffleUpcoming(Random(1));
      expect(ids(q).substring(0, 2), 'ab');
      expect((ids(q).split('')..sort()).join(), 'abcdnz');
    });
  });

  group('pages', () {
    test('a search row', () {
      final s = parseRows({
        'contents': [
          row([
            [run('Song')],
            [
              run('One', 'ARTIST'),
              run(' & '),
              run('Two', 'ARTIST'),
              run(' • '),
              run('Disc', 'ALBUM'),
              run(' • '),
              run('3:05'),
            ],
          ]),
        ],
      }).single;
      expect(
        (s.title, s.artist, s.album, s.duration),
        ('Song', 'One, Two', 'Disc', const Duration(minutes: 3, seconds: 5)),
      );
    });

    test('an artist without a page, and rows that are not songs', () {
      final s = parseRows([
        row([
          [run('Song')],
          [run('Song'), run(' • '), run('Nobody'), run(' • '), run('1:02:03')],
        ]),
        {
          'musicResponsiveListItemRenderer': {'flexColumns': []},
        },
      ]).single;
      expect((s.artist, s.duration), ('Nobody', const Duration(hours: 1, minutes: 2, seconds: 3)));
    });

    test('audio: Opus first, the original over a dub', () {
      final f = [
        {'itag': 140, 'url': 'aac'},
        {
          'itag': 251,
          'url': 'dub',
          'audioTrack': {'audioIsDefault': false},
        },
        {
          'itag': 251,
          'url': 'original',
          'audioTrack': {'audioIsDefault': true},
        },
      ];
      expect(pickAudio(f)!['url'], 'original');
      expect(pickAudio(f.sublist(0, 1))!['url'], 'aac');
      expect(
        pickAudio([
          {'itag': 251},
        ]),
        null,
        reason: 'no address',
      );
    });

    test('the audio list of an HLS master playlist', () {
      const m =
          '#EXTM3U\n#EXT-X-MEDIA:URI="https://m/233",TYPE=AUDIO,GROUP-ID="233"\n'
          '#EXT-X-MEDIA:URI="https://m/234",TYPE=AUDIO,GROUP-ID="234"\n';
      expect(hlsAudioPlaylist(m), Uri.parse('https://m/234'));
      expect(hlsAudioPlaylist('#EXTM3U'), null);
    });
  });

  group('lyrics', () {
    test('timing', () {
      final l = parseLrc('[ar:x]\n[00:10.50]b\n[00:01.05][00:20]a\n');
      expect(l.map((x) => '${x.at!.inMilliseconds}${x.text}'), ['1050a', '10500b', '20000a']);
      expect(lineAt(l, Duration.zero), -1);
      expect(lineAt(l, const Duration(seconds: 12)), 1);
      expect(lineAt(l, const Duration(hours: 1)), 2);
    });

    test("another recording's timing isn't used", () {
      final found = [
        {'duration': 300, 'syncedLyrics': '[00:01.00]long', 'plainLyrics': 'words'},
      ];
      expect(pickLyrics(found, const Duration(seconds: 200)).single.at, null);
      expect(pickLyrics(found, const Duration(seconds: 302)).single.text, 'long');
      expect(pickLyrics([], null), isEmpty);
      expect(plainTitle('Kesariya (From "Brahmastra")'), 'Kesariya');
      expect(plainTitle('(Untitled)'), '(Untitled)');
    });
  });

  test('the library is there after a restart, and survives a damaged entry', () async {
    SharedPreferences.setMockInitialValues({'recent': 'not json'});
    final prefs = await SharedPreferences.getInstance();
    final l = Library(prefs);
    expect(l.recent, isEmpty);
    l
      ..toggleLike(t('a'))
      ..toggleLike(t('b'))
      ..toggleLike(t('a'))
      ..played(t('c'))
      ..played(t('d'))
      ..played(t('c'));
    final again = Library(prefs);
    expect(again.liked.map((t) => t.id), ['b']);
    expect(again.recent.map((t) => t.id), ['c', 'd']);
  });

  group('word-timed lyrics', () {
    test('times are read in each way they are written', () {
      expect(ttmlTime('1:02.345').inMilliseconds, 62345);
      expect(ttmlTime('12.5s').inMilliseconds, 12500);
      expect(ttmlTime('250ms').inMilliseconds, 250);
      expect(ttmlTime('01:00:01.000').inMilliseconds, 3601000);
    });

    test('words keep their place in the line, with the voices behind it', () {
      final l = parseTtml('''
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><head/><body><div>
  <p begin="1.0" end="3.0">
    <span begin="1.0" end="1.5">Hel</span><span begin="1.5" end="2.0">lo</span>
    <span begin="2.0" end="3.0">there</span>
    <span ttm:role="x-bg"><span begin="2.5" end="3.5">(yeah)</span></span>
  </p>
  <p begin="10.0" end="11.0">Line two</p></div></body></tt>''');
      expect([for (final x in l) x.text], ['Hello there (yeah)', 'Line two']);
      expect([for (final w in l.first.words) l.first.text.substring(w.from, w.to)], ['Hel', 'lo', 'there', '(yeah)']);
      expect(l.first.words[2].start, const Duration(seconds: 2));
      expect(l.last.words, isEmpty);
      expect(parseTtml('<broken'), isEmpty);
    });

    test('they are taken over others, and others stand in when that service is down', () async {
      const t = Track(id: 'v', title: 'Song', artist: 'Singer', duration: Duration(seconds: 100));
      var down = false;
      http.Response reply(http.Request r) {
        if (r.url.host == 'lrclib.net') return http.Response('[{"duration":100,"syncedLyrics":"[00:01.00]line"}]', 200);
        if (down) return http.Response('', 503);
        return http.Response(
          jsonEncode({
            'data': {
              'format': 'ttml',
              'lyrics':
                  '<tt><body><div><p begin="1s" end="2s"><span begin="1s" end="2s">word</span></p></div></body></tt>',
              'submitter': {'displayName': 'someone'},
            },
          }),
          200,
        );
      }

      LyricsApi api() => LyricsApi(client: MockClient((r) async => reply(r)));
      final best = (await api().of(t))!;
      expect((best.byWord, best.source), (true, 'Unison • ${tr('player-lyrics-submitted-by', {'name': 'someone'})}'));
      down = true;
      expect((await api().of(t))!.lines.single.text, 'line');
    });
  });

  test("a cover's accent is its strongest hue, or gray for a gray cover", () {
    Uint8List cover(int Function(int) color) {
      final px = Uint8List(400);
      for (var i = 0; i < 100; i++) {
        final c = color(i);
        px.setAll(i * 4, [c >> 16 & 255, c >> 8 & 255, c & 255, 255]);
      }
      return px;
    }

    final blue = accentOf(cover((i) => i < 80 ? 0x101010 : 0x2050D0)).accent;
    expect(blue.b > blue.r && blue.b > blue.g, true);
    expect(accentOf(cover((i) => 0x202020)).accent, const Color(0xFFD2D2D2));
  });
}
