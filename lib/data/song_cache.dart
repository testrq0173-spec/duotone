import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'fetch_audio.dart';
import 'load_log.dart';
import 'models.dart';
import 'page_cache.dart';

/// Songs the listener comes back to, kept in the phone's cache folder so that they start at
/// once. Unlike `Downloads`, nobody asked for them: the ones not heard for longest go when
/// there are [most] bytes, and Android takes them all when it needs the room.
class SongCache {
  SongCache(this._folder, {this.most = 500 << 20, http.Client? client}) : _http = client ?? http.Client() {
    try {
      if (!_folder.existsSync()) return;
      for (final f in _folder.listSync().whereType<File>()) {
        final m = _name.firstMatch(f.uri.pathSegments.last);
        // What's left of one that was cut short.
        m == null ? f.deleteSync() : _files[m[1]!] = (file: f, loudness: double.tryParse(m[2]!));
      }
    } catch (e) {
      noteLoad('kept songs: $e');
    }
  }

  final Directory _folder;
  final int most;
  final http.Client _http;

  /// The id, and how loud it is.
  static final _name = RegExp(r'^([\w-]+)~([^~]*)\.audio$');
  final _files = <String, ({File file, double? loudness})>{};
  String? _now;

  bool has(String id) => _files[id]?.file.existsSync() ?? false;

  ({File file, double? loudness})? of(String id) {
    final f = _files[id];
    if (f == null) return null;
    if (!f.file.existsSync()) {
      _files.remove(id);
      return null;
    }
    // The latest heard goes last.
    unawaited(f.file.setLastModified(DateTime.now()).catchError((Object _) {}));
    return f;
  }

  /// One that didn't play.
  void drop(String id) {
    final f = _files.remove(id);
    if (f != null) unawaited(f.file.delete().then((_) {}, onError: (Object _) {}));
  }

  /// Fetches a song once it's clear it's really heard; one at a time.
  Future<void> keep(String id, Future<AudioStream> Function() find) async {
    if (_now != null || has(id)) return;
    _now = id;
    final part = File('${_folder.path}/$id.part');
    try {
      final s = await find();
      // Put together from pieces, it has no index: the place after a seek is a guess, and the
      // lyrics would run ahead or behind.
      if (s.hls) return;
      await _folder.create(recursive: true);
      final out = part.openWrite();
      try {
        await fetchAudio(_http, s, out, cancelled: () => false);
      } finally {
        await out.close();
      }
      final file = await part.rename('${_folder.path}/$id~${s.loudnessDb ?? ''}.audio');
      _files[id] = (file: file, loudness: s.loudnessDb);
      noteLoad('$id kept: ${file.lengthSync() >> 10} kB');
      await trim(_folder, most);
    } catch (e) {
      noteLoad('$id not kept: $e');
      if (part.existsSync()) part.deleteSync();
    } finally {
      _now = null;
    }
  }
}
