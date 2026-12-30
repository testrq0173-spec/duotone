import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'library.dart';
import 'models.dart';
import 'music_api.dart';
import 'vault.dart';
import 'words.dart';

class SpotifyTrack {
  const SpotifyTrack(this.name, this.artists, [this.duration]);
  final String name;
  final List<String> artists;
  final Duration? duration;
}

class SpotifyList {
  const SpotifyList(this.name, this.tracks);
  final String name;
  final List<SpotifyTrack> tracks;
}

/// The id in an open.spotify.com playlist link, a `spotify:playlist:` address, or the id
/// itself; "liked" for Liked Songs.
String spotifyId(String link) {
  link = link.trim();
  if (link.split('?').first.endsWith('/collection/tracks')) return 'liked';
  var id = link;
  if (link.startsWith('spotify:playlist:')) {
    id = link.substring(17);
  } else if (link.contains('://')) {
    final uri = Uri.tryParse(link);
    if (uri == null || uri.host != 'open.spotify.com') throw MusicException(tr('transfer-error-not-spotify-link'));
    final parts = uri.pathSegments.where((p) => p.isNotEmpty && !p.startsWith('intl-')).toList();
    if (parts.length != 2 || parts.first != 'playlist') throw MusicException(tr('transfer-error-not-playlist-link'));
    id = parts[1];
  }
  if (!RegExp(r'^[A-Za-z0-9]{22}$').hasMatch(id)) throw MusicException(tr('transfer-error-not-spotify-playlist'));
  return id;
}

/// Reads playlists as open.spotify.com's own player does (ytm-rs's `transfer/spotify.rs`):
/// public ones without an account, and with the listener's `sp_dc` cookie their Liked
/// Songs and private ones.
class Spotify {
  Spotify(this._prefs, {Vault? vault, http.Client? client})
    : _vault = vault ?? Vault(_prefs),
      _http = client ?? http.Client();
  final SharedPreferences _prefs;
  final Vault _vault;
  final http.Client _http;

  static const _agent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36';
  static const _fallback = [
    44, 55, 47, 42, 70, 40, 34, 114, 76, 74, 50, 111, 120, 97, 75, 76, 94, 102, 43, 69, 49, 120, 118, 80, 64, 78, //
  ];

  bool get signedIn => (_vault.get('spDc') ?? '').isNotEmpty;
  Future<void> setCookie(String v) async {
    v = v.trim();
    await _vault.set('spDc', v.startsWith('sp_dc=') ? v.substring(6).split(';').first : v);
  }

  late String _token, _clientToken, _version;
  late Map<String, dynamic> _hashes;

  Future<http.Response> _get(Uri u, [Map<String, String> headers = const {}]) async {
    final r = await _http.get(u, headers: {'User-Agent': _agent, ...headers}).timeout(const Duration(seconds: 25));
    if (r.statusCode != 200) throw http.ClientException('spotify ${r.statusCode}', u);
    return r;
  }

  Future<void> _connect() async {
    final page = await _get(Uri.parse('https://open.spotify.com'));
    final device = RegExp('sp_t=([^;,]+)').firstMatch(page.headers['set-cookie'] ?? '')?[1] ?? '';
    final config = RegExp(r'<script id="appServerConfig" type="text/plain">([^<]+)</script>').firstMatch(page.body)?[1];
    final bundle = RegExp(r'src="([^"]*web-player/web-player[^"]*\.js)"').firstMatch(page.body)?[1];
    if (config == null || bundle == null) throw const FormatException('open.spotify.com changed');
    _version = (jsonDecode(utf8.decode(base64Decode(config.trim()))) as Map)['clientVersion'] as String;
    final (token, hashes) = await (_accessToken(device), _queries(bundle)).wait;
    _hashes = hashes;
    _token = token.$1;
    final r = await _http
        .post(
          Uri.parse('https://clienttoken.spotify.com/v1/clienttoken'),
          headers: {'User-Agent': _agent, 'Accept': 'application/json', 'Content-Type': 'application/json'},
          body: jsonEncode({
            'client_data': {
              'client_version': _version,
              'client_id': token.$2,
              'js_sdk_data': {
                'device_brand': 'unknown',
                'device_model': 'unknown',
                'os': 'windows',
                'os_version': 'NT 10.0',
                'device_id': device,
                'device_type': 'computer',
              },
            },
          }),
        )
        .timeout(const Duration(seconds: 20));
    final granted = (jsonDecode(r.body) as Map)['granted_token'];
    if (granted is! Map) throw const FormatException('no client token');
    _clientToken = granted['token'] as String;
  }

