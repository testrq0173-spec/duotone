import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'preset.dart';

enum Accent {
  /// The theme's own: for some, the cover's color.
  theme(0xFFFF3048),
  red(0xFFFF3048),
  marigold(0xFFF5A83C),
  coral(0xFFFF7A66),
  leaf(0xFF7FCB7A),
  sky(0xFF6FB8F0),
  orchid(0xFFD58BE8);

  const Accent(this.color);
  final int color;
}

enum Look { dark, light, system }

/// How much the songs' levels are brought together.
enum Leveling { normal, quiet, off }

class Settings extends ChangeNotifier {
  Settings(this._prefs, {String region = 'IN'}) : _phoneRegion = region;
  final SharedPreferences _prefs;
  final String _phoneRegion;

  Future<void> _set(String key, Object value) async {
    switch (value) {
      case final bool v:
        await _prefs.setBool(key, v);
      case final double v:
        await _prefs.setDouble(key, v);
      case final String v:
        await _prefs.setString(key, v);
    }
    notifyListeners();
  }

  T _pick<T extends Enum>(List<T> all, String key) => all.asNameMap()[_prefs.getString(key)] ?? all.first;

  bool _on(String key, {bool or = false}) => _prefs.getBool(key) ?? or;
  double _num(String key, double or) => _prefs.getDouble(key) ?? or;
  String _text(String key) => _prefs.getString(key) ?? '';

  // Themes and appearance.
  String get theme => _prefs.getString('theme') ?? 'ytm-rs';
  set theme(String v) => _set('theme', v);
  Preset get preset => themeById(theme);
  Accent get accent => _pick(Accent.values, 'accent');
  set accent(Accent v) => _set('accent', v.name);

  /// Accent-colored controls are again as the theme has them.
  void themeControls() {
    _prefs.remove('accentControls');
    notifyListeners();
  }

  bool get accentControls => _prefs.getBool('accentControls') ?? preset.accentControls;
  set accentControls(bool v) => _set('accentControls', v);
  Look get look => _pick(Look.values, 'look');
  set look(Look v) => _set('look', v.name);

  /// The cover moves slowly behind the app, in themes where it does.
  bool get animatedBackground => _on('coverBackground', or: true);
  set animatedBackground(bool v) => _set('coverBackground', v);

  /// One color instead of the cover. "Black" was a look of its own before.
  bool get flatBackground => _on('flatBackground', or: _prefs.getString('look') == 'black');
  set flatBackground(bool v) => _set('flatBackground', v);
  double get backgroundSpeed => _num('backgroundSpeed', 1);
  set backgroundSpeed(double v) => _set('backgroundSpeed', v);
  double get backgroundLight => _num('backgroundLight', 1);
  set backgroundLight(double v) => _set('backgroundLight', v);

  /// One of `languages`, or empty for the phone's.
  String get language => _text('language');
  set language(String v) => _set('language', v);
  String get region => _prefs.getString('region') ?? _phoneRegion;
  set region(String v) => _set('region', v);

  // Content.
  bool get hideExplicit => _on('hideExplicit');
  set hideExplicit(bool v) => _set('hideExplicit', v);
  bool get restricted => _on('restricted');
  set restricted(bool v) => _set('restricted', v);
  bool get podcasts => _on('podcasts', or: true);
  set podcasts(bool v) => _set('podcasts', v);
  bool get saveData => _on('saveData');
  set saveData(bool v) => _set('saveData', v);

  // Playback and sound.
  bool get autoplay => _on('autoplay', or: true);
  set autoplay(bool v) => _set('autoplay', v);
  bool get resumeOnOpen => _on('resumeOnOpen');
  set resumeOnOpen(bool v) => _set('resumeOnOpen', v);
  bool get gapless => _on('gapless', or: true);
  set gapless(bool v) => _set('gapless', v);
  bool get crossfade => _on('crossfade');
  set crossfade(bool v) => _set('crossfade', v);
  double get crossfadeSeconds => _num('crossfadeSeconds', 6);
  set crossfadeSeconds(double v) => _set('crossfadeSeconds', v);

