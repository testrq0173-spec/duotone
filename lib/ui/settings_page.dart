import 'dart:io';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/load_log.dart';
import '../data/lyrics.dart';
import '../data/music_api.dart';
import '../data/preset.dart';
import '../data/settings.dart';
import '../data/update.dart';
import '../data/words.dart';
import 'app.dart';
import 'common.dart';
import 'look.dart';
import 'transfer_page.dart';
import 'update_dialog.dart';

const _regions = {
  'IN': 'India', 'US': 'United States', 'GB': 'United Kingdom', 'DE': 'Deutschland', 'CA': 'Canada', //
  'AU': 'Australia', 'AE': 'United Arab Emirates', 'SA': 'Saudi Arabia', 'EG': 'Egypt', 'IL': 'Israel',
  'PK': 'Pakistan', 'BD': 'Bangladesh', 'NP': 'Nepal', 'LK': 'Sri Lanka', 'FR': 'France', 'ES': 'España',
  'MX': 'México', 'AR': 'Argentina', 'IT': 'Italia', 'NL': 'Nederland', 'PL': 'Polska', 'PT': 'Portugal',
  'BR': 'Brasil', 'TR': 'Türkiye', 'UA': 'Україна', 'RU': 'Россия', 'JP': '日本', 'KR': '대한민국', 'TW': '台灣',
  'HK': '香港', 'ID': 'Indonesia', 'TH': 'ไทย', 'VN': 'Việt Nam', 'MY': 'Malaysia', 'SG': 'Singapore',
  'PH': 'Philippines', 'ZA': 'South Africa', 'NG': 'Nigeria', 'SE': 'Sverige', 'CH': 'Schweiz', //
};

/// One line of Settings: what it's called, what it does, and its control.
class SettingRow {
  const SettingRow(this.title, {this.about = '', this.control, this.onTap, this.under, this.leading});
  final String title;
  final String about;
  final Widget? control;
  final VoidCallback? onTap;

  /// Wider things, such as a text field, below the line.
  final Widget? under;
  final Widget? leading;
}

/// Rows on one card, under a heading where the page has several.
class SettingGroup {
  const SettingGroup(this.rows, {this.title, this.note, this.after});
  final String? title;
  final String? note;
  final List<SettingRow> rows;

  /// Something of its own after the card.
  final Widget? after;
}

class _Category {
  const _Category(this.icon, this.title, this.groups);
  final IconData icon;
  final String title;
  final List<SettingGroup> Function(BuildContext) groups;
}

List<(String, List<_Category>)> _categories() => [
  (
    tr('settings-group-listening'),
    [
      _Category(Lucide.play, tr('settings-playback'), _playback),
      _Category(Icons.volume_up_outlined, tr('settings-sound'), _sound),
      _Category(Icons.tune_rounded, tr('settings-equalizer'), _equalizer),
      _Category(Lucide.micVocal, tr('settings-lyrics'), _lyrics),
      _Category(Icons.movie_outlined, tr('settings-music-videos'), _videos),
      _Category(Icons.explicit_outlined, tr('settings-content'), _content),
    ],
  ),
  (
    tr('settings-group-look'),
    [
      _Category(Icons.palette_outlined, tr('settings-themes'), _themes),
      _Category(Icons.brush_outlined, tr('settings-appearance'), _appearance),
    ],
  ),
  (tr('settings-group-accounts'), [_Category(Lucide.link, tr('settings-connections'), _connections)]),
  (
    tr('settings-group-app'),
    [
      _Category(Icons.language_rounded, tr('settings-general'), _general),
      _Category(Lucide.download, tr('settings-downloads'), _downloads),
      _Category(Icons.info_outline_rounded, tr('settings-about'), _about),
    ],
  ),
];

/// ytm-rs's Settings in a narrow window: a sheet of its own color with the categories in
/// groups and a search over all of them, each category opening a page of its rows.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final s = Services.of(context);
    return SettingsSheet(
      title: tr('settings-title'),
      child: ListenableBuilder(
        listenable: Listenable.merge([s.settings, s.scrobbler]),
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 28),
          children: [
            TextField(
              style: const TextStyle(fontSize: 14),
              decoration: fieldLook(context, tr('settings-search-box'), icon: Lucide.search),
              onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
            ),
            if (_query.isEmpty)
              for (final (name, all) in _categories()) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 20, 12, 6),
                  child: Text(
                    name,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: g.faint),
                  ),
                ),
                for (final c in all) _line(c),
              ]
            else
              ..._found(context),
          ],
        ),
      ),
    );
  }

  Widget _line(_Category c) {
    final g = Glass.of(context);
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => _CategoryPage(c))),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Icon(c.icon, size: 18, color: g.dim),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    c.title,
                    style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: g.dim),
                  ),
                ),
                Icon(Lucide.chevronRight, size: 16, color: g.faint),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _found(BuildContext context) {
    final out = <Widget>[];
    for (final c in _categories().expand((g) => g.$2)) {
      final rows = [
        for (final g in c.groups(context))
          for (final r in g.rows)
            if ('${c.title} ${g.title ?? ''} ${r.title} ${r.about}'.toLowerCase().contains(_query)) r,
      ];
      if (rows.isNotEmpty) out.add(SettingCard(SettingGroup(rows, title: c.title)));
    }
    return out.isEmpty
        ? [
            Padding(
              padding: const EdgeInsets.only(top: 60),
              child: Notice(icon: Lucide.search, text: tr('nav-no-results')),
            ),
          ]
        : out;
  }
}

