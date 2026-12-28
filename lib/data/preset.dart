import 'dart:convert';

import 'package:flutter/animation.dart' show Cubic;
import 'package:flutter/services.dart';

/// What moves behind the app.
enum Behind { kawarp, coverStatic, accentGradient, solid, coverFullbleed }

enum ChipLook { pill, outline, accent, tonal, ghost }

enum NavLook { pill, accent, bar, text, inverse }

enum PlayLook { disc, bare, ghost, accent }

enum BarAt { top, bottom, aboveTransport }

enum Sung { sweep, word, line }

/// What stands where nobody sings.
enum Break { note, dots, ring, glyph, hidden }

/// A soft ellipse of color, placed in fractions of the view.
typedef Light = ({String color, double alpha, double x, double y, double rx, double ry});

/// A filled (or drawn) icon of a theme's own, as SVG path data.
typedef Drawing = ({String path, Offset origin, Size view, double stroke, bool flip});

/// One of ytm-rs's themes (`assets/themes/presets`). What a file leaves out is as in
/// ytm-rs's `preset.rs`, whose defaults these are: stock YouTube Music's look.
class Preset {
  Preset(Map<String, dynamic> j)
    : id = j['id'] as String,
      name = j['name'] as String,
      creators = ((j['creators'] as List?) ?? const []).cast<String>(),
      source = j['source'] as String? ?? '',
      _accent = j['accent'] as String? ?? '#ff0033',
      _bg = _map(j['background']),
      _app = _map(j['app']),
      _lyrics = _map(j['lyrics']),
      _cover = _map(j['cover']),
      _np = _map(j['now_playing']),
      _bar = _map(j['chrome']);

  static Map<String, dynamic> _map(Object? v) => v is Map<String, dynamic> ? v : const {};

  final String id;
  final String name;
  final List<String> creators;
  final String source;
  final String _accent;
  final Map<String, dynamic> _bg, _app, _lyrics, _cover, _np, _bar;

  static double _d(Map<String, dynamic> m, String k, double other) => (m[k] as num? ?? other).toDouble();
  static double? _n(Map<String, dynamic> m, String k) => (m[k] as num?)?.toDouble();
  static List<double>? _l(Map<String, dynamic> m, String k) => switch (m[k]) {
    final List<dynamic> l => [for (final v in l) (v as num).toDouble()],
    _ => null,
  };
  static Color? _c(Map<String, dynamic> m, String k) => switch (m[k]) {
    final String s when s.startsWith('#') => hexColor(s),
    _ => null,
  };
  static T _e<T extends Enum>(List<T> all, Object? v, T other) => switch (v) {
    final String s => all.asNameMap()[s.replaceAllMapped(RegExp('_([a-z])'), (m) => m[1]!.toUpperCase())] ?? other,
    _ => other,
  };
  static FontWeight _w(Object? v, FontWeight other) => switch (v) {
    'light' => FontWeight.w300,
    'regular' => FontWeight.w400,
    'medium' => FontWeight.w500,
    'semibold' => FontWeight.w600,
    'bold' => FontWeight.w800, // Inter's bold is this heavy.
    'extra_bold' => FontWeight.w800,
    _ => other,
  };

  /// "accent", "white" or "#rrggbb", as the files name colors.
  static Color paint(String name, Color accent) => switch (name) {
    'accent' || 'cover' => accent,
    _ when name.startsWith('#') => hexColor(name),
    _ => const Color(0xFFFFFFFF),
  };

  /// Its own accent; null for the cover's.
  Color? get accent => switch (_accent) {
    'cover' => null,
    // Windows' own, which a phone hasn't: the blue it comes with.
    'system' => const Color(0xFF60CDFF),
    final a => hexColor(a),
  };

  // Behind the app.

  Behind get mode => _e(Behind.values, _bg['mode'], Behind.coverStatic);

  /// Behind the pages: the same as Now playing, a still cover, a gradient, or one color.
  Behind get pages => switch (_app['page_bg']) {
    'same' => mode == Behind.coverFullbleed ? Behind.coverStatic : mode,
    'static' => Behind.coverStatic,
    'accent' => Behind.accentGradient,
    _ => Behind.solid,
  };
  Color get solid => _c(_bg, 'solid') ?? const Color(0xFF030303);
  Color? get solidLight => _c(_bg, 'solid_light');

