import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'music_api.dart';
import 'vault.dart';
import 'words.dart';

class _Play {
  const _Play(this.track, this.at);
  final Track track;

  /// Unix seconds when it started.
  final int at;

  Map<String, dynamic> toJson() => {'t': track.toJson(), 'at': at};
  factory _Play.fromJson(Map<String, dynamic> j) =>
      _Play(Track.fromJson(j['t'] as Map<String, dynamic>), j['at'] as int);
}

/// Sends what's played to Last.fm and ListenBrainz: "now playing" as a song starts, and a
/// play once half of it or 4 minutes were heard (both services' rule; songs under 30 s
/// don't count). Plays that can't be sent wait and go with the next one. After ytm-rs's
/// `lastfm.rs` and `listenbrainz.rs`.
///
/// Last.fm needs an API key, which this app hasn't one of: the listener enters their own.
class Scrobbler extends ChangeNotifier {
  Scrobbler(this._prefs, {Vault? vault, http.Client? client})
    : _vault = vault ?? Vault(_prefs),
      _http = client ?? http.Client();
  final SharedPreferences _prefs;
  final Vault _vault;
  final http.Client _http;

  String? _get(String k) {
    final v = _vault.get(k);
    return v == null || v.isEmpty ? null : v;
  }

  String? get lastfmKey => _get('lastfmKey');
  String? get _lastfmSecret => _get('lastfmSecret');
  String? get lastfmUser => _get('lastfmSession') == null ? null : _get('lastfmUser');
  String? get brainzUser => _get('brainzToken') == null ? null : _get('brainzUser');
  String get _brainzRoot => _get('brainzRoot') ?? 'https://api.listenbrainz.org/1/';

  // ---- Last.fm

  Future<void> setLastfmKey(String key, String secret) async {
    await _prefs.setString('lastfmKey', key.trim());
    await _vault.set('lastfmSecret', secret.trim());
    notifyListeners();
  }

  Future<Map<String, dynamic>> _lastfm(String method, Map<String, String> args, {bool signedIn = false}) async {
    final (key, secret) = (lastfmKey, _lastfmSecret);
    if (key == null || secret == null) throw const MusicException('Last.fm: no API key');
    final all = {'method': method, 'api_key': key, if (signedIn) 'sk': _get('lastfmSession') ?? '', ...args};
    final r = await _http
        .post(
          Uri.parse('https://ws.audioscrobbler.com/2.0/'),
          headers: {'User-Agent': 'Duotone/1.0'},
          body: {...all, 'api_sig': lastfmSign(all, secret), 'format': 'json'},
        )
        .timeout(const Duration(seconds: 15));
    final v = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    if (v['error'] case final int code) throw LastfmError(code, '${v['message']}');
    return v;
  }

  /// Has the listener allow the app on last.fm ([open] shows them the page), and waits
  /// until they have.
  Future<void> connectLastfm(Future<void> Function(Uri) open) async {
    final token = (await _lastfm('auth.getToken', {}))['token'] as String;
    await open(Uri.https('www.last.fm', '/api/auth/', {'api_key': lastfmKey!, 'token': token}));
    final until = DateTime.now().add(const Duration(minutes: 5));
    while (true) {
      await Future<void>.delayed(const Duration(seconds: 3));
      try {
        final s = (await _lastfm('auth.getSession', {'token': token}))['session'] as Map<String, dynamic>;
        await _prefs.setString('lastfmUser', s['name'] as String);
        await _vault.set('lastfmSession', s['key'] as String);
        return notifyListeners();
      } on LastfmError catch (e) {
        if (e.code != 14) rethrow; // 14: not allowed yet.
      } on TimeoutException {
        // The phone was in the browser; asked again.
      } on http.ClientException {
        // As above.
      }
      if (DateTime.now().isAfter(until)) throw MusicException(tr('settings-lastfm-not-allowed'));
    }
  }

  Future<void> disconnectLastfm() => _forget(const ['lastfmSession', 'lastfmUser', 'lastfmQueue']);

  // ---- ListenBrainz