class _CategoryPage extends StatelessWidget {
  const _CategoryPage(this.category);
  final _Category category;

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    return SettingsSheet(
      title: category.title,
      inside: true,
      child: ListenableBuilder(
        listenable: Listenable.merge([s.settings, s.scrobbler, s.spotify, s.downloads, s.connect]),
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 28),
          children: [for (final g in category.groups(context)) SettingCard(g)],
        ),
      ),
    );
  }
}

/// The sheet Settings are on, which nothing shows through.
class SettingsSheet extends StatelessWidget {
  const SettingsSheet({super.key, required this.title, required this.child, this.inside = false});
  final String title;
  final Widget child;

  /// A page within Settings, with a way back as well as out.
  final bool inside;

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Scaffold(
      backgroundColor: g.sheet,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(inside ? 6 : 22, 6, 6, 6),
              child: Row(
                children: [
                  if (inside)
                    IconButton(
                      tooltip: tr('nav-back'),
                      icon: const Icon(Lucide.chevronLeft, size: 20),
                      onPressed: () => Navigator.pop(context),
                    ),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: inside ? 17 : 19, fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    tooltip: tr('ui-close'),
                    icon: Icon(Lucide.x, size: 18, color: g.dim),
                    onPressed: () => Navigator.popUntil(context, (r) => r.isFirst),
                  ),
                ],
              ),
            ),
            Divider(color: g.glass(0.07)),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

class SettingCard extends StatelessWidget {
  const SettingCard(this.group, {super.key});
  final SettingGroup group;

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (group.title case final t?)
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 4, 2, 10),
              child: Text(t, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            ),
          if (group.note case final n?)
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 0, 2, 10),
              child: Text(n, style: TextStyle(fontSize: 12.5, color: g.dim, height: 1.3)),
            ),
          if (group.rows.isNotEmpty)
            Material(
              color: g.glass(0.06),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: g.glass(0.05)),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (final (i, r) in group.rows.indexed) ...[
                    if (i > 0) Divider(indent: 16, endIndent: 16, color: g.glass(0.07)),
                    _row(context, r),
                  ],
                ],
              ),
            ),
          ?group.after,
        ],
      ),
    );
  }

  Widget _row(BuildContext context, SettingRow r) {
    final g = Glass.of(context);
    return InkWell(
      onTap: r.onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 58),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (r.leading != null) ...[r.leading!, const SizedBox(width: 12)],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(r.title, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
                        if (r.about.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(r.about, style: TextStyle(fontSize: 12.5, color: g.dim, height: 1.25)),
                          ),
                      ],
                    ),
                  ),
                  if (r.control != null) ...[const SizedBox(width: 14), r.control!],
                ],
              ),
              ?r.under,
            ],
          ),
        ),
      ),
    );
  }
}

// ---- Controls

InputDecoration fieldLook(BuildContext context, String hint, {IconData? icon}) {
  final g = Glass.of(context);
  final edge = OutlineInputBorder(
    borderRadius: BorderRadius.circular(10),
    borderSide: BorderSide(color: g.glass(0.08)),
  );
  return InputDecoration(
    hintText: hint,
    hintStyle: TextStyle(color: g.dim, fontSize: 14, fontWeight: FontWeight.w400),
    prefixIcon: icon == null ? null : Icon(icon, size: 17, color: g.dim),
    isDense: true,
    filled: true,
    fillColor: g.glass(0.07),
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    border: edge,
    enabledBorder: edge,
    focusedBorder: edge.copyWith(borderSide: BorderSide(color: g.glass(0.25))),
  );
}

/// ytm-rs's switch: 44 by 26 with a white knob.
class GlassSwitch extends StatelessWidget {
  const GlassSwitch(this.value, this.onChanged, {super.key, this.label});
  final bool value;
  final ValueChanged<bool> onChanged;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final g = Glass.of(context);
    final (width, height, size, outlined) = g.preset.toggle;
    // A white knob would be lost on a white accent.
    final knob = value && scheme.primary.computeLuminance() > 0.7 ? const Color(0xFF16141A) : Colors.white;
    return Semantics(
      toggled: value,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onChanged(!value),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: width,
          height: height,
          padding: EdgeInsets.all((height - size) / 2 - (outlined ? 1 : 0)),
          alignment: value ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
          decoration: BoxDecoration(
            color: value ? scheme.primary : g.glass(outlined ? 0.05 : 0.16),
            border: outlined ? Border.all(color: value ? scheme.primary : g.glass(0.4)) : null,
            borderRadius: BorderRadius.circular(height / 2),
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: knob,
              shape: BoxShape.circle,
              boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 3, offset: Offset(0, 1))],
            ),
            child: SizedBox.square(dimension: size),
          ),
        ),
      ),
    );
  }
}

