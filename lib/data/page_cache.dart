import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'load_log.dart';

/// How far what's asked in here may be answered from the [PageCache].
enum Ask {
  /// Only from there, however old it is.
  kept,

  /// Not from there: the listener pulled down for something newer.
  anew;

  static Ask? get now => Zone.current[Ask] as Ask?;
  T run<T>(T Function() f) => runZoned(f, zoneValues: {Ask: this});
}

class NotKept implements Exception {
  const NotKept();
}

/// Answers of the services as they last came, so that a page seen before is there at once,
/// also without a connection. They're in the phone's cache folder, which Android empties
/// when it needs the room, as does Settings › Storage.
class PageCache {
  PageCache(this._folder, {this.most = 40 << 20});
  final Directory _folder;

  /// In bytes, compressed.
  final int most;

  File _file(String key) => File('${_folder.path}/${sha1.convert(utf8.encode(key))}');

  /// What's kept for [key]: with [fresh], only if it's no older than that.
  Future<List<int>?> read(String key, [Duration? fresh]) async {
    final file = _file(key);
    try {
      final at = await file.lastModified();
      final age = DateTime.now().difference(at);
      if (fresh != null && (age > fresh || age.isNegative)) return null;
      return gzip.decode(await file.readAsBytes());
    } on PathNotFoundException {
      return null;
    } catch (e) {
      noteLoad('kept page: $e');
      return null;
    }
  }

  Future<void> write(String key, List<int> bytes) async {
    try {
      final small = await Isolate.run(() => gzip.encode(bytes));
      await _folder.create(recursive: true);
      // Whole or not at all.
      final file = _file(key), part = File('${file.path}.${identityHashCode(small)}');
      await part.writeAsBytes(small);
      await part.rename(file.path);
    } catch (e) {
      noteLoad('page not kept: $e');
    }
  }

  /// Makes room by leaving out what's oldest.
  Future<void> tidy() => trim(_folder, most);
}

/// Deletes the files of [folder] that were longest not touched, until at most [most] bytes are left.
Future<void> trim(Directory folder, int most) async {
  try {
    if (!await folder.exists()) return;
    final files = [
      await for (final f in folder.list())
        if (f is File) (f, await f.stat()),
    ]..sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
    var sum = 0;
    for (final (f, s) in files) {
      if ((sum += s.size) > most) await f.delete();
    }
  } catch (e) {
    noteLoad('cache: $e');
  }
}

/// Keeps what's got, for answers that hardly ever change: lyrics.
class KeptClient extends http.BaseClient {
  KeptClient(this._inner, this._pages, this._fresh);
  final http.Client _inner;
  final PageCache _pages;
  final Duration _fresh;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) async {
    if (r.method != 'GET') return _inner.send(r);
    final key = '${r.url}';
    final known = await _pages.read(key, _fresh);
    if (known != null) return http.StreamedResponse(Stream.value(known), 200, request: r);
    final a = await _inner.send(r);
    if (a.statusCode != 200) return a;
    final bytes = await a.stream.toBytes();
    // "[]" and the like: it may be there tomorrow.
    if (bytes.length > 60) unawaited(_pages.write(key, bytes));
    return http.StreamedResponse(Stream.value(bytes), 200, headers: a.headers, request: r);
  }

  @override
  void close() => _inner.close();
}
