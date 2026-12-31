import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:multicast_dns/multicast_dns.dart';

import '../data/fetch_audio.dart';
import '../data/models.dart';

/// A Chromecast, a speaker or TV with Cast built in, or a group of them.
class CastDevice {
  const CastDevice(this.id, this.name, this.address, this.port);
  final String id;
  final String name;
  final InternetAddress address;
  final int port;
  @override
  bool operator ==(Object other) => other is CastDevice && other.id == id;
  @override
  int get hashCode => id.hashCode;
}

/// Android only lets answers to a search on the network through while this is held.
const _wifi = MethodChannel('duotone/wifi');

/// How long speakers are looked for; none in tests, which have no network of their own.
Duration castSearch = const Duration(seconds: 6);

Stream<CastDevice> findCastDevices() async* {
  if (Platform.isAndroid) await _wifi.invokeMethod<void>('search', true).catchError((_) {});
  // Android has no reusePort for this, which the package asks for by default.
  final mdns = MDnsClient(
    rawDatagramSocketFactory: (host, port, {bool reuseAddress = true, bool reusePort = false, int ttl = 1}) =>
        RawDatagramSocket.bind(host, port, ttl: ttl),
  );
  final seen = <String>{};
  try {
    await mdns.start();
    final until = DateTime.now().add(castSearch);
    while (DateTime.now().isBefore(until)) {
      final names = await mdns
          .lookup<PtrResourceRecord>(
            ResourceRecordQuery.serverPointer('_googlecast._tcp.local'),
            timeout: const Duration(seconds: 2),
          )
          .map((p) => p.domainName)
          .toSet();
      for (final name in names.difference(seen)) {
        final srv = await _first(mdns.lookup<SrvResourceRecord>(ResourceRecordQuery.service(name)));
        if (srv == null) continue;
        final ip = await _first(mdns.lookup<IPAddressResourceRecord>(ResourceRecordQuery.addressIPv4(srv.target)));
        if (ip == null) continue;
        final txt = await _first(mdns.lookup<TxtResourceRecord>(ResourceRecordQuery.text(name)));
        final about = {
          for (final l in const LineSplitter().convert(txt?.text ?? ''))
            if (l.contains('=')) l.substring(0, l.indexOf('=')): l.substring(l.indexOf('=') + 1),
        };
        seen.add(name);
        yield CastDevice(about['id'] ?? name, about['fn'] ?? 'Chromecast', ip.address, srv.port);
      }
    }
  } finally {
    mdns.stop();
    if (Platform.isAndroid) unawaited(_wifi.invokeMethod<void>('search', false).catchError((_) {}));
  }
}

Future<T?> _first<T>(Stream<T> s) async {
  await for (final v in s) {
    return v;
  }
  return null;
}

/// A Cast message (protocol 0, text payload) behind its length. After ytm-rs's
/// `chromecast.rs`.
Uint8List encodeCast(String from, String to, String namespace, String payload) {
  final body = BytesBuilder()..add(const [0x08, 0x00]);
  void number(int n) {
    while (n > 0x7f) {
      body.addByte(n & 0x7f | 0x80);
      n >>= 7;
    }
    body.addByte(n);
  }

  void text(int field, String s) {
    final b = utf8.encode(s);
    body.addByte(field << 3 | 2);
    number(b.length);
    body.add(b);
  }

  text(2, from);
  text(3, to);
  text(4, namespace);
  body.add(const [0x28, 0x00]);
  text(6, payload);
  final b = body.takeBytes();
  return Uint8List(4 + b.length)
    ..buffer.asByteData().setUint32(0, b.length)
    ..setAll(4, b);
}

/// The namespace and text of a message, without its length.
(String, String) decodeCast(Uint8List b) {
  var at = 0;
  int number() {
    var n = 0;
    for (var shift = 0; ; shift += 7) {
      if (at >= b.length || shift > 56) throw const FormatException('cut short');
      final v = b[at++];
      n |= (v & 0x7f) << shift;
      if (v & 0x80 == 0) return n;
    }
  }

  var (namespace, payload) = ('', '');
  while (at < b.length) {
    final key = number();
    if (key & 7 == 0) {
      number();
    } else if (key & 7 == 2) {
      final end = number() + at;
      if (end > b.length) throw const FormatException('cut short');
      final bytes = Uint8List.sublistView(b, at, end);
      at = end;
      if (key >> 3 == 4) namespace = utf8.decode(bytes, allowMalformed: true);
      if (key >> 3 == 6) payload = utf8.decode(bytes, allowMalformed: true);
    } else {
      throw const FormatException('unknown field');
    }
  }
  return (namespace, payload);
}