  /// How much of the cover's light is let through, in Now playing and behind pages.
  double get playingLight => _d(_bg, 'np_dim', 0.25);
  double get pageLight => _d(_app, 'page_dim', _d(_bg, 'page_dim', 0.5));
  double get saturation => _d(_bg, 'saturation', 1.5);
  double get pageSaturation => _d(_app, 'page_saturation', saturation * 0.9);
  double get speed => _d(_bg, 'speed', 1);
  double get warp => _d(_bg, 'intensity', 1);
  double get zoom => _d(_bg, 'scale', 1.2);
  double get pageZoom => _d(_app, 'page_scale', zoom - 0.08 < 1 ? 1 : zoom - 0.08);
  double get fadeSeconds => _d(_bg, 'crossfade_secs', 1.4);
  double get autoDim => _d(_bg, 'auto_dim', 0);
  double get autoDimFrom => _d(_bg, 'auto_dim_from', 0);

  /// Darkness over Now playing's background, at its top and bottom.
  (double, double) get scrim {
    if (_l(_bg, 'scrim_gradient') case [final from, final to]) return (from, to);
    final k = _d(_bg, 'scrim', 0) / 0.3;
    return ((0.18 * k).clamp(0, 0.95), (0.42 * k).clamp(0, 0.95));
  }

  /// A second, unwarped cover under it: how much of its light shows.
  double get layer {
    final l = _map(_bg['layer']);
    return _d(l, 'opacity', 0) * _d(l, 'brightness', 1);
  }

  static List<Light> _lights(Object? v) => [
    for (final o in v as List? ?? const [])
      if (o is Map<String, dynamic>)
        (
          color: o['color'] as String? ?? 'white',
          alpha: _d(o, 'alpha', 0.1),
          x: _d(o, 'x', 0.5),
          y: _d(o, 'y', 0.5),
          rx: _d(o, 'rx', 0.5),
          ry: _d(o, 'ry', 0.5),
        ),
  ];
  late final lights = _lights(_bg['overlays']);

  /// A color from the pages' top down: how strong, how far, which.
  (double, double, Color?)? get wash => switch (_l(_app, 'page_wash')) {
    [final a, final px] => (a, px, _c(_app, 'page_wash_color')),
    _ => null,
  };

  // The app's pages.

  String get font => bundled(_app['font'] as String?);
  Color? get text => _c(_app, 'text_color');
  Color get dim => _c(_app, 'text_dim') ?? const Color(0xFFAAAAAA);
  bool get allBold => _app['all_bold'] == true;
  double get barAlpha => _d(_app, 'bar_alpha', 1);
  bool get barBorder => _app['bar_border'] == true;
  double get card => _d(_app, 'card_radius', 3);
  double get thumb => _d(_app, 'thumb_radius', 2);
  double get panel => _d(_app, 'panel_radius', 8);
  double get headingSize => _d(_app, 'heading_px', 24);
  FontWeight get headingWeight => _w(_app['heading_weight'], FontWeight.w800);
  double get headingSpacing => _d(_app, 'heading_tracking_em', -0.01);
  double get listTitle => _d(_app, 'header_title_px', 40);
  FontWeight get listTitleWeight => _w(_app['header_title_weight'], FontWeight.w800);
  bool get accentControls => _app['accent_controls'] == true || _map(_app['controls'])['accent_primary'] == true;
  double get buttonFill => _d(_map(_app['controls']), 'button_fill', 0.1);
  double get buttonEdge => _d(_map(_app['controls']), 'ghost_outline', 0);

  late final _chip = _map(_app['chip_look']);
  ChipLook get chips => _e(ChipLook.values, _app['chip'], ChipLook.pill);
  double get chip => _d(_app, 'chip_radius', 8);
  double get chipFill => _d(_chip, 'fill', switch (chips) {
    ChipLook.outline => 0,
    ChipLook.ghost => 0.1,
    _ => 0.09,
  });
  double get chipEdge => switch (chips) {
    ChipLook.outline => 0.3,
    ChipLook.ghost => 0.2,
    _ => _d(_chip, 'border', 0),
  };
  FontWeight get chipWeight => _w(_chip['weight'], FontWeight.w600);

  /// The picked chip's colors, where the theme has its own.
  (Color, Color)? chipPicked(Color accent) => _chip['selected_fill'] == null
      ? null
      : (
          paint(_chip['selected_fill'] as String, accent).withValues(alpha: _d(_chip, 'selected_alpha', 1)),
          paint(_chip['selected_text'] as String? ?? '#111111', accent),
        );
  Color? get chipText => _c(_chip, 'text_color');

