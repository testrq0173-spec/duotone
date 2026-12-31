import 'dart:async';
import 'dart:convert';
import 'dart:io' show IOException;
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/downloads.dart';
import '../data/load_log.dart';
import '../data/models.dart';
import '../data/music_api.dart';
import '../data/settings.dart';
import '../data/song_cache.dart';
import '../data/sponsorblock.dart';
import '../data/taste.dart';
import '../data/words.dart';
import 'cast.dart';
import 'play_queue.dart';

/// Plays the queue, in the background too, and answers the notification, the lock screen
/// and headset buttons.
///
/// A song's address is looked up when its turn comes, as it only works for a few hours;
/// the next song's is looked up ahead so skipping is quick.
class Player extends BaseAudioHandler with ChangeNotifier {
  Player(
    this._api,
    this._settings,
    this._downloads,
    this._sponsor,
    this._prefs, {
    this.onPlayed,
    Taste? taste,
    this.kept,
  }) : _taste = taste ?? Taste(_prefs) {
    _restore();
    _settings.addListener(_applySettings);
    _applySettings();
    AudioSession.instance.then((s) => s.configure(const AudioSessionConfiguration.music()));
  }

  final MusicApi _api;
  final Settings _settings;
  final Downloads _downloads;
  final SponsorBlock _sponsor;
  final SharedPreferences _prefs;

  /// Songs heard often, if they're kept.
  final SongCache? kept;
  Timer? _keepSoon;

  /// A song started playing.
  final void Function(Track)? onPlayed;
  final Taste _taste;

  /// The song heard now, until it's known how it went.
  Track? _hearing;

  /// Heard well in this queue, the latest last: what comes next is to go with these too.
  final _enjoyed = <Track>[];
  int _skipsInRow = 0;

  /// The song heard, and once it's needed a second one for the song after it.
  late _Deck _deck = _newDeck();
  _Deck? _spare;
  AudioPlayer get _audio => _deck.audio;

  _Deck _newDeck() {
    final d = _Deck();
    d.audio.playbackEventStream.listen(
      (_) => d == _deck ? _broadcast() : null,
      onError: (Object e, StackTrace s) => d == _deck ? _onError(e, s) : d.ready = null,
    );
    d.audio.playingStream.listen((_) => d == _deck ? _broadcast() : null);
    d.audio.processingStateStream.distinct().listen((s) {
      if (s == ProcessingState.completed && d == _deck) unawaited(_ended());
    });
    return d;
  }

  /// Set while the listener is a guest in a jam: what they do is asked of the host.
  bool Function(Map<String, dynamic> cmd)? get guest => _guest;
  bool Function(Map<String, dynamic> cmd)? _guest;
  set guest(bool Function(Map<String, dynamic> cmd)? v) {
    _guest = v;
    _held = false;
    _applySettings();
  }

  /// A guest paused for themselves, whatever the host does.
  bool _held = false;

  /// A song would start here while another device is controlled: it starts there.
  void Function(Duration at) onAwayStart = (_) {};

  /// The host of a jam moved within the song.
  void Function() onSeek = () {};

  final _queue = PlayQueue();
  final _streams = <String, Future<AudioStream>>{};
  final _messages = StreamController<String>.broadcast();

  /// Goes up with every song started, so a slow answer for an older one is dropped.
  int _turn = 0;
  bool _loading = false;
  bool _wanted = false;

  /// How often this song has been tried again.
  int _tries = 0;
  static const _waits = [Duration.zero, Duration(milliseconds: 1500), Duration(seconds: 4)];
  int _failedInRow = 0;
  Duration _startedAt = Duration.zero;
  bool _findingMore = false;
  Timer? _sleep;
  DateTime? _sleepAt;
  bool _sleepAfterSong = false;
  String _applied = '';
  List<Segment> _segments = const [];
  Timer? _skip;

  /// Where the song left off last time, until it's played again.
  Duration? _resumeAt;

  Stream<String> get messages => _messages.stream;
  List<Track> get tracks => _queue.tracks;
  int get index => _queue.index;
  Track? get current => _queue.current;
  Repeat get repeatMode => _queue.repeat;
  bool get loading => _away?.loading ?? _loading || _audio.processingState == ProcessingState.buffering;
  bool get playing => _away?.playing ?? _wanted;
  Duration get position => _away?.position ?? _resumeAt ?? (_loading ? Duration.zero : _audio.position);
  Duration get duration => _away?.length ?? (_loading ? null : _audio.duration) ?? current?.duration ?? Duration.zero;
  Duration get buffered => _loading || _away != null ? Duration.zero : _audio.bufferedPosition;

  /// The position a few times a second. One timer for every screen that shows it, and
  /// none while no screen does.
  Stream<Duration> get positions => _positions.stream;
  Timer? _ticker;
  late final StreamController<Duration> _positions = StreamController.broadcast(
    onListen: () => _ticker = Timer.periodic(const Duration(milliseconds: 200), (_) => _positions.add(position)),
    onCancel: () => _ticker?.cancel(),
  );

  DateTime? get sleepAt => _sleepAt;
  bool get sleepAfterSong => _sleepAfterSong;

  /// The phone's equalizer: its bands and how far they go. Ready once a song has loaded.
  Future<AndroidEqualizerParameters> get equalizer => _deck.equalizer.parameters;