SettingRow _toggle(String key, bool value, ValueChanged<bool> set, {String? about}) =>
    SettingRow(tr(key), about: about ?? tr('$key-desc'), control: GlassSwitch(value, set), onTap: () => set(!value));

/// The value now, on glass, opening the others.
class Picker<T> extends StatelessWidget {
  const Picker({super.key, required this.value, required this.all, required this.onPicked});
  final T value;
  final Map<T, String> all;
  final ValueChanged<T> onPicked;

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 170),
      child: Material(
        color: g.glass(0.1),
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: PopupMenuButton<T>(
          tooltip: '',
          initialValue: value,
          onSelected: onPicked,
          itemBuilder: (_) => [
            for (final MapEntry(:key, :value) in all.entries) PopupMenuItem(value: key, height: 42, child: Text(value)),
          ],
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 8, 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    all[value] ?? '$value',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
                  ),
                ),
                const SizedBox(width: 8),
                Icon(Lucide.chevronDown, size: 14, color: g.dim),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// − value +
class ValueStepper extends StatelessWidget {
  const ValueStepper({super.key, required this.shown, required this.less, required this.more});
  final String shown;
  final VoidCallback? less;
  final VoidCallback? more;

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    Widget button(String sign, String name, VoidCallback? act) => IconButton(
      tooltip: name,
      style: IconButton.styleFrom(
        backgroundColor: g.glass(0.1),
        disabledBackgroundColor: g.glass(0.04),
        fixedSize: const Size.square(30),
        minimumSize: const Size.square(30),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: Text(sign, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
      onPressed: act,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        button('−', tr('settings-smaller'), less),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 50),
          child: Text(
            shown,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
        button('+', tr('settings-larger'), more),
      ],
    );
  }
}

Widget _percent(double value, ValueChanged<double> set, {double min = 0.5, double max = 2, double step = 0.1}) {
  double at(double v) => (v * 100).round() / 100;
  return ValueStepper(
    shown: '${(value * 100).round()}%',
    less: value - step < min - 0.001 ? null : () => set(at(value - step)),
    more: value + step > max + 0.001 ? null : () => set(at(value + step)),
  );
}

class _Slide extends StatelessWidget {
  const _Slide({
    required this.value,
    required this.min,
    required this.max,
    required this.steps,
    required this.onChanged,
  });
  final double value, min, max;
  final int steps;
  final ValueChanged<double> onChanged;
  @override
  Widget build(BuildContext context) => Slider(
    padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
    activeColor: Theme.of(context).colorScheme.primary,
    thumbColor: Colors.white,
    min: min,
    max: max,
    divisions: steps,
    value: value.clamp(min, max).toDouble(),
    onChanged: onChanged,
  );
}

Settings _s(BuildContext c) => Services.of(c).settings;

// ---- The categories

List<SettingGroup> _playback(BuildContext context) {
  final s = _s(context);
  return [
    SettingGroup([
      _toggle('settings-autoplay', s.autoplay, (v) => s.autoplay = v),
      _toggle('settings-resume-on-open', s.resumeOnOpen, (v) => s.resumeOnOpen = v, about: ''),
      _toggle('settings-gapless-playback', s.gapless, (v) => s.gapless = v),
      _toggle('settings-crossfade-songs', s.crossfade, (v) => s.crossfade = v),
      if (s.crossfade) ...[
        SettingRow(
          tr('settings-crossfade-length'),
          control: Text(tr('transfer-seconds', {'count': s.crossfadeSeconds.round()})),
          under: _Slide(
            value: s.crossfadeSeconds,
            min: 1,
            max: 12,
            steps: 11,
            onChanged: (v) => s.crossfadeSeconds = v,
          ),
        ),
        SettingRow(
          tr('settings-crossfade-style'),
          control: Picker(
            value: s.crossfadeSmooth,
            all: {true: tr('settings-crossfade-smooth'), false: tr('settings-crossfade-linear')},
            onPicked: (v) => s.crossfadeSmooth = v,
          ),
        ),
        _toggle('settings-crossfade-when-skipping', s.crossfadeSkips, (v) => s.crossfadeSkips = v),
      ],
      SettingRow(
        tr('own-skip-silence'),
        control: GlassSwitch(s.skipSilence, (v) => s.skipSilence = v),
        onTap: () => s.skipSilence = !s.skipSilence,
      ),
      _toggle('settings-keep-screen-on', s.keepScreenOn, (v) => s.keepScreenOn = v, about: ''),
    ]),
  ];
}