  Future<(String, String)> _accessToken(String device) async {
    final ((version, secret), now) = await (_secret(), _clock()).wait;
    final code = spotifyCode(secret, now);
    final cookie = _vault.get('spDc') ?? '';
    final r = await _get(
      Uri.https('open.spotify.com', '/api/token', {
        'reason': 'init',
        'productType': 'web-player',
        'totp': code,
        'totpServer': code,
        'totpVer': '$version',
      }),
      {'Cookie': 'sp_t=$device${cookie.isEmpty ? '' : '; sp_dc=$cookie'}'},
    );
    final v = jsonDecode(r.body) as Map<String, dynamic>;
    if (cookie.isNotEmpty && v['isAnonymous'] != false) throw MusicException(tr('transfer-error-expired'));
    return (v['accessToken'] as String, v['clientId'] as String);
  }

  Future<int> _clock() async {
    try {
      final r = await _get(Uri.parse('https://open.spotify.com/api/server-time'));
      return (jsonDecode(r.body) as Map)['serverTime'] as int;
    } catch (_) {
      return DateTime.now().millisecondsSinceEpoch ~/ 1000;
    }
  }

  Future<(int, List<int>)> _secret() async {
    try {
      final r = await _get(
        Uri.parse('https://code.thetadev.de/ThetaDev/spotify-secrets/raw/branch/main/secrets/secretDict.json'),
      );
      final all = jsonDecode(r.body) as Map<String, dynamic>;
      final newest = all.keys.map(int.parse).reduce(max);
      return (newest, (all['$newest'] as List).cast<int>());
    } catch (_) {
      return (61, _fallback);
    }
  }

  /// The names of the web player's queries, read from its code once per release of it.
  Future<Map<String, dynamic>> _queries(String bundle) async {
    try {
      final known = jsonDecode(_prefs.getString('spotifyQueries') ?? '{}') as Map<String, dynamic>;
      if (known['bundle'] == bundle) return known;
    } catch (_) {
      // Read again.
    }
    final js = (await _get(Uri.parse(bundle))).body;
    final found = <String, dynamic>{'bundle': bundle};
    for (final op in const ['fetchPlaylist', 'fetchLibraryTracks']) {
      final hash = RegExp('"$op","query","([0-9a-f]{64})"').firstMatch(js)?[1];
      if (hash != null) found[op] = hash;
    }
    if (!found.containsKey('fetchPlaylist')) throw const FormatException('no fetchPlaylist query');
    await _prefs.setString('spotifyQueries', jsonEncode(found));
    return found;
  }

  Future<Map<String, dynamic>> _query(String op, Map<String, dynamic> variables) async {
    for (var tries = 1; ; tries++) {
      final r = await _http
          .post(
            Uri.https('api-partner.spotify.com', '/pathfinder/v1/query', {
              'operationName': op,
              'variables': jsonEncode(variables),
              'extensions': jsonEncode({
                'persistedQuery': {'version': 1, 'sha256Hash': _hashes[op]},
              }),
            }),
            headers: {
              'User-Agent': _agent,
              'Authorization': 'Bearer $_token',
              'Client-Token': _clientToken,
              'Spotify-App-Version': _version,
              'Accept-Language': 'en',
            },
          )
          .timeout(const Duration(seconds: 20));
      if (r.statusCode == 200) return jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      if (tries == 3 || (r.statusCode < 500 && r.statusCode != 429)) {
        throw http.ClientException('spotify $op ${r.statusCode}');
      }
      await Future<void>.delayed(Duration(milliseconds: 500 * tries));
    }
  }

