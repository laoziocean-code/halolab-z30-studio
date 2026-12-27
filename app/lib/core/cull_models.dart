import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'ai_color_recipe.dart';
import 'native_core.dart';

/// User-facing keep/maybe/reject bucket aligned with Lightroom & PixCull workflows.
enum CullPickState { none, pick, maybe, reject }

/// Dedup aggressiveness (5 levels + off, aligned with ai-photo-manager).
enum CullDedupLevel {
  off('关闭', null, '仅做完全重复（MD5）去重'),
  strictest('极严', 3, '仅合并几乎完全相同的画面'),
  strict('严格', 5, '合并极近连拍'),
  standard('标准', 8, '平衡推荐，适合日常扫街与人像'),
  loose('宽松', 12, '合并同机位微调构图'),
  loosest('极宽', 18, '激进去重，只留最具代表性的一张');

  const CullDedupLevel(this.label, this.phashThreshold, this.desc);
  final String label;
  final int? phashThreshold;
  final String desc;
}

/// Overall technical & aesthetic culling strictness (score-threshold based, no forced Top-N).
enum CullStrictness {
  relaxed('宽松', 0.25, 18.0, 42.0, 0.35, 68.0, 58.0, '尽量少淘汰，≥68 分进精选，适合家庭与纪念记录'),
  balanced('标准', 0.38, 12.0, 35.0, 0.45, 75.0, 66.0, '默认推荐，剔除糊片/闭眼/严重过曝，≥75 分进精选'),
  master('大师', 0.58, 7.0, 26.0, 0.55, 82.0, 72.0, '严控锐度与眼神，≥82 分（A+/S）进精选'),
  scoreOnly('仅评分', 0.38, 12.0, 35.0, 0.45, 80.0, 65.0, '只打分并标注问题标签，不自动标淘汰/保留，完全交给你决定');

  const CullStrictness(
    this.label,
    this.blurRatio,
    this.hiClipCutoff,
    this.loClipCutoff,
    this.closedEyeCutoff,
    this.pickScoreCutoff,
    this.maybeScoreCutoff,
    this.desc,
  );
  final String label;
  final double blurRatio;
  final double hiClipCutoff;
  final double loClipCutoff;
  final double closedEyeCutoff;
  final double pickScoreCutoff;
  final double maybeScoreCutoff;
  final String desc;
}

/// 8-dimension scoring keys matching ai-photo-manager.
const List<({String key, String label})> kCullScoreDims = [
  (key: 'composition', label: '构图'),
  (key: 'lighting', label: '光影'),
  (key: 'color', label: '色彩'),
  (key: 'sharpness', label: '清晰度'),
  (key: 'subject', label: '主体'),
  (key: 'emotion', label: '情绪'),
  (key: 'story', label: '故事感'),
  (key: 'publish_value', label: '发布价值'),
];

/// Genre-specific 8-dimension weight presets (inspired by PixCull rubrics).
enum CullGenrePreset {
  balanced('均衡', {
    'composition': 0.15,
    'lighting': 0.15,
    'color': 0.13,
    'sharpness': 0.12,
    'subject': 0.13,
    'emotion': 0.12,
    'story': 0.10,
    'publish_value': 0.10,
  }),
  portrait('人像', {
    'composition': 0.12,
    'lighting': 0.15,
    'color': 0.12,
    'sharpness': 0.14,
    'subject': 0.16,
    'emotion': 0.17,
    'story': 0.06,
    'publish_value': 0.08,
  }),
  landscape('风光', {
    'composition': 0.20,
    'lighting': 0.22,
    'color': 0.18,
    'sharpness': 0.14,
    'subject': 0.08,
    'emotion': 0.06,
    'story': 0.05,
    'publish_value': 0.07,
  }),
  street('扫街纪实', {
    'composition': 0.16,
    'lighting': 0.12,
    'color': 0.08,
    'sharpness': 0.08,
    'subject': 0.12,
    'emotion': 0.16,
    'story': 0.20,
    'publish_value': 0.08,
  }),
  night('星空夜景', {
    'composition': 0.16,
    'lighting': 0.22,
    'color': 0.16,
    'sharpness': 0.16,
    'subject': 0.10,
    'emotion': 0.06,
    'story': 0.06,
    'publish_value': 0.08,
  });

  const CullGenrePreset(this.label, this.weights);
  final String label;
  final Map<String, double> weights;

  double computeWeightedScore(Map<String, double> scores) {
    var total = 0.0;
    for (final d in kCullScoreDims) {
      final w = weights[d.key] ?? 0.125;
      final v = (scores[d.key] ?? 0.0).clamp(0.0, 100.0);
      total += v * w;
    }
    return (total * 100).round() / 100.0;
  }
}

String cullGradeOf(double score) {
  if (score >= 90) return 'S';
  if (score >= 80) return 'A';
  if (score >= 70) return 'B';
  if (score >= 60) return 'C';
  return 'D';
}

class CullExifInfo {
  const CullExifInfo({
    this.make,
    this.model,
    this.datetime,
    this.width,
    this.height,
    this.orientation,
    this.aperture,
    this.shutterS,
    this.iso,
    this.focalMm,
    this.focal35mm,
    this.evBias,
    this.afX,
    this.afY,
    this.afSource,
  });

  final String? make;
  final String? model;
  final String? datetime;
  final int? width;
  final int? height;
  final int? orientation;
  final double? aperture;
  final double? shutterS;
  final int? iso;
  final double? focalMm;
  final int? focal35mm;
  final double? evBias;
  final double? afX;
  final double? afY;
  final String? afSource;

  bool get hasAfPoint => afX != null && afY != null;

