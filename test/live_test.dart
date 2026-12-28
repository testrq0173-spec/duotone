// Downloads one real song. Run: flutter test --run-skipped test/live_test.dart
@Skip('asks the live service')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_mobile/data/downloads.dart';
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/data/music_api.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  // YouTube serves some anonymous visitors HLS only, so several are tried.
  test('real songs download as playable audio, as a file or in segments', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    const t = Track(id: 'NJAv_7lHUIU', title: 'Kesariya', artist: 'Arijit Singh');
    final kinds = <String>{};
    for (var i = 0; i < 10 && kinds.length < 2; i++) {
      final folder = Directory.systemTemp.createTempSync('duotone_live');
      final d = Downloads(prefs, MusicApi(), folder);
      d.messages.listen(stdout.writeln);
      d.add([t]);
      while (d.now != null) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final s = d.saved(t.id)!;
      final b = s.file.readAsBytesSync();
      final webm = b[0] == 0x1A && b[1] == 0x45 && b[2] == 0xDF && b[3] == 0xA3;
      if (!webm) {
        // ADTS from end to end: each frame's length leads to the next one's header.
        var at = 0, frames = 0;
        while (at < b.length) {
          expect(b[at] == 0xFF && b[at + 1] & 0xF6 == 0xF0, true, reason: 'frame $frames at $at');
          at += (b[at + 3] & 3) << 11 | b[at + 4] << 3 | b[at + 5] >> 5;
          frames++;
        }
        stdout.writeln('$frames AAC frames, ${(frames * 1024 / 44100).round()} s');
      }
      kinds.add(webm ? 'webm' : 'aac');
      stdout.writeln('${webm ? 'webm' : 'aac'} ${s.bytes} bytes, loudness ${s.loudnessDb}');
      await d.remove(t);
      folder.deleteSync(recursive: true);
    }
    stdout.writeln('seen: $kinds');
  }, timeout: const Timeout(Duration(minutes: 1)));
}