  void _applySettings() {
    _api
      ..region = _settings.region
      ..hideExplicit = _settings.hideExplicit
      ..restricted = _settings.restricted
      ..podcasts = _settings.podcasts
      ..language = language.split('-').first == 'zh' ? language : language.split('-').first;
    if (_api.saveData != _settings.saveData) {
      _api.saveData = _settings.saveData;
      _streams.clear();
    }
    _applyVolume();
    // Only what changed: each of these is a call to the phone's player.
    final now = '$_speed ${_settings.transpose} ${_settings.skipSilence} ${_settings.equalizer} ${_settings.gains}';
    if (now == _applied) return;
    _applied = now;
    for (final d in [_deck, ?_spare]) {
      _applyTo(d);
    }
  }

  /// Everyone in a jam hears the same, and a speaker plays at its own speed.
  double get _speed => _guest != null || _cast != null ? 1 : _settings.speed;

  void _applyTo(_Deck d) => unawaited(_applySound(d).catchError((Object e) => debugPrint('sound settings: $e')));

  Future<void> _applySound(_Deck d) async {
    await d.audio.setSpeed(_speed);
    if (defaultTargetPlatform != TargetPlatform.android) return;
    await d.audio.setPitch(pow(2, _settings.transpose / 12).toDouble());
    await d.audio.setSkipSilenceEnabled(_settings.skipSilence);
    await d.equalizer.setEnabled(_settings.equalizer);
    final p = await d.equalizer.parameters;
    final gains = _settings.gains;
    for (final (i, b) in p.bands.indexed) {
      await b.setGain((gains.elementAtOrNull(i) ?? 0).clamp(p.minDecibels, p.maxDecibels).toDouble());
    }
  }

  /// Loud songs are turned down to the others' level, as YouTube does; quiet ones stay.
  void _applyVolume() {
    for (final d in [_deck, ?_spare]) {
      final loud = d.loudness ?? 0;
      final db = switch (_settings.leveling) {
        Leveling.normal => max(0.0, loud),
        Leveling.quiet => max(0.0, loud + 7),
        Leveling.off => 0.0,
      };
      unawaited(d.audio.setVolume(_cast != null ? 0 : pow(10, -db / 20).toDouble() * d.fade));
    }
  }

  // ---- From one song into the next

  Timer? _soon;
  Timer? _fading;

  Duration get _fadeTime => _settings.crossfade && _cast == null && _guest == null
      ? Duration(milliseconds: (_settings.crossfadeSeconds * 1000).round())
      : Duration.zero;

  /// Gets the next song ready shortly before this one ends, and with crossfade on starts
  /// it early.
  void _watchEnd() {
    _soon?.cancel();
    final length = _audio.duration;
    if (_loading || !_audio.playing || _audio.processingState != ProcessingState.ready || length == null) return;
    if (_guest != null || current?.episode == true) return;
    final fade = _fadeTime;
    if (fade == Duration.zero && !_settings.gapless) return;
    final next = _queue.following(ended: true);
    if (next == null || next == index || _sleepAfterSong) return;
    // Short pieces aren't faded away whole.
    final faded = fade > Duration.zero && length > fade * 3;
    final left = (length - _audio.position) * (1 / _audio.speed);
    final ready = _spare?.ready == _sourceId(_queue.tracks[next]);
    final at = ready ? (faded ? fade : null) : fade + const Duration(seconds: 12);
    if (at == null) return;
    final turn = _turn;
    var wait = left > at ? left - at : Duration.zero;
    // Got ready as soon as this one plays well, so that skipping to it is instant too;
    // with less data to spend, only when it's sure to be heard.
    if (!ready && !_settings.saveData && _missed != _sourceId(_queue.tracks[next])) {
      final settled = _startedAt + const Duration(seconds: 5) - _audio.position;
      if (settled < wait) wait = settled.isNegative ? Duration.zero : settled;
    }
    _soon = Timer(wait, () {
      if (turn != _turn || _loading) return;
      final next = _queue.following(ended: true);
      if (next == null || next == index) return;
      if (_spare?.ready != _sourceId(_queue.tracks[next])) {
        unawaited(_prepare(_queue.tracks[next]).then((_) => _watchEnd()));
      } else if (faded) {
        _queue.jumpTo(next);
        unawaited(_start(fade: fade));
      }
    });
  }

  Future<void> _prepare(Track t) async {
    if (_fading != null || _preparing) return;
    _preparing = true;
    try {
      final d = _spare ??= _newDeck();
      await _load(d, t, Duration.zero);
    } catch (e) {
      noteLoad('next song: $e'); // It's loaded when its turn comes.
      _missed = _sourceId(t);
      await Future<void>.delayed(const Duration(seconds: 3));
    } finally {
      _preparing = false;
    }
  }

  bool _preparing = false;

  /// The song that couldn't be got ready early. It's tried again near the end.
  String? _missed;

