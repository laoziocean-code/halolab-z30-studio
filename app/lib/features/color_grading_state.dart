import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import '../core/ai_color_recipe.dart';
import '../core/native_core.dart';
import '../core/preset_guide.dart';
import 'color_grading_presets.dart';

/// Built-in film LUT catalog item loaded from `assets/presets_library/library_manifest.json`.
class FilmLutItem {
  const FilmLutItem({
    required this.id,
    required this.title,
    required this.category,
    required this.assetPath,
    this.subtitle,
  });

  final String id;
  final String title;
  final String category;
  final String assetPath;
  final String? subtitle;

  PresetGuideInfo get guide => PresetGuide.describe(
        id: id,
        title: title,
        subtitle: subtitle,
        category: category,
        isCloud: false,
      );

  List<int> get swatches => switch (category) {
        'negative' => const [0xFFE9C9A8, 0xFF7FA39B, 0xFF4A5D68],
        'vintage' => const [0xFFC8A17A, 0xFF6B5342, 0xFFE6D5B8],
        'slide' => const [0xFF3E6F9E, 0xFFD97254, 0xFFF2E8D5],
        'portrait' => const [0xFFF4D5C6, 0xFFE1A995, 0xFF9EB5BD],
        'instant' => const [0xFFDCD3C2, 0xFF8CA19D, 0xFF635A52],
        'bw' => const [0xFF1A1B1E, 0xFF737880, 0xFFE6E8EC],
        'cinema' => const [0xFF1B4452, 0xFFD88B4A, 0xFF282E34],
        _ => const [0xFF3A4A58, 0xFF8AA1B0, 0xFFD9CFC1],
      };
}

const List<(String, String)> kFilmCategories = [
  ('all', '全部'),
  ('fav', '收藏'),
  ('negative', '负片'),
  ('vintage', '复古'),
  ('slide', '正片'),
  ('portrait', '人像'),
  ('instant', '拍立得'),
  ('bw', '黑白'),
  ('cinema', '电影'),
];

String filmCategoryLabel(String cat) {
  for (final (k, lbl) in kFilmCategories) {
    if (k == cat) return lbl;
  }
  return cat;
}

/// Normalized bounding box `[x0, y0, x1, y1]` in `[0, 1]` for AI subject masking.
class SubjectMaskBox {
  const SubjectMaskBox({
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
  });

  final double x0;
  final double y0;
  final double x1;
  final double y1;

  Map<String, dynamic> toJson() => {'x0': x0, 'y0': y0, 'x1': x1, 'y1': y1};

  factory SubjectMaskBox.fromJson(Map<String, dynamic> j) => SubjectMaskBox(
        x0: (j['x0'] as num?)?.toDouble() ?? 0.25,
        y0: (j['y0'] as num?)?.toDouble() ?? 0.15,
        x1: (j['x1'] as num?)?.toDouble() ?? 0.75,
        y1: (j['y1'] as num?)?.toDouble() ?? 0.85,
      );
}

bool isCurveModified(List<CurveNode> nodes) =>
    nodes.any((n) => (n.y - n.x).abs() > 0.008);

/// Complete per-photo color grading state (Linear-Light LR controls + 4-ch Curves + Film + AI Subject Mask).
class ColorGradeState {
  const ColorGradeState({
    this.exposure = 0.0,
    this.contrast = 0.0,
    this.highlights = 0.0,
    this.shadows = 0.0,
    this.whites = 0.0,
    this.blacks = 0.0,
    this.temperature = 0.0,
    this.tint = 0.0,
    this.saturation = 0.0,
    this.clarity = 0.0,
    this.dehaze = 0.0,
    this.sharpen = 0.0,
    this.vignette = 0.0,
    this.curveMaster = const [CurveNode(0.0, 0.0), CurveNode(1.0, 1.0)],
    this.curveR = const [CurveNode(0.0, 0.0), CurveNode(1.0, 1.0)],
    this.curveG = const [CurveNode(0.0, 0.0), CurveNode(1.0, 1.0)],
    this.curveB = const [CurveNode(0.0, 0.0), CurveNode(1.0, 1.0)],
    this.hslHue = const [0, 0, 0, 0, 0, 0, 0, 0],
    this.hslSat = const [0, 0, 0, 0, 0, 0, 0, 0],
    this.hslLum = const [0, 0, 0, 0, 0, 0, 0, 0],
    this.gradingHue = const [0, 0, 0],
    this.gradingSat = const [0, 0, 0],
    this.gradingLum = const [0, 0, 0],
    this.gradingBalance = 0.0,
    this.filmLutId,
    this.filmLutTitle,
    this.filmLutAsset,
    this.filmStrength = 0.75,
    this.grainLevel = 0.0,
    this.burnMode = 0,
    this.rotationQuarter = 0,
    this.straightenDeg = 0.0,
    this.flipH = false,
    this.flipV = false,
    this.cropLeft = 0.0,
    this.cropTop = 0.0,
    this.cropRight = 1.0,
    this.cropBottom = 1.0,
    this.cropAspect = 'free',
    this.activeLrPresetId,
    this.lrPresetStrength = 1.0,
    this.subjectBoxes = const [],
    this.subjectLift = 0.0,
    this.subjectWarmth = 0.0,
    this.bgDarken = 0.0,
    this.bgDesaturate = 0.0,
    this.customRecipeOverride,
  });

