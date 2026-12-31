import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'load_log.dart';
import 'models.dart';
import 'page_cache.dart';
import 'words.dart';

/// Something the listener can be told in one line.
class MusicException implements Exception {
  const MusicException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The service said no to the request, not to the song: often at random, and the same one
/// goes through a moment later.
class Refusal extends MusicException {
  const Refusal(super.message);
}

/// Reads YouTube Music's pages and finds a song's audio address, signed out.
///
/// The requests follow those of ytm-rs (GPL-3.0, github.com/grapedjuice/ytm-rs,
/// `innertube.rs` and `ytmapi.rs`). They're undocumented: when playback breaks for every
/// song at once, compare the client profiles below with that project's or yt-dlp's.
class MusicApi {
  MusicApi({http.Client? client, this.region = 'IN', SharedPreferences? prefs, this.pages})
    : _http = client ?? http.Client(),
      _own = client == null,
      _prefs = prefs {
    _recall();
  }

  http.Client _http;
  final bool _own;
  final SharedPreferences? _prefs;

  /// Where answers are kept, if they are.
  final PageCache? pages;

  /// The country whose charts, home page and new releases are shown.
  String region;

  /// Leaves songs marked explicit out of every list.
  bool hideExplicit = false;

  /// YouTube's Restricted Mode, which leaves out more than songs marked explicit.
  bool restricted = false;

  /// Shows and episodes too, on Home and in search.
  bool podcasts = true;

  /// The language YouTube Music's own headings and descriptions come in.
  String language = 'en';

  /// Smaller audio (about 50 kbps), for mobile data.
  bool saveData = false;

  static const _origin = 'https://music.youtube.com';
  static const _ua =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15';
  static const _consent = 'SOCS=CAISAiAD';
  static const _fallbackVersion = '1.20261006.10.00';

  Future<({String visitor, String version})>? _session;

  /// Whether this visitor's song files are cut off after 1 MiB, so that only HLS plays. It's
  /// the same for all their songs, so it's found out once; null until then.
  bool? _cut;

  /// Yesterday's visitor will do: the page they're read from is large, and nothing plays
  /// before it's here.
  void _recall() {
    try {
      final j = jsonDecode(_prefs?.getString('visitor') ?? 'null');
      if (j == null) return;
      final age = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(j['at'] as int));
      if (age.isNegative || age > const Duration(hours: 24)) return;
      _session = Future.value((visitor: j['visitor'] as String, version: j['version'] as String));
      _since = j['at'] as int;
      _cut = j['cut'] as bool?;
      _recalled = true;
    } catch (e) {
      noteLoad('visitor: $e');
    }
  }

  bool _recalled = false;
  int _since = 0;

  Future<void> _keep() async {
    final s = await _session;
    if (s == null) return;
    await _prefs?.setString(
      'visitor',
      jsonEncode({'visitor': s.visitor, 'version': s.version, 'at': _since, 'cut': _cut}),
    );
  }

  set _isCut(bool v) {
    if (_cut == v) return;
    _cut = v;
    unawaited(_keep().catchError((Object e) => noteLoad('visitor: $e')));
  }

  /// A remembered visitor the server won't have anymore is replaced by a new one, once.
  bool _forget() {
    if (!_recalled) return false;
    _renew();
    return true;
  }

  void _renew() {
    _recalled = false;
    _session = null;
    _cut = null;
    noteLoad('a new visitor is needed');
  }

  /// Asks with [send], and a second time when no answer came in 2.5 s or the connection
  /// broke: usually one request got stuck, and the next gets through. The first answer
  /// counts. Each request still has its own timeout, which the log names.
  Future<T> _ask<T>(String what, Future<T> Function() send) {
    final done = Completer<T>();
    final watch = Stopwatch()..start();
    var left = 2, out = 0;
    Timer? second;
    void go() {
      final n = 3 - left--;
      out++;
      // On a new connection: after a change of network, or a sleep, the kept ones are dead.
      // The old ones close by themselves when idle.
      if (n == 2 && _own) _http = http.Client();
      send().then(
        (v) {
          out--;
          if (done.isCompleted) return;
          second?.cancel();
          noteLoad('$what: ${watch.elapsedMilliseconds} ms${n == 2 ? ', second try' : ''}');
          done.complete(v);
        },
        onError: (Object e, StackTrace s) {
          out--;
          noteLoad('$what: try $n failed after ${watch.elapsedMilliseconds} ms: $e');
          if (done.isCompleted) return;
          // An answer, though not the one hoped for: the same again wouldn't help.
          if (e is MusicException || (left == 0 && out == 0)) {
            second?.cancel();
            done.completeError(e, s);
          } else if (out == 0) {
            second?.cancel();
            go();
          }
        },
      );
    }

    second = Timer(const Duration(milliseconds: 2500), () {
      if (!done.isCompleted && left > 0) go();
    });
    go();
    return done.future;
  }

  /// The anonymous visitor ID and web client version. Read once, shared by every request.
  Future<({String visitor, String version})> _web() {
    return _session ??= _ask('visitor', _readWeb).onError<Object>((e, s) {
      _session = null; // The next request tries again.
      Error.throwWithStackTrace(e, s);
    });
  }

