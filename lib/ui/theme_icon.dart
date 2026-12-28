import 'dart:math';

import 'package:flutter/material.dart';
import 'package:path_parsing/path_parsing.dart';

import '../data/preset.dart';
import 'look.dart';

/// An icon the theme may draw its own way (`app.icons` in its file); else [icon].
class ThemeIcon extends StatelessWidget {
  const ThemeIcon(this.name, this.icon, {super.key, required this.size, this.color});
  final String name;
  final IconData icon;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final own = Glass.of(context).preset.drawings[name];
    if (own == null) return Icon(icon, size: size, color: color);
    return CustomPaint(size: Size.square(size), painter: _Drawn(own, color ?? IconTheme.of(context).color!));
  }
}

class _Drawn extends CustomPainter {
  _Drawn(this.drawing, this.color);
  final Drawing drawing;
  final Color color;

  static final _paths = <String, Path>{};

  @override
  void paint(Canvas canvas, Size size) {
    final path = _paths[drawing.path] ??= () {
      final p = _Proxy();
      writeSvgPathDataToPath(drawing.path, p);
      return p.path;
    }();
    final view = drawing.view;
    final k = min(size.width / view.width, size.height / view.height);
    canvas.translate((size.width - view.width * k) / 2, (size.height - view.height * k) / 2);
    if (drawing.flip) {
      canvas
        ..translate(view.width * k, 0)
        ..scale(-1, 1);
    }
    canvas
      ..scale(k)
      ..translate(-drawing.origin.dx, -drawing.origin.dy)
      ..drawPath(
        path,
        Paint()
          ..color = color
          ..style = drawing.stroke > 0 ? PaintingStyle.stroke : PaintingStyle.fill
          ..strokeWidth = drawing.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
  }

  @override
  bool shouldRepaint(_Drawn old) => old.color != color || old.drawing != drawing;
}

class _Proxy extends PathProxy {
  final path = Path();
  @override
  void close() => path.close();
  @override
  void cubicTo(double x1, double y1, double x2, double y2, double x3, double y3) =>
      path.cubicTo(x1, y1, x2, y2, x3, y3);
  @override
  void lineTo(double x, double y) => path.lineTo(x, y);
  @override
  void moveTo(double x, double y) => path.moveTo(x, y);
}