  DateTime? get parsedDateTime {
    final s = datetime?.trim();
    if (s == null || s.isEmpty) return null;
    final m = RegExp(r'(\d{4})[:\-](\d{2})[:\-](\d{2})\s+(\d{2}):(\d{2}):(\d{2})').firstMatch(s);
    if (m == null) return null;
    return DateTime(
      int.parse(m.group(1)!),
      int.parse(m.group(2)!),
      int.parse(m.group(3)!),
      int.parse(m.group(4)!),
      int.parse(m.group(5)!),
      int.parse(m.group(6)!),
    );
  }

  String get shutterLabel {
    final s = shutterS;
    if (s == null || s <= 0) return '';
    if (s >= 1.0) return '${s.toStringAsFixed(s % 1 == 0 ? 0 : 1)}s';
    final denom = (1.0 / s).round();
    return '1/${denom}s';
  }

  String get compactLine {
    final parts = <String>[];
    if (focal35mm != null) {
      parts.add('${focal35mm}mm');
    } else if (focalMm != null) {
      parts.add('${focalMm!.round()}mm');
    }
    if (aperture != null) parts.add('f/${aperture!.toStringAsFixed(aperture! % 1 == 0 ? 0 : 1)}');
    if (shutterLabel.isNotEmpty) parts.add(shutterLabel);
    if (iso != null) parts.add('ISO $iso');
    if (evBias != null && evBias!.abs() >= 0.05) {
      final sign = evBias! > 0 ? '+' : '';
      parts.add('$sign${evBias!.toStringAsFixed(1)}EV');
    }
    return parts.join(' · ');
  }

  Map<String, String> toDisplayMap() {
    final m = <String, String>{};
    if (model != null && model!.isNotEmpty) m['相机'] = model!;
    if (focal35mm != null) {
      m['焦距'] = '${focal35mm}mm (等效)';
    } else if (focalMm != null) {
      m['焦距'] = '${focalMm!.toStringAsFixed(0)}mm';
    }
    if (aperture != null) m['光圈'] = 'f/${aperture!.toStringAsFixed(1)}';
    if (shutterLabel.isNotEmpty) m['快门'] = shutterLabel;
    if (iso != null) m['ISO'] = '$iso';
    if (evBias != null && evBias!.abs() >= 0.05) {
      m['曝光补偿'] = '${evBias! > 0 ? '+' : ''}${evBias!.toStringAsFixed(1)} EV';
    }
    if (width != null && height != null) m['分辨率'] = '$width×$height';
    if (datetime != null && datetime!.isNotEmpty) m['拍摄时间'] = datetime!;
    if (hasAfPoint) {
      m['对焦点'] = '(${(afX! * 100).round()}%, ${(afY! * 100).round()}%)${afSource != null ? ' · $afSource' : ''}';
    }
    return m;
  }

  factory CullExifInfo.fromJson(Map<String, dynamic> j) => CullExifInfo(
        make: j['make'] as String?,
        model: j['model'] as String?,
        datetime: j['datetime'] as String?,
        width: (j['width'] as num?)?.toInt(),
        height: (j['height'] as num?)?.toInt(),
        orientation: (j['orientation'] as num?)?.toInt(),
        aperture: (j['aperture'] as num?)?.toDouble(),
        shutterS: (j['shutter_s'] as num?)?.toDouble(),
        iso: (j['iso'] as num?)?.toInt(),
        focalMm: (j['focal_mm'] as num?)?.toDouble(),
        focal35mm: (j['focal_35mm'] as num?)?.toInt(),
        evBias: (j['ev_bias'] as num?)?.toDouble(),
        afX: (j['af_x'] as num?)?.toDouble(),
        afY: (j['af_y'] as num?)?.toDouble(),
        afSource: j['af_source'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'make': make,
        'model': model,
        'datetime': datetime,
        'width': width,
        'height': height,
        'orientation': orientation,
        'aperture': aperture,
        'shutter_s': shutterS,
        'iso': iso,
        'focal_mm': focalMm,
        'focal_35mm': focal35mm,
        'ev_bias': evBias,
        'af_x': afX,
        'af_y': afY,
        'af_source': afSource,
      };
}

class CullLrAdvice {
  const CullLrAdvice({
    this.style = '',
    this.exposure = 0,
    this.highlights = 0,
    this.shadows = 0,
    this.temperature = 0,
    this.hsl = '',
    this.explanation = '',
  });

  final String style;
  final double exposure;
  final int highlights;
  final int shadows;
  final int temperature;
  final String hsl;
  final String explanation;

  bool get hasContent =>
      style.isNotEmpty ||
      exposure.abs() > 0.01 ||
      highlights != 0 ||
      shadows != 0 ||
      temperature != 0 ||
      hsl.isNotEmpty ||
      explanation.isNotEmpty;

  List<({String label, String value})> get nonZeroParams {
    final out = <({String label, String value})>[];
    if (exposure.abs() > 0.01) {
      out.add((label: '曝光度', value: '${exposure >= 0 ? '+' : ''}${exposure.toStringAsFixed(2)}'));
    }
    if (highlights != 0) {
      out.add((label: '高光', value: '${highlights >= 0 ? '+' : ''}$highlights'));
    }
    if (shadows != 0) {
      out.add((label: '阴影', value: '${shadows >= 0 ? '+' : ''}$shadows'));
    }
    if (temperature != 0) {
      out.add((label: '色温', value: '${temperature >= 0 ? '+' : ''}$temperature'));
    }
    return out;
  }

  String get copyText {
    final lines = <String>[];
    if (style.isNotEmpty) lines.add('风格：$style');
    for (final p in nonZeroParams) {
      lines.add('${p.label} ${p.value}');
    }
    if (hsl.isNotEmpty) lines.add('HSL/颜色：$hsl');
    return lines.join('\n');
  }

