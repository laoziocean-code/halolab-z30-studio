import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/ai_color_recipe.dart';
import '../core/native_core.dart';
import '../core/theme.dart';

/// Interactive 4-channel Tone Curve editor (Master / R / G / B).
/// - Tap empty canvas to add a control point (up to 9 points)
/// - Drag any point smoothly to bend the monotonic spline
/// - Double-tap an interior point to remove it
class ToneCurveEditor extends StatefulWidget {
  const ToneCurveEditor({
    super.key,
    required this.curveMaster,
    required this.curveR,
    required this.curveG,
    required this.curveB,
    required this.onChanged,
    required this.onChangeEnd,
    this.histogram,
  });

  final List<CurveNode> curveMaster;
  final List<CurveNode> curveR;
  final List<CurveNode> curveG;
  final List<CurveNode> curveB;
  final HistogramData? histogram;
  final void Function(String channel, List<CurveNode> nodes) onChanged;
  final void Function(String channel, List<CurveNode> nodes) onChangeEnd;

  @override
  State<ToneCurveEditor> createState() => _ToneCurveEditorState();
}

class _ToneCurveEditorState extends State<ToneCurveEditor> {
  String _channel = 'master'; // master | r | g | b
  int? _dragIdx;
  List<CurveNode> _working = const [];

  List<CurveNode> get _activeNodes => switch (_channel) {
        'r' => widget.curveR,
        'g' => widget.curveG,
        'b' => widget.curveB,
        _ => widget.curveMaster,
      };

  Color get _activeColor => switch (_channel) {
        'r' => const Color(0xFFFF6B73),
        'g' => const Color(0xFF4BE3A4),
        'b' => const Color(0xFF5FA8FF),
        _ => HaloColors.tealBright,
      };

  bool _isIdentity(List<CurveNode> nodes) =>
      nodes.every((n) => (n.y - n.x).abs() < 0.008);

  Offset _toNormalized(Offset local, Size size) => Offset(
        (local.dx / math.max(1.0, size.width)).clamp(0.0, 1.0),
        (1.0 - local.dy / math.max(1.0, size.height)).clamp(0.0, 1.0),
      );

  int? _hitTestNode(Offset local, Size size, List<CurveNode> nodes) {
    int? best;
    double bestDist = 18.0;
    for (var i = 0; i < nodes.length; i++) {
      final px = nodes[i].x * size.width;
      final py = (1.0 - nodes[i].y) * size.height;
      final d = (Offset(px, py) - local).distance;
      if (d < bestDist) {
        bestDist = d;
        best = i;
      }
    }
    return best;
  }

  List<CurveNode> _sortAndClamp(List<CurveNode> nodes) {
    final sorted = List<CurveNode>.from(nodes)..sort((a, b) => a.x.compareTo(b.x));
    return sorted;
  }