  /// The whole of a playlist, or of Liked Songs for "liked".
  Future<SpotifyList> read(String id, {void Function(int done, int total)? onProgress}) async {
    final liked = id == 'liked';
    if (liked && !signedIn) throw MusicException(tr('transfer-error-liked-signed-out'));
    await _connect();
    final items = <dynamic>[];
    var name = tr('transfer-liked-songs');
    var total = 1;
    final page = liked ? 50 : 343;
    while (items.length < total) {
      final Map<String, dynamic>? part;
      if (liked) {
        final v = await _query('fetchLibraryTracks', {'offset': items.length, 'limit': page});
        part = _dig(v, ['data', 'me', 'library', 'tracks']) as Map<String, dynamic>?;
        if (part == null) throw MusicException(tr('transfer-error-liked-sign-in'));
      } else {
        final v = await _query('fetchPlaylist', {
          'uri': 'spotify:playlist:$id',
          'offset': items.length,
          'limit': page,
          'enableWatchFeedEntrypoint': false,
        });
        final list = _dig(v, ['data', 'playlistV2']) as Map<String, dynamic>?;
        if (list == null || list['__typename'] == 'NotFound') {
          throw MusicException(tr('transfer-error-playlist-not-found'));
        }
        name = (list['name'] as String? ?? '').trim();
        part = list['content'] as Map<String, dynamic>;
      }
      total = part['totalCount'] as int? ?? 0;
      final got = part['items'] as List? ?? const [];
      if (got.isEmpty) break;
      items.addAll(got);
      onProgress?.call(items.length, total);
    }
    final tracks = items.map(parseSpotifyTrack).whereType<SpotifyTrack>().toList();
    if (tracks.isEmpty) throw MusicException(tr('transfer-error-no-songs'));
    return SpotifyList(name, tracks);
  }
}

Object? _dig(Object? v, List<String> path) {
  for (final p in path) {
    v = v is Map ? v[p] : null;
  }
  return v;
}

SpotifyTrack? parseSpotifyTrack(Object? item) {
  var t =
      [
        for (final k in const ['itemV2', 'item', 'track']) _dig(item, [k]),
      ].whereType<Map>().firstOrNull ??
      item;
  t = _dig(t, ['data']) ?? t;
  if (t is! Map) return null;
  final name = (t['name'] as String? ?? '').trim();
  final list = _dig(t, ['artists', 'items']) ?? t['artists'];
  final artists = t['__typename'] == 'LocalTrack'
      ? '${t['artistName'] ?? ''}'.split(RegExp('[,;]')).map((a) => a.trim()).where((a) => a.isNotEmpty).toList()
      : [
          for (final a in list is List ? list : const [])
            if (_dig(a, ['profile', 'name']) ?? _dig(a, ['name']) case final String n when n.trim().isNotEmpty)
              n.trim(),
        ];
  if (name.isEmpty || artists.isEmpty) return null;
  final ms =
      _dig(t, ['trackDuration', 'totalMilliseconds']) ?? _dig(t, ['duration', 'totalMilliseconds']) ?? t['duration_ms'];
  return SpotifyTrack(name, artists, ms is int ? Duration(milliseconds: ms) : null);
}

/// The web player's one-time code (RFC 6238, SHA-1, 30 s, 6 digits).
String spotifyCode(List<int> secret, int unix) {
  final key = [for (final (i, b) in secret.indexed) b ^ (i % 33 + 9)].join();
  final count = ByteData(8)..setUint64(0, unix ~/ 30);
  final hash = Hmac(sha1, ascii.encode(key)).convert(count.buffer.asUint8List()).bytes;
  final at = hash[19] & 0xf;
  final code = ((hash[at] & 0x7f) << 24) | (hash[at + 1] << 16) | (hash[at + 2] << 8) | hash[at + 3];
  return '${code % 1000000}'.padLeft(6, '0');
}

// ---- Finding the same song (ytm-rs's `transfer/mod.rs`)