  double get searchRadius => _d(_app, 'search_radius', 8);
  double get searchAlpha => _d(_app, 'search_alpha', 0.09);
  double get searchEdge => _d(_app, 'search_border', 0);
  double get searchHeight => _d(_map(_app['search_look']), 'height', 42);
  Color? get searchColor => _c(_map(_app['search_look']), 'color');
  bool get searchAccent => _map(_app['search_look'])['accent_icon'] == true;
  bool get logoAccent => _map(_app['top_bar'])['logo_color'] == 'accent';

  late final _nav = _map(_app['nav_item']);
  NavLook get nav => _e(NavLook.values, _app['nav'], NavLook.pill);
  double get navRadius => _d(_nav, 'radius', 10);
  double get navPicked => _d(_nav, 'selected', 0.1);
  Color? get navColor => _c(_nav, 'selected_fill');

  /// The pages open under a small icon with its name below, rather than beside.
  bool get navLabelsBelow => _nav['rail_labels'] == true;

  late final _row = _map(_app['row_look']);
  double get rowHeight => _d(_row, 'height', 56);
  double get rowThumb => _d(_row, 'thumb_px', 40);
  double get rowThumbRadius => _d(_row, 'thumb_radius', thumb);
  double get rowRadius => _d(_row, 'radius', 8);
  double get rowPad => _d(_row, 'pad', 10);
  double get rowPlaying => _d(_row, 'current', 0.07);
  bool get rowPlayingAccent => _row['current_color'] == 'accent';
  double get rowBar => _d(_row, 'current_bar', 0);
  double get rowLine => _d(_row, 'separator', 0);
  double get rowByline => _d(_row, 'byline_alpha', 1);
  bool get dotsAcross => _row['menu_dots_across'] == true;

  late final _menu = _map(_app['menu_look']);
  Color get menu => _c(_app, 'menu_color') ?? const Color(0xFF26222A);

  /// Settings, which nothing shows through: the menus' color, or the page's a shade lighter.
  Color get sheet =>
      _c(_app, 'menu_color') ??
      (_bg['solid'] == null || id == 'ytm-rs' || id == 'classic'
          ? const Color(0xFF1C1C1C)
          : Color.lerp(solid, const Color(0xFFFFFFFF), 0.06)!);
  double get menuRadius => _d(_app, 'menu_radius', panel);
  double get menuEdge => _d(_app, 'menu_border', 0);
  double get menuRow => _d(_menu, 'row_px', 36);
  bool get menuIconRight => _menu['icon_right'] == true;

  late final _toast = _map(_app['toast_look']);
  Color? get toast => _d(_toast, 'alpha', 1) < 0.5 ? null : _c(_toast, 'color');
  Color? get toastText => _c(_toast, 'text_color');
  double get toastRadius => _d(_toast, 'radius', 12);

  /// Switches: how large, their knob, and whether they're outlined.
  (double, double, double, bool) get toggle {
    final t = _map(_app['toggle_look']);
    final size = _l(t, 'size') ?? const [44.0, 26.0];
    return (size[0], size[1], _d(t, 'knob', 20), t['outline'] == true);
  }

  late final drawings = {
    for (final MapEntry(:key, :value) in _map(_app['icons']).entries)
      if (value is Map<String, dynamic>)
        key: (
          path: value['d'] as String,
          origin: Offset(_l(value, 'origin')?[0] ?? 0, _l(value, 'origin')?[1] ?? 0),
          view: Size(_l(value, 'view')?[0] ?? 24, _l(value, 'view')?[1] ?? 24),
          stroke: _d(value, 'stroke', 0),
          flip: value['flip'] == true,
        ),
  };

  // The player bar (`chrome`).

