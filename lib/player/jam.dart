import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../data/models.dart';
import '../data/settings.dart';
import '../data/words.dart';
import 'player.dart';

/// Listening together, in ytm-rs's own rooms (`jam.rs`, `server/README.md`), so its
/// listeners and this app's can be in one. A small relay passes the host's queue and
/// position on; everyone plays the songs from YouTube themselves.
class Jam extends ChangeNotifier {
  Jam(this._player, this._settings) {
    _player.addListener(_changed);
  }

  /// The relay ytm-rs's maintainer runs. Settings takes another's address.
  static const server = 'wss://jam.aerimusic.app';
  static const _letters = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';

  final Player _player;
  final Settings _settings;
  final _messages = StreamController<String>.broadcast();
  Stream<String> get messages => _messages.stream;

  String? code;
  String _you = '';
  String _host = '';
  List<({String id, String name})> members = [];

  /// What guests may do.
  bool guestsAdd = true;
  bool guestsControl = false;
  bool connecting = false;
  bool get active => code != null && !connecting;
  bool get hosting => active && _you == _host;
  bool get guest => active && !hosting;
  bool isHost(String id) => id == _host;

  WebSocket? _socket;
  Timer? _beat;
  int _offset = 0;
  int _retries = 0;
  int _run = 0;
  bool _created = false;
  String _sent = '';

  /// Who added a song, by its id.
  final addedBy = <String, String>{};

  Future<void> start() {
    final r = Random.secure();
    return _open([for (var i = 0; i < 6; i++) _letters[r.nextInt(_letters.length)]].join(), create: true);
  }

  /// [text] is a code, or a link that ends in one.
  Future<void> join(String text) async {
    final found = RegExp('[$_letters]{6}\$').firstMatch(text.trim().toUpperCase());
    if (found == null) return _messages.add(tr('jam-code-length'));
    await _open(found[0]!, create: false);
  }

  Future<void> _open(String room, {required bool create}) async {
    if (code != null && _retries == 0) leave();
    final run = ++_run;
    code = room;
    _created = create;
    connecting = true;
    notifyListeners();
    final own = _settings.jamServer.trim();
    final base = (own.isEmpty ? server : own).replaceFirst(RegExp(r'/+$'), '').replaceFirst(RegExp('^http'), 'ws');
    try {
      final socket = await WebSocket.connect(
        Uri.parse('$base/jam/$room')
            .replace(
              queryParameters: {
                'create': create ? '1' : '0',
                'name': _settings.jamName.trim().isEmpty ? tr('jam-guest') : _settings.jamName.trim(),
                'v': '1',
              },
            )
            .toString(),
      ).timeout(const Duration(seconds: 12));
      if (run != _run) {
        unawaited(socket.close());
        return;
      }
      _socket = socket;
      _beat = Timer.periodic(const Duration(seconds: 5), (t) {
        if (t.tick % 4 == 0) _socket?.add('ping');
        if (t.tick % 6 == 1) _send({'t': 'ping', 'c': _now});
        if (hosting) _tick();
      });
      socket.listen(
        (m) => run == _run && m is String ? _got(m) : null,
        onDone: () => run == _run ? _dropped() : null,
        onError: (Object _) {},
      );
    } catch (e) {
      debugPrint('jam: $e');
      if (run == _run) _dropped();
    }
  }

  void _dropped() {
    _beat?.cancel();
    if (_welcomed && _retries < 6) {
      _retries++;
      connecting = true;
      notifyListeners();
      final (run, room) = (_run, code!);
      // The room outlives a short absence.
      Timer(Duration(seconds: 2 * _retries), () {
        if (run == _run) unawaited(_open(room, create: false));
      });
      return;
    }
    _closed(tr('jam-connection-lost'));
  }

  bool _welcomed = false;

  void _closed(String? why) {
    _run++;
    _beat?.cancel();
    unawaited(_socket?.close());
    _socket = null;
    code = null;
    members = [];
    connecting = false;
    _welcomed = false;
    _retries = 0;
    _sent = '';
    addedBy.clear();
    _player.guest = null;
    if (why != null) _messages.add(why);
    notifyListeners();
  }

  void leave() {
    if (code == null) return;
    _send(hosting ? {'t': 'end'} : {'t': 'bye'});
    _closed(null);
  }

  void setGuests({bool? add, bool? control}) {
    guestsAdd = add ?? guestsAdd;
    guestsControl = control ?? guestsControl;
    _send({'t': 'control', 'on': guestsControl, 'queue': guestsAdd});
    notifyListeners();
  }

