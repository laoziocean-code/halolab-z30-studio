import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/ai_color_recipe.dart';
import '../core/ai_color_service.dart';
import '../core/native_core.dart';
import '../core/studio_state.dart';
import '../core/theme.dart';
import '../widgets/ai_color_sheet.dart';
import '../widgets/ai_hub_dialog.dart';
import '../widgets/liquid_glass.dart';
import 'color_grading_presets.dart';

/// Built-in film LUT catalog item loaded from `assets/presets_library/library_manifest.json`.
class _FilmLutItem {
  const _FilmLutItem({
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
}

/// Complete per-photo color grading state (Lightroom-like simplified model + Film character).
class _ColorGradeState {
  const _ColorGradeState({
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
    this.customRecipeOverride,
  });

  final double exposure; // -1..1
  final double contrast; // -1..1
  final double highlights; // -1..1
  final double shadows; // -1..1
  final double whites; // -1..1
  final double blacks; // -1..1
  final double temperature; // -1..1
  final double tint; // -1..1
  final double saturation; // -1..1
  final double clarity; // -1..1
  final double dehaze; // -1..1
  final double sharpen; // 0..1
  final double vignette; // -1..1
  final List<double> hslHue; // 8 bands -1..1
  final List<double> hslSat; // 8 bands -1..1
  final List<double> hslLum; // 8 bands -1..1
  final List<double> gradingHue; // 3 zones 0..360
  final List<double> gradingSat; // 3 zones 0..1
  final List<double> gradingLum; // 3 zones -1..1
  final double gradingBalance; // -1..1
  final String? filmLutId;
  final String? filmLutTitle;
  final String? filmLutAsset;
  final double filmStrength; // 0..1
  final double grainLevel; // 0..1
  final int burnMode; // 0..4
  final int rotationQuarter; // 0..3
  final double straightenDeg; // -15..15
  final bool flipH;
  final bool flipV;
  final double cropLeft;
  final double cropTop;
  final double cropRight;
  final double cropBottom;
  final String cropAspect; // free | orig | 1:1 | 4:3 | 3:2 | 4:5 | 16:9 | 9:16
  final String? activeLrPresetId;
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

  bool get isIdentity =>
      !isBasicModified &&
      !isCropModified &&
      !isHslModified &&
      !isGradingModified &&
      !isFilmModified &&
      customRecipeOverride == null;

  _ColorGradeState copyWith({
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
    Object? customRecipeOverride = _unset,
  }) =>
      _ColorGradeState(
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
        customRecipeOverride: identical(customRecipeOverride, _unset)
            ? this.customRecipeOverride
            : customRecipeOverride as AiColorRecipe?,
      );

  _ColorGradeState applyLrPreset(LrColorPreset p) => copyWith(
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
        activeLrPresetId: p.id,
        customRecipeOverride: null,
      );

  static const Object _unset = Object();

  /// Synthesizes a 107-float [AiColorRecipe] from the Lightroom-like controls.
  AiColorRecipe toAiColorRecipe({String name = 'HaloLab Color Grade'}) {
    final base = customRecipeOverride;
    final y0 = (0.0 + blacks * 0.14).clamp(0.0, 0.35);
    final y1 = (0.25 + shadows * 0.18 + blacks * 0.05).clamp(y0, 0.65);
    const y2 = 0.50;
    final y3 = (0.75 + highlights * 0.18 + whites * 0.05).clamp(y2, 0.98);
    final y4 = (1.0 + whites * 0.14).clamp(math.max(y3, 0.72), 1.0).toDouble();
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
      exposure: exposure,
      contrast: contrast,
      saturation: saturation,
      temperature: temperature,
      tint: tint,
      curveMaster: (blacks == 0 && shadows == 0 && highlights == 0 && whites == 0 && base != null)
          ? List<CurveNode>.from(base.curveMaster)
          : masterNodes,
      curveR: base != null ? List<CurveNode>.from(base.curveR) : identityCurveNodes(),
      curveG: base != null ? List<CurveNode>.from(base.curveG) : identityCurveNodes(),
      curveB: base != null ? List<CurveNode>.from(base.curveB) : identityCurveNodes(),
      hslHue: List<double>.from(hslHue),
      hslSat: List<double>.from(hslSat),
      hslLum: List<double>.from(hslLum),
      gradingHue: List<double>.from(gradingHue),
      gradingSat: List<double>.from(gradingSat),
      gradingLum: List<double>.from(gradingLum),
      gradingBalance: gradingBalance,
    );
  }

  /// Hydrates controls directly from an AI Color Reverse recipe so the user can keep refining.
  _ColorGradeState applyAiRecipe(AiColorRecipe r) {
    double curveDelta(List<CurveNode> nodes, double x) {
      final sampled = sampleMonotonicCurve(nodes, samples: 5);
      final idx = (x * 4).round().clamp(0, 4);
      return sampled[idx] - x;
    }

    final dBlack = (curveDelta(r.curveMaster, 0.0) / 0.14).clamp(-1.0, 1.0);
    final dShadow = (curveDelta(r.curveMaster, 0.25) / 0.18).clamp(-1.0, 1.0);
    final dHigh = (curveDelta(r.curveMaster, 0.75) / 0.18).clamp(-1.0, 1.0);
    final dWhite = (curveDelta(r.curveMaster, 1.0) / 0.14).clamp(-1.0, 1.0);

    return copyWith(
      exposure: r.exposure.clamp(-1.0, 1.0),
      contrast: r.contrast.clamp(-1.0, 1.0),
      highlights: dHigh,
      shadows: dShadow,
      whites: dWhite,
      blacks: dBlack,
      temperature: r.temperature.clamp(-1.0, 1.0),
      tint: r.tint.clamp(-1.0, 1.0),
      saturation: r.saturation.clamp(-1.0, 1.0),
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
}

/// Decoded RGBA image stored in memory for snappy interactive grading.
class _LoadedImage {
  const _LoadedImage({
    required this.rgba,
    required this.width,
    required this.height,
    required this.encodedForAi,
  });

  final Uint8List rgba;
  final int width;
  final int height;
  final Uint8List encodedForAi;
}

Uint8List _rotateRgbaQuarter(Uint8List src, int w, int h, int quarter) {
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

/// Isolate worker running geometry (rotate/straighten/flip/crop) + Rust grading + film LUT +
/// Lightroom presence/effects (Clarity/Dehaze/Sharpen/Vignette) + histogram pipeline.
Future<({Uint8List origRgba, Uint8List rgba, int width, int height, HistogramData? hist})?> _runGradeInIsolate({
  required String? libPath,
  required Uint8List srcRgba,
  required int srcW,
  required int srcH,
  required int rotationQuarter,
  required double straightenDeg,
  required bool flipH,
  required bool flipV,
  required double cropLeft,
  required double cropTop,
  required double cropRight,
  required double cropBottom,
  required bool applyCrop,
  required List<double> recipeFloats,
  required bool applyRecipe,
  required String? cubeText,
  required double filmStrength,
  required double grainLevel,
  required int burnMode,
  required double clarity,
  required double dehaze,
  required double sharpen,
  required double vignette,
  required int seed,
}) {
  return Isolate.run(() {
    final core = (libPath != null ? Z30NativeCore.openAt(libPath) : null) ?? Z30NativeCore.tryLoad();
    final q = ((rotationQuarter % 4) + 4) % 4;
    final swap = q == 1 || q == 3;
    final rw = swap ? srcH : srcW;
    final rh = swap ? srcW : srcH;
    final rotated = q == 0 ? Uint8List.fromList(srcRgba) : _rotateRgbaQuarter(srcRgba, srcW, srcH, q);
    final geom = applyGeometryTransformRgba(
      src: rotated,
      w: rw,
      h: rh,
      flipH: flipH,
      flipV: flipV,
      straightenDeg: straightenDeg,
      cropLeft: cropLeft,
      cropTop: cropTop,
      cropRight: cropRight,
      cropBottom: cropBottom,
      applyCrop: applyCrop,
    );
    final w = geom.width;
    final h = geom.height;
    final origRgba = Uint8List.fromList(geom.rgba);
    var rgba = geom.rgba;

    if (core != null) {
      if (applyRecipe) {
        final graded = core.applyColorRecipeRgba(recipeFloats, rgba, w, h);
        if (graded != null) rgba = graded;
      }
      final hasFilm = (cubeText != null && cubeText.isNotEmpty && filmStrength > 1e-3) ||
          grainLevel > 1e-3 ||
          burnMode > 0;
      if (hasFilm) {
        final developed = core.developFilmRgba(
          rgba,
          w,
          h,
          cubeText: cubeText,
          strength: filmStrength,
          exposureEv: 0.0,
          tempShift: 0.0,
          grainLevel: grainLevel,
          burnMode: burnMode,
          seed: seed,
        );
        if (developed != null) rgba = developed;
      }
    }
    applyLrPresenceAndEffects(
      rgba: rgba,
      w: w,
      h: h,
      clarity: clarity,
      dehaze: dehaze,
      sharpen: sharpen,
      vignette: vignette,
    );
    final hist = core?.computeHistogramRgba(rgba, w, h);
    return (origRgba: origRgba, rgba: rgba, width: w, height: h, hist: hist);
  });
}

/// Professional yet streamlined Lightroom-style Color Grading + Film Character workbench.
class ColorGradingWorkbench extends StatefulWidget {
  const ColorGradingWorkbench({
    super.key,
    required this.state,
    required this.photos,
    required this.selectedIdx,
    required this.onSelectPhoto,
    required this.onImportFiles,
    required this.onImportFolder,
    required this.onRemovePhoto,
    required this.onSendToPortrait,
  });

  final StudioState state;
  final List<String> photos;
  final int selectedIdx;
  final ValueChanged<int> onSelectPhoto;
  final VoidCallback onImportFiles;
  final VoidCallback onImportFolder;
  final ValueChanged<String> onRemovePhoto;
  final ValueChanged<List<String>> onSendToPortrait;

  @override
  State<ColorGradingWorkbench> createState() => _ColorGradingWorkbenchState();
}

class _ColorGradingWorkbenchState extends State<ColorGradingWorkbench> {
  final Map<String, _ColorGradeState> _grades = {};
  final Map<String, List<_ColorGradeState>> _undoStacks = {};
  final Map<String, List<_ColorGradeState>> _redoStacks = {};
  final Map<String, _LoadedImage> _decodedCache = {};
  final Map<String, String> _cubeTextCache = {};

  List<_FilmLutItem> _filmLuts = const [];
  List<AiColorRecipe> _savedRecipes = const [];
  String _filmCategory = 'all';
  String _filmSearch = '';

  String _activeTab = 'basic'; // presets | basic | crop | hsl | grading | film | ai
  int _selectedHslBand = 0; // 0..7
  int _selectedGradeZone = 0; // 0=shadows, 1=midtones, 2=highlights
  String? _cropDragHandle; // tl|tr|bl|br|l|r|t|b|move
  Offset? _cropDragPrevNorm;

  String _viewMode = 'effect'; // original | split | side_by_side | effect
  double _splitPos = 0.5;
  bool _holdBefore = false;
  bool _queueCollapsed = false;
  String? _loadedPath;

  _ColorGradeState? _clipboardGrade;

  ui.Image? _originalImg;
  ui.Image? _gradedImg;
  HistogramData? _histogram;
  bool _loadingPhoto = false;
  bool _rendering = false;
  bool _exporting = false;
  bool _sendingToPortrait = false;
  String? _statusMsg;

  int _renderEpoch = 0;
  Timer? _renderDebounce;

  String? get _currentPath => widget.photos.isEmpty
      ? null
      : widget.photos[widget.selectedIdx.clamp(0, widget.photos.length - 1)];

  _ColorGradeState get _grade {
    final p = _currentPath;
    if (p == null) return const _ColorGradeState();
    return _grades[p] ?? const _ColorGradeState();
  }

  List<_ColorGradeState> get _undoList {
    final p = _currentPath;
    if (p == null) return const [];
    return _undoStacks[p] ?? const [];
  }

  List<_ColorGradeState> get _redoList {
    final p = _currentPath;
    if (p == null) return const [];
    return _redoStacks[p] ?? const [];
  }

  @override
  void initState() {
    super.initState();
    _loadCatalogs();
    _loadCurrentPhoto();
  }

  @override
  void didUpdateWidget(covariant ColorGradingWorkbench oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_loadedPath != _currentPath) {
      _loadCurrentPhoto();
    }
  }

  @override
  void dispose() {
    _renderDebounce?.cancel();
    _originalImg?.dispose();
    _gradedImg?.dispose();
    super.dispose();
  }

  Future<void> _loadCatalogs() async {
    final items = <_FilmLutItem>[];
    try {
      final raw = await rootBundle.loadString('assets/presets_library/library_manifest.json');
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      for (final m in (decoded['presets'] as List? ?? const [])) {
        if (m is! Map) continue;
        if (m['kind'] == 'np3_1kb') continue; // only .cube 3D LUTs for color grading
        final rel = (m['rel_path']?.toString() ?? '').replaceAll('\\', '/');
        if (!rel.toLowerCase().endsWith('.cube')) continue;
        items.add(_FilmLutItem(
          id: m['id']?.toString() ?? rel,
          title: m['title']?.toString() ?? rel,
          subtitle: m['subtitle']?.toString(),
          category: (m['category']?.toString() ?? 'film').toLowerCase(),
          assetPath: 'assets/presets_library/$rel',
        ));
      }
    } catch (_) {}
    if (items.isEmpty) {
      items.addAll(const [
        _FilmLutItem(
            id: 'k2383',
            title: 'Kodak 2383 电影胶片',
            category: 'cinema',
            assetPath: 'assets/presets/video_lut/07_sdr_kodak_2383.cube'),
        _FilmLutItem(
            id: 'fuji_c',
            title: 'Fuji Classic 胶片',
            category: 'film',
            assetPath: 'assets/presets/video_lut/08_sdr_fuji_classic.cube'),
        _FilmLutItem(
            id: 'jp_clean',
            title: '日系清透空气感',
            category: 'negative',
            assetPath: 'assets/presets/video_lut/04_nlog_jp_clean.cube'),
        _FilmLutItem(
            id: 'warm_hk',
            title: '港风复古暖调',
            category: 'cinema',
            assetPath: 'assets/presets/video_lut/09_nlog_warm_hk.cube'),
        _FilmLutItem(
            id: 'bw_film',
            title: '经典黑白胶片',
            category: 'bw',
            assetPath: 'assets/presets/video_lut/10_nlog_film_bw.cube'),
      ]);
    }
    final recipes = AiColorService.loadMyRecipes();
    if (mounted) {
      setState(() {
        _filmLuts = items;
        _savedRecipes = recipes;
      });
    }
  }

  Future<_LoadedImage?> _decodePhoto(String path, {int maxEdge = 1280}) async {
    final file = File(path);
    if (!await file.exists()) return null;
    final bytes = await file.readAsBytes();
    final lower = path.toLowerCase();
    if (lower.endsWith('.nef') || lower.endsWith('.dng') || lower.endsWith('.cr2') || lower.endsWith('.arw')) {
      final raw = await Z30NativeCore.decodeNefRgbaAsync(bytes, maxDim: maxEdge);
      if (raw != null) {
        final img = await _rgbaToUiImage(raw.rgba, raw.width, raw.height);
        final png = await AiColorService.encodeUiImageToPng(img, maxEdge: 512);
        img.dispose();
        return _LoadedImage(rgba: raw.rgba, width: raw.width, height: raw.height, encodedForAi: png);
      }
    }
    final probe = await ui.instantiateImageCodec(bytes);
    final first = await probe.getNextFrame();
    final sw = first.image.width;
    final sh = first.image.height;
    first.image.dispose();
    final longEdge = math.max(sw, sh);
    ui.Codec codec;
    if (maxEdge > 0 && longEdge > maxEdge) {
      codec = sw >= sh
          ? await ui.instantiateImageCodec(bytes, targetWidth: maxEdge)
          : await ui.instantiateImageCodec(bytes, targetHeight: maxEdge);
    } else {
      codec = await ui.instantiateImageCodec(bytes);
    }
    final frame = await codec.getNextFrame();
    final bd = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final w = frame.image.width;
    final h = frame.image.height;
    // Always keep only a compact <=512px PNG (~150KB) for AI instead of multi-MB original bytes.
    Uint8List aiPng;
    try {
      aiPng = await AiColorService.encodeUiImageToPng(frame.image, maxEdge: 512);
    } catch (_) {
      aiPng = bytes;
    }
    frame.image.dispose();
    if (bd == null) return null;
    return _LoadedImage(
      rgba: Uint8List.fromList(bd.buffer.asUint8List()),
      width: w,
      height: h,
      encodedForAi: aiPng,
    );
  }

  Future<ui.Image> _rgbaToUiImage(Uint8List rgba, int w, int h) {
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(rgba, w, h, ui.PixelFormat.rgba8888, c.complete);
    return c.future;
  }

  Future<void> _loadCurrentPhoto() async {
    final path = _currentPath;
    _loadedPath = path;
    if (path == null) {
      setState(() {
        _originalImg?.dispose();
        _gradedImg?.dispose();
        _originalImg = null;
        _gradedImg = null;
        _histogram = null;
      });
      return;
    }
    final epoch = ++_renderEpoch;
    setState(() {
      _loadingPhoto = true;
      _statusMsg = '正在载入 ${_fileName(path)}…';
    });
    try {
      var loaded = _decodedCache[path];
      if (loaded == null) {
        loaded = await _decodePhoto(path, maxEdge: 1280);
        if (loaded != null) {
          // Cap decoded preview RAM cache to <= 3 photos to keep memory footprint lean.
          while (_decodedCache.length >= 3) {
            _decodedCache.remove(_decodedCache.keys.first);
          }
          _decodedCache[path] = loaded;
        }
      }
      if (!mounted || epoch != _renderEpoch) return;
      if (loaded == null) {
        setState(() {
          _loadingPhoto = false;
          _statusMsg = '无法解码：${_fileName(path)}';
        });
        return;
      }
      setState(() => _loadingPhoto = false);
      await _renderNow(epochOverride: epoch);
    } catch (e) {
      if (!mounted || epoch != _renderEpoch) return;
      setState(() {
        _loadingPhoto = false;
        _statusMsg = '载入失败：$e';
      });
    }
  }

  void _updateGrade(_ColorGradeState next, {bool recordUndo = true, bool immediate = false}) {
    final p = _currentPath;
    if (p == null) return;
    final prev = _grade;
    if (recordUndo) {
      final stack = _undoStacks.putIfAbsent(p, () => []);
      stack.add(prev);
      if (stack.length > 50) stack.removeAt(0);
      _redoStacks[p]?.clear();
    }
    setState(() => _grades[p] = next);
    _scheduleRender(immediate: immediate);
  }

  void _undo() {
    final p = _currentPath;
    if (p == null) return;
    final stack = _undoStacks[p];
    if (stack == null || stack.isEmpty) return;
    final prev = stack.removeLast();
    _redoStacks.putIfAbsent(p, () => []).add(_grade);
    setState(() => _grades[p] = prev);
    _scheduleRender(immediate: true);
  }

  void _redo() {
    final p = _currentPath;
    if (p == null) return;
    final stack = _redoStacks[p];
    if (stack == null || stack.isEmpty) return;
    final next = stack.removeLast();
    _undoStacks.putIfAbsent(p, () => []).add(_grade);
    setState(() => _grades[p] = next);
    _scheduleRender(immediate: true);
  }

  void _scheduleRender({bool immediate = false}) {
    _renderDebounce?.cancel();
    if (immediate) {
      unawaited(_renderNow());
      return;
    }
    _renderDebounce = Timer(const Duration(milliseconds: 55), () {
      unawaited(_renderNow());
    });
  }

  Future<String?> _loadCubeText(String? assetPath) async {
    if (assetPath == null || assetPath.isEmpty) return null;
    final cached = _cubeTextCache[assetPath];
    if (cached != null) return cached;
    try {
      final txt = await rootBundle.loadString(assetPath);
      _cubeTextCache[assetPath] = txt;
      return txt;
    } catch (_) {
      return null;
    }
  }

  Future<void> _renderNow({int? epochOverride}) async {
    final path = _currentPath;
    if (path == null) return;
    final loaded = _decodedCache[path];
    if (loaded == null) return;
    final epoch = epochOverride ?? ++_renderEpoch;
    final g = _grade;
    setState(() => _rendering = true);

    try {
      final cubeText = await _loadCubeText(g.filmLutAsset);
      final recipe = g.toAiColorRecipe();
      final applyRecipe = g.isBasicModified ||
          g.isHslModified ||
          g.isGradingModified ||
          g.customRecipeOverride != null;
      final q = g.rotationQuarter % 4;
      final inCropTab = _activeTab == 'crop';
      final result = await _runGradeInIsolate(
        libPath: Z30NativeCore.libraryPath,
        srcRgba: loaded.rgba,
        srcW: loaded.width,
        srcH: loaded.height,
        rotationQuarter: q,
        straightenDeg: g.straightenDeg,
        flipH: g.flipH,
        flipV: g.flipV,
        cropLeft: g.cropLeft,
        cropTop: g.cropTop,
        cropRight: g.cropRight,
        cropBottom: g.cropBottom,
        applyCrop: !inCropTab,
        recipeFloats: recipe.toFloatList(),
        applyRecipe: applyRecipe,
        cubeText: cubeText,
        filmStrength: g.filmStrength,
        grainLevel: g.grainLevel,
        burnMode: g.burnMode,
        clarity: g.clarity,
        dehaze: g.dehaze,
        sharpen: g.sharpen,
        vignette: g.vignette,
        seed: path.hashCode & 0xFFFF,
      );

      if (!mounted || epoch != _renderEpoch) {
        return;
      }

      if (result != null) {
        final origImg = await _rgbaToUiImage(result.origRgba, result.width, result.height);
        final gradedImg = await _rgbaToUiImage(result.rgba, result.width, result.height);
        if (!mounted || epoch != _renderEpoch) {
          origImg.dispose();
          gradedImg.dispose();
          return;
        }
        final oldOrig = _originalImg;
        final oldGraded = _gradedImg;
        setState(() {
          _originalImg = origImg;
          _gradedImg = gradedImg;
          _histogram = result.hist;
          _rendering = false;
          _statusMsg = '${_fileName(path)} · ${result.width}×${result.height}'
              '${g.filmLutTitle != null ? ' · 胶片: ${g.filmLutTitle}' : ''}';
        });
        oldOrig?.dispose();
        oldGraded?.dispose();
      } else {
        if (mounted) setState(() => _rendering = false);
      }
    } catch (e) {
      if (mounted && epoch == _renderEpoch) {
        setState(() {
          _rendering = false;
          _statusMsg = '渲染失败：$e';
        });
      }
    }
  }

  Future<void> _openAiColorReverse() async {
    final path = _currentPath;
    final loaded = path != null ? _decodedCache[path] : null;
    if (path == null || loaded == null) return;
    final ready = await AiHubDialog.ensureAiReady(
      context,
      widget.state,
      featureName: 'AI 色彩逆向',
    );
    if (!ready || !mounted) return;
    await showAiColorSheet(
      context: context,
      nativeCore: Z30NativeCore.tryLoad(),
      previewRgba: loaded.rgba,
      previewW: loaded.width,
      previewH: loaded.height,
      previewEncodedBytes: loaded.encodedForAi,
      initialRecipe: _grade.toAiColorRecipe(name: _fileName(path)),
      onApplyRecipe: (recipe) {
        _updateGrade(_grade.applyAiRecipe(recipe), immediate: true);
        widget.state.showToast('已将 AI 色彩配方「${recipe.name}」套用到当前照片');
      },
      onExportYf4ToActiveSlot: (recipe, _, __) async {
        _updateGrade(_grade.applyAiRecipe(recipe), immediate: true);
      },
      onRecipesChanged: () {
        if (mounted) setState(() => _savedRecipes = AiColorService.loadMyRecipes());
      },
    );
  }

  Future<void> _exportCubeLut() async {
    final core = Z30NativeCore.tryLoad();
    if (core == null) {
      widget.state.showToast('本机原生核心未加载，无法导出 .cube', isError: true);
      return;
    }
    final title = _grade.filmLutTitle ?? 'HaloLab_Color_Grade';
    final cubeText = core.colorRecipeToCubeText(_grade.toAiColorRecipe(name: title).toFloatList(), title, size: 33);
    if (cubeText == null || cubeText.isEmpty) {
      widget.state.showToast('生成 33³ .cube LUT 失败', isError: true);
      return;
    }
    final savePath = await FilePicker.platform.saveFile(
      dialogTitle: '导出 33³ 3D LUT (.cube)',
      fileName: '${title.replaceAll(RegExp(r'[^\w\u4e00-\u9fa5-]'), '_')}.cube',
      type: FileType.custom,
      allowedExtensions: const ['cube'],
    );
    if (savePath == null || savePath.trim().isEmpty) return;
    final outPath = savePath.toLowerCase().endsWith('.cube') ? savePath : '$savePath.cube';
    await File(outPath).writeAsString(cubeText);
    widget.state.showToast('已导出 33³ LUT：$outPath');
  }

  Future<void> _exportCurrentPhoto() async {
    final path = _currentPath;
    if (path == null || _exporting) return;
    final baseName = _fileName(path).replaceAll(RegExp(r'\.[^.]+$'), '');
    final savePath = await FilePicker.platform.saveFile(
      dialogTitle: '导出色彩管理成片（全分辨率无损 PNG）',
      fileName: '${baseName}_graded.png',
      type: FileType.custom,
      allowedExtensions: const ['png'],
    );
    if (savePath == null || savePath.trim().isEmpty) return;
    final outPath = savePath.toLowerCase().endsWith('.png') ? savePath : '$savePath.png';
    if (outPath.toLowerCase() == path.toLowerCase()) {
      widget.state.showToast('禁止覆盖原始照片，请选择其他文件名', isError: true);
      return;
    }

    setState(() {
      _exporting = true;
      _statusMsg = '正在渲染全分辨率成片…';
    });
    try {
      final full = await _decodePhoto(path, maxEdge: 0);
      if (full == null) throw StateError('原图解码失败');
      final g = _grade;
      final cubeText = await _loadCubeText(g.filmLutAsset);
      final applyRecipe = g.isBasicModified ||
          g.isHslModified ||
          g.isGradingModified ||
          g.customRecipeOverride != null;
      final res = await _runGradeInIsolate(
        libPath: Z30NativeCore.libraryPath,
        srcRgba: full.rgba,
        srcW: full.width,
        srcH: full.height,
        rotationQuarter: g.rotationQuarter,
        straightenDeg: g.straightenDeg,
        flipH: g.flipH,
        flipV: g.flipV,
        cropLeft: g.cropLeft,
        cropTop: g.cropTop,
        cropRight: g.cropRight,
        cropBottom: g.cropBottom,
        applyCrop: true,
        recipeFloats: g.toAiColorRecipe().toFloatList(),
        applyRecipe: applyRecipe,
        cubeText: cubeText,
        filmStrength: g.filmStrength,
        grainLevel: g.grainLevel,
        burnMode: g.burnMode,
        clarity: g.clarity,
        dehaze: g.dehaze,
        sharpen: g.sharpen,
        vignette: g.vignette,
        seed: path.hashCode & 0xFFFF,
      );
      if (res == null) throw StateError('色彩渲染管线返回为空');
      final img = await _rgbaToUiImage(res.rgba, res.width, res.height);
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      if (bd == null) throw StateError('PNG 编码失败');
      await File(outPath).writeAsBytes(bd.buffer.asUint8List(), flush: true);
      if (!mounted) return;
      setState(() {
        _exporting = false;
        _statusMsg = '已导出 ${res.width}×${res.height} 成片：$outPath';
      });
      widget.state.showToast('成片导出完成：${_fileName(outPath)}');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _exporting = false;
        _statusMsg = '导出失败：$e';
      });
      widget.state.showToast('导出失败：$e', isError: true);
    }
  }

  /// 将当前在色彩管理已调好色（含预设/调色/胶片/LR质感/裁剪/拉直/旋转）的成品
  /// 无损渲染落盘后送入人像暗房，确保人像暗房直接基于已调好的色彩继续精修。
  Future<void> _sendCurrentPhotoToPortrait() async {
    final path = _currentPath;
    if (path == null || _sendingToPortrait) return;
    final g = _grade;
    if (g.isIdentity) {
      widget.onSendToPortrait([path]);
      return;
    }
    setState(() {
      _sendingToPortrait = true;
      _statusMsg = '正在将已调好色的成片无损交接至人像暗房…';
    });
    try {
      final full = await _decodePhoto(path, maxEdge: 0);
      if (full == null) throw StateError('原图解码失败');
      final cubeText = await _loadCubeText(g.filmLutAsset);
      final applyRecipe = g.isBasicModified ||
          g.isHslModified ||
          g.isGradingModified ||
          g.customRecipeOverride != null;
      final res = await _runGradeInIsolate(
        libPath: Z30NativeCore.libraryPath,
        srcRgba: full.rgba,
        srcW: full.width,
        srcH: full.height,
        rotationQuarter: g.rotationQuarter,
        straightenDeg: g.straightenDeg,
        flipH: g.flipH,
        flipV: g.flipV,
        cropLeft: g.cropLeft,
        cropTop: g.cropTop,
        cropRight: g.cropRight,
        cropBottom: g.cropBottom,
        applyCrop: true,
        recipeFloats: g.toAiColorRecipe().toFloatList(),
        applyRecipe: applyRecipe,
        cubeText: cubeText,
        filmStrength: g.filmStrength,
        grainLevel: g.grainLevel,
        burnMode: g.burnMode,
        clarity: g.clarity,
        dehaze: g.dehaze,
        sharpen: g.sharpen,
        vignette: g.vignette,
        seed: path.hashCode & 0xFFFF,
      );
      if (res == null) throw StateError('色彩渲染管线返回为空');
      final img = await _rgbaToUiImage(res.rgba, res.width, res.height);
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      if (bd == null) throw StateError('无损交接 PNG 编码失败');

      final handoffDir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}halolab_color_handoff');
      if (!await handoffDir.exists()) {
        await handoffDir.create(recursive: true);
      }
      // Clean oldest handoff files if > 10 so temp dir stays tidy
      try {
        final existing = handoffDir.listSync().whereType<File>().toList()
          ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
        for (final old in existing.skip(10)) {
          old.deleteSync();
        }
      } catch (_) {}
      final baseName = _fileName(path)
          .replaceAll(RegExp(r'\.[^.]+$'), '')
          .replaceAll(RegExp(r'[^\w\u4e00-\u9fa5-]'), '_');
      final ts = DateTime.now().millisecondsSinceEpoch;
      final outPath = '${handoffDir.path}${Platform.pathSeparator}${baseName}_graded_$ts.png';
      await File(outPath).writeAsBytes(bd.buffer.asUint8List(), flush: true);

      if (!mounted) return;
      setState(() {
        _sendingToPortrait = false;
        _statusMsg = '已将调好色的 ${res.width}×${res.height} 成片送入人像暗房';
      });
      widget.state.showToast('已携带色彩管理调色结果送入人像暗房');
      widget.onSendToPortrait([outPath]);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sendingToPortrait = false;
        _statusMsg = '色彩交接失败：$e';
      });
      widget.state.showToast('色彩交接失败：$e', isError: true);
    }
  }

  String _fileName(String p) => p.split(RegExp(r'[/\\]')).last;

  @override
  Widget build(BuildContext context) {
    if (widget.photos.isEmpty) {
      return _buildEmptyState();
    }
    return Row(
      children: [
        if (!_queueCollapsed) ...[
          SizedBox(width: 184, child: _buildPhotoQueue()),
          const SizedBox(width: 10),
        ],
        Expanded(child: _buildCanvasPanel()),
        const SizedBox(width: 10),
        SizedBox(width: 356, child: _buildRightWorkbench()),
      ],
    );
  }

  Widget _buildEmptyState() {
    return LiquidGlassPanel(
      padding: const EdgeInsets.all(28),
      interactive: false,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.palette_outlined, size: 44, color: HaloColors.tealBright),
            const SizedBox(height: 12),
            Text(
              '导入照片开始专业色彩管理与胶片调色',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: HaloColors.ink),
            ),
            const SizedBox(height: 6),
            Text(
              '内置 Lightroom 级基础光影 · 8 色相 HSL 点选 · 三区色彩分级 · 实时 RGB 直方图 · 经典胶片 LUT 与颗粒漏光 · AI 色彩逆向',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: HaloColors.inkSecondary),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              children: [
                GlassButton(
                  label: '导入照片（支持 NEF/JPG/PNG）',
                  icon: Icons.add_photo_alternate_outlined,
                  primary: true,
                  onPressed: widget.onImportFiles,
                ),
                GlassButton(
                  label: '导入整个文件夹',
                  icon: Icons.folder_open_outlined,
                  onPressed: widget.onImportFolder,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPhotoQueue() {
    return LiquidGlassPanel(
      padding: const EdgeInsets.all(8),
      interactive: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('照片列表 (${widget.photos.length})',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: HaloColors.ink)),
              const Spacer(),
              Tooltip(
                message: '将当前已调好色的照片送往人像暗房继续精修',
                child: InkWell(
                  onTap: (_currentPath == null || _sendingToPortrait) ? null : _sendCurrentPhotoToPortrait,
                  child: Text(_sendingToPortrait ? '交接中…' : '去修人像 →',
                      style: TextStyle(fontSize: 10.5, color: HaloColors.tealBright)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Expanded(
            child: ListView.separated(
              itemCount: widget.photos.length,
              separatorBuilder: (_, __) => const SizedBox(height: 5),
              itemBuilder: (_, idx) {
                final p = widget.photos[idx];
                final sel = idx == widget.selectedIdx;
                final modified = _grades[p]?.isIdentity == false;
                return InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => widget.onSelectPhoto(idx),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      color: sel ? HaloColors.tealSoftBg : HaloColors.surfaceSunken,
                      border: Border.all(
                        color: sel ? HaloColors.teal.withValues(alpha: 0.55) : HaloColors.hairline,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          p.toLowerCase().endsWith('.nef') ? Icons.raw_on_rounded : Icons.image_outlined,
                          size: 16,
                          color: sel ? HaloColors.tealBright : HaloColors.inkMuted,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _fileName(p),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: sel ? FontWeight.w600 : FontWeight.w400,
                                  color: sel ? HaloColors.ink : HaloColors.inkSecondary,
                                ),
                              ),
                              if (modified)
                                Text('已调色', style: TextStyle(fontSize: 9.5, color: HaloColors.tealBright)),
                            ],
                          ),
                        ),
                        InkWell(
                          onTap: () => widget.onRemovePhoto(p),
                          child: Icon(Icons.close_rounded, size: 13, color: HaloColors.inkMuted),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCanvasPanel() {
    final g = _grade;
    final showOrig = _viewMode == 'original' || _holdBefore;
    return LiquidGlassPanel(
      padding: const EdgeInsets.all(10),
      interactive: false,
      child: Column(
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              GlassCapsule(
                label: _queueCollapsed ? '展开列表' : '收起列表',
                icon: _queueCollapsed ? Icons.view_sidebar_outlined : Icons.view_sidebar_rounded,
                onTap: () => setState(() => _queueCollapsed = !_queueCollapsed),
              ),
              GlassCapsule(
                label: '原图',
                selected: _viewMode == 'original',
                onTap: () => setState(() => _viewMode = 'original'),
              ),
              GlassCapsule(
                label: '拉线对比',
                icon: Icons.compare_rounded,
                selected: _viewMode == 'split',
                onTap: () => setState(() => _viewMode = 'split'),
              ),
              GlassCapsule(
                label: '左右分屏',
                icon: Icons.view_column_rounded,
                selected: _viewMode == 'side_by_side',
                onTap: () => setState(() => _viewMode = 'side_by_side'),
              ),
              GlassCapsule(
                label: '效果',
                selected: _viewMode == 'effect',
                onTap: () => setState(() => _viewMode = 'effect'),
              ),
              GestureDetector(
                onTapDown: (_) => setState(() => _holdBefore = true),
                onTapUp: (_) => setState(() => _holdBefore = false),
                onTapCancel: () => setState(() => _holdBefore = false),
                child: GlassCapsule(label: '按住对比', selected: _holdBefore, onTap: () {}),
              ),
              GlassButton(
                label: '左旋',
                icon: Icons.rotate_left_rounded,
                compact: true,
                onPressed: () => _updateGrade(g.copyWith(rotationQuarter: g.rotationQuarter - 1), immediate: true),
              ),
              GlassButton(
                label: '右旋',
                icon: Icons.rotate_right_rounded,
                compact: true,
                onPressed: () => _updateGrade(g.copyWith(rotationQuarter: g.rotationQuarter + 1), immediate: true),
              ),
              GlassButton(
                label: '撤销',
                icon: Icons.undo_rounded,
                compact: true,
                onPressed: _undoList.isEmpty ? null : _undo,
              ),
              GlassButton(
                label: '重做',
                icon: Icons.redo_rounded,
                compact: true,
                onPressed: _redoList.isEmpty ? null : _redo,
              ),
              GlassButton(
                label: '复制',
                icon: Icons.copy_rounded,
                compact: true,
                onPressed: () {
                  setState(() => _clipboardGrade = _grade);
                  widget.state.showToast('已复制当前调色与胶片配方');
                },
              ),
              GlassButton(
                label: '粘贴',
                icon: Icons.paste_rounded,
                compact: true,
                onPressed: _clipboardGrade == null
                    ? null
                    : () => _updateGrade(_clipboardGrade!, immediate: true),
              ),
              GlassButton(
                label: '重置',
                compact: true,
                onPressed: g.isIdentity ? null : () => _updateGrade(const _ColorGradeState(), immediate: true),
              ),
              GlassButton(
                label: '导出 .cube',
                icon: Icons.gradient_rounded,
                compact: true,
                onPressed: _exportCubeLut,
              ),
              GlassButton(
                label: _exporting ? '导出中…' : '导出成片',
                icon: Icons.file_download_outlined,
                primary: true,
                compact: true,
                onPressed: _exporting ? null : _exportCurrentPhoto,
              ),
              GlassButton(
                label: _sendingToPortrait ? '交接中…' : '人像暗房',
                icon: Icons.face_retouching_natural_rounded,
                compact: true,
                onPressed: (_currentPath == null || _sendingToPortrait) ? null : _sendCurrentPhotoToPortrait,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                color: HaloColors.wellDark,
                border: Border.all(color: HaloColors.hairline),
              ),
              clipBehavior: Clip.antiAlias,
              child: _loadingPhoto
                  ? Center(child: CircularProgressIndicator(color: HaloColors.tealBright))
                  : (_gradedImg == null && _originalImg == null)
                      ? Center(child: Text('等待渲染预览…', style: TextStyle(color: HaloColors.inkMuted)))
                      : LayoutBuilder(
                          builder: (_, constraints) {
                            final orig = _originalImg ?? _gradedImg!;
                            final eff = _gradedImg ?? _originalImg!;
                            if (_activeTab == 'crop') {
                              return _buildInteractiveCropOverlay(eff, constraints);
                            }
                            if (_viewMode == 'side_by_side' && !_holdBefore) {
                              return Row(
                                children: [
                                  Expanded(
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        InteractiveViewer(
                                          maxScale: 5.0,
                                          child: Center(child: RawImage(image: orig, fit: BoxFit.contain)),
                                        ),
                                        Positioned(
                                          left: 10,
                                          bottom: 10,
                                          child: GlassBadge(label: '原图 Before', color: HaloColors.inkSecondary),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Container(width: 1.5, color: HaloColors.hairlineStrong),
                                  Expanded(
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        InteractiveViewer(
                                          maxScale: 5.0,
                                          child: Center(child: RawImage(image: eff, fit: BoxFit.contain)),
                                        ),
                                        Positioned(
                                          right: 10,
                                          bottom: 10,
                                          child: GlassBadge(label: '调色后 After', color: HaloColors.tealBright),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              );
                            }
                            if (_viewMode == 'split' && !_holdBefore) {
                              final splitX = constraints.maxWidth * _splitPos;
                              return MouseRegion(
                                cursor: SystemMouseCursors.resizeLeftRight,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onHorizontalDragUpdate: (d) {
                                    final frac = (d.localPosition.dx / constraints.maxWidth).clamp(0.05, 0.95);
                                    setState(() => _splitPos = frac);
                                  },
                                  onTapDown: (d) {
                                    final frac = (d.localPosition.dx / constraints.maxWidth).clamp(0.05, 0.95);
                                    setState(() => _splitPos = frac);
                                  },
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      RawImage(image: eff, fit: BoxFit.contain),
                                      ClipRect(
                                        clipper: _LeftSplitClipper(_splitPos),
                                        child: RawImage(image: orig, fit: BoxFit.contain),
                                      ),
                                      Positioned(
                                        left: splitX - 1,
                                        top: 0,
                                        bottom: 0,
                                        child: Container(width: 2, color: HaloColors.tealBright),
                                      ),
                                      Positioned(
                                        left: splitX - 15,
                                        top: constraints.maxHeight / 2 - 15,
                                        child: Container(
                                          width: 30,
                                          height: 30,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: HaloColors.surface.withValues(alpha: 0.92),
                                            border: Border.all(color: HaloColors.tealBright, width: 1.8),
                                            boxShadow: [
                                              BoxShadow(color: Colors.black.withValues(alpha: 0.35), blurRadius: 6),
                                            ],
                                          ),
                                          child: Icon(Icons.code_rounded, size: 16, color: HaloColors.tealBright),
                                        ),
                                      ),
                                      Positioned(
                                        left: 10,
                                        bottom: 10,
                                        child: GlassBadge(label: '原图 Before', color: HaloColors.inkSecondary),
                                      ),
                                      Positioned(
                                        right: 10,
                                        bottom: 10,
                                        child: GlassBadge(label: '调色后 After', color: HaloColors.tealBright),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            }
                            return InteractiveViewer(
                              maxScale: 5.0,
                              child: Center(
                                child: RawImage(
                                  image: showOrig ? orig : eff,
                                  fit: BoxFit.contain,
                                ),
                              ),
                            );
                          },
                        ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              if (_rendering) ...[
                SizedBox(
                  width: 11,
                  height: 11,
                  child: CircularProgressIndicator(strokeWidth: 1.6, color: HaloColors.tealBright),
                ),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  _statusMsg ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: HaloColors.inkMuted),
                ),
              ),
              if (g.filmLutTitle != null)
                GlassBadge(label: '胶片 · ${g.filmLutTitle}', color: HaloColors.tealBright),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRightWorkbench() {
    final g = _grade;
    const tabs = [
      (id: 'presets', label: '预设', icon: Icons.auto_fix_high_rounded, tip: '10 套摄影师高频常用 Lightroom 专业预设'),
      (id: 'basic', label: '基础', icon: Icons.tune_rounded, tip: '自动白平衡 · 曝光对比 · 清晰度 · 去朦胧 · 锐化 · 暗角'),
      (id: 'crop', label: '裁剪', icon: Icons.crop_rotate_rounded, tip: '构图比例裁剪 · -15°~+15° 自由拉直 · 旋转翻转'),
      (id: 'hsl', label: 'HSL', icon: Icons.color_lens_outlined, tip: '8 色相精准混色器（点色即调）'),
      (id: 'grading', label: '分级', icon: Icons.tonality_rounded, tip: '阴影 / 中间调 / 高光三区色彩分级'),
      (id: 'film', label: '胶片', icon: Icons.movie_filter_outlined, tip: '内置胶片 LUT 库 · 35mm 颗粒 · 漏光烧片'),
      (id: 'ai', label: 'AI', icon: Icons.auto_awesome_rounded, tip: 'AI 色彩逆向 · 3 档方案 · 我的配方'),
    ];
    bool tabModified(String id) => switch (id) {
          'presets' => g.activeLrPresetId != null,
          'basic' => g.isBasicModified,
          'crop' => g.isCropModified,
          'hsl' => g.isHslModified,
          'grading' => g.isGradingModified,
          'film' => g.isFilmModified,
          'ai' => g.customRecipeOverride != null,
          _ => false,
        };

    return Row(
      children: [
        Expanded(
          child: LiquidGlassPanel(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
            interactive: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 常驻实时 RGB 直方图
                Container(
                  height: 74,
                  width: double.infinity,
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    color: HaloColors.wellDark,
                    border: Border.all(color: HaloColors.hairline),
                  ),
                  child: _histogram == null
                      ? Center(
                          child: Text('RGB 直方图', style: TextStyle(fontSize: 10.5, color: HaloColors.inkMuted)),
                        )
                      : CustomPaint(
                          painter: _ColorHistogramPainter(_histogram!),
                          size: Size.infinite,
                        ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView(
                    key: const ValueKey('color_grading_controls_list'),
                    children: _buildActiveTabContent(),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 6),
        // 统一风格：最右侧竖排图标分类栏
        Container(
          width: 54,
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: HaloColors.sidebar,
            border: Border.all(color: HaloColors.hairline),
          ),
          child: Column(
            children: [
              for (final tab in tabs)
                Padding(
                  padding: const EdgeInsets.only(bottom: 5),
                  child: Tooltip(
                    message: tab.tip,
                    child: InkWell(
                      key: ValueKey('color_tab_${tab.id}'),
                      borderRadius: BorderRadius.circular(9),
                      onTap: () {
                        final wasCrop = _activeTab == 'crop';
                        final isCrop = tab.id == 'crop';
                        setState(() => _activeTab = tab.id);
                        if (wasCrop != isCrop) {
                          _scheduleRender(immediate: true);
                        }
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(9),
                          color: _activeTab == tab.id ? HaloColors.tealSoftBg : Colors.transparent,
                          border: Border.all(
                            color: _activeTab == tab.id
                                ? HaloColors.teal.withValues(alpha: 0.55)
                                : Colors.transparent,
                            width: 0.9,
                          ),
                        ),
                        child: Stack(
                          clipBehavior: Clip.none,
                          alignment: Alignment.center,
                          children: [
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  tab.icon,
                                  size: 18,
                                  color: _activeTab == tab.id
                                      ? HaloColors.tealBright
                                      : HaloColors.inkSecondary,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  tab.label,
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: _activeTab == tab.id ? FontWeight.w700 : FontWeight.w500,
                                    color: _activeTab == tab.id ? HaloColors.tealBright : HaloColors.inkMuted,
                                  ),
                                ),
                              ],
                            ),
                            if (tabModified(tab.id))
                              Positioned(
                                top: -1,
                                right: 5,
                                child: Container(
                                  width: 6,
                                  height: 6,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: HaloColors.tealBright,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _buildActiveTabContent() {
    switch (_activeTab) {
      case 'presets':
        return _buildLrPresetsTab();
      case 'basic':
        return _buildBasicTab();
      case 'crop':
        return _buildCropTab();
      case 'hsl':
        return _buildHslTab();
      case 'grading':
        return _buildGradingTab();
      case 'film':
        return _buildFilmTab();
      case 'ai':
      default:
        return _buildAiTab();
    }
  }

  List<Widget> _buildLrPresetsTab() {
    final g = _grade;
    return [
      _sectionHeader('专业 Lightroom 常用预设 (10 套)', onReset: () {
        _updateGrade(const _ColorGradeState(), immediate: true);
      }),
      Text(
        '点击一键应用真实色彩配方（含曲线/HSL/三区/质感），套用后可去「基础/HSL/胶片」任意微调。',
        style: TextStyle(fontSize: 10.5, color: HaloColors.inkMuted, height: 1.4),
      ),
      const SizedBox(height: 8),
      for (final p in kBuiltInLrPresets)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: InkWell(
            key: ValueKey('lr_preset_${p.id}'),
            borderRadius: BorderRadius.circular(9),
            onTap: () {
              _updateGrade(g.applyLrPreset(p), immediate: true);
              widget.state.showToast('已应用 LR 预设「${p.name}」');
            },
            child: Container(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(9),
                color: g.activeLrPresetId == p.id ? HaloColors.tealSoftBg : HaloColors.surfaceSunken,
                border: Border.all(
                  color: g.activeLrPresetId == p.id
                      ? HaloColors.teal.withValues(alpha: 0.6)
                      : HaloColors.hairline,
                ),
              ),
              child: Row(
                children: [
                  // 3-dot palette swatch
                  Column(
                    children: [
                      for (final hex in p.swatches)
                        Container(
                          width: 10,
                          height: 10,
                          margin: const EdgeInsets.symmetric(vertical: 1.2),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Color(hex),
                            border: Border.all(color: Colors.white24, width: 0.6),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              p.name,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: g.activeLrPresetId == p.id ? HaloColors.tealBright : HaloColors.ink,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(4),
                                color: HaloColors.surface,
                                border: Border.all(color: HaloColors.hairline),
                              ),
                              child: Text(p.category, style: TextStyle(fontSize: 9.5, color: HaloColors.inkMuted)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(p.tagline, style: TextStyle(fontSize: 10.5, color: HaloColors.inkSecondary)),
                      ],
                    ),
                  ),
                  if (g.activeLrPresetId == p.id)
                    Icon(Icons.check_circle_rounded, size: 16, color: HaloColors.tealBright),
                ],
              ),
            ),
          ),
        ),
    ];
  }

  void _applyCropAspect(String aspectId) {
    final g = _grade;
    final img = _gradedImg ?? _originalImg;
    if (aspectId == 'free' || img == null) {
      _updateGrade(g.copyWith(cropAspect: aspectId), immediate: false);
      return;
    }
    final imgAspect = img.width / math.max(1, img.height);
    final targetRatio = switch (aspectId) {
      'orig' => imgAspect,
      '1:1' => 1.0,
      '4:3' => 4.0 / 3.0,
      '3:2' => 3.0 / 2.0,
      '4:5' => 4.0 / 5.0,
      '16:9' => 16.0 / 9.0,
      '9:16' => 9.0 / 16.0,
      _ => imgAspect,
    };
    // Fit largest centered crop box with targetRatio inside normalized [0,1]x[0,1].
    double wNorm;
    double hNorm;
    if (targetRatio > imgAspect) {
      wNorm = 1.0;
      hNorm = (imgAspect / targetRatio).clamp(0.1, 1.0);
    } else {
      hNorm = 1.0;
      wNorm = (targetRatio / imgAspect).clamp(0.1, 1.0);
    }
    final l = (1.0 - wNorm) * 0.5;
    final t = (1.0 - hNorm) * 0.5;
    _updateGrade(
      g.copyWith(
        cropAspect: aspectId,
        cropLeft: l,
        cropTop: t,
        cropRight: l + wNorm,
        cropBottom: t + hNorm,
      ),
      immediate: false,
    );
  }

  List<Widget> _buildCropTab() {
    final g = _grade;
    const ratios = [
      ('free', '自由'),
      ('orig', '原比例'),
      ('1:1', '1:1'),
      ('4:3', '4:3'),
      ('3:2', '3:2'),
      ('4:5', '4:5'),
      ('16:9', '16:9'),
      ('9:16', '9:16'),
    ];
    return [
      _sectionHeader('裁剪与自由拉直', onReset: () {
        _updateGrade(
          g.copyWith(
            rotationQuarter: 0,
            straightenDeg: 0.0,
            flipH: false,
            flipV: false,
            cropLeft: 0.0,
            cropTop: 0.0,
            cropRight: 1.0,
            cropBottom: 1.0,
            cropAspect: 'free',
          ),
          immediate: true,
        );
      }),
      Text(
        '直接在左侧画布拖动裁剪框四边/四角或框内平移；切换回其他分类或导出时自动应用裁剪。',
        style: TextStyle(fontSize: 10.5, color: HaloColors.inkMuted, height: 1.4),
      ),
      const SizedBox(height: 8),
      Text('构图比例', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: HaloColors.ink)),
      const SizedBox(height: 6),
      Wrap(
        spacing: 5,
        runSpacing: 5,
        children: [
          for (final (id, lbl) in ratios)
            GlassCapsule(
              label: lbl,
              selected: g.cropAspect == id,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              onTap: () => _applyCropAspect(id),
            ),
        ],
      ),
      Divider(height: 16, color: HaloColors.hairline),
      _slider(
        '自由角度拉直（自动防黑边）',
        g.straightenDeg,
        -15.0,
        15.0,
        display: '${g.straightenDeg >= 0 ? '+' : ''}${g.straightenDeg.toStringAsFixed(1)}°',
        onChanged: (v) => _updateGrade(g.copyWith(straightenDeg: v), recordUndo: false),
        onEnd: (v) => _updateGrade(g.copyWith(straightenDeg: v), immediate: true),
      ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          GlassButton(
            label: '左旋 90°',
            icon: Icons.rotate_left_rounded,
            compact: true,
            onPressed: () => _updateGrade(g.copyWith(rotationQuarter: g.rotationQuarter - 1), immediate: true),
          ),
          GlassButton(
            label: '右旋 90°',
            icon: Icons.rotate_right_rounded,
            compact: true,
            onPressed: () => _updateGrade(g.copyWith(rotationQuarter: g.rotationQuarter + 1), immediate: true),
          ),
          GlassCapsule(
            label: '水平镜像',
            icon: Icons.flip_rounded,
            selected: g.flipH,
            onTap: () => _updateGrade(g.copyWith(flipH: !g.flipH), immediate: true),
          ),
          GlassCapsule(
            label: '垂直翻转',
            icon: Icons.flip_rounded,
            selected: g.flipV,
            onTap: () => _updateGrade(g.copyWith(flipV: !g.flipV), immediate: true),
          ),
        ],
      ),
      const SizedBox(height: 12),
      SizedBox(
        width: double.infinity,
        child: GlassButton(
          label: '完成裁剪并查看成片',
          icon: Icons.check_rounded,
          primary: true,
          compact: true,
          onPressed: () {
            setState(() => _activeTab = 'basic');
            _scheduleRender(immediate: true);
          },
        ),
      ),
    ];
  }

  Widget _buildInteractiveCropOverlay(ui.Image img, BoxConstraints constraints) {
    final g = _grade;
    final boxW = constraints.maxWidth;
    final boxH = constraints.maxHeight;
    final imgAspect = img.width / math.max(1, img.height);
    final boxAspect = boxW / math.max(1, boxH);
    late final double fitW;
    late final double fitH;
    if (boxAspect > imgAspect) {
      fitH = boxH;
      fitW = boxH * imgAspect;
    } else {
      fitW = boxW;
      fitH = boxW / imgAspect;
    }
    final offX = (boxW - fitW) * 0.5;
    final offY = (boxH - fitH) * 0.5;
    final imgRect = Rect.fromLTWH(offX, offY, fitW, fitH);
    final cropRect = Rect.fromLTRB(
      offX + g.cropLeft * fitW,
      offY + g.cropTop * fitH,
      offX + g.cropRight * fitW,
      offY + g.cropBottom * fitH,
    );

    Offset toNorm(Offset local) => Offset(
          ((local.dx - offX) / math.max(1.0, fitW)).clamp(0.0, 1.0),
          ((local.dy - offY) / math.max(1.0, fitH)).clamp(0.0, 1.0),
        );

    String pickHandle(Offset local) {
      const tol = 22.0;
      if ((local - cropRect.topLeft).distance <= tol) return 'tl';
      if ((local - cropRect.topRight).distance <= tol) return 'tr';
      if ((local - cropRect.bottomLeft).distance <= tol) return 'bl';
      if ((local - cropRect.bottomRight).distance <= tol) return 'br';
      if ((local.dx - cropRect.left).abs() <= tol && local.dy >= cropRect.top && local.dy <= cropRect.bottom) return 'l';
      if ((local.dx - cropRect.right).abs() <= tol && local.dy >= cropRect.top && local.dy <= cropRect.bottom) return 'r';
      if ((local.dy - cropRect.top).abs() <= tol && local.dx >= cropRect.left && local.dx <= cropRect.right) return 't';
      if ((local.dy - cropRect.bottom).abs() <= tol && local.dx >= cropRect.left && local.dx <= cropRect.right) return 'b';
      if (cropRect.contains(local)) return 'move';
      return '';
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (d) {
        _cropDragHandle = pickHandle(d.localPosition);
        _cropDragPrevNorm = toNorm(d.localPosition);
      },
      onPanUpdate: (d) {
        final handle = _cropDragHandle;
        final prev = _cropDragPrevNorm;
        if (handle == null || handle.isEmpty || prev == null) return;
        final cur = toNorm(d.localPosition);
        final dx = cur.dx - prev.dx;
        final dy = cur.dy - prev.dy;
        _cropDragPrevNorm = cur;
        var l = g.cropLeft;
        var t = g.cropTop;
        var r = g.cropRight;
        var b = g.cropBottom;
        const minSpan = 0.08;
        if (handle == 'move') {
          final wSpan = r - l;
          final hSpan = b - t;
          l = (l + dx).clamp(0.0, 1.0 - wSpan);
          t = (t + dy).clamp(0.0, 1.0 - hSpan);
          r = l + wSpan;
          b = t + hSpan;
        } else {
          if (handle.contains('l')) l = (l + dx).clamp(0.0, r - minSpan);
          if (handle.contains('r')) r = (r + dx).clamp(l + minSpan, 1.0);
          if (handle.contains('t')) t = (t + dy).clamp(0.0, b - minSpan);
          if (handle.contains('b')) b = (b + dy).clamp(t + minSpan, 1.0);
        }
        _updateGrade(
          g.copyWith(cropLeft: l, cropTop: t, cropRight: r, cropBottom: b, cropAspect: 'free'),
          recordUndo: false,
          immediate: false,
        );
      },
      onPanEnd: (_) {
        _cropDragHandle = null;
        _cropDragPrevNorm = null;
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          RawImage(image: img, fit: BoxFit.contain),
          CustomPaint(
            painter: _CropBoxOverlayPainter(imgRect: imgRect, cropRect: cropRect),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildBasicTab() {
    final g = _grade;
    return [
      _sectionHeader('光影与白平衡', onReset: () {
        _updateGrade(
          g.copyWith(
            exposure: 0,
            contrast: 0,
            highlights: 0,
            shadows: 0,
            whites: 0,
            blacks: 0,
            temperature: 0,
            tint: 0,
            saturation: 0,
            clarity: 0,
            dehaze: 0,
            sharpen: 0,
            vignette: 0,
          ),
          immediate: true,
        );
      }),
      Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          children: [
            Expanded(
              child: GlassButton(
                label: '自动白平衡 (Auto WB)',
                icon: Icons.wb_auto_outlined,
                compact: true,
                onPressed: () {
                  final loaded = _currentPath != null ? _decodedCache[_currentPath!] : null;
                  if (loaded == null) return;
                  final wb = estimateAutoWhiteBalance(loaded.rgba, loaded.width, loaded.height);
                  _updateGrade(
                    g.copyWith(temperature: wb.temperature, tint: wb.tint),
                    immediate: true,
                  );
                  widget.state.showToast('已自动校正白平衡（色温 ${(wb.temperature * 100).round()} / 色调 ${(wb.tint * 100).round()}）');
                },
              ),
            ),
          ],
        ),
      ),
      _slider('曝光 EV', g.exposure, -1.0, 1.0,
          display: '${g.exposure >= 0 ? '+' : ''}${(g.exposure * 2.0).toStringAsFixed(2)}',
          onChanged: (v) => _updateGrade(g.copyWith(exposure: v), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(exposure: v), immediate: true)),
      _slider('对比度', g.contrast, -1.0, 1.0,
          display: '${(g.contrast * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(contrast: v), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(contrast: v), immediate: true)),
      _slider('高光', g.highlights, -1.0, 1.0,
          display: '${(g.highlights * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(highlights: v), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(highlights: v), immediate: true)),
      _slider('阴影', g.shadows, -1.0, 1.0,
          display: '${(g.shadows * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(shadows: v), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(shadows: v), immediate: true)),
      _slider('白色色阶', g.whites, -1.0, 1.0,
          display: '${(g.whites * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(whites: v), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(whites: v), immediate: true)),
      _slider('黑色色阶', g.blacks, -1.0, 1.0,
          display: '${(g.blacks * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(blacks: v), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(blacks: v), immediate: true)),
      Divider(height: 16, color: HaloColors.hairline),
      _slider('色温（冷 ↔ 暖）', g.temperature, -1.0, 1.0,
          display: '${(g.temperature * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(temperature: v), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(temperature: v), immediate: true)),
      _slider('色调（绿 ↔ 品红）', g.tint, -1.0, 1.0,
          display: '${(g.tint * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(tint: v), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(tint: v), immediate: true)),
      _slider('饱和度', g.saturation, -1.0, 1.0,
          display: '${(g.saturation * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(saturation: v), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(saturation: v), immediate: true)),
      Divider(height: 16, color: HaloColors.hairline),
      Text('质感与细节 (Lightroom 偏好)',
          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: HaloColors.ink)),
      const SizedBox(height: 4),
      _slider('清晰度 Clarity', g.clarity, -1.0, 1.0,
          display: '${(g.clarity * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(clarity: v), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(clarity: v), immediate: true)),
      _slider('去朦胧 Dehaze', g.dehaze, -1.0, 1.0,
          display: '${(g.dehaze * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(dehaze: v), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(dehaze: v), immediate: true)),
      _slider('锐化 Sharpen', g.sharpen, 0.0, 1.0,
          display: '${(g.sharpen * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(sharpen: v), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(sharpen: v), immediate: true)),
      _slider('暗角 Vignette', g.vignette, -1.0, 1.0,
          display: '${(g.vignette * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(vignette: v), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(vignette: v), immediate: true)),
    ];
  }

  List<Widget> _buildHslTab() {
    final g = _grade;
    const bandColors = [
      Color(0xFFE5484D), // 红
      Color(0xFFF76B15), // 橙
      Color(0xFFF5D90A), // 黄
      Color(0xFF46A758), // 绿
      Color(0xFF12A594), // 青
      Color(0xFF3E63DD), // 蓝
      Color(0xFF8E4EC6), // 紫
      Color(0xFFD6409F), // 品
    ];
    final idx = _selectedHslBand.clamp(0, 7);

    List<double> withAt(List<double> list, int i, double v) {
      final cp = List<double>.from(list);
      cp[i] = v;
      return cp;
    }

    return [
      _sectionHeader('8 色相混色器 · ${hslBandLabels[idx]}', onReset: () {
        _updateGrade(
          g.copyWith(
            hslHue: const [0, 0, 0, 0, 0, 0, 0, 0],
            hslSat: const [0, 0, 0, 0, 0, 0, 0, 0],
            hslLum: const [0, 0, 0, 0, 0, 0, 0, 0],
          ),
          immediate: true,
        );
      }),
      const SizedBox(height: 6),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (var i = 0; i < 8; i++)
            Tooltip(
              message: hslBandLabels[i],
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => setState(() => _selectedHslBand = i),
                child: Column(
                  children: [
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: bandColors[i],
                        border: Border.all(
                          color: idx == i ? Colors.white : Colors.transparent,
                          width: 2.2,
                        ),
                        boxShadow: idx == i
                            ? [BoxShadow(color: bandColors[i].withValues(alpha: 0.6), blurRadius: 7)]
                            : null,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      hslBandLabels[i],
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: idx == i ? FontWeight.w700 : FontWeight.w400,
                        color: idx == i ? HaloColors.ink : HaloColors.inkMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
      const SizedBox(height: 12),
      _slider('色相 Hue', g.hslHue[idx], -1.0, 1.0,
          display: '${(g.hslHue[idx] * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(hslHue: withAt(g.hslHue, idx, v)), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(hslHue: withAt(g.hslHue, idx, v)), immediate: true)),
      _slider('饱和度 Saturation', g.hslSat[idx], -1.0, 1.0,
          display: '${(g.hslSat[idx] * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(hslSat: withAt(g.hslSat, idx, v)), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(hslSat: withAt(g.hslSat, idx, v)), immediate: true)),
      _slider('明度 Luminance', g.hslLum[idx], -1.0, 1.0,
          display: '${(g.hslLum[idx] * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(hslLum: withAt(g.hslLum, idx, v)), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(hslLum: withAt(g.hslLum, idx, v)), immediate: true)),
      const SizedBox(height: 6),
      Align(
        alignment: Alignment.centerRight,
        child: TextButton(
          onPressed: () => _updateGrade(
            g.copyWith(
              hslHue: withAt(g.hslHue, idx, 0),
              hslSat: withAt(g.hslSat, idx, 0),
              hslLum: withAt(g.hslLum, idx, 0),
            ),
            immediate: true,
          ),
          child: Text('重置「${hslBandLabels[idx]}」', style: TextStyle(fontSize: 11, color: HaloColors.tealBright)),
        ),
      ),
    ];
  }

  List<Widget> _buildGradingTab() {
    final g = _grade;
    final z = _selectedGradeZone.clamp(0, 2);
    List<double> withAt(List<double> list, int i, double v) {
      final cp = List<double>.from(list);
      cp[i] = v;
      return cp;
    }

    final previewColor = HSVColor.fromAHSV(1.0, g.gradingHue[z] % 360.0, g.gradingSat[z].clamp(0.0, 1.0), 0.92).toColor();

    return [
      _sectionHeader('三区色彩分级 (Color Grading)', onReset: () {
        _updateGrade(
          g.copyWith(
            gradingHue: const [0, 0, 0],
            gradingSat: const [0, 0, 0],
            gradingLum: const [0, 0, 0],
            gradingBalance: 0.0,
          ),
          immediate: true,
        );
      }),
      const SizedBox(height: 6),
      Row(
        children: [
          for (var i = 0; i < 3; i++)
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(right: i < 2 ? 6 : 0),
                child: GlassCapsule(
                  label: gradingZoneLabels[i],
                  selected: z == i,
                  onTap: () => setState(() => _selectedGradeZone = i),
                ),
              ),
            ),
        ],
      ),
      const SizedBox(height: 10),
      Row(
        children: [
          Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: previewColor,
              border: Border.all(color: HaloColors.hairlineStrong),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '${gradingZoneLabels[z]}色轮 · ${g.gradingHue[z].round()}° · 浓度 ${(g.gradingSat[z] * 100).round()}%',
            style: TextStyle(fontSize: 11, color: HaloColors.inkSecondary),
          ),
        ],
      ),
      const SizedBox(height: 8),
      _slider('色相角 (0°~360°)', g.gradingHue[z], 0.0, 360.0,
          display: '${g.gradingHue[z].round()}°',
          onChanged: (v) => _updateGrade(g.copyWith(gradingHue: withAt(g.gradingHue, z, v)), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(gradingHue: withAt(g.gradingHue, z, v)), immediate: true)),
      _slider('染色强度 Saturation', g.gradingSat[z], 0.0, 1.0,
          display: '${(g.gradingSat[z] * 100).round()}%',
          onChanged: (v) => _updateGrade(g.copyWith(gradingSat: withAt(g.gradingSat, z, v)), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(gradingSat: withAt(g.gradingSat, z, v)), immediate: true)),
      _slider('明度 Luminance', g.gradingLum[z], -1.0, 1.0,
          display: '${(g.gradingLum[z] * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(gradingLum: withAt(g.gradingLum, z, v)), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(gradingLum: withAt(g.gradingLum, z, v)), immediate: true)),
      Divider(height: 16, color: HaloColors.hairline),
      _slider('阴影/高光平衡 Balance', g.gradingBalance, -1.0, 1.0,
          display: '${(g.gradingBalance * 100).round()}',
          onChanged: (v) => _updateGrade(g.copyWith(gradingBalance: v), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(gradingBalance: v), immediate: true)),
    ];
  }

  List<Widget> _buildFilmTab() {
    final g = _grade;
    final filtered = _filmLuts.where((item) {
      if (_filmCategory != 'all' && !item.category.contains(_filmCategory)) return false;
      if (_filmSearch.trim().isNotEmpty) {
        final q = _filmSearch.trim().toLowerCase();
        return item.title.toLowerCase().contains(q) || (item.subtitle?.toLowerCase().contains(q) ?? false);
      }
      return true;
    }).toList();

    const burnLabels = ['无', '轻漏光', '暖边烧片', '双边映画', '随机烧片'];

    return [
      _sectionHeader('胶片风格与质感', onReset: () {
        _updateGrade(
          g.copyWith(
            filmLutId: null,
            filmLutTitle: null,
            filmLutAsset: null,
            filmStrength: 0.75,
            grainLevel: 0.0,
            burnMode: 0,
          ),
          immediate: true,
        );
      }),
      _slider('胶片 LUT 强度', g.filmStrength, 0.0, 1.0,
          display: '${(g.filmStrength * 100).round()}%',
          onChanged: (v) => _updateGrade(g.copyWith(filmStrength: v), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(filmStrength: v), immediate: true)),
      _slider('35mm 胶片颗粒', g.grainLevel, 0.0, 1.0,
          display: '${(g.grainLevel * 100).round()}%',
          onChanged: (v) => _updateGrade(g.copyWith(grainLevel: v), recordUndo: false),
          onEnd: (v) => _updateGrade(g.copyWith(grainLevel: v), immediate: true)),
      const SizedBox(height: 4),
      Text('电影漏光 / 烧片', style: TextStyle(fontSize: 11, color: HaloColors.inkSecondary)),
      const SizedBox(height: 5),
      Wrap(
        spacing: 5,
        runSpacing: 5,
        children: [
          for (var i = 0; i < burnLabels.length; i++)
            GlassCapsule(
              label: burnLabels[i],
              selected: g.burnMode == i,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              onTap: () => _updateGrade(g.copyWith(burnMode: i), immediate: true),
            ),
        ],
      ),
      Divider(height: 16, color: HaloColors.hairline),
      TextField(
        decoration: InputDecoration(
          isDense: true,
          hintText: '搜索胶片卷（如 Kodak / Fuji / Portra / 黑白）…',
          hintStyle: TextStyle(fontSize: 11, color: HaloColors.inkMuted),
          prefixIcon: Icon(Icons.search_rounded, size: 15, color: HaloColors.inkMuted),
          contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
        ),
        style: TextStyle(fontSize: 11.5, color: HaloColors.ink),
        onChanged: (v) => setState(() => _filmSearch = v),
      ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 5,
        runSpacing: 5,
        children: [
          for (final (cat, lbl) in const [
            ('all', '全部'),
            ('negative', '负片'),
            ('film', '经典胶片'),
            ('cinema', '电影'),
            ('bw', '黑白'),
          ])
            GlassCapsule(
              label: lbl,
              selected: _filmCategory == cat,
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              onTap: () => setState(() => _filmCategory = cat),
            ),
        ],
      ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 5,
        runSpacing: 5,
        children: [
          GlassCapsule(
            label: '原片无滤镜',
            selected: g.filmLutAsset == null,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            onTap: () => _updateGrade(
              g.copyWith(filmLutId: null, filmLutTitle: null, filmLutAsset: null),
              immediate: true,
            ),
          ),
          for (final item in filtered.take(40))
            GlassCapsule(
              label: item.title,
              selected: g.filmLutId == item.id,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              onTap: () => _updateGrade(
                g.copyWith(
                  filmLutId: item.id,
                  filmLutTitle: item.title,
                  filmLutAsset: item.assetPath,
                ),
                immediate: true,
              ),
            ),
        ],
      ),
    ];
  }

  List<Widget> _buildAiTab() {
    return [
      Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: HaloColors.tealSoftBg,
          border: Border.all(color: HaloColors.teal.withValues(alpha: 0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.auto_awesome_rounded, size: 16, color: HaloColors.tealBright),
                const SizedBox(width: 6),
                Text('AI 色彩逆向工作台',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: HaloColors.ink)),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              '导入任意喜欢的参考样片，自动提取 8 色相 + 三区色相角 + 5 分位曲线，生成 3 档专业方案并支持对话式微调，一键应用到当前照片。',
              style: TextStyle(fontSize: 11, height: 1.45, color: HaloColors.inkSecondary),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: GlassButton(
                label: '打开 AI 色彩逆向（3 档方案）',
                icon: Icons.auto_awesome_rounded,
                primary: true,
                compact: true,
                onPressed: _openAiColorReverse,
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      Text('我的色彩配方 (${_savedRecipes.length})',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: HaloColors.ink)),
      const SizedBox(height: 6),
      if (_savedRecipes.isEmpty)
        Text(
          '暂无已保存配方。在 AI 色彩逆向中保存的配方会出现在这里，点击即可套用。',
          style: TextStyle(fontSize: 11, color: HaloColors.inkMuted),
        )
      else
        for (final r in _savedRecipes)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _updateGrade(_grade.applyAiRecipe(r), immediate: true),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  color: HaloColors.surfaceSunken,
                  border: Border.all(color: HaloColors.hairline),
                ),
                child: Row(
                  children: [
                    Icon(Icons.palette_rounded, size: 15, color: HaloColors.tealBright),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(r.name, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: HaloColors.ink)),
                          if (r.source.isNotEmpty)
                            Text(r.source, style: TextStyle(fontSize: 10, color: HaloColors.inkMuted)),
                        ],
                      ),
                    ),
                    Text('套用', style: TextStyle(fontSize: 11, color: HaloColors.tealBright)),
                  ],
                ),
              ),
            ),
          ),
    ];
  }

  Widget _sectionHeader(String title, {VoidCallback? onReset}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Text(title, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: HaloColors.ink)),
          const Spacer(),
          if (onReset != null)
            InkWell(
              onTap: onReset,
              child: Text('重置', style: TextStyle(fontSize: 11, color: HaloColors.tealBright)),
            ),
        ],
      ),
    );
  }

  Widget _slider(
    String label,
    double value,
    double min,
    double max, {
    required String display,
    required ValueChanged<double> onChanged,
    required ValueChanged<double> onEnd,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(label, style: TextStyle(fontSize: 11.5, color: HaloColors.inkSecondary))),
            Text(
              display,
              style: TextStyle(
                fontSize: 11,
                fontFamily: 'JetBrainsMono',
                color: value.abs() > 1e-3 ? HaloColors.tealBright : HaloColors.inkMuted,
              ),
            ),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 2.5,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 11),
          ),
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            onChanged: onChanged,
            onChangeEnd: onEnd,
          ),
        ),
      ],
    );
  }
}

class _LeftSplitClipper extends CustomClipper<Rect> {
  const _LeftSplitClipper(this.fraction);
  final double fraction;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width * fraction, size.height);

  @override
  bool shouldReclip(covariant _LeftSplitClipper oldClipper) => oldClipper.fraction != fraction;
}

class _ColorHistogramPainter extends CustomPainter {
  const _ColorHistogramPainter(this.hist);
  final HistogramData hist;

  @override
  void paint(Canvas canvas, Size size) {
    final maxVal = math.max(
      1,
      [...hist.r, ...hist.g, ...hist.b].fold<int>(1, (a, b) => a > b ? a : b),
    );
    void drawChannel(List<int> bins, Color color) {
      if (bins.isEmpty) return;
      final path = Path()..moveTo(0, size.height);
      final n = bins.length;
      for (var i = 0; i < n; i++) {
        final x = (i / (n - 1)) * size.width;
        final y = size.height - (bins[i] / maxVal).clamp(0.0, 1.0) * size.height;
        path.lineTo(x, y);
      }
      path
        ..lineTo(size.width, size.height)
        ..close();
      canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.30));
      canvas.drawPath(
        path,
        Paint()
          ..color = color.withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );
    }

    drawChannel(hist.r, const Color(0xFFFF5A67));
    drawChannel(hist.g, const Color(0xFF34D399));
    drawChannel(hist.b, const Color(0xFF4CA3FF));
  }

  @override
  bool shouldRepaint(covariant _ColorHistogramPainter oldDelegate) => oldDelegate.hist != hist;
}

class _CropBoxOverlayPainter extends CustomPainter {
  const _CropBoxOverlayPainter({required this.imgRect, required this.cropRect});
  final Rect imgRect;
  final Rect cropRect;

  @override
  void paint(Canvas canvas, Size size) {
    // Dim outside crop region
    final dimPaint = Paint()..color = const Color(0x96000000);
    final outer = Path()..addRect(imgRect);
    final inner = Path()..addRect(cropRect);
    final mask = Path.combine(PathOperation.difference, outer, inner);
    canvas.drawPath(mask, dimPaint);

    // Rule-of-thirds grid
    final gridPaint = Paint()
      ..color = const Color(0x70FFFFFF)
      ..strokeWidth = 0.8;
    for (var i = 1; i <= 2; i++) {
      final gx = cropRect.left + cropRect.width * (i / 3.0);
      final gy = cropRect.top + cropRect.height * (i / 3.0);
      canvas.drawLine(Offset(gx, cropRect.top), Offset(gx, cropRect.bottom), gridPaint);
      canvas.drawLine(Offset(cropRect.left, gy), Offset(cropRect.right, gy), gridPaint);
    }

    // Crisp border + corner L-handles
    canvas.drawRect(
      cropRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = Colors.white,
    );
    final cornerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.2
      ..strokeCap = StrokeCap.square
      ..color = const Color(0xFF28D6C8);
    const len = 14.0;
    // TL
    canvas.drawLine(cropRect.topLeft, cropRect.topLeft + const Offset(len, 0), cornerPaint);
    canvas.drawLine(cropRect.topLeft, cropRect.topLeft + const Offset(0, len), cornerPaint);
    // TR
    canvas.drawLine(cropRect.topRight, cropRect.topRight + const Offset(-len, 0), cornerPaint);
    canvas.drawLine(cropRect.topRight, cropRect.topRight + const Offset(0, len), cornerPaint);
    // BL
    canvas.drawLine(cropRect.bottomLeft, cropRect.bottomLeft + const Offset(len, 0), cornerPaint);
    canvas.drawLine(cropRect.bottomLeft, cropRect.bottomLeft + const Offset(0, -len), cornerPaint);
    // BR
    canvas.drawLine(cropRect.bottomRight, cropRect.bottomRight + const Offset(-len, 0), cornerPaint);
    canvas.drawLine(cropRect.bottomRight, cropRect.bottomRight + const Offset(0, -len), cornerPaint);
  }

  @override
  bool shouldRepaint(covariant _CropBoxOverlayPainter oldDelegate) =>
      oldDelegate.imgRect != imgRect || oldDelegate.cropRect != cropRect;
}
