import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:music_mobile/data/lyrics.dart';
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/data/music_api.dart';
import 'package:music_mobile/data/page_cache.dart';
import 'package:music_mobile/data/song_cache.dart';
import 'package:music_mobile/data/taste.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

String _album(String id, String title) => jsonEncode({
  'contents': {
    'musicCarouselShelfRenderer': {
      'header': {
        'title': {
          'runs': [
            {'text': 'Albums'},
          ],
        },
      },
      'contents': [
        {
          'musicTwoRowItemRenderer': {
            'title': {
              'runs': [
                {'text': title},
              ],
            },
            'navigationEndpoint': {
              'browseEndpoint': {'browseId': id},
            },
          },
        },
      ],
    },
  },
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('duotone_cache'));
  tearDown(() => folder.deleteSync(recursive: true));

  Future<void> until(bool Function() yes) async {
    for (var i = 0; i < 100 && !yes(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(yes(), true);
  }

  List<File> files() => folder.listSync().whereType<File>().where((f) => !f.path.contains('.')).toList();

  test('a page seen before is there at once, is asked for again when old, and works offline', () async {
    var asked = 0, offline = false, body = _album('MPREb_1', 'First');
    final api = MusicApi(
      pages: PageCache(folder),
      client: MockClient((r) async {
        if (offline) throw http.ClientException('no connection');
        if (r.url.path.length < 2) return http.Response('"VISITOR_DATA":"v"', 200);
        asked++;
        return http.Response(body, 200);
      }),
    );
    Future<String> title({bool known = false}) async {
      Future<List<Shelf>> f() => api.page(const PageLink('VLx'));
      return (known ? await api.known(f) : await f())?.first.collections.first.title ?? 'none';
    }

    expect(await title(known: true), 'none');
    expect(await title(), 'First');
    await until(() => files().length == 1);
    body = _album('MPREb_1', 'Second');
    expect((await title(known: true), await title(), asked), ('First', 'First', 1));
    // The listener pulls down.
    expect((await Ask.anew.run(title), asked), ('Second', 2));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await title(known: true), 'Second');
    // An hour later.
    files().single.setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 1)));
    body = _album('MPREb_1', 'Third');
    expect((await title(known: true), await title(), asked), ('Second', 'Third', 3));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    offline = true;
    expect(await title(known: true), 'Third');
  });

  test('an empty page is not kept, nor a radio, nor another language\'s', () async {
    var body = '{}';
    final api = MusicApi(
      pages: PageCache(folder),
      client: MockClient((r) async => http.Response(r.url.path.length < 2 ? '"VISITOR_DATA":"v"' : body, 200)),
    );
    await api.page(const PageLink('VLx'));
    body = jsonEncode({'playlistPanelVideoRenderer': <String, Object>{}});
    await api.radio('abc');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(files(), isEmpty);
    body = _album('MPREb_1', 'English');
    await api.page(const PageLink('VLx'));
    await until(() => files().length == 1);
    api.language = 'hi';
    expect(await api.known(() => api.page(const PageLink('VLx'))), null);
  });

  test('lyrics found once are not asked for again', () async {
    var asked = 0;
    LyricsApi api() => LyricsApi(
      client: KeptClient(
        MockClient((r) async {
          asked++;
          if (r.url.host != 'lrclib.net') return http.Response('', 404);
          return http.Response.bytes(
            utf8.encode(
              jsonEncode([
                {'duration': 200, 'syncedLyrics': '[00:01.00]तुम ही हो\n[00:05.00]अब तुम ही हो और कोई नहीं यहाँ'},
              ]),
            ),
            200,
          );
        }),
        PageCache(folder),
        const Duration(days: 14),
      ),
    );
    expect((await api().of(song('a')))!.lines.first.text, 'तुम ही हो');
    await until(() => files().length == 1);
    final before = asked;
    expect((await api().of(song('a')))!.lines.first.text, 'तुम ही हो');
    // Only the source that had none is asked again.
    expect(asked, before + 2);
  });

  test('what is oldest makes room', () async {
    for (final (i, n) in ['old', 'mid', 'new'].indexed) {
      File('${folder.path}/$n')
        ..writeAsBytesSync(List.filled(100, 0))
        ..setLastModifiedSync(DateTime(2026, 1, i + 1));
    }
    await trim(folder, 250);
    expect({for (final f in files()) f.uri.pathSegments.last}, {'mid', 'new'});
  });

  final sound = List.generate(3000, (i) => i % 256);
  SongCache songs() => SongCache(folder, client: MockClient((r) async => http.Response.bytes(sound, 206)));
  Future<AudioStream> found({bool hls = false}) async => AudioStream(
    url: Uri.parse('https://a.test/x'),
    userAgent: 'ua',
    hls: hls,
    expires: DateTime.now(),
    size: sound.length,
    loudnessDb: -7.5,
  );

  test('a kept song is there after a restart, with how loud it is', () async {
    await songs().keep('ab-_1', found);
    File('${folder.path}/cd.part').writeAsStringSync('half');
    final again = songs();
    expect(again.of('ab-_1')!.loudness, -7.5);
    expect(again.of('ab-_1')!.file.readAsBytesSync(), sound);
    expect(folder.listSync().length, 1);
    // Android emptied the folder.
    again.of('ab-_1')!.file.deleteSync();
    expect((again.has('ab-_1'), again.of('ab-_1')), (false, null));
    // One that fails leaves nothing, and one in pieces isn't kept.
    await again.keep('hls', () => found(hls: true));
    await again.keep('no', () async => throw const MusicException('no'));
    expect(folder.listSync(), isEmpty);
  });

  test('the player starts from it, and does without when it is broken', () async {
    final audio = useFakeAudio();
    SharedPreferences.setMockInitialValues({});
    final kept = songs();
    await kept.keep('a', found);
    final made = await makePlayer(await SharedPreferences.getInstance(), kept: kept);
    await made.player.playAll([song('a')]);
    expect(audio.loaded.last, 'a~-7.5.audio');
    expect(made.api.asked, isEmpty);
    audio.brokenOnce.add('a~-7.5.audio');
    await made.player.playAll([song('a')]);
    await until(() => audio.loaded.last == 'a');
    expect(kept.has('a'), false);
    await made.player.pause();
  });

  test('songs liked or heard through are worth keeping', () async {
    SharedPreferences.setMockInitialValues({});
    final liked = <Track>[];
    final t = Taste(await SharedPreferences.getInstance(), liked: () => liked);
    expect(t.returnsTo(song('a')), false);
    t.heard(song('a'), 1);
    liked.add(song('b'));
    expect((t.returnsTo(song('a')), t.returnsTo(song('b')), t.returnsTo(song('c'))), (true, true, false));
  });
}
