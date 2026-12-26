import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../core/camera_sim.dart';

/// Preview comparison mode for [CameraSimPreviewCanvas].
enum PreviewCompareMode { original, split, effect }

/// Real-time WYSIWYG preview of a Z30 Simulated Camera:
/// composites color grading + LUT strength + aspect crop + halation + soft focus +
/// film grain + vignette + light leak + white gallery/Polaroid frame +
/// 10 classic brand watermarks + custom camera name + film date stamp,
/// with Original / Draggable Split / Effect switching and press-and-hold Original peek.
class CameraSimPreviewCanvas extends StatefulWidget {
  const CameraSimPreviewCanvas({
    super.key,
    required this.origImage,
    required this.gradedImage,
    required this.profile,
    required this.splitPos,
    required this.onSplitChanged,
    this.compareMode = PreviewCompareMode.effect,
    this.onCompareModeChanged,
    this.holdingOriginal = false,
    this.showCompareControls = false,
  });

  final ui.Image? origImage;
  final ui.Image? gradedImage;
  final CameraSimProfile profile;
  final double splitPos;
  final ValueChanged<double> onSplitChanged;
  final PreviewCompareMode compareMode;
  final ValueChanged<PreviewCompareMode>? onCompareModeChanged;
  final bool holdingOriginal;
  final bool showCompareControls;

  @override
  State<CameraSimPreviewCanvas> createState() => _CameraSimPreviewCanvasState();
}

class _CameraSimPreviewCanvasState extends State<CameraSimPreviewCanvas> {
  bool _longPressing = false;
  bool _chipHolding = false;

  PreviewCompareMode get _effectiveMode {
    if (widget.holdingOriginal || _longPressing || _chipHolding) {
      return PreviewCompareMode.original;
    }
    return widget.compareMode;
  }

