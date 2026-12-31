import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../data/preset.dart';
import '../data/settings.dart';
import '../player/player.dart';
import 'common.dart';
import 'look.dart';

const _size = 64;

/// What the song's cover gives the app: a small blurred copy for behind it, and an accent
/// color. After ytm-rs's `art.rs`.
class Artwork extends ChangeNotifier {
  Artwork(this._player) {
    _player.addListener(_song);
    unawaited(_start());
  }

  static const red = Color(0xFFFF3048);

  final Player _player;
  ui.FragmentProgram? _program;

  /// Now showing, and what it fades from.
  ui.Image? image;
  ui.Image? before;
  DateTime changed = DateTime(0);
  Color accent = red;
  double brightness = 0.1;
  String? _url;

  /// The player fills the screen, so nothing behind it needs drawing.
  final covered = ValueNotifier(false);

  ui.FragmentProgram? get program => _program;

  Future<void> _start() async {
    try {
      _program = await ui.FragmentProgram.fromAsset('shaders/backdrop.frag');
    } catch (e) {
      debugPrint('backdrop: $e'); // The plain color stays.
    }
    _song();
    final idle = await _idle();
    // A song's own may have come first.
    image == null ? _show(idle, red, 0.1) : idle.dispose();
  }

  /// A dark purple, before anything has played.
  static Future<ui.Image> _idle() {
    final px = Uint8List(_size * _size * 4);
    for (var y = 0; y < _size; y++) {
      for (var x = 0; x < _size; x++) {
        final (fx, fy) = (x / _size, y / _size);
        px.setAll((y * _size + x) * 4, [
          (40 + 70 * (1 - fy) * fx).round(),
          (18 + 10 * fy).round(),
          (46 + 60 * fy * (1 - fx)).round(),
          255,
        ]);
      }
    }
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(px, _size, _size, ui.PixelFormat.rgba8888, done.complete);
    return done.future;
  }

  void _song() {
    final url = _player.current?.art(120);
    if (url == null || url == _url) return;
    _url = url;
    final stream = CachedNetworkImageProvider(url, cacheManager: covers).resolve(ImageConfiguration.empty);
    late final ImageStreamListener l;
    l = ImageStreamListener(
      (info, _) async {
        stream.removeListener(l);
        final small = await _draw(info.image, 0);
        // The cover's edges run on past it, so they don't fade out.
        final soft = await _draw(small, 7);
        info.dispose();
        final data = await small.toByteData();
        small.dispose();
        if (url != _url || data == null) return soft.dispose();
        final look = accentOf(data.buffer.asUint8List());
        _show(soft, look.accent, look.brightness);
      },
      onError: (e, _) {
        stream.removeListener(l);
        debugPrint('backdrop: $e');
        // Asked for again when the player next changes.
        if (url == _url) _url = null;
      },
    );
    stream.addListener(l);
  }

  static Future<ui.Image> _draw(ui.Image from, double blur) async {
    final recorder = ui.PictureRecorder();
    const to = Rect.fromLTWH(0, 0, _size * 1.0, _size * 1.0);
    // Video covers are wide: their middle is taken.
    final side = min(from.width, from.height).toDouble();
    final middle = Rect.fromCenter(center: Offset(from.width / 2, from.height / 2), width: side, height: side);
    Canvas(recorder).drawImageRect(
      from,
      middle,
      to,
      Paint()
        ..filterQuality = FilterQuality.medium
        ..imageFilter = blur == 0 ? null : ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur, tileMode: TileMode.clamp),
    );
    final picture = recorder.endRecording();
    final out = await picture.toImage(_size, _size);
    picture.dispose();
    return out;
  }

  bool _gone = false;

  void _show(ui.Image next, Color color, double bright) {
    if (_gone) return next.dispose();
    before?.dispose();
    before = image;
    image = next;
    accent = color;
    brightness = bright;
    changed = DateTime.now();
    notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    _player.removeListener(_song);
    image?.dispose();
    before?.dispose();
    covered.dispose();
    super.dispose();
  }
}