  /// Puts a song on [d], without playing it.
  Future<void> _load(_Deck d, Track t, Duration at) async {
    d.ready = null;
    final watch = Stopwatch()..start();
    final id = _sourceId(t);
    final AudioSource source;
    final saved = id == t.id ? _downloads.saved(t.id) : null;
    if (saved != null && saved.file.existsSync()) {
      source = AudioSource.file(saved.file.path);
      d
        ..loudness = saved.loudnessDb
        ..source = CastSource.file(saved.file);
    } else if (_tries == 0 ? kept?.of(id) : null case final k?) {
      source = AudioSource.file(k.file.path);
      d
        ..loudness = k.loudness
        ..source = CastSource.file(k.file);
    } else {
      kept?.drop(id); // It's here again because it didn't play.
      final s = await _stream(id, sure: _tries > 0);
      final headers = {'User-Agent': s.userAgent};
      source = s.hls
          ? HlsAudioSource(s.url, headers: headers)
          // Asked for a range, the server sends as fast as it can; without one, hardly faster
          // than the song plays. ExoPlayer puts its own range in place of this after a seek.
          : ProgressiveAudioSource(s.url, headers: {...headers, 'Range': 'bytes=0-'});
      d
        ..loudness = s.loudnessDb
        ..source = CastSource.stream(s);
    }
    final found = watch.elapsedMilliseconds;
    await d.audio.setAudioSource(source, initialPosition: at);
    noteLoad(
      '"${t.title}" $id ${d == _deck ? 'loaded' : 'ready ahead'}: address $found ms, '
      'audio ${watch.elapsedMilliseconds - found} ms${source is HlsAudioSource ? ', HLS' : ''}',
    );
    _applyTo(d);
    d.ready = id;
  }

  void _endFade() {
    _fading?.cancel();
    _fading = null;
    _deck.fade = 1;
    final old = _spare;
    if (old != null && old.audio.playing) {
      old.ready = null;
      unawaited(old.audio.stop());
    }
  }

  /// [_spare] goes out as the song on [_deck] comes in.
  void _fadeOver(Duration length) {
    final (into, from) = (_deck, _spare!);
    into.fade = 0;
    final watch = Stopwatch()..start();
    _fading = Timer.periodic(const Duration(milliseconds: 50), (_) {
      final t = (watch.elapsedMicroseconds / length.inMicroseconds).clamp(0.0, 1.0);
      final smooth = _settings.crossfadeSmooth;
      into.fade = smooth ? sin(t * pi / 2) : t;
      from.fade = smooth ? cos(t * pi / 2) : 1 - t;
      _applyVolume();
      if (t == 1) _endFade();
    });
  }

  // ---- Music videos

  bool _video = false;
  final _videoOf = <String, Track?>{};

  /// The listener wants to see the videos of songs that have one.
  bool get videoOn => _video && _settings.videos && _away == null && _guest == null && _cast == null;

  /// The video that plays now, or null for just the song.
  Track? get video => videoOn ? _videoOf[current?.id] : null;

  /// What to play for [t]: its video's own sound while that's shown.
  String _sourceId(Track t) => (videoOn ? _videoOf[t.id]?.id : null) ?? t.id;

  Future<void> showVideo(bool on) async {
    final track = current;
    if (track == null || on == _video) return;
    final before = _sourceId(track);
    _video = on;
    if (on) {
      notifyListeners();
      await _findVideo(track);
      if (track != current || !_video) return;
      if (_videoOf[track.id] == null) {
        _messages.add(tr('status-video-unavailable'));
        _video = false;
      }
    }
    notifyListeners();
    if (_sourceId(track) == before) return;
    final playing = _wanted;
    await _start(at: position, play: playing);
  }

  Future<void> _findVideo(Track t) async {
    if (_videoOf[t.id] != null) return;
    try {
      _videoOf[t.id] = await _api.videoOf(t);
    } catch (e) {
      debugPrint('video: $e');
    }
  }

  // ---- Another device with Duotone (connect.dart)

  _Away? _away;

  /// Another device plays, and this phone controls it. The queue here is a copy of its.
  bool get away => _away != null;
  double get awayVolume => _away?.volume ?? 1;
  set awayVolume(double v) {
    final a = _away;
    if (a == null) return;
    a
      ..volume = v.clamp(0, 1)
      ..ask({'k': 'volume', 'v': a.volume});
    _showVolume();
    notifyListeners();
  }

  /// The phone's volume keys turn the other device up and down.
  void _showVolume() {
    final a = _away;
    androidPlaybackInfo.add(
      a == null
          ? LocalAndroidPlaybackInfo()
          : RemoteAndroidPlaybackInfo(
              volumeControlType: AndroidVolumeControlType.absolute,
              maxVolume: _volumeSteps,
              volume: (a.volume * _volumeSteps).round(),
            ),
    );
  }

  static const _volumeSteps = 20;

  @override
  Future<void> androidSetRemoteVolume(int volumeIndex) async => awayVolume = volumeIndex / _volumeSteps;

  @override
  Future<void> androidAdjustRemoteVolume(AndroidVolumeDirection direction) async =>
      awayVolume += direction.index / _volumeSteps;

  /// Goes silent here, and from now on [ask]s the other device.
  Future<void> goAway(void Function(Map<String, Object?>) ask) async {
    final (at, playing) = (position, this.playing);
    _turn++;
    _wanted = false;
    _loading = false;
    _resumeAt = null;
    _skip?.cancel();
    _soon?.cancel();
    if (_fading != null) _endFade();
    _spare?.ready = null;
    _away = _Away(ask)
      ..playing = playing
      ..at = at;
    _showVolume();
    await stopCasting();
    await _audio.stop();
    _broadcast();
  }

  /// Back to playing here, from where the other device was: at once, or on the next Play.
  Future<void> comeBack({required bool play}) async {
    if (_away == null) return;
    final at = position;
    _away = null;
    _showVolume();
    if (play) return _start(at: at);
    if (current != null) _resumeAt = at;
    _remember();
    _broadcast();
  }