  /// Converts Lightroom advice into an [AiColorRecipe] for direct preview / `.YF4` compilation in Color Studio.
  AiColorRecipe toColorRecipe({required String photoName}) {
    final exp = (exposure / 3.0).clamp(-0.65, 0.65);
    final temp = (temperature / 110.0).clamp(-0.65, 0.65);
    final hiLift = (-highlights / 420.0).clamp(-0.18, 0.18);
    final shLift = (shadows / 420.0).clamp(-0.18, 0.18);
    final contrast = ((highlights < 0 && shadows > 0) ? -0.10 : (highlights > 15 ? 0.12 : 0.04)).clamp(-0.4, 0.4);
    final curve = <CurveNode>[
      const CurveNode(0.0, 0.0),
      CurveNode(0.25, (0.25 + shLift).clamp(0.08, 0.45)),
      const CurveNode(0.5, 0.5),
      CurveNode(0.75, (0.75 - hiLift).clamp(0.55, 0.92)),
      const CurveNode(1.0, 1.0),
    ];
    final safeName = AiColorRecipe.suggestEnglishName(
      temperature: temp,
      saturation: style.contains('黑白') ? -0.9 : (style.contains('胶片') ? 0.08 : 0.0),
      contrast: contrast,
    );
    return AiColorRecipe(
      id: 'cull_${DateTime.now().microsecondsSinceEpoch}',
      name: style.isNotEmpty ? AiColorRecipe.sanitizeCameraName(style, fallback: safeName) : safeName,
      source: '暗房 AI · $photoName',
      analysis: explanation.isNotEmpty ? explanation : (style.isNotEmpty ? '来自 AI 评片建议：$style' : '由暗房筛图 Lightroom 参数转换'),
      exposure: exp,
      contrast: contrast,
      saturation: style.contains('黑白') ? -0.9 : (style.contains('浓郁') ? 0.18 : 0.0),
      temperature: temp,
      curveMaster: curve,
      shootingTips: explanation.isNotEmpty ? explanation : '',
    );
  }

  factory CullLrAdvice.fromJson(Map<String, dynamic> j) => CullLrAdvice(
        style: (j['style'] ?? '').toString().trim(),
        exposure: _toDouble(j['exposure']).clamp(-3.0, 3.0),
        highlights: _toInt(j['highlights']).clamp(-100, 100),
        shadows: _toInt(j['shadows']).clamp(-100, 100),
        temperature: _toInt(j['temperature']).clamp(-100, 100),
        hsl: (j['hsl'] ?? '').toString().trim(),
        explanation: (j['explanation'] ?? '').toString().trim(),
      );

  Map<String, dynamic> toJson() => {
        'style': style,
        'exposure': exposure,
        'highlights': highlights,
        'shadows': shadows,
        'temperature': temperature,
        'hsl': hsl,
        'explanation': explanation,
      };
}

class CullPublishAdvice {
  const CullPublishAdvice({
    this.bestPlatform = '',
    this.title = '',
    this.description = '',
    this.tags = const [],
  });

  final String bestPlatform;
  final String title;
  final String description;
  final List<String> tags;

  bool get hasContent => bestPlatform.isNotEmpty || title.isNotEmpty || description.isNotEmpty || tags.isNotEmpty;

  String get copyText {
    final lines = <String>[];
    if (title.isNotEmpty) lines.add(title);
    if (description.isNotEmpty) lines.add(description);
    if (tags.isNotEmpty) lines.add(tags.map((t) => t.startsWith('#') ? t : '#$t').join(' '));
    return lines.join('\n');
  }

  factory CullPublishAdvice.fromJson(Map<String, dynamic> j) => CullPublishAdvice(
        bestPlatform: (j['best_platform'] ?? '').toString().trim(),
        title: (j['title'] ?? '').toString().trim(),
        description: (j['description'] ?? '').toString().trim(),
        tags: j['tags'] is List
            ? (j['tags'] as List).map((e) => e.toString().trim()).where((e) => e.isNotEmpty).take(8).toList()
            : const [],
      );

  Map<String, dynamic> toJson() => {
        'best_platform': bestPlatform,
        'title': title,
        'description': description,
        'tags': tags,
      };
}

class CullPortraitAdvice {
  const CullPortraitAdvice({
    this.expression = '',
    this.eyes = '',
    this.pose = '',
    this.background = '',
    this.skin = '',
  });

  final String expression;
  final String eyes;
  final String pose;
  final String background;
  final String skin;

  bool get hasContent =>
      expression.isNotEmpty || eyes.isNotEmpty || pose.isNotEmpty || background.isNotEmpty || skin.isNotEmpty;

  factory CullPortraitAdvice.fromJson(Map<String, dynamic> j) => CullPortraitAdvice(
        expression: (j['expression'] ?? '').toString().trim(),
        eyes: (j['eyes'] ?? '').toString().trim(),
        pose: (j['pose'] ?? '').toString().trim(),
        background: (j['background'] ?? '').toString().trim(),
        skin: (j['skin'] ?? '').toString().trim(),
      );

  Map<String, dynamic> toJson() => {
        'expression': expression,
        'eyes': eyes,
        'pose': pose,
        'background': background,
        'skin': skin,
      };
}

class CullAiAnalysis {
  const CullAiAnalysis({
    required this.scores,
    required this.review,
    required this.lrAdvice,
    required this.category,
    required this.publish,
    this.portrait,
    this.modelLabel = '',
    this.tokensUsed = 0,
  });

  final Map<String, double> scores;
  final String review;
  final CullLrAdvice lrAdvice;
  final String category;
  final CullPublishAdvice publish;
  final CullPortraitAdvice? portrait;
  final String modelLabel;
  final int tokensUsed;

