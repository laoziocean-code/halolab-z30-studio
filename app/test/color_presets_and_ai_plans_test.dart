import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/core/ai_color_recipe.dart';
import 'package:halolab_z30_studio/features/color_grading_presets.dart';
import 'package:halolab_z30_studio/features/color_grading_state.dart';
import 'package:halolab_z30_studio/features/portrait/portrait_ai_service.dart';
import 'package:halolab_z30_studio/features/portrait/portrait_models.dart';

void main() {
  test('PortraitAiService locks tone, forbids negative face enlargement, and outputs 4 portrait tiers', () {
    const singlePlan = PortraitAiPlan(
      id: 'best',
      name: 'AI 最佳专属',
      tagline: '保留真实肌理',
      reason: '贴合当前人像特征',
      isBest: true,
      params: {
        'tone': {'exposureEv': 0.8, 'contrast': 0.3, 'warmth': 0.4, 'saturation': 1.3},
        'skin': {'smooth': 0.28, 'blemish': 0.30, 'texturePreserve': 0.8},
        'eyes': {'darkCircle': 0.35},
        'relight': {'exposureEv': 0.20, 'warmth': 0.35},
        'backdrop': {'amount': 0.20, 'brightness': -0.4},
        'shape': {
          'slimFace': -25,
          'jawline': -15,
          'headSize': -12,
          'faceSymmetry': -10,
          'eyeEnlarge': -8,
          'waistSlim': -20,
        },
      },
    );

    const userBase = PortraitEditState(
      tone: PortraitToneParams(exposureEv: 0.15, warmth: -0.05, saturation: 1.05),
    );
    final applied = singlePlan.applyTo(userBase, hasPortrait: true, includeShape: true);
    // Tone must stay 100% untouched; relight warmth & backdrop brightness locked to 0.
    expect(applied.tone.exposureEv, closeTo(0.15, 1e-6));
    expect(applied.tone.warmth, closeTo(-0.05, 1e-6));
    expect(applied.tone.saturation, closeTo(1.05, 1e-6));
    expect(applied.relight.warmth, 0.0);
    expect(applied.backdrop.brightness, 0.0);
    // Negative enlargement values must be hard-clamped to >= 0.
    expect(applied.shape.slimFace, 0.0);
    expect(applied.shape.jawline, 0.0);
    expect(applied.shape.headSize, 0.0);
    expect(applied.shape.faceSymmetry, 0.0);
    expect(applied.shape.eyeEnlarge, 0.0);
    expect(applied.shape.waistSlim, 0.0);

    final portraitPlans = PortraitAiService.ensureFourDistinctPlans(
      const [singlePlan],
      hasPortrait: true,
    );
    expect(portraitPlans.length, 4);
    expect(portraitPlans.map((p) => p.name).toSet().length, 4);
    for (final p in portraitPlans) {
      expect(p.params.containsKey('tone'), isFalse);
      final badges = p.parameterBadges(includeShape: true, hasPortrait: true);
      expect(badges.first, '不动色调');
    }
    // Tier 2 (原生轻修) keeps 0 liquify, while tier 4 (商业上镜) has positive slimFace & eyeEnlarge.
    final tier2 = portraitPlans[1].applyTo(userBase, hasPortrait: true, includeShape: true);
    final tier4 = portraitPlans[3].applyTo(userBase, hasPortrait: true, includeShape: true);
    expect(tier2.shape.slimFace, 0.0);
    expect(tier4.shape.slimFace, greaterThan(15.0));
    expect(tier4.shape.eyeEnlarge, greaterThan(10.0));

    final nonPortraitPlans = PortraitAiService.ensureFourDistinctPlans(
      const [singlePlan],
      hasPortrait: false,
    );
    expect(nonPortraitPlans.length, 4);
    expect(nonPortraitPlans.last.params.containsKey('skin'), isFalse);
  });

  test('PortraitEditState round-trips new face symmetry, body slimming and liquify strokes', () {
    const state = PortraitEditState(
      revision: 9,
      shape: PortraitShapeParams(
        slimFace: 18,
        jawline: 14,
        headSize: 10,
        faceSymmetry: 35,
        waistSlim: 24,
        shoulderSlim: 15,
        legLength: 20,
      ),
      liquifyStrokes: [
        PortraitLiquifyStroke(
          fromX: 0.42,
          fromY: 0.55,
          toX: 0.46,
          toY: 0.54,
          radius: 0.08,
          strength: 0.5,
        ),
      ],
    );
    final json = state.toParamsJson();
    final restored = PortraitEditState.fromJson(json);
    expect(restored.shape.faceSymmetry, 35);
    expect(restored.shape.jawline, 14);
    expect(restored.shape.headSize, 10);
    expect(restored.shape.waistSlim, 24);
    expect(restored.shape.shoulderSlim, 15);
    expect(restored.shape.legLength, 20);
    expect(restored.liquifyStrokes.length, 1);
    expect(restored.liquifyStrokes.first.fromX, closeTo(0.42, 1e-6));
    expect(restored.liquifyStrokes.first.radius, closeTo(0.08, 1e-6));
  });

  test('kBuiltInLrPresets provides 40 unique categorized presets with descriptions, scaling and JSON round-trip', () {
    expect(kBuiltInLrPresets.length, 40);
    expect(kBuiltInLrPresets.map((p) => p.id).toSet().length, 40);
    final validCats = kLrPresetCategories.toSet();
    for (final p in kBuiltInLrPresets) {
      expect(p.name.isNotEmpty, isTrue);
      expect(p.tagline.isNotEmpty, isTrue);
      expect(p.toneStyle.isNotEmpty, isTrue);
      expect(p.lightTip.isNotEmpty, isTrue);
      expect(p.scenes.isNotEmpty, isTrue);
      expect(p.swatches.length, 3);
      expect(validCats.contains(p.category), isTrue);
      final half = p.scaled(0.5);
      expect(half.exposure, closeTo(p.exposure * 0.5, 1e-6));
      final restored = LrColorPreset.fromJson(p.toJson());
      expect(restored.id, p.id);
      expect(restored.name, p.name);
      expect(restored.category, p.category);
    }
    expect(kBuiltInLrPresets.any((p) => p.category == '富士'), isTrue);
    expect(kBuiltInLrPresets.any((p) => p.category == '莫兰迪'), isTrue);
    expect(kBuiltInLrPresets.any((p) => p.category == '电影'), isTrue);
  });

  test('estimateAutoTone + applyLrBasicToneRgba lifts backlit portrait while keeping black coat deep and window intact', () {
    const w = 64;
    const h = 48;
    final backlit = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final o = (y * w + x) * 4;
        if (x < 10) {
          // Bright window
          backlit[o] = 248;
          backlit[o + 1] = 248;
          backlit[o + 2] = 248;
        } else if (x >= 22 && x < 42 && y >= 10 && y < 28) {
          // Underexposed portrait face
          backlit[o] = 74;
          backlit[o + 1] = 60;
          backlit[o + 2] = 52;
        } else if (x >= 18 && x < 46 && y >= 28) {
          // Black coat
          backlit[o] = 16;
          backlit[o + 1] = 16;
          backlit[o + 2] = 18;
        } else {
          // Dim room wall
          backlit[o] = 54;
          backlit[o + 1] = 54;
          backlit[o + 2] = 58;
        }
        backlit[o + 3] = 255;
      }
    }
    final res = estimateAutoTone(backlit, w, h);
    expect(res.exposure, greaterThan(0.15));
    expect(res.contrast, greaterThanOrEqualTo(0.0));
    expect(res.blacks, lessThanOrEqualTo(0.0));
    expect(res.highlights, lessThan(-0.08));

    final graded = Uint8List.fromList(backlit);
    applyLrBasicToneRgba(
      rgba: graded,
      w: w,
      h: h,
      exposure: res.exposure,
      contrast: res.contrast,
      highlights: res.highlights,
      shadows: res.shadows,
      whites: res.whites,
      blacks: res.blacks,
    );
    final faceBefore = backlit[(18 * w + 32) * 4];
    final faceAfter = graded[(18 * w + 32) * 4];
    final coatAfter = graded[(38 * w + 32) * 4];
    final winAfter = graded[(18 * w + 4) * 4];
    expect(faceAfter, greaterThanOrEqualTo(faceBefore + 28));
    expect(faceAfter, lessThanOrEqualTo(185));
    expect(coatAfter, lessThan(48)); // Black coat stays rich black, not muddy gray!
    expect(winAfter, lessThanOrEqualTo(248));

    // Already well-exposed neutral gray stays close to 0 EV
    final balanced = Uint8List(w * h * 4);
    for (var i = 0; i < w * h; i++) {
      balanced[i * 4] = 122;
      balanced[i * 4 + 1] = 122;
      balanced[i * 4 + 2] = 122;
      balanced[i * 4 + 3] = 255;
    }
    final balRes = estimateAutoTone(balanced, w, h);
    expect(balRes.exposure.abs(), lessThan(0.05));
  });

  test('estimateAutoWhiteBalance counteracts warm/cool color casts', () {
    const w = 32;
    const h = 32;
    final warmImg = Uint8List(w * h * 4);
    for (var i = 0; i < w * h; i++) {
      warmImg[i * 4] = 180;
      warmImg[i * 4 + 1] = 140;
      warmImg[i * 4 + 2] = 100;
      warmImg[i * 4 + 3] = 255;
    }
    final wbWarm = estimateAutoWhiteBalance(warmImg, w, h);
    expect(wbWarm.temperature, lessThan(-0.1));

    final coolImg = Uint8List(w * h * 4);
    for (var i = 0; i < w * h; i++) {
      coolImg[i * 4] = 100;
      coolImg[i * 4 + 1] = 140;
      coolImg[i * 4 + 2] = 180;
      coolImg[i * 4 + 3] = 255;
    }
    final wbCool = estimateAutoWhiteBalance(coolImg, w, h);
    expect(wbCool.temperature, greaterThan(0.1));
  });

  test('applyLrPresenceAndEffects and applyGeometryTransformRgba produce valid pixels without black corners', () {
    const w = 64;
    const h = 48;
    final img = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final o = (y * w + x) * 4;
        img[o] = (80 + x * 2).clamp(0, 255);
        img[o + 1] = (90 + y * 2).clamp(0, 255);
        img[o + 2] = 120;
        img[o + 3] = 255;
      }
    }
    final copy = Uint8List.fromList(img);
    applyLrPresenceAndEffects(
      rgba: copy,
      w: w,
      h: h,
      clarity: 0.35,
      dehaze: 0.25,
      sharpen: 0.4,
      vignette: -0.3,
    );
    // Corner darkened by negative vignette, alpha preserved
    expect(copy[0], lessThan(img[0]));
    expect(copy[3], 255);

    final geo = applyGeometryTransformRgba(
      src: img,
      w: w,
      h: h,
      flipH: true,
      straightenDeg: 10.0,
      cropLeft: 0.1,
      cropTop: 0.1,
      cropRight: 0.9,
      cropBottom: 0.9,
    );
    expect(geo.width, (0.8 * w).round());
    expect(geo.height, (0.8 * h).round());
    // Inscribed zoom guarantees no pure black corner artifact
    expect(geo.rgba[0] + geo.rgba[1] + geo.rgba[2], greaterThan(150));
    expect(geo.rgba[3], 255);
  });

  test('ColorGradeState JSON round-trip preserves curves, film, crop and subject mask', () {
    const s = ColorGradeState(
      exposure: 0.25,
      highlights: -0.35,
      shadows: 0.42,
      curveMaster: [CurveNode(0.0, 0.05), CurveNode(0.5, 0.62), CurveNode(1.0, 0.96)],
      curveR: [CurveNode(0.0, 0.0), CurveNode(0.5, 0.55), CurveNode(1.0, 1.0)],
      filmLutId: 'k2383',
      filmLutTitle: 'Kodak 2383',
      subjectBoxes: [SubjectMaskBox(x0: 0.3, y0: 0.2, x1: 0.7, y1: 0.6)],
      subjectLift: 0.35,
      bgDarken: -0.25,
    );
    final restored = ColorGradeState.fromJson(s.toJson());
    expect(restored.exposure, closeTo(0.25, 1e-6));
    expect(restored.curveMaster.length, 3);
    expect(restored.curveMaster[1].y, closeTo(0.62, 1e-6));
    expect(restored.curveR[1].y, closeTo(0.55, 1e-6));
    expect(restored.filmLutId, 'k2383');
    expect(restored.subjectBoxes.length, 1);
    expect(restored.subjectLift, closeTo(0.35, 1e-6));
    expect(restored.bgDarken, closeTo(-0.25, 1e-6));
    expect(restored.isCurvesModified, isTrue);
    expect(restored.isMaskModified, isTrue);
  });

  test('applyToneCurvesRgba and applySubjectMaskAdjustRgba modify target pixels selectively', () {
    const w = 64;
    const h = 64;
    final img = Uint8List(w * h * 4);
    for (var i = 0; i < w * h; i++) {
      img[i * 4] = 100;
      img[i * 4 + 1] = 100;
      img[i * 4 + 2] = 100;
      img[i * 4 + 3] = 255;
    }
    final curved = Uint8List.fromList(img);
    applyToneCurvesRgba(
      rgba: curved,
      w: w,
      h: h,
      master: const [CurveNode(0.0, 0.0), CurveNode(0.5, 0.75), CurveNode(1.0, 1.0)],
      rCurve: identityCurveNodes(),
      gCurve: identityCurveNodes(),
      bCurve: identityCurveNodes(),
    );
    expect(curved[0], greaterThan(130));

    final masked = Uint8List.fromList(img);
    applySubjectMaskAdjustRgba(
      rgba: masked,
      w: w,
      h: h,
      boxes: const [SubjectMaskBox(x0: 0.35, y0: 0.25, x1: 0.65, y1: 0.55)],
      subjectLift: 0.45,
      bgDarken: -0.45,
    );
    final facePx = masked[(25 * w + 32) * 4];
    final cornerPx = masked[0];
    expect(facePx, greaterThan(120));
    expect(cornerPx, lessThan(85));
  });
}
