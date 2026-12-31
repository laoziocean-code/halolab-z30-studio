import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/native_core.dart';
import '../core/pose_codec.dart';
import 'ios_liquid_glass.dart';

/// Result returned when the user saves from PoseSketchEditor.
class PoseSketchResult {
  const PoseSketchResult({required this.name, required this.segs});
  final String name;
  final List<PoseSegment> segs;
}

/// Interactive liquid-glass pose wireframe editor:
/// - Optional translucent reference photo + Rust `extractPose` rough extraction
/// - Freehand brush strokes simplified with Ramer-Douglas-Peucker (RDP)
/// - Segment eraser, undo, horizontal mirror, center/auto-scale
/// - Real-time `z30_cjk_chars.txt` missing glyph validation on the pose name
class PoseSketchEditor extends StatefulWidget {
  const PoseSketchEditor({
    super.key,
    required this.initialName,
    required this.initialSegs,
    required this.fontRunes,
    this.nativeCore,
    this.initialThreshold = 204,
  });

  final String initialName;
  final List<PoseSegment> initialSegs;
  final Set<int> fontRunes;
  final Z30NativeCore? nativeCore;
  final int initialThreshold;

  @override
  State<PoseSketchEditor> createState() => _PoseSketchEditorState();
}

class _PoseSketchEditorState extends State<PoseSketchEditor> {
  late final TextEditingController _nameCtrl;
  late List<PoseSegment> _segs;
  final List<List<PoseSegment>> _history = [];
  List<Offset> _activeStroke = [];
  Uint8List? _bgImageBytes;
  bool _eraserMode = false;
  bool _extracting = false;
  late int _threshold;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.initialName);
    _segs = List<PoseSegment>.from(widget.initialSegs);
    _threshold = widget.initialThreshold;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  void _pushUndo() {
    _history.add(List<PoseSegment>.from(_segs));
    if (_history.length > 24) _history.removeAt(0);
  }

  void _undo() {
    if (_history.isEmpty) return;
    setState(() => _segs = _history.removeLast());
  }

  void _mirrorHorizontal() {
    if (_segs.isEmpty) return;
    _pushUndo();
    setState(() {
      _segs = [for (final s in _segs) PoseSegment(1000 - s.x0, s.y0, 1000 - s.x1, s.y1)];
    });
  }

  void _centerAndScale() {
    if (_segs.isEmpty) return;
    var minX = 1000, maxX = 0, minY = 1000, maxY = 0;
    for (final s in _segs) {
      minX = math.min(minX, math.min(s.x0, s.x1));
      maxX = math.max(maxX, math.max(s.x0, s.x1));
      minY = math.min(minY, math.min(s.y0, s.y1));
      maxY = math.max(maxY, math.max(s.y0, s.y1));
    }
    final bw = math.max(1, maxX - minX);
    final bh = math.max(1, maxY - minY);
    final factor = 760.0 / math.max(bw, bh);
    final cx = (minX + maxX) * 0.5;
    final cy = (minY + maxY) * 0.5;
    _pushUndo();
    setState(() {
      _segs = [
        for (final s in _segs)
          PoseSegment(
            (500.0 + (s.x0 - cx) * factor).round().clamp(0, 1000),
            (500.0 + (s.y0 - cy) * factor).round().clamp(0, 1000),
            (500.0 + (s.x1 - cx) * factor).round().clamp(0, 1000),
            (500.0 + (s.y1 - cy) * factor).round().clamp(0, 1000),
          ),
      ];
    });
  }

  List<String> _missingGlyphs(String text) {
    if (widget.fontRunes.isEmpty) return const [];
    final miss = <String>[];
    final seen = <int>{};
    for (final r in text.runes) {
      if (r <= 127 || seen.contains(r)) continue;
      if (!widget.fontRunes.contains(r)) {
        seen.add(r);
        miss.add(String.fromCharCode(r));
      }
    }
    return miss;
  }

  Future<void> _pickRefImageAndExtract() async {
    final res = await FilePicker.platform.pickFiles(
      dialogTitle: '选择参考底图（可选自动粗提）',
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png'],
    );
    if (res == null || res.files.single.path == null) return;
    final bytes = await File(res.files.single.path!).readAsBytes();
    if (!mounted) return;
    setState(() {
      _bgImageBytes = bytes;
      _extracting = widget.nativeCore != null;
    });
    if (widget.nativeCore != null) {
      try {
        final codec = await ui.instantiateImageCodec(bytes, targetWidth: 320);
        final frame = await codec.getNextFrame();
        final img = frame.image;
        final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        final w = img.width;
        final h = img.height;
        img.dispose();
        if (bd != null) {
          final rgba = bd.buffer.asUint8List();
          final gray = Uint8List(w * h);
          for (var i = 0; i < w * h; i++) {
            final off = i * 4;
            gray[i] = ((rgba[off] * 77 + rgba[off + 1] * 150 + rgba[off + 2] * 29) >> 8);
          }
          final rawSegs = widget.nativeCore!.extractPoseSegments(
            gray,
            w,
            h,
            threshold: _threshold,
          );
          if (rawSegs.isNotEmpty && mounted) {
            _pushUndo();
            setState(() {
              _segs = [
                for (final s in rawSegs) PoseSegment(s[0], s[1], s[2], s[3]),
              ];
            });
          }
        }
      } catch (_) {}
    }
    if (mounted) setState(() => _extracting = false);
  }

  void _eraseNear(Offset normPt) {
    const threshold = 38.0;
    final kept = <PoseSegment>[];
    var changed = false;
    for (final s in _segs) {
      final d = _pointToSegDist(
        normPt.dx,
        normPt.dy,
        s.x0.toDouble(),
        s.y0.toDouble(),
        s.x1.toDouble(),
        s.y1.toDouble(),
      );
      if (d <= threshold) {
        changed = true;
      } else {
        kept.add(s);
      }
    }
    if (changed) {
      setState(() => _segs = kept);
    }
  }

  static double _pointToSegDist(double px, double py, double x0, double y0, double x1, double y1) {
    final dx = x1 - x0;
    final dy = y1 - y0;
    final lenSq = dx * dx + dy * dy;
    if (lenSq < 1e-6) return math.sqrt((px - x0) * (px - x0) + (py - y0) * (py - y0));
    final t = (((px - x0) * dx + (py - y0) * dy) / lenSq).clamp(0.0, 1.0);
    final projX = x0 + t * dx;
    final projY = y0 + t * dy;
    return math.sqrt((px - projX) * (px - projX) + (py - projY) * (py - projY));
  }

  /// Ramer-Douglas-Peucker polyline simplification in 0..1000 coordinate space.
  static List<Offset> _rdp(List<Offset> pts, double eps) {
    if (pts.length <= 2) return pts;
    var maxDist = 0.0;
    var idx = 0;
    final start = pts.first;
    final end = pts.last;
    for (var i = 1; i < pts.length - 1; i++) {
      final d = _pointToSegDist(pts[i].dx, pts[i].dy, start.dx, start.dy, end.dx, end.dy);
      if (d > maxDist) {
        maxDist = d;
        idx = i;
      }
    }
    if (maxDist > eps) {
      final left = _rdp(pts.sublist(0, idx + 1), eps);
      final right = _rdp(pts.sublist(idx), eps);
      return [...left.sublist(0, left.length - 1), ...right];
    }
    return [start, end];
  }

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final missing = _missingGlyphs(_nameCtrl.text);

    return SafeArea(
      child: Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.92),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        decoration: BoxDecoration(
          color: t.glassFillStrong,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(color: t.inkMuted, borderRadius: BorderRadius.circular(2)),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Text('线稿精修画板', style: TextStyle(color: t.ink, fontSize: 16.5, fontWeight: FontWeight.w700)),
                const SizedBox(width: 8),
                IosStatusPill(label: '${_segs.length} 段', color: t.accent, dot: false),
                const Spacer(),
                IosGlassButton(
                  label: _extracting ? '提取中…' : '底图粗提',
                  icon: Icons.image_search_rounded,
                  compact: true,
                  onPressed: _extracting ? null : _pickRefImageAndExtract,
                ),
              ],
            ),
            const SizedBox(height: 10),
            // Name field with real-time z30_cjk_chars.txt validation
            TextField(
              controller: _nameCtrl,
              onChanged: (_) => setState(() {}),
              style: TextStyle(color: t.ink, fontSize: 13.5),
              decoration: InputDecoration(
                labelText: '姿势名称（实时校验 Z30 字库）',
                isDense: true,
                suffixIcon: Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: Icon(
                    missing.isEmpty ? Icons.check_circle_rounded : Icons.warning_amber_rounded,
                    size: 18,
                    color: missing.isEmpty ? t.ok : t.warn,
                  ),
                ),
              ),
            ),
            if (missing.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                '缺字提示（机内可能空白）：${missing.join('')}',
                style: TextStyle(color: t.warn, fontSize: 11),
              ),
            ],
            const SizedBox(height: 10),
            // Drawing canvas
            Flexible(
              child: AspectRatio(
                aspectRatio: 1,
                child: LayoutBuilder(
                  builder: (_, box) {
                    final side = math.min(box.maxWidth, box.maxHeight);
                    Offset toNorm(Offset local) => Offset(
                          (local.dx / side * 1000.0).clamp(0.0, 1000.0),
                          (local.dy / side * 1000.0).clamp(0.0, 1000.0),
                        );
                    return Container(
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(20),
                        color: const Color(0xFF0D1117),
                        border: Border.all(color: t.borderAccent.withValues(alpha: 0.45)),
                      ),
                      child: GestureDetector(
                        onPanStart: (d) {
                          _pushUndo();
                          final pt = toNorm(d.localPosition);
                          if (_eraserMode) {
                            _eraseNear(pt);
                          } else {
                            setState(() => _activeStroke = [pt]);
                          }
                        },
                        onPanUpdate: (d) {
                          final pt = toNorm(d.localPosition);
                          if (_eraserMode) {
                            _eraseNear(pt);
                          } else {
                            setState(() => _activeStroke = [..._activeStroke, pt]);
                          }
                        },
                        onPanEnd: (_) {
                          if (!_eraserMode && _activeStroke.length >= 2) {
                            final simplified = _rdp(_activeStroke, 10.0);
                            final added = <PoseSegment>[];
                            for (var i = 0; i < simplified.length - 1; i++) {
                              added.add(PoseSegment(
                                simplified[i].dx.round().clamp(0, 1000),
                                simplified[i].dy.round().clamp(0, 1000),
                                simplified[i + 1].dx.round().clamp(0, 1000),
                                simplified[i + 1].dy.round().clamp(0, 1000),
                              ));
                            }
                            setState(() {
                              _segs = [..._segs, ...added];
                              _activeStroke = [];
                            });
                          } else {
                            setState(() => _activeStroke = []);
                          }
                        },
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (_bgImageBytes != null)
                              Opacity(
                                opacity: 0.35,
                                child: Image.memory(_bgImageBytes!, fit: BoxFit.contain),
                              ),
                            CustomPaint(
                              painter: _SketchPainter(
                                segs: _segs,
                                activeStroke: _activeStroke,
                                strokeColor: t.accent,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 10),
            // Tool chips row
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  IosGlassChip(
                    label: '画笔补线',
                    icon: Icons.brush_rounded,
                    selected: !_eraserMode,
                    onTap: () => setState(() => _eraserMode = false),
                  ),
                  const SizedBox(width: 6),
                  IosGlassChip(
                    label: '橡皮擦',
                    icon: Icons.auto_fix_normal_rounded,
                    selected: _eraserMode,
                    onTap: () => setState(() => _eraserMode = true),
                  ),
                  const SizedBox(width: 6),
                  IosGlassChip(
                    label: '撤销',
                    icon: Icons.undo_rounded,
                    selected: false,
                    onTap: _undo,
                  ),
                  const SizedBox(width: 6),
                  IosGlassChip(
                    label: '镜像',
                    icon: Icons.flip_rounded,
                    selected: false,
                    onTap: _mirrorHorizontal,
                  ),
                  const SizedBox(width: 6),
                  IosGlassChip(
                    label: '居中缩放',
                    icon: Icons.center_focus_strong_rounded,
                    selected: false,
                    onTap: _centerAndScale,
                  ),
                  const SizedBox(width: 6),
                  IosGlassChip(
                    label: '清空',
                    icon: Icons.delete_sweep_rounded,
                    selected: false,
                    onTap: () {
                      _pushUndo();
                      setState(() => _segs = []);
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: IosGlassButton(
                    label: '取消',
                    expanded: true,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: IosGlassButton(
                    label: '保存线稿',
                    icon: Icons.check_rounded,
                    primary: true,
                    expanded: true,
                    onPressed: _segs.isEmpty
                        ? null
                        : () => Navigator.of(context).pop(
                              PoseSketchResult(
                                name: _nameCtrl.text.trim().isEmpty ? widget.initialName : _nameCtrl.text.trim(),
                                segs: _segs,
                              ),
                            ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SketchPainter extends CustomPainter {
  const _SketchPainter({
    required this.segs,
    required this.activeStroke,
    required this.strokeColor,
  });

  final List<PoseSegment> segs;
  final List<Offset> activeStroke;
  final Color strokeColor;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = Colors.white.withValues(alpha: 0.08)
      ..strokeWidth = 0.8;
    canvas.drawLine(Offset(size.width / 3, 0), Offset(size.width / 3, size.height), grid);
    canvas.drawLine(Offset(size.width * 2 / 3, 0), Offset(size.width * 2 / 3, size.height), grid);
    canvas.drawLine(Offset(0, size.height / 3), Offset(size.width, size.height / 3), grid);
    canvas.drawLine(Offset(0, size.height * 2 / 3), Offset(size.width, size.height * 2 / 3), grid);

    final p = Paint()
      ..color = Colors.white
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    for (final s in segs) {
      canvas.drawLine(
        Offset(s.x0 / 1000.0 * size.width, s.y0 / 1000.0 * size.height),
        Offset(s.x1 / 1000.0 * size.width, s.y1 / 1000.0 * size.height),
        p,
      );
    }

    if (activeStroke.length >= 2) {
      final ap = Paint()
        ..color = strokeColor
        ..strokeWidth = 2.8
        ..strokeCap = StrokeCap.round;
      for (var i = 0; i < activeStroke.length - 1; i++) {
        canvas.drawLine(
          Offset(activeStroke[i].dx / 1000.0 * size.width, activeStroke[i].dy / 1000.0 * size.height),
          Offset(activeStroke[i + 1].dx / 1000.0 * size.width, activeStroke[i + 1].dy / 1000.0 * size.height),
          ap,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SketchPainter old) =>
      old.segs != segs || old.activeStroke != activeStroke || old.strokeColor != strokeColor;
}
