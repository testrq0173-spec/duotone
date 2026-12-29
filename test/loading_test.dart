import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:music_mobile/data/load_log.dart';
import 'package:music_mobile/data/music_api.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// YouTube, whose song files are whole or [cut] off after 1 MiB.
class _Tube {
  _Tube({this.cut = false});
  bool cut;
  final asked = <String>[];

  /// What to do with the first request of a kind, instead of answering.
  final first = <String, Future<http.Response> Function()>{};

  late final client = MockClient((r) async {
    final what = switch (r.url.path) {
      '' || '/' => 'home',
      '/youtubei/v1/player' => 'player',
      '/videoplayback' => 'file',
      '/list' => 'list',
      '/youtubei/v1/browse' => 'browse',
      final p => p,
    };
    asked.add(what);
    if (first.remove(what) case final act?) return act();
    return switch (what) {
      'home' => http.Response('"VISITOR_DATA":"v${asked.length}" "INNERTUBE_CLIENT_VERSION":"1.2"', 200),
      'player' => http.Response(
        jsonEncode({
          'playabilityStatus': {'status': 'OK'},
          'streamingData': {
            'expiresInSeconds': '21540',
            'hlsManifestUrl': 'https://m.test/list',
            'adaptiveFormats': [
              {'itag': 251, 'url': 'https://g.test/videoplayback?id=1', 'contentLength': '4000000'},
            ],
          },
        }),
        200,
      ),
      'file' => http.Response('', cut ? 403 : 206),
      'browse' => http.Response(
        jsonEncode({
          'contents': {
            'musicCarouselShelfRenderer': {
              'header': {
                'title': {
                  'runs': [
                    {'text': 'Quick picks'},
                  ],
                },
              },
              'contents': [
                {
                  'musicTwoRowItemRenderer': {
                    'title': {
                      'runs': [
                        {'text': 'An album'},
                      ],
                    },
                    'navigationEndpoint': {
                      'browseEndpoint': {'browseId': 'MPREb_1'},
                    },
                  },
                },
              ],
            },
          },
        }),
        200,
      ),
      _ => http.Response(
        '#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="234",NAME="Default",DEFAULT=YES,URI="https://m.test/audio"\n',
        200,
      ),
    };
  });
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('the visitor and what plays for them are found out once, also across starts', () async {
    final prefs = await SharedPreferences.getInstance();
    for (final cut in [false, true]) {
      await prefs.clear();
      final tube = _Tube(cut: cut);
      final api = MusicApi(client: tube.client, prefs: prefs);
      expect((await api.stream('a')).hls, cut);
      expect(tube.asked, containsAll(['home', 'player', 'file']));
      tube.asked.clear();
      expect((await api.stream('b')).hls, cut);
      expect(tube.asked, cut ? ['player', 'list'] : ['player']);
      await pumpEventQueue();
      tube.asked.clear();
      expect((await MusicApi(client: tube.client, prefs: prefs).stream('c')).hls, cut);
      expect(tube.asked, cut ? ['player', 'list'] : ['player']);
    }
  });

  test('a song that just failed is checked again', () async {
    final tube = _Tube();
    final api = MusicApi(client: tube.client);
    await api.stream('a');
    tube.cut = true;
    expect((await api.stream('a')).hls, false);
    expect((await api.stream('a', sure: true)).hls, true);
    expect((await api.stream('b')).hls, true);
  });

  test('a stuck or broken request is asked again, long before its timeout', () async {
    final tube = _Tube();
    final api = MusicApi(client: tube.client);
    await api.stream('a');
    tube.asked.clear();
    tube.first['player'] = () => Completer<http.Response>().future;
    final watch = Stopwatch()..start();
    await api.stream('b');
    expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
    expect(tube.asked, ['player', 'player']);
    tube.first['player'] = () => throw http.ClientException('Connection reset');
    await api.stream('c');
    expect(loadLog.join('\n'), allOf(contains('second try'), contains('Connection reset')));
  });

  test('a check that gets no answer leaves the song playable', () async {
    final tube = _Tube();
    tube.first['file'] = () => throw http.ClientException('gone');
    final api = MusicApi(client: tube.client);
    expect((await api.stream('a')).hls, false);
  });

  test('a refused visitor from an earlier start is replaced', () async {
    final prefs = await SharedPreferences.getInstance();
    final tube = _Tube();
    await MusicApi(client: tube.client, prefs: prefs).stream('a');
    await pumpEventQueue();
    tube.asked.clear();
    tube.first['player'] = () async => http.Response('', 403);
    final api = MusicApi(client: tube.client, prefs: prefs);
    await api.stream('b');
    expect(tube.asked, contains('player'));
    expect(tube.asked.where((a) => a == 'player').length, greaterThan(1));
  });

  test('a page refused at random is asked for again, and home is kept', () async {
    final prefs = await SharedPreferences.getInstance();
    final tube = _Tube();
    final api = MusicApi(client: tube.client, prefs: prefs);
    expect(api.lastHome(), isNull);
    tube.first['browse'] = () async => http.Response('', 403);
    final feed = await api.home();
    await api.keepHome(feed);
    expect(tube.asked, ['home', 'browse', 'browse']);
    expect(feed.shelves.single.collections.single.title, 'An album');
    final later = MusicApi(client: tube.client, prefs: prefs);
    expect(later.lastHome()!.shelves.single.title, feed.shelves.single.title);
    later.region = 'US';
    expect(later.lastHome(), isNull);
  });

  test('a song refused as a robot gets a new visitor', () async {
    final tube = _Tube();
    final api = MusicApi(client: tube.client);
    await api.stream('a');
    tube.asked.clear();
    http.Response robot() => http.Response(
      jsonEncode({
        'playabilityStatus': {'status': 'LOGIN_REQUIRED', 'reason': 'Sign in to confirm you’re not a bot'},
      }),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
    var n = 0;
    Future<http.Response> no() async {
      if (++n < 2) tube.first['player'] = no;
      return robot();
    }

    tube.first['player'] = no;
    expect((await api.stream('b')).url.host, 'g.test');
    expect(tube.asked, containsAllInOrder(['player', 'player', 'home', 'player']));
  });
}