  double weightedTotal(CullGenrePreset genre) => genre.computeWeightedScore(scores);

  factory CullAiAnalysis.fromJson(Map<String, dynamic> j) {
    final sRaw = j['scores'];
    final scores = <String, double>{};
    if (sRaw is Map) {
      for (final d in kCullScoreDims) {
        scores[d.key] = _toDouble(sRaw[d.key]).clamp(0.0, 100.0);
      }
    }
    return CullAiAnalysis(
      scores: scores,
      review: (j['review'] ?? '').toString().trim(),
      lrAdvice: j['lr_advice'] is Map<String, dynamic>
          ? CullLrAdvice.fromJson(j['lr_advice'] as Map<String, dynamic>)
          : const CullLrAdvice(),
      category: (j['category'] ?? '其他').toString().trim(),
      publish: j['publish'] is Map<String, dynamic>
          ? CullPublishAdvice.fromJson(j['publish'] as Map<String, dynamic>)
          : const CullPublishAdvice(),
      portrait: j['portrait'] is Map<String, dynamic>
          ? CullPortraitAdvice.fromJson(j['portrait'] as Map<String, dynamic>)
          : null,
      modelLabel: (j['model_label'] ?? '').toString(),
      tokensUsed: _toInt(j['tokens_used']),
    );
  }

  Map<String, dynamic> toJson() => {
        'scores': scores,
        'review': review,
        'lr_advice': lrAdvice.toJson(),
        'category': category,
        'publish': publish.toJson(),
        'portrait': portrait?.toJson(),
        'model_label': modelLabel,
        'tokens_used': tokensUsed,
      };
}

class CullEntry {
  CullEntry({
    required this.name,
    required this.path,
    this.relPath = '',
    this.fileSize = 0,
    this.mtimeMs = 0,
  });

  final String name;
  final String path;
  final String relPath;
  int fileSize;
  int mtimeMs;

  int rating = 0;
  CullPickState pick = CullPickState.none;
  Uint8List? cachedPreview;
  Uint8List? thumbBytes;

  // Stage 1: Rust + EXIF local metrics
  bool analyzed = false;
  String? md5;
  int? dhash;
  int? phash;
  double sharpness = 0;
  double afSharpness = 0;
  double highlightClipPct = 0;
  double shadowClipPct = 0;
  double meanLuma = 0;
  CullExifInfo? exif;

  // Stage 2: Local ONNX eye / face
  int faceCount = 0;
  double minOpenProb = -1;
  bool hasClosedEye = false;

  // Stage 3: Local ONNX NIMA aesthetic
  double? nimaMean10;
  double? nimaStd10;
  double? nimaScore100;

  // Stage 4: Vision LLM 8-dim analysis
  CullAiAnalysis? ai;

  // Derived flags & grouping
  bool isBlurry = false;
  bool isOverexposed = false;
  bool isUnderexposed = false;
  bool isLowRes = false;
  bool isDamaged = false;
  bool isExactDup = false;
  int? dupGroupId;
  bool isDupKeeper = false;
  String? dupOfName;
  String? protectedGroupType; // 'HDR' | 'PANO' | null
  int? protectedGroupId;
  String rejectReason = '';
  String decisionReason = '';
  double localScore = 0;
  double finalScore = 0;
  bool isTopPick = false;

  bool get isNef => path.toLowerCase().endsWith('.nef');
  bool get isRaw => isNef || path.toLowerCase().endsWith('.dng') || path.toLowerCase().endsWith('.cr2') || path.toLowerCase().endsWith('.arw');
  bool get isDupRejected => dupGroupId != null && !isDupKeeper && protectedGroupType == null;
  bool get isProtected => protectedGroupType != null;
  bool get isAiScored => ai != null;
  String get grade => cullGradeOf(finalScore);
  String get cacheKey => '$fileSize:$mtimeMs:${md5 ?? name}';

  Map<String, dynamic> toCacheJson() => {
        'fileSize': fileSize,
        'mtimeMs': mtimeMs,
        'md5': md5,
        'dhash': dhash?.toString(),
        'phash': phash?.toString(),
        'sharpness': sharpness,
        'afSharpness': afSharpness,
        'highlightClipPct': highlightClipPct,
        'shadowClipPct': shadowClipPct,
        'meanLuma': meanLuma,
        'exif': exif?.toJson(),
        'faceCount': faceCount,
        'minOpenProb': minOpenProb,
        'hasClosedEye': hasClosedEye,
        'nimaMean10': nimaMean10,
        'nimaStd10': nimaStd10,
        'nimaScore100': nimaScore100,
        'ai': ai?.toJson(),
        'rating': rating,
      };

  void applyCacheJson(Map<String, dynamic> j) {
    md5 = j['md5'] as String?;
    final dh = j['dhash'] as String?;
    final ph = j['phash'] as String?;
    dhash = dh != null ? int.tryParse(dh) : null;
    phash = ph != null ? int.tryParse(ph) : null;
    sharpness = _toDouble(j['sharpness']);
    afSharpness = _toDouble(j['afSharpness']);
    highlightClipPct = _toDouble(j['highlightClipPct']);
    shadowClipPct = _toDouble(j['shadowClipPct']);
    meanLuma = _toDouble(j['meanLuma']);
    if (j['exif'] is Map<String, dynamic>) {
      exif = CullExifInfo.fromJson(j['exif'] as Map<String, dynamic>);
    }
    faceCount = _toInt(j['faceCount']);
    minOpenProb = j['minOpenProb'] is num ? (j['minOpenProb'] as num).toDouble() : -1;
    hasClosedEye = j['hasClosedEye'] == true;
    nimaMean10 = (j['nimaMean10'] as num?)?.toDouble();
    nimaStd10 = (j['nimaStd10'] as num?)?.toDouble();
    nimaScore100 = (j['nimaScore100'] as num?)?.toDouble();
    if (j['ai'] is Map<String, dynamic>) {
      ai = CullAiAnalysis.fromJson(j['ai'] as Map<String, dynamic>);
    }
    rating = _toInt(j['rating']).clamp(0, 5);
    analyzed = dhash != null || phash != null || md5 != null;
  }
}

class CullRunConfig {
  CullRunConfig({
    this.recursive = false,
    this.dedupLevel = CullDedupLevel.standard,
    this.strictness = CullStrictness.balanced,
    this.genre = CullGenrePreset.balanced,
    this.enableEye = true,
    this.enableNima = true,
    this.enableAiVision = false,
    this.aiOnlyPassedLocal = true,
    this.aiConcurrency = 1,
    this.burstWindowSeconds = 8,
    this.protectHdrPano = true,
  });