  /// What the other device says it has.
  void mirror({
    List<Track> queue = const [],
    required int index,
    required Repeat repeat,
    required bool playing,
    required bool loading,
    required Duration position,
    required Duration length,
    required double volume,
  }) {
    final a = _away;
    if (a == null) return;
    final before = current?.id;
    if (queue.isNotEmpty && !listEquals([for (final t in queue) t.id], [for (final t in tracks) t.id])) {
      _queue.replace(queue, index);
    } else {
      _queue.jumpTo(index);
    }
    _queue.repeat = repeat;
    final louder = a.volume != volume;
    a
      ..playing = playing
      ..loading = loading
      ..at = position
      ..length = length > Duration.zero ? length : current?.duration ?? Duration.zero
      ..volume = volume
      ..since = DateTime.now();
    if (louder) _showVolume();
    final t = current;
    if (t != null && t.id != before) {
      mediaItem.add(_item(t, a.length));
      if (_sleepAfterSong && before != null) {
        _sleepAfterSong = false;
        a.ask({'k': 'pause'});
      }
    }
    _broadcast();
  }

  /// Another device sent its queue to play here.
  Future<void> takeOver(List<Track> tracks, int index, Duration at, {required bool play}) async {
    _failedInRow = 0;
    _queue.replace(tracks, index);
    if (play) return _start(at: at);
    _turn++;
    _wanted = false;
    _loading = false;
    _skip?.cancel();
    _soon?.cancel();
    if (_fading != null) _endFade();
    _spare?.ready = null;
    _resumeAt = at;
    mediaItem.add(_item(current!));
    await _audio.stop();
    _queueChanged();
  }

  /// Another device changed the queue around the song playing.
  void replaceAround(List<Track> tracks, int index) {
    final id = current?.id;
    // The song may have moved on meanwhile.
    final at = index < tracks.length && tracks[index].id == id ? index : tracks.indexWhere((t) => t.id == id);
    if (at < 0) return;
    _queue.replace(tracks, at);
    _queueChanged();
    if (_mayFindMore) unawaited(_findMore());
  }

  void setRepeat(Repeat r) {
    _queue.repeat = r;
    _queueChanged();
  }

  // ---- Another speaker

  CastSession? _cast;
  Timer? _castAsk;
  CastDevice? get castingTo => _cast?.device;
  double get castVolume => _cast?.volume ?? 1;
  set castVolume(double v) {
    _cast?.setVolume(v);
    notifyListeners();
  }

  /// Plays on [d] from here on. This phone goes on silently, and keeps to its time.
  Future<void> castTo(CastDevice d) async {
    await stopCasting();
    try {
      final c = await CastSession.open(d);
      _cast = c;
      _endFade();
      c.status.listen((s) {
        if (c != _cast || _loading || s.state != 'PLAYING') return;
        final off = _audio.position - s.position;
        if (off.abs() > const Duration(milliseconds: 900)) unawaited(_audio.seek(s.position));
      });
      unawaited(
        c.over.then((_) {
          if (c != _cast) return;
          _messages.add(tr('cast-lost'));
          _castGone();
          unawaited(pause());
        }),
      );
      _castAsk = Timer.periodic(const Duration(seconds: 4), (_) => c.ask());
      _applySettings();
      await _castSong();
    } catch (e) {
      debugPrint('cast: $e');
      _castGone();
      _messages.add(tr('airplay-couldnt-play', {'name': d.name, 'reason': tr('airplay-unreachable')}));
    }
    notifyListeners();
  }

  Future<void> _castSong() async {
    final (c, t, source) = (_cast, current, _deck.source);
    if (c == null || t == null || source == null || _loading) return;
    await c.load(t, source, position, play: _wanted);
  }

  void _castGone() {
    _castAsk?.cancel();
    _cast = null;
    _applySettings();
    notifyListeners();
  }

  Future<void> stopCasting() async {
    final c = _cast;
    if (c == null) return;
    _castGone();
    await c.close();
  }

  /// Waits for the next part that isn't music, and jumps over it.
  void _watchSegments() {
    _skip?.cancel();
    if (_guest != null || _loading || !_audio.playing || _audio.processingState != ProcessingState.ready) return;
    final at = _audio.position;
    for (final s in _segments) {
      if (at >= s.end - const Duration(milliseconds: 300)) continue;
      final wait = s.start <= at ? Duration.zero : (s.start - at) * (1 / _audio.speed);
      final turn = _turn;
      _skip = Timer(wait, () {
        if (turn != _turn || _loading) return;
        final length = _audio.duration;
        unawaited(seek(length != null && s.end > length ? length : s.end));
      });
      return;
    }
  }

  Future<void> _findSegments(Track t, int turn) async {
    try {
      final found = await _sponsor.of(t.id);
      if (turn != _turn) return;
      final length = _audio.duration ?? t.duration;
      _segments = length == null ? const [] : found.where((s) => s.fits(length)).toList();
      _watchSegments();
    } catch (e) {
      debugPrint('sponsorblock: $e');
    }
  }

  void _restore() {
    try {
      final j = jsonDecode(_prefs.getString('session') ?? 'null');
      if (j == null) return;
      _queue.replace([
        for (final t in j['tracks'] as List) Track.fromJson(t as Map<String, dynamic>),
      ], j['index'] as int);
      _queue.repeat = Repeat.values.byName(j['repeat'] as String);
      _resumeAt = Duration(milliseconds: j['ms'] as int);
    } catch (e) {
      debugPrint('session: $e');
    }
  }

