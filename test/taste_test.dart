import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_mobile/data/for_you.dart';
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/data/taste.dart';
import 'package:music_mobile/data/words.dart';
import 'package:music_mobile/player/play_queue.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

Track by(String artist, String id) => Track(id: id, title: id, artist: artist, artistId: 'UC$artist');
List<String> ids(Iterable<Track> t) => [for (final x in t) x.id];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => useLanguage('en-US'));
  late SharedPreferences prefs;
  var now = DateTime(2026, 12, 29, 20);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    now = DateTime(2026, 12, 29, 20);
  });
  Taste make({List<Track> liked = const [], List<Track> recent = const []}) =>
      Taste(prefs, liked: () => liked, recent: recent, now: () => now, random: Random(1));

  test('nothing known: lists stay as they came, an artist not twice in a row', () {
    final t = make();
    expect(t.isEmpty, true);
    expect(ids(t.rank([[by('A', 'a1'), by('B', 'b1'), by('C', 'c1')]])), ['a1', 'b1', 'c1']);
    expect(ids(t.rank([[by('A', 'a1'), by('A', 'a2'), by('B', 'b1')]])), ['a1', 'b1', 'a2']);
  });

  test('artists heard through come first, skipped ones last, and it is kept', () {
    var t = make();
    for (var i = 0; i < 3; i++) {
      t.heard(by('Good', 'g$i'), 0.95);
      t.heard(by('Bad', 'x$i'), 0.05, skipped: true);
    }
    // Something else picked early on isn't a skip.
    t.heard(by('Fine', 'f'), 0.05);
    t = make();
    expect(t.likes('Good'), greaterThan(0.4));
    expect(t.likes('Someone, Bad & Co'), lessThan(-0.4));
    expect(t.likes('Fine'), 0);
    now = now.add(const Duration(days: 3));
    final list = [by('Bad', 'n1'), by('New', 'n2'), by('Good', 'n3'), by('Bad', 'x1')];
    expect(ids(t.rank([list])), ['n3', 'n2', 'n1']);
    expect(t.seeds(4).single.artist, 'Good');
  });

  test('songs just heard are left out while there are others', () {
    final t = make()..heard(by('A', 'a'), 1);
    final many = [by('A', 'a'), for (var i = 0; i < 6; i++) by('N$i', 'n$i')];
    expect(ids(t.rank([many])), isNot(contains('a')));
    expect(ids(t.rank([[by('A', 'a'), by('B', 'b')]])), ['b', 'a']);
  });

  test('old taste gives way to new', () {
    final t = make()..heard(by('Then', 'o'), 1);
    now = now.add(const Duration(days: 60));
    t.heard(by('Now', 'n'), 1);
    expect(t.likes('Now'), greaterThan(t.likes('Then') * 3));
  });

  test('it begins from the songs played before there was a taste', () {
    final t = make(recent: [by('A', 'a'), by('B', 'b')]);
    expect(ids(t.seeds(2)).toSet(), {'a', 'b'});
  });

  test('songs that joined by themselves make way, the others stay', () {
    final q = PlayQueue()..replace([by('A', 'a')], 0);
    q.addNew([for (var i = 0; i < 4; i++) by('N', 'n$i')]);
    q.addAll([by('Mine', 'mine')]);
    expect(q.hasAuto, true);
    q.renew([by('X', 'x1'), by('X', 'x2')]);
    expect(ids(q.tracks), ['a', 'n0', 'mine', 'x1', 'x2']);
  });

  test('home is for this listener, before what everyone gets', () async {
    final t = make()..heard(by('Arijit', 'k'), 1);
    final api = FakeApi()
      ..shelves = const [
        Shelf(title: 'For everyone', collections: [Collection(browseId: 'VL1', title: 'Rock', subtitle: 'Others')]),
        Shelf(title: 'Romance', collections: [Collection(browseId: 'VL2', title: 'Love', subtitle: 'Pritam, Arijit')]),
      ]
      ..radios['k'] = [for (var i = 0; i < 9; i++) by('R$i', 'r$i')]
      ..near['k'] = [
        Shelf(title: 'You might also like', tracks: [for (var i = 0; i < 9; i++) by('S$i', 's$i')]),
        const Shelf(title: 'Recommended playlists', collections: [Collection(browseId: 'VLP', title: 'P', subtitle: '')]),
        const Shelf(title: 'Similar artists', collections: [Collection(browseId: 'UCz', title: 'Z', subtitle: '')]),
      ];
    final feed = await ForYou(api, t).home();
    final titles = [for (final s in feed.shelves) s.title];
    expect(titles.take(3), [tr('nav-quick-picks'), 'Recommended playlists', 'Similar artists']);
    expect(titles.skip(titles.length - 2), ['Romance', 'For everyone']);
    expect(feed.shelves.first.tracks.length, 18);
    // Nobody known yet: the page everyone gets.
    SharedPreferences.setMockInitialValues({});
    final new_ = Taste(await SharedPreferences.getInstance()..remove('taste'));
    expect((await ForYou(api, new_).home()).shelves.map((s) => s.title), ['For everyone', 'Romance']);
  });

  test('skips change what is to come, and a like brings more of it', () async {
    useFakeAudio();
    final made = await makePlayer(prefs);
    final (p, api) = (made.player, made.api);
    api.radios['a'] = [for (var i = 0; i < 9; i++) by('Dull', 'd$i')];
    await p.playWithRadio(by('A', 'a'));
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(ids(p.tracks).last, 'd8');
    api.radios['a'] = [for (var i = 0; i < 9; i++) by('B$i', 'b$i')];
    await p.skipToNext();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await p.skipToNext();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(ids(p.tracks).last, 'b8');
    expect(ids(p.tracks), isNot(contains('d8')));
    api.radios[p.current!.id] = [for (var i = 0; i < 9; i++) by('L$i', 'l$i')];
    p.liked(p.current!);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(ids(p.tracks), contains('l8'));
  });
}