/// The accent for a cover's pixels (RGBA), and how bright it is overall: its strongest
/// vivid hue where a real part of it has one, else its average, or gray for a gray cover.
({Color accent, double brightness}) accentOf(Uint8List px) {
  double step(double a, double b, double v) {
    final t = ((v - a) / (b - a)).clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  const hues = 12;
  final bins = List.generate(hues, (_) => List.filled(5, 0.0));
  final sum = [0.0, 0.0, 0.0];
  var (n, chroma, vividCount) = (0, 0.0, 0);
  for (var i = 0; i + 3 < px.length; i += 4) {
    final c = [px[i] / 255, px[i + 1] / 255, px[i + 2] / 255];
    for (var k = 0; k < 3; k++) {
      sum[k] += c[k];
    }
    n++;
    final (hi, lo) = (c.reduce(max), c.reduce(min));
    final d = hi - lo;
    chroma += d;
    if (hi <= 0.45 || d == 0) continue;
    final sat = d / hi;
    final score = sat * sat * (1 - (hi - 0.75).abs()) * step(0.45, 0.6, hi);
    if (score <= 0.05) continue;
    final hue = hi == c[0]
        ? ((c[1] - c[2]) / d) % 6
        : hi == c[1]
        ? (c[2] - c[0]) / d + 2
        : (c[0] - c[1]) / d + 4;
    final bin = bins[(hue / 6 * hues).floor() % hues];
    for (var k = 0; k < 3; k++) {
      bin[k] += c[k] * score;
    }
    bin[3] += score;
    bin[4]++;
    vividCount++;
  }
  if (n == 0) return (accent: Artwork.red, brightness: 0);
  final mean = [for (final s in sum) s / n * 255];
  final luma = 0.299 * mean[0] + 0.587 * mean[1] + 0.114 * mean[2];

  Color color(List<double> c, double most) {
    final k = (220 / max(1.0, c.reduce(max))).clamp(1.0, most);
    final up = [for (final v in c) min(v * k, 255.0)];
    // Pure blue is bright in one channel and still dark to the eye: toward white.
    final l = 0.299 * up[0] + 0.587 * up[1] + 0.114 * up[2];
    final t = ((90 - l) / (255 - l)).clamp(0.0, 1.0);
    int whiter(double v) => (v + (255 - v) * t).round();
    return Color.fromARGB(255, whiter(up[0]), whiter(up[1]), whiter(up[2]));
  }

  // A hue on the edge of a bin counts with its neighbors.
  List<double>? best;
  for (var i = 0; i < hues; i++) {
    final group = List.filled(5, 0.0);
    for (final d in const [-1, 0, 1]) {
      for (var k = 0; k < 5; k++) {
        group[k] += bins[(i + d) % hues][k];
      }
    }
    if (group[4] / n < 0.015 || bins[i][3] * 4 < group[3]) continue;
    if (best == null || group[3] > best[3]) best = group;
  }
  final Color accent;
  final colorful = step(0.05, 0.26, chroma / n + vividCount / n * 0.35);
  final gray = luma / 255 > 0.6 ? const Color(0xFF8C8C8C) : const Color(0xFFD2D2D2);
  if (best case final b?) {
    accent = color([for (var k = 0; k < 3; k++) b[k] / b[3] * 255], 3.5);
  } else {
    accent = Color.lerp(gray, color(mean, 3), min(colorful * 2, 1))!;
  }
  return (accent: accent, brightness: luma / 255);
}

/// The cover behind the app, moving slowly while music plays.
class Backdrop extends StatefulWidget {
  const Backdrop({
    super.key,
    required this.art,
    required this.player,
    required this.settings,
    this.full = false,
    this.child,
  });
  final Artwork art;
  final Player player;
  final Settings settings;

  /// Brighter, for Now playing.
  final bool full;
  final Widget? child;

  @override
  State<Backdrop> createState() => _BackdropState();
}

class _BackdropState extends State<Backdrop> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);

  /// Seconds of movement so far, one for all backdrops so they stay in step.
  static final _time = ValueNotifier(0.0);
  Duration _last = Duration.zero;

  late final Listenable _all = Listenable.merge([
    widget.art,
    widget.player,
    widget.settings,
    if (!widget.full) widget.art.covered,
  ]);

  @override
  void initState() {
    super.initState();
    _all.addListener(_check);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _check();
  }

  Behind get _mode => widget.settings.flatBackground
      ? Behind.solid
      : widget.full
      ? widget.settings.preset.mode
      : widget.settings.preset.pages;

  bool get _fading => DateTime.now().difference(widget.art.changed).inMilliseconds < 1500;

  void _check() {
    if (!mounted) return;
    final still = MediaQuery.disableAnimationsOf(context);
    final hidden = !widget.full && widget.art.covered.value;
    final moves = _mode == Behind.kawarp && widget.settings.animatedBackground && !still;
    final run = _mode != Behind.solid && !hidden && (_fading || (widget.player.playing && moves));
    if (run && !_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    } else if (!run && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _tick(Duration now) {
    // Thirty times a second is plenty for something this slow.
    if ((now - _last).inMilliseconds < 32) return;
    final dt = (now - _last).inMicroseconds / 1e6;
    _last = now;
    final moves = widget.player.playing && _mode == Behind.kawarp && widget.settings.animatedBackground;
    final speed = widget.settings.preset.speed * widget.settings.backgroundSpeed;
    _time.value += moves ? min(dt, 0.1) * speed : 1e-6;
    if (!moves && !_fading) _check();
  }

  @override
  void dispose() {
    _all.removeListener(_check);
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: ListenableBuilder(
            listenable: Listenable.merge([widget.art, widget.settings]),
            builder: (_, _) => CustomPaint(
              painter: _Painter(widget.art, g, widget.full, _mode, widget.settings.backgroundLight, _time),
            ),
          ),
        ),
        ?widget.child,
      ],
    );
  }
}