  void _remember() {
    if (current == null) return;
    if (current case final t? when t.episode) {
      final (at, all) = (position, duration);
      final heard = all > Duration.zero && at > all * 0.97;
      _prefs.setInt('place${t.id}', heard ? 0 : at.inMilliseconds);
    }
    // A long queue is kept from a little before the song on.
    final from = max(0, index - 20);
    _prefs.setString(
      'session',
      jsonEncode({
        'tracks': [for (final t in tracks.skip(from).take(200)) t.toJson()],
        'index': index - from,
        'repeat': repeatMode.name,
        'ms': position.inMilliseconds,
      }),
    );
  }

  Future<void> playAll(List<Track> tracks, {int start = 0, bool shuffle = false}) {
    if (tracks.isEmpty) return Future.value();
    if (_guest?.call({'k': 'next', 'track': tracks[start]}) ?? false) return Future.value();
    _wentOn();
    _enjoyed.clear();
    _skipsInRow = 0;
    _queue.replace(shuffle ? ([...tracks]..shuffle()) : tracks, start);
    _failedInRow = 0;
    return _start();
  }

  /// Plays one song and fills the queue with songs like it.
  Future<void> playWithRadio(Track t) async {
    if (_guest != null) return playAll([t]);
    final started = playAll([t]);
    // Another device does that itself.
    if (_settings.autoplay && _away == null) unawaited(_findMore());
    await started;
  }

  void queueNext(Track t) {
    if (_guest?.call({'k': 'next', 'track': t}) ?? false) return;
    if (current == null) {
      unawaited(playAll([t]));
      return;
    }
    _queue.playNext(t);
    _queueChanged();
  }

  void queueLast(Track t) {
    if (_guest?.call({'k': 'add', 'track': t}) ?? false) return;
    if (current == null) {
      unawaited(playAll([t]));
      return;
    }
    _queue.addAll([t]);
    _queueChanged();
  }

  void queueAll(List<Track> t, {bool next = false}) {
    if (_guest != null) return _messages.add(tr('jam-add-one'));
    if (current == null) return unawaited(playAll(t));
    next ? t.reversed.forEach(_queue.playNext) : _queue.addAll(t);
    _queueChanged();
  }

  void removeAt(int i) {
    if (_guest?.call({'k': 'queue'}) ?? false) return;
    _queue.removeAt(i);
    _queueChanged();
  }

  void move(int from, int to) {
    if (_guest?.call({'k': 'queue'}) ?? false) return;
    _queue.move(from, to);
    _queueChanged();
  }

  void shuffleUpcoming() {
    if (_guest?.call({'k': 'queue'}) ?? false) return;
    _queue.shuffleUpcoming();
    _queueChanged();
  }

  void cycleRepeat() {
    _queue.repeat = Repeat.values[(_queue.repeat.index + 1) % Repeat.values.length];
    _away?.ask({'k': 'repeat', 'mode': _queue.repeat.name});
    _queueChanged();
  }

  void _queueChanged() {
    if (_away == null) _prefetchNext();
    _remember();
    notifyListeners();
  }

  Future<void> jumpTo(int i) {
    if (_guest?.call({'k': 'jump', 'index': i}) ?? false) return Future.value();
    _queue.jumpTo(i);
    _failedInRow = 0;
    return _start();
  }

  /// Keeps to the host of a jam: their [queue] when it changed, and where they are in it.
  Future<void> follow(List<Track>? queue, int at, Duration position, {required bool playing}) async {
    if (queue != null) {
      final before = current;
      _queue.replace(queue, at);
      if (current == null) return _broadcast();
      if (before?.id != current!.id || _resumeAt != null || _audio.processingState == ProcessingState.idle) {
        return _start(at: position, play: playing && !_held);
      }
      _broadcast();
    }
    if (_loading) return;
    if ((_audio.position - position).abs() > const Duration(milliseconds: 1200)) await _audio.seek(position);
    if (!_held && playing != _wanted) {
      _wanted = playing;
      playing ? unawaited(_audio.play()) : unawaited(_audio.pause());
      _broadcast();
    }
  }

  /// How far an episode was heard, to go on from there.
  Duration _place(Track t) {
    if (!t.episode) return Duration.zero;
    final ms = _prefs.getInt('place${t.id}') ?? 0;
    return Duration(milliseconds: ms);
  }