  @override
  Widget build(BuildContext context) {
    final nodes = _dragIdx != null && _working.isNotEmpty ? _working : _activeNodes;
    const channels = [
      ('master', '明度'),
      ('r', '红 R'),
      ('g', '绿 G'),
      ('b', '蓝 B'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            for (final (id, lbl) in channels)
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(right: id == 'b' ? 0 : 4),
                  child: GestureDetector(
                    onTap: () => setState(() {
                      _channel = id;
                      _dragIdx = null;
                    }),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 4.5),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(6),
                        color: _channel == id ? HaloColors.tealSoftBg : HaloColors.surfaceSunken,
                        border: Border.all(
                          color: _channel == id
                              ? HaloColors.teal.withValues(alpha: 0.6)
                              : HaloColors.hairline,
                        ),
                      ),
                      child: Center(
                        child: Text(
                          lbl,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: _channel == id ? FontWeight.w700 : FontWeight.w500,
                            color: _channel == id ? HaloColors.tealBright : HaloColors.inkSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        AspectRatio(
          aspectRatio: 1.0,
          child: LayoutBuilder(
            builder: (_, constraints) {
              final size = Size(constraints.maxWidth, constraints.maxHeight);
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onDoubleTapDown: (d) {
                  final list = List<CurveNode>.from(_activeNodes);
                  final hit = _hitTestNode(d.localPosition, size, list);
                  if (hit != null && hit > 0 && hit < list.length - 1) {
                    list.removeAt(hit);
                    widget.onChanged(_channel, list);
                    widget.onChangeEnd(_channel, list);
                  }
                },
                onPanStart: (d) {
                  final list = List<CurveNode>.from(_activeNodes);
                  var hit = _hitTestNode(d.localPosition, size, list);
                  if (hit == null && list.length < 9) {
                    final n = _toNormalized(d.localPosition, size);
                    // Avoid stacking right on top of existing endpoints
                    if (n.dx > 0.04 && n.dx < 0.96) {
                      list.add(CurveNode(n.dx, n.dy));
                      final sorted = _sortAndClamp(list);
                      hit = sorted.indexWhere((e) => (e.x - n.dx).abs() < 1e-4 && (e.y - n.dy).abs() < 1e-4);
                      _working = sorted;
                      _dragIdx = hit >= 0 ? hit : null;
                      widget.onChanged(_channel, sorted);
                      setState(() {});
                      return;
                    }
                  }
                  _working = list;
                  _dragIdx = hit;
                  setState(() {});
                },
                onPanUpdate: (d) {
                  final idx = _dragIdx;
                  if (idx == null || idx < 0 || idx >= _working.length) return;
                  final n = _toNormalized(d.localPosition, size);
                  final isFirst = idx == 0;
                  final isLast = idx == _working.length - 1;
                  final minX = isFirst ? 0.0 : (_working[idx - 1].x + 0.03);
                  final maxX = isLast ? 1.0 : (_working[idx + 1].x - 0.03);
                  final nextX = isFirst ? 0.0 : (isLast ? 1.0 : n.dx.clamp(minX, maxX));
                  _working[idx] = CurveNode(nextX, n.dy);
                  widget.onChanged(_channel, List<CurveNode>.from(_working));
                  setState(() {});
                },
                onPanEnd: (_) {
                  if (_dragIdx != null && _working.isNotEmpty) {
                    final committed = List<CurveNode>.from(_working);
                    _dragIdx = null;
                    _working = const [];
                    widget.onChangeEnd(_channel, committed);
                    setState(() {});
                  }
                },
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    color: HaloColors.wellDark,
                    border: Border.all(color: HaloColors.hairlineStrong),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: CustomPaint(
                    painter: _ToneCurvePainter(
                      nodes: nodes,
                      color: _activeColor,
                      histogram: widget.histogram,
                      channel: _channel,
                      dragIdx: _dragIdx,
                    ),
                    size: Size.infinite,
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: Text(
                '点击空白加点 · 拖动调节 · 双击中间点删除',
                style: TextStyle(fontSize: 9.8, color: HaloColors.inkMuted),
              ),
            ),
            if (!_isIdentity(_activeNodes))
              InkWell(
                onTap: () {
                  final id = identityCurveNodes();
                  widget.onChanged(_channel, id);
                  widget.onChangeEnd(_channel, id);
                },
                child: Text('重置当前通道', style: TextStyle(fontSize: 10.5, color: HaloColors.tealBright)),
              ),
          ],
        ),
      ],
    );
  }
}

class _ToneCurvePainter extends CustomPainter {
  const _ToneCurvePainter({
    required this.nodes,
    required this.color,
    required this.histogram,
    required this.channel,
    this.dragIdx,
  });

  final List<CurveNode> nodes;
  final Color color;
  final HistogramData? histogram;
  final String channel;
  final int? dragIdx;

  @override
  void paint(Canvas canvas, Size size) {
    // 1. Subtle background histogram
    final h = histogram;
    if (h != null) {
      final bins = switch (channel) {
        'r' => h.r,
        'g' => h.g,
        'b' => h.b,
        _ => h.luma.isNotEmpty ? h.luma : h.g,
      };
      if (bins.isNotEmpty) {
        final maxVal = math.max(1, bins.fold<int>(1, (a, b) => a > b ? a : b));
        final path = Path()..moveTo(0, size.height);
        for (var i = 0; i < bins.length; i++) {
          final x = (i / math.max(1, bins.length - 1)) * size.width;
          final y = size.height - (bins[i] / maxVal).clamp(0.0, 1.0) * size.height * 0.85;
          path.lineTo(x, y);
        }
        path
          ..lineTo(size.width, size.height)
          ..close();
        canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.14));
      }
    }

    // 2. 4x4 grid + diagonal identity reference
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.08)
      ..strokeWidth = 0.8;
    for (var i = 1; i < 4; i++) {
      final gx = size.width * (i / 4.0);
      final gy = size.height * (i / 4.0);
      canvas.drawLine(Offset(gx, 0), Offset(gx, size.height), gridPaint);
      canvas.drawLine(Offset(0, gy), Offset(size.width, gy), gridPaint);
    }
    canvas.drawLine(
      Offset(0, size.height),
      Offset(size.width, 0),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.2)
        ..strokeWidth = 1.0,
    );

    // 3. Monotonic spline curve
    final sampled = sampleMonotonicCurve(nodes, samples: 65);
    final curvePath = Path();
    for (var i = 0; i < sampled.length; i++) {
      final x = (i / (sampled.length - 1)) * size.width;
      final y = (1.0 - sampled[i].clamp(0.0, 1.0)) * size.height;
      if (i == 0) {
        curvePath.moveTo(x, y);
      } else {
        curvePath.lineTo(x, y);
      }
    }
    canvas.drawPath(
      curvePath,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round,
    );

    // 4. Control points
    for (var i = 0; i < nodes.length; i++) {
      final pt = Offset(nodes[i].x * size.width, (1.0 - nodes[i].y) * size.height);
      final active = dragIdx == i;
      canvas.drawCircle(pt, active ? 6.8 : 5.2, Paint()..color = const Color(0xFF14181D));
      canvas.drawCircle(
        pt,
        active ? 6.8 : 5.2,
        Paint()
          ..color = active ? Colors.white : color
          ..style = PaintingStyle.stroke
          ..strokeWidth = active ? 2.2 : 1.8,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ToneCurvePainter old) =>
      old.nodes != nodes || old.color != color || old.dragIdx != dragIdx || old.histogram != histogram;
}
