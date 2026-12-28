import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/lyrics.dart';
import '../data/models.dart';
import '../data/preset.dart';
import '../data/settings.dart';
import '../data/translate.dart';
import '../data/words.dart';
import '../player/player.dart';
import 'app.dart';
import 'common.dart';
import 'look.dart';
import 'settings_page.dart' show translationCode;

/// The song's words as ytm-rs shows them without the cover beside: centered over the whole
/// screen, very large, the line being sung lit (word by word where they're timed so) and
/// the rest dim, with their source and translation picked under them.
class LyricsView extends StatefulWidget {
  const LyricsView({super.key, required this.track, required this.player, this.centered = true});
  final Track track;
  final Player player;

  /// Off beside the cover, where they start at the left.
  final bool centered;

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  /// One picked for this song, instead of the first that has it.
  String? _source;
  Lyrics? _found;
  LineWords? _words;
  Object? _wordsFor;

  Settings get _settings => Services.of(context).settings;

  /// Asks for what goes under the lines, once per song and language.
  void _translate(Lyrics l) {
    final s = _settings;
    if (!s.translate && !s.romanize) return;
    final to = s.translateInto.isEmpty ? translationCode(language) : s.translateInto;
    final key = (l, to);
    if (_wordsFor == key) return;
    _wordsFor = key;
    _words = null;
    Services.of(context).translator
        .of('${widget.track.id} ${l.source}', [for (final x in l.lines) x.text], to)
        .then(
          (w) {
            if (mounted && _wordsFor == key) setState(() => _words = w);
          },
          onError: (Object e) {
            debugPrint('translation: $e');
            if (mounted && _wordsFor == key) _wordsFor = null;
          },
        );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _settings,
    builder: (context, _) => Column(
      children: [
        Expanded(
          child: Loaded<Lyrics>(
            key: ValueKey(_source),
            load: () async {
              final l = await Services.of(context).lyrics.of(widget.track, source: _source);
              if (l != null && mounted) {
                WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? setState(() => _found = l) : null);
              }
              return [?l];
            },
            empty: tr('player-no-lyrics'),
            builder: (context, found) {
              final l = found.single;
              _translate(l);
              return l.timed
                  ? _Timed(l, widget.player, _settings, _words, widget.centered)
                  : _Plain(l, _settings, _words, widget.centered);
            },
          ),
        ),
        _tools(context),
      ],
    ),
  );

  Widget _tools(BuildContext context) {
    final s = _settings;
    final l = _found;
    final color = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.75);
    Widget toggle(String tip, IconData icon, bool on, VoidCallback act) => IconButton(
      tooltip: tip,
      isSelected: on,
      style: IconButton.styleFrom(backgroundColor: on ? Glass.of(context).glass(0.16) : null),
      icon: Icon(icon, size: 19, color: on ? Theme.of(context).colorScheme.primary : color),
      onPressed: act,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          Expanded(
            child: PopupMenuButton<String>(
              tooltip: tr('player-lyrics-source'),
              onSelected: (v) => setState(() {
                _source = v.isEmpty ? null : v;
                _found = null;
              }),
              itemBuilder: (_) => [
                PopupMenuItem(value: '', child: Text(tr('ui-automatic'))),
                for (final x in LyricsApi.sources) PopupMenuItem(value: x, child: Text(x)),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        l == null
                            ? _source ?? tr('player-lyrics-source')
                            : '${l.source.split(' • ').first} • ${tr(!l.timed
                                  ? 'player-sync-none'
                                  : l.byWord
                                  ? 'player-sync-word'
                                  : 'player-sync-line')}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: color),
                      ),
                    ),
                    Icon(Lucide.chevronDown, size: 14, color: color),
                  ],
                ),
              ),
            ),
          ),
          toggle(tr('settings-romanization'), Icons.abc_rounded, s.romanize, () => s.romanize = !s.romanize),
          toggle(tr('settings-translation'), Icons.translate_rounded, s.translate, () => s.translate = !s.translate),
          IconButton(
            tooltip: tr('player-copy-lyrics'),
            icon: Icon(Lucide.copy, size: 17, color: color),
            onPressed: l == null
                ? null
                : () {
                    Clipboard.setData(ClipboardData(text: [for (final x in l.lines) x.text].join('\n')));
                    say(context, tr('player-lyrics-copied'));
                  },
          ),
        ],
      ),
    );
  }
}

double _lyricSize(double width) => (width * 0.077).clamp(26.0, 40.0);