List<SettingGroup> _sound(BuildContext context) {
  final s = _s(context);
  final connect = Services.of(context).connect;
  return [
    SettingGroup([
      SettingRow(
        tr('settings-volume-normalization'),
        about: tr(switch (s.leveling) {
          Leveling.normal => 'own-leveling',
          Leveling.quiet => 'settings-normalization-quiet-desc',
          Leveling.off => 'settings-normalization-off-desc',
        }),
        control: Picker(
          value: s.leveling,
          all: {Leveling.normal: tr('ui-normal'), Leveling.quiet: tr('ui-quiet'), Leveling.off: tr('ui-off')},
          onPicked: (v) => s.leveling = v,
        ),
      ),
      _toggle('connect-setting', s.connect, (v) => s.connect = v),
      for (final d in connect.devices.where((d) => d.ready))
        SettingRow(
          tr('connect-sync', {'name': d.name}),
          about: tr('connect-sync-desc'),
          control: GlassSwitch(connect.syncs(d), (v) => connect.setSync(d, on: v)),
          onTap: () => connect.setSync(d, on: !connect.syncs(d)),
        ),
      SettingRow(
        tr('own-less-data'),
        control: GlassSwitch(s.saveData, (v) => s.saveData = v),
        onTap: () => s.saveData = !s.saveData,
      ),
    ]),
    SettingGroup(title: tr('settings-playback-speed'), [
      SettingRow(
        tr('settings-speed'),
        control: Text('${s.speed.toStringAsFixed(2)}×'),
        under: _Slide(value: s.speed, min: 0.5, max: 2, steps: 30, onChanged: (v) => s.speed = v),
      ),
      SettingRow(
        tr('settings-transpose'),
        about: tr('settings-transpose-desc'),
        control: Text('${s.transpose > 0 ? '+' : ''}${s.transpose.round()}'),
        under: _Slide(value: s.transpose, min: -6, max: 6, steps: 12, onChanged: (v) => s.transpose = v),
      ),
      if (s.speed != 1 || s.transpose != 0)
        SettingRow(
          tr('ui-back-normal'),
          onTap: () => s
            ..speed = 1
            ..transpose = 0,
        ),
    ]),
  ];
}

List<SettingGroup> _equalizer(BuildContext context) {
  final s = _s(context);
  return [
    SettingGroup([
      SettingRow(
        tr('settings-equalizer'),
        control: GlassSwitch(s.equalizer, (v) => s.equalizer = v),
        onTap: () => s.equalizer = !s.equalizer,
      ),
      SettingRow(tr('settings-preset'), under: const _Bands()),
    ]),
  ];
}

class _Bands extends StatefulWidget {
  const _Bands();
  @override
  State<_Bands> createState() => _BandsState();
}

class _BandsState extends State<_Bands> {
  late final Future<AndroidEqualizerParameters> _bands = Services.of(context).player.equalizer;

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _bands,
    builder: (context, snap) {
      final p = snap.data;
      return p == null
          ? Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(tr('own-play-first'), style: TextStyle(fontSize: 13, color: Glass.of(context).dim)),
            )
          : EqualizerBands(
              hz: [for (final b in p.bands) b.centerFrequency],
              min: p.minDecibels,
              max: p.maxDecibels,
              settings: _s(context),
            );
    },
  );
}

class EqualizerBands extends StatelessWidget {
  const EqualizerBands({super.key, required this.hz, required this.min, required this.max, required this.settings});
  final List<double> hz;
  final double min;
  final double max;
  final Settings settings;

  @override
  Widget build(BuildContext context) {
    final gains = [
      for (var i = 0; i < hz.length; i++) (settings.gains.elementAtOrNull(i) ?? 0).clamp(min, max).toDouble(),
    ];
    void set(List<double> v) => settings
      ..gains = v
      ..equalizer = true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final MapEntry(:key, :value) in presets.entries)
                GlassChip(
                  label: key,
                  selected: false,
                  onTap: () => set([for (final f in hz) presetAt(value, f).clamp(min, max).toDouble()]),
                ),
            ],
          ),
        ),
        for (final (i, f) in hz.indexed)
          Row(
            children: [
              SizedBox(
                width: MediaQuery.textScalerOf(context).scale(58),
                child: Text(f < 1000 ? '${f.round()} Hz' : '${(f / 1000).toStringAsFixed(1)} kHz'),
              ),
              Expanded(
                child: Slider(min: min, max: max, value: gains[i], onChanged: (v) => set([...gains]..[i] = v)),
              ),
              SizedBox(
                width: MediaQuery.textScalerOf(context).scale(58),
                child: Text('${gains[i].toStringAsFixed(1)} dB', textAlign: TextAlign.end),
              ),
            ],
          ),
      ],
    );
  }
}