  final double exposure;
  final double contrast;
  final double highlights;
  final double shadows;
  final double whites;
  final double blacks;
  final double temperature;
  final double tint;
  final double saturation;
  final double clarity;
  final double dehaze;
  final double sharpen;
  final double vignette;
  final List<CurveNode> curveMaster;
  final List<CurveNode> curveR;
  final List<CurveNode> curveG;
  final List<CurveNode> curveB;
  final List<double> hslHue;
  final List<double> hslSat;
  final List<double> hslLum;
  final List<double> gradingHue;
  final List<double> gradingSat;
  final List<double> gradingLum;
  final double gradingBalance;
  final String? filmLutId;
  final String? filmLutTitle;
  final String? filmLutAsset;
  final double filmStrength;
  final double grainLevel;
  final int burnMode;
  final int rotationQuarter;
  final double straightenDeg;
  final bool flipH;
  final bool flipV;
  final double cropLeft;
  final double cropTop;
  final double cropRight;
  final double cropBottom;
  final String cropAspect;
  final String? activeLrPresetId;
  final double lrPresetStrength;
  final List<SubjectMaskBox> subjectBoxes;
  final double subjectLift; // -1..1
  final double subjectWarmth; // -1..1
  final double bgDarken; // -1..1
  final double bgDesaturate; // -1..1
  final AiColorRecipe? customRecipeOverride;

  bool get isBasicModified =>
      exposure.abs() > 1e-3 ||
      contrast.abs() > 1e-3 ||
      highlights.abs() > 1e-3 ||
      shadows.abs() > 1e-3 ||
      whites.abs() > 1e-3 ||
      blacks.abs() > 1e-3 ||
      temperature.abs() > 1e-3 ||
      tint.abs() > 1e-3 ||
      saturation.abs() > 1e-3 ||
      clarity.abs() > 1e-3 ||
      dehaze.abs() > 1e-3 ||
      sharpen > 1e-3 ||
      vignette.abs() > 1e-3;

  bool get isCurvesModified =>
      isCurveModified(curveMaster) ||
      isCurveModified(curveR) ||
      isCurveModified(curveG) ||
      isCurveModified(curveB);

  bool get isCropModified =>
      rotationQuarter % 4 != 0 ||
      straightenDeg.abs() > 0.05 ||
      flipH ||
      flipV ||
      cropLeft > 1e-3 ||
      cropTop > 1e-3 ||
      cropRight < 0.999 ||
      cropBottom < 0.999;

  bool get isHslModified =>
      hslHue.any((v) => v.abs() > 1e-3) ||
      hslSat.any((v) => v.abs() > 1e-3) ||
      hslLum.any((v) => v.abs() > 1e-3);

  bool get isGradingModified =>
      gradingSat.any((v) => v.abs() > 1e-3) ||
      gradingLum.any((v) => v.abs() > 1e-3) ||
      gradingBalance.abs() > 1e-3;

  bool get isFilmModified =>
      (filmLutAsset != null && filmLutAsset!.isNotEmpty && filmStrength > 1e-3) ||
      grainLevel > 1e-3 ||
      burnMode > 0;

  bool get isMaskModified =>
      subjectBoxes.isNotEmpty &&
      (subjectLift.abs() > 1e-3 ||
          subjectWarmth.abs() > 1e-3 ||
          bgDarken.abs() > 1e-3 ||
          bgDesaturate.abs() > 1e-3);

  bool get isIdentity =>
      !isBasicModified &&
      !isCurvesModified &&
      !isCropModified &&
      !isHslModified &&
      !isGradingModified &&
      !isFilmModified &&
      !isMaskModified &&
      customRecipeOverride == null;