  Future<({String visitor, String version})> _readWeb() async {
    final r = await _http
        .get(Uri.parse(_origin), headers: {'User-Agent': _ua, 'Cookie': _consent})
        .timeout(const Duration(seconds: 15));
    final html = r.body;
    final visitor = _between(html, '"VISITOR_DATA":"', '"');
    if (r.statusCode != 200 || visitor == null) {
      throw MusicException(tr('backend-unreachable'));
    }
    _since = DateTime.now().millisecondsSinceEpoch;
    Timer.run(() => unawaited(_keep().catchError((Object e) => noteLoad('visitor: $e'))));
    return (visitor: visitor, version: _between(html, '"INNERTUBE_CLIENT_VERSION":"', '"') ?? _fallbackVersion);
  }

  /// How long after a refusal the same is asked again, as ytm-rs does.
  static const _again = [Duration(milliseconds: 500), Duration(milliseconds: 1500), Duration(milliseconds: 3000)];

  /// For how long an answer is as good as a new one; null for those that aren't kept: the
  /// radio, so that it isn't the same each time, and home, which is kept as it's shown.
  static Duration? _fresh(String endpoint, Map<String, dynamic> body) {
    final id = '${body['browseId'] ?? ''}';
    return switch (endpoint) {
      'next' => body.containsKey('playlistId') ? null : const Duration(hours: 12),
      'search' => const Duration(hours: 1),
      'browse' when id == 'FEmusic_home' => null,
      'browse' when id.startsWith('MPRE') => const Duration(days: 7),
      'browse' when id.startsWith('MPLY') => const Duration(days: 30),
      'browse' when id.startsWith('MPTR') => const Duration(hours: 12),
      'browse' when id.startsWith('UC') => const Duration(hours: 6),
      'browse' when id.startsWith('FEmusic_moods') => const Duration(hours: 12),
      'browse' => const Duration(minutes: 30),
      _ => null,
    };
  }

  /// An empty page now and then isn't worth keeping.
  static final _something = RegExp(
    'musicResponsiveListItemRenderer|musicTwoRowItemRenderer|musicNavigationButtonRenderer|'
    'playlistPanelVideoRenderer|musicDescriptionShelfRenderer',
  );

  static Map<String, dynamic> _read(List<int> bytes) => jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;

