import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/vault.dart';
import '../data/library.dart';
import '../data/models.dart';
import '../data/settings.dart';
import '../data/words.dart';
import 'jam.dart' show jamTrack, peerTrack;
import 'play_queue.dart';
import 'player.dart';
import 'seal.dart';

/// What the phone calls itself.
Future<String> deviceName() async {
  try {
    return await _channel.invokeMethod<String>('name') ?? 'Android';
  } catch (_) {
    return 'Android';
  }
}

/// Another device with Duotone on this network. [ready]: it let this phone in (or was let
/// in here), and is connected.
class PeerDevice {
  PeerDevice(this.id, this.name, {required this.phone});
  final String id;
  String name;
  bool phone;
  bool ready = false;

  /// The code both screens show while one asks to be let in.
  String code = '';
  InternetAddress? _address;
  int _port = 0;
  final DateTime _first = DateTime.now();
  DateTime _last = DateTime.now();
  DateTime? _dialed;

  /// The last request of ours its state allows for, and the state.
  int _n = 0;
  bool _playing = false;
  bool _loading = false;
  Duration _at = Duration.zero;
  Duration _length = Duration.zero;
  DateTime _saidAt = DateTime.now();
  double _volume = 1;
  Repeat _repeat = Repeat.off;
  int _index = 0;
  List<Track> _queue = const [];

  Track? get track => _index < _queue.length ? _queue[_index] : null;
  bool get playing => _playing;
  Duration get _position {
    final at = _playing && !_loading ? _at + DateTime.now().difference(_saidAt) : _at;
    return _length > Duration.zero && at > _length ? _length : at;
  }
}

class _Link {
  _Link(this.socket, {required this.ours});
  final WebSocket socket;

  /// This end opened it.
  final bool ours;
  late final Half half;
  late final String hello;
  String? theirHello;
  Joined? sealed;

  /// What the other end says it is, once all is sealed.
  Map<String, dynamic>? them;
  String code = '';
  final opened = DateTime.now();
  DateTime heard = DateTime.now();
  PeerDevice? peer;
  bool ready = false;
  bool asked = false;
  bool asks = false;

  /// It keeps its library the same as this one's.
  bool syncs = false;
  String? queue;

  /// Sealing takes a moment: one after the other, as they were said and heard.
  Future<void> _out = Future.value();
  Future<void> _in = Future.value();

  void send(Map<String, Object?> m) {
    final text = jsonEncode(m);
    _out = _out.then((_) async => socket.add(await sealed!.out.close(text))).catchError((Object e) {
      debugPrint('connect: $e');
    });
  }

  void hear(Future<void> Function() act, void Function(Object e) broken) =>
      _in = _in.then((_) => act()).catchError(broken);
}

String _random(int bytes) => hex(randomBytes(bytes));

const _version = 2;

const _find = 26542;
const _announceEvery = Duration(seconds: 5);
const _goneAfter = Duration(seconds: 20);
const _silentAfter = Duration(seconds: 16);
const _dialAgain = Duration(seconds: 6);
const _strangerStays = Duration(seconds: 90);
const _queueMax = 500;
const _queueBefore = 50;
const _channel = MethodChannel('duotone/wifi');

/// Duotone on the same network: phones and computers that find each other and control each
/// other's music. The PC's end, and how it works, is in `src/connect.rs` there.
class Connect extends ChangeNotifier {
  Connect(
    this._player,
    this._settings,
    this._prefs, {
    this.name = 'Duotone',
    this.findPort = _find,
    this.library,
    Vault? vault,
  }) : _vault = vault ?? Vault(_prefs) {
    library?.onNews = (changes) => _tellLibrary(changes);
    _player
      ..addListener(_changed)
      ..onAwayStart = _playThere;
    _settings.addListener(_switch);
    _switch();
  }

  final Player _player;
  final Settings _settings;
  final SharedPreferences _prefs;
  final Vault _vault;
  final String name;

  /// Kept the same as that of the listener's other devices.
  final Library? library;

  /// Where devices are looked for; 0 for a test that stays off the network.
  final int findPort;

  late final String _id = () {
    var id = _prefs.getString('connectId') ?? '';
    if (id.isEmpty) unawaited(_prefs.setString('connectId', id = _random(8)));
    return id;
  }();