const _variants = [
  'remix', 'edit', 'mix', 'live', 'karaoke', 'instrumental', 'cover', 'sped up', 'slowed', 'acoustic', 'version', //
  'made famous', 'originally performed', 'in the style of', 'tribute', 'tv size',
];
const _accents = {
  'á': 'a', 'à': 'a', 'â': 'a', 'ä': 'a', 'ã': 'a', 'å': 'a', 'ā': 'a', 'ç': 'c', 'č': 'c', 'ć': 'c', 'é': 'e', //
  'è': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', 'ě': 'e', 'í': 'i', 'ì': 'i', 'î': 'i', 'ï': 'i', 'ī': 'i', 'ñ': 'n',
  'ń': 'n', 'ó': 'o', 'ò': 'o', 'ô': 'o', 'ö': 'o', 'õ': 'o', 'ō': 'o', 'ř': 'r', 'š': 's', 'ś': 's', 'ú': 'u',
  'ù': 'u', 'û': 'u', 'ü': 'u', 'ū': 'u', 'ů': 'u', 'ý': 'y', 'ÿ': 'y', 'ž': 'z', 'ź': 'z', 'ż': 'z',
};

String _norm(String s) => s
    .toLowerCase()
    .replaceAll('&', 'and')
    .split('')
    .map((c) => _accents[c] ?? c)
    .join()
    .replaceAll(RegExp(r'[^\p{L}\p{N}\p{M}]', unicode: true), '');

String _base(String s) {
  s = s.trim();
  final from = s.startsWith(RegExp(r'[(\[]')) ? s.indexOf(RegExp(r'[)\]]')) + 1 : 0;
  final cut = s.indexOf(RegExp(r'[(\[]| - '), from);
  return _norm(cut < 0 ? s : s.substring(0, cut));
}

bool _similar(String a, String b) {
  final longest = max(a.length, b.length);
  if (min(a.length, b.length) < 6 || (a.length - b.length).abs() * 7 > longest) return false;
  final row = List.generate(b.length + 1, (i) => i);
  for (var i = 0; i < a.length; i++) {
    var corner = row[0];
    row[0] = i + 1;
    for (var j = 0; j < b.length; j++) {
      final next = [corner + (a[i] == b[j] ? 0 : 1), row[j] + 1, row[j + 1] + 1].reduce(min);
      corner = row[j + 1];
      row[j + 1] = next;
    }
  }
  return row[b.length] * 7 <= longest;
}

int _titleScore(Track hit, SpotifyTrack t) {
  final want = _base(t.name);
  return [hit.title, ...hit.title.split(' - ')]
      .map(_base)
      .map((got) {
        if (want.isEmpty || got.isEmpty) return 0;
        if (want == got) return 4;
        if (_similar(want, got)) return 3;
        return want.contains(got) || got.contains(want) ? 2 : 0;
      })
      .reduce(max);
}

bool _sameArtist(Track hit, String artist) {
  String name(String s) => _norm(s.trim().replaceFirst(RegExp('^the ', caseSensitive: false), ''));
  final want = name(artist);
  final members = artist.split(RegExp(' & | and |, ')).map(name).toList();
  return want.isNotEmpty &&
      (_norm(hit.artist).contains(want) ||
          hit.artist
              .split(RegExp(', | & '))
              .map(name)
              .any((got) => _similar(want, got) || (members.length > 1 && members.contains(got))));
}

int? _gap(Track hit, SpotifyTrack t) =>
    hit.duration == null || t.duration == null ? null : (hit.duration! - t.duration!).inSeconds.abs();
bool _otherLength(Track hit, SpotifyTrack t) => (_gap(hit, t) ?? 0) > max(30, (t.duration?.inSeconds ?? 0) ~/ 5);

int _score(Track hit, SpotifyTrack t) {
  final title = _titleScore(hit, t);
  var score = title;
  for (final (i, a) in t.artists.indexed) {
    if (_sameArtist(hit, a)) score += i == 0 ? 3 : 1;
  }
  final gap = _gap(hit, t);
  if (gap != null && title > 0 && gap <= 3) {
    score += 3;
  } else if (gap != null && title > 0 && gap <= 10) {
    score += 1;
  } else if (_otherLength(hit, t)) {
    score -= 3;
  }
  final (spotify, youtube) = (t.name.toLowerCase(), hit.title.toLowerCase());
  for (final v in _variants) {
    if (youtube.contains(v)) score += spotify.contains(v) ? 1 : -1;
  }
  return score;
}