  Future<void> _start({Duration at = Duration.zero, bool play = true, Duration? fade}) async {
    final track = current;
    if (track == null) return;
    if (at == Duration.zero) at = _place(track);
    if (_away case final a?) {
      a
        ..playing = true
        ..loading = true
        ..at = at
        ..length = track.duration ?? Duration.zero;
      mediaItem.add(_item(track));
      onAwayStart(at);
      return _broadcast();
    }
    if (at == Duration.zero) _wentOn();
    final turn = ++_turn;
    _loading = true;
    _wanted = play;
    _resumeAt = null;
    _segments = const [];
    _skip?.cancel();
    _soon?.cancel();
    if (_fading != null) _endFade();
    if (at == Duration.zero) _tries = 0;
    mediaItem.add(_item(track));
    _broadcast();
    try {
      if (_video && _settings.videos) await _findVideo(track);
      if (turn != _turn) return;
      final ready = at == Duration.zero && _spare?.ready == _sourceId(track);
      // The old song goes on until the new one is there to fade into.
      final over = fade != null && _audio.playing;
      // Not stopped, which would take the phone's player down and set up a new one.
      if (!over && !ready) await _audio.pause();
      if (ready || over) {
        final next = _spare ??= _newDeck();
        if (!ready) await _load(next, track, at);
        if (turn != _turn) return;
        _spare = _deck;
        _deck = next;
        _spare!.ready = null;
        if (over) {
          _fadeOver(fade);
        } else {
          unawaited(_spare!.audio.stop());
        }
      } else {
        await _load(_deck, track, at);
      }
      if (turn != _turn) return;
      _applyVolume();
      _startedAt = at;
      _loading = false;
      _failedInRow = 0;
      if (_wanted) unawaited(_audio.play());
      if (_cast != null) unawaited(_castSong().catchError((Object e) => debugPrint('cast: $e')));
      mediaItem.add(_item(track, _audio.duration));
      _broadcast();
      _hearing = track;
      if (at < const Duration(seconds: 1) || track.episode) onPlayed?.call(track);
      _prefetchNext();
      _keepIfLoved(track);
      _remember();
      if (_settings.sponsorBlock) unawaited(_findSegments(track, turn));
      if (_mayFindMore) unawaited(_findMore());
    } on PlayerInterruptedException {
      // Another song was started meanwhile.
    } catch (e) {
      if (turn == _turn) await _failed(track, e, at);
    }
  }

  /// A few times more with a fresh address, further and further apart: a change of network
  /// or a refusal passes. Then on to the next song, but not through a whole queue that
  /// fails, and not without a connection.
  Future<void> _failed(Track track, Object e, Duration at) async {
    noteLoad('"${track.title}" ${track.id} failed${_tries > 0 ? ', try ${_tries + 1}' : ''}: $e');
    // The others too: addresses only work on the network they were looked up on.
    _streams.clear();
    _spare?.ready = null;
    if (_tries < _waits.length && (e is! MusicException || e is Refusal)) {
      final wait = _waits[_tries++];
      if (wait > Duration.zero) {
        final turn = _turn;
        _loading = true;
        _broadcast();
        await Future<void>.delayed(wait);
        if (turn != _turn) return;
      }
      // Not from zero, which would count the tries anew.
      return _start(at: at > Duration.zero ? at : const Duration(milliseconds: 1), play: _wanted);
    }
    _loading = false;
    final why = e is MusicException ? e.message : tr('backend-unreachable');
    _messages.add(tr('status-track-failed', {'title': track.title, 'reason': why}));
    final next = _queue.following(ended: false);
    final offline = e is http.ClientException || e is TimeoutException || e is IOException;
    // Without a connection the next one won't play either, unless it's downloaded.
    final may = !offline || (next != null && _isHere(_queue.tracks[next]));
    if (++_failedInRow < 3 && next != null && may && _wanted && _guest == null) {
      _queue.jumpTo(next);
      return _start();
    }
    _wanted = false;
    if (offline) _resumeAt = at;
    // The song before is still there, and isn't what Play should go on with.
    unawaited(_audio.stop());
    _broadcast();
  }

  /// The audio failed partway: usually its address ran out during a long pause.
  void _onError(Object e, StackTrace _) {
    final track = current;
    if (_loading || track == null) return;
    // It played for a while on this address, so it's worth another one.
    if (_audio.position > _startedAt + const Duration(seconds: 10)) _tries = 0;
    unawaited(_failed(track, e, _audio.position));
  }

  /// Looks up the song that was left off, so Play finds it ready.
  void warmUp() {
    final t = current;
    if (t != null && !_isHere(t)) unawaited(_stream(t.id).then((_) {}, onError: (_) {}));
  }

  Future<AudioStream> _stream(String id, {bool sure = false}) async {
    final known = _streams[id];
    if (known != null) {
      try {
        final s = await known;
        if (s.usable) return s;
      } catch (_) {
        // Looked up ahead and failed: ask again now.
      }
    }
    if (_streams.length > 30) _streams.clear();
    return _streams[id] = _api.stream(id, sure: sure);
  }

  /// A song that's likely heard again is fetched beside playing it, once it's under way.
  void _keepIfLoved(Track t) {
    _keepSoon?.cancel();
    final kept = this.kept;
    if (kept == null || _settings.saveData || t.episode || !_taste.returnsTo(t)) return;
    if ((t.duration ?? Duration.zero) > const Duration(minutes: 12) || _isHere(t)) return;
    _keepSoon = Timer(const Duration(seconds: 20), () {
      if (current == t && playing) unawaited(kept.keep(t.id, () => _stream(t.id)));
    });
  }

  /// Plays without a connection.
  bool _isHere(Track t) => _downloads.isSaved(t) || (kept?.has(t.id) ?? false);

  void _prefetchNext() {
    final next = _queue.following(ended: false);
    if (next == null || next == _queue.index || _isHere(_queue.tracks[next])) return;
    unawaited(_stream(_queue.tracks[next].id).then((_) {}, onError: (_) {}));
  }

  bool get _mayFindMore =>
      _settings.autoplay && _guest == null && current?.episode != true && _queue.isLast && _queue.repeat == Repeat.off;

