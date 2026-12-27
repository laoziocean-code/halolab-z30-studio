import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/core/cull_ai_service.dart';
import 'package:halolab_z30_studio/core/cull_models.dart';

void main() {
  test('parses fenced Vision LLM JSON and applies genre weights', () {
    const raw = '''
```json
{
  "scores": {
    "composition": 88,
    "lighting": 92,
    "color": 85,
    "sharpness": 90,
    "subject": 94,
    "emotion": 96,
    "story": 70,
    "publish_value": 84
  },
  "review": "光影层次很好，眼神自然。",
  "lr_advice": {
    "style": "胶片清新",
    "exposure": 0.35,
    "highlights": -25,
    "shadows": 30,
    "temperature": 12,
    "hsl": "橙色明度 +10",
    "explanation": "提亮肤色并保留高光细节"
  },
  "category": "人像",
  "publish": {
    "best_platform": "小红书",
    "title": "窗边柔光瞬间",
    "description": "自然光下的安静人像",
    "tags": ["人像", "胶片感"]
  },
  "portrait": {
    "expression": "放松自然",
    "eyes": "有神",
    "pose": "舒展",
    "background": "干净",
    "skin": "通透"
  }
}
```
''';
    final ai = CullAiService.parseAnalysis(raw, modelLabel: 'test', tokensUsed: 320);
    expect(ai.category, '人像');
    expect(ai.portrait, isNotNull);
    expect(ai.portrait!.eyes, '有神');
    expect(ai.lrAdvice.style, '胶片清新');
    expect(ai.lrAdvice.nonZeroParams.length, 4);

    final portraitScore = ai.weightedTotal(CullGenrePreset.portrait);
    final streetScore = ai.weightedTotal(CullGenrePreset.street);
    expect(portraitScore, greaterThan(streetScore));

    final recipe = ai.lrAdvice.toColorRecipe(photoName: 'DSC_0001.JPG');
    expect(recipe.source, contains('DSC_0001.JPG'));
    expect(recipe.exposure, greaterThan(0));
  });

  test('RAW exempt from blur & underexposure auto-reject, HDR bracket protected', () {
    final nef = CullEntry(name: 'DSC_0010.NEF', path: 'C:/DSC_0010.NEF')
      ..analyzed = true
      ..sharpness = 2
      ..shadowClipPct = 60
      ..meanLuma = 20
      ..phash = 100
      ..nimaScore100 = 70;

    final h1 = CullEntry(name: 'HDR_1.JPG', path: 'C:/HDR_1.JPG')
      ..analyzed = true
      ..sharpness = 200
      ..phash = 0x1111
      ..exif = const CullExifInfo(datetime: '2026:12:27 10:00:00', evBias: -2.0);
    final h2 = CullEntry(name: 'HDR_2.JPG', path: 'C:/HDR_2.JPG')
      ..analyzed = true
      ..sharpness = 210
      ..phash = 0x1113
      ..exif = const CullExifInfo(datetime: '2026:12:27 10:00:01', evBias: 0.0);
    final h3 = CullEntry(name: 'HDR_3.JPG', path: 'C:/HDR_3.JPG')
      ..analyzed = true
      ..sharpness = 190
      ..phash = 0x1117
      ..exif = const CullExifInfo(datetime: '2026:12:27 10:00:02', evBias: 2.0);

    final sum = evaluateAndGroupEntries([nef, h1, h2, h3], CullRunConfig());
    expect(nef.isBlurry, isFalse);
    expect(nef.isUnderexposed, isFalse);
    expect(nef.pick, isNot(CullPickState.reject));
    expect(sum.protectedGroupCount, 1);
    expect(h1.protectedGroupType, 'HDR');
    expect(h2.protectedGroupType, 'HDR');
    expect(h3.protectedGroupType, 'HDR');
  });

  test('dual-factor burst dedup keeps sharpest frame and writes rationale', () {
    final a = CullEntry(name: 'B1.JPG', path: 'C:/B1.JPG')
      ..analyzed = true
      ..sharpness = 150
      ..phash = 0xAAAA
      ..nimaScore100 = 60
      ..exif = const CullExifInfo(datetime: '2026:12:27 12:00:00');
    final b = CullEntry(name: 'B2.JPG', path: 'C:/B2.JPG')
      ..analyzed = true
      ..sharpness = 320
      ..phash = 0xAAAB
      ..nimaScore100 = 78
      ..exif = const CullExifInfo(datetime: '2026:12:27 12:00:01');

    final sum = evaluateAndGroupEntries([a, b], CullRunConfig());
    expect(sum.dupGroupCount, 1);
    expect(b.isDupKeeper, isTrue);
    expect(a.isDupRejected, isTrue);
    expect(a.pick, CullPickState.reject);
    expect(a.decisionReason, contains('B2.JPG'));
  });

  test('score-only mode skips auto pick/reject and low score never enters featured', () {
    final low = CullEntry(name: 'LOW.JPG', path: 'C:/LOW.JPG')
      ..analyzed = true
      ..sharpness = 200
      ..phash = 0x5555
      ..nimaScore100 = 42;
    evaluateAndGroupEntries([low], CullRunConfig(strictness: CullStrictness.balanced));
    expect(low.isTopPick, isFalse);

    evaluateAndGroupEntries([low], CullRunConfig(strictness: CullStrictness.scoreOnly));
    expect(low.pick, CullPickState.none);
    expect(low.decisionReason, contains('仅评分'));
  });
}