  ColorGradeState copyWith({
    double? exposure,
    double? contrast,
    double? highlights,
    double? shadows,
    double? whites,
    double? blacks,
    double? temperature,
    double? tint,
    double? saturation,
    double? clarity,
    double? dehaze,
    double? sharpen,
    double? vignette,
    List<CurveNode>? curveMaster,
    List<CurveNode>? curveR,
    List<CurveNode>? curveG,
    List<CurveNode>? curveB,
    List<double>? hslHue,
    List<double>? hslSat,
    List<double>? hslLum,
    List<double>? gradingHue,
    List<double>? gradingSat,
    List<double>? gradingLum,
    double? gradingBalance,
    Object? filmLutId = _unset,
    Object? filmLutTitle = _unset,
    Object? filmLutAsset = _unset,
    double? filmStrength,
    double? grainLevel,
    int? burnMode,
    int? rotationQuarter,
    double? straightenDeg,
    bool? flipH,
    bool? flipV,
    double? cropLeft,
    double? cropTop,
    double? cropRight,
    double? cropBottom,
    String? cropAspect,
    Object? activeLrPresetId = _unset,
    double? lrPresetStrength,
    List<SubjectMaskBox>? subjectBoxes,
    double? subjectLift,
    double? subjectWarmth,
    double? bgDarken,
    double? bgDesaturate,
    Object? customRecipeOverride = _unset,
  }) =>
      ColorGradeState(
        exposure: exposure ?? this.exposure,
        contrast: contrast ?? this.contrast,
        highlights: highlights ?? this.highlights,
        shadows: shadows ?? this.shadows,
        whites: whites ?? this.whites,
        blacks: blacks ?? this.blacks,
        temperature: temperature ?? this.temperature,
        tint: tint ?? this.tint,
        saturation: saturation ?? this.saturation,
        clarity: clarity ?? this.clarity,
        dehaze: dehaze ?? this.dehaze,
        sharpen: sharpen ?? this.sharpen,
        vignette: vignette ?? this.vignette,
        curveMaster: curveMaster ?? this.curveMaster,
        curveR: curveR ?? this.curveR,
        curveG: curveG ?? this.curveG,
        curveB: curveB ?? this.curveB,
        hslHue: hslHue ?? this.hslHue,
        hslSat: hslSat ?? this.hslSat,
        hslLum: hslLum ?? this.hslLum,
        gradingHue: gradingHue ?? this.gradingHue,
        gradingSat: gradingSat ?? this.gradingSat,
        gradingLum: gradingLum ?? this.gradingLum,
        gradingBalance: gradingBalance ?? this.gradingBalance,
        filmLutId: identical(filmLutId, _unset) ? this.filmLutId : filmLutId as String?,
        filmLutTitle: identical(filmLutTitle, _unset) ? this.filmLutTitle : filmLutTitle as String?,
        filmLutAsset: identical(filmLutAsset, _unset) ? this.filmLutAsset : filmLutAsset as String?,
        filmStrength: filmStrength ?? this.filmStrength,
        grainLevel: grainLevel ?? this.grainLevel,
        burnMode: burnMode ?? this.burnMode,
        rotationQuarter: ((rotationQuarter ?? this.rotationQuarter) % 4 + 4) % 4,
        straightenDeg: (straightenDeg ?? this.straightenDeg).clamp(-15.0, 15.0),
        flipH: flipH ?? this.flipH,
        flipV: flipV ?? this.flipV,
        cropLeft: (cropLeft ?? this.cropLeft).clamp(0.0, 0.92),
        cropTop: (cropTop ?? this.cropTop).clamp(0.0, 0.92),
        cropRight: (cropRight ?? this.cropRight).clamp(0.08, 1.0),
        cropBottom: (cropBottom ?? this.cropBottom).clamp(0.08, 1.0),
        cropAspect: cropAspect ?? this.cropAspect,
        activeLrPresetId: identical(activeLrPresetId, _unset)
            ? this.activeLrPresetId
            : activeLrPresetId as String?,
        lrPresetStrength: (lrPresetStrength ?? this.lrPresetStrength).clamp(0.0, 1.5),
        subjectBoxes: subjectBoxes ?? this.subjectBoxes,
        subjectLift: subjectLift ?? this.subjectLift,
        subjectWarmth: subjectWarmth ?? this.subjectWarmth,
        bgDarken: bgDarken ?? this.bgDarken,
        bgDesaturate: bgDesaturate ?? this.bgDesaturate,
        customRecipeOverride: identical(customRecipeOverride, _unset)
            ? this.customRecipeOverride
            : customRecipeOverride as AiColorRecipe?,
      );

  ColorGradeState applyLrPreset(LrColorPreset preset, {double? strength}) {
    final amt = (strength ?? 1.0).clamp(0.0, 1.5);
    final p = preset.scaled(amt);
    return copyWith(
      exposure: p.exposure,
      contrast: p.contrast,
      highlights: p.highlights,
      shadows: p.shadows,
      whites: p.whites,
      blacks: p.blacks,
      temperature: p.temperature,
      tint: p.tint,
      saturation: p.saturation,
      clarity: p.clarity,
      dehaze: p.dehaze,
      sharpen: p.sharpen,
      vignette: p.vignette,
      hslHue: List<double>.from(p.hslHue),
      hslSat: List<double>.from(p.hslSat),
      hslLum: List<double>.from(p.hslLum),
      gradingHue: List<double>.from(p.gradingHue),
      gradingSat: List<double>.from(p.gradingSat),
      gradingLum: List<double>.from(p.gradingLum),
      gradingBalance: p.gradingBalance,
      grainLevel: p.grainLevel,
      activeLrPresetId: preset.id,
      lrPresetStrength: amt,
      customRecipeOverride: null,
    );
  }

  ColorGradeState copyColorFrom(ColorGradeState src) => copyWith(
        exposure: src.exposure,
        contrast: src.contrast,
        highlights: src.highlights,
        shadows: src.shadows,
        whites: src.whites,
        blacks: src.blacks,
        temperature: src.temperature,
        tint: src.tint,
        saturation: src.saturation,
        clarity: src.clarity,
        dehaze: src.dehaze,
        sharpen: src.sharpen,
        vignette: src.vignette,
        curveMaster: List<CurveNode>.from(src.curveMaster),
        curveR: List<CurveNode>.from(src.curveR),
        curveG: List<CurveNode>.from(src.curveG),
        curveB: List<CurveNode>.from(src.curveB),
        hslHue: List<double>.from(src.hslHue),
        hslSat: List<double>.from(src.hslSat),
        hslLum: List<double>.from(src.hslLum),
        gradingHue: List<double>.from(src.gradingHue),
        gradingSat: List<double>.from(src.gradingSat),
        gradingLum: List<double>.from(src.gradingLum),
        gradingBalance: src.gradingBalance,
        filmLutId: src.filmLutId,
        filmLutTitle: src.filmLutTitle,
        filmLutAsset: src.filmLutAsset,
        filmStrength: src.filmStrength,
        grainLevel: src.grainLevel,
        burnMode: src.burnMode,
        activeLrPresetId: src.activeLrPresetId,
        lrPresetStrength: src.lrPresetStrength,
        customRecipeOverride: src.customRecipeOverride,
      );

