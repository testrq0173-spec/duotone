import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'models.dart';
import 'music_api.dart';
import 'words.dart';

/// Writes a song's audio as YouTube serves it to [out]. False when [cancelled] meanwhile.
Future<bool> fetchAudio(
  http.Client client,
  AudioStream s,
  IOSink out, {
  required bool Function() cancelled,
  void Function(double)? progress,
}) => s.hls ? _segments(client, s, out, cancelled, progress) : _file(client, s, out, cancelled, progress);

/// In pieces, so a dropped connection fails soon and the server doesn't slow it down.
Future<bool> _file(
  http.Client client,
  AudioStream s,
  IOSink out,
  bool Function() cancelled,
  void Function(double)? progress,
) async {
  final size = s.size;
  if (size == null) throw MusicException(tr('backend-unexpected-reply'));
  const piece = 2 << 20;
  var done = 0;
  while (done < size) {
    if (cancelled()) return false;
    final end = done + piece < size ? done + piece : size;
    final r = await client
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
      progress?.call(done / size);
    }
    if (done < end) throw MusicException(tr('backend-unreachable'));
  }
  return !cancelled();
}

/// A song served as HLS: its AAC segments, put together as one file.
Future<bool> _segments(
  http.Client client,
  AudioStream s,
  IOSink out,
  bool Function() cancelled,
  void Function(double)? progress,
) async {
  Future<http.Response> get(Uri url) async {
    final r = await client.get(url, headers: {'User-Agent': s.userAgent}).timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) throw MusicException(tr('backend-http-status', {'status': r.statusCode}));
    return r;
  }

  final list = [
    for (final l in const LineSplitter().convert((await get(s.url)).body))
      if (l.trim().isNotEmpty && !l.startsWith('#')) s.url.resolve(l.trim()),
  ];
  if (list.isEmpty) throw MusicException(tr('backend-unexpected-reply'));
  for (final (i, url) in list.indexed) {
    if (cancelled()) return false;
    out.add(withoutId3((await get(url)).bodyBytes));
    progress?.call((i + 1) / list.length);
  }
  return !cancelled();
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