/// How the theme and Settings have the lines.
TextStyle _lineStyle(BuildContext context, Settings s) {
  final p = Glass.of(context).preset;
  final width = MediaQuery.sizeOf(context).shortestSide;
  return DefaultTextStyle.of(context).style.copyWith(
    fontFamily: p.lyricFont,
    fontSize: _lyricSize(width) * p.lyricSize * s.lyricsSize,
    height: p.lyricHeight,
    letterSpacing: _lyricSize(width) * p.lyricSpacing - 0.2,
    fontWeight: s.lyricsWeight == 0
        ? p.lyricWeight
        : FontWeight.values.firstWhere((w) => w.value == s.lyricsWeight, orElse: () => p.lyricWeight),
    color: Theme.of(context).colorScheme.onSurface,
  );
}

/// The words with their reading in Latin letters over the translation, both smaller.
class _Under extends StatelessWidget {
  const _Under(this.words, this.i, this.settings, this.style, this.align);
  final LineWords? words;
  final int i;
  final Settings settings;
  final TextStyle style;
  final TextAlign align;

  @override
  Widget build(BuildContext context) {
    final latin = settings.romanize ? words?.latin.elementAtOrNull(i) : null;
    final other = settings.translate ? words?.translated.elementAtOrNull(i) : null;
    if (latin == null && other == null) return const SizedBox.shrink();
    final small = style.copyWith(
      fontSize: style.fontSize! / settings.lyricsSize * 0.56 * settings.translationSize,
      fontWeight: FontWeight.w600,
      letterSpacing: 0,
      height: 1.3,
      color: style.color!.withValues(alpha: 0.75),
    );
    return Column(
      crossAxisAlignment: align == TextAlign.center ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      children: [
        for (final t in [latin, other])
          if (t != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(t, style: small, textAlign: align),
            ),
      ],
    );
  }
}

class _Plain extends StatelessWidget {
  const _Plain(this.lyrics, this.settings, this.words, this.centered);
  final Lyrics lyrics;
  final Settings settings;
  final LineWords? words;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final style = _lineStyle(context, settings);
    final plain = style.copyWith(fontSize: style.fontSize! * 0.72, fontWeight: FontWeight.w600);
    final align = centered ? TextAlign.center : TextAlign.start;
    return _Faded(
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 40),
        itemCount: lyrics.lines.length + 2,
        itemBuilder: (_, i) {
          if (i == 0) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 20),
              child: Text(
                tr('player-lyrics-unsynced'),
                textAlign: align,
                style: TextStyle(fontSize: 13, color: Glass.of(context).dim),
              ),
            );
          }
          if (i > lyrics.lines.length) return _Source(lyrics, centered);
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(lyrics.lines[i - 1].text, style: plain, textAlign: align),
                _Under(words, i - 1, settings, plain, align),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Lets the lines go at the top and bottom instead of cutting them.
class _Faded extends StatelessWidget {
  const _Faded({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (r) => const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Colors.transparent, Colors.black, Colors.black, Colors.transparent],
      stops: [0, 0.08, 0.88, 1],
    ).createShader(r),
    child: child,
  );
}

class _Source extends StatelessWidget {
  const _Source(this.lyrics, this.centered);
  final Lyrics lyrics;
  final bool centered;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 28),
    child: Align(
      alignment: centered ? Alignment.center : AlignmentDirectional.centerStart,
      child: InkWell(
        onTap: lyrics.link == null
            ? null
            : () => launchUrl(Uri.parse(lyrics.link!), mode: LaunchMode.externalApplication),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(
            tr('player-lyrics-source-name', {'name': lyrics.source}),
            style: TextStyle(fontSize: 13, color: Glass.of(context).dim),
          ),
        ),
      ),
    ),
  );
}

class _Timed extends StatefulWidget {
  const _Timed(this.lyrics, this.player, this.settings, this.words, this.centered);
  final Lyrics lyrics;
  final Player player;
  final Settings settings;
  final LineWords? words;
  final bool centered;
  @override
  State<_Timed> createState() => _TimedState();
}