  LrColorPreset toCustomPreset({
    required String id,
    required String name,
    required String tagline,
  }) =>
      LrColorPreset(
        id: id,
        name: name,
        category: '我的预设',
        tagline: tagline.isEmpty ? '自定义保存的色彩配方' : tagline,
        toneStyle: '保存自当前照片的基础光影、HSL、三区色彩分级与质感参数',
        lightTip: '套用后可调节上方强度滑块（0%~150%）灵活适配不同光线',
        scenes: const ['我的预设', '自定义风格'],
        isCustom: true,
        swatches: const [0xFF28D6C8, 0xFF6B8A99, 0xFFE6ECEF],
        exposure: exposure,
        contrast: contrast,
        highlights: highlights,
        shadows: shadows,
        whites: whites,
        blacks: blacks,
        temperature: temperature,
        tint: tint,
        saturation: saturation,
        clarity: clarity,
        dehaze: dehaze,
        sharpen: sharpen,
        vignette: vignette,
        hslHue: List<double>.from(hslHue),
        hslSat: List<double>.from(hslSat),
        hslLum: List<double>.from(hslLum),
        gradingHue: List<double>.from(gradingHue),
        gradingSat: List<double>.from(gradingSat),
        gradingLum: List<double>.from(gradingLum),
        gradingBalance: gradingBalance,
        grainLevel: grainLevel,
      );

  static const Object _unset = Object();

  AiColorRecipe toAiColorRecipe({
    String name = 'HaloLab Color Grade',
    bool includeBasicTone = true,
  }) {
    final base = customRecipeOverride;
    final y0 = includeBasicTone ? (0.0 + blacks * 0.14).clamp(0.0, 0.35) : 0.0;
    final y1 = includeBasicTone ? (0.25 + shadows * 0.18 + blacks * 0.05).clamp(y0, 0.65) : 0.25;
    const y2 = 0.50;
    final y3 = includeBasicTone ? (0.75 + highlights * 0.18 + whites * 0.05).clamp(y2, 0.98) : 0.75;
    final y4 = includeBasicTone ? (1.0 + whites * 0.14).clamp(math.max(y3, 0.72), 1.0).toDouble() : 1.0;
    final masterNodes = [
      CurveNode(0.0, y0),
      CurveNode(0.25, y1),
      const CurveNode(0.50, y2),
      CurveNode(0.75, y3),
      CurveNode(1.0, y4),
    ];

    return AiColorRecipe(
      id: base?.id ?? 'color_grade_live',
      name: name,
      exposure: includeBasicTone ? exposure : 0.0,
      contrast: includeBasicTone ? contrast : 0.0,
      saturation: saturation,
      temperature: includeBasicTone ? temperature : 0.0,
      tint: includeBasicTone ? tint : 0.0,
      curveMaster: !includeBasicTone
          ? (isCurveModified(curveMaster)
              ? List<CurveNode>.from(curveMaster)
              : (base != null ? List<CurveNode>.from(base.curveMaster) : identityCurveNodes()))
          : (isCurveModified(curveMaster)
              ? List<CurveNode>.from(curveMaster)
              : (blacks == 0 && shadows == 0 && highlights == 0 && whites == 0 && base != null)
                  ? List<CurveNode>.from(base.curveMaster)
                  : masterNodes),
      curveR: isCurveModified(curveR)
          ? List<CurveNode>.from(curveR)
          : (base != null ? List<CurveNode>.from(base.curveR) : identityCurveNodes()),
      curveG: isCurveModified(curveG)
          ? List<CurveNode>.from(curveG)
          : (base != null ? List<CurveNode>.from(base.curveG) : identityCurveNodes()),
      curveB: isCurveModified(curveB)
          ? List<CurveNode>.from(curveB)
          : (base != null ? List<CurveNode>.from(base.curveB) : identityCurveNodes()),
      hslHue: List<double>.from(hslHue),
      hslSat: List<double>.from(hslSat),
      hslLum: List<double>.from(hslLum),
      gradingHue: List<double>.from(gradingHue),
      gradingSat: List<double>.from(gradingSat),
      gradingLum: List<double>.from(gradingLum),
      gradingBalance: gradingBalance,
    );
  }

  ColorGradeState applyAiRecipe(AiColorRecipe r) {
    double curveDelta(List<CurveNode> nodes, double x) {
      final sampled = sampleMonotonicCurve(nodes, samples: 5);
      final idx = (x * 4).round().clamp(0, 4);
      return sampled[idx] - x;
    }

    return copyWith(
      exposure: r.exposure.clamp(-1.0, 1.0),
      contrast: r.contrast.clamp(-1.0, 1.0),
      highlights: (curveDelta(r.curveMaster, 0.75) / 0.18).clamp(-1.0, 1.0),
      shadows: (curveDelta(r.curveMaster, 0.25) / 0.18).clamp(-1.0, 1.0),
      whites: (curveDelta(r.curveMaster, 1.0) / 0.14).clamp(-1.0, 1.0),
      blacks: (curveDelta(r.curveMaster, 0.0) / 0.14).clamp(-1.0, 1.0),
      temperature: r.temperature.clamp(-1.0, 1.0),
      tint: r.tint.clamp(-1.0, 1.0),
      saturation: r.saturation.clamp(-1.0, 1.0),
      curveMaster: List<CurveNode>.from(r.curveMaster),
      curveR: List<CurveNode>.from(r.curveR),
      curveG: List<CurveNode>.from(r.curveG),
      curveB: List<CurveNode>.from(r.curveB),
      hslHue: List<double>.from(r.hslHue),
      hslSat: List<double>.from(r.hslSat),
      hslLum: List<double>.from(r.hslLum),
      gradingHue: List<double>.from(r.gradingHue),
      gradingSat: List<double>.from(r.gradingSat),
      gradingLum: List<double>.from(r.gradingLum),
      gradingBalance: r.gradingBalance.clamp(-1.0, 1.0),
      customRecipeOverride: r,
    );
  }

