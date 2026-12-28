// Shazam's audio signature and its match service, after ytm-rs's `recognize/`, itself
// ported from SongRec 0.8.2, copyright marin-m and the SongRec contributors,
// https://github.com/marin-m/SongRec, licensed under the GNU GPL v3.
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'music_api.dart';
import 'words.dart';

const shazamRate = 16000;

/// Peaks of a 16 kHz mono spectrogram in Shazam's four bands.
class Signature {
  Signature(this.samples) {
    for (var at = 0; at + 128 <= samples.length; at += 128) {
      _fft(at);
      _spreadPeaks();
      if (++_done >= 46) _findPeaks();
    }
  }

  final Int16List samples;
  final bands = List.generate(4, (_) => <(int pass, int magnitude, int bin)>[]);
  int get milliseconds => samples.length * 1000 ~/ shazamRate;

  final _ring = Int16List(2048);
  int _ringAt = 0;
  final _spectra = List.generate(256, (_) => Float64List(1025));
  final _spread = List.generate(256, (_) => Float64List(1025));
  int _at = 0;
  int _done = 0;
  final _re = Float64List(2048);
  final _im = Float64List(2048);

  static final _window = Float64List.fromList([for (var i = 1; i <= 2048; i++) 0.5 - 0.5 * cos(2 * pi * i / 2049)]);

  void _fft(int from) {
    for (var i = 0; i < 128; i++) {
      _ring[_ringAt + i] = samples[from + i];
    }
    _ringAt = (_ringAt + 128) & 2047;
    for (var i = 0; i < 2048; i++) {
      _re[i] = _ring[(i + _ringAt) & 2047] * _window[i];
      _im[i] = 0;
    }
    transform(_re, _im);
    final out = _spectra[_at];
    for (var i = 0; i <= 1024; i++) {
      out[i] = max((_re[i] * _re[i] + _im[i] * _im[i]) / (1 << 17), 1e-10);
    }
  }

  void _spreadPeaks() {
    final s = _spread[_at]..setAll(0, _spectra[_at]);
    for (var i = 0; i <= 1022; i++) {
      s[i] = max(s[i], max(s[i + 1], s[i + 2]));
    }
    for (final before in const [1, 3, 6]) {
      final f = _spread[(_at - before) & 255];
      for (var i = 0; i < 1025; i++) {
        if (s[i] > f[i]) f[i] = s[i];
      }
    }
    _at = (_at + 1) & 255;
  }

  void _findPeaks() {
    final fft = _spectra[(_at - 46) & 255];
    final spread = _spread[(_at - 49) & 255];
    double loud(double v) => max(log(v), 1 / 64) * 1477.3 + 6144;
    for (var bin = 10; bin <= 1014; bin++) {
      final v = fft[bin];
      if (v < 1 / 64 || v < spread[bin - 1]) continue;
      var around = 0.0;
      for (final o in const [-10, -7, -4, -3, 1, 2, 5, 8]) {
        around = max(around, spread[bin + o]);
      }
      if (v <= around) continue;
      for (final o in const [-53, -45, 165, 172, 179, 186, 193, 200, 214, 221, 228, 235, 242, 249]) {
        around = max(around, _spread[(_at + o) & 255][bin - 1]);
      }
      if (v <= around) continue;
      final (m, before, after) = (loud(v), loud(fft[bin - 1]), loud(fft[bin + 1]));
      final flat = m * 2 - before - after;
      if (flat <= 0 || !flat.isFinite) continue;
      final exact = (bin * 64 + ((after - before) * 32 / flat).truncate()) & 0xffff;
      final hz = (exact * (16000 / 2 / 1024 / 64)).truncate();
      final band = hz < 250
          ? -1
          : hz < 520
          ? 0
          : hz < 1450
          ? 1
          : hz < 3500
          ? 2
          : hz <= 5500
          ? 3
          : -1;
      if (band >= 0) bands[band].add((_done - 46, m.truncate().clamp(0, 0xffff), exact));
    }
  }