  int get _now => DateTime.now().millisecondsSinceEpoch;
  void _send(Map<String, dynamic> m) => _socket?.add(jsonEncode(m));

  void _got(String text) {
    if (text == 'pong') return;
    final Map<String, dynamic> m;
    try {
      m = jsonDecode(text) as Map<String, dynamic>;
      _take(m);
    } catch (e) {
      debugPrint('jam: $e');
    }
  }

  void _take(Map<String, dynamic> m) {
    switch (m['t']) {
      case 'welcome':
        _you = m['you'] as String;
        _host = m['host'] as String;
        _offset = (m['now'] as int) - _now;
        guestsControl = m['control'] as bool;
        guestsAdd = m['queue'] as bool? ?? true;
        members = _members(m['members']);
        connecting = false;
        if (!_welcomed) _messages.add(tr(_created ? 'jam-started' : 'jam-joined'));
        _welcomed = true;
        _retries = 0;
        if (hosting) {
          _player.guest = null;
          _sent = '';
          _state();
        } else {
          _player.guest = _ask;
          if (m['state'] case final Map<String, dynamic> s) _follow(s);
          if (m['tick'] case final Map<String, dynamic> t) _at(t);
        }
        notifyListeners();
      case 'members':
        final was = hosting;
        _host = m['host'] as String;
        members = _members(m['members']);
        if (hosting && !was) {
          _player.guest = null;
          _messages.add(tr('jam-became-host'));
        }
        notifyListeners();
      case 'control':
        guestsControl = m['on'] as bool;
        guestsAdd = m['queue'] as bool? ?? true;
        notifyListeners();
      case 'state' when guest:
        _follow(m);
      case 'tick' when guest:
        _at(m);
      case 'req' when hosting:
        _asked('${m['name']}', m['cmd'] as Map<String, dynamic>);
      case 'pong':
        final (sent, at) = (m['c'] as int, m['s'] as int);
        _offset = at + (_now - sent) ~/ 2 - _now;
      case 'error':
        final code = '${m['code']}';
        final said = switch (code) {
          'not_found' => tr('jam-not-found'),
          'taken' => tr('jam-code-taken'),
          'full' => tr('jam-full'),
          'rate' => tr('jam-slow-down'),
          'denied' => tr('jam-host-only'),
          _ => m['msg'] as String? ?? code,
        };
        // A request turned down leaves the room going.
        connecting ? _closed(said) : _messages.add(said);
      case 'ended':
        _closed(tr('jam-host-ended'));
    }
  }

  static List<({String id, String name})> _members(Object? v) => [
    for (final m in v as List) (id: '${(m as Map)['id']}', name: '${m['name']}'),
  ];

  // ---- The host's side

  void _changed() {
    if (hosting) _state();
  }

  void _state() {
    final t = _player.current;
    final state = {
      't': 'state',
      'queue': [for (final t in _player.tracks) jamTrack(t)],
      'index': max(0, _player.index),
      'by': addedBy,
      'owner': <String, String>{},
      'vid': t?.id ?? '',
      'playing': _player.playing && !_player.loading,
    };
    final text = jsonEncode(state);
    // The player tells of every little thing; the room only hears what matters to it.
    if (text == _sent) return;
    _sent = text;
    _send({...state, 'pos': _player.position.inMilliseconds});
  }

  void _tick() {
    final t = _player.current;
    if (t == null) return;
    _send({
      't': 'tick',
      'vid': t.id,
      'pos': _player.position.inMilliseconds,
      'playing': _player.playing && !_player.loading,
    });
  }

  /// The host moved within the song.
  void seeked() {
    if (hosting) _tick();
  }

  void _asked(String name, Map<String, dynamic> cmd) {
    final track = cmd['track'] is Map<String, dynamic> ? peerTrack(cmd['track'] as Map<String, dynamic>) : null;
    switch (cmd['k']) {
      case 'add' || 'next' when guestsAdd && track != null:
        addedBy[track.id] = name;
        cmd['k'] == 'add' ? _player.queueLast(track) : _player.queueNext(track);
        _messages.add(
          tr(cmd['k'] == 'add' ? 'jam-guest-added' : 'jam-guest-queued-next', {'name': name, 'title': track.title}),
        );
      case 'toggle' when guestsControl:
        unawaited(_player.toggle());
      case 'skip' when guestsControl:
        unawaited(_player.skipToNext());
      case 'prev' when guestsControl:
        unawaited(_player.skipToPrevious());
      case 'seek' when guestsControl:
        unawaited(_player.seek(Duration(milliseconds: cmd['pos'] as int)));
      case 'jump' when guestsControl:
        unawaited(_player.jumpTo(cmd['index'] as int));
    }
  }