  static List<Map<String, double>> _encodeNodes(List<CurveNode> nodes) =>
      [for (final n in nodes) {'x': n.x, 'y': n.y}];

  static List<CurveNode> _decodeNodes(Object? raw) {
    if (raw is List && raw.length >= 2) {
      final out = <CurveNode>[];
      for (final e in raw) {
        if (e is Map) {
          final x = (e['x'] as num?)?.toDouble() ?? 0.0;
          final y = (e['y'] as num?)?.toDouble() ?? x;
          out.add(CurveNode(x.clamp(0.0, 1.0), y.clamp(0.0, 1.0)));
        }
      }
      if (out.length >= 2) {
        out.sort((a, b) => a.x.compareTo(b.x));
        return out;
      }
    }
    return identityCurveNodes();
  }

  static List<double> _decodeDList(Object? raw, int len) {
    if (raw is List) {
      return List<double>.generate(
        len,
        (i) => i < raw.length && raw[i] is num ? (raw[i] as num).toDouble() : 0.0,
      );
    }
    return List<double>.filled(len, 0.0);
  }

  Map<String, dynamic> toJson() => {
        'v': 1,
        'exposure': exposure,
        'contrast': contrast,
        'highlights': highlights,
        'shadows': shadows,
        'whites': whites,
        'blacks': blacks,
        'temperature': temperature,
        'tint': tint,
        'saturation': saturation,
        'clarity': clarity,
        'dehaze': dehaze,
        'sharpen': sharpen,
        'vignette': vignette,
        'curveMaster': _encodeNodes(curveMaster),
        'curveR': _encodeNodes(curveR),
        'curveG': _encodeNodes(curveG),
        'curveB': _encodeNodes(curveB),
        'hslHue': hslHue,
        'hslSat': hslSat,
        'hslLum': hslLum,
        'gradingHue': gradingHue,
        'gradingSat': gradingSat,
        'gradingLum': gradingLum,
        'gradingBalance': gradingBalance,
        'filmLutId': filmLutId,
        'filmLutTitle': filmLutTitle,
        'filmLutAsset': filmLutAsset,
        'filmStrength': filmStrength,
        'grainLevel': grainLevel,
        'burnMode': burnMode,
        'rotationQuarter': rotationQuarter,
        'straightenDeg': straightenDeg,
        'flipH': flipH,
        'flipV': flipV,
        'cropLeft': cropLeft,
        'cropTop': cropTop,
        'cropRight': cropRight,
        'cropBottom': cropBottom,
        'cropAspect': cropAspect,
        'activeLrPresetId': activeLrPresetId,
        'lrPresetStrength': lrPresetStrength,
        'subjectBoxes': [for (final b in subjectBoxes) b.toJson()],
        'subjectLift': subjectLift,
        'subjectWarmth': subjectWarmth,
        'bgDarken': bgDarken,
        'bgDesaturate': bgDesaturate,
      };

  factory ColorGradeState.fromJson(Map<String, dynamic> j) {
    double d(String k, [double fb = 0.0]) => j[k] is num ? (j[k] as num).toDouble() : fb;
    final boxes = (j['subjectBoxes'] is List)
        ? (j['subjectBoxes'] as List)
            .whereType<Map>()
            .map((e) => SubjectMaskBox.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : const <SubjectMaskBox>[];
    return ColorGradeState(
      exposure: d('exposure'),
      contrast: d('contrast'),
      highlights: d('highlights'),
      shadows: d('shadows'),
      whites: d('whites'),
      blacks: d('blacks'),
      temperature: d('temperature'),
      tint: d('tint'),
      saturation: d('saturation'),
      clarity: d('clarity'),
      dehaze: d('dehaze'),
      sharpen: d('sharpen'),
      vignette: d('vignette'),
      curveMaster: _decodeNodes(j['curveMaster']),
      curveR: _decodeNodes(j['curveR']),
      curveG: _decodeNodes(j['curveG']),
      curveB: _decodeNodes(j['curveB']),
      hslHue: _decodeDList(j['hslHue'], 8),
      hslSat: _decodeDList(j['hslSat'], 8),
      hslLum: _decodeDList(j['hslLum'], 8),
      gradingHue: _decodeDList(j['gradingHue'], 3),
      gradingSat: _decodeDList(j['gradingSat'], 3),
      gradingLum: _decodeDList(j['gradingLum'], 3),
      gradingBalance: d('gradingBalance'),
      filmLutId: j['filmLutId']?.toString(),
      filmLutTitle: j['filmLutTitle']?.toString(),
      filmLutAsset: j['filmLutAsset']?.toString(),
      filmStrength: d('filmStrength', 0.75),
      grainLevel: d('grainLevel'),
      burnMode: (j['burnMode'] as num?)?.toInt() ?? 0,
      rotationQuarter: (j['rotationQuarter'] as num?)?.toInt() ?? 0,
      straightenDeg: d('straightenDeg'),
      flipH: j['flipH'] == true,
      flipV: j['flipV'] == true,
      cropLeft: d('cropLeft', 0.0),
      cropTop: d('cropTop', 0.0),
      cropRight: d('cropRight', 1.0),
      cropBottom: d('cropBottom', 1.0),
      cropAspect: j['cropAspect']?.toString() ?? 'free',
      activeLrPresetId: j['activeLrPresetId']?.toString(),
      lrPresetStrength: d('lrPresetStrength', 1.0),
      subjectBoxes: boxes,
      subjectLift: d('subjectLift'),
      subjectWarmth: d('subjectWarmth'),
      bgDarken: d('bgDarken'),
      bgDesaturate: d('bgDesaturate'),
    );
  }
}

/// Non-destructive JSON Sidecar persistence for Color Grading (stored under APPDATA so source dirs stay clean).
class ColorGradeSidecarStore {
  static String get _baseDir {
    final appData = Platform.environment['APPDATA'] ?? Platform.environment['HOME'] ?? '.';
    return '$appData${Platform.pathSeparator}HaloLabZ30Studio${Platform.pathSeparator}color_sidecars';
  }