List<SettingGroup> _lyrics(BuildContext context) {
  final s = _s(context);
  return [
    SettingGroup([
      _toggle('settings-romanization', s.romanize, (v) => s.romanize = v),
      _toggle('settings-translation', s.translate, (v) => s.translate = v),
      SettingRow(
        tr('settings-translate-into'),
        control: Picker(
          value: s.translateInto,
          all: {
            '': tr('settings-language-system', {'language': languages[language]!}),
            for (final MapEntry(:key, :value) in languages.entries) translationCode(key): value,
          },
          onPicked: (v) => s.translateInto = v,
        ),
      ),
      SettingRow(
        tr('settings-text-size'),
        about: tr('settings-text-size-desc'),
        control: _percent(s.lyricsSize, (v) => s.lyricsSize = v),
      ),
      SettingRow(
        tr('settings-line-weight'),
        about: tr('settings-line-weight-desc'),
        control: Picker(
          value: s.lyricsWeight,
          all: {
            0: tr('settings-theme-default'),
            400: tr('settings-weight-regular'),
            500: tr('settings-weight-medium'),
            600: tr('settings-weight-semibold'),
            800: tr('settings-weight-extra-bold'),
          },
          onPicked: (v) => s.lyricsWeight = v,
        ),
      ),
      SettingRow(
        tr('settings-translation-size'),
        about: tr('settings-translation-size-desc'),
        control: _percent(s.translationSize, (v) => s.translationSize = v),
      ),
    ]),
    SettingGroup(title: tr('settings-lyrics-timing'), [
      SettingRow(
        tr('settings-timing-offset'),
        about: tr('settings-timing-offset-desc'),
        control: ValueStepper(
          shown: '${s.lyricsOffset > 0 ? '+' : ''}${s.lyricsOffset.toStringAsFixed(1)} s',
          less: () => s.lyricsOffset = ((s.lyricsOffset - 0.1) * 10).round() / 10,
          more: () => s.lyricsOffset = ((s.lyricsOffset + 0.1) * 10).round() / 10,
        ),
      ),
    ]),
    SettingGroup(title: tr('settings-lyrics-sources'), note: tr('settings-lyrics-sources-note'), [
      for (final source in LyricsApi.sources)
        SettingRow(
          source,
          control: GlassSwitch(s.lyricsFrom(source), (v) => s.setLyricsFrom(source, v), label: source),
          onTap: () => s.setLyricsFrom(source, !s.lyricsFrom(source)),
        ),
    ]),
  ];
}

/// "de" for "de-DE"; Chinese and Portuguese are two each.
String translationCode(String l) => l.startsWith('zh') || l == 'pt-PT' ? l : l.split('-').first;

List<SettingGroup> _videos(BuildContext context) {
  final s = _s(context);
  return [
    SettingGroup([
      _toggle('settings-show-music-videos', s.videos, (v) => s.videos = v, about: ''),
      if (s.videos)
        SettingRow(
          tr('settings-video-quality'),
          control: Picker(
            value: s.videoQuality,
            all: const {360: '360p', 480: '480p', 720: '720p', 1080: '1080p'},
            onPicked: (v) => s.videoQuality = v,
          ),
        ),
      _toggle('settings-hide-videos-in-search', s.hideVideos, (v) => s.hideVideos = v),
      _toggle('settings-skip-non-music-parts', s.sponsorBlock, (v) => s.sponsorBlock = v),
    ]),
  ];
}

List<SettingGroup> _content(BuildContext context) {
  final s = _s(context);
  return [
    SettingGroup([
      _toggle('settings-hide-explicit-songs', s.hideExplicit, (v) => s.hideExplicit = v),
      _toggle('settings-show-podcasts', s.podcasts, (v) => s.podcasts = v),
      _toggle('settings-use-youtubes-restricted-mode', s.restricted, (v) => s.restricted = v),
    ]),
  ];
}