  bool recursive;
  CullDedupLevel dedupLevel;
  CullStrictness strictness;
  CullGenrePreset genre;
  bool enableEye;
  bool enableNima;
  bool enableAiVision;
  bool aiOnlyPassedLocal;
  int aiConcurrency;
  int burstWindowSeconds;
  bool protectHdrPano;
}

class CullGroupingSummary {
  const CullGroupingSummary({
    required this.dupGroupCount,
    required this.dupRejectedCount,
    required this.exactDupCount,
    required this.protectedGroupCount,
    required this.blurCount,
    required this.closedEyeCount,
    required this.exposureRejectCount,
    required this.candidateCount,
    required this.topPickCount,
  });

  final int dupGroupCount;
  final int dupRejectedCount;
  final int exactDupCount;
  final int protectedGroupCount;
  final int blurCount;
  final int closedEyeCount;
  final int exposureRejectCount;
  final int candidateCount;
  final int topPickCount;
}

/// Runs the complete local classification, dual-factor burst clustering (EXIF time window + pHash),
/// HDR/Panorama sequence protection, weighted scoring, and human-readable Keep/Maybe/Cull rationale.
CullGroupingSummary evaluateAndGroupEntries(List<CullEntry> entries, CullRunConfig cfg) {
  final analyzed = entries.where((e) => e.analyzed).toList();
  final sharpVals = analyzed.map((e) => e.sharpness).where((v) => v > 0).toList()..sort();
  final medianSharp = sharpVals.isEmpty ? 0.0 : sharpVals[sharpVals.length ~/ 2];
  final maxSharp = sharpVals.isEmpty ? 1.0 : sharpVals.last.clamp(1.0, 1e9);
  final blurCutoff = (medianSharp * cfg.strictness.blurRatio).clamp(8.0, 260.0);

  // Reset derived flags
  for (final e in entries) {
    e.isBlurry = false;
    e.isOverexposed = false;
    e.isUnderexposed = false;
    e.isLowRes = false;
    e.isExactDup = false;
    e.dupGroupId = null;
    e.isDupKeeper = false;
    e.dupOfName = null;
    e.protectedGroupType = null;
    e.protectedGroupId = null;
    e.rejectReason = '';
    e.decisionReason = '';
    e.isTopPick = false;
    e.localScore = 0;
    e.finalScore = 0;
  }

  // 1. Technical quality flags (RAW exempt from blur & underexposure auto-reject per ai-photo-manager).
  for (final e in analyzed) {
    e.hasClosedEye = e.faceCount > 0 && e.minOpenProb >= 0.0 && e.minOpenProb < cfg.strictness.closedEyeCutoff;
    final rawExempt = e.isRaw;
    e.isBlurry = !rawExempt && e.sharpness < blurCutoff;
    e.isOverexposed = !rawExempt && e.highlightClipPct >= cfg.strictness.hiClipCutoff;
    e.isUnderexposed = !rawExempt && e.shadowClipPct >= cfg.strictness.loClipCutoff && e.meanLuma < 38.0;
    final w = e.exif?.width;
    final h = e.exif?.height;
    if (!e.isRaw && w != null && h != null && w > 0 && h > 0) {
      final minSide = math.min(w, h);
      final mp = (w * h) / 1000000.0;
      e.isLowRes = minSide < 800 || mp < 0.5;
    }

    // Normalized local score (0..100) blending sharpness + AF point + NIMA aesthetic + exposure health.
    final sharpNorm = (math.sqrt(e.sharpness / maxSharp) * 100.0).clamp(0.0, 100.0);
    final expPenalty = (e.highlightClipPct >= cfg.strictness.hiClipCutoff ? 18.0 : 0.0) +
        (e.shadowClipPct >= cfg.strictness.loClipCutoff ? 12.0 : 0.0);
    final nimaPart = e.nimaScore100;
    var s = nimaPart != null ? (nimaPart * 0.62 + sharpNorm * 0.38) : (sharpNorm * 0.85 + 10.0);
    if (e.hasClosedEye) s *= 0.35;
    if (e.isBlurry) s *= 0.55;
    s = (s - (e.isRaw ? expPenalty * 0.25 : expPenalty)).clamp(0.0, 100.0);
    e.localScore = (s * 100).round() / 100.0;
    e.finalScore = e.ai != null ? e.ai!.weightedTotal(cfg.genre) : e.localScore;
  }

  // 2. HDR exposure-bracket & Panorama protection (inspired by Facet).
  var protSeq = 0;
  if (cfg.protectHdrPano) {
    final withTime = entries.where((e) => e.exif?.parsedDateTime != null).toList()
      ..sort((a, b) => a.exif!.parsedDateTime!.compareTo(b.exif!.parsedDateTime!));
    var i = 0;
    while (i < withTime.length) {
      final cluster = <CullEntry>[withTime[i]];
      var j = i + 1;
      while (j < withTime.length) {
        final dt = withTime[j].exif!.parsedDateTime!.difference(cluster.last.exif!.parsedDateTime!).inSeconds.abs();
        if (dt <= 4) {
          cluster.add(withTime[j]);
          j++;
        } else {
          break;
        }
      }
      if (cluster.length >= 3) {
        final evs = cluster.map((e) => e.exif?.evBias).whereType<double>().toSet();
        final focals = cluster.map((e) => e.exif?.focalMm?.round()).whereType<int>().toSet();
        final ph0 = cluster.first.phash ?? cluster.first.dhash;
        final ph1 = cluster.last.phash ?? cluster.last.dhash;
        final spanDist = (ph0 != null && ph1 != null) ? Z30NativeCore.hammingDistance(ph0, ph1) : 99;
        if (evs.length >= 3 || (evs.length >= 2 && spanDist <= 18)) {
          protSeq++;
          for (final c in cluster) {
            c.protectedGroupType = 'HDR';
            c.protectedGroupId = protSeq;
          }
        } else if (focals.length <= 1 && spanDist >= 10 && spanDist <= 34) {
          // Sequential shots with identical focal length & moderate horizontal shift → likely Panorama.
          protSeq++;
          for (final c in cluster) {
            c.protectedGroupType = 'PANO';
            c.protectedGroupId = protSeq;
          }
        }
      }
      i = j;
    }
  }

  // 3. Exact duplicate detection via MD5 (always active even when similar dedup is off).
  var groupSeq = 0;
  var exactDupCount = 0;
  var dupRejectedCount = 0;
  final byMd5 = <String, List<CullEntry>>{};
  for (final e in analyzed) {
    final m = e.md5;
    if (m == null || m.isEmpty) continue;
    byMd5.putIfAbsent(m, () => []).add(e);
  }
  for (final grp in byMd5.values) {
    if (grp.length < 2) continue;
    groupSeq++;
    grp.sort((a, b) => b.finalScore.compareTo(a.finalScore));
    final keeper = grp.first;
    keeper.dupGroupId = groupSeq;
    keeper.isDupKeeper = true;
    for (final other in grp.skip(1)) {
      other.dupGroupId = groupSeq;
      other.isExactDup = true;
      other.dupOfName = keeper.name;
      other.rejectReason = '完全重复（MD5 相同）';
      exactDupCount++;
      dupRejectedCount++;
    }
  }

  // 4. Dual-factor near-duplicate / burst clustering (pHash + optional EXIF time window).
  final phThresh = cfg.dedupLevel.phashThreshold;
  if (phThresh != null) {
    final visited = <CullEntry>{};
    for (var i = 0; i < analyzed.length; i++) {
      final a = analyzed[i];
      if (visited.contains(a) || a.isExactDup || a.isProtected) continue;
      final ha = a.phash ?? a.dhash;
      if (ha == null) continue;
      final members = <CullEntry>[a];
      visited.add(a);
      final ta = a.exif?.parsedDateTime;
      for (var j = i + 1; j < analyzed.length; j++) {
        final b = analyzed[j];
        if (visited.contains(b) || b.isExactDup || b.isProtected) continue;
        final hb = b.phash ?? b.dhash;
        if (hb == null) continue;
        final dist = Z30NativeCore.hammingDistance(ha, hb);
        final tb = b.exif?.parsedDateTime;
        final withinBurst = (ta != null && tb != null) && tb.difference(ta).inSeconds.abs() <= cfg.burstWindowSeconds;
        // Slightly widen similarity tolerance inside a real camera burst; tighten for different times to avoid false dedup.
        final effectiveThresh = (ta != null && tb != null)
            ? (withinBurst ? (phThresh + 3) : (phThresh - 2).clamp(2, 16))
            : phThresh;
        if (dist <= effectiveThresh) {
          members.add(b);
          visited.add(b);
        }
      }
      if (members.length > 1) {
        groupSeq++;
        members.sort((x, y) => y.finalScore.compareTo(x.finalScore));
        final keeper = members.first;
        keeper.dupGroupId = groupSeq;
        keeper.isDupKeeper = true;
        for (final other in members.skip(1)) {
          other.dupGroupId = groupSeq;
          other.dupOfName = keeper.name;
          other.rejectReason = '连拍/高度相似（保留 ${keeper.name}）';
          dupRejectedCount++;
        }
      }
    }
  }

  // 5. Assign reject reasons, picks, score-based Featured tier, and one-sentence rationale.
  var blurCount = 0;
  var closedCount = 0;
  var expCount = 0;
  final candidates = <CullEntry>[];
  final scoreOnly = cfg.strictness == CullStrictness.scoreOnly;

  for (final e in analyzed) {
    if (e.hasClosedEye) closedCount++;
    if (e.isBlurry) blurCount++;
    if (e.isOverexposed || e.isUnderexposed) expCount++;

    final scoreTag = e.ai != null
        ? 'AI ${e.finalScore.round()}分(${e.grade})'
        : (e.nimaScore100 != null ? '审美 ${e.nimaScore100!.round()}分' : '锐度 ${e.sharpness.round()}');

    if (scoreOnly) {
      e.pick = CullPickState.none;
      final hints = <String>[];
      if (e.isProtected) hints.add('${e.protectedGroupType} 序列');
      if (e.isExactDup) hints.add('完全重复');
      if (e.isDupRejected && !e.isExactDup) hints.add('相似连拍');
      if (e.hasClosedEye) hints.add('疑似闭眼');
      if (e.isBlurry) hints.add('偏糊');
      if (e.isOverexposed) hints.add('过曝');
      if (e.isUnderexposed) hints.add('欠曝');
      e.rejectReason = hints.join(' / ');
      e.isTopPick = !e.hasClosedEye && !e.isBlurry && e.finalScore >= cfg.strictness.pickScoreCutoff;
      e.decisionReason = hints.isEmpty
          ? '仅评分 · $scoreTag（未自动打标）'
          : '仅评分 · $scoreTag · 提示：${hints.join("、")}';
      if (!e.isDupRejected) candidates.add(e);
      continue;
    }

    if (e.isProtected) {
      e.pick = CullPickState.pick;
      e.decisionReason = e.protectedGroupType == 'HDR'
          ? '保留 · HDR 包围曝光组 #${e.protectedGroupId}（自动保护不误拆）'
          : '保留 · 全景拼接序列 #${e.protectedGroupId}（自动保护不误拆）';
      candidates.add(e);
      continue;
    }

    if (e.isDupRejected) {
      e.pick = CullPickState.reject;
      e.decisionReason = e.isExactDup
          ? '淘汰 · 与 ${e.dupOfName} 完全重复（MD5 相同）'
          : '淘汰 · 相似连拍组 #${e.dupGroupId}，领头最佳帧为 ${e.dupOfName}';
      continue;
    }

    if (e.hasClosedEye) {
      e.pick = CullPickState.reject;
      e.rejectReason = '人物闭眼（睁眼概率 ${(e.minOpenProb * 100).round()}%）';
      e.decisionReason = '淘汰 · 检测到闭眼（睁眼 ${(e.minOpenProb * 100).round()}%）';
      continue;
    }

    if (e.isDamaged) {
      e.pick = CullPickState.reject;
      e.rejectReason = '文件损坏 / 无法解码预览';
      e.decisionReason = '淘汰 · 文件损坏或预览流异常（建议检查原卡/备份）';
      continue;
    }

    if (e.isLowRes && !e.isRaw) {
      e.pick = CullPickState.reject;
      e.rejectReason = '分辨率过低';
      e.decisionReason = '淘汰 · 分辨率低于最低阈值';
      continue;
    }

    if (e.isBlurry) {
      e.pick = CullPickState.reject;
      e.rejectReason = '疑似模糊 / 对焦不实';
      e.decisionReason = '淘汰 · 清晰度偏低（锐度 ${e.sharpness.round()}，疑似糊片）';
      continue;
    }

    if (e.isOverexposed || e.isUnderexposed) {
      e.pick = CullPickState.reject;
      e.rejectReason = e.isOverexposed
          ? '严重过曝（高光溢出 ${e.highlightClipPct.toStringAsFixed(1)}%）'
          : '严重欠曝（暗部死黑 ${e.shadowClipPct.toStringAsFixed(1)}%）';
      e.decisionReason = '淘汰 · ${e.rejectReason}';
      continue;
    }

    candidates.add(e);
    if (e.finalScore >= cfg.strictness.pickScoreCutoff) {
      e.isTopPick = true;
      e.pick = CullPickState.pick;
      e.decisionReason = '精选 · 达到「${cfg.strictness.label}」门槛（$scoreTag）${e.exif?.hasAfPoint == true ? ' · AF 点锐利' : ''}';
    } else if (e.isDupKeeper) {
      e.pick = CullPickState.pick;
      e.decisionReason = '保留 · 连拍组 #${e.dupGroupId} 最佳帧（$scoreTag）';
    } else if (e.isRaw && (e.highlightClipPct >= cfg.strictness.hiClipCutoff || e.shadowClipPct >= cfg.strictness.loClipCutoff)) {
      e.pick = CullPickState.maybe;
      e.decisionReason = '待定 · RAW 已豁免曝光误杀，建议后期拉回（$scoreTag）';
    } else if (e.finalScore >= cfg.strictness.maybeScoreCutoff) {
      e.pick = CullPickState.maybe;
      e.decisionReason = '待定 · 技术达标，可按喜好筛选（$scoreTag）';
    } else {
      e.pick = CullPickState.maybe;
      e.decisionReason = '待定 · 综合分偏低（$scoreTag），未进精选';
    }
  }

  return CullGroupingSummary(
    dupGroupCount: groupSeq,
    dupRejectedCount: dupRejectedCount,
    exactDupCount: exactDupCount,
    protectedGroupCount: protSeq,
    blurCount: blurCount,
    closedEyeCount: closedCount,
    exposureRejectCount: expCount,
    candidateCount: candidates.length,
    topPickCount: candidates.where((e) => e.isTopPick).length,
  );
}

/// Persistent local cull cache under `%APPDATA%\HaloLabZ30Studio\cull_cache\` (never pollutes photo folders).
class CullCacheStore {
  static String get _cacheDir {
    final appData = Platform.environment['APPDATA'] ?? Platform.environment['HOME'] ?? '.';
    return '$appData${Platform.pathSeparator}HaloLabZ30Studio${Platform.pathSeparator}cull_cache';
  }