  static String _keyFor(String path) {
    final norm = path.toLowerCase().replaceAll('\\', '/');
    // Deterministic 64-bit FNV-1a hex hash
    var h = 0xcbf29ce484222325;
    for (final c in norm.codeUnits) {
      h ^= c;
      h = (h * 0x100000001b3) & 0x7fffffffffffffff;
    }
    return '${h.toRadixString(16)}_${norm.length.toRadixString(16)}';
  }

  static File _fileFor(String photoPath) =>
      File('$_baseDir${Platform.pathSeparator}${_keyFor(photoPath)}.json');

  static ColorGradeState? load(String photoPath) {
    try {
      final f = _fileFor(photoPath);
      if (!f.existsSync()) return null;
      final decoded = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      return ColorGradeState.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  static void save(String photoPath, ColorGradeState state) {
    try {
      final f = _fileFor(photoPath);
      if (state.isIdentity) {
        if (f.existsSync()) f.deleteSync();
        return;
      }
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode({'path': photoPath, ...state.toJson()}));
    } catch (_) {}
  }
}

/// Applies 4-channel monotonic spline tone curves directly on RGBA8 using fast 256-entry LUTs.
void applyToneCurvesRgba({
  required Uint8List rgba,
  required int w,
  required int h,
  required List<CurveNode> master,
  required List<CurveNode> rCurve,
  required List<CurveNode> gCurve,
  required List<CurveNode> bCurve,
}) {
  final hasM = isCurveModified(master);
  final hasR = isCurveModified(rCurve);
  final hasG = isCurveModified(gCurve);
  final hasB = isCurveModified(bCurve);
  if (!hasM && !hasR && !hasG && !hasB) return;

  Uint8List buildLut(List<CurveNode> nodes) {
    final s = sampleMonotonicCurve(nodes, samples: 256);
    final lut = Uint8List(256);
    for (var i = 0; i < 256; i++) {
      lut[i] = (s[i] * 255.0).round().clamp(0, 255);
    }
    return lut;
  }

  final mLut = hasM ? buildLut(master) : null;
  final rLut = hasR ? buildLut(rCurve) : null;
  final gLut = hasG ? buildLut(gCurve) : null;
  final bLut = hasB ? buildLut(bCurve) : null;

  final n = w * h;
  for (var i = 0; i < n; i++) {
    final o = i * 4;
    var r = rgba[o];
    var g = rgba[o + 1];
    var b = rgba[o + 2];
    if (rLut != null) r = rLut[r];
    if (gLut != null) g = gLut[g];
    if (bLut != null) b = bLut[b];
    if (mLut != null) {
      r = mLut[r];
      g = mLut[g];
      b = mLut[b];
    }
    rgba[o] = r;
    rgba[o + 1] = g;
    rgba[o + 2] = b;
  }
}

/// Applies soft-feathered AI subject mask adjustments (portrait lift, skin warmth,
/// background darkening & desaturation) based on detected face/torso boxes.
void applySubjectMaskAdjustRgba({
  required Uint8List rgba,
  required int w,
  required int h,
  required List<SubjectMaskBox> boxes,
  double subjectLift = 0.0,
  double subjectWarmth = 0.0,
  double bgDarken = 0.0,
  double bgDesaturate = 0.0,
  bool previewOverlay = false,
}) {
  if (boxes.isEmpty || w <= 0 || h <= 0) return;
  final active = subjectLift.abs() > 1e-3 ||
      subjectWarmth.abs() > 1e-3 ||
      bgDarken.abs() > 1e-3 ||
      bgDesaturate.abs() > 1e-3 ||
      previewOverlay;
  if (!active) return;

  final subjMul = math.pow(2.0, subjectLift.clamp(-1.0, 1.0) * 1.15).toDouble();
  final bgMul = math.pow(2.0, bgDarken.clamp(-1.0, 1.0) * 1.05).toDouble();
  final bgSat = (1.0 + bgDesaturate.clamp(-1.0, 1.0) * 0.85).clamp(0.0, 1.5);
  final wShift = subjectWarmth.clamp(-1.0, 1.0) * 20.0;

  for (var y = 0; y < h; y++) {
    final ny = (y + 0.5) / h;
    final row = y * w;
    for (var x = 0; x < w; x++) {
      final nx = (x + 0.5) / w;
      var mask = 0.0;
      for (final b in boxes) {
        final cx = (b.x0 + b.x1) * 0.5;
        final cy = (b.y0 + b.y1) * 0.5;
        final fw = math.max(0.06, b.x1 - b.x0);
        final fh = math.max(0.06, b.y1 - b.y0);
        // Face ellipse
        final dfx = (nx - cx) / (fw * 0.92);
        final dfy = (ny - cy) / (fh * 0.95);
        final df = math.sqrt(dfx * dfx + dfy * dfy);
        final fMask = (1.0 - ((df - 0.55) / 0.65)).clamp(0.0, 1.0);
        // Soft shoulder / upper-body ellipse directly beneath face
        final dtx = (nx - cx) / (fw * 1.85);
        final dty = (ny - (cy + fh * 1.45)) / (fh * 1.9);
        final dt = math.sqrt(dtx * dtx + dty * dty);
        final tMask = (1.0 - ((dt - 0.45) / 0.65)).clamp(0.0, 1.0) * 0.72;
        final m = math.max(fMask, tMask);
        if (m > mask) mask = m;
      }
      // Smooth hermite feather
      mask = mask * mask * (3.0 - 2.0 * mask);
      final bgW = 1.0 - mask;

      final o = (row + x) * 4;
      var r = rgba[o].toDouble();
      var g = rgba[o + 1].toDouble();
      var bl = rgba[o + 2].toDouble();

      if (mask > 1e-3 && (subjectLift.abs() > 1e-3 || subjectWarmth.abs() > 1e-3)) {
        final gain = 1.0 + (subjMul - 1.0) * mask;
        r = r * gain + wShift * mask;
        g = g * gain + wShift * 0.28 * mask;
        bl = bl * gain - wShift * 0.55 * mask;
      }
      if (bgW > 1e-3 && (bgDarken.abs() > 1e-3 || bgDesaturate.abs() > 1e-3)) {
        final gain = 1.0 + (bgMul - 1.0) * bgW;
        r *= gain;
        g *= gain;
        bl *= gain;
        if (bgDesaturate.abs() > 1e-3) {
          final luma = 0.299 * r + 0.587 * g + 0.114 * bl;
          final s = 1.0 + (bgSat - 1.0) * bgW;
          r = luma + (r - luma) * s;
          g = luma + (g - luma) * s;
          bl = luma + (bl - luma) * s;
        }
      }
      if (previewOverlay && mask > 0.05) {
        final ov = mask * 0.36;
        r = r * (1.0 - ov) + 40.0 * ov;
        g = g * (1.0 - ov) + 214.0 * ov;
        bl = bl * (1.0 - ov) + 200.0 * ov;
      }
      rgba[o] = r.round().clamp(0, 255);
      rgba[o + 1] = g.round().clamp(0, 255);
      rgba[o + 2] = bl.round().clamp(0, 255);
    }
  }
}

class LoadedImage {
  const LoadedImage({
    required this.rgba,
    required this.width,
    required this.height,
    required this.encodedForAi,
    required this.thumbRgba,
    required this.thumbW,
    required this.thumbH,
  });