class _TimedState extends State<_Timed> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker((_) => _look());
  late final _keys = [for (final _ in widget.lyrics.lines) GlobalKey()];

  /// Words are lit a little ahead, as the ear expects them.
  Duration get _lead =>
      Duration(milliseconds: (widget.lyrics.byWord ? 150 : 115) - (widget.settings.lyricsOffset * 1000).round());
  late final _now = ValueNotifier(widget.player.position + _lead);
  int _line = -1;
  bool _placed = false;
  late Preset _preset;

  /// The listener is reading elsewhere: the view stays put, and nothing is blurred.
  bool _reading = false;
  DateTime _touched = DateTime(0);

  @override
  void initState() {
    super.initState();
    widget.player.addListener(_check);
    _check();
    _look();
  }

  void _check() {
    final playing = widget.player.playing;
    if (playing && !_ticker.isActive) _ticker.start();
    if (!playing && _ticker.isActive) _ticker.stop();
    if (!playing) _look();
  }

  void _look() {
    _now.value = widget.player.position + _lead;
    if (_reading && DateTime.now().difference(_touched) > const Duration(seconds: 6)) {
      setState(() => _reading = false);
      _follow();
    }
    final line = lineAt(widget.lyrics.lines, _now.value);
    if (line == _line) return;
    _line = line;
    // The first look comes before there's anything to rebuild.
    if (context.mounted && SchedulerBinding.instance.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      setState(() {});
    }
    if (!_reading) _follow();
  }

  void _follow() => WidgetsBinding.instance.addPostFrameCallback((_) {
    final c = _keys[max(0, _line)].currentContext;
    if (c == null || !c.mounted) return;
    // Opened in the middle of a song, it's at the line at once.
    final at = _placed;
    _placed = true;
    Scrollable.ensureVisible(
      c,
      alignment: (_preset.lyricAnchor - 0.05).clamp(0.2, 0.5),
      duration: at ? Duration(milliseconds: (_preset.scrollSeconds * 1000).round()) : Duration.zero,
      curve: _preset.scrollCurve,
    );
  });

  @override
  void dispose() {
    widget.player.removeListener(_check);
    _ticker.dispose();
    _now.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lines = widget.lyrics.lines;
    _preset = Glass.of(context).preset;
    return _Faded(
      child: NotificationListener<ScrollStartNotification>(
        onNotification: (n) {
          if (n.dragDetails != null) {
            _touched = DateTime.now();
            if (!_reading) setState(() => _reading = true);
          }
          return false;
        },
        child: LayoutBuilder(
          builder: (_, box) => SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(26, box.maxHeight * 0.3, 26, box.maxHeight * 0.5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [for (final (i, l) in lines.indexed) _lineView(i, l), _Source(widget.lyrics, widget.centered)],
            ),
          ),
        ),
      ),
    );
  }

  Widget _lineView(int i, LyricLine l) {
    final current = i == _line;
    final away = i - (_line < 0 ? 0 : _line);
    final preset = _preset;
    // Sung lines and those to come fade and blur each their own way in most themes.
    final (shown, soft) = _reading || current || away == 0
        ? (1.0, 0.0)
        : preset.lineAway(away, byWord: widget.lyrics.byWord);
    // Far ones are out of sight, where a blur would only cost.
    final blur = away.abs() > 8 ? 0.0 : min(soft, 5.0);
    final opacity = current ? 1.0 : shown * (away < 0 ? preset.pastDim : preset.lyricDim);
    final base = _lineStyle(context, widget.settings);
    final scheme = Theme.of(context).colorScheme;
    final sung = preset.lyricColor(scheme.primary, scheme.onSurface);
    final glow = [
      for (final (k, c) in (preset.glowColors.isEmpty ? [sung] : preset.glowColors).indexed)
        if (preset.lyricGlow > 0.01)
          Shadow(
            color: c.withValues(alpha: (preset.lyricGlow * 0.7).clamp(0, 0.8)),
            blurRadius: base.fontSize! * 0.3 * preset.lyricGlowSize * (1 + k),
          ),
    ];
    final style = current && l.words.isEmpty ? base.copyWith(color: sung, shadows: glow) : base;
    final align = widget.centered ? TextAlign.center : TextAlign.start;
    final text = l.text;
    final swept = current && l.words.isNotEmpty && preset.lyricFill != Sung.line;
    final next = widget.lyrics.lines.elementAtOrNull(i + 1)?.at;
    final Widget words = text.isEmpty
        ? _Pause(
            preset.pause,
            from: l.at!,
            to: next ?? l.at! + const Duration(seconds: 4),
            now: _now,
            size: base.fontSize!,
            color: sung,
            align: widget.centered
                ? Alignment.center
                : AlignmentDirectional.centerStart.resolve(Directionality.of(context)),
          )
        : swept
        ? Semantics(
            label: text,
            child: CustomPaint(
              painter: _Karaoke(
                l,
                base,
                base.copyWith(color: sung, shadows: glow),
                preset,
                MediaQuery.textScalerOf(context),
                _now,
                align,
                Directionality.of(context),
              ),
              // Takes the space the words need, unseen.
              child: ExcludeSemantics(
                child: Text(
                  text,
                  textAlign: align,
                  style: base.copyWith(color: Colors.transparent),
                ),
              ),
            ),
          )
        : Text(
            text,
            style: current ? base.copyWith(color: sung, shadows: glow) : style,
            textAlign: align,
          );
    return InkWell(
      key: _keys[i],
      borderRadius: BorderRadius.circular(8),
      onLongPress: () {
        Clipboard.setData(ClipboardData(text: l.text));
        say(context, tr('player-lyric-line-copied'));
      },
      onTap: () {
        _reading = false;
        widget.player.seek(l.at!);
      },
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: 14 * preset.lyricGap),
        child: AnimatedScale(
          scale: current ? preset.activeScale : preset.restScale.clamp(0.8, 1),
          alignment: widget.centered
              ? Alignment.center
              : AlignmentDirectional.centerStart.resolve(Directionality.of(context)),
          duration: Duration(milliseconds: (preset.scaleSeconds * 1000).round()),
          curve: Curves.easeOut,
          child: AnimatedOpacity(
            opacity: opacity.clamp(0, 1),
            duration: Duration(milliseconds: (preset.lineSeconds * 1000).clamp(80, 900).round()),
            child: ImageFiltered(
              enabled: blur > 0,
              imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur, tileMode: TileMode.decal),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (current && preset.marker.isNotEmpty)
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        words,
                        PositionedDirectional(start: -14, top: 6, bottom: 6, child: _Marker(preset.marker)),
                      ],
                    )
                  else
                    words,
                  _Under(widget.words, i, widget.settings, base, align),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A line lit word by word: each word brightens from its left as it's sung.
class _Karaoke extends CustomPainter {
  _Karaoke(this.line, this.style, this.sung, this.preset, this.scaler, this.now, this.align, this.direction)
    : super(repaint: now);
  final TextStyle sung;
  final Preset preset;
  final TextAlign align;
  final TextDirection direction;
  final LyricLine line;
  final TextStyle style;
  final TextScaler scaler;
  final ValueNotifier<Duration> now;

  TextPainter _text(TextStyle style, double width) => TextPainter(
    text: TextSpan(text: line.text, style: style),
    textAlign: align,
    textDirection: direction,
    textScaler: scaler,
  )..layout(minWidth: width, maxWidth: width);

  late TextPainter _dark;
  late TextPainter _lit;
  TextPainter? _edge;

  void _word(Canvas canvas) {
    _edge?.paint(canvas, Offset.zero);
    _lit.paint(canvas, Offset.zero);
  }

  double? _width;

  @override
  void paint(Canvas canvas, Size size) {
    if (_width != size.width) {
      if (_width != null) {
        _dark.dispose();
        _lit.dispose();
        _edge?.dispose();
      }
      _width = size.width;
      _dark = _text(style.copyWith(color: style.color!.withValues(alpha: preset.lyricDim)), size.width);
      _lit = _text(sung, size.width);
      if (preset.lyricEdge case (final em, final color)?) {
        _edge = _text(
          style.copyWith(
            color: null,
            foreground: Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = em * 2 * style.fontSize!
              ..color = color,
          ),
          size.width,
        );
      }
    }
    _dark.paint(canvas, Offset.zero);
    for (final w in line.words) {
      final long = max(1, (w.end - w.start).inMicroseconds);
      final done = (now.value - w.start).inMicroseconds / long;
      if (done <= 0) continue;
      final boxes = _lit.getBoxesForSelection(TextSelection(baseOffset: w.from, extentOffset: w.to));
      for (final b in boxes) {
        final r = b.toRect();
        // Room for the glow above and below, and the ends of letters.
        final room = Rect.fromLTRB(r.left - 1, r.top - 8, r.right + 1, r.bottom + 8);
        // Up and back again over the word's time.
        final up = done < 1 ? sin(pi * done) : 0.0;
        final moved = up > 0 && (preset.wordLift > 0 || preset.wordSwell > 1);
        canvas.save();
        if (moved) {
          final k = 1 + (preset.wordSwell - 1) * up;
          canvas
            ..translate(r.center.dx, r.center.dy - preset.wordLift * style.fontSize! * up)
            ..scale(k)
            ..translate(-r.center.dx, -r.center.dy);
        }
        if (done >= 1 || preset.lyricFill == Sung.word) {
          canvas.clipRect(room);
          _word(canvas);
          canvas.restore();
          continue;
        }
        // The edge of the light is soft, and leaves the word's end as the word does.
        final soft = max(10.0, r.width * 0.2);
        final edge = r.left - soft + (r.width + soft) * done;
        final rtl = b.direction == TextDirection.rtl;
        final (from, to) = rtl
            ? (Offset(r.right - (edge - r.left), 0), Offset(r.right - (edge + soft - r.left), 0))
            : (Offset(edge, 0), Offset(edge + soft, 0));
        canvas
          ..saveLayer(room, Paint())
          ..clipRect(room);
        _word(canvas);
        // Some themes have the light come in with colors at its edge.
        final band = preset.sweepBand;
        if (band.isNotEmpty) {
          final back = from + Offset(rtl ? r.width * 0.6 : -r.width * 0.6, 0);
          canvas.drawRect(
            room,
            Paint()
              ..blendMode = BlendMode.srcATop
              ..shader = ui.Gradient.linear(
                to,
                back,
                [...band, band.last.withValues(alpha: 0)],
                [for (var i = 0; i <= band.length; i++) i / band.length],
              ),
          );
        }
        canvas
          ..drawRect(
            room,
            Paint()
              ..blendMode = BlendMode.dstIn
              ..shader = ui.Gradient.linear(from, to, const [Colors.black, Colors.transparent]),
          )
          ..restore()
          ..restore();
      }
    }
  }

  @override
  bool shouldRepaint(_Karaoke old) =>
      old.line != line ||
      old.style != style ||
      old.sung != sung ||
      old.preset != preset ||
      old.scaler != scaler ||
      old.align != align;
}

/// Where nobody sings: a note, Apple Music's three dots, or a ring, filling as it passes.
class _Pause extends StatelessWidget {
  const _Pause(
    this.look, {
    required this.from,
    required this.to,
    required this.now,
    required this.size,
    required this.color,
    required this.align,
  });
  final Break look;
  final Duration from;
  final Duration to;
  final ValueNotifier<Duration> now;
  final double size;
  final Color color;
  final Alignment align;

  @override
  Widget build(BuildContext context) => Align(
    alignment: align,
    child: look == Break.hidden
        ? SizedBox(height: size * 0.6)
        : CustomPaint(size: Size(size * (look == Break.dots ? 2 : 1.2), size * 1.2), painter: _PausePainter(this)),
  );
}

class _PausePainter extends CustomPainter {
  _PausePainter(this.of) : super(repaint: of.now);
  final _Pause of;

  @override
  void paint(Canvas canvas, Size size) {
    final long = max(1, (of.to - of.from).inMicroseconds);
    final done = ((of.now.value - of.from).inMicroseconds / long).clamp(0.0, 1.0);
    final c = size.center(Offset.zero);
    final paint = Paint()..color = of.color;
    switch (of.look) {
      case Break.dots:
        for (var i = 0; i < 3; i++) {
          final lit = (done * 3 - i).clamp(0.0, 1.0);
          canvas.drawCircle(
            Offset(size.width * (0.18 + i * 0.32), c.dy),
            of.size * (0.17 + 0.03 * lit),
            paint..color = of.color.withValues(alpha: 0.3 + 0.7 * lit),
          );
        }
      case Break.ring:
        paint
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = of.size * 0.12;
        final r = Rect.fromCircle(center: c, radius: of.size * 0.45);
        canvas
          ..drawArc(r, 0, 2 * pi, false, paint..color = of.color.withValues(alpha: 0.25))
          ..drawArc(r, -pi / 2, 2 * pi * done, false, paint..color = of.color);
      case Break.note || Break.glyph || Break.hidden:
        // The note fills from below; the glyph only breathes.
        final icon = Lucide.music;
        final glyph = TextPainter(
          text: TextSpan(
            text: String.fromCharCode(icon.codePoint),
            style: TextStyle(fontFamily: icon.fontFamily, fontSize: of.size, color: of.color),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        final at = c - Offset(glyph.width / 2, glyph.height / 2);
        if (of.look == Break.glyph) {
          final k = 1 + 0.06 * sin(of.now.value.inMilliseconds / 1500 * 2 * pi);
          canvas
            ..translate(c.dx, c.dy)
            ..scale(k)
            ..translate(-c.dx, -c.dy);
          glyph.paint(canvas, at);
        } else {
          canvas.saveLayer(null, Paint()..color = const Color(0x4DFFFFFF));
          glyph.paint(canvas, at);
          canvas
            ..restore()
            ..clipRect(Rect.fromLTRB(0, size.height * (1 - done), size.width, size.height));
          glyph.paint(canvas, at);
        }
        glyph.dispose();
    }
  }

  @override
  bool shouldRepaint(_PausePainter old) => true;
}

class _Marker extends StatelessWidget {
  const _Marker(this.colors);
  final List<Color> colors;
  @override
  Widget build(BuildContext context) => Container(
    width: 3,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(2),
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: colors.length > 1 ? colors : [colors.first, colors.first],
      ),
    ),
  );
}