  /// What [f] gave the last time, however long ago; null if it isn't all kept.
  Future<T?> known<T>(Future<T> Function() f) async {
    if (pages == null) return null;
    try {
      return await Ask.kept.run(f);
    } on NotKept {
      return null;
    } catch (e) {
      noteLoad('kept page: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>> _call(
    String endpoint,
    Map<String, dynamic> body, {
    String? hl,
    int again = 3,
    bool keep = true,
  }) async {
    final (ask, pages) = (Ask.now, this.pages);
    final fresh = keep && pages != null ? _fresh(endpoint, body) : null;
    final key = '$endpoint ${jsonEncode(body)} ${hl ?? language} $region $restricted';
    if (fresh != null && ask != Ask.anew) {
      final known = await pages!.read(key, ask == Ask.kept ? null : fresh);
      if (known != null) return _read(known);
    }
    if (ask == Ask.kept) throw const NotKept();
    for (var n = 0; ; n++) {
      await _web();
      final r = await _ask(endpoint, () => _post(endpoint, body, hl));
      final status = r.statusCode;
      if (status == 200) {
        final got = _read(r.bodyBytes);
        if (fresh != null && _something.hasMatch(r.body)) unawaited(pages!.write(key, r.bodyBytes));
        return got;
      }
      noteLoad('$endpoint: refused, $status');
      if (const {400, 401, 403}.contains(status) && _forget()) continue;
      if (n >= again || !(const {400, 401, 403, 429}.contains(status) || status >= 500)) {
        throw Refusal(tr('backend-http-status', {'status': status}));
      }
      // A new visitor is refused as often, so it's only for the last try, or a request
      // that itself looks out of date.
      if (status == 400 || n == again - 1) _renew();
      await Future<void>.delayed(_again[n]);
    }
  }

  Future<http.Response> _post(String endpoint, Map<String, dynamic> body, String? hl) async {
    final web = await _web();
    return _http
        .post(
          Uri.parse('$_origin/youtubei/v1/$endpoint?prettyPrint=false'),
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': _ua,
            'Origin': _origin,
            'Referer': _origin,
            'X-YouTube-Client-Name': '67',
            'X-YouTube-Client-Version': web.version,
            'X-Goog-Visitor-Id': web.visitor,
            'Cookie': _consent,
          },
          body: jsonEncode({
            ...body,
            'context': {
              'client': {
                'clientName': 'WEB_REMIX',
                'clientVersion': web.version,
                'visitorData': web.visitor,
                'hl': hl ?? language,
                'gl': region,
              },
              'user': {'lockedSafetyMode': restricted},
            },
          }),
        )
        .timeout(const Duration(seconds: 15));
  }

  String get _homeKey => '$region $language $restricted $hideExplicit $podcasts';

  /// Home as it last came, to show until today's is here.
  HomeFeed? lastHome() {
    try {
      final j = jsonDecode(_prefs?.getString('home') ?? 'null');
      return j == null || j['for'] != _homeKey ? null : HomeFeed.fromJson(j['feed'] as Map<String, dynamic>);
    } catch (e) {
      noteLoad('last home: $e');
      return null;
    }
  }

  /// The home page, or with a chip's [params] its songs for that mood.
  Future<HomeFeed> home([String? params]) async {
    var page = await _call('browse', {'browseId': 'FEmusic_home', 'params': ?params});
    final chips = [
      for (final c in parseChips(page))
        if (podcasts || !c.podcasts) c,
    ];
    final shelves = parseShelves(page);
    for (var i = 0; i < 3; i++) {
      final token = _continuation(page);
      if (token == null) break;
      try {
        page = await _call('browse', {'continuation': token}, again: 0, keep: false);
      } catch (_) {
        break; // What came before is a page of its own.
      }
      shelves.addAll(parseShelves(page));
    }
    final feed = HomeFeed(chips, _allowed(shelves));
    return feed;
  }

  Future<void> keepHome(HomeFeed feed) async {
    if (feed.shelves.isEmpty) return;
    await _prefs?.setString('home', jsonEncode({'for': _homeKey, 'feed': feed.toJson()}));
  }

  /// A song's Related tab: songs like it, playlists, artists, and more from its artist.
  Future<List<Shelf>> related(String id) async {
    final watch = await _call('next', {'videoId': id});
    final page = _all(
      watch,
      'browseEndpoint',
    ).map((b) => b['browseId']).whereType<String>().where((b) => b.startsWith('MPTR')).firstOrNull;
    return page == null ? const [] : this.page(PageLink(page));
  }

  List<Track> _songs(List<Track> t) => hideExplicit ? t.where((t) => !t.explicit).toList() : t;

  List<Shelf> _allowed(List<Shelf> shelves) => [
    for (final s in shelves)
      if (_songs(s.tracks).isNotEmpty || s.collections.isNotEmpty)
        Shelf(title: s.title, tracks: _songs(s.tracks), collections: s.collections, more: s.more, strap: s.strap),
  ];

  /// Songs and videos for those kinds; albums, artists or playlists for the others.
  Future<Shelf> search(String query, SearchKind kind) async {
    final (tracks, collections) = parseItems(await _call('search', {'query': query, 'params': kind.params}));
    return Shelf(title: kind.label, tracks: _songs(tracks), collections: collections);
  }

  /// Songs for matching with another service's, whose titles are in English.
  Future<List<Track>> songsInEnglish(String query) async =>
      parseItems(await _call('search', {'query': query, 'params': SearchKind.songs.params}, hl: 'en')).$1;

  /// The music video of a song: YouTube's own pair where it says so, else the video with
  /// its title and artist among the first found. Null when there's none.
  Future<Track?> videoOf(Track t) async {
    if (t.video) return t;
    final found = parseItems(
      await _call('search', {
        'query': '${plainTitle(t.title)} ${t.artist.split(',').first}',
        'params': SearchKind.videos.params,
      }, hl: 'en'),
    ).$1;
    String flat(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');
    final (title, artist) = (flat(plainTitle(t.title)), flat(t.artist.split(RegExp('[,&]')).first));
    for (final v in found.take(6)) {
      final name = flat(v.title);
      if (!name.contains(title) || !(name.contains(artist) || flat(v.artist).contains(artist))) continue;
      // Another cut of it, or a lyric or live video that says so.
      if (RegExp('lyric|karaoke|cover|reaction|live|8d|slowed|sped').hasMatch(v.title.toLowerCase()) &&
          !RegExp('lyric|cover|live').hasMatch(t.title.toLowerCase())) {
        continue;
      }
      return v.copyWith(video: true);
    }
    return null;
  }

  /// The moving picture of a video, without sound, at most [lines] high. Null when it
  /// only comes in one piece with others (HLS); then that's what it gives.
  Future<({Uri url, String userAgent, bool hls})?> picture(String id, int lines) async {
    for (final client in _players) {
      final Map<String, dynamic> resp;
      try {
        resp = await _player(id, client);
      } on MusicException {
        continue;
      }
      final data = resp['streamingData'] as Map<String, dynamic>? ?? const {};
      final format = pickPicture(data['adaptiveFormats'] as List? ?? const [], lines);
      if (format != null) {
        final url = Uri.parse(format['url'] as String);
        if (await _servesAll(url, client.userAgent, int.tryParse('${format['contentLength']}'))) {
          return (url: url, userAgent: client.userAgent, hls: false);
        }
      }
      if (data['hlsManifestUrl'] case final String master) {
        return (url: Uri.parse(master), userAgent: client.userAgent, hls: true);
      }
    }
    return null;
  }

  Future<List<String>> suggestions(String input) async => [
    for (final s in _all(await _call('music/get_search_suggestions', {'input': input}), 'searchSuggestionRenderer'))
      _text(s['suggestion']),
  ];

  Future<ArtistPage> artist(String id) async {
    final v = await _call('browse', {'browseId': id.startsWith('MPLA') ? id.substring(4) : id});
    final header =
        _at(v, ['header', 'musicImmersiveHeaderRenderer']) ?? _at(v, ['header', 'musicVisualHeaderRenderer']);
    final about = _text(_at(header, ['description']));
    return ArtistPage(
      name: _text(_at(header, ['title'])),
      artUrl: _thumb(_at(header, ['thumbnail'])),
      about: about.isEmpty ? null : about,
      shelves: _allowed(parseShelves(v['contents'])),
    );
  }

  /// A page of rows or a grid: a mood, new releases, all of an artist's albums.
  Future<List<Shelf>> page(PageLink link) async =>
      _allowed(parseShelves((await _call('browse', {'browseId': link.browseId, 'params': ?link.params}))['contents']));

  Future<List<Shelf>> newReleases() => page(const PageLink('FEmusic_new_releases_albums'));

  Future<List<Shelf>> charts() async => _allowed(
    parseShelves(
      (await _call('browse', {
        'browseId': 'FEmusic_charts',
        'params': 'sgYPRkVtdXNpY19leHBsb3Jl',
        'formData': {
          'selectedValues': [region],
        },
      }))['contents'],
    ),
  );

  Future<List<MoodGroup>> moods() async => [
    for (final g in _all(await _call('browse', {'browseId': 'FEmusic_moods_and_genres'}), 'gridRenderer'))
      MoodGroup(_text(_at(g, ['header', 'gridHeaderRenderer', 'title'])), [
        for (final b in _all(g['items'], 'musicNavigationButtonRenderer'))
          if (_at(b, ['clickCommand', 'browseEndpoint', 'params']) case final String params)
            Mood(_text(b['buttonText']), params, _at(b, ['solid', 'leftStripeColor']) as int? ?? 0xFF888888),
      ]),
  ];

  /// What an album's or playlist's page says about it.
  final _about = <String, CollectionInfo>{};
  CollectionInfo? about(Collection c) => _about[c.browseId];

  /// An album's or playlist's songs, or a show's episodes, up to about 500.
  Future<List<Track>> collection(Collection c) async {
    var page = await _call('browse', {'browseId': c.browseId});
    _about[c.browseId] = parseInfo(page);
    final all = parseRows(page);
    for (var i = 0; i < 4 && !c.isAlbum; i++) {
      final token = _itemToken(page);
      if (token == null) break;
      page = await _call('browse', {'continuation': token});
      final more = parseRows(page);
      if (more.isEmpty) break;
      all.addAll(more);
    }
    // An album's rows leave out the cover, and the artist where it's the album's own.
    return _songs([
      for (final t in all)
        t.copyWith(
          artUrl: t.artUrl ?? c.artUrl,
          album: t.album ?? (c.isAlbum ? c.title : null),
          artist: t.artist.isNotEmpty
              ? null
              : (_about[c.browseId]?.by ?? '').isNotEmpty
              ? _about[c.browseId]!.by
              : c.subtitle.split(' • ').last,
        ),
    ]);
  }

  /// The words YouTube Music has for a song, without timing.
  Future<String?> lyrics(String id) async {
    final watch = await _call('next', {'videoId': id});
    final page = _all(
      watch,
      'browseEndpoint',
    ).map((b) => b['browseId']).whereType<String>().where((b) => b.startsWith('MPLY')).firstOrNull;
    if (page == null) return null;
    final text = _text(
      _all(await _call('browse', {'browseId': page}), 'musicDescriptionShelfRenderer').firstOrNull?['description'],
    );
    return text.trim().isEmpty ? null : text;
  }

  /// Songs like [id], for when the queue runs out. Starts with the song itself.
  Future<List<Track>> radio(String id) async => _songs(
    parseQueue(
      await _call('next', {
        'videoId': id,
        'playlistId': 'RDAMVM$id',
        'isAudioOnly': true,
        'tunerSettingValue': 'AUTOMIX_SETTING_NORMAL',
      }),
    ),
  );

  /// The song's audio. The visionOS player gives plain addresses; where its files are cut
  /// off after 1 MiB (an experiment on some visitors), its HLS playlist still plays.
  /// What was found of earlier songs is taken to hold for this one, unless it has to be
  /// [sure]: for a download, or when the song just failed.
  Future<AudioStream> stream(String id, {bool sure = false}) => _find(id, sure: sure);

  Future<AudioStream> _find(String id, {required bool sure, bool renewed = false}) async {
    await _web();
    MusicException? refused;
    for (final client in _players) {
      final Map<String, dynamic> resp;
      try {
        resp = await _ask('player ${client.name} $id', () => _player(id, client));
      } on MusicException catch (e) {
        if (refused == null || e is Refusal) refused = e;
        continue;
      }
      final data = resp['streamingData'] as Map<String, dynamic>? ?? const {};
      final expires = DateTime.now().add(
        Duration(seconds: (int.tryParse('${data['expiresInSeconds']}') ?? 3600) - 300),
      );
      final format = pickAudio(data['adaptiveFormats'] as List? ?? const [], small: saveData);
      final loudness = _loudness(resp, format);
      final master = data['hlsManifestUrl'] as String?;
      final url = format == null ? null : Uri.parse(format['url'] as String);
      final size = int.tryParse('${format?['contentLength']}');
      AudioStream file() => AudioStream(
        url: url!,
        userAgent: client.userAgent,
        hls: false,
        expires: expires,
        size: size,
        loudnessDb: loudness,
      );
      if (url != null && _cut == false && !sure) return file();
      // Asked for along with the check of the file, not after it.
      final list = master == null || (sure && url != null && _cut != true)
          ? null
          : _tried(_ask('HLS list $id', () => _hlsAudio(master, client.userAgent)));
      if (url != null && (_cut != true || sure || master == null)) {
        final whole = await _tried(_ask('file check $id', () => _servesAll(url, client.userAgent, size)));
        if (whole != null) _isCut = !whole;
        if (whole == true) return file();
      }
      if (master != null) {
        final audio = await (list ?? _tried(_ask('HLS list $id', () => _hlsAudio(master, client.userAgent))));
        if (audio != null) {
          return AudioStream(
            url: audio,
            userAgent: client.userAgent,
            hls: true,
            expires: expires,
            loudnessDb: loudness,
          );
        }
      }
    }
    // It may be the remembered visitor that's refused, not the song.
    if (_forget()) return _find(id, sure: true, renewed: true);
    if (refused is Refusal && !renewed) {
      _renew();
      return _find(id, sure: true, renewed: true);
    }
    throw refused ?? MusicException(tr('backend-unexpected-reply'));
  }

  /// Null instead of an error, where there's another way to go on.
  static Future<T?> _tried<T>(Future<T> f) => f.then<T?>((v) => v, onError: (Object _) => null);

  Future<Map<String, dynamic>> _player(String id, _Player c) async {
    final web = await _web();
    final r = await _http
        .post(
          Uri.parse('https://www.youtube.com/youtubei/v1/player?prettyPrint=false'),
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': c.userAgent,
            'X-YouTube-Client-Name': c.id,
            'X-YouTube-Client-Version': c.version,
            'X-Goog-Visitor-Id': web.visitor,
            'Origin': 'https://www.youtube.com',
          },
          body: jsonEncode({
            'context': {
              'client': {
                'clientName': c.name,
                'clientVersion': c.version,
                'deviceMake': 'Apple',
                'deviceModel': c.model,
                'userAgent': c.userAgent,
                'osName': c.os,
                'osVersion': c.osVersion,
                'hl': 'en',
                'gl': 'US',
                'visitorData': web.visitor,
              },
            },
            'videoId': id,
            'contentCheckOk': true,
            'racyCheckOk': true,
          }),
        )
        .timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) throw Refusal(tr('backend-http-status', {'status': r.statusCode}));
    final resp = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    final status = resp['playabilityStatus'] as Map<String, dynamic>? ?? const {};
    if (status['status'] != 'OK') {
      final reason = status['reason'] as String?;
      // "Sign in to confirm you're not a bot": about this visitor, not the song.
      if (status['status'] == 'LOGIN_REQUIRED' && (reason ?? '').contains(' bot')) throw Refusal(reason!);
      throw MusicException(reason ?? tr('backend-unexpected-reply'));
    }
    return resp;
  }