  Uint8List toBinary() {
    final b = BytesBuilder();
    void u32(int v) => b.add(Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little));
    void u16(BytesBuilder b, int v) => b.add([v & 255, v >> 8]);
    [0xcafe2580, 0, 0, 0x94119c00, 0, 0, 0, 3 << 27, 0, 0].forEach(u32);
    u32(samples.length + (shazamRate * 0.24).truncate());
    u32((15 << 19) + 0x40000);
    u32(0x40000000);
    u32(0);
    for (final (i, peaks) in bands.indexed) {
      if (peaks.isEmpty) continue;
      final pb = BytesBuilder();
      var pass = 0;
      for (final (p, magnitude, bin) in peaks) {
        if (p - pass >= 255) {
          pb
            ..addByte(255)
            ..add(Uint8List(4)..buffer.asByteData().setUint32(0, p, Endian.little));
          pass = p;
        }
        pb.addByte(p - pass);
        u16(pb, magnitude);
        u16(pb, bin);
        pass = p;
      }
      u32(0x60030040 + i);
      u32(pb.length);
      final pad = (4 - pb.length % 4) % 4;
      b
        ..add(pb.takeBytes())
        ..add(Uint8List(pad));
    }
    final out = b.takeBytes();
    final v = out.buffer.asByteData();
    v
      ..setUint32(8, out.length - 48, Endian.little)
      ..setUint32(52, out.length - 48, Endian.little)
      ..setUint32(4, crc32(Uint8List.sublistView(out, 8)), Endian.little);
    return out;
  }

  String get uri => 'data:audio/vnd.shazam.sig;base64,${base64Encode(toBinary())}';
}

/// A fast Fourier transform in place; the length is a power of two.
void transform(Float64List re, Float64List im) {
  final n = re.length;
  for (var i = 1, j = 0; i < n; i++) {
    var bit = n >> 1;
    for (; j & bit != 0; bit >>= 1) {
      j ^= bit;
    }
    j ^= bit;
    if (i < j) {
      final (a, b) = (re[i], im[i]);
      re[i] = re[j];
      im[i] = im[j];
      re[j] = a;
      im[j] = b;
    }
  }
  for (var len = 2; len <= n; len <<= 1) {
    final half = len >> 1;
    final step = n ~/ len;
    for (var i = 0; i < n; i += len) {
      for (var k = 0; k < half; k++) {
        final (c, s) = (_cos[k * step * (2048 ~/ n)], _sin[k * step * (2048 ~/ n)]);
        final (a, b) = (i + k, i + k + half);
        final tr = re[b] * c - im[b] * s;
        final ti = re[b] * s + im[b] * c;
        re[b] = re[a] - tr;
        im[b] = im[a] - ti;
        re[a] += tr;
        im[a] += ti;
      }
    }
  }
}

final _cos = Float64List.fromList([for (var i = 0; i < 1024; i++) cos(-2 * pi * i / 2048)]);
final _sin = Float64List.fromList([for (var i = 0; i < 1024; i++) sin(-2 * pi * i / 2048)]);

int crc32(Uint8List data) {
  var c = 0xffffffff;
  for (final b in data) {
    c ^= b;
    for (var k = 0; k < 8; k++) {
      c = c & 1 == 1 ? 0xedb88320 ^ (c >> 1) : c >> 1;
    }
  }
  return c ^ 0xffffffff;
}

/// What Shazam heard.
typedef Heard = ({String title, String artist});

class Shazam {
  Shazam({http.Client? client}) : _http = client ?? http.Client();
  final http.Client _http;

  static String _uuid() {
    final r = Random.secure();
    final b = [for (var i = 0; i < 16; i++) r.nextInt(256)];
    b[6] = b[6] & 15 | 64;
    b[8] = b[8] & 63 | 128;
    final h = [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  /// Null when it knows no song like it. Only the signature is sent, not the sound.
  Future<Heard?> identify(Signature sig) => identifyUri(sig.uri, sig.milliseconds);

  Future<Heard?> identifyUri(String uri, int milliseconds) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final http.Response r;
    try {
      r = await _http
          .post(
            Uri.parse(
              'https://amp.shazam.com/discovery/v5/en/US/android/-/tag/${_uuid().toUpperCase()}/${_uuid()}'
              '?sync=true&webv3=true&sampling=true&connected=&shazamapiversion=v3&sharehub=true&video=v3',
            ),
            headers: {
              'User-Agent': 'Dalvik/2.1.0 (Linux; U; Android 6.0.1; SM-G920F Build/MMB29K)',
              'Content-Language': 'en_US',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              // A made-up place, as ytm-rs sends.
              'geolocation': {'altitude': 300, 'latitude': 45, 'longitude': 2},
              'signature': {'samplems': milliseconds, 'timestamp': now, 'uri': uri},
              'timestamp': now,
              'timezone': 'Europe/Paris',
            }),
          )
          .timeout(const Duration(seconds: 10));
    } on TimeoutException {
      throw MusicException(tr('recognize-no-answer'));
    } catch (_) {
      throw MusicException(tr('recognize-offline'));
    }
    if (r.statusCode != 200) throw MusicException(tr('recognize-no-answer'));
    return parseHeard(jsonDecode(utf8.decode(r.bodyBytes)));
  }
}

Heard? parseHeard(Object? v) {
  final t = v is Map ? v['track'] : null;
  if (t is! Map || t['title'] is! String) return null;
  return (title: t['title'] as String, artist: t['subtitle'] as String? ?? '');
}
