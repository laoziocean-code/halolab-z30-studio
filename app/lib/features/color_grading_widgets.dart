import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../core/theme.dart';

/// 2 列预设/胶片 LUT 实时缩略图卡片。
class PresetThumbCard extends StatelessWidget {
  const PresetThumbCard({
    super.key,
    required this.title,
    required this.shortTag,
    required this.badgeLabel,
    required this.swatches,
    required this.selected,
    required this.isFavorite,
    required this.onTap,
    required this.onToggleFavorite,
    this.previewImage,
    this.onHoverChanged,
    this.trailingAction,
  });

  final String title;
  final String shortTag;
  final String badgeLabel;
  final List<int> swatches;
  final bool selected;
  final bool isFavorite;
  final ui.Image? previewImage;
  final VoidCallback onTap;
  final VoidCallback onToggleFavorite;
  final ValueChanged<bool>? onHoverChanged;
  final Widget? trailingAction;

  @override
  Widget build(BuildContext context) {
    final c0 = Color(swatches.isNotEmpty ? swatches[0] : 0xFF2B3540);
    final c1 = Color(swatches.length > 1 ? swatches[1] : 0xFF5A6D7E);
    final c2 = Color(swatches.length > 2 ? swatches[2] : 0xFFD9C7B4);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => onHoverChanged?.call(true),
      onExit: (_) => onHoverChanged?.call(false),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            color: selected ? HaloColors.tealSoftBg : HaloColors.surfaceSunken,
            border: Border.all(
              color: selected
                  ? HaloColors.tealBright.withValues(alpha: 0.85)
                  : HaloColors.hairline,
              width: selected ? 1.4 : 0.9,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 顶部 16:10 实时缩略图（无照片时渐变色卡占位）
              AspectRatio(
                aspectRatio: 16 / 10,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (previewImage != null)
                      ColoredBox(
                        color: HaloColors.wellDark,
                        child: RawImage(
                          image: previewImage,
                          // 竖图保持完整构图不切头，横图填满卡片更饱满
                          fit: previewImage!.height > previewImage!.width
                              ? BoxFit.contain
                              : BoxFit.cover,
                          alignment: Alignment.center,
                        ),
                      )
                    else
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [c0, c1, c2],
                          ),
                        ),
                        child: Center(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final hex in swatches.take(3))
                                Container(
                                  width: 11,
                                  height: 11,
                                  margin: const EdgeInsets.symmetric(horizontal: 2.5),
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: Color(hex),
                                    border: Border.all(color: Colors.white54, width: 0.9),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    // 左上分类小角标
                    Positioned(
                      left: 5,
                      top: 5,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(4),
                          color: Colors.black.withValues(alpha: 0.52),
                        ),
                        child: Text(
                          badgeLabel,
                          style: const TextStyle(
                            fontSize: 8.8,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                            height: 1.15,
                          ),
                        ),
                      ),
                    ),
                    // 右上收藏星标
                    Positioned(
                      right: 3,
                      top: 3,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: onToggleFavorite,
                        child: Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.black.withValues(alpha: 0.44),
                          ),
                          child: Icon(
                            isFavorite ? Icons.star_rounded : Icons.star_border_rounded,
                            size: 13.5,
                            color: isFavorite ? const Color(0xFFFFC857) : Colors.white70,
                          ),
                        ),
                      ),
                    ),
                    if (selected)
                      Positioned(
                        right: 5,
                        bottom: 5,
                        child: Container(
                          width: 16,
                          height: 16,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: HaloColors.tealBright,
                            boxShadow: const [BoxShadow(color: Colors.black38, blurRadius: 4)],
                          ),
                          child: const Icon(Icons.check_rounded, size: 11, color: Colors.black87),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(7, 5, 5, 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                              color: selected ? HaloColors.tealBright : HaloColors.ink,
                              height: 1.2,
                            ),
                          ),
                          const SizedBox(height: 1.5),
                          Text(
                            shortTag,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 9.5,
                              color: HaloColors.inkMuted,
                              height: 1.2,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (trailingAction != null) trailingAction!,
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 选中或悬停预设后常驻底部的中文说明卡片。
class PresetDetailBanner extends StatelessWidget {
  const PresetDetailBanner({
    super.key,
    required this.title,
    required this.category,
    required this.summary,
    required this.toneStyle,
    required this.lightTip,
    required this.scenes,
    this.isHovering = false,
  });

  final String title;
  final String category;
  final String summary;
  final String toneStyle;
  final String lightTip;
  final List<String> scenes;
  final bool isHovering;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(9, 7, 9, 7),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(9),
        color: isHovering
            ? HaloColors.tealSoftBg.withValues(alpha: 0.72)
            : HaloColors.surfaceSunken,
        border: Border.all(
          color: isHovering
              ? HaloColors.teal.withValues(alpha: 0.55)
              : HaloColors.hairline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                isHovering ? Icons.visibility_rounded : Icons.info_outline_rounded,
                size: 13,
                color: HaloColors.tealBright,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  isHovering ? '悬停预览 · $title' : title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.2,
                    fontWeight: FontWeight.w700,
                    color: HaloColors.ink,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(4),
                  color: HaloColors.surface,
                  border: Border.all(color: HaloColors.hairline),
                ),
                child: Text(
                  category,
                  style: TextStyle(fontSize: 9.2, color: HaloColors.tealBright),
                ),
              ),
            ],
          ),
          if (summary.isNotEmpty) ...[
            const SizedBox(height: 3.5),
            Text(
              summary,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10, color: HaloColors.inkSecondary, height: 1.32),
            ),
          ],
          if (toneStyle.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              '影调：$toneStyle',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 9.5, color: HaloColors.inkMuted, height: 1.3),
            ),
          ],
          if (lightTip.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              '光线：$lightTip',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 9.5, color: HaloColors.inkMuted, height: 1.3),
            ),
          ],
          if (scenes.isNotEmpty) ...[
            const SizedBox(height: 5),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                for (final sc in scenes.take(4))
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(4),
                      color: HaloColors.surface,
                      border: Border.all(color: HaloColors.hairline),
                    ),
                    child: Text(
                      sc,
                      style: TextStyle(fontSize: 9, color: HaloColors.inkSecondary),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 可拖拽可视化色彩分级色轮（用于阴影 / 中间调 / 高光）。
class ColorGradingWheel extends StatelessWidget {
  const ColorGradingWheel({
    super.key,
    required this.label,
    required this.hue,
    required this.saturation,
    required this.selected,
    required this.onSelect,
    required this.onChanged,
    required this.onChangeEnd,
    required this.onReset,
    this.size = 86,
  });

  final String label;
  final double hue; // 0..360
  final double saturation; // 0..1
  final bool selected;
  final VoidCallback onSelect;
  final void Function(double hue, double sat) onChanged;
  final void Function(double hue, double sat) onChangeEnd;
  final VoidCallback onReset;
  final double size;

  ({double hue, double sat}) _fromOffset(Offset local) {
    final c = size * 0.5;
    final dx = local.dx - c;
    final dy = local.dy - c;
    final r = math.max(1.0, c - 6.0);
    final dist = math.sqrt(dx * dx + dy * dy);
    final sat = (dist / r).clamp(0.0, 1.0);
    var deg = math.atan2(dy, dx) * 180.0 / math.pi;
    if (deg < 0) deg += 360.0;
    return (hue: deg, sat: sat);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onSelect,
      onDoubleTap: onReset,
      onPanStart: (d) {
        onSelect();
        final next = _fromOffset(d.localPosition);
        onChanged(next.hue, next.sat);
      },
      onPanUpdate: (d) {
        final next = _fromOffset(d.localPosition);
        onChanged(next.hue, next.sat);
      },
      onPanEnd: (_) => onChangeEnd(hue, saturation),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: size,
            height: size,
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? HaloColors.tealBright : HaloColors.hairline,
                width: selected ? 1.6 : 1.0,
              ),
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: HaloColors.teal.withValues(alpha: 0.25),
                        blurRadius: 8,
                      ),
                    ]
                  : null,
            ),
            child: CustomPaint(
              painter: _ColorWheelPainter(hue: hue, sat: saturation),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? HaloColors.tealBright : HaloColors.inkSecondary,
            ),
          ),
          Text(
            saturation < 0.01 ? '中性' : '${hue.round()}° · ${(saturation * 100).round()}%',
            style: TextStyle(fontSize: 9, color: HaloColors.inkMuted, fontFamily: 'JetBrainsMono'),
          ),
        ],
      ),
    );
  }
}

