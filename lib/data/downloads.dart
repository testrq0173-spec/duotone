import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'music_api.dart';
import 'words.dart';

class Saved {
  const Saved(this.track, this.file, this.bytes, this.loudnessDb);
  final Track track;
  final File file;
  final int bytes;
  final double? loudnessDb;
}

/// Songs kept on the phone, as YouTube serves them, to play without a connection. They're
/// fetched one at a time while the app runs.
class Downloads extends ChangeNotifier {
  Downloads(this._prefs, this._api, this._folder, {http.Client? client}) : _http = client ?? http.Client() {
    try {
      for (final j in jsonDecode(_prefs.getString('downloads') ?? '[]') as List) {
        final file = File('${_folder.path}/${j['file']}');
        // One the system or the listener deleted just stops counting.
        if (!file.existsSync()) continue;
        final t = Track.fromJson(j['track'] as Map<String, dynamic>);
        _saved[t.id] = Saved(t, file, j['bytes'] as int, (j['loudness'] as num?)?.toDouble());
      }
    } catch (e) {
      debugPrint('downloads: $e');
    }
  }

  final SharedPreferences _prefs;
  final MusicApi _api;
  final Directory _folder;
  final http.Client _http;
  final _saved = <String, Saved>{};
  final _waiting = <Track>[];
  final _messages = StreamController<String>.broadcast();
  Track? _now;
  double _progress = 0;
  bool _cancel = false;

  Stream<String> get messages => _messages.stream;

  /// Newest first.
  List<Track> get tracks => [for (final s in _saved.values) s.track].reversed.toList();
  List<Track> get waiting => List.unmodifiable(_waiting);
  Track? get now => _now;
  double get progress => _progress;
  int get bytes => _saved.values.fold(0, (n, s) => n + s.bytes);

  Saved? saved(String id) => _saved[id];
  bool isSaved(Track t) => _saved.containsKey(t.id);
  bool isPending(Track t) => _now == t || _waiting.contains(t);

  void add(Iterable<Track> tracks) {
    for (final t in tracks) {
      if (!isSaved(t) && !isPending(t)) _waiting.add(t);
    }
    notifyListeners();
    if (_now == null) unawaited(_run());
  }

  /// Deletes a saved song, or stops one that isn't yet.
  Future<void> remove(Track t) async {
    _waiting.remove(t);
    if (_now == t) _cancel = true;
    final s = _saved.remove(t.id);
    _store();
    notifyListeners();
    if (s != null && s.file.existsSync()) await s.file.delete();
  }

  Future<void> _run() async {
    var failed = 0;
    while (_waiting.isNotEmpty) {
      final t = _now = _waiting.removeAt(0);
      _progress = 0;
      _cancel = false;
      notifyListeners();
      try {
        await _fetch(t);
        failed = 0;
      } catch (e) {
        debugPrint('download ${t.id}: $e');
        _messages.add(
          tr('own-download-failed', {
            'title': t.title,
            'reason': e is MusicException ? e.message : tr('backend-unreachable'),
          }),
        );
        // No connection: the rest would fail the same way.
        if (++failed == 3) _waiting.clear();
      }
    }
    _now = null;
    notifyListeners();
  }

  Future<void> _fetch(Track t) async {
    final s = await _api.stream(t.id, sure: true);
    await _folder.create(recursive: true);
    final part = File('${_folder.path}/${t.id}.part');
    final out = part.openWrite();
    var whole = false;
    try {
      whole = s.hls ? await _segments(s, out) : await _file(s, out);
    } finally {
      await out.close();
      if (!whole && part.existsSync()) await part.delete();
    }
    if (!whole) return; // Cancelled.
    final file = await part.rename('${_folder.path}/${t.id}.audio');
    _saved[t.id] = Saved(t, file, file.lengthSync(), s.loudnessDb);
    _store();
    notifyListeners();
  }

  /// In pieces, so a dropped connection fails soon and the server doesn't slow it down.
  /// False when cancelled, as for [_segments].
  Future<bool> _file(AudioStream s, IOSink out) async {
    final size = s.size;
    if (size == null) throw MusicException(tr('backend-unexpected-reply'));
    const piece = 2 << 20;
    var done = 0;
    while (done < size) {
      if (_cancel) return false;
      final end = done + piece < size ? done + piece : size;
      final r = await _http
          .send(
            http.Request('GET', s.url)..headers.addAll({'User-Agent': s.userAgent, 'Range': 'bytes=$done-${end - 1}'}),
          )
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 206 && !(r.statusCode == 200 && done == 0 && end == size)) {
        throw MusicException(tr('backend-http-status', {'status': r.statusCode}));
      }
      await for (final chunk in r.stream.timeout(const Duration(seconds: 20))) {
        out.add(chunk);
        done += chunk.length;
        _show(done / size);
      }
      if (done < end) throw MusicException(tr('backend-unreachable'));
    }
    return !_cancel;
  }

  /// A song served as HLS: its AAC segments, put together as one file.
  Future<bool> _segments(AudioStream s, IOSink out) async {
    Future<http.Response> get(Uri url) async {
      final r = await _http.get(url, headers: {'User-Agent': s.userAgent}).timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) throw MusicException(tr('backend-http-status', {'status': r.statusCode}));
      return r;
    }

    final list = [
      for (final l in const LineSplitter().convert((await get(s.url)).body))
        if (l.trim().isNotEmpty && !l.startsWith('#')) s.url.resolve(l.trim()),
    ];
    if (list.isEmpty) throw MusicException(tr('backend-unexpected-reply'));
    for (final (i, url) in list.indexed) {
      if (_cancel) return false;
      out.add(withoutId3((await get(url)).bodyBytes));
      _show((i + 1) / list.length);
    }
    return !_cancel;
  }

  void _show(double progress) {
    final step = progress - _progress > 0.02 || progress >= 1;
    if (!step) return;
    _progress = progress;
    notifyListeners();
  }

  void _store() => _prefs.setString(
    'downloads',
    jsonEncode([
      for (final s in _saved.values)
        {'track': s.track.toJson(), 'file': '${s.track.id}.audio', 'bytes': s.bytes, 'loudness': s.loudnessDb},
    ]),
  );
}

/// HLS audio starts each segment with an ID3 tag for its timing, which has no place in the
/// middle of a file.
Uint8List withoutId3(Uint8List b) {
  var at = 0;
  while (b.length >= at + 10 && b[at] == 0x49 && b[at + 1] == 0x44 && b[at + 2] == 0x33) {
    at += 10 + (b[at + 6] << 21 | b[at + 7] << 14 | b[at + 8] << 7 | b[at + 9]);
  }
  return Uint8List.sublistView(b, at < b.length ? at : b.length);
}
