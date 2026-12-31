import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'fetch_audio.dart';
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
      whole = await fetchAudio(_http, s, out, cancelled: () => _cancel, progress: _show);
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