/// The likeliest of [hits], and whether it's surely the same song.
(Track, bool)? bestMatch(List<Track> hits, SpotifyTrack t) {
  if (hits.isEmpty) return null;
  // Ties go to YouTube's own order.
  final hit = hits.reduce((a, b) => _score(b, t) > _score(a, t) ? b : a);
  bool latin(String s) => s.contains(RegExp('[A-Za-z]'));
  final script = latin(hit.artist) != latin(t.artists.join()) && (_gap(hit, t) ?? 99) <= 3;
  return (
    hit,
    _titleScore(hit, t) > 0 && !_otherLength(hit, t) && (script || t.artists.any((a) => _sameArtist(hit, a))),
  );
}

enum TransferStep { idle, reading, searching, done, failed }

/// One song of a transfer, once it's been looked for.
class TransferMatch {
  TransferMatch(this.wanted, this.found, this.sure);
  final SpotifyTrack wanted;
  final Track? found;
  final bool sure;
}

/// Copies a Spotify playlist into one of the app's own.
class Transfer {
  Transfer(this.spotify, this._api, this._library);
  final Spotify spotify;
  final MusicApi _api;
  final Library _library;

  /// Called whenever something below changes.
  void Function() onChange = () {};
  TransferStep step = TransferStep.idle;
  String name = '';
  String? error;
  int done = 0;
  int total = 0;
  List<TransferMatch> matches = [];
  OwnPlaylist? playlist;
  int _run = 0;

  int get found => matches.where((m) => m.found != null && m.sure).length;
  List<TransferMatch> get doubtful => matches.where((m) => m.found != null && !m.sure).toList();
  List<TransferMatch> get missing => matches.where((m) => m.found == null).toList();
  bool get running => step == TransferStep.reading || step == TransferStep.searching;

  void _tell(void Function() change) {
    change();
    onChange();
  }

  void cancel() {
    _run++;
    _tell(() => step = TransferStep.idle);
  }

  Future<void> start(String link) async {
    final run = ++_run;
    _tell(() {
      step = TransferStep.reading;
      error = null;
      matches = [];
      playlist = null;
      done = total = 0;
    });
    try {
      final list = await spotify.read(
        spotifyId(link),
        onProgress: (d, t) {
          if (run == _run) {
            _tell(() {
              done = d;
              total = t;
            });
          }
        },
      );
      if (run != _run) return;
      _tell(() {
        step = TransferStep.searching;
        name = list.name;
        done = 0;
        total = list.tracks.length;
      });
      final all = List<TransferMatch?>.filled(list.tracks.length, null);
      var next = 0;
      // Four at a time: more is refused by YouTube.
      Future<void> work() async {
        while (next < list.tracks.length && run == _run) {
          final i = next++;
          all[i] = await _match(list.tracks[i]);
          if (run == _run) _tell(() => done++);
        }
      }

      await Future.wait([for (var i = 0; i < 4; i++) work()]);
      if (run != _run) return;
      _tell(() {
        matches = all.nonNulls.toList();
        final tracks = {for (final m in matches) ?m.found}.toList();
        if (tracks.isEmpty) {
          error = tr('transfer-error-none-found');
          step = TransferStep.failed;
          return;
        }
        playlist = _library.newPlaylist(list.name, tracks);
        step = TransferStep.done;
      });
    } catch (e) {
      if (run != _run) return;
      _tell(() {
        step = TransferStep.failed;
        error = e is MusicException ? e.message : '${tr('transfer-error')} ($e)';
      });
    }
  }

  Future<TransferMatch> _match(SpotifyTrack t) async {
    final hits = <Track>[];
    final cut = t.name.indexOf(RegExp(r'[(\[]| - '));
    final plain = cut <= 0 ? t.name : t.name.substring(0, cut).trim();
    for (final q in {'$plain ${t.artists.first}', '${t.name} ${t.artists.join(' ')}'}) {
      for (var tries = 0; tries < 3; tries++) {
        try {
          hits.addAll((await _api.songsInEnglish(q)).take(5));
          break;
        } catch (_) {
          await Future<void>.delayed(Duration(seconds: 1 + tries * 2));
        }
      }
      if (bestMatch(hits, t) case (final hit, true)) return TransferMatch(t, hit, true);
    }
    final best = bestMatch(hits, t);
    return TransferMatch(t, best?.$1, false);
  }
}