  /// How the song before went. [skipped]: the listener pressed Next.
  void _wentOn({bool skipped = false}) {
    final t = _hearing;
    if (t == null) return;
    _hearing = null;
    final length = _audio.duration ?? t.duration;
    if (length == null || length == Duration.zero) return;
    final part = _audio.position.inMilliseconds / length.inMilliseconds;
    _taste.heard(t, part, skipped: skipped);
    if (part >= 0.7) {
      _skipsInRow = 0;
      _enjoyed
        ..remove(t)
        ..add(t);
      if (_enjoyed.length > 5) _enjoyed.removeAt(0);
    } else if (skipped && part < 0.35) {
      _enjoyed.remove(t);
      // One may be chance. After the second, what's to come is thought over.
      _skipsInRow++;
      if (_skipsInRow.isEven) unawaited(retune());
    }
  }

  /// Songs to go on with after [track]: around it, and around what went well before it.
  Future<List<Track>> _more(Track track) async {
    final others = [
      for (final t in _enjoyed.reversed)
        if (t.id != track.id) t,
    ].take(2);
    final lists = await Future.wait([
      _api.radio(track.id),
      for (final t in others) _api.radio(t.id).catchError((Object _) => const <Track>[]),
    ]);
    return _taste.rank(lists, without: {for (final t in _queue.tracks) t.id});
  }

  /// The listener showed what they like or don't: the songs that joined by themselves make
  /// way for ones that go with it.
  Future<void> retune() async {
    // From the last song that went well, or the one the queue began with, not from one
    // that was just skipped.
    final track = _skipsInRow > 0 ? _enjoyed.lastOrNull ?? _queue.tracks.firstOrNull : current;
    if (track == null || !_settings.autoplay || _guest != null || _away != null) return;
    if (_findingMore || !_queue.hasAuto) return;
    _findingMore = true;
    final before = current;
    try {
      final more = await _more(track);
      if (more.length < 5 || !_queue.hasAuto || before == null || !_queue.tracks.contains(before)) return;
      _queue.renew(more);
      _queueChanged();
    } catch (e) {
      noteLoad('retune: $e');
    } finally {
      _findingMore = false;
    }
  }

  /// [t] was liked: more like it, if it's playing.
  void liked(Track t) {
    if (t.id != current?.id) return;
    _skipsInRow = 0;
    _enjoyed
      ..remove(t)
      ..add(t);
    unawaited(retune());
  }

  Future<void> _findMore() async {
    final track = current;
    if (track == null || _findingMore) return;
    _findingMore = true;
    try {
      final more = await _more(track);
      if (_queue.tracks.contains(track)) {
        _queue.addNew(more);
        _queueChanged();
      }
    } catch (e) {
      debugPrint('radio: $e');
    } finally {
      _findingMore = false;
    }
  }

  Future<void> _ended() async {
    // A guest's next song comes from the host.
    if (_loading || _guest != null) return;
    if (current case final t? when t.episode) await _prefs.remove('place${t.id}');
    if (_mayFindMore) await _findMore();
    final next = _queue.following(ended: true);
    if (_sleepAfterSong && next != null) {
      _sleepAfterSong = false;
      _wanted = false;
      _queue.jumpTo(next);
      _resumeAt = Duration.zero;
      await _audio.stop();
      mediaItem.add(_item(current!));
      _remember();
      return _broadcast();
    }
    if (next == null) {
      _sleepAfterSong = false;
      _wanted = false;
      await _audio.pause();
      await _audio.seek(Duration.zero);
      return _broadcast();
    }
    _queue.jumpTo(next);
    await _start();
  }

  @override
  Future<void> play() async {
    if (_away case final a?) return a.ask({'k': 'resume'});
    if (current == null) return;
    if (_guest != null && !_held) {
      _guest!({'k': 'toggle'});
      return;
    }
    _held = false;
    _wanted = true;
    _broadcast();
    if (_loading) return;
    // Nothing loaded: the last song failed, or the service was stopped.
    if (_resumeAt != null || _audio.processingState == ProcessingState.idle) {
      _tries = 0;
      return _start(at: position);
    }
    _cast?.play();
    unawaited(_audio.play());
  }

  @override
  Future<void> pause() async {
    if (_away case final a?) return a.ask({'k': 'pause'});
    // For themselves: the others in the jam go on.
    _held = _guest != null;
    _wanted = false;
    if (_fading != null) _endFade();
    _cast?.pause();
    await _audio.pause();
    _remember();
    _broadcast();
  }

  Future<void> toggle() => playing ? pause() : play();

  @override
  Future<void> seek(Duration position) async {
    if (_away case final a?) {
      a
        ..at = position
        ..since = DateTime.now()
        ..ask({'k': 'seek', 'pos': position.inMilliseconds});
      return _broadcast();
    }
    if (_resumeAt != null) {
      _resumeAt = position;
      return _broadcast();
    }
    if (_guest?.call({'k': 'seek', 'pos': position.inMilliseconds}) ?? false) return;
    if (_loading) return;
    if (_fading != null) _endFade();
    _cast?.seek(position);
    await _audio.seek(position);
    onSeek();
  }

  @override
  Future<void> skipToNext() async {
    if (_away case final a?) return a.ask({'k': 'next'});
    if (_guest?.call({'k': 'skip'}) ?? false) return;
    var next = _queue.following(ended: false);
    if (next == null && _settings.autoplay) {
      await _findMore();
      next = _queue.following(ended: false);
    }
    if (next == null) return;
    _wentOn(skipped: true);
    if (!_settings.crossfadeSkips || _fadeTime == Duration.zero) return jumpTo(next);
    _queue.jumpTo(next);
    _failedInRow = 0;
    await _start(fade: _fadeTime);
  }