  Future<void> connectBrainz(String token, String server) async {
    token = token.trim();
    if (token.isEmpty) throw MusicException(tr('settings-listenbrainz-token-missing'));
    var root = server.trim();
    if (root.isNotEmpty) {
      if (!root.contains('://')) root = 'https://$root';
      if (!root.endsWith('/')) root = '$root/';
      if (Uri.tryParse(root)?.host.isEmpty ?? true) throw MusicException(tr('settings-listenbrainz-server-invalid'));
    }
    final r = await _http
        .get(
          Uri.parse('${root.isEmpty ? 'https://api.listenbrainz.org/1/' : root}validate-token'),
          headers: {'Authorization': 'Token $token'},
        )
        .timeout(const Duration(seconds: 15));
    final Object? v;
    try {
      v = jsonDecode(r.body);
    } on FormatException {
      throw MusicException(tr('settings-listenbrainz-not-a-server'));
    }
    if (v is! Map || v['valid'] != true) throw MusicException(tr('settings-listenbrainz-token-refused'));
    await _prefs.setString('brainzRoot', root);
    await _prefs.setString('brainzUser', '${v['user_name']}');
    await _vault.set('brainzToken', token);
    notifyListeners();
  }

  Future<void> disconnectBrainz() => _forget(const ['brainzToken', 'brainzUser', 'brainzRoot', 'brainzQueue']);

  Future<void> _forget(List<String> keys) async {
    for (final k in keys) {
      await _vault.remove(k);
    }
    notifyListeners();
  }

  Future<void> _brainz(String type, List<_Play> plays) async {
    final r = await _http
        .post(
          Uri.parse('${_brainzRoot}submit-listens'),
          headers: {'Authorization': 'Token ${_get('brainzToken')}', 'Content-Type': 'application/json'},
          body: jsonEncode({
            'listen_type': type,
            'payload': [
              for (final p in plays)
                {
                  if (type != 'playing_now') 'listened_at': p.at,
                  'track_metadata': {
                    'artist_name': p.track.artist,
                    'track_name': p.track.title,
                    'release_name': ?p.track.album,
                    'additional_info': {
                      'media_player': 'Duotone',
                      'submission_client': 'Duotone',
                      'music_service': 'music.youtube.com',
                      'origin_url': 'https://music.youtube.com/watch?v=${p.track.id}',
                      'duration': ?p.track.duration?.inSeconds,
                    },
                  },
                },
            ],
          }),
        )
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw http.ClientException('listenbrainz ${r.statusCode}');
  }

  // ---- What plays

  Track? _now;
  int _since = 0;
  double _heard = 0;
  bool _counted = false;
  Duration? _last;

  void started(Track t) {
    if (t.episode) return;
    _now = t;
    _since = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _heard = 0;
    _counted = false;
    _last = null;
    final args = _args(t);
    if (lastfmUser != null) unawaited(_quiet(_lastfm('track.updateNowPlaying', args, signedIn: true)));
    if (brainzUser != null) unawaited(_quiet(_brainz('playing_now', [_Play(t, _since)])));
  }

  /// Told where the song is a few times a second; counts what was really heard.
  void at(Track? t, Duration position, Duration length) {
    final now = _now;
    if (now == null || t != now || _counted) return;
    final step = position - (_last ?? position);
    _last = position;
    if (step > Duration.zero && step < const Duration(seconds: 3)) _heard += step.inMilliseconds / 1000;
    if (length < const Duration(seconds: 30) || _heard < (length.inSeconds / 2).clamp(0, 240)) return;
    _counted = true;
    unawaited(_send(_Play(now, _since)));
  }

  static Map<String, String> _args(Track t, [String at = '']) => {
    'artist$at': t.artist.split(', ').first,
    'track$at': t.title,
    'album$at': ?t.album,
    'duration$at': ?t.duration?.inSeconds.toString(),
  };

  Future<void> _send(_Play p) async {
    if (lastfmUser != null) {
      await _flush('lastfmQueue', p, 50, (plays) async {
        await _lastfm('track.scrobble', {
          for (final (i, p) in plays.indexed) ...{..._args(p.track, '[$i]'), 'timestamp[$i]': '${p.at}'},
        }, signedIn: true);
      });
    }
    if (brainzUser != null) await _flush('brainzQueue', p, 100, (plays) => _brainz('import', plays));
  }

  final _busy = <String, Future<void>>{};

  /// One send at a time for each service, so a play that waited never goes out twice.
  Future<void> _flush(String key, _Play p, int most, Future<void> Function(List<_Play>) send) {
    return _busy[key] = (_busy[key] ?? Future.value()).then((_) async {
      List<_Play> all;
      try {
        all = [for (final j in jsonDecode(_get(key) ?? '[]') as List) _Play.fromJson(j as Map<String, dynamic>)];
      } catch (_) {
        all = [];
      }
      all.add(p);
      Future<void> keep() =>
          _prefs.setString(key, jsonEncode([for (final p in all.reversed.take(500).toList().reversed) p.toJson()]));
      await keep();
      try {
        while (all.isNotEmpty) {
          final part = all.take(most).toList();
          await send(part);
          all = all.sublist(part.length);
          await keep();
        }
      } on LastfmError catch (e) {
        debugPrint('scrobble: $e');
        if (e.code == 9) await disconnectLastfm(); // The session was taken back.
      } catch (e) {
        debugPrint('scrobble: $e');
      }
    });
  }

  Future<void> _quiet(Future<void> f) => f.then((_) {}, onError: (Object e) => debugPrint('now playing: $e'));
}

class LastfmError implements Exception {
  const LastfmError(this.code, this.message);
  final int code;
  final String message;
  @override
  String toString() => 'Last.fm: $message ($code)';
}

/// Last.fm's signature: every argument by name, then the secret, as MD5.
String lastfmSign(Map<String, String> args, String secret) {
  final keys = args.keys.toList()..sort();
  return md5.convert(utf8.encode('${[for (final k in keys) '$k${args[k]}'].join()}$secret')).toString();
}