List<SettingGroup> _themes(BuildContext context) {
  final s = _s(context);
  final accents = {Accent.theme: tr('ui-theme'), for (final a in Accent.values.skip(1)) a: '●'};
  return [
    SettingGroup(title: tr('settings-colours'), [
      SettingRow(
        tr('settings-mode'),
        about: tr('settings-mode-desc'),
        control: Picker(
          value: s.look,
          all: {Look.system: tr('ui-system'), Look.light: tr('ui-mode-light'), Look.dark: tr('ui-mode-dark')},
          onPicked: (v) => s.look = v,
        ),
      ),
      SettingRow(
        tr('settings-accent-colour'),
        under: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              GlassChip(
                label: accents[Accent.theme]!,
                selected: s.accent == Accent.theme,
                onTap: () => s.accent = Accent.theme,
              ),
              for (final a in Accent.values.skip(1))
                Semantics(
                  button: true,
                  selected: a == s.accent,
                  label: a.name,
                  child: GestureDetector(
                    onTap: () => s.accent = a,
                    child: CircleAvatar(
                      radius: 17,
                      backgroundColor: Color(a.color),
                      child: a == s.accent ? const Icon(Lucide.check, size: 17, color: Colors.black) : null,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      _toggle('settings-accent-coloured-controls', s.accentControls, (v) => s.accentControls = v),
    ]),
    SettingGroup(const [], title: tr('settings-themes'), note: tr('settings-themes-note'), after: const _ThemeCards()),
  ];
}

class _ThemeCards extends StatelessWidget {
  const _ThemeCards();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final columns = (box.maxWidth / 220).ceil().clamp(2, 6);
      final width = (box.maxWidth - 14 * (columns - 1)) / columns;
      return Wrap(
        spacing: 14,
        runSpacing: 14,
        children: [for (final p in themes) SizedBox(width: width, child: _ThemeCard(p))],
      );
    },
  );
}

class _ThemeCard extends StatelessWidget {
  const _ThemeCard(this.preset);
  final Preset preset;

  @override
  Widget build(BuildContext context) {
    final s = _s(context);
    final g = Glass.of(context);
    final on = s.preset.id == preset.id;
    final own = preset.id == 'ytm-rs' || preset.id == 'classic';
    return Semantics(
      button: true,
      selected: on,
      label: tr('extra-theme-accessible-name', {'name': preset.name}),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => s
          ..theme = preset.id
          // With its own colors, whatever was picked over the last theme's.
          ..accent = Accent.theme
          ..flatBackground = false
          ..themeControls(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 1.6,
              child: Container(
                foregroundDecoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: on ? Border.all(color: Theme.of(context).colorScheme.onSurface, width: 2.5) : null,
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: own
                          ? CustomPaint(painter: _Abstract(Theme.of(context).colorScheme.primary))
                          : Image.asset('assets/covers/${preset.id}.jpg', fit: BoxFit.cover, cacheWidth: 400),
                    ),
                    if (on)
                      const PositionedDirectional(
                        top: 8,
                        end: 8,
                        child: CircleAvatar(
                          radius: 11,
                          backgroundColor: Colors.white,
                          child: Icon(Lucide.check, size: 13, color: Color(0xFF0F0F0F)),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              preset.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            Text(
              tr('extra-theme-author', {'name': preset.creators.isEmpty ? 'Duotone' : preset.creators.join(', ')}),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: g.faint),
            ),
          ],
        ),
      ),
    );
  }
}

/// ytm-rs draws its own two themes' cards rather than showing a picture.
class _Abstract extends CustomPainter {
  _Abstract(this.accent);
  final Color accent;

  @override
  void paint(Canvas canvas, Size s) {
    final c = s.center(Offset.zero);
    final p = Paint();
    canvas
      ..drawRect(Offset.zero & s, p..color = const Color(0xFF16121C))
      ..drawCircle(c - Offset(s.width * 0.18, 0), s.height * 0.42, p..color = accent.withValues(alpha: 0.35))
      ..drawCircle(c + Offset(s.width * 0.2, s.height * 0.1), s.height * 0.36, p..color = const Color(0x4D6E50C8))
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: c - Offset(s.width * 0.22, 0), width: s.height * 0.42, height: s.height * 0.42),
          const Radius.circular(6),
        ),
        p..color = const Color(0x40FFFFFF),
      );
    for (final (i, w) in const [0.34, 0.42, 0.28].indexed) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(c.dx - s.width * 0.02, c.dy - s.height * (0.12 - i * 0.13), s.width * w, s.height * 0.07),
          const Radius.circular(4),
        ),
        p..color = Colors.white.withValues(alpha: i == 1 ? 0.9 : 0.35),
      );
    }
  }

  @override
  bool shouldRepaint(_Abstract old) => old.accent != accent;
}

List<SettingGroup> _appearance(BuildContext context) {
  final s = _s(context);
  return [
    SettingGroup([
      _toggle('settings-animated-background', s.animatedBackground, (v) => s.animatedBackground = v),
      SettingRow(
        tr('settings-background-speed'),
        about: tr('settings-background-speed-desc'),
        control: _percent(s.backgroundSpeed, (v) => s.backgroundSpeed = v, min: 0.25, max: 3, step: 0.25),
      ),
      SettingRow(
        tr('settings-background-brightness'),
        about: tr('settings-background-brightness-desc'),
        control: _percent(s.backgroundLight, (v) => s.backgroundLight = v, min: 0.2, max: 1.6),
      ),
      _toggle('settings-flat-background', s.flatBackground, (v) => s.flatBackground = v),
    ]),
  ];
}

List<SettingGroup> _general(BuildContext context) {
  final s = _s(context);
  final phone = closestLanguage(WidgetsBinding.instance.platformDispatcher.locale);
  return [
    SettingGroup([
      SettingRow(
        tr('settings-language'),
        control: Picker(
          value: s.language,
          all: {
            '': tr('settings-language-system', {'language': languages[phone]!}),
            ...languages,
          },
          onPicked: (v) => s.language = v,
        ),
      ),
      SettingRow(
        tr('settings-song-info-country'),
        about: tr('settings-song-info-country-desc'),
        control: Picker(
          value: s.region,
          all: {if (!_regions.containsKey(s.region)) s.region: s.region, ..._regions},
          onPicked: (v) => s.region = v,
        ),
      ),
    ]),
    SettingGroup(title: tr('settings-storage'), const [], after: const _Cache()),
  ];
}