  /// The keys shared with those let in. (`connectKeys` were 1.1's, which went over the
  /// network as they are.)
  late final Map<String, String> _keys = (jsonDecode(_vault.get('connectSealedKeys') ?? '{}') as Map).cast();
  void _learn(String id, String key) {
    _keys[id] = key;
    unawaited(_vault.set('connectSealedKeys', jsonEncode(_keys)));
  }

  /// Those whose library is kept the same as this one's, as far as this end goes.
  late final Set<String> _sync = {...?_prefs.getStringList('connectSync')};
  bool syncs(PeerDevice p) => _sync.contains(p.id);

  void setSync(PeerDevice p, {required bool on}) {
    if (on == _sync.contains(p.id)) return;
    _wantSync(p.id, on: on);
    final l = _linkTo(p.id, ready: true);
    l?.send({'t': 'sync', 'on': on});
    if (on && l != null && l.syncs) _have(l);
    notifyListeners();
  }

  void _wantSync(String id, {required bool on}) {
    on ? _sync.add(id) : _sync.remove(id);
    unawaited(_prefs.setStringList('connectSync', [..._sync]));
  }

  void _have(_Link l) {
    if (library case final own?) l.send({'t': 'have', ...own.have()});
  }

  /// What changed in the library, to those who keep theirs the same.
  void _tellLibrary(Map<String, dynamic> changes, {_Link? but}) {
    final to = [..._links.where((l) => l != but && l.ready && l.syncs && _sync.contains(l.peer!.id))];
    if (to.isEmpty) return;
    for (final part in Library.parts(changes)) {
      for (final l in to) {
        l.send({'t': 'library', ...part});
      }
    }
  }

  final _messages = StreamController<String>.broadcast();
  Stream<String> get messages => _messages.stream;

  final _seen = <String, PeerDevice>{};
  List<PeerDevice> get devices =>
      _seen.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  /// Devices asking to be let in, the first to be answered with [answer].
  final asking = <PeerDevice>[];

  /// Picked here, and not let in there yet.
  String? waiting;

  /// The device controlled from this phone.
  PeerDevice? get target => _target;
  PeerDevice? _target;
  (String, DateTime)? _lost;

  final _links = <_Link>[];
  RawDatagramSocket? _udp;
  HttpServer? _server;
  Timer? _beat;
  bool _on = false;
  bool _open = true;
  int _run = 0;
  DateTime _announced = DateTime.fromMillisecondsSinceEpoch(0);
  int _dialing = 0;

  /// Requests go on counting up after a restart the others didn't notice.
  int _sent = DateTime.now().millisecondsSinceEpoch;

  /// The last request to [_target]; 0 before the first, when all it says is news.
  int _awaited = 0;
  final _done = <String, int>{};
  String _synced = '';

  /// The app is on screen. In the background it's only found while it plays.
  set open(bool v) {
    if (_open == v) return;
    _open = v;
    _listenWell();
    if (v) _announced = DateTime.fromMillisecondsSinceEpoch(0);
  }

  bool get _awake => _open || _player.playing;

  /// Android only lets broadcasts in while asked to.
  void _listenWell() {
    if (Platform.isAndroid) unawaited(_channel.invokeMethod<void>('find', _on && _open).catchError((_) {}));
  }

  void _switch() {
    final on = _settings.connect && findPort > 0;
    if (on == _on) return;
    _on = on;
    _listenWell();
    _on ? unawaited(_start()) : unawaited(_stop());
  }

  /// On one of a few ports, as a firewall may be told of them, or else on any.
  static Future<HttpServer> _listen() async {
    for (final port in [for (var i = 1; i < 9; i++) _find + i, 0]) {
      try {
        return await HttpServer.bind(InternetAddress.anyIPv4, port);
      } on SocketException {
        if (port == 0) rethrow;
      }
    }
    throw const SocketException('no port');
  }