  static File _cacheFileFor(String dirPath) {
    final key = crypto.sha1.convert(utf8.encode(dirPath.toLowerCase())).toString().substring(0, 16);
    return File('$_cacheDir${Platform.pathSeparator}$key.json');
  }

  static Map<String, Map<String, dynamic>> load(String dirPath) {
    try {
      final f = _cacheFileFor(dirPath);
      if (!f.existsSync()) return {};
      final raw = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      final items = raw['items'];
      if (items is! Map) return {};
      return items.map((k, v) => MapEntry(k.toString(), Map<String, dynamic>.from(v as Map)));
    } catch (_) {
      return {};
    }
  }

  static void save(String dirPath, List<CullEntry> entries) {
    try {
      final f = _cacheFileFor(dirPath);
      f.parent.createSync(recursive: true);
      final items = <String, dynamic>{};
      for (final e in entries) {
        if (!e.analyzed && e.ai == null) continue;
        items[e.path] = e.toCacheJson();
      }
      f.writeAsStringSync(jsonEncode({
        'dir': dirPath,
        'updatedAtMs': DateTime.now().millisecondsSinceEpoch,
        'items': items,
      }));
    } catch (_) {}
  }
}

/// Four-folder archive exporter matching ai-photo-manager: `精选 / 普通 / 废片 / 去重`.
class CullArchiveOptions {
  const CullArchiveOptions({
    required this.outputDir,
    this.archiveAll = true,
    this.keepStructure = false,
    this.autoRename = false,
  });