  /// Whether the server gives the file past its first 1 MiB.
  Future<bool> _servesAll(Uri url, String userAgent, int? size) async {
    const past = 1200000;
    final from = size == null || size > past + 2 ? past : 0;
    final r = await _http
        .get(url, headers: {'User-Agent': userAgent, 'Range': 'bytes=$from-${from + 1}'})
        .timeout(const Duration(seconds: 8));
    return r.statusCode == 206 || r.statusCode == 200;
  }

  Future<Uri?> _hlsAudio(String master, String userAgent) async {
    final r = await _http
        .get(Uri.parse(master), headers: {'User-Agent': userAgent})
        .timeout(const Duration(seconds: 8));
    return r.statusCode == 200 ? hlsAudioPlaylist(r.body) : null;
  }

  void close() => _http.close();
}

class _Player {
  const _Player(this.name, this.id, this.version, this.userAgent, this.model, this.os, this.osVersion);
  final String name, id, version, userAgent, model, os, osVersion;
}

const _players = [
  _Player('VISIONOS', '101', '1.02', MusicApi._ua, 'RealityDevice17,1', 'visionOS', '26.5.23O471'),
  // Plays some songs the first one refuses, such as those made for kids.
  _Player(
    'IOS_PRODUCER',
    '92',
    '0.147.945',
    'com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)',
    'iPhone16,2',
    'iPhone',
    '18.3.2.22D82',
  ),
];

