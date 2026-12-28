import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:music_mobile/data/words.dart';
import 'package:music_mobile/data/downloads.dart';
import 'package:music_mobile/data/sponsorblock.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => useLanguage('en-US'));
  late Directory folder;
  late SharedPreferences prefs;
  late FakeApi api;
  final data = List<int>.generate(5000000, (i) => i % 251);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    folder = Directory.systemTemp.createTempSync('duotone_test');
    api = FakeApi()
      ..size = data.length
      ..loudness = 3;
  });
  tearDown(() => folder.deleteSync(recursive: true));

  http.Client server({int? failAt}) => MockClient((r) async {
    final m = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(r.headers['Range']!)!;
    final from = int.parse(m[1]!);
    if (failAt != null && from >= failAt) return http.Response('', 403);
    return http.Response.bytes(data.sublist(from, min(int.parse(m[2]!) + 1, data.length)), 206);
  });

  Future<void> done(Downloads d) async {
    while (d.now != null) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  test('a song is saved whole, and is there after a restart until deleted', () async {
    final d = Downloads(prefs, api, folder, client: server())..add([song('a'), song('b'), song('a')]);
    expect(d.isPending(song('b')), true);
    await done(d);
    expect(d.tracks.map((t) => t.id), ['b', 'a']);
    expect(d.saved('a')!.file.readAsBytesSync(), data);

    final again = Downloads(prefs, api, folder);
    expect((again.isSaved(song('a')), again.saved('a')!.loudnessDb, again.bytes), (true, 3, 2 * data.length));
    await again.remove(song('a'));
    expect(folder.listSync().length, 1);
    folder.listSync().single.deleteSync();
    expect(Downloads(prefs, api, folder).tracks, isEmpty, reason: 'the files are gone');
  });

  test('one that breaks off leaves nothing behind, and says so', () async {
    final d = Downloads(prefs, api, folder, client: server(failAt: 3000000));
    final said = <String>[];
    d.messages.listen(said.add);
    d.add([song('a')]);
    await done(d);
    await Future<void>.delayed(Duration.zero);
    expect((d.isSaved(song('a')), folder.listSync().length, said.length), (false, 0, 1));
  });

  test('one served in segments is put together, without their tags', () async {
    api.hls = true;
    final client = MockClient((r) async {
      if (r.url.path == '/a') return http.Response('#EXTM3U\n#EXTINF:5,\nseg1\n#EXTINF:5,\nhttps://o.test/seg2\n', 200);
      final id3 = [0x49, 0x44, 0x33, 4, 0, 0, 0, 0, 0, 3, 9, 9, 9];
      return http.Response.bytes([...id3, 0xFF, 0xF1, r.url.path == '/seg1' ? 1 : 2], 200);
    });
    final d = Downloads(prefs, api, folder, client: client)..add([song('a')]);
    await done(d);
    expect(d.saved('a')!.file.readAsBytesSync(), [0xFF, 0xF1, 1, 0xFF, 0xF1, 2]);
  });

  test('one that is cancelled is not kept', () async {
    final d = Downloads(prefs, api, folder, client: server())..add([song('a'), song('b')]);
    await d.remove(song('b'));
    await d.remove(song('a'));
    await done(d);
    expect((d.tracks.length, folder.listSync().length), (0, 0));
  });

  test("SponsorBlock's answer: this video's parts, in order", () {
    Map<String, dynamic> part(num a, num b, [String type = 'skip']) => {
      'segment': [a, b],
      'actionType': type,
      'videoDuration': 200,
    };
    final s = parseSegments([
      {
        'videoID': 'other',
        'segments': [part(1, 9)],
      },
      {
        'videoID': 'x',
        'segments': [part(100, 110), part(0, 4.5), part(5, 5.2), part(20, 30, 'mute')],
      },
    ], 'x');
    expect(s.map((s) => (s.start.inSeconds, s.end.inMilliseconds)), [(0, 4500), (100, 110000)]);
    expect(s.first.fits(const Duration(seconds: 202)), true);
    expect(s.first.fits(const Duration(seconds: 240)), false);
  });
}