  void _setMode(PreviewCompareMode next) {
    widget.onCompareModeChanged?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final profile = widget.profile;
    final targetAspect = CameraSimConstants.aspectRatios[profile.aspectIdx.clamp(0, 6)];
    final strengthPct = CameraSimConstants.lutStrengthPcts[profile.lutStrength.clamp(0, 3)] / 100.0;
    final mode = _effectiveMode;
    final isSplit = mode == PreviewCompareMode.split;
    final isOrig = mode == PreviewCompareMode.original;
    final isHolding = widget.holdingOriginal || _longPressing || _chipHolding;

    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: LayoutBuilder(
        builder: (_, box) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragUpdate: isSplit
              ? (d) => widget.onSplitChanged((d.localPosition.dx / box.maxWidth).clamp(0.04, 0.96))
              : null,
          onTapDown: isSplit
              ? (d) => widget.onSplitChanged((d.localPosition.dx / box.maxWidth).clamp(0.04, 0.96))
              : null,
          onLongPressStart: widget.compareMode != PreviewCompareMode.original
              ? (_) => setState(() => _longPressing = true)
              : null,
          onLongPressEnd: (_) {
            if (_longPressing) setState(() => _longPressing = false);
          },
          onLongPressCancel: () {
            if (_longPressing) setState(() => _longPressing = false);
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              const ColoredBox(color: Color(0xFF070A10)),
              Center(
                child: AspectRatio(
                  aspectRatio: targetAspect,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      // Base original untouched image (visible in Original or left side of Split)
                      if (widget.origImage != null && (isOrig || isSplit))
                        RawImage(image: widget.origImage, fit: BoxFit.cover),
                      // Simulated camera output (full in Effect, clipped right in Split)
                      if (!isOrig)
                        isSplit
                            ? ClipRect(
                                clipper: _SplitClipper(widget.splitPos),
                                child: _SimulatedPhotoComposite(
                                  origImage: widget.origImage,
                                  gradedImage: widget.gradedImage,
                                  strength: strengthPct,
                                  profile: profile,
                                ),
                              )
                            : _SimulatedPhotoComposite(
                                origImage: widget.origImage,
                                gradedImage: widget.gradedImage,
                                strength: strengthPct,
                                profile: profile,
                              ),
                    ],
                  ),
                ),
              ),
              // Draggable split divider + tactile handle (Split mode only)
              if (isSplit) ...[
                Positioned(
                  left: box.maxWidth * widget.splitPos - 1,
                  top: 0,
                  bottom: 0,
                  child: Container(width: 1.8, color: Colors.white.withValues(alpha: 0.9)),
                ),
                Positioned(
                  left: box.maxWidth * widget.splitPos - 13,
                  top: box.maxHeight * 0.5 - 13,
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.black.withValues(alpha: 0.58),
                      border: Border.all(color: Colors.white, width: 1.4),
                    ),
                    child: const Icon(Icons.drag_indicator_rounded, size: 15, color: Colors.white),
                  ),
                ),
              ],
              if (isOrig || isSplit)
                Positioned(
                  left: 8,
                  top: 8,
                  child: _CornerChip(isHolding ? '原图（对比中）' : '原图'),
                ),
              if (!isOrig)
                Positioned(
                  right: 8,
                  top: 8,
                  child: _CornerChip('${profile.codeLabel} · ${profile.name}'),
                ),
              if (widget.showCompareControls && widget.onCompareModeChanged != null)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 10,
                  child: Center(
                    child: PreviewCompareBar(
                      mode: widget.compareMode,
                      holdingOriginal: isHolding,
                      onModeSelected: _setMode,
                      onHoldOriginalChanged: (v) {
                        if (_chipHolding != v) setState(() => _chipHolding = v);
                      },
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Standalone Original / Split / Effect segmented capsule placed BELOW the preview canvas
/// so it never overlaps the photo frame or watermark bar.
class PreviewCompareBar extends StatelessWidget {
  const PreviewCompareBar({
    super.key,
    required this.mode,
    required this.onModeSelected,
    this.holdingOriginal = false,
    this.onHoldOriginalChanged,
  });

  final PreviewCompareMode mode;
  final bool holdingOriginal;
  final ValueChanged<PreviewCompareMode> onModeSelected;
  final ValueChanged<bool>? onHoldOriginalChanged;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapDown: (_) {},
      onHorizontalDragUpdate: (_) {},
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: const Color(0xFF14171D),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: Colors.white.withValues(alpha: 0.16), width: 0.9),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _segItem(
              label: '原图',
              active: holdingOriginal || mode == PreviewCompareMode.original,
              onTap: () => onModeSelected(PreviewCompareMode.original),
              onHoldChanged: onHoldOriginalChanged,
            ),
            _segItem(
              label: '分屏',
              active: !holdingOriginal && mode == PreviewCompareMode.split,
              onTap: () => onModeSelected(PreviewCompareMode.split),
            ),
            _segItem(
              label: '效果',
              active: !holdingOriginal && mode == PreviewCompareMode.effect,
              onTap: () => onModeSelected(PreviewCompareMode.effect),
            ),
          ],
        ),
      ),
    );
  }

  Widget _segItem({
    required String label,
    required bool active,
    required VoidCallback onTap,
    ValueChanged<bool>? onHoldChanged,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onLongPressStart: onHoldChanged == null ? null : (_) => onHoldChanged(true),
      onLongPressEnd: onHoldChanged == null ? null : (_) => onHoldChanged(false),
      onLongPressCancel: onHoldChanged == null ? null : () => onHoldChanged(false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
        decoration: BoxDecoration(
          color: active ? Colors.white.withValues(alpha: 0.94) : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: active ? const Color(0xFF0E131B) : Colors.white.withValues(alpha: 0.78),
            height: 1.1,
          ),
        ),
      ),
    );
  }
}

class _SimulatedPhotoComposite extends StatelessWidget {
  const _SimulatedPhotoComposite({
    required this.origImage,
    required this.gradedImage,
    required this.strength,
    required this.profile,
  });