  final Uint8List rgba;
  final int width;
  final int height;
  final Uint8List encodedForAi;
  final Uint8List thumbRgba;
  final int thumbW;
  final int thumbH;
}

({Uint8List rgba, int width, int height}) downsampleRgba(
  Uint8List src,
  int sw,
  int sh, {
  int maxEdge = 160,
}) {
  final longEdge = math.max(sw, sh);
  if (longEdge <= maxEdge) {
    return (rgba: Uint8List.fromList(src), width: sw, height: sh);
  }
  final scale = maxEdge / longEdge;
  final dw = math.max(16, (sw * scale).round());
  final dh = math.max(16, (sh * scale).round());
  final out = Uint8List(dw * dh * 4);
  for (var y = 0; y < dh; y++) {
    final sy = ((y + 0.5) * sh / dh).floor().clamp(0, sh - 1);
    for (var x = 0; x < dw; x++) {
      final sx = ((x + 0.5) * sw / dw).floor().clamp(0, sw - 1);
      final si = (sy * sw + sx) * 4;
      final di = (y * dw + x) * 4;
      out[di] = src[si];
      out[di + 1] = src[si + 1];
      out[di + 2] = src[si + 2];
      out[di + 3] = 255;
    }
  }
  return (rgba: out, width: dw, height: dh);
}

Uint8List rotateRgbaQuarter(Uint8List src, int w, int h, int quarter) {
  final q = ((quarter % 4) + 4) % 4;
  if (q == 0) return src;
  final swap = q == 1 || q == 3;
  final ow = swap ? h : w;
  final oh = swap ? w : h;
  final dst = Uint8List(ow * oh * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      late int dx;
      late int dy;
      if (q == 1) {
        dx = h - 1 - y;
        dy = x;
      } else if (q == 2) {
        dx = w - 1 - x;
        dy = h - 1 - y;
      } else {
        dx = y;
        dy = w - 1 - x;
      }
      final si = (y * w + x) * 4;
      final di = (dy * ow + dx) * 4;
      dst[di] = src[si];
      dst[di + 1] = src[si + 1];
      dst[di + 2] = src[si + 2];
      dst[di + 3] = src[si + 3];
    }
  }
  return dst;
}

Future<({Uint8List origRgba, Uint8List rgba, int width, int height, HistogramData? hist})?>
    runGradeInIsolate({
  required String? libPath,
  required Uint8List srcRgba,
  required int srcW,
  required int srcH,
  required ColorGradeState grade,
  required bool applyCrop,
  required String? cubeText,
  required int seed,
  bool computeHistogram = true,
  bool previewMaskOverlay = false,
}) {
  final recipe = grade.toAiColorRecipe(includeBasicTone: false);
  final recipeFloats = recipe.toFloatList();
  final applyRecipe = grade.saturation.abs() > 1e-3 ||
      grade.isHslModified ||
      grade.isGradingModified ||
      grade.customRecipeOverride != null;
  return Isolate.run(() {
    final core = (libPath != null ? Z30NativeCore.openAt(libPath) : null) ?? Z30NativeCore.tryLoad();
    final q = ((grade.rotationQuarter % 4) + 4) % 4;
    final swap = q == 1 || q == 3;
    final rw = swap ? srcH : srcW;
    final rh = swap ? srcW : srcH;
    final rotated = q == 0 ? Uint8List.fromList(srcRgba) : rotateRgbaQuarter(srcRgba, srcW, srcH, q);
    final geom = applyGeometryTransformRgba(
      src: rotated,
      w: rw,
      h: rh,
      flipH: grade.flipH,
      flipV: grade.flipV,
      straightenDeg: grade.straightenDeg,
      cropLeft: grade.cropLeft,
      cropTop: grade.cropTop,
      cropRight: grade.cropRight,
      cropBottom: grade.cropBottom,
      applyCrop: applyCrop,
    );
    final w = geom.width;
    final h = geom.height;
    final origRgba = Uint8List.fromList(geom.rgba);
    var rgba = geom.rgba;

    // 1. Linear-Light Basic Tone + Local Shadows/Highlights
    applyLrBasicToneRgba(
      rgba: rgba,
      w: w,
      h: h,
      exposure: grade.exposure,
      contrast: grade.contrast,
      highlights: grade.highlights,
      shadows: grade.shadows,
      whites: grade.whites,
      blacks: grade.blacks,
      temperature: grade.temperature,
      tint: grade.tint,
    );

    // 2. Interactive 4-channel Tone Curves
    applyToneCurvesRgba(
      rgba: rgba,
      w: w,
      h: h,
      master: grade.curveMaster,
      rCurve: grade.curveR,
      gCurve: grade.curveG,
      bCurve: grade.curveB,
    );

    // 3. AI Subject / Background Local Mask
    applySubjectMaskAdjustRgba(
      rgba: rgba,
      w: w,
      h: h,
      boxes: grade.subjectBoxes,
      subjectLift: grade.subjectLift,
      subjectWarmth: grade.subjectWarmth,
      bgDarken: grade.bgDarken,
      bgDesaturate: grade.bgDesaturate,
      previewOverlay: previewMaskOverlay,
    );

    // 4. Rust color recipe (saturation, 8-band HSL, 3-way grading, custom AI curves)
    if (core != null) {
      if (applyRecipe) {
        final graded = core.applyColorRecipeRgba(recipeFloats, rgba, w, h);
        if (graded != null) rgba = graded;
      }
      final hasFilm = (cubeText != null && cubeText.isNotEmpty && grade.filmStrength > 1e-3) ||
          grade.grainLevel > 1e-3 ||
          grade.burnMode > 0;
      if (hasFilm) {
        final developed = core.developFilmRgba(
          rgba,
          w,
          h,
          cubeText: cubeText,
          strength: grade.filmStrength,
          exposureEv: 0.0,
          tempShift: 0.0,
          grainLevel: grade.grainLevel,
          burnMode: grade.burnMode,
          seed: seed,
        );
        if (developed != null) rgba = developed;
      }
    }
    applyLrPresenceAndEffects(
      rgba: rgba,
      w: w,
      h: h,
      clarity: grade.clarity,
      dehaze: grade.dehaze,
      sharpen: grade.sharpen,
      vignette: grade.vignette,
    );
    final hist = computeHistogram ? core?.computeHistogramRgba(rgba, w, h) : null;
    return (origRgba: origRgba, rgba: rgba, width: w, height: h, hist: hist);
  });
}

Future<Uint8List?> renderThumbInIsolate({
  required String? libPath,
  required Uint8List srcRgba,
  required int w,
  required int h,
  List<double>? recipeFloats,
  double exposure = 0.0,
  double contrast = 0.0,
  double highlights = 0.0,
  double shadows = 0.0,
  double whites = 0.0,
  double blacks = 0.0,
  double temperature = 0.0,
  double tint = 0.0,
  String? cubeText,
  double filmStrength = 0.8,
  double clarity = 0.0,
  double dehaze = 0.0,
  double vignette = 0.0,
}) {
  return Isolate.run(() {
    final core = (libPath != null ? Z30NativeCore.openAt(libPath) : null) ?? Z30NativeCore.tryLoad();
    var rgba = Uint8List.fromList(srcRgba);
    applyLrBasicToneRgba(
      rgba: rgba,
      w: w,
      h: h,
      exposure: exposure,
      contrast: contrast,
      highlights: highlights,
      shadows: shadows,
      whites: whites,
      blacks: blacks,
      temperature: temperature,
      tint: tint,
    );
    if (core != null) {
      if (recipeFloats != null) {
        final graded = core.applyColorRecipeRgba(recipeFloats, rgba, w, h);
        if (graded != null) rgba = graded;
      }
      if (cubeText != null && cubeText.isNotEmpty) {
        final dev = core.developFilmRgba(
          rgba,
          w,
          h,
          cubeText: cubeText,
          strength: filmStrength,
          exposureEv: 0.0,
          tempShift: 0.0,
          grainLevel: 0.0,
          burnMode: 0,
          seed: 7,
        );
        if (dev != null) rgba = dev;
      }
    }
    if (clarity.abs() > 1e-3 || dehaze.abs() > 1e-3 || vignette.abs() > 1e-3) {
      applyLrPresenceAndEffects(
        rgba: rgba,
        w: w,
        h: h,
        clarity: clarity,
        dehaze: dehaze,
        vignette: vignette,
      );
    }
    return rgba;
  });
}