/// The pictures kept on the phone, which can go.
class _Cache extends StatefulWidget {
  const _Cache();
  @override
  State<_Cache> createState() => _CacheState();
}

class _CacheState extends State<_Cache> {
  late Future<int> _size = _measure();

  static Future<Directory> _folder() => getTemporaryDirectory();
  static Future<int> _measure() async {
    var n = 0;
    try {
      await for (final f in (await _folder()).list(recursive: true)) {
        if (f is File) n += await f.length();
      }
    } catch (_) {
      // A file went meanwhile.
    }
    return n;
  }

  Future<void> _clear() async {
    final size = mb(await _size);
    PaintingBinding.instance.imageCache.clear();
    try {
      await for (final f in (await _folder()).list()) {
        await f.delete(recursive: true);
      }
    } catch (_) {
      // In use; the next time.
    }
    if (!mounted) return;
    say(context, tr('settings-cache-cleared', {'size': size}));
    setState(() => _size = _measure());
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _size,
    builder: (context, s) => SettingCard(
      SettingGroup([
        SettingRow(
          tr('settings-cache'),
          about: s.hasData ? mb(s.data!) : tr('ui-loading'),
          control: FilledButton(
            style: Glass.of(context).button,
            onPressed: _clear,
            child: Text(tr('settings-clear-cache')),
          ),
        ),
      ]),
    ),
  );
}

String mb(int bytes) => tr('settings-size-mb', {'size': (bytes / (1 << 20)).round()});

List<SettingGroup> _downloads(BuildContext context) {
  final d = Services.of(context).downloads;
  return [
    SettingGroup([
      SettingRow(tr('nav-all-downloads'), about: '${tr('status-songs', {'count': d.tracks.length})} • ${mb(d.bytes)}'),
    ]),
  ];
}

List<SettingGroup> _about(BuildContext context) => [
  SettingGroup(title: tr('settings-updates'), [
    _toggle(
      'settings-automatic-updates',
      _s(context).autoUpdate,
      (v) => _s(context).autoUpdate = v,
      about: tr('settings-automatic-updates-desc-packaged'),
    ),
    SettingRow(tr('settings-status'), under: const UpdateStatus()),
  ]),
  SettingGroup([
    SettingRow('Duotone $appVersion', about: tr('own-about')),
    SettingRow(
      tr('own-load-log'),
      control: const Icon(Lucide.chevronRight, size: 16),
      onTap: () => SharePlus.instance.share(ShareParams(text: loadLog.isEmpty ? '-' : loadLog.join('\n'))),
    ),
    SettingRow(
      'GitHub',
      about: 'github.com/testrq0173-spec/duotone',
      control: const Icon(Lucide.chevronRight, size: 16),
      onTap: () => launchUrl(Uri.parse('https://github.com/testrq0173-spec/duotone'), mode: LaunchMode.externalApplication),
    ),
    SettingRow(tr('settings-lyrics'), about: 'Unison (Better Lyrics) • LRCLIB • YouTube Music'),
    SettingRow(tr('settings-themes'), about: tr('settings-about-themes-credit')),
    SettingRow(tr('settings-background'), about: tr('settings-about-background-credit')),
    SettingRow(tr('settings-fonts-and-icons'), about: tr('settings-about-fonts-credit')),
    SettingRow(tr('recognize-song'), about: 'SongRec © marin-m, GPL-3.0'),
    SettingRow(
      MaterialLocalizations.of(context).viewLicensesButtonLabel,
      control: const Icon(Lucide.chevronRight, size: 16),
      onTap: () => showLicensePage(context: context, applicationName: 'Duotone'),
    ),
  ]),
];

List<SettingGroup> _connections(BuildContext context) {
  final s = Services.of(context);
  final go = Glass.of(context).button;
  Future<void> open(Uri u) => launchUrl(u, mode: LaunchMode.externalApplication);
  final (last, brainz) = (s.scrobbler.lastfmUser, s.scrobbler.brainzUser);
  return [
    SettingGroup([
      SettingRow(
        'Last.fm',
        about: last == null ? tr('settings-lastfm-desc') : tr('settings-lastfm-connected', {'name': last}),
        control: last == null
            ? null
            : FilledButton(style: go, onPressed: s.scrobbler.disconnectLastfm, child: Text(tr('settings-disconnect'))),
        under: last == null ? const _Lastfm() : null,
      ),
      SettingRow(
        'ListenBrainz',
        about: brainz == null
            ? tr('settings-listenbrainz-desc')
            : tr('settings-listenbrainz-connected', {'name': brainz}),
        control: brainz == null
            ? null
            : FilledButton(style: go, onPressed: s.scrobbler.disconnectBrainz, child: Text(tr('settings-disconnect'))),
        under: brainz == null ? _Brainz(open) : null,
      ),
    ]),
    SettingGroup(title: tr('transfer-import'), [
      SettingRow(
        tr('transfer-title'),
        leading: const _SpotifyMark(),
        control: FilledButton(onPressed: () => _transfer(context), child: Text(tr('settings-open'))),
        onTap: () => _transfer(context),
      ),
    ]),
  ];
}

