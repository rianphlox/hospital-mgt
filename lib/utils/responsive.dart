import 'package:flutter/material.dart';

/// Simple responsive helpers so the UI fits on small and large phones.
class Responsive {
  static const double _baseHeight = 800;
  static const double _baseWidth = 360;

  static double scale(BuildContext context, double value) {
    final h = MediaQuery.sizeOf(context).height;
    final factor = (h / _baseHeight).clamp(0.75, 1.15);
    return value * factor;
  }

  static double scaleW(BuildContext context, double value) {
    final w = MediaQuery.sizeOf(context).width;
    final factor = (w / _baseWidth).clamp(0.85, 1.2);
    return value * factor;
  }

  static double font(BuildContext context, double size) =>
      scale(context, size).clamp(size * 0.75, size * 1.1);

  static EdgeInsets padding(BuildContext context, {double all = 16}) {
    final p = scale(context, all);
    return EdgeInsets.all(p);
  }

  static bool isSmall(BuildContext context) =>
      MediaQuery.sizeOf(context).height < 700;
}
