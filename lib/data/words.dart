import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:intl/intl.dart';

/// The languages of ytm-rs's translations, by what each calls itself.
const languages = {
  'en-US': 'English',
  'ar': 'العربية',
  'de-DE': 'Deutsch',
  'es-ES': 'Español',
  'fr-FR': 'Français',
  'he-IL': 'עברית',
  'hi-IN': 'हिन्दी',
  'id-ID': 'Bahasa Indonesia',
  'it-IT': 'Italiano',
  'ja-JP': '日本語',
  'ko-KR': '한국어',
  'nl-NL': 'Nederlands',
  'pl-PL': 'Polski',
  'pt-BR': 'Português (Brasil)',
  'pt-PT': 'Português (Portugal)',
  'ru-RU': 'Русский',
  'th-TH': 'ไทย',
  'tr-TR': 'Türkçe',
  'uk-UA': 'Українська',
  'vi-VN': 'Tiếng Việt',
  'zh-CN': '简体中文',
  'zh-TW': '繁體中文',
};

/// The one of [languages] for the phone's own.
String closestLanguage(Locale l) =>
    languages.keys.where((k) => k == '${l.languageCode}-${l.countryCode}').firstOrNull ??
    // Hong Kong and Macau write as Taiwan does.
    (l.languageCode == 'zh' && (l.scriptCode == 'Hant' || const {'HK', 'MO'}.contains(l.countryCode))
        ? 'zh-TW'
        : languages.keys.where((k) => k.split('-').first == l.languageCode).firstOrNull ?? 'en-US');

Map<String, dynamic> _english = const {};
Map<String, dynamic> _words = const {};
String _language = 'en-US';

/// The language the texts are in now.
String get language => _language;
Locale get appLocale {
  final p = _language.split('-');
  return Locale(p[0], p.elementAtOrNull(1));
}

Future<void> useLanguage(String code) async {
  Future<Map<String, dynamic>> read(String c) async =>
      jsonDecode(await rootBundle.loadString('assets/words/$c.json')) as Map<String, dynamic>;
  if (_english.isEmpty) _english = await read('en-US');
  _words = code == 'en-US' ? _english : await read(code);
  _language = code;
}

/// The text called [key] in the listener's language, or in English where it has none.
/// The texts are made from ytm-rs's by tool/from_ytm_rs.py.
String tr(String key, [Map<String, Object> args = const {}]) {
  Object? v = _words[key] ?? _english[key];
  assert(v != null || _english.isEmpty, 'no text called $key');
  while (v is Map) {
    final by = args[v[r'$']];
    final n = by is num ? by : null;
    v =
        v['$by'] ??
        (n == null
            ? v['other']
            : Intl.pluralLogic<Object?>(
                n,
                locale: _language.replaceAll('-', '_'),
                zero: v['zero'],
                one: v['one'],
                two: v['two'],
                few: v['few'],
                many: v['many'],
                other: v['other'],
              ));
  }
  var s = v as String? ?? key;
  for (final MapEntry(:key, :value) in args.entries) {
    s = s.replaceAll('{$key}', '$value');
  }
  return s;
}