class _ColorWheelPainter extends CustomPainter {
  const _ColorWheelPainter({required this.hue, required this.sat});

  final double hue;
  final double sat;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width * 0.5, size.height * 0.5);
    final radius = math.min(size.width, size.height) * 0.5 - 3.0;
    if (radius <= 2) return;

    // Hue sweep gradient
    final sweep = SweepGradient(
      colors: [
        for (var i = 0; i <= 12; i++)
          HSVColor.fromAHSV(1.0, (i * 30) % 360.0, 0.92, 0.95).toColor(),
      ],
    );
    canvas.drawCircle(
      center,
      radius,
      Paint()..shader = sweep.createShader(Rect.fromCircle(center: center, radius: radius)),
    );

    // Radial desaturation toward neutral center
    final radial = RadialGradient(
      colors: [
        const Color(0xFF44484F),
        const Color(0xFF44484F).withValues(alpha: 0.45),
        Colors.transparent,
      ],
      stops: const [0.0, 0.35, 1.0],
    );
    canvas.drawCircle(
      center,
      radius,
      Paint()..shader = radial.createShader(Rect.fromCircle(center: center, radius: radius)),
    );

    // Subtle crosshair
    final crossPaint = Paint()
      ..color = Colors.white24
      ..strokeWidth = 0.7;
    canvas.drawLine(Offset(center.dx - radius, center.dy), Offset(center.dx + radius, center.dy), crossPaint);
    canvas.drawLine(Offset(center.dx, center.dy - radius), Offset(center.dx, center.dy + radius), crossPaint);

    // Handle dot
    final rad = hue * math.pi / 180.0;
    final hx = center.dx + math.cos(rad) * radius * sat.clamp(0.0, 1.0);
    final hy = center.dy + math.sin(rad) * radius * sat.clamp(0.0, 1.0);
    final handleColor = HSVColor.fromAHSV(1.0, hue % 360.0, sat.clamp(0.0, 1.0), 0.95).toColor();
    canvas.drawCircle(Offset(hx, hy), 6.0, Paint()..color = handleColor);
    canvas.drawCircle(
      Offset(hx, hy),
      6.0,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8,
    );
  }

  @override
  bool shouldRepaint(covariant _ColorWheelPainter oldDelegate) =>
      oldDelegate.hue != hue || oldDelegate.sat != sat;
}