  /// The start of the song, or the song before it within the first few seconds.
  @override
  Future<void> skipToPrevious() async {
    if (_away case final a?) return a.ask({'k': 'prev'});
    if (_guest?.call({'k': 'prev'}) ?? false) return;
    if (position > const Duration(seconds: 4) || index <= 0) return seek(Duration.zero);
    await jumpTo(index - 1);
  }

  @override
  Future<void> stop() async {
    // The other device goes on.
    if (_away != null) return super.stop();
    _remember();
    if (current != null) _resumeAt = position;
    _turn++;
    _wanted = false;
    _loading = false;
    _soon?.cancel();
    if (_fading != null) _endFade();
    await stopCasting();
    await _audio.stop();
    _broadcast();
    await super.stop();
  }

  /// Swiped away from the recent apps: goes on if it's playing.
  @override
  Future<void> onTaskRemoved() async {
    if (!playing) await stop();
  }

  /// Pauses after [d], or once the song ends with [afterSong].
  void sleepIn(Duration? d, {bool afterSong = false}) {
    _sleepAfterSong = afterSong;
    _sleep?.cancel();
    _sleep = d == null
        ? null
        : Timer(d, () {
            _sleepAt = null;
            unawaited(pause());
          });
    _sleepAt = d == null ? null : DateTime.now().add(d);
    notifyListeners();
  }

  MediaItem _item(Track t, [Duration? length]) {
    final art = t.art(600);
    return MediaItem(
      id: t.id,
      title: t.title,
      artist: t.artist,
      album: t.album,
      duration: length ?? t.duration,
      artUri: art == null ? null : Uri.parse(art),
    );
  }

  void _broadcast() {
    if (_away case final a?) {
      playbackState.add(
        PlaybackState(
          controls: [
            MediaControl.skipToPrevious,
            a.playing ? MediaControl.pause : MediaControl.play,
            MediaControl.skipToNext,
          ],
          systemActions: const {MediaAction.seek},
          androidCompactActionIndices: const [0, 1, 2],
          processingState: a.loading ? AudioProcessingState.loading : AudioProcessingState.ready,
          playing: a.playing,
          updatePosition: position,
          queueIndex: index < 0 ? null : index,
        ),
      );
      return notifyListeners();
    }
    _watchSegments();
    _watchEnd();
    if (!_loading && _wanted != _audio.playing && _audio.processingState == ProcessingState.ready) _syncOutside();
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          _wanted ? MediaControl.pause : MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {MediaAction.seek},
        androidCompactActionIndices: const [0, 1, 2],
        // Between songs it's loading, not finished, so Android keeps the service up.
        processingState: _loading
            ? AudioProcessingState.loading
            : switch (_audio.processingState) {
                ProcessingState.idle => AudioProcessingState.idle,
                ProcessingState.loading || ProcessingState.completed => AudioProcessingState.loading,
                ProcessingState.buffering => AudioProcessingState.buffering,
                ProcessingState.ready => AudioProcessingState.ready,
              },
        playing: _wanted,
        updatePosition: position,
        bufferedPosition: buffered,
        speed: _audio.speed,
        queueIndex: index < 0 ? null : index,
      ),
    );
    notifyListeners();
  }

  /// A call or unplugged headphones pause the audio, and the end of a call resumes it,
  /// without this class asking. play() and pause() report a moment after they're asked
  /// for, so this looks again before it takes a difference for one of those.
  void _syncOutside() {
    final turn = _turn;
    Timer(const Duration(milliseconds: 300), () {
      if (turn != _turn || _loading || _wanted == _audio.playing) return;
      if (_audio.processingState != ProcessingState.ready) return;
      _wanted = _audio.playing;
      _broadcast();
    });
  }
}

/// How the device controlled from here is doing.
class _Away {
  _Away(this.ask);
  final void Function(Map<String, Object?>) ask;
  bool playing = false;
  bool loading = false;
  Duration at = Duration.zero;
  Duration length = Duration.zero;
  DateTime since = DateTime.now();
  double volume = 1;

  Duration get position {
    final p = playing && !loading ? at + DateTime.now().difference(since) : at;
    return length > Duration.zero && p > length ? length : p;
  }
}

/// One of the two players songs take turns on.
class _Deck {
  _Deck() {
    // Headers go straight to ExoPlayer, not through a proxy on the phone.
    audio = AudioPlayer(
      useProxyForRequestHeaders: false,
      audioPipeline: AudioPipeline(androidAudioEffects: [equalizer]),
      // Starts with half a second in hand rather than 2.5: the rest comes far faster than
      // it plays.
      audioLoadConfiguration: const AudioLoadConfiguration(
        androidLoadControl: AndroidLoadControl(
          bufferForPlaybackDuration: Duration(milliseconds: 500),
          bufferForPlaybackAfterRebufferDuration: Duration(seconds: 2),
        ),
      ),
    );
  }

  final equalizer = AndroidEqualizer();
  late final AudioPlayer audio;

  /// The song that's loaded and waits at its start.
  String? ready;
  double? loudness;

  /// How far it's faded in, from 0 to 1.
  double fade = 1;
  CastSource? source;
}
