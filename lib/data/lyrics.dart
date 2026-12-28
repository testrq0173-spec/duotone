import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import 'models.dart';
import 'music_api.dart';
import 'words.dart';

/// Part of a line with a time of its own: a word, or a piece of one.
class LyricWord {
  const LyricWord(this.start, this.end, this.from, this.to);
  final Duration start;
  final Duration end;

  /// Where it is in the line's text.
  final int from;
  final int to;
}

class LyricLine {
  const LyricLine(this.at, this.text, [this.words = const []]);

  /// Null in lyrics without timing.
  final Duration? at;
  final String text;

  /// Empty when only the line is timed.
  final List<LyricWord> words;
}

class Lyrics {
  const Lyrics(this.lines, this.source, {this.link});
  final List<LyricLine> lines;

  /// Who they're from, shown under them.
  final String source;
  final String? link;

  bool get timed => lines.isNotEmpty && lines.first.at != null;
  bool get byWord => lines.any((l) => l.words.isNotEmpty);
}

/// Lyrics from the sources ytm-rs asks that are open to any app: Unison (word by word
/// for some songs), LRCLIB, and YouTube Music's own. The first two are community databases
/// that are sent the song's title, artist and length.
class LyricsApi {
  LyricsApi({http.Client? client, this.plain}) : _http = client ?? http.Client();
  final http.Client _http;

  /// YouTube Music's words for a song's id.
  final Future<String?> Function(String id)? plain;
  final _cache = <String, Lyrics>{};

  /// The sources, by the names Settings and the lyrics' toolbar call them.
  static const sources = ['Unison', 'LRCLIB', 'YouTube Music'];

  /// Whether a source is asked. Set from Settings.
  bool Function(String source) uses = (_) => true;

  /// The song's lyrics, the best timed there are, or from [source] alone; null when
  /// there are none.
  Future<Lyrics?> of(Track t, {String? source}) async {
    final key = '${t.id} ${source ?? sources.where(uses)}';
    final known = _cache[key];
    if (known != null) return known;
    // One source being down doesn't hide what another has.
    Object? failed;
    Future<Lyrics?> ask(String name, Future<Lyrics?> Function() f) async {
      if (source == null ? !uses(name) : source != name) return null;
      try {
        final l = await f();
        return l == null || l.lines.isEmpty ? null : l;
      } catch (e) {
        failed = e;
        return null;
      }
    }

    final unison = ask('Unison', () => _unison(t).timeout(const Duration(seconds: 6)));
    final lrclib = ask('LRCLIB', () => _lrclib(t).timeout(const Duration(seconds: 12)));
    final a = await unison;
    var best = a != null && a.byWord ? a : null;
    if (best == null) {
      final b = await lrclib;
      best = [a, b].where((l) => l != null && l.timed).firstOrNull ?? a ?? b;
    }
    if (best == null && plain != null) {
      best = await ask('YouTube Music', () async {
        final s = await plain!(t.id);
        return s == null ? null : Lyrics(_untimed(s), 'YouTube Music');
      });
    }
    if (best == null && failed != null) throw failed!;
    if (best != null) _cache[key] = best;
    return best;
  }

  static const _agent = {'User-Agent': 'Duotone/1.0'};

  Future<Lyrics?> _unison(Track t) async {
    // Given a video it doesn't know, it doesn't look at the names: asked again by those.
    for (final id in [t.id, null]) {
      final r = await _http.get(
        Uri.https('unison.betterlyrics.org', '/lyrics', {
          'v': ?id,
          'song': id == null ? plainTitle(t.title) : t.title,
          'artist': id == null ? t.artist.split(',').first.trim() : t.artist,
          'duration': '${t.duration?.inSeconds ?? 0}',
          'album': ?t.album,
        }),
        headers: _agent,
      );
      if (r.statusCode == 404) continue;
      if (r.statusCode != 200) throw http.ClientException('unison ${r.statusCode}');
      return parseUnison(jsonDecode(utf8.decode(r.bodyBytes)), t.id);
    }
    return null;
  }

  Future<Lyrics?> _lrclib(Track t) async {
    final r = await _http.get(
      Uri.https('lrclib.net', '/api/search', {
        'track_name': plainTitle(t.title),
        'artist_name': t.artist.split(',').first.trim(),
      }),
      headers: _agent,
    );
    if (r.statusCode != 200) throw http.ClientException('lrclib ${r.statusCode}');
    final found = (jsonDecode(utf8.decode(r.bodyBytes)) as List).cast<Map<String, dynamic>>();
    return Lyrics(pickLyrics(found, t.duration), 'LRCLIB', link: 'https://lrclib.net');
  }
}

List<LyricLine> _untimed(String text) => [
  for (final l in const LineSplitter().convert(text.trim())) LyricLine(null, l.trim()),
];