  bool get floats => _bar['player_bar'] == 'floating';
  double get barRadius => _d(_bar, 'bar_radius', 18).clamp(0, 34);
  double get barMargin => (_l(_bar, 'bar_margin')?.first ?? 14).clamp(8, 16);
  Color? get barColor => _c(_bar, 'bar_color');
  double get barEdge => _d(_bar, 'bar_border_alpha', barBorder ? 0.1 : 0);
  double get barCover => _d(_bar, 'bar_cover_alpha', 0);
  double get barThumb => _d(_bar, 'thumb_px', 48).clamp(32, 56);
  double get barThumbRadius => _bar['thumb_disc_secs'] != null ? 999 : _d(_bar, 'thumb_radius', thumb);
  double get barTitle => _d(_bar, 'bar_title_px', 15);
  FontWeight get barTitleWeight => _w(_bar['bar_title_weight'], FontWeight.w600);
  double get barByline => _d(_bar, 'bar_byline_px', 13.5);
  double get barBylineAlpha => _d(_bar, 'bar_byline_alpha', 1);
  double get iconAlpha => _d(_bar, 'icon_alpha', 1);
  double get iconScale => _d(_bar, 'icon_scale', 1);
  PlayLook get play => _e(PlayLook.values, _bar['play_button'], PlayLook.disc);
  double get playScale => _d(_bar, 'play_scale', 1);
  BarAt get progressAt => _e(BarAt.values, _bar['progress_at'], BarAt.top);
  double get progressHeight => _d(_bar, 'progress_px', 3);
  double get progressRadius => _d(_bar, 'progress_radius', 0);
  double get progressTrack => _d(_bar, 'progress_track', 0.12);
  double get progressInset => _d(_bar, 'progress_inset', 0).clamp(0, 16);
  bool get progressThumb => _bar['progress_thumb'] != false;
  double get progressThumbSize => _d(_bar, 'progress_thumb_px', 7);
  FontWeight get timeWeight => _w(_bar['time_weight'], FontWeight.w400);
  double get timeAlpha => _d(_bar, 'time_alpha', 1);

  /// The colors of what's played of the song, along it.
  List<Color> progress(Color accent) => switch (_bar['progress_gradient']) {
    final List<dynamic> l when l.isNotEmpty => [for (final c in l) paint(c as String, accent)],
    _ => [
      paint(_bar['progress_color'] as String? ?? 'accent', accent).withValues(alpha: _d(_bar, 'progress_alpha', 1)),
    ],
  };

  // Now playing.

  bool get titleLeft => _np['title_align'] == 'left';
  bool get showTitle => _np['show_title'] != false;
  double get title => _d(_np, 'title_px', 24);
  FontWeight get titleWeight => _w(_np['title_weight'], FontWeight.w800);
  double get titleAlpha => _d(_np, 'title_alpha', 1);
  double get artist => _d(_np, 'artist_px', 16);
  FontWeight get artistWeight => _w(_np['artist_weight'], FontWeight.w400);
  double get artistAlpha => _d(_np, 'artist_alpha', 1);
  bool get showVideoSwitch => _np['show_video_switch'] != false;
  late final _switch = _map(_np['switch']);
  double get switchBack => _d(_switch, 'back', 0.1);
  double get switchPicked => _d(_switch, 'selected', 0.2);
  double get switchRadius => _d(_switch, 'radius', 19);
  double get switchEdge => _d(_switch, 'stroke', 0);

  /// A turning record instead of a square, and how long it takes to turn.
  bool get record => _cover['shape'] == 'record';
  double get recordSeconds => _d(_cover, 'spin_secs', 60);
  bool get recordAlways => _cover['spin_when_paused'] == true;
  double get coverLight => _d(_cover, 'brightness', 1);

  /// The corners of a cover [side] wide.
  double coverRadius(double side) => switch (_n(_cover, 'radius_pct')) {
    final double p => side * p,
    _ => _d(_cover, 'radius', 3),
  };
  double get coverShadow => _d(_cover, 'shadow', 0);
  double get coverShadowBlur => _d(_cover, 'shadow_blur', 60);
  double get coverShadowDown => _d(_cover, 'shadow_offset', 0);
  (double, double) get coverEdge {
    final l = _l(_cover, 'outline') ?? const [0.0, 0.0];
    return (l[0], l[1]);
  }

  // Lyrics.

  String get lyricFont => bundled(_lyrics['font'] as String? ?? 'inter');
  FontWeight get lyricWeight => _w(_lyrics['weight'], FontWeight.w800);
  double get lyricHeight => _d(_lyrics, 'line_height', 1.333);
  double get lyricSpacing => _d(_lyrics, 'letter_spacing_em', 0);

  /// Their size against the app's own design, whose 16 points a rem only two themes have.
  double get lyricSize {
    final sizes = _lyrics['font_rem'];
    final rem = sizes is List && sizes.isNotEmpty ? ((sizes.first as List)[1] as num).toDouble() : 3.0;
    return (rem / 3).clamp(0.85, 1.3);
  }

  double get lyricGap => (_d(_lyrics, 'line_padding_rem', 2) / 2).clamp(0.4, 1.4);
  double get lyricAnchor => _d(_lyrics, 'anchor', 0.37);
  Sung get lyricFill => _e(Sung.values, _lyrics['fill'], Sung.sweep);