/// What the speaker plays and where it is in it.
class CastStatus {
  const CastStatus(this.state, this.position);

  /// PLAYING, PAUSED, BUFFERING or IDLE.
  final String state;
  final Duration position;
}

/// Plays songs on a Cast device: Google's own player on it fetches them from this phone.
class CastSession {
  CastSession._(this.device, this._socket, this._server);
  final CastDevice device;
  final SecureSocket _socket;
  final CastServer _server;

  static const _app = 'CC1AD845';
  static const _media = 'urn:x-cast:com.google.cast.media';
  static const _receiver = 'urn:x-cast:com.google.cast.receiver';
  static const _connection = 'urn:x-cast:com.google.cast.tp.connection';
  static const _heartbeat = 'urn:x-cast:com.google.cast.tp.heartbeat';

  final _pending = BytesBuilder(copy: false);
  final _waiting = <int, Completer<Map<String, dynamic>>>{};
  final _status = StreamController<CastStatus>.broadcast();
  Stream<CastStatus> get status => _status.stream;

  /// Ends when the device is gone, or something else plays on it.
  final _over = Completer<void>();
  Future<void> get over => _over.future;
  Timer? _beat;
  int _id = 0;
  String? _transport;
  String? _session;
  int? _playing;
  double volume = 1;

  static Future<CastSession> open(CastDevice d) async {
    // These devices sign their own certificates: there's no name to check them by.
    final socket = await SecureSocket.connect(
      d.address,
      d.port,
      timeout: const Duration(seconds: 5),
      onBadCertificate: (_) => true,
    );
    final server = await CastServer.start(socket.address, d.address);
    final s = CastSession._(d, socket, server);
    try {
      await s._start();
      return s;
    } catch (_) {
      await s.close();
      rethrow;
    }
  }

  Future<void> _start() async {
    _socket.listen(_got, onDone: _lost, onError: (Object _) => _lost(), cancelOnError: true);
    _send('receiver-0', _connection, {'type': 'CONNECT', 'origin': <String, dynamic>{}});
    _beat = Timer.periodic(const Duration(seconds: 5), (_) => _send('receiver-0', _heartbeat, {'type': 'PING'}));
    final s = await _ask('receiver-0', _receiver, {'type': 'LAUNCH', 'appId': _app});
    final app = [
      for (final a in (s['status'] as Map?)?['applications'] as List? ?? const [])
        if ((a as Map)['appId'] == _app) a,
    ].firstOrNull;
    if (app == null) throw const CastRefused();
    if ((s['status'] as Map)['volume'] case {'level': final num v}) volume = v.toDouble();
    _transport = app['transportId'] as String;
    _session = app['sessionId'] as String;
    _send(_transport!, _connection, {'type': 'CONNECT', 'origin': <String, dynamic>{}});
  }

  void _send(String to, String ns, Map<String, dynamic> m) {
    if (_over.isCompleted) return;
    try {
      _socket.add(encodeCast('sender-0', to, ns, jsonEncode(m)));
    } catch (_) {
      _lost();
    }
  }

  Future<Map<String, dynamic>> _ask(String to, String ns, Map<String, dynamic> m) {
    final id = ++_id;
    final c = _waiting[id] = Completer();
    _send(to, ns, {...m, 'requestId': id});
    return c.future
        .timeout(const Duration(seconds: 12), onTimeout: () => throw const CastRefused())
        .whenComplete(() => _waiting.remove(id));
  }