class _Painter extends CustomPainter {
  _Painter(this.art, this.glass, this.full, this.mode, this.brighter, this.time) : super(repaint: time);
  final Artwork art;
  final Glass glass;
  final bool full;
  final Behind mode;
  final double brighter;
  final ValueNotifier<double> time;

  void _down(Canvas canvas, Size size, Color from, Color to, [double? height]) => canvas.drawRect(
    Offset.zero & Size(size.width, height ?? size.height),
    Paint()..shader = ui.Gradient.linear(Offset.zero, Offset(0, height ?? size.height), [from, to]),
  );

  /// How much a cover showing at [level] is dimmed for white text over it to stay readable.
  static double _readable(double level) => level <= 0.2 ? 1 : (0.2 + 0.1 * (1 - exp(-(level - 0.2) / 0.1))) / level;

  @override
  void paint(Canvas canvas, Size size) {
    final all = Offset.zero & size;
    canvas.drawRect(all, Paint()..color = glass.base);
    final (program, image) = (art.program, art.image);
    final light = glass.light;
    final p = glass.preset;
    final accent = p.accent ?? art.accent;
    if (mode == Behind.solid) {
      if (!light) _wash(canvas, size, p, accent);
      return;
    }
    final cover = mode == Behind.kawarp || mode == Behind.coverStatic;
    final (top, bottom) = full ? p.scrim : (0.12, 0.55);
    final shown = 1 - (full ? (top + bottom) / 2 : 0.335);
    if (cover && program != null && image != null) {
      final over = max(0.0, (art.brightness - p.autoDimFrom) / max(0.01, 1 - p.autoDimFrom));
      final auto = full ? 1 - p.autoDim * over : 1.0;
      // A still cover shines through from under the moving one, where a theme has it so.
      final level = full && p.layer > 0
          ? p.playingLight + (1 - p.playingLight) * p.layer
          : full
          ? p.playingLight
          : p.pageLight;
      var dim = light ? 1.0 : (level * auto * brighter).clamp(0.02, 1.0);
      if (!light) dim *= _readable(art.brightness * dim * shown);
      final fade = Curves.easeInOut.transform(
        (DateTime.now().difference(art.changed).inMilliseconds / (1000 * p.fadeSeconds.clamp(0.05, 1.5))).clamp(
          0.0,
          1.0,
        ),
      );
      final values = [
        size.width, size.height, time.value, fade, dim, //
        full ? p.zoom : p.pageZoom,
        full ? p.saturation : p.pageSaturation,
        mode == Behind.kawarp ? p.warp * (full ? 1.0 : 0.9) : 0.0, // How far it's warped.
      ];
      final shader = program.fragmentShader();
      for (final (i, v) in values.indexed) {
        shader.setFloat(i, v);
      }
      shader
        ..setImageSampler(0, image, filterQuality: FilterQuality.medium)
        ..setImageSampler(1, art.before ?? image, filterQuality: FilterQuality.medium);
      canvas.drawRect(all, Paint()..shader = shader);
    } else if (mode != Behind.coverFullbleed) {
      // No cover, or a theme without it: a soft light of the accent.
      if (full) {
        canvas.drawRect(all, Paint()..color = Color.lerp(glass.base, accent, 0.25)!);
      } else {
        final a = (0.18 * p.pageLight * brighter / 0.5).clamp(0.0, 1.0);
        _down(canvas, size, accent.withValues(alpha: a), accent.withValues(alpha: 0));
      }
    }
    if (light) {
      canvas.drawRect(all, Paint()..color = Color.fromRGBO(255, 255, 255, 0.83));
      return;
    }
    if (mode != Behind.coverFullbleed) {
      _down(canvas, size, Color.fromRGBO(0, 0, 0, top), Color.fromRGBO(0, 0, 0, bottom));
    }
    if (full) {
      for (final o in p.lights) {
        final color = Preset.paint(o.color, accent);
        final r = Rect.fromCenter(
          center: Offset(size.width * o.x, size.height * o.y),
          width: size.width * o.rx * 2,
          height: size.height * o.ry * 2,
        );
        canvas.drawOval(
          r,
          Paint()
            ..shader = RadialGradient(
              colors: [
                for (final a in const [1.0, 0.55, 0.18, 0.0]) color.withValues(alpha: o.alpha * a),
              ],
              stops: const [0, 0.4, 0.72, 1],
            ).createShader(r),
        );
      }
    } else {
      _wash(canvas, size, p, accent);
    }
  }

  void _wash(Canvas canvas, Size size, Preset p, Color accent) {
    if (full) return;
    if (p.wash case (final a, final px, final own)?) {
      final c = own ?? accent;
      _down(canvas, size, c.withValues(alpha: a), c.withValues(alpha: 0), px);
    }
  }

  @override
  bool shouldRepaint(_Painter old) => true;
}