/// Unison asks apps to credit it and whoever sent the lyrics in.
Lyrics? parseUnison(Object? answer, String id) {
  final d = answer is Map ? answer['data'] : null;
  if (d is! Map || d['lyrics'] is! String) return null;
  final text = d['lyrics'] as String;
  final by = d['submitter'] is Map ? (d['submitter'] as Map)['displayName'] : null;
  final lines = switch (d['format']) {
    'ttml' => parseTtml(text),
    'lrc' => parseLrc(text),
    'plain' => _untimed(text),
    _ => const <LyricLine>[],
  };
  if (lines.isEmpty) return null;
  return Lyrics(
    lines,
    by is String && by.trim().isNotEmpty ? 'Unison • ${tr('player-lyrics-submitted-by', {'name': by})}' : 'Unison',
    link: 'https://unison.betterlyrics.org/song/${d['videoId'] ?? id}',
  );
}

/// "1:02.345", "12.5s" or "250ms".
Duration ttmlTime(String t) {
  t = t.trim();
  for (final (suffix, ms) in const [('ms', 1.0), ('h', 3600000.0), ('m', 60000.0), ('s', 1000.0)]) {
    if (t.endsWith(suffix)) {
      final n = double.tryParse(t.substring(0, t.length - suffix.length));
      if (n != null) return Duration(milliseconds: (n * ms).round());
    }
  }
  var seconds = 0.0;
  for (final p in t.split(':')) {
    seconds = seconds * 60 + (double.tryParse(p) ?? 0);
  }
  return Duration(milliseconds: (seconds * 1000).round());
}

/// Apple-style TTML: a `p` for each line, with a `span` for each timed word.
List<LyricLine> parseTtml(String source) {
  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(source);
  } on XmlException {
    return const [];
  }
  final body = doc.descendantElements.where((e) => e.localName == 'body').firstOrNull;
  if (body == null) return const [];
  final out = <LyricLine>[];
  for (final p in body.descendantElements.where((e) => e.localName == 'p')) {
    final begin = p.getAttribute('begin');
    if (begin == null) continue;
    final text = StringBuffer();
    final words = <LyricWord>[];
    void add(XmlNode n) {
      if (n is XmlText || n is XmlCDATA) {
        // The breaks and indents of formatted files are one space.
        final s = (n.value ?? '').replaceAll(RegExp(r'\s+'), ' ');
        if (s != ' ' || (text.isNotEmpty && !text.toString().endsWith(' '))) text.write(s);
      } else if (n is XmlElement) {
        final role = [
          for (final a in n.attributes)
            if (a.localName == 'role') a.value,
        ].firstOrNull;
        if (role == 'x-translation' || role == 'x-roman') return;
        final (b, e) = (n.getAttribute('begin'), n.getAttribute('end'));
        final timed = b != null && e != null && n.childElements.isEmpty;
        final from = text.length;
        n.children.forEach(add);
        if (timed && text.length > from) words.add(LyricWord(ttmlTime(b), ttmlTime(e), from, text.length));
      }
    }

    p.children.forEach(add);
    final line = text.toString().trimRight();
    if (line.isNotEmpty) out.add(LyricLine(ttmlTime(begin), line, words));
  }
  return out..sort((a, b) => a.at!.compareTo(b.at!));
}

/// Timed lyrics made for a recording about this long, else any plain ones.
List<LyricLine> pickLyrics(List<Map<String, dynamic>> found, Duration? length) {
  double off(Map<String, dynamic> f) =>
      length == null ? 0 : ((f['duration'] as num? ?? 0) - length.inSeconds).abs().toDouble();
  final near = [...found]..sort((a, b) => off(a).compareTo(off(b)));
  for (final f in near) {
    final synced = f['syncedLyrics'];
    // Another recording's timing would run ahead or behind.
    if (synced is String && synced.isNotEmpty && off(f) <= 4) {
      final lines = parseLrc(synced);
      if (lines.isNotEmpty) return lines;
    }
  }
  for (final f in near) {
    final plain = f['plainLyrics'];
    if (plain is String && plain.trim().isNotEmpty) {
      return [for (final l in const LineSplitter().convert(plain)) LyricLine(null, l.trim())];
    }
  }
  return const [];
}

final _stamp = RegExp(r'\[(\d+):(\d\d)(?:[.:](\d{1,3}))?\]');

List<LyricLine> parseLrc(String lrc) {
  final out = <LyricLine>[];
  for (final line in const LineSplitter().convert(lrc)) {
    final stamps = _stamp.allMatches(line).toList();
    if (stamps.isEmpty) continue;
    final text = line.substring(stamps.last.end).trim();
    for (final m in stamps) {
      final ms = int.parse((m[3] ?? '0').padRight(3, '0'));
      out.add(LyricLine(Duration(minutes: int.parse(m[1]!), seconds: int.parse(m[2]!), milliseconds: ms), text));
    }
  }
  return out..sort((a, b) => a.at!.compareTo(b.at!));
}

/// The line being sung at [p], or -1 before the first.
int lineAt(List<LyricLine> lines, Duration p) {
  var i = -1;
  while (i + 1 < lines.length && lines[i + 1].at != null && lines[i + 1].at! <= p) {
    i++;
  }
  return i;
}