  /// Eased in and out, rather than at a steady rate.
  bool get crossfadeSmooth => _on('crossfadeSmooth', or: true);
  set crossfadeSmooth(bool v) => _set('crossfadeSmooth', v);
  bool get crossfadeSkips => _on('crossfadeSkips');
  set crossfadeSkips(bool v) => _set('crossfadeSkips', v);
  bool get skipSilence => _on('skipSilence');
  set skipSilence(bool v) => _set('skipSilence', v);
  bool get keepScreenOn => _on('keepScreenOn');
  set keepScreenOn(bool v) => _set('keepScreenOn', v);
  Leveling get leveling => _pick(Leveling.values, 'leveling');
  set leveling(Leveling v) => _set('leveling', v.name);

  // Music videos.
  bool get videos => _on('videos', or: true);
  set videos(bool v) => _set('videos', v);

  /// Lines of picture: 360, 480, 720 or 1080.
  int get videoQuality => _num('videoQuality', 720).round();
  set videoQuality(int v) => _set('videoQuality', v.toDouble());
  bool get hideVideos => _on('hideVideos');
  set hideVideos(bool v) => _set('hideVideos', v);
  bool get sponsorBlock => _on('sponsorBlock', or: true);
  set sponsorBlock(bool v) => _set('sponsorBlock', v);

  // Lyrics.
  bool get romanize => _on('romanize');
  set romanize(bool v) => _set('romanize', v);
  bool get translate => _on('translate');
  set translate(bool v) => _set('translate', v);

  /// A language code such as "en", or empty for the app's.
  String get translateInto => _text('translateInto');
  set translateInto(String v) => _set('translateInto', v);
  double get lyricsSize => _num('lyricsSize', 1);
  set lyricsSize(double v) => _set('lyricsSize', v);

  /// 300 to 800, or 0 for the theme's.
  int get lyricsWeight => _num('lyricsWeight', 0).round();
  set lyricsWeight(int v) => _set('lyricsWeight', v.toDouble());
  double get translationSize => _num('translationSize', 1);
  set translationSize(double v) => _set('translationSize', v);

  /// Seconds the lyrics are later (+) or earlier.
  double get lyricsOffset => _num('lyricsOffset', 0);
  set lyricsOffset(double v) => _set('lyricsOffset', v);
  bool lyricsFrom(String source) => _on('lyrics$source', or: true);
  void setLyricsFrom(String source, bool v) => _set('lyrics$source', v);

  // Control between devices.
  bool get autoUpdate => _on('autoUpdate', or: true);
  set autoUpdate(bool v) => _set('autoUpdate', v);
  bool get connect => _on('connect', or: true);
  set connect(bool v) => _set('connect', v);

  // Listen together.
  String get jamName => _text('jamName');
  set jamName(String v) => _set('jamName', v);
  String get jamServer => _text('jamServer');
  set jamServer(String v) => _set('jamServer', v);

  double get speed => _prefs.getDouble('speed') ?? 1;
  set speed(double v) => _set('speed', v);

  /// Semitones up or down.
  double get transpose => _prefs.getDouble('transpose') ?? 0;
  set transpose(double v) => _set('transpose', v);

  bool get equalizer => _prefs.getBool('equalizer') ?? false;
  set equalizer(bool v) => _set('equalizer', v);

  /// dB for each of the phone's bands, from the lowest.
  List<double> get gains => [
    for (final g in jsonDecode(_prefs.getString('gains') ?? '[]') as List) (g as num).toDouble(),
  ];
  set gains(List<double> v) => _set('gains', jsonEncode(v));
}

/// dB at the frequencies [presetHz]; a phone's own bands take what's between them.
const presetHz = [60.0, 230.0, 910.0, 3600.0, 14000.0];
const presets = {
  'Flat': [0.0, 0.0, 0.0, 0.0, 0.0],
  'Bass boost': [6.0, 4.0, 0.0, 0.0, 0.0],
  'Vocal': [-2.0, 0.0, 4.0, 3.0, 0.0],
  'Treble boost': [0.0, 0.0, 0.0, 4.0, 6.0],
  'Rock': [4.0, 2.0, -1.0, 2.0, 4.0],
  'Pop': [-1.0, 2.0, 4.0, 2.0, -1.0],
};

double presetAt(List<double> preset, double hz) {
  if (hz <= presetHz.first) return preset.first;
  for (var i = 1; i < presetHz.length; i++) {
    if (hz <= presetHz[i]) {
      final t = (hz - presetHz[i - 1]) / (presetHz[i] - presetHz[i - 1]);
      return preset[i - 1] + (preset[i] - preset[i - 1]) * t;
    }
  }
  return preset.last;
}