/// Opus at about 130-160 kbps if there is one, else AAC. A video with dubs lists each
/// format once per language, so the original's (the default track) is taken.
/// [small]: the smallest instead, for mobile data.
Map<String, dynamic>? pickAudio(List<dynamic> formats, {bool small = false}) {
  for (final itag in small ? const [249, 250, 139, 140, 251] : const [251, 140, 139]) {
    final same = [
      for (final f in formats.cast<Map<String, dynamic>>())
        if (f['itag'] == itag && f['url'] is String) f,
    ];
    if (same.isEmpty) continue;
    bool original(Map<String, dynamic> f) => _xtags(f['xtags']).contains('acont\x12\x08original');
    bool byDefault(Map<String, dynamic> f) => (f['audioTrack'] as Map?)?['audioIsDefault'] == true;
    return same.where(original).firstOrNull ?? same.where(byDefault).firstOrNull ?? same.first;
  }
  return null;
}

/// The sharpest picture up to [lines] high, in H.264, which every phone's own decoder takes.
Map<String, dynamic>? pickPicture(List<dynamic> formats, int lines) {
  int height(Map<String, dynamic> f) => min(f['height'] as int? ?? 0, f['width'] as int? ?? 9999);
  final all = [
    for (final f in formats.cast<Map<String, dynamic>>())
      if (f['url'] is String && '${f['mimeType']}'.startsWith('video/mp4') && '${f['mimeType']}'.contains('avc1')) f,
  ]..sort((a, b) => height(b).compareTo(height(a)));
  return all.where((f) => height(f) <= lines).firstOrNull ?? all.lastOrNull;
}