  // ---- A guest's side

  /// What the listener does here is asked of the host instead. True when it was.
  bool _ask(Map<String, dynamic> cmd) {
    final adds = cmd['k'] == 'add' || cmd['k'] == 'next';
    if (cmd['k'] == 'queue') {
      _messages.add(tr('jam-host-only-queue'));
    } else if (adds && !guestsAdd) {
      _messages.add(tr('jam-adding-off'));
    } else if (!adds && !guestsControl) {
      _messages.add(tr('jam-host-only-playback'));
    } else {
      final track = cmd['track'];
      _send({
        't': 'req',
        'cmd': {...cmd, if (track is Track) 'track': jamTrack(track)},
      });
      if (adds) _messages.add(tr(cmd['k'] == 'add' ? 'jam-added' : 'jam-next'));
    }
    return true;
  }

  /// Where the host is by now, for a position stamped with the relay's clock.
  Duration _since(Map<String, dynamic> m) {
    final age = m['playing'] == true ? (_now + _offset - (m['ts'] as int)).clamp(0, 60000) : 0;
    return Duration(milliseconds: (m['pos'] as int) + age);
  }

  void _follow(Map<String, dynamic> m) {
    final queue = [for (final t in m['queue'] as List) peerTrack(t as Map<String, dynamic>)];
    // Without one of its songs, the place in the queue would be another.
    if (queue.any((t) => t == null)) return;
    addedBy
      ..clear()
      ..addAll({for (final e in (m['by'] as Map? ?? const {}).entries) '${e.key}': '${e.value}'});
    unawaited(_player.follow(queue.nonNulls.toList(), m['index'] as int, _since(m), playing: m['playing'] == true));
  }

  void _at(Map<String, dynamic> m) {
    if (_player.current?.id != m['vid']) return;
    unawaited(_player.follow(null, 0, _since(m), playing: m['playing'] == true));
  }

  @override
  void dispose() {
    _player.removeListener(_changed);
    leave();
    super.dispose();
  }
}

/// A song in the form ytm-rs has it.
Map<String, dynamic> jamTrack(Track t) => {
  'id': t.id,
  'title': t.title,
  'artists': [
    for (final (i, a) in t.artist.split(', ').indexed) {'name': a, 'id': i == 0 ? t.artistId : null},
  ],
  'album': t.album == null ? null : {'name': t.album, 'id': t.albumId},
  'duration': t.duration?.inSeconds,
  'thumbs': [
    if (t.artUrl != null) {'url': t.art(544), 'width': 544, 'height': 544},
  ],
  'track_nr': null,
  'plays': null,
  if (t.explicit) 'explicit': true,
  if (t.video) 'video': true,
};

final _videoId = RegExp(r'^[A-Za-z0-9_-]{11}$');

/// A song from someone else in the room, who could send anything: only with a YouTube id,
/// and a picture only from YouTube's own hosts. Null for others.
bool isVideoId(String id) => _videoId.hasMatch(id);

Track? peerTrack(Map<String, dynamic> j) {
  final id = j['id'];
  if (id is! String || !_videoId.hasMatch(id)) return null;
  bool ours(Object? u) {
    final uri = u is String ? Uri.tryParse(u) : null;
    return uri != null &&
        uri.scheme == 'https' &&
        uri.userInfo.isEmpty &&
        const ['ytimg.com', 'googleusercontent.com', 'ggpht.com'].any((d) => uri.host == d || uri.host.endsWith('.$d'));
  }

  final artists = (j['artists'] as List? ?? const []).whereType<Map<String, dynamic>>().toList();
  final album = j['album'];
  return Track(
    id: id,
    title: '${j['title']}',
    artist: [for (final a in artists) '${a['name']}'].join(', '),
    artistId: artists.firstOrNull?['id'] as String?,
    album: album is Map ? album['name'] as String? : null,
    albumId: album is Map ? album['id'] as String? : null,
    duration: j['duration'] is int ? Duration(seconds: (j['duration'] as int).clamp(0, 86400)) : null,
    artUrl: (j['thumbs'] as List? ?? const []).map((t) => t is Map ? t['url'] : null).where(ours).lastOrNull as String?,
    explicit: j['explicit'] == true,
    video: j['video'] == true || j['music_video'] == true,
  );
}
