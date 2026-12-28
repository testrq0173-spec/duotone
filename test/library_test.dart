import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_mobile/data/library.dart';
import 'package:music_mobile/data/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

Track _song(int i) => Track(id: 'song${'$i'.padLeft(7, '0')}', title: 'Song $i', artist: 'Someone');

Future<(Library, SharedPreferences)> _library([Map<String, Object> kept = const {}]) async {
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.resetStatic();
  SharedPreferences.setMockInitialValues(kept);
  final prefs = await SharedPreferences.getInstance();
  return (Library(prefs), prefs);
}

/// As over the network.
Map<String, dynamic> _sent(Map<String, dynamic> j) => jsonDecode(jsonEncode(j)) as Map<String, dynamic>;

void _swap(Library a, Library b) {
  final (x, y) = (a.beyond(_sent(b.have())), b.beyond(_sent(a.have())));
  for (final p in x) {
    b.takeIn(_sent(p));
  }
  for (final p in y) {
    a.takeIn(_sent(p));
  }
  expect(a.have(), b.have());
  expect(a.beyond(b.have()), isEmpty);
}

List<String> _titles(OwnPlaylist p) => [for (final t in p.tracks) t.title];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('two that were apart come to the same', () async {
    final (a, _) = await _library();
    final (b, _) = await _library();
    a
      ..toggleLike(_song(1))
      ..toggleLike(_song(2));
    b.toggleLike(_song(3));
    final p = a.newPlaylist('Road', [_song(1), _song(2), _song(3)]);
    _swap(a, b);
    final q = b.playlists.single;
    expect(b.liked, hasLength(3));
    expect(_titles(q), ['Song 1', 'Song 2', 'Song 3']);
    a
      ..moveIn(p, 2, 0)
      ..toggleLike(_song(3));
    b
      ..addTo(q, _song(4))
      ..removeFrom(q, _song(2));
    expect(b.addTo(q, _song(1)), isFalse);
    _swap(a, b);
    expect(_titles(p), ['Song 3', 'Song 1', 'Song 4']);
    expect(_titles(q), _titles(p));
    expect(b.isLiked(_song(3)), isFalse);
    a.deletePlaylist(p);
    _swap(a, b);
    expect(b.playlists, isEmpty);
  });

  test('what an older version kept is brought over, in order', () async {
    final old = {
      'liked': jsonEncode([_song(1).toJson(), _song(2).toJson()]),
      'playlists': jsonEncode([
        {'id': '17', 'name': 'New', 'tracks': [_song(5).toJson(), _song(4).toJson()]},
        {'id': '16', 'name': 'Old', 'tracks': <Object>[]},
      ]),
    };
    final (a, prefs) = await _library(old);
    void same(Library l) {
      expect([for (final t in l.liked) t.title], ['Song 1', 'Song 2']);
      expect([for (final p in l.playlists) p.name], ['New', 'Old']);
      expect(_titles(l.playlists.first), ['Song 5', 'Song 4']);
    }

    same(a);
    a
      ..toggleLike(_song(9))
      ..toggleLike(_song(9));
    same(Library(prefs)); // As kept by this version.
  });

  test('nonsense from another device is left out', () async {
    final (a, _) = await _library();
    final kept = a.takeIn({
      'likes': {
        'short': {'at': 1, 'track': {'id': 'short', 'title': 'x'}},
        _song(1).id: {'at': 1, 'track': {'id': _song(2).id, 'title': 'x'}},
        _song(3).id: 'x',
      },
      'lists': {'../x': <String, dynamic>{}, 'abc': 7},
    });
    expect(kept, isNull);
    expect(a.liked, isEmpty);
  });

  /// The same is in the PC's `src/shared.rs`.
  test('counts what it has as the PC does', () async {
    final (a, _) = await _library();
    Map<String, dynamic> song(int i, int at) => {
      'at': at,
      'track': {'id': _song(i).id, 'title': 'Song $i'},
    };
    final songs = {_song(1).id: song(1, 8), _song(2).id: song(2, 9), _song(3).id: {'at': 10}};
    a.takeIn({
      'likes': songs,
      'lists': {
        'abc': {'name': 'Road', 'made': 5, 'named': 6, 'ordered': 7, 'gone': false, 'order': [_song(2).id, _song(1).id], 'songs': songs},
      },
    });
    expect([a.have()['likes'], (a.have()['lists'] as Map)['abc']], const [
      '309a2f14c29aac89b1f6eab2d344a253',
      '854cd9b53a6559ff3c1ddc1e5a7b1a95',
    ]);
  });
}
