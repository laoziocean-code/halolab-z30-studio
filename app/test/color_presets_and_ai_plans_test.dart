import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/features/color_grading_presets.dart';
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

  test('kBuiltInLrPresets provides 10 unique presets with 3 swatches each', () {
    expect(kBuiltInLrPresets.length, 10);
    expect(kBuiltInLrPresets.map((p) => p.id).toSet().length, 10);
    for (final p in kBuiltInLrPresets) {
      expect(p.name.isNotEmpty, isTrue);
      expect(p.swatches.length, 3);
    }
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
}