/// "Kesariya (From "Brahmastra")" is listed as "Kesariya".
String plainTitle(String title) {
  final s = title.replaceAll(RegExp(r'\s*[\(\[][^\)\]]*[\)\]]'), '').trim();
  return s.isEmpty ? title : s;
}

double? _loudness(Map<String, dynamic> resp, Map<String, dynamic>? format) {
  final own = format?['loudnessDb'] as num?;
  if (own != null) return own.toDouble();
  final a = _at(resp, ['playerConfig', 'audioConfig']);
  final track = (_at(a, ['trackAbsoluteLoudnessLkfs']) ?? _at(a, ['perceptualLoudnessDb'])) as num?;
  return track == null ? null : track.toDouble() - (_at(a, ['loudnessTargetLkfs']) as num? ?? -14).toDouble();
}

String _xtags(Object? v) {
  if (v is! String) return '';
  try {
    return latin1.decode(base64Url.decode(base64Url.normalize(v)));
  } on FormatException {
    return '';
  }
}

/// The AAC audio playlist (itag 234, else the smaller 233) in an HLS master playlist.
Uri? hlsAudioPlaylist(String master) {
  for (final group in const ['234', '233']) {
    for (final l in const LineSplitter().convert(master)) {
      if (!l.startsWith('#EXT-X-MEDIA:') || !l.contains('TYPE=AUDIO') || !l.contains('GROUP-ID="$group"')) continue;
      final uri = _between(l, 'URI="', '"');
      if (uri != null) return Uri.parse(uri);
    }
  }
  return null;
}

/// Every object under one of [keys], anywhere in [node], in page order.
Iterable<(String, Map<String, dynamic>)> _any(Object? node, Set<String> keys) sync* {
  if (node is Map) {
    for (final e in node.entries) {
      if (keys.contains(e.key) && e.value is Map<String, dynamic>) {
        yield (e.key as String, e.value as Map<String, dynamic>);
      } else {
        yield* _any(e.value, keys);
      }
    }
  } else if (node is List) {
    for (final n in node) {
      yield* _any(n, keys);
    }
  }
}

Iterable<Map<String, dynamic>> _all(Object? node, String key) => _any(node, {key}).map((e) => e.$2);

Object? _at(Object? node, List<Object> path) {
  for (final p in path) {
    if (p is int) {
      if (node is! List || node.length <= p) return null;
      node = node[p];
    } else {
      if (node is! Map) return null;
      node = node[p];
    }
  }
  return node;
}

List<Map<String, dynamic>> _runs(Object? text) =>
    (_at(text, ['runs']) as List? ?? const []).cast<Map<String, dynamic>>();
String _text(Object? text) => _runs(text).map((r) => r['text']).join();

String? _thumb(Object? node) {
  final lists = _all({'x': node}, 'thumbnail').map((t) => t['thumbnails']).whereType<List>();
  final list = lists.firstOrNull ?? _at(node, ['thumbnails']);
  return list is List && list.isNotEmpty ? _at(list.last, ['url']) as String? : null;
}

String? _pageType(Map<String, dynamic> run) => _at(run, [
  'navigationEndpoint',
  'browseEndpoint',
  'browseEndpointContextSupportedConfigs',
  'browseEndpointContextMusicConfig',
  'pageType',
]) as String?;

final _time = RegExp(r'^\d+(:\d\d){1,2}$');

Duration? parseTime(String? s) {
  if (s == null || !_time.hasMatch(s)) return null;
  return Duration(seconds: s.split(':').fold(0, (t, p) => t * 60 + int.parse(p)));
}

/// Who a song is by, its album and its length, from the line under its title.
({String artist, String? album, Duration? duration, String? artistId, String? albumId}) _byline(
  List<Map<String, dynamic>> runs,
) {
  final artists = <String>[];
  String? album, artistId, albumId;
  Duration? duration;
  for (final r in runs) {
    final text = r['text'] as String? ?? '';
    final page = _at(r, ['navigationEndpoint', 'browseEndpoint', 'browseId']) as String?;
    switch (_pageType(r)) {
      case 'MUSIC_PAGE_TYPE_ARTIST' || 'MUSIC_PAGE_TYPE_USER_CHANNEL':
        artists.add(text);
        artistId ??= page;
      case _show:
        artists.add(text);
        artistId ??= page;
      case 'MUSIC_PAGE_TYPE_ALBUM':
        album = text;
        albumId = page;
      default:
        duration ??= parseTime(text.trim());
    }
  }
  if (artists.isEmpty) {
    // An artist without a page of their own is plain text: the first part of the line.
    final line = runs.map((r) => r['text']).join().split(' • ').map((p) => p.trim());
    const kinds = {'Song', 'Video', 'Episode', ''};
    final first = line.where((p) => !kinds.contains(p) && !_time.hasMatch(p)).firstOrNull;
    if (first != null) artists.add(first);
  }
  return (artist: artists.join(', '), album: album, duration: duration, artistId: artistId, albumId: albumId);
}