  Future<void> _start() async {
    final run = ++_run;
    try {
      final server = await _listen();
      final udp = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        findPort,
      ).catchError((Object _) => RawDatagramSocket.bind(InternetAddress.anyIPv4, 0));
      if (run != _run) {
        udp.close();
        unawaited(server.close(force: true));
        return;
      }
      _server = server;
      _udp = udp..broadcastEnabled = true;
      server.listen(_visitor, onError: (Object e) => debugPrint('connect: $e'));
      udp.listen((e) {
        if (e != RawSocketEvent.read) return;
        for (var d = udp.receive(); d != null; d = udp.receive()) {
          _heard(d);
        }
      }, onError: (Object e) => debugPrint('connect: $e'));
      _beat = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
      _tick();
    } catch (e) {
      debugPrint('connect: $e');
    }
  }

  Future<void> _stop() async {
    _run++;
    _beat?.cancel();
    if (_target != null) await here();
    for (final l in [..._links]) {
      _close(l);
    }
    _udp?.close();
    _udp = null;
    unawaited(_server?.close(force: true));
    _server = null;
    _seen.clear();
    asking.clear();
    waiting = null;
    notifyListeners();
  }

  // ---- Finding each other

  List<int> _me({required bool re}) => utf8.encode(
    jsonEncode({
      'duotone': _version,
      'id': _id,
      'name': name,
      'kind': 'phone',
      'port': _server?.port ?? 0,
      're': re,
      'call': ?waiting,
    }),
  );

  Future<void> _announce() async {
    final to = {'255.255.255.255', '127.0.0.1'};
    try {
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        for (final a in i.addresses) {
          to.add('${a.address.substring(0, a.address.lastIndexOf('.'))}.255');
        }
      }
    } catch (e) {
      debugPrint('connect: $e');
    }
    for (final ip in to) {
      try {
        _udp?.send(_me(re: false), InternetAddress(ip), findPort);
      } catch (_) {
        // No network, or not one that can be shouted on.
      }
    }
  }

  void _heard(Datagram d) {
    if (!_on) return;
    final Map<String, dynamic> j;
    try {
      j = jsonDecode(utf8.decode(d.data)) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final (id, port) = (j['id'], j['port']);
    if (j['duotone'] != _version || id is! String || id == _id || id.isEmpty || id.length > 64 || port is! int) return;
    if (j['re'] != true) {
      try {
        _udp?.send(_me(re: true), d.address, d.port);
      } catch (_) {}
    }
    final now = DateTime.now();
    final known = _seen[id];
    final p = known ?? (_seen[id] = PeerDevice(id, '', phone: false));
    final (name, phone) = (_plain('${j['name']}'), j['kind'] == 'phone');
    if (p._address == null ||
        p._port != port ||
        p._address!.isLoopback == d.address.isLoopback ||
        now.difference(p._last) > _goneAfter) {
      p
        .._address = d.address
        .._port = port;
    }
    p._last = now;
    if (known == null || p.name != name || p.phone != phone) {
      p
        ..name = name
        ..phone = phone;
      notifyListeners();
    }
    if (j['call'] == _id && _linkTo(id) == null) unawaited(_dial(p));
  }

  static String _plain(String s) {
    final t = s.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '');
    return t.length > 60 ? t.substring(0, 60) : t;
  }

  void _tick() {
    final now = DateTime.now();
    if (_awake && now.difference(_announced) >= _announceEvery) {
      _announced = now;
      unawaited(_announce());
    }
    for (final l in [..._links]) {
      if (l.peer == null) {
        if (now.difference(l.opened) > const Duration(seconds: 6)) _close(l);
      } else if (now.difference(l.heard) > _silentAfter || !l.ready && now.difference(l.opened) > _strangerStays) {
        _close(l);
      } else if (now.second % 5 == 0) {
        l.send({'t': 'ping'});
      }
    }
    final before = _seen.length;
    _seen.removeWhere((id, p) => now.difference(p._last) > _goneAfter && _linkTo(id) == null);
    if (_seen.length != before) notifyListeners();
    // Those let in, and one picked. Of two that both would, the one with the lower id goes
    // first, and the other steps in when nothing came of it.
    for (final p in [..._seen.values]) {
      final due =
          p.id == waiting ||
          _awake &&
              _keys.containsKey(p.id) &&
              (_id.compareTo(p.id) < 0 || now.difference(p._first) > const Duration(seconds: 4));
      if (due && _linkTo(p.id) == null) unawaited(_dial(p));
    }
    _tell();
  }

  // ---- Connections

  _Link? _linkTo(String id, {bool ready = false}) =>
      _links.where((l) => l.peer?.id == id && (l.ready || !ready)).firstOrNull;

  Future<void> _dial(PeerDevice p) async {
    final now = DateTime.now();
    final address = p._address;
    if (address == null || p._dialed != null && now.difference(p._dialed!) < _dialAgain) return;
    if (_links.length + _dialing > 16) return;
    p._dialed = now;
    _dialing++;
    final run = _run;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final s = await WebSocket.connect(
        'ws://${address.address}:${p._port}/',
        customClient: client,
      ).timeout(const Duration(seconds: 6));
      run == _run ? await _carry(s, ours: true) : unawaited(s.close());
    } catch (e) {
      debugPrint('connect: ${p.name}: $e');
    } finally {
      _dialing--;
    }
  }

  Future<void> _visitor(HttpRequest r) async {
    // Pages in a browser send an origin, and have no business here.
    if (r.headers.value('origin') != null || !WebSocketTransformer.isUpgradeRequest(r) || _links.length > 16) {
      r.response.statusCode = HttpStatus.forbidden;
      return r.response.close().then((_) {});
    }
    await _carry(await WebSocketTransformer.upgrade(r), ours: false);
  }

  Future<void> _carry(WebSocket socket, {required bool ours}) async {
    final l = _Link(socket, ours: ours);
    _links.add(l);
    socket.listen(
      (m) => l.hear(() => _hear(l, m), (e) {
        debugPrint('connect: $e');
        _close(l);
      }),
      onDone: () => _close(l),
      onError: (Object _) => _close(l),
    );
    // Before anything that was heard meanwhile.
    final ready = l._in;
    l._in = _greeting(l).then((_) => ready);
    await l._in;
  }

  Future<void> _greeting(_Link l) async {
    l.half = await Half.make();
    l.hello = jsonEncode({
      'v': _version,
      'id': _id,
      'name': name,
      'kind': 'phone',
      'key': l.half.public,
      if (l.ours) 'commit': commit(l.half.number) else 'number': hex(l.half.number),
    });
    if (l.ours) l.socket.add(l.hello);
  }

  Future<void> _hear(_Link l, Object? m) async {
    if (!_links.contains(l)) return;
    final s = l.sealed;
    if (s == null) {
      // Its greeting; after this one all is sealed.
      if (m is! String || m.length > 4096) throw const FormatException('not a greeting');
      l.theirHello = m;
      final them = jsonDecode(m) as Map<String, dynamic>;
      if (!l.ours) l.socket.add(l.hello);
      final (first, second) = l.ours ? (l.hello, m) : (m, l.hello);
      final joined = l.sealed = l.half.join('${them['key']}', first, second, opener: l.ours);
      l.them = them;
      if (!l.ours) return;
      l
        ..code = joined.code(l.half.number)
        ..send({'t': 'open', 'number': hex(l.half.number)});
      return _met(l);
    }
    if (m is! List<int> || m.length > 8 << 20) throw const FormatException('not sealed');
    final text = await s.into.open(m);
    if (!_links.contains(l)) return;
    l.heard = DateTime.now();
    if (l.peer == null) {
      // The opener's number, which it can't pick now that it has seen this end's.
      final number = unhex('${(jsonDecode(text) as Map)['number']}');
      if (commit(number) != l.them!['commit']) throw const FormatException('another number than it said');
      l.code = s.code(number);
      return _met(l);
    }
    try {
      _got(l, jsonDecode(text) as Map<String, dynamic>);
    } catch (e) {
      debugPrint('connect: $e'); // Something a newer version says, or nonsense.
    }
  }

  void _close(_Link l) {
    if (!_links.remove(l)) return;
    unawaited(l.socket.close().catchError((_) {}));
    final p = l.peer;
    if (p == null) return;
    asking.removeWhere((a) => a.id == p.id);
    if (l.ready && _linkTo(p.id, ready: true) == null) {
      p.ready = false;
      _done.remove(p.id);
      if (p == _target) {
        _lost = (p.id, DateTime.now());
        _messages.add(tr('connect-lost', {'name': p.name}));
        unawaited(_stay(play: false));
      }
    }
    notifyListeners();
  }

  Digest _proof(String key, String id, String bind) =>
      Hmac(sha256, utf8.encode(key)).convert(utf8.encode('duotone:$id:$bind'));

  /// All is sealed, and the other end says who it is.
  void _met(_Link l) {
    final m = l.them!;
    final id = m['id'];
    if (m['v'] != _version || id is! String || id == _id || id.isEmpty || id.length > 64) return _close(l);
    final key = _keys[id];
    l.send({'t': 'auth', 'mac': key == null ? null : '${_proof(key, _id, l.sealed!.bind)}'});
    final old = _linkTo(id);
    l.peer = _seen[id] ??= PeerDevice(id, '', phone: false);
    l.peer!
      ..name = _plain('${m['name']}')
      ..phone = m['kind'] == 'phone';
    if (old != null) {
      // Both opened one at once: both keep the one from the lower id.
      final atOnce = old.ours != l.ours && DateTime.now().difference(old.opened) < const Duration(seconds: 5);
      final lower = l.ours ? _id.compareTo(id) < 0 : id.compareTo(_id) < 0;
      if (atOnce && !lower) return _close(l);
      if (!old.ready) _close(old);
    }
    if (waiting == id && key == null) _ask(l);
    notifyListeners();
  }

  void _got(_Link l, Map<String, dynamic> m) {
    final p = l.peer;
    switch (m['t']) {
      case 'auth' when p != null && !l.ready:
        final key = _keys[p.id];
        if (key != null && m['mac'] is String && _same('${_proof(key, p.id, l.sealed!.bind)}', m['mac'] as String)) {
          _ready(l);
        } else if (waiting == p.id) {
          _ask(l); // It has forgotten this phone.
        }
      case 'pair' when p != null && !l.asks:
        l.asks = true;
        p.code = l.code;
        asking
          ..removeWhere((a) => a.id == p.id)
          ..add(p);
        notifyListeners();
      case 'paired' when p != null && l.asked && m['key'] is String && (m['key'] as String).length >= 32:
        _learn(p.id, m['key'] as String);
        // Picked here, so it's one of the listener's own, if it says so too.
        _wantSync(p.id, on: true);
        _ready(l);
      case 'denied' when p != null && l.asked:
        l.asked = false;
        if (waiting == p.id) waiting = null;
        _messages.add(tr('connect-denied', {'name': p.name}));
        notifyListeners();
      case 'sync' when p != null && l.ready:
        final news = m['on'] == true && !l.syncs;
        l.syncs = m['on'] == true;
        if (news && _sync.contains(p.id)) _have(l);
      case 'have' when p != null && l.ready && l.syncs && _sync.contains(p.id):
        for (final part in library?.beyond(m) ?? const <Map<String, dynamic>>[]) {
          l.send({'t': 'library', ...part});
        }
      case 'library' when p != null && l.ready && l.syncs && _sync.contains(p.id):
        // A third device may not be connected to the one it came from.
        if (library?.takeIn(m) case final news?) _tellLibrary(news, but: l);
      case 'state' when p != null && l.ready:
        _state(p, m);
      case 'cmd' when p != null && l.ready && m['n'] is int:
        _done[p.id] = m['n'] as int;
        _told = null; // Answered even if nothing changes: the other waits to hear.
        unawaited(_obey(m));
    }
  }

  static bool _same(String a, String b) {
    if (a.length != b.length) return false;
    var d = 0;
    for (var i = 0; i < a.length; i++) {
      d |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return d == 0;
  }

  void _ask(_Link l) {
    if (l.asked || l.ready) return;
    l.asked = true;
    l.peer!.code = l.code;
    l.send({'t': 'pair'});
    notifyListeners();
  }

  void _ready(_Link l) {
    if (l.ready) return;
    final p = l.peer!;
    l.ready = true;
    p.ready = true;
    l.send({'t': 'sync', 'on': _sync.contains(p.id)});
    for (final o in [..._links]) {
      if (o != l && o.peer?.id == p.id) _close(o);
    }
    _told = null;
    _tell();
    if (waiting == p.id) {
      waiting = null;
      unawaited(_control(p));
    } else if (_lost case (final id, final at)
        when id == p.id && DateTime.now().difference(at) < const Duration(seconds: 60) && !_player.playing) {
      _lost = null;
      if (_target == null) unawaited(_steer(p, handOver: false));
    }
    notifyListeners();
  }

  /// Lets the first of [asking] in, or not. [sync]: it's the same person's, so liked songs
  /// and playlists are to be the same.
  void answer({required bool yes, bool sync = false}) {
    if (asking.isEmpty) return;
    final p = asking.removeAt(0);
    final l = _links.where((l) => l.peer == p && l.asks).firstOrNull;
    if (l != null) {
      l.asks = false;
      if (yes) {
        final key = _random(32);
        l.send({'t': 'paired', 'key': key});
        _learn(p.id, key);
        _wantSync(p.id, on: sync);
        _ready(l);
      } else {
        l.send({'t': 'denied'});
      }
    }
    notifyListeners();
  }

  // ---- Being controlled

  Future<void> _obey(Map<String, dynamic> m) async {
    // In someone's jam the host decides, and one controlling another only takes a queue.
    if (_player.guest != null || _target != null && m['k'] != 'play') return;
    final ms = m['pos'] is num ? (m['pos'] as num).round() : 0;
    switch (m['k']) {
      case 'play':
        final (tracks, index) = _tracks(m);
        if (tracks.isEmpty) return;
        if (_target != null) await _stay(play: false);
        await _player.takeOver(tracks, index, Duration(milliseconds: ms), play: m['playing'] == true);
      case 'queue':
        final (tracks, index) = _tracks(m);
        _player.replaceAround(tracks, index);
      case 'pause':
        await _player.pause();
      case 'resume':
        await _player.play();
      case 'seek':
        await _player.seek(Duration(milliseconds: ms));
      case 'next':
        await _player.skipToNext();
      case 'prev':
        await _player.skipToPrevious();
      case 'repeat':
        _player.setRepeat(Repeat.values.asNameMap()[m['mode']] ?? Repeat.off);
      case 'volume' when m['v'] is num:
        _volume = (m['v'] as num).toDouble().clamp(0, 1);
        if (Platform.isAndroid) await _channel.invokeMethod<void>('setVolume', _volume).catchError((_) {});
    }
    _tell();
  }

  /// Another device could send anything: only what a jam's guest could.
  static (List<Track>, int) _tracks(Map<String, dynamic> m, [String key = 'tracks']) {
    final all = m[key];
    if (all is! List) return (const [], 0);
    final want = m['index'] is int ? m['index'] as int : 0;
    final out = <Track>[];
    var at = 0;
    for (final (i, j) in all.take(_queueMax).indexed) {
      final t = j is Map<String, dynamic> ? peerTrack(j) : null;
      if (t == null) continue;
      if (i <= want) at = out.length;
      out.add(t);
    }
    return (out, at);
  }

  double _volume = 1;
  ({Map<String, Object?> state, String queue, DateTime at})? _told;

  (List<Track>, int) _part() {
    final (all, i) = (_player.tracks, max(0, _player.index));
    if (all.length <= _queueMax) return (all, i);
    final from = (i - _queueBefore).clamp(0, all.length - _queueMax);
    return (all.sublist(from, from + _queueMax), i - from);
  }

  static String _ids(Iterable<Track> t) => t.map((t) => t.id).join(' ');

  void _changed() {
    final p = _target;
    if (p == null) return _tell();
    // The queue was changed here: it goes there.
    final (tracks, index) = _part();
    final ids = _ids(tracks);
    if (ids != _synced) {
      _synced = ids;
      _send({'k': 'queue', 'tracks': tracks.map(jamTrack).toList(), 'index': index});
    }
  }

  /// Tells the others what plays here, when that isn't what they think.
  void _tell() {
    if (!_links.any((l) => l.ready)) return;
    if (Platform.isAndroid) {
      unawaited(_channel.invokeMethod<double>('volume').then<void>((v) => _volume = v ?? _volume, onError: (_) {}));
    }
    final away = _target != null;
    final (tracks, index) = away ? (const <Track>[], 0) : _part();
    final loading = !away && _player.loading && _player.playing;
    final state = <String, Object?>{
      'playing': !away && _player.playing,
      'loading': loading,
      'dur': away ? 0 : _player.duration.inMilliseconds,
      'vol': (_volume * 100).round() / 100,
      'repeat': _player.repeatMode.name,
      'index': index,
    };
    final pos = away ? 0 : _player.position.inMilliseconds;
    final queue = _ids(tracks);
    final now = DateTime.now();
    if (_told case final t?) {
      final was = t.state['pos']! as int;
      final expected = was + (state['playing'] == true && !loading ? now.difference(t.at).inMilliseconds : 0);
      if (t.queue == queue &&
          state.entries.every((e) => t.state[e.key] == e.value) &&
          (expected - pos).abs() < 700 &&
          !(state['playing'] == true && now.difference(t.at) > const Duration(seconds: 5))) {
        return;
      }
    }
    state['pos'] = pos;
    _told = (state: state, queue: queue, at: now);
    List<Object?>? songs;
    for (final l in _links.where((l) => l.ready)) {
      final fresh = l.queue != queue;
      l
        ..queue = queue
        ..send({
          't': 'state',
          'n': _done[l.peer!.id] ?? 0,
          ...state,
          if (fresh) 'queue': songs ??= tracks.map(jamTrack).toList(),
        });
    }
  }

  // ---- Controlling

  void _send(Map<String, Object?> cmd) {
    final p = _target;
    if (p == null) return;
    _awaited = ++_sent;
    _linkTo(p.id, ready: true)?.send({'t': 'cmd', 'n': _sent, ...cmd});
  }

  void _state(PeerDevice p, Map<String, dynamic> m) {
    int ms(String k) => m[k] is num ? max(0, (m[k] as num).round()) : 0;
    if (m['queue'] is List) {
      final (tracks, index) = _tracks(m, 'queue');
      p
        .._queue = tracks
        .._index = index;
    } else if (p._queue.isNotEmpty) {
      p._index = ms('index').clamp(0, p._queue.length - 1);
    }
    p
      .._n = ms('n')
      .._playing = m['playing'] == true
      .._loading = m['loading'] == true
      .._at = Duration(milliseconds: ms('pos'))
      .._length = Duration(milliseconds: ms('dur'))
      .._volume = m['vol'] is num ? (m['vol'] as num).toDouble().clamp(0, 1) : 1
      .._repeat = Repeat.values.asNameMap()[m['repeat']] ?? Repeat.off
      .._saidAt = DateTime.now();
    // Not what it said before it had heard the last request.
    if (p == _target && p._n >= _awaited) _show(p);
    notifyListeners();
  }

  void _show(PeerDevice p) {
    if (p._queue.isNotEmpty) _synced = _ids(p._queue);
    _player.mirror(
      queue: p._queue,
      index: p._index,
      repeat: p._repeat,
      playing: p._playing,
      loading: p._loading,
      position: p._position,
      length: p._length,
      volume: p._volume,
    );
  }

  void _playThere(Duration at) {
    final (tracks, index) = _part();
    _synced = _ids(tracks);
    _send({
      'k': 'play',
      'tracks': tracks.map(jamTrack).toList(),
      'index': index,
      'pos': at.inMilliseconds,
      'playing': true,
    });
  }

  /// A device was picked: it's asked to let this phone in first, if it hasn't.
  Future<void> pick(PeerDevice p) async {
    if (p == _target) return;
    if (_player.guest != null) return _messages.add(tr('connect-leave-jam'));
    if (p.ready) return _control(p);
    waiting = p.id;
    p.code = '';
    notifyListeners();
    final l = _linkTo(p.id);
    if (l != null) return _ask(l);
    p._dialed = null;
    unawaited(_dial(p));
  }

  /// Music playing here goes on there; otherwise what that one has is shown and steered.
  Future<void> _control(PeerDevice p) =>
      _steer(p, handOver: _player.current != null && (_player.playing || p._queue.isEmpty));

  Future<void> _steer(PeerDevice p, {required bool handOver}) async {
    final (playing, at) = (_player.playing, _player.position);
    // From a third device: it stops.
    if (_target != null) _send({'k': 'pause'});
    _lost = null;
    _target = p;
    _awaited = 0;
    await _player.goAway(_send);
    if (_target != p) return;
    if (handOver) {
      final (tracks, index) = _part();
      _synced = _ids(tracks);
      _send({'k': 'repeat', 'mode': _player.repeatMode.name});
      _send({
        'k': 'play',
        'tracks': tracks.map(jamTrack).toList(),
        'index': index,
        'pos': at.inMilliseconds,
        'playing': playing,
      });
      _player.mirror(
        index: _player.index,
        repeat: _player.repeatMode,
        playing: playing,
        loading: playing,
        position: at,
        length: _player.current?.duration ?? Duration.zero,
        volume: p._volume,
      );
    } else {
      _show(p);
    }
    _told = null;
    _tell();
    notifyListeners();
  }

  /// This phone was picked: what plays there goes on here.
  Future<void> here() async {
    if (_target == null) return;
    final playing = _player.playing;
    _send({'k': 'pause'});
    await _stay(play: playing);
  }

  Future<void> _stay({required bool play}) async {
    _target = null;
    _told = null;
    notifyListeners();
    await _player.comeBack(play: play);
  }

  bool _gone = false;

  @override
  void notifyListeners() {
    if (!_gone) super.notifyListeners();
  }

  @override
  void dispose() {
    _player.removeListener(_changed);
    _settings.removeListener(_switch);
    _gone = true;
    unawaited(_stop());
    super.dispose();
  }
}