void _transfer(BuildContext context) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const TransferPage()));

class _SpotifyMark extends StatelessWidget {
  const _SpotifyMark();
  @override
  Widget build(BuildContext context) => Container(
    width: 36,
    height: 36,
    decoration: BoxDecoration(color: const Color(0xFF1ED760), borderRadius: BorderRadius.circular(9)),
    child: const Icon(Lucide.listMusic, size: 19, color: Colors.black),
  );
}

Widget _field(BuildContext context, String label, String hint, TextEditingController text, {bool secret = false}) =>
    Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Glass.of(context).dim),
          ),
          const SizedBox(height: 6),
          TextField(
            controller: text,
            obscureText: secret,
            autocorrect: false,
            enableSuggestions: false,
            style: const TextStyle(fontSize: 14),
            decoration: fieldLook(context, hint),
          ),
        ],
      ),
    );

/// Last.fm gives keys to apps, and this one has none yet: the listener's own.
class _Lastfm extends StatefulWidget {
  const _Lastfm();
  @override
  State<_Lastfm> createState() => _LastfmState();
}

class _LastfmState extends State<_Lastfm> {
  late final _scrobbler = Services.of(context).scrobbler;
  late final _key = TextEditingController(text: _scrobbler.lastfmKey);
  final _secret = TextEditingController();
  bool _waiting = false;

  @override
  void dispose() {
    _key.dispose();
    _secret.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() => _waiting = true);
    try {
      if (_secret.text.isNotEmpty || _key.text != _scrobbler.lastfmKey) {
        await _scrobbler.setLastfmKey(_key.text, _secret.text);
      }
      await _scrobbler.connectLastfm((u) async {
        if (mounted) say(context, tr('settings-lastfm-allow'));
        await launchUrl(u, mode: LaunchMode.externalApplication);
      });
    } catch (e) {
      if (mounted) say(context, '$e');
    }
    if (mounted) setState(() => _waiting = false);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _field(context, 'API key', tr('own-lastfm-key'), _key),
      _field(context, 'Shared secret', tr('own-lastfm-key'), _secret, secret: true),
      const SizedBox(height: 12),
      Wrap(
        spacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilledButton(
            style: Glass.of(context).button,
            onPressed: _waiting ? null : _connect,
            child: Text(tr('settings-connect')),
          ),
          TextButton(
            onPressed: () =>
                launchUrl(Uri.parse('https://www.last.fm/api/account/create'), mode: LaunchMode.externalApplication),
            child: const Text('last.fm/api'),
          ),
        ],
      ),
    ],
  );
}

class _Brainz extends StatefulWidget {
  const _Brainz(this.open);
  final Future<void> Function(Uri) open;
  @override
  State<_Brainz> createState() => _BrainzState();
}

class _BrainzState extends State<_Brainz> {
  final _token = TextEditingController();
  final _server = TextEditingController();
  bool _waiting = false;

  @override
  void dispose() {
    _token.dispose();
    _server.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() => _waiting = true);
    try {
      await Services.of(context).scrobbler.connectBrainz(_token.text, _server.text);
    } catch (e) {
      if (mounted) say(context, e is MusicException ? e.message : tr('backend-unreachable'));
    }
    if (mounted) setState(() => _waiting = false);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _field(context, tr('settings-user-token'), tr('settings-listenbrainz-token-hint'), _token, secret: true),
      TextButton(
        style: TextButton.styleFrom(padding: EdgeInsets.zero),
        onPressed: () => widget.open(Uri.parse('https://listenbrainz.org/settings/')),
        child: Text(tr('settings-listenbrainz-token-link')),
      ),
      _field(context, tr('settings-listenbrainz-server'), tr('settings-listenbrainz-server-hint'), _server),
      const SizedBox(height: 12),
      FilledButton(
        style: Glass.of(context).button,
        onPressed: _waiting ? null : _connect,
        child: Text(tr('settings-connect')),
      ),
    ],
  );
}

/// Speed, pitch and the equalizer over the player.
void showSound(BuildContext context) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  builder: (_) => DraggableScrollableSheet(
    expand: false,
    initialChildSize: 0.65,
    maxChildSize: 0.95,
    builder: (context, scroll) => ListenableBuilder(
      listenable: _s(context),
      builder: (context, _) => ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 24),
        children: [SettingCard(_sound(context).last), SettingCard(_equalizer(context).single)],
      ),
    ),
  ),
);