  final String outputDir;
  final bool archiveAll;
  final bool keepStructure;
  final bool autoRename;
}

class CullArchiveResult {
  const CullArchiveResult({
    required this.outputDir,
    required this.pickCount,
    required this.normalCount,
    required this.wasteCount,
    required this.dupCount,
  });

  final String outputDir;
  final int pickCount;
  final int normalCount;
  final int wasteCount;
  final int dupCount;
}

Future<CullArchiveResult> exportOrganizedArchive(
  List<CullEntry> entries,
  CullArchiveOptions opts,
) async {
  final ranked = entries.where((e) => e.pick != CullPickState.reject && !e.isDupRejected).toList()
    ..sort((a, b) => b.finalScore.compareTo(a.finalScore));
  final picks = ranked.where((e) => e.isTopPick || e.pick == CullPickState.pick).toList();
  final pickSet = picks.toSet();
  final normals = ranked.where((e) => !pickSet.contains(e)).toList();
  final wastes = entries.where((e) => e.pick == CullPickState.reject && !e.isDupRejected).toList();
  final dups = entries.where((e) => e.isDupRejected).toList();

  final groups = <(String, List<CullEntry>, bool)>[
    ('精选', picks, true),
    if (opts.archiveAll) ...[
      ('普通', normals, true),
      ('废片', wastes, false),
      ('去重', dups, false),
    ],
  ];

  String safeName(String s) => s.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_').trim();

  String buildAutoName(CullEntry e, String ext) {
    var trait = e.ai?.category.trim() ?? '';
    if (trait.isEmpty || trait == '其他') {
      final style = e.ai?.lrAdvice.style.trim() ?? '';
      trait = style.isNotEmpty ? safeName(style).substring(0, math.min(8, style.length)) : '照片';
    }
    final dt = e.exif?.parsedDateTime ?? DateTime.fromMillisecondsSinceEpoch(e.mtimeMs > 0 ? e.mtimeMs : DateTime.now().millisecondsSinceEpoch);
    String pad2(int n) => n.toString().padLeft(2, '0');
    final stamp = '${dt.year}-${pad2(dt.month)}-${pad2(dt.day)}_${pad2(dt.hour)}${pad2(dt.minute)}${pad2(dt.second)}';
    return '${safeName(trait)}-$stamp$ext';
  }

  for (final (label, recs, renameable) in groups) {
    final folder = Directory('${opts.outputDir}${Platform.pathSeparator}$label');
    await folder.create(recursive: true);
    final used = <String>{};
    for (var i = 0; i < recs.length; i++) {
      final e = recs[i];
      final src = File(e.path);
      if (!await src.exists()) continue;
      final dot = e.name.lastIndexOf('.');
      final ext = dot > 0 ? e.name.substring(dot).toLowerCase() : '.jpg';
      final sep = Platform.pathSeparator;
      String targetDir = folder.path;
      if (opts.keepStructure && e.relPath.contains(sep)) {
        final sub = e.relPath.substring(0, e.relPath.lastIndexOf(sep));
        if (sub.isNotEmpty) {
          targetDir = '${folder.path}$sep$sub';
          await Directory(targetDir).create(recursive: true);
        }
      }
      var fname = (opts.autoRename && renameable)
          ? buildAutoName(e, ext)
          : (label == '精选' && !opts.keepStructure
              ? 'TOP${(i + 1).toString().padLeft(2, '0')}_${e.name}'
              : e.name);
      if (used.contains(fname.toLowerCase())) {
        final d2 = fname.lastIndexOf('.');
        final stem = d2 > 0 ? fname.substring(0, d2) : fname;
        var k = 2;
        while (used.contains('${stem}_$k$ext'.toLowerCase())) {
          k++;
        }
        fname = '${stem}_$k$ext';
      }
      used.add(fname.toLowerCase());
      final dst = File('$targetDir$sep$fname');
      try {
        await src.copy(dst.path);
        // Copy existing sidecar XMP if present
        final xmpSrc = File('${dot > 0 ? e.path.substring(0, e.path.lastIndexOf('.')) : e.path}.xmp');
        if (await xmpSrc.exists()) {
          final xd = dst.path.lastIndexOf('.');
          await xmpSrc.copy('${xd > 0 ? dst.path.substring(0, xd) : dst.path}.xmp');
        }
      } catch (_) {}
    }
  }

  return CullArchiveResult(
    outputDir: opts.outputDir,
    pickCount: picks.length,
    normalCount: opts.archiveAll ? normals.length : 0,
    wasteCount: opts.archiveAll ? wastes.length : 0,
    dupCount: opts.archiveAll ? dups.length : 0,
  );
}

double _toDouble(dynamic v) {
  if (v is num && v.isFinite) return v.toDouble();
  if (v is String) return double.tryParse(v.trim()) ?? 0.0;
  return 0.0;
}

int _toInt(dynamic v) {
  if (v is num && v.isFinite) return v.round();
  if (v is String) return int.tryParse(v.trim()) ?? 0;
  return 0;
}