  /// How visible words not yet sung are.
  double get lyricDim => _d(_lyrics, 'dim_alpha', 0.3).clamp(0.12, 1);
  double get pastDim => _d(_lyrics, 'past_dim_alpha', lyricDim);

  static (double, double) _far(Object? steps, int away) {
    if (steps is! List || steps.isEmpty) return (1, 0);
    final s = steps[(away - 1).clamp(0, steps.length - 1)] as List;
    return ((s[0] as num).toDouble(), (s[1] as num).toDouble());
  }

  /// A line's opacity and blur [away] lines from the one being sung; sung ones are before it.
  (double, double) lineAway(int away, {required bool byWord}) => away < 0
      ? _far((byWord ? null : _lyrics['past_line_synced']) ?? _lyrics['past'], -away)
      : _far((byWord ? null : _lyrics['upcoming_line_synced']) ?? _lyrics['upcoming'], away);

  Color lyricColor(Color accent, Color text) {
    final own = _lyrics['agent_colors'];
    if (own is List && own.isNotEmpty) return paint(own.first as String, accent);
    final c = _lyrics['sung_color'] as String?;
    return c == null || c == 'white' ? text : paint(c, accent);
  }

  double get lyricGlow => _d(_lyrics, 'glow_alpha', 0.5);
  double get lyricGlowSize => _d(_lyrics, 'glow_rem', 0.8);
  late final glowColors = [for (final c in _lyrics['active_glow_colors'] as List? ?? const []) hexColor(c as String)];

  /// Colors at the edge of the light, as it goes over the words.
  late final sweepBand = [for (final c in _lyrics['sweep_band'] as List? ?? const []) hexColor(c as String)];

  /// An outline around sung words: how wide, and its color.
  (double, Color)? get lyricEdge {
    final w = _d(_lyrics, 'stroke_em', 0);
    return w == 0 ? null : (w, _c(_lyrics, 'stroke_color') ?? const Color(0xFFFFFFFF));
  }

  double get restScale => _d(_lyrics, 'rest_scale', 0.95);
  double get activeScale => _d(_lyrics, 'active_scale', 1);
  double get scaleSeconds => _d(_lyrics, 'scale_secs', 0.166);
  double get lineSeconds => _d(_map(_lyrics['opacity_transition']), 'secs', 0.2);

  /// How far words lift as they're sung, em, and swell.
  double get wordLift => _d(_map(_lyrics['word_bounce']), 'lift', 0);
  double get wordSwell => _d(_map(_lyrics['word_bounce']), 'scale', 1);

  double get scrollSeconds => _d(_lyrics, 'scroll_secs', 0.75);
  Cubic get scrollCurve {
    final l = _l(_lyrics, 'scroll_ease') ?? const [0.86, 0.0, 0.2, 1.0];
    return Cubic(l[0], l[1], l[2], l[3]);
  }

  Break get pause => _e(Break.values, _lyrics['instrumental'], Break.note);

  /// A short bar beside the line being sung, in these colors down it.
  late final marker = _lyrics['marker_px'] == null
      ? const <Color>[]
      : [
          for (final c in _lyrics['marker_colors'] as List? ?? const ['white'])
            paint(c as String, const Color(0xFFFFFFFF)),
        ];
}

/// The closest font there is: Apple's and Spotify's can't be passed on.
String bundled(String? name) => switch (name?.toLowerCase().replaceAll(' ', '')) {
  'dmsans' => 'DM Sans',
  'googlesansflex' || 'googlesans' => 'Google Sans Flex',
  'figtree' || 'spotifymixuititle' || 'spotifymix' => 'Figtree',
  'switzer' || 'instrumentsans' => 'Instrument Sans',
  _ => 'Inter',
};

Color hexColor(String s) => Color(0xFF000000 | int.parse(s.replaceFirst('#', '').substring(0, 6), radix: 16));

List<Preset> _all = const [];
List<Preset> get themes => _all;
final _plain = Preset(const {
  'id': 'ytm-rs',
  'name': 'Duotone',
  'accent': 'cover',
  'background': {'mode': 'kawarp', 'np_dim': 0.85},
});

Future<void> loadThemes() async {
  if (_all.isNotEmpty) return;
  final list = jsonDecode(await rootBundle.loadString('assets/themes.json')) as List;
  _all = [for (final j in list) Preset(j as Map<String, dynamic>)];
}

Preset themeById(String id) =>
    _all.where((p) => p.id == id).firstOrNull ?? _all.where((p) => p.id == 'ytm-rs').firstOrNull ?? _plain;