  final ui.Image? origImage;
  final ui.Image? gradedImage;
  final double strength;
  final CameraSimProfile profile;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (_, box) {
        final w = box.maxWidth;
        final h = box.maxHeight;
        final shortSide = math.min(w, h);
        final frame = profile.frameMode;
        // 0=OFF, 1=WhiteBar, 2=BlackBar, 3=Polaroid(White), 4=FilmFrame(35mm Sprockets)
        final isFilm = frame == 4;
        final isBlackBar = frame == 2;
        final isPolaroid = frame == 3;
        final isWhiteBar = frame == 1;
        final onWhite = isWhiteBar || isPolaroid;
        final onDarkFrame = isBlackBar || isFilm;

        final railH = isFilm ? (shortSide / 24.0).clamp(8.0, 18.0) : 0.0;
        final wmZoneH = isFilm
            ? (shortSide / 12.0).clamp(20.0, 38.0)
            : (isWhiteBar || isBlackBar)
                ? (shortSide / 13.0).clamp(18.0, 36.0)
                : isPolaroid
                    ? (shortSide / 10.0).clamp(22.0, 44.0)
                    : 0.0;
        final topPad = isFilm
            ? railH
            : isPolaroid
                ? (shortSide / 30.0).clamp(4.0, 14.0)
                : 0.0;
        final sidePad = isPolaroid ? (shortSide / 30.0).clamp(4.0, 14.0) : 0.0;
        final botPad = isFilm ? (railH + wmZoneH) : wmZoneH;
        final frameBg = isFilm
            ? const Color(0xFF0E0F11)
            : isBlackBar
                ? const Color(0xFF121316)
                : onWhite
                    ? const Color(0xFFFAFAF8)
                    : Colors.black;

        final photoCore = Stack(
          fit: StackFit.expand,
          children: [
            if (origImage != null) RawImage(image: origImage, fit: BoxFit.cover),
            if (gradedImage != null && strength > 0.01)
              Opacity(
                opacity: strength.clamp(0.0, 1.0),
                child: RawImage(image: gradedImage, fit: BoxFit.cover),
              ),
            if (profile.softStyle > 0 && (gradedImage != null || origImage != null))
              _SoftFocusOverlay(
                image: gradedImage ?? origImage!,
                style: profile.softStyle,
                level: profile.softLevel,
              ),
            if (profile.halation > 0 && (gradedImage != null || origImage != null))
              _HalationOverlay(
                image: gradedImage ?? origImage!,
                level: profile.halation,
              ),
            if (profile.vignette > 0 || profile.leakMode > 0 || profile.grainStyle > 0)
              IgnorePointer(
                child: CustomPaint(
                  painter: _OpticalEffectsPainter(
                    vignette: profile.vignette,
                    leakMode: profile.leakMode,
                    grainStyle: profile.grainStyle,
                    grainStrength: CameraSimConstants.grainLevelForCode(profile.grainStrengthCode),
                  ),
                ),
              ),
          ],
        );

        return Container(
          color: frameBg,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned(
                left: sidePad,
                right: sidePad,
                top: topPad,
                bottom: botPad,
                child: ClipRect(child: photoCore),
              ),
              if (isFilm) ...[
                // Restrained top & bottom 35mm sprocket rails strictly outside the watermark zone.
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  height: railH,
                  child: const CustomPaint(painter: _SprocketRailPainter()),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: railH,
                  child: const CustomPaint(painter: _SprocketRailPainter()),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: railH + wmZoneH - 9,
                  child: Center(
                    child: Text(
                      '▸  HALO 400    36A',
                      style: TextStyle(
                        fontFamily: 'JetBrainsMono',
                        fontSize: (shortSide * 0.018).clamp(5.2, 7.5),
                        color: const Color(0xFFB08644),
                        letterSpacing: 0.6,
                        height: 1.0,
                      ),
                    ),
                  ),
                ),
              ],
              if (profile.hasAnyWatermark)
                Positioned(
                  left: math.max(sidePad + 8, w * 0.036),
                  right: math.max(sidePad + 8, w * 0.036),
                  bottom: isFilm ? railH : (onWhite || onDarkFrame ? 0 : math.max(6, h * 0.028)),
                  height: (onWhite || onDarkFrame) ? wmZoneH : math.max(18, shortSide * 0.072),
                  child: _BrandWatermarkOverlay(
                    wmStyle: profile.wmStyle,
                    modelName: profile.name,
                    showExif: profile.effectiveExifOn,
                    showDate: profile.effectiveDateOn,
                    onWhite: onWhite,
                    onDarkFrame: onDarkFrame,
                    photoShortSide: shortSide,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _SoftFocusOverlay extends StatelessWidget {
  const _SoftFocusOverlay({
    required this.image,
    required this.style,
    required this.level,
  });

  final ui.Image image;
  final int style; // 1=White, 2=Black
  final int level; // 0=Low, 1=Mid, 2=High

  @override
  Widget build(BuildContext context) {
    final sigma = [4.0, 7.5, 11.5][level.clamp(0, 2)];
    final alpha = style == 1
        ? [0.18, 0.30, 0.44][level.clamp(0, 2)]
        : [0.15, 0.24, 0.35][level.clamp(0, 2)];
    return IgnorePointer(
      child: Opacity(
        opacity: alpha,
        child: ImageFiltered(
          imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
          child: ColorFiltered(
            colorFilter: ColorFilter.mode(
              style == 1
                  ? const Color(0xFFFFF8F0).withValues(alpha: 0.25)
                  : const Color(0xFF1A2230).withValues(alpha: 0.20),
              style == 1 ? BlendMode.screen : BlendMode.softLight,
            ),
            child: RawImage(image: image, fit: BoxFit.cover),
          ),
        ),
      ),
    );
  }
}

class _HalationOverlay extends StatelessWidget {
  const _HalationOverlay({required this.image, required this.level});

  final ui.Image image;
  final int level; // 1..3

  @override
  Widget build(BuildContext context) {
    final sigma = [0.0, 5.5, 9.5, 14.0][level.clamp(0, 3)];
    final opacity = [0.0, 0.22, 0.36, 0.52][level.clamp(0, 3)];
    // Extract highlights with warm CineStill crimson-orange tint
    const redHighlightMatrix = <double>[
      1.35, 0.25, 0.0, 0, -145,
      0.38, 0.16, 0.0, 0, -145,
      0.04, 0.02, 0.0, 0, -145,
      0.0,  0.0,  0.0, 1, 0,
    ];
    return IgnorePointer(
      child: Opacity(
        opacity: opacity,
        child: ImageFiltered(
          imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
          child: ColorFiltered(
            colorFilter: const ColorFilter.matrix(redHighlightMatrix),
            child: RawImage(
              image: image,
              fit: BoxFit.cover,
              colorBlendMode: BlendMode.plus,
            ),
          ),
        ),
      ),
    );
  }
}

class _OpticalEffectsPainter extends CustomPainter {
  const _OpticalEffectsPainter({
    required this.vignette,
    required this.leakMode,
    required this.grainStyle,
    required this.grainStrength,
  });

  final int vignette;
  final int leakMode;
  final int grainStyle;
  final int grainStrength;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;

    // 1. Optical Vignette
    if (vignette > 0) {
      final a = [0.0, 0.26, 0.44, 0.62][vignette.clamp(0, 3)];
      final paint = Paint()
        ..shader = RadialGradient(
          center: Alignment.center,
          radius: 0.88,
          colors: [
            Colors.transparent,
            Colors.black.withValues(alpha: a * 0.35),
            Colors.black.withValues(alpha: a),
          ],
          stops: const [0.46, 0.78, 1.0],
        ).createShader(rect);
      canvas.drawRect(rect, paint);
    }

    // 2. Dual-edge amber-orange film light leak
    if (leakMode > 0) {
      final intensity = [0.0, 0.34, 0.56, 0.45][leakMode.clamp(0, 3)];
      final leftSpan = size.width * (leakMode == 2 ? 0.18 : 0.22);
      final rightSpan = size.width * (leakMode == 2 ? 0.28 : 0.16);
      final pLeft = Paint()
        ..blendMode = BlendMode.screen
        ..shader = LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [
            const Color(0xFFFF4D1A).withValues(alpha: intensity * 0.85),
            const Color(0xFFFFA538).withValues(alpha: intensity * 0.35),
            Colors.transparent,
          ],
        ).createShader(Rect.fromLTWH(0, 0, leftSpan, size.height));
      canvas.drawRect(Rect.fromLTWH(0, 0, leftSpan, size.height), pLeft);

      final pRight = Paint()
        ..blendMode = BlendMode.screen
        ..shader = LinearGradient(
          begin: Alignment.centerRight,
          end: Alignment.centerLeft,
          colors: [
            const Color(0xFFFF3A14).withValues(alpha: intensity),
            const Color(0xFFFFB240).withValues(alpha: intensity * 0.4),
            Colors.transparent,
          ],
        ).createShader(Rect.fromLTWH(size.width - rightSpan, 0, rightSpan, size.height));
      canvas.drawRect(Rect.fromLTWH(size.width - rightSpan, 0, rightSpan, size.height), pRight);
    }

    // 3. Procedural Film Grain (FUJI400 smooth / HP5 tight B&W / TRIX400 gritty clumps / CINE500 ultra-fine)
    if (grainStyle > 0) {
      final rng = math.Random(grainStyle * 97 + grainStrength * 13);
      final count = switch (grainStyle) {
        3 => (360 + grainStrength * 260).clamp(260, 1800), // TRIX400 bold gritty
        4 => (200 + grainStrength * 130).clamp(160, 950),  // CINE500 micro-grain
        _ => (260 + grainStrength * 190).clamp(200, 1400),
      };
      final baseAlpha = switch (grainStyle) {
        3 => (0.075 + grainStrength * 0.036).clamp(0.08, 0.30),
        4 => (0.030 + grainStrength * 0.015).clamp(0.03, 0.12),
        _ => (0.045 + grainStrength * 0.024).clamp(0.05, 0.22),
      };
      final dotR = switch (grainStyle) {
        3 => 1.55,
        4 => 0.62,
        2 => 1.05,
        _ => 0.85,
      };
      final lightPaint = Paint()..color = Colors.white.withValues(alpha: baseAlpha);
      final darkPaint = Paint()..color = Colors.black.withValues(alpha: baseAlpha * 1.15);
      for (var i = 0; i < count; i++) {
        final x = rng.nextDouble() * size.width;
        final y = rng.nextDouble() * size.height;
        canvas.drawRect(Rect.fromLTWH(x, y, dotR, dotR), i.isEven ? lightPaint : darkPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _OpticalEffectsPainter old) =>
      old.vignette != vignette ||
      old.leakMode != leakMode ||
      old.grainStyle != grainStyle ||
      old.grainStrength != grainStrength;
}

class _BrandWatermarkOverlay extends StatelessWidget {
  const _BrandWatermarkOverlay({
    required this.wmStyle,
    required this.modelName,
    required this.showExif,
    required this.showDate,
    required this.onWhite,
    required this.onDarkFrame,
    required this.photoShortSide,
  });

  final int wmStyle;
  final String modelName;
  final bool showExif;
  final bool showDate;
  final bool onWhite;
  final bool onDarkFrame;
  final double photoShortSide;

  @override
  Widget build(BuildContext context) {
    final assetPath = CameraSimConstants.wmLogoAsset(wmStyle, forDark: !onWhite);
    final fg = onWhite ? const Color(0xFF222428) : const Color(0xFFEEECE8);
    final subFg = onWhite
        ? const Color(0xFF5A5F66)
        : (onDarkFrame ? const Color(0xFFBCBEC4) : const Color(0xFFE8E6E2));
    final divColor = onWhite ? const Color(0xFF9EA2A9) : const Color(0xFF888C94);
    final shadow = (onWhite || onDarkFrame)
        ? const <Shadow>[]
        : const [Shadow(color: Color(0xCC000000), blurRadius: 3.5, offset: Offset(0, 0.8))];

    return LayoutBuilder(
      builder: (_, box) {
        // Unified scale anchored to photoShortSide (matches firmware v32: identical across Bar/Polaroid/Film/Frameless).
        final w = box.maxWidth;
        final isSquareMark = wmStyle == 1 || wmStyle == 3 || wmStyle == 4 || wmStyle == 6;
        final baseLogoH = (photoShortSide * 0.044 * (isSquareMark ? 1.08 : 1.0)).clamp(10.0, 22.0);
        final logoH = math.min(baseLogoH, box.maxHeight * 0.68);
        final modelFont = (photoShortSide * 0.039).clamp(8.6, 11.8);
        final exifFont = (photoShortSide * 0.031).clamp(6.8, 9.4);
        final dateFont = (photoShortSide * 0.022).clamp(5.4, 7.4);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (assetPath != null) ...[
              Flexible(
                flex: 52,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: w * 0.34),
                      child: Image.asset(
                        assetPath,
                        height: logoH,
                        fit: BoxFit.contain,
                        filterQuality: FilterQuality.medium,
                        errorBuilder: (_, __, ___) => Text(
                          CameraSimConstants.wmLabels[wmStyle.clamp(0, CameraSimConstants.wmLabels.length - 1)],
                          style: TextStyle(fontSize: 8, fontWeight: FontWeight.w700, color: fg, shadows: shadow),
                        ),
                      ),
                    ),
                    if (modelName.isNotEmpty) ...[
                      const SizedBox(width: 5),
                      Container(
                        width: 1.4,
                        height: logoH * 0.58,
                        color: divColor,
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          modelName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: modelFont,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.15,
                            color: fg,
                            shadows: shadow,
                            height: 1.05,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
            ],
            const Spacer(),
            if (showExif || showDate)
              Flexible(
                flex: 48,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (showExif)
                        Text(
                          '16mm  f/3.5  1/25s  ISO800',
                          maxLines: 1,
                          style: TextStyle(
                            fontFamily: 'JetBrainsMono',
                            fontSize: exifFont,
                            fontWeight: FontWeight.w600,
                            color: fg,
                            shadows: shadow,
                            height: 1.22,
                          ),
                        ),
                      if (showDate)
                        Text(
                          '2026.12.25  23:05',
                          maxLines: 1,
                          style: TextStyle(
                            fontFamily: 'JetBrainsMono',
                            fontSize: dateFont,
                            color: subFg,
                            shadows: shadow,
                            height: 1.22,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Draws restrained 35mm film sprocket holes along the top or bottom rail only.
class _SprocketRailPainter extends CustomPainter {
  const _SprocketRailPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0xFF282A2F);
    final pitch = math.max(14.0, size.width / 19.0);
    final holeW = pitch * 0.44;
    final holeH = size.height * 0.48;
    final y0 = (size.height - holeH) / 2.0;
    final r = Radius.circular(math.min(2.2, holeH * 0.28));
    for (var x = pitch / 3.0; x + holeW + 2.0 <= size.width; x += pitch) {
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y0, holeW, holeH), r), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _SprocketRailPainter oldDelegate) => false;
}

class _SplitClipper extends CustomClipper<Rect> {
  _SplitClipper(this.pos);
  final double pos;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(size.width * pos, 0, size.width, size.height);

  @override
  bool shouldReclip(covariant _SplitClipper old) => old.pos != pos;
}

class _CornerChip extends StatelessWidget {
  const _CornerChip(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.58),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
      ),
      child: Text(
        text,
        style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: Colors.white),
      ),
    );
  }
}