  void _got(Uint8List part) {
    _pending.add(part);
    var all = _pending.takeBytes();
    while (all.length >= 4) {
      final size = all.buffer.asByteData(all.offsetInBytes).getUint32(0);
      if (size > 1 << 20) return _lost();
      if (all.length < 4 + size) break;
      final body = Uint8List.sublistView(all, 4, 4 + size);
      all = Uint8List.sublistView(all, 4 + size);
      try {
        final (ns, text) = decodeCast(body);
        if (jsonDecode(text) case final Map<String, dynamic> m) _take(ns, m);
      } on FormatException {
        // Not one of the kinds asked for.
      }
    }
    _pending.add(all);
  }

  void _take(String ns, Map<String, dynamic> m) {
    if (m['type'] == 'PING') return _send('receiver-0', _heartbeat, {'type': 'PONG'});
    if (ns == _connection && m['type'] == 'CLOSE' && _transport != null) return _lost();
    if (ns == _receiver && m['type'] == 'RECEIVER_STATUS' && _session != null) {
      final apps = (m['status'] as Map?)?['applications'] as List? ?? const [];
      if (!apps.any((a) => (a as Map)['sessionId'] == _session)) return _lost();
    }
    if (ns == _media && m['type'] == 'MEDIA_STATUS') {
      final s = (m['status'] as List? ?? const []).firstOrNull as Map?;
      if (s != null) {
        _playing = s['mediaSessionId'] as int?;
        _status.add(
          CastStatus('${s['playerState']}', Duration(milliseconds: ((s['currentTime'] as num? ?? 0) * 1000).round())),
        );
      }
    }
    _waiting.remove(m['requestId'])?.complete(m);
  }

  void _lost() {
    if (_over.isCompleted) return;
    _over.complete();
    _beat?.cancel();
    _socket.destroy();
    unawaited(_server.close());
    unawaited(_status.close());
    for (final c in _waiting.values.toList()) {
      c.completeError(const CastRefused());
    }
  }

  Future<void> load(Track t, CastSource source, Duration at, {required bool play}) async {
    final (url, type) = _server.offer(source);
    final r = await _ask(_transport!, _media, {
      'type': 'LOAD',
      'autoplay': play,
      'currentTime': at.inMilliseconds / 1000,
      'media': {
        'contentId': url,
        'contentType': type,
        'streamType': 'BUFFERED',
        'duration': ?t.duration?.inSeconds,
        'metadata': {
          'metadataType': 3,
          'title': t.title,
          'artist': t.artist,
          'albumName': ?t.album,
          'images': [
            if (t.art(600) case final a?) {'url': a},
          ],
        },
      },
    });
    if (r['type'] != 'MEDIA_STATUS') throw const CastRefused();
  }

  void _control(Map<String, dynamic> m) {
    if (_playing != null)
      unawaited(_ask(_transport!, _media, {...m, 'mediaSessionId': _playing}).then((_) {}, onError: (_) {}));
  }

  void play() => _control({'type': 'PLAY'});
  void pause() => _control({'type': 'PAUSE'});
  void stop() => _control({'type': 'STOP'});
  void seek(Duration p) => _control({'type': 'SEEK', 'currentTime': p.inMilliseconds / 1000});
  void ask() {
    if (_transport != null) _send(_transport!, _media, {'type': 'GET_STATUS', 'requestId': ++_id});
  }

  void setVolume(double v) {
    volume = v;
    _send('receiver-0', _receiver, {
      'type': 'SET_VOLUME',
      'volume': {'level': v},
      'requestId': ++_id,
    });
  }

  Future<void> close() async {
    if (_session != null) _send('receiver-0', _receiver, {'type': 'STOP', 'sessionId': _session, 'requestId': ++_id});
    if (!_over.isCompleted) await _socket.flush().timeout(const Duration(seconds: 1)).then((_) {}, onError: (_) {});
    _lost();
  }
}

class CastRefused implements Exception {
  const CastRefused();
}

/// Where a song's sound is: a file on the phone, or an address on YouTube's servers.
class CastSource {
  const CastSource.file(File this.file) : url = null, userAgent = '', hls = false;
  CastSource.stream(AudioStream s) : file = null, url = s.url, userAgent = s.userAgent, hls = s.hls;
  final File? file;
  final Uri? url;
  final String userAgent;
  final bool hls;
}