Track? _row(Map<String, dynamic> r) {
  final columns = [
    for (final c in r['flexColumns'] as List? ?? const [])
      _runs(_at(c, ['musicResponsiveListItemFlexColumnRenderer', 'text'])),
  ];
  if (columns.isEmpty || columns.first.isEmpty) return null;
  final id =
      _at(r, ['playlistItemData', 'videoId']) ??
      _at(columns.first.first, ['navigationEndpoint', 'watchEndpoint', 'videoId']);
  if (id is! String) return null;
  // How often it was played has a column of its own, a bare text with a number in it, in
  // whichever language.
  bool counts(List<Map<String, dynamic>> c) =>
      c.length == 1 &&
      c.single['navigationEndpoint'] == null &&
      RegExp(r'^(?=.*\p{N})(?!\p{N}+$)(?!\d+(:\d+)+$)', unicode: true).hasMatch('${c.single['text']}'.trim());
  final played = columns.skip(2).where(counts).firstOrNull;
  final by = _byline([
    for (final c in columns.skip(1))
      if (!identical(c, played)) ...c,
  ]);
  final fixed = _at(r, ['fixedColumns', 0, 'musicResponsiveListItemFixedColumnRenderer', 'text']);
  return Track(
    id: id,
    title: columns.first.map((x) => x['text']).join(),
    artist: by.artist,
    album: by.album,
    duration: by.duration ?? parseTime(_text(fixed)),
    artUrl: _thumb(r['thumbnail']),
    explicit: _explicit(r['badges']),
    artistId: by.artistId,
    albumId: by.albumId,
    video: _videoType(r['overlay']) || _videoType(r['flexColumns']),
    episode: _musicType(r['flexColumns']) == 'MUSIC_VIDEO_TYPE_PODCAST_EPISODE',
    plays:
        played?.single['text'] as String? ??
        [for (final c in columns.skip(1)) ...c]
            .map((x) => '${x['text']}')
            .where((x) => x.endsWith(' plays') || x.endsWith(' views'))
            .firstOrNull,
  );
}

String? _musicType(Object? node) => _all(node, 'watchEndpointMusicConfig').firstOrNull?['musicVideoType'] as String?;

/// A video to show, not a song.
bool _videoType(Object? node) => const {
  'MUSIC_VIDEO_TYPE_OMV',
  'MUSIC_VIDEO_TYPE_UGC',
  'MUSIC_VIDEO_TYPE_OFFICIAL_SOURCE_MUSIC',
}.contains(_musicType(node));

/// "3 hr 36 min", "49 min", and as some other languages write them.
Duration? spokenTime(String s) {
  var seconds = 0;
  var any = false;
  final words = s.trim().split(RegExp(r'\s+'));
  for (var i = 0; i + 1 < words.length; i += 2) {
    final n = int.tryParse(words[i]);
    final unit = switch (words[i + 1].replaceAll('.', '')) {
      'hr' || 'hrs' || 'hour' || 'hours' || 'h' || 'Std' || '時間' || '시간' || 'ч' => 3600,
      'min' || 'mins' || 'Min' || '分' || '분' || 'мин' => 60,
      'sec' || 'secs' || 's' || 'Sek' || '秒' || '초' || 'сек' => 1,
      _ => null,
    };
    if (n == null || unit == null) return null;
    seconds += n * unit;
    any = true;
  }
  return any ? Duration(seconds: seconds) : null;
}

/// A podcast episode, as Home's Podcasts feed and a show's page list it. Its show stands
/// where a song's artist does.
Track? _episode(Map<String, dynamic> r) {
  final id = _at(r, ['onTap', 'watchEndpoint', 'videoId']);
  if (id is! String) return null;
  final show = _runs(r['secondTitle']).where((x) => _pageType(x) == _show).firstOrNull;
  final length = _runs(_at(r, ['playbackProgress', 'musicPlaybackProgressRenderer', 'durationText']))
      .map((x) => spokenTime('${x['text']}'))
      .whereType<Duration>()
      .firstOrNull;
  return Track(
    id: id,
    title: _text(r['title']),
    artist: show?['text'] as String? ?? _text(r['subtitle']),
    artistId: _at(show, ['navigationEndpoint', 'browseEndpoint', 'browseId']) as String?,
    duration: length,
    artUrl: _thumb(r['thumbnail']),
    episode: true,
  );
}

const _show = 'MUSIC_PAGE_TYPE_PODCAST_SHOW_DETAIL_PAGE';

/// The moods over the home page.
List<HomeChip> parseChips(Object? page) => [
  for (final c in _all(page, 'chipCloudChipRenderer'))
    if ((_text(c['text']), _at(c, ['navigationEndpoint', 'browseEndpoint', 'params'])) case (final t, final String p)
        when t.isNotEmpty)
      // By its title in English, and in any language by what it selects (ytm-rs's `ytm.rs`).
      HomeChip(t, p, podcasts: t == 'Podcasts' || _podcastsChip(p)),
];

bool _podcastsChip(String params) {
  if (!params.startsWith('ggNC')) return false;
  for (var i = 4; i + 8 <= params.length; i += 8) {
    if (params.substring(i, i + 8) == 'SgQIDBAD') return true;
  }
  return false;
}

/// The heading of an album's, playlist's or show's page.
CollectionInfo parseInfo(Object? page) {
  final h = _all(page, 'musicResponsiveHeaderRenderer').firstOrNull;
  final by = _text(h?['straplineTextOne']);
  final about = _text(_at(h, ['description', 'musicDescriptionShelfRenderer', 'description']));
  return CollectionInfo(
    title: _text(h?['title']),
    kind: _text(h?['subtitle']),
    by: by,
    byId: _all(h?['straplineTextOne'], 'browseEndpoint').firstOrNull?['browseId'] as String?,
    about: about,
    artUrl: _thumb(h?['thumbnail']),
  );
}