/// 底部醒目的「直达交接 · 人像暗房」工作流引导卡片。
class PortraitHandoffCard extends StatelessWidget {
  const PortraitHandoffCard({
    super.key,
    required this.busy,
    required this.hasModifiedGrade,
    required this.modifiedCount,
    required this.onSendCurrent,
    required this.onSendAllModified,
    this.linkedToPortrait = false,
    this.onSendAsCopy,
  });

  final bool busy;
  final bool hasModifiedGrade;
  final int modifiedCount;
  final bool linkedToPortrait;
  final VoidCallback? onSendCurrent;
  final VoidCallback? onSendAsCopy;
  final VoidCallback? onSendAllModified;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 7, 8, 7),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: HaloColors.tealSoftBg.withValues(alpha: 0.72),
        border: Border.all(
          color: HaloColors.tealBright.withValues(alpha: linkedToPortrait ? 0.65 : 0.42),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: HaloColors.teal.withValues(alpha: 0.24),
              border: Border.all(color: HaloColors.tealBright.withValues(alpha: 0.45)),
            ),
            child: busy
                ? Padding(
                    padding: const EdgeInsets.all(7),
                    child: CircularProgressIndicator(strokeWidth: 1.8, color: HaloColors.tealBright),
                  )
                : Icon(
                    linkedToPortrait ? Icons.sync_rounded : Icons.face_retouching_natural_rounded,
                    size: 17,
                    color: HaloColors.tealBright,
                  ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Text(
                      linkedToPortrait ? '已联动 · 人像暗房' : '直达交接 · 人像暗房',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: HaloColors.ink,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(4),
                        color: HaloColors.surface.withValues(alpha: 0.8),
                        border: Border.all(color: HaloColors.teal.withValues(alpha: 0.4)),
                      ),
                      child: Text(
                        linkedToPortrait
                            ? '保留人像参数'
                            : (hasModifiedGrade ? '携带当前调色' : '原图直达精修'),
                        style: TextStyle(fontSize: 9, color: HaloColors.tealBright, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 1.5),
                Text(
                  linkedToPortrait
                      ? '重烘新版 16-bit TIFF 并原地更新人像暗房底图，完整保留磨皮/美型/消除参数'
                      : '将当前已调好色的成片以无损 16-bit TIFF 导出并直接打开人像暗房继续精修（不覆盖原图）',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10, color: HaloColors.inkSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (linkedToPortrait && onSendAsCopy != null) ...[
            Tooltip(
              message: '另外新增一份独立副本到人像暗房（不替换当前联动图）',
              child: OutlinedButton(
                onPressed: busy ? null : onSendAsCopy,
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  side: BorderSide(color: HaloColors.teal.withValues(alpha: 0.45)),
                  foregroundColor: HaloColors.tealBright,
                  textStyle: const TextStyle(fontSize: 10.2, fontWeight: FontWeight.w600),
                ),
                child: const Text('新增副本'),
              ),
            ),
            const SizedBox(width: 6),
          ] else if (modifiedCount > 1 && onSendAllModified != null) ...[
            Tooltip(
              message: '将队列中全部 $modifiedCount 张已调色成片无损交接至人像暗房',
              child: OutlinedButton(
                onPressed: busy ? null : onSendAllModified,
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                  side: BorderSide(color: HaloColors.teal.withValues(alpha: 0.5)),
                  foregroundColor: HaloColors.tealBright,
                  textStyle: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600),
                ),
                child: Text('全部($modifiedCount)'),
              ),
            ),
            const SizedBox(width: 6),
          ],
          FilledButton.icon(
            key: const ValueKey('portrait_handoff_cta'),
            onPressed: busy ? null : onSendCurrent,
            style: FilledButton.styleFrom(
              backgroundColor: HaloColors.tealBright,
              foregroundColor: Colors.black87,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
              textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
            ),
            icon: Icon(linkedToPortrait ? Icons.sync_rounded : Icons.arrow_forward_rounded, size: 14),
            label: Text(
              busy ? '同步中…' : (linkedToPortrait ? '同步更新底图' : '交接并修人像'),
            ),
          ),
        ],
      ),
    );
  }
}
