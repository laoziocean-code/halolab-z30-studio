import 'package:flutter/material.dart';

import '../core/pose_codec.dart';
import '../core/theme.dart';

/// Shared Z30-matched dashed/solid pose wireframe painter used by
/// PoseStudioPage, PoseDirectorSheet, PoseSketchEditor and ConnectPage Live View.
class PoseOverlayPainter extends CustomPainter {
  PoseOverlayPainter(
    this.segs, {
    this.strokeWidth = 2.0,
    this.dashed = false,
    this.viewfinder = false,
    this.verticalFraming = false,
    this.mirror = false,
    this.scale = 1.0,
    this.color = Colors.white,
  });

  final List<PoseSegment> segs;
  final double strokeWidth;
  final bool dashed;
  final bool viewfinder;
  final bool verticalFraming;
  final bool mirror;
  final double scale;
  final Color color;

  Offset _mapPoint(int x, int y, double ox, double oy, double side) {
    final nx = mirror ? (1000.0 - x) : x.toDouble();
    final ny = y.toDouble();
    final sx = 500.0 + (nx - 500.0) * scale;
    final sy = 500.0 + (ny - 500.0) * scale;
    return Offset(ox + sx / 1000.0 * side, oy + sy / 1000.0 * side);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (viewfinder) {
      final grid = Paint()
        ..color = Colors.white.withValues(alpha: 0.12)
        ..strokeWidth = 0.8;
      canvas.drawLine(Offset(size.width / 3, 0), Offset(size.width / 3, size.height), grid);
      canvas.drawLine(Offset(size.width * 2 / 3, 0), Offset(size.width * 2 / 3, size.height), grid);
      canvas.drawLine(Offset(0, size.height / 3), Offset(size.width, size.height / 3), grid);
      canvas.drawLine(Offset(0, size.height * 2 / 3), Offset(size.width, size.height * 2 / 3), grid);

      final brk = Paint()
        ..color = HaloColors.tealBright.withValues(alpha: 0.72)
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round;
      const m = 14.0, l = 16.0;
      canvas.drawLine(const Offset(m, m), const Offset(m + l, m), brk);
      canvas.drawLine(const Offset(m, m), const Offset(m, m + l), brk);
      canvas.drawLine(Offset(size.width - m, m), Offset(size.width - m - l, m), brk);
      canvas.drawLine(Offset(size.width - m, m), Offset(size.width - m, m + l), brk);
      canvas.drawLine(Offset(m, size.height - m), Offset(m + l, size.height - m), brk);
      canvas.drawLine(Offset(m, size.height - m), Offset(m, size.height - m - l), brk);
      canvas.drawLine(Offset(size.width - m, size.height - m), Offset(size.width - m - l, size.height - m), brk);
      canvas.drawLine(Offset(size.width - m, size.height - m), Offset(size.width - m, size.height - m - l), brk);
    }

    if (segs.isEmpty) return;

    final double side;
    final double ox;
    final double oy;
    if (verticalFraming) {
      side = (size.width < size.height ? size.width : size.height) * 0.96;
      ox = (size.width - side) * 0.5;
      oy = (size.height - side) * 0.72;
    } else {
      final minDim = size.width < size.height ? size.width : size.height;
      side = minDim * (viewfinder ? 0.96 : 0.90);
      ox = (size.width - side) * 0.5;
      oy = (size.height - side) * 0.5;
    }

    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    if (!dashed) {
      for (final s in segs) {
        canvas.drawLine(
          _mapPoint(s.x0, s.y0, ox, oy, side),
          _mapPoint(s.x1, s.y1, ox, oy, side),
          paint,
        );
      }
      return;
    }

    final shadow = Paint()
      ..color = Colors.black.withValues(alpha: 0.58)
      ..strokeWidth = strokeWidth + 1.5
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;
    final period = (side * 0.042).clamp(10.0, 22.0);
    final dashOn = period * 0.65;

    void drawPass(Paint p, Offset shift) {
      var phase = 0.0;
      Offset? prevEnd;
      for (final s in segs) {
        final p0 = _mapPoint(s.x0, s.y0, ox, oy, side);
        final p1 = _mapPoint(s.x1, s.y1, ox, oy, side);
        if (prevEnd == null || (p0 - prevEnd).distance > 2.0) {
          phase = 0.0;
        }
        final dist = (p1 - p0).distance;
        if (dist < 0.3) continue;
        var t = 0.0;
        while (t < dist) {
          final rem = period - phase;
          final step = (dist - t) < rem ? (dist - t) : rem;
          if (phase < dashOn) {
            final onLen = step < (dashOn - phase) ? step : (dashOn - phase);
            final a0 = t / dist;
            final a1 = (t + onLen) / dist;
            canvas.drawLine(
              Offset.lerp(p0, p1, a0)! + shift,
              Offset.lerp(p0, p1, a1)! + shift,
              p,
            );
          }
          t += step;
          phase += step;
          if (phase >= period - 1e-6) phase = 0.0;
        }
        prevEnd = p1;
      }
    }

    drawPass(shadow, const Offset(0.5, 0.5));
    drawPass(paint, Offset.zero);
  }

  @override
  bool shouldRepaint(covariant PoseOverlayPainter old) =>
      old.segs != segs ||
      old.strokeWidth != strokeWidth ||
      old.dashed != dashed ||
      old.viewfinder != viewfinder ||
      old.verticalFraming != verticalFraming ||
      old.mirror != mirror ||
      old.scale != scale ||
      old.color != color;
}