List<Track> parseRows(Object? page) => [
  for (final (key, r) in _any(page, const {'musicResponsiveListItemRenderer', 'musicMultiRowListItemRenderer'}))
    ?(key == 'musicMultiRowListItemRenderer' ? _episode(r) : _row(r)),
];

List<Track> parseQueue(Object? page) => [
  for (final r in _all(page, 'playlistPanelVideoRenderer'))
    if (r['videoId'] is String)
      () {
        final by = _byline(_runs(r['longBylineText']));
        return Track(
          id: r['videoId'] as String,
          title: _text(r['title']),
          artist: by.artist,
          album: by.album,
          duration: parseTime(_text(r['lengthText'])),
          artUrl: _thumb(r['thumbnail']),
          explicit: _explicit(r['badges']),
          artistId: by.artistId,
          albumId: by.albumId,
          video: _videoType(r['navigationEndpoint']),
        );
      }(),
];

bool _explicit(Object? badges) =>
    _all(badges, 'musicInlineBadgeRenderer').any((b) => _at(b, ['icon', 'iconType']) == 'MUSIC_EXPLICIT_BADGE');

bool _opens(Object? id) => id is String && RegExp('^(VL|MPRE|UC|MPLAUC|MPSP)').hasMatch(id);

/// The songs in part of a page, and the albums, playlists and artists.
(List<Track>, List<Collection>) parseItems(Object? node) {
  final tracks = <Track>[];
  final collections = <Collection>[];
  const kinds = {'musicResponsiveListItemRenderer', 'musicTwoRowItemRenderer', 'musicMultiRowListItemRenderer'};
  for (final (key, r) in _any(node, kinds)) {
    if (key == 'musicMultiRowListItemRenderer') {
      if (_episode(r) case final e?) tracks.add(e);
      continue;
    }
    final browse = _at(r, ['navigationEndpoint', 'browseEndpoint', 'browseId']);
    if (key == 'musicResponsiveListItemRenderer') {
      final track = _row(r);
      if (track != null) {
        tracks.add(track);
      } else if (_opens(browse)) {
        final columns = [
          for (final c in r['flexColumns'] as List? ?? const [])
            _text(_at(c, ['musicResponsiveListItemFlexColumnRenderer', 'text'])),
        ];
        collections.add(
          Collection(
            browseId: browse as String,
            title: columns.firstOrNull ?? '',
            subtitle: columns.elementAtOrNull(1) ?? '',
            artUrl: _thumb(r['thumbnail']),
          ),
        );
      }
      continue;
    }
    final name = _text(r['title']);
    final art = _thumb(r['thumbnailRenderer']);
    final video = _at(r, ['navigationEndpoint', 'watchEndpoint', 'videoId']);
    if (_opens(browse)) {
      collections.add(Collection(browseId: browse as String, title: name, subtitle: _text(r['subtitle']), artUrl: art));
    } else if (video is String) {
      tracks.add(
        Track(
          id: video,
          title: name,
          artist: _byline(_runs(r['subtitle'])).artist,
          artUrl: art,
          explicit: _explicit(r['subtitleBadges']),
          video: _videoType(r['navigationEndpoint']),
        ),
      );
    }
  }
  return (tracks, collections);
}

/// A page's rows, lists and grids, in order.
List<Shelf> parseShelves(Object? page) {
  final out = <Shelf>[];
  for (final (key, s) in _any(page, const {'musicCarouselShelfRenderer', 'musicShelfRenderer', 'gridRenderer'})) {
    final title = switch (key) {
      'musicCarouselShelfRenderer' => _at(s, ['header', 'musicCarouselShelfBasicHeaderRenderer', 'title']),
      'gridRenderer' => _at(s, ['header', 'gridHeaderRenderer', 'title']),
      _ => s['title'],
    };
    final (tracks, collections) = parseItems(s['contents'] ?? s['items']);
    if (tracks.isEmpty && collections.isEmpty) continue;
    // The heading or the "More" button leads to all of it.
    final link =
        _all(_at(s, ['header', 'musicCarouselShelfBasicHeaderRenderer']), 'browseEndpoint').firstOrNull ??
        _at(s, ['bottomEndpoint', 'browseEndpoint']);
    final id = _at(link, ['browseId']);
    out.add(
      Shelf(
        title: _text(title),
        strap: switch (_text(_at(s, ['header', 'musicCarouselShelfBasicHeaderRenderer', 'strapline']))) {
          '' => null,
          final t => t,
        },
        tracks: tracks,
        collections: collections,
        more: id is String ? PageLink(id, _at(link, ['params']) as String?) : null,
      ),
    );
  }
  return out;
}

String? _continuation(Object? page) => _all(page, 'nextContinuationData').firstOrNull?['continuation'] as String?;

/// The token on a list's last item, for its next page.
String? _itemToken(Object? page) =>
    _all(page, 'continuationCommand').map((c) => c['token']).whereType<String>().firstOrNull;

String? _between(String s, String start, String end) {
  final i = s.indexOf(start);
  if (i < 0) return null;
  final j = s.indexOf(end, i + start.length);
  return j < 0 ? null : s.substring(i + start.length, j);
}