/// Hands the songs to the speaker, and to nothing else on the network: only to its
/// address, and under an address nobody could guess.
class CastServer {
  CastServer._(this._server, this._host, this._to);
  final HttpServer _server;
  final String _host;
  final InternetAddress _to;
  final _http = http.Client();
  final _offers = <String, CastSource>{};

  static Future<CastServer> start(InternetAddress here, InternetAddress to) async {
    final s = CastServer._(await HttpServer.bind(here, 0), here.address, to);
    s._server.listen((r) => unawaited(s._answer(r).then((_) {}, onError: (Object e) => debugPrint('cast: $e'))));
    return s;
  }

  (String, String) offer(CastSource s) {
    if (_offers.length > 4) _offers.remove(_offers.keys.first);
    final r = Random.secure();
    final key = [for (var i = 0; i < 24; i++) r.nextInt(16).toRadixString(16)].join();
    _offers[key] = s;
    final type = s.hls
        ? 'audio/aac'
        : s.file != null
        ? _typeOf(s.file!)
        : s.url!.queryParameters['mime'] ?? 'audio/mp4';
    return ('http://$_host:${_server.port}/$key', type);
  }

  static String _typeOf(File f) {
    final h = f.openSync();
    try {
      final b = h.readSync(8);
      if (b.length > 4 && b[0] == 0x1a && b[1] == 0x45) return 'audio/webm';
      return b.length > 1 && b[0] == 0xff && b[1] & 0xf0 == 0xf0 ? 'audio/aac' : 'audio/mp4';
    } finally {
      h.closeSync();
    }
  }

  Future<void> _answer(HttpRequest q) async {
    final out = q.response;
    final s = _offers[q.uri.path.replaceFirst('/', '')];
    if (q.connectionInfo?.remoteAddress.address != _to.address || s == null) {
      out.statusCode = HttpStatus.notFound;
      return out.close();
    }
    out.headers.set('Access-Control-Allow-Origin', '*');
    if (s.hls) return _segments(s, out);
    final range = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(q.headers.value('range') ?? '');
    if (s.file case final f?) {
      final size = f.lengthSync();
      final from = int.parse(range?[1] ?? '0');
      final to = min(size - 1, int.tryParse(range?[2] ?? '') ?? size - 1);
      if (from >= size) {
        out.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        return out.close();
      }
      out
        ..statusCode = range == null ? HttpStatus.ok : HttpStatus.partialContent
        ..headers.contentType = ContentType.parse(_typeOf(f))
        ..headers.set('Accept-Ranges', 'bytes')
        ..contentLength = to - from + 1;
      if (range != null) out.headers.set('Content-Range', 'bytes $from-$to/$size');
      if (q.method != 'HEAD') await out.addStream(f.openRead(from, to + 1));
      return out.close();
    }
    final r = await _http.send(
      http.Request('GET', s.url!)
        ..headers.addAll({'User-Agent': s.userAgent, 'Range': q.headers.value('range') ?? 'bytes=0-'}),
    );
    out.statusCode = range == null && r.statusCode == 206 ? 200 : r.statusCode;
    for (final h in ['content-type', 'accept-ranges', if (range != null) 'content-range']) {
      if (r.headers[h] case final v?) out.headers.set(h, v);
    }
    if (r.contentLength case final n?) out.contentLength = n;
    if (q.method == 'HEAD') {
      await r.stream.listen(null).cancel();
      return;
    }
    await out.addStream(r.stream);
    return out.close();
  }

  /// The parts of an HLS song one after the other, which is a plain AAC file.
  Future<void> _segments(CastSource s, HttpResponse out) async {
    final headers = {'User-Agent': s.userAgent};
    out.headers.contentType = ContentType.parse('audio/aac');
    final list = (await _http.get(s.url!, headers: headers)).body;
    for (final l in const LineSplitter().convert(list)) {
      if (l.isEmpty || l.startsWith('#')) continue;
      out.add(withoutId3((await _http.get(s.url!.resolve(l.trim()), headers: headers)).bodyBytes));
      await out.flush();
    }
    return out.close();
  }

  Future<void> close() async {
    _http.close();
    await _server.close(force: true);
  }
}
