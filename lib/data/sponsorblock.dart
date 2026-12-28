import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

/// A part of a video that isn't music.
class Segment {
  const Segment(this.start, this.end, this.videoLength);
  final Duration start;
  final Duration end;

  /// Of the cut it was marked on; zero when unknown.
  final Duration videoLength;

  /// Marked on another cut, it would skip the wrong part.
  bool fits(Duration length) =>
      videoLength == Duration.zero || (videoLength - length).abs() < const Duration(seconds: 3);
}

/// Parts to skip, from SponsorBlock (sponsor.ajay.app). It's sent only the start of the
/// video ID's hash, so it isn't told which song plays.
class SponsorBlock {
  SponsorBlock({http.Client? client}) : _http = client ?? http.Client();
  final http.Client _http;

  Future<List<Segment>> of(String id) async {
    final r = await _http
        .get(
          Uri.https('sponsor.ajay.app', '/api/skipSegments/${'${sha256.convert(utf8.encode(id))}'.substring(0, 4)}', {
            'categories': '["music_offtopic","sponsor","selfpromo","interaction"]',
            'actionType': 'skip',
          }),
        )
        .timeout(const Duration(seconds: 8));
    if (r.statusCode == 404) return const [];
    if (r.statusCode != 200) throw http.ClientException('sponsorblock ${r.statusCode}');
    return parseSegments(jsonDecode(r.body), id);
  }
}

List<Segment> parseSegments(Object? json, String id) {
  Duration at(Object? s) => Duration(milliseconds: ((s as num? ?? 0) * 1000).round());
  return [
    for (final v in json as List)
      if (v['videoID'] == id)
        for (final s in v['segments'] as List)
          if (s['actionType'] == 'skip' && (s['segment'][1] as num) > (s['segment'][0] as num) + 0.5)
            Segment(at(s['segment'][0]), at(s['segment'][1]), at(s['videoDuration'])),
  ]..sort((a, b) => a.start.compareTo(b.start));
}
