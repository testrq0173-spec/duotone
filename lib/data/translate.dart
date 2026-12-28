import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;

/// Lyrics in another language and in Latin letters, the way ytm-rs gets them
/// (`translate.rs`): from Unison, and from Google Translate where Unison can't.
class Translator {
  Translator({http.Client? client}) : _http = client ?? http.Client();
  final http.Client _http;
  final _cache = <String, Future<LineWords>>{};

  /// For [lines] of the song [id]: each one in [to] and in Latin letters, or null where
  /// it's that already.
  Future<LineWords> of(String id, List<String> lines, String to) {
    final key = '$id $to';
    if (_cache.length > 40) _cache.clear();
    return _cache[key] ??= _find(lines, to).onError<Object>((e, s) {
      unawaited(_cache.remove(key)); // Asked again next time.
      Error.throwWithStackTrace(e, s);
    });
  }

  Future<LineWords> _find(List<String> lines, String to) async {
    bool any(List<String?> l) => l.any((x) => x != null);
    var found = const LineWords([], []);
    try {
      found = await _unison(lines, to).timeout(const Duration(seconds: 8));
    } catch (_) {
      // Google may still answer.
    }
    var (translated, latin) = (found.translated, found.latin);
    final reading = !any(latin) && lines.any(needsLatin);
    if (any(translated) && !reading) return found;
    // Google also tells which language they're in, which the reading needs.
    final (t, from) = await _google(lines, to);
    if (!any(translated)) translated = _unlike(lines, t);
    if (reading) {
      try {
        latin = _unlike(lines, await _googleLatin(lines, from));
      } catch (e) {
        // The translation is there all the same.
        debugPrint('reading: $e');
      }
    }
    return LineWords(translated, latin);
  }

  Future<LineWords> _unison(List<String> lines, String to) async {
    final r = await _http.post(
      Uri.https('unison.betterlyrics.org', '/translate'),
      headers: {'Content-Type': 'application/json', 'User-Agent': 'Duotone/1.0'},
      body: jsonEncode({'lines': lines, 'to': to}),
    );
    if (r.statusCode != 200) throw http.ClientException('unison ${r.statusCode}');
    final body = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    final out = ((body['data'] is Map ? body['data']['lines'] : null) ?? body['lines']) as List;
    if (out.length != lines.length) throw const FormatException('another number of lines');
    String? at(int i, String key) => (out[i] as Map?)?[key] as String?;
    return LineWords(
      _unlike(lines, [for (var i = 0; i < lines.length; i++) at(i, 'translation')]),
      _unlike(lines, [for (var i = 0; i < lines.length; i++) at(i, 'romanization')]),
    );
  }

  Future<List<dynamic>> _ask(Map<String, Object> query, String text) async {
    for (final (host, path, client) in const [
      ('translate.googleapis.com', '/translate_a/single', 'gtx'),
      ('clients5.google.com', '/translate_a/single', 'dict-chrome-ex'),
    ]) {
      final r = await _http
          .post(Uri.https(host, path, {'client': client, ...query}), body: {'q': text})
          .timeout(const Duration(seconds: 8));
      if (r.statusCode == 200) return jsonDecode(utf8.decode(r.bodyBytes)) as List;
    }
    throw http.ClientException('translate');
  }

  /// In parts, as one request takes only so much. A line of its own keeps its place by
  /// the ";" between.
  Future<(List<String?>, String)> _google(List<String> lines, String to) async {
    var from = 'auto';
    final parts = await Future.wait([
      for (final part in _parts(lines))
        _ask({'sl': 'auto', 'tl': to, 'dt': 't'}, part.join('\n\n;\n\n')).then((v) {
          if (v.elementAtOrNull(2) case final String l) from = l;
          final all = [for (final s in v.first as List) (s as List).first as String? ?? ''].join();
          final split = all.split(RegExp(r'\s*\n\s*[;；]\s*\n\s*'));
          return split.length == part.length
              ? [for (final s in split) s.trim()]
              : List<String?>.filled(part.length, null);
        }),
    ]);
    return (parts.expand((p) => p).toList(), from);
  }

  Future<List<String?>> _googleLatin(List<String> lines, String from) async {
    final parts = await Future.wait([
      for (final part in _parts(lines))
        _ask({
          'sl': from,
          'tl': '$from-Latn',
          'dt': ['t', 'rm'],
        }, part.join(' 0000 ')).then((v) {
          final all = [
            for (final s in v.first as List)
              if (s is List) (s.elementAtOrNull(3) ?? s.elementAtOrNull(2) ?? '') as String,
          ].join();
          final split = all.split(RegExp(r'\s*0000\s*'));
          return split.length == part.length
              ? [for (final s in split) s.trim()]
              : List<String?>.filled(part.length, null);
        }),
    ]);
    return parts.expand((p) => p).toList();
  }

  static List<List<String>> _parts(List<String> lines) {
    final out = <List<String>>[[]];
    var size = 0;
    for (final l in lines) {
      if (size + l.length > 1500 && out.last.isNotEmpty) {
        out.add([]);
        size = 0;
      }
      out.last.add(l);
      size += l.length + 5;
    }
    return out;
  }

  static List<String?> _unlike(List<String> lines, List<String?> other) {
    String flat(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');
    return [
      for (final (i, l) in lines.indexed)
        switch (other.elementAtOrNull(i)?.trim()) {
          final String o when o.isNotEmpty && flat(o) != flat(l) => o,
          _ => null,
        },
    ];
  }
}

/// What goes under each line of the lyrics.
class LineWords {
  const LineWords(this.translated, this.latin);
  final List<String?> translated;
  final List<String?> latin;
}

/// Written in letters other than Latin ones.
bool needsLatin(String s) => RegExp(
  r'[\p{Script=Devanagari}\p{Script=Gurmukhi}\p{Script=Bengali}\p{Script=Tamil}\p{Script=Telugu}\p{Script=Gujarati}'
  r'\p{Script=Kannada}\p{Script=Malayalam}\p{Script=Arabic}\p{Script=Hebrew}\p{Script=Cyrillic}\p{Script=Greek}'
  r'\p{Script=Thai}\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]',
  unicode: true,
).hasMatch(s);
