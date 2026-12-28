// How long songs take to be found. Run: flutter test --run-skipped test/live_speed_test.dart
@Skip('asks the live service')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/data/music_api.dart';

/// Notes how long each request takes.
class _Timed extends http.BaseClient {
  final _inner = http.Client();
  final lines = <String>[];
  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) async {
    final w = Stopwatch()..start();
    try {
      final a = await _inner.send(r);
      lines.add(
        '${a.statusCode} ${w.elapsedMilliseconds}ms ${r.url.host.split('.').skip(1).join('.')}${r.url.path.substring(0, r.url.path.length.clamp(0, 30))}',
      );
      return a;
    } catch (e) {
      lines.add('$e ${w.elapsedMilliseconds}ms ${r.url.host}');
      rethrow;
    }
  }

  @override
  void close() => _inner.close();
}

void main() {
  test('time to find songs', () async {
    final found = MusicApi();
    final songs = [
      for (final q in ['Arijit Singh', 'Taylor Swift']) ...(await found.search(q, SearchKind.songs)).tracks.take(4),
    ];
    for (var visitor = 0; visitor < 4; visitor++) {
      final client = _Timed();
      final api = MusicApi(client: client);
      for (final t in songs.skip(visitor * 2).take(3)) {
        final w = Stopwatch()..start();
        client.lines.clear();
        try {
          final s = await api.stream(t.id);
          final ready = w.elapsedMilliseconds;
          final c = HttpClient()..userAgent = s.userAgent;
          final q = await c.getUrl(s.url);
          // As the app's player asks for it.
          if (!s.hls) q.headers.set('Range', 'bytes=0-');
          final a = await q.close();
          var bytes = 0;
          await for (final b in a) {
            if ((bytes += b.length) > 20000) break; // Over a second of sound.
          }
          stdout.writeln(
            'visitor $visitor ${t.title}: found ${ready}ms, first sound +${w.elapsedMilliseconds - ready}ms ${s.hls ? 'HLS' : 'file'} ${a.statusCode}',
          );
          c.close(force: true);
        } catch (e) {
          stdout.writeln('visitor $visitor ${t.title}: FAILED ${w.elapsedMilliseconds}ms $e');
        }
        for (final l in client.lines) {
          stdout.writeln('    $l');
        }
      }
      client.close();
    }
  }, timeout: const Timeout(Duration(minutes: 1)));
}
