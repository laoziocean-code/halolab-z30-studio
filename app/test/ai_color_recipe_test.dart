import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/core/ai_color_recipe.dart';

void main() {
  test('sampleMonotonicCurve enforces non-decreasing endpoints and length', () {
    final sampled = sampleMonotonicCurve(
      const [
        CurveNode(0.0, 0.08),
        CurveNode(0.3, 0.40),
        CurveNode(0.6, 0.30), // intentionally non-monotonic
        CurveNode(1.0, 0.94),
      ],
      samples: 17,
    );
    expect(sampled.length, 17);
    expect(sampled.first, closeTo(0.08, 1e-4));
    expect(sampled.last, closeTo(0.94, 1e-4));
    for (var i = 1; i < sampled.length; i++) {
      expect(sampled[i] >= sampled[i - 1], isTrue);
    }
  });

  test('AiColorRecipe parses markdown-wrapped LLM JSON and packs 107 floats', () {
    const raw = '''
```json
{
  "preset_name": "Teal_Orange_Film",
  "style_analysis": "暗部微青，高光暖金，略抬黑位。",
  "exposure": 0.12,
  "contrast": 0.18,
  "saturation": -0.08,
  "temperature": 0.15,
  "tint": -0.04,
  "curves": {
    "master": [{"x":0,"y":0.06},{"x":0.5,"y":0.52},{"x":1,"y":0.95}]
  },
  "hsl": {
    "hue": [0, 0.1, 0, -0.1, 0, 0.05, 0, 0],
    "sat": [0, -0.15, 0, -0.2, 0.1, 0.08, 0, 0],
    "lum": [0, 0.08, 0, 0, 0, -0.05, 0, 0]
  },
  "grading": {
    "shadows": {"hue": 205, "sat": 0.25, "lum": -0.04},
    "midtones": {"hue": 0, "sat": 0.0, "lum": 0.0},
    "highlights": {"hue": 38, "sat": 0.22, "lum": 0.02},
    "balance": 0.1
  }
}
```
''';
    final r = AiColorRecipe.fromLlmJson(raw);
    expect(r.name, 'Teal_Orange_Film');
    expect(r.exposure, closeTo(0.12, 1e-4));
    expect(r.gradingHue[0], closeTo(205, 1e-2));
    final floats = r.toFloatList();
    expect(floats.length, 107);
    final round = AiColorRecipe.fromJson(r.toJson());
    expect(round.toFloatList().length, 107);
    expect(round.temperature, closeTo(0.15, 1e-4));
  });

  test('sanitizeCameraName strips Chinese and enforces <=16 ASCII chars', () {
    expect(AiColorRecipe.sanitizeCameraName('日落海滩', fallback: 'AI Look 01'), 'AI Look 01');
    expect(AiColorRecipe.sanitizeCameraName('Sunset Beach Glow Extra Long'), 'Sunset Beach Glo');
    expect(AiColorRecipe.sanitizeCameraName('Warm 胶片 Film'), 'Warm Film');
  });

  test('fromLlmJson replaces AI_zhipu or Chinese name with tonal English name', () {
    const raw = '''
{
  "preset_name": "AI zhipu",
  "style_analysis": "暖金高光青蓝暗部。",
  "temperature": 0.25,
  "saturation": 0.10,
  "contrast": 0.12,
  "grading": { "shadows": {"hue": 205, "sat": 0.30, "lum": 0.0} }
}
''';
    final r = AiColorRecipe.fromLlmJson(raw, fallbackName: '');
    expect(r.name, 'Teal Amber');
  });

  test('fromLlmJson guards against fogged/washed-out curves and normalizes 0..100 coords', () {
    const raw = '''
{
  "preset_name": "Warm Tones",
  "exposure": 0.90,
  "contrast": 0.50,
  "curves": {
    "master": [{"x":0,"y":65},{"x":50,"y":90},{"x":100,"y":100}],
    "r": [{"x":0,"y":0.55},{"x":0.5,"y":0.85},{"x":1,"y":1.0}],
    "g": [{"x":0,"y":0.50},{"x":0.5,"y":0.85},{"x":1,"y":1.0}],
    "b": [{"x":0,"y":0.50},{"x":0.5,"y":0.85},{"x":1,"y":1.0}]
  }
}
''';
    final r = AiColorRecipe.fromLlmJson(raw);
    expect(r.curveMaster.first.y, lessThanOrEqualTo(0.14));
    expect(r.curveR.first.y, lessThanOrEqualTo(0.08));
    expect(r.curveG.first.y, lessThanOrEqualTo(0.08));
    expect(r.curveB.first.y, lessThanOrEqualTo(0.08));
    expect(r.exposure, lessThanOrEqualTo(0.30));
    expect(r.curveMaster[2].y, lessThanOrEqualTo(0.72));
  });
}
