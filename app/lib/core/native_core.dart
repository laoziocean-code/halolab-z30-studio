import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

typedef _Crc32Native = ffi.Uint32 Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _Crc32Dart = int Function(ffi.Pointer<ffi.Uint8>, int);

typedef _ValidatePoseNative = ffi.Int32 Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _ValidatePoseDart = int Function(ffi.Pointer<ffi.Uint8>, int);

typedef _FindNefJpegNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
  ffi.Pointer<ffi.Size>,
);
typedef _FindNefJpegDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
  ffi.Pointer<ffi.Size>,
);

typedef _CubeToYf4Native = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
);
typedef _CubeToYf4Dart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
);

typedef _Np3ToYf4Native = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
);
typedef _Np3ToYf4Dart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
);

typedef _ApplyNp3RgbaNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Size,
);
typedef _ApplyNp3RgbaDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
);

typedef _AudioAnalyzeNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint32>,
  ffi.Pointer<ffi.Float>,
  ffi.Size,
);
typedef _AudioAnalyzeDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint32>,
  ffi.Pointer<ffi.Float>,
  int,
);

typedef _AudioRenderWavNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Uint32,
  ffi.Uint32,
  ffi.Uint32,
  ffi.Uint8,
  ffi.Uint32,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
);
typedef _AudioRenderWavDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  int,
  int,
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
);

typedef _AudioPresetWavNative = ffi.Int32 Function(
  ffi.Uint32,
  ffi.Uint32,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
);
typedef _AudioPresetWavDart = int Function(
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
);

typedef _FitRecipeNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Size,
  ffi.Pointer<ffi.Float>,
  ffi.Size,
);
typedef _FitRecipeDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Float>,
  int,
);

typedef _ApplyRecipeRgbaNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Float>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Size,
);
typedef _ApplyRecipeRgbaDart = int Function(
  ffi.Pointer<ffi.Float>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
);

typedef _RecipeToYf4Native = ffi.Int32 Function(
  ffi.Pointer<ffi.Float>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
);
typedef _RecipeToYf4Dart = int Function(
  ffi.Pointer<ffi.Float>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
);

typedef _RecipeToCubeNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Float>,
  ffi.Size,
  ffi.Uint32,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
);
typedef _RecipeToCubeDart = int Function(
  ffi.Pointer<ffi.Float>,
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
);

class AudioAnalysisResult {
  const AudioAnalysisResult({
    required this.sampleRate,
    required this.durationMs,
    required this.autoStartMs,
    required this.autoEndMs,
    required this.peaks,
  });

  final int sampleRate;
  final int durationMs;
  final int autoStartMs;
  final int autoEndMs;
  final List<double> peaks;
}

typedef _ExtractPoseNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Size,
  ffi.Uint8,
  ffi.Uint8,
  ffi.Pointer<ffi.Uint16>,
  ffi.Size,
);
typedef _ExtractPoseDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  int,
  int,
  ffi.Pointer<ffi.Uint16>,
  int,
);

typedef _ApplyCubeRgbaNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Size,
);
typedef _ApplyCubeRgbaDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
);

typedef _ApplyYf4RgbaNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Size,
);
typedef _ApplyYf4RgbaDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
);

typedef _AnalyzeQualityNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Size,
  ffi.Pointer<ffi.Uint64>,
  ffi.Pointer<ffi.Float>,
);
typedef _AnalyzeQualityDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Uint64>,
  ffi.Pointer<ffi.Float>,
);

typedef _AnalyzeQualityV2Native = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Size,
  ffi.Pointer<ffi.Uint64>,
  ffi.Pointer<ffi.Uint64>,
  ffi.Pointer<ffi.Float>,
);
typedef _AnalyzeQualityV2Dart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Uint64>,
  ffi.Pointer<ffi.Uint64>,
  ffi.Pointer<ffi.Float>,
);

typedef _RegionSharpnessNative = ffi.Float Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Size,
  ffi.Float,
  ffi.Float,
  ffi.Float,
  ffi.Float,
);
typedef _RegionSharpnessDart = double Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  double,
  double,
  double,
  double,
);

typedef _BytesOutNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
);
typedef _BytesOutDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
);

typedef _DecodeNefRgbaNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Uint32,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint32>,
  ffi.Pointer<ffi.Uint32>,
);
typedef _DecodeNefRgbaDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint32>,
  ffi.Pointer<ffi.Uint32>,
);

typedef _DecodeNefToTiff16FileNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint32>,
  ffi.Pointer<ffi.Uint32>,
);
typedef _DecodeNefToTiff16FileDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint32>,
  ffi.Pointer<ffi.Uint32>,
);

typedef _EncodeRgbaJpegFileNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Uint32,
  ffi.Uint32,
  ffi.Uint8,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
);
typedef _EncodeRgbaJpegFileDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
);

typedef _EncodeRgbaJpegWithExifFileNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Uint32,
  ffi.Uint32,
  ffi.Uint8,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
);
typedef _EncodeRgbaJpegWithExifFileDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
);

typedef _EncodeRgbaTiff16FileNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Uint32,
  ffi.Uint32,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
);
typedef _EncodeRgbaTiff16FileDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
);

typedef _DecodeImageFileRgbaNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Uint32,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint32>,
  ffi.Pointer<ffi.Uint32>,
);
typedef _DecodeImageFileRgbaDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint32>,
  ffi.Pointer<ffi.Uint32>,
);

typedef _ComputeHistogramNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Uint32,
  ffi.Uint32,
  ffi.Pointer<ffi.Uint32>,
);
typedef _ComputeHistogramDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Uint32>,
);

typedef _DevelopFilmRgbaNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Uint32,
  ffi.Uint32,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Float,
  ffi.Float,
  ffi.Float,
  ffi.Float,
  ffi.Uint32,
  ffi.Uint32,
);
typedef _DevelopFilmRgbaDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  double,
  double,
  double,
  double,
  int,
  int,
);

class DecodedRgbaImage {
  const DecodedRgbaImage({
    required this.rgba,
    required this.width,
    required this.height,
  });

  final Uint8List rgba;
  final int width;
  final int height;
}

class HistogramData {
  const HistogramData({
    required this.r,
    required this.g,
    required this.b,
    required this.luma,
  });

  final List<int> r;
  final List<int> g;
  final List<int> b;
  final List<int> luma;
}

class QualityResult {
  const QualityResult({
    required this.dhash,
    this.phash = 0,
    required this.sharpness,
    required this.highlightClipPct,
    required this.shadowClipPct,
    required this.meanLuma,
  });

  final int dhash;
  final int phash;
  final double sharpness;
  final double highlightClipPct;
  final double shadowClipPct;
  final double meanLuma;
}

/// Direct `dart:ffi` binding to `z30_core_api.dll` / `.dylib` alongside the executable.
class Z30NativeCore {
  Z30NativeCore._(ffi.DynamicLibrary lib)
      : _crc32 = lib.lookupFunction<_Crc32Native, _Crc32Dart>('z30_crc32'),
        _validatePose = lib.lookupFunction<_ValidatePoseNative, _ValidatePoseDart>('z30_validate_pose_bin'),
        _findNefJpeg = lib.lookupFunction<_FindNefJpegNative, _FindNefJpegDart>('z30_find_nef_jpeg'),
        _cubeToYf4 = lib.lookupFunction<_CubeToYf4Native, _CubeToYf4Dart>('z30_cube_to_direct_isp_yf4'),
        _extractPose = lib.lookupFunction<_ExtractPoseNative, _ExtractPoseDart>('z30_extract_pose_segments') {
    try {
      _applyCubeRgba = lib.lookupFunction<_ApplyCubeRgbaNative, _ApplyCubeRgbaDart>('z30_apply_cube_rgba');
    } catch (_) {}
    try {
      _applyYf4Rgba = lib.lookupFunction<_ApplyYf4RgbaNative, _ApplyYf4RgbaDart>('z30_apply_yf4_1kb_rgba');
    } catch (_) {}
    try {
      _analyzeQuality = lib.lookupFunction<_AnalyzeQualityNative, _AnalyzeQualityDart>('z30_analyze_quality_rgba');
    } catch (_) {}
    try {
      _analyzeQualityV2 = lib.lookupFunction<_AnalyzeQualityV2Native, _AnalyzeQualityV2Dart>('z30_analyze_quality_v2_rgba');
    } catch (_) {}
    try {
      _regionSharpness = lib.lookupFunction<_RegionSharpnessNative, _RegionSharpnessDart>('z30_region_sharpness_rgba');
    } catch (_) {}
    try {
      _extractExifJson = lib.lookupFunction<_BytesOutNative, _BytesOutDart>('z30_extract_exif_json');
    } catch (_) {}
    try {
      _md5Hex = lib.lookupFunction<_BytesOutNative, _BytesOutDart>('z30_md5_hex');
    } catch (_) {}
    try {
      _cubeToDltpV5 = lib.lookupFunction<_CubeToYf4Native, _CubeToYf4Dart>('z30_cube_to_dltp_v5_yf4');
    } catch (_) {}
    try {
      _cubeToLinearV1 = lib.lookupFunction<_CubeToYf4Native, _CubeToYf4Dart>('z30_cube_to_linear_v1_yf4');
    } catch (_) {}
    try {
      _np3ToYf4 = lib.lookupFunction<_Np3ToYf4Native, _Np3ToYf4Dart>('z30_np3_to_direct_isp_yf4');
    } catch (_) {}
    try {
      _applyNp3Rgba = lib.lookupFunction<_ApplyNp3RgbaNative, _ApplyNp3RgbaDart>('z30_apply_np3_rgba');
    } catch (_) {}
    try {
      _audioAnalyze = lib.lookupFunction<_AudioAnalyzeNative, _AudioAnalyzeDart>('z30_audio_analyze');
    } catch (_) {}
    try {
      _audioRenderWav = lib.lookupFunction<_AudioRenderWavNative, _AudioRenderWavDart>('z30_audio_render_wav');
    } catch (_) {}
    try {
      _audioPresetWav = lib.lookupFunction<_AudioPresetWavNative, _AudioPresetWavDart>('z30_audio_preset_wav');
    } catch (_) {}
    try {
      _fitRecipe = lib.lookupFunction<_FitRecipeNative, _FitRecipeDart>('z30_fit_color_recipe_rgba');
    } catch (_) {}
    try {
      _applyRecipeRgba = lib.lookupFunction<_ApplyRecipeRgbaNative, _ApplyRecipeRgbaDart>('z30_apply_color_recipe_rgba');
    } catch (_) {}
    try {
      _recipeToYf4 = lib.lookupFunction<_RecipeToYf4Native, _RecipeToYf4Dart>('z30_color_recipe_to_direct_isp_yf4');
    } catch (_) {}
    try {
      _recipeToCube = lib.lookupFunction<_RecipeToCubeNative, _RecipeToCubeDart>('z30_color_recipe_to_cube');
    } catch (_) {}
    try {
      _decodeNefRgba = lib.lookupFunction<_DecodeNefRgbaNative, _DecodeNefRgbaDart>('z30_decode_nef_rgba');
    } catch (_) {}
    try {
      _decodeNefToTiff16File = lib.lookupFunction<_DecodeNefToTiff16FileNative, _DecodeNefToTiff16FileDart>('z30_decode_nef_to_tiff16_file');
    } catch (_) {}
    try {
      _computeHistogram = lib.lookupFunction<_ComputeHistogramNative, _ComputeHistogramDart>('z30_compute_histogram_rgba');
    } catch (_) {}
    try {
      _developFilmRgba = lib.lookupFunction<_DevelopFilmRgbaNative, _DevelopFilmRgbaDart>('z30_develop_film_rgba');
    } catch (_) {}
    try {
      _encodeRgbaJpegFile = lib.lookupFunction<_EncodeRgbaJpegFileNative, _EncodeRgbaJpegFileDart>('z30_encode_rgba_jpeg_file');
    } catch (_) {}
    try {
      _encodeRgbaJpegWithExifFile = lib.lookupFunction<_EncodeRgbaJpegWithExifFileNative, _EncodeRgbaJpegWithExifFileDart>('z30_encode_rgba_jpeg_with_exif_file');
    } catch (_) {}
    try {
      _encodeRgbaTiff16File = lib.lookupFunction<_EncodeRgbaTiff16FileNative, _EncodeRgbaTiff16FileDart>('z30_encode_rgba_tiff16_file');
    } catch (_) {}
    try {
      _decodeImageFileRgba = lib.lookupFunction<_DecodeImageFileRgbaNative, _DecodeImageFileRgbaDart>('z30_decode_image_file_rgba');
    } catch (_) {}
  }

  static const int dltpV5FileBytes = 17306112;
  static const int linearV1FileBytes = 67109888;
  static const int aiRecipeFloatCount = 107;

  final _Crc32Dart _crc32;
  final _ValidatePoseDart _validatePose;
  final _FindNefJpegDart _findNefJpeg;
  final _CubeToYf4Dart _cubeToYf4;
  final _ExtractPoseDart _extractPose;
  _ApplyCubeRgbaDart? _applyCubeRgba;
  _ApplyYf4RgbaDart? _applyYf4Rgba;
  _AnalyzeQualityDart? _analyzeQuality;
  _AnalyzeQualityV2Dart? _analyzeQualityV2;
  _RegionSharpnessDart? _regionSharpness;
  _BytesOutDart? _extractExifJson;
  _BytesOutDart? _md5Hex;
  _CubeToYf4Dart? _cubeToDltpV5;
  _CubeToYf4Dart? _cubeToLinearV1;
  _Np3ToYf4Dart? _np3ToYf4;
  _ApplyNp3RgbaDart? _applyNp3Rgba;
  _AudioAnalyzeDart? _audioAnalyze;
  _AudioRenderWavDart? _audioRenderWav;
  _AudioPresetWavDart? _audioPresetWav;
  _FitRecipeDart? _fitRecipe;
  _ApplyRecipeRgbaDart? _applyRecipeRgba;
  _RecipeToYf4Dart? _recipeToYf4;
  _RecipeToCubeDart? _recipeToCube;
  _DecodeNefRgbaDart? _decodeNefRgba;
  _DecodeNefToTiff16FileDart? _decodeNefToTiff16File;
  _ComputeHistogramDart? _computeHistogram;
  _DevelopFilmRgbaDart? _developFilmRgba;
  _EncodeRgbaJpegFileDart? _encodeRgbaJpegFile;
  _EncodeRgbaJpegWithExifFileDart? _encodeRgbaJpegWithExifFile;
  _EncodeRgbaTiff16FileDart? _encodeRgbaTiff16File;
  _DecodeImageFileRgbaDart? _decodeImageFileRgba;

  static Z30NativeCore? _instance;
  static bool _attempted = false;
  static String? libraryPath;

  static Z30NativeCore? tryLoad() {
    if (_attempted) return _instance;
    _attempted = true;
    final libName = Platform.isWindows
        ? 'z30_core_api.dll'
        : Platform.isMacOS
            ? 'libz30_core_api.dylib'
            : Platform.isIOS
                ? 'z30_core_api.framework/z30_core_api'
                : 'libz30_core_api.so';
    final sep = Platform.pathSeparator;
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final macFrameworksDir = Platform.isMacOS && exeDir.endsWith('/Contents/MacOS')
        ? '${File(Platform.resolvedExecutable).parent.parent.path}/Frameworks'
        : null;
    final candidates = (Platform.isAndroid || Platform.isIOS)
        ? [libName]
        : [
            if (macFrameworksDir != null) '$macFrameworksDir/$libName',
            '$exeDir$sep$libName',
            'rust${sep}target${sep}release$sep$libName',
            '..${sep}rust${sep}target${sep}release$sep$libName',
            libName,
          ];
    for (final path in candidates) {
      try {
        if (path == libName || File(path).existsSync()) {
          _instance = Z30NativeCore._(ffi.DynamicLibrary.open(path));
          libraryPath = path;
          return _instance;
        }
      } catch (_) {}
    }
    return null;
  }

  /// Opens `z30_core_api` directly inside a background `Isolate` without touching main-isolate cache.
  static Z30NativeCore? openAt(String? path) {
    if (path == null || path.isEmpty) return null;
    try {
      return Z30NativeCore._(ffi.DynamicLibrary.open(path));
    } catch (_) {
      return null;
    }
  }

  int crc32(Uint8List data) {
    final ptr = calloc<ffi.Uint8>(data.isEmpty ? 1 : data.length);
    try {
      if (data.isNotEmpty) ptr.asTypedList(data.length).setAll(0, data);
      return _crc32(ptr, data.length);
    } finally {
      calloc.free(ptr);
    }
  }

  int? validatePoseBin(Uint8List data) {
    final ptr = calloc<ffi.Uint8>(data.isEmpty ? 1 : data.length);
    try {
      if (data.isNotEmpty) ptr.asTypedList(data.length).setAll(0, data);
      final n = _validatePose(ptr, data.length);
      return n > 0 ? n : null;
    } finally {
      calloc.free(ptr);
    }
  }

  Uint8List? extractNefJpeg(Uint8List nefBytes) {
    final ptr = calloc<ffi.Uint8>(nefBytes.isEmpty ? 1 : nefBytes.length);
    final outOff = calloc<ffi.Size>(1);
    final outLen = calloc<ffi.Size>(1);
    try {
      if (nefBytes.isNotEmpty) ptr.asTypedList(nefBytes.length).setAll(0, nefBytes);
      if (_findNefJpeg(ptr, nefBytes.length, outOff, outLen) != 1) return null;
      final off = outOff.value;
      final len = outLen.value;
      return Uint8List.fromList(nefBytes.sublist(off, off + len));
    } finally {
      calloc.free(ptr);
      calloc.free(outOff);
      calloc.free(outLen);
    }
  }

  Uint8List? cubeToDirectIspYf4(String cubeText, String label) {
    final cBytes = Uint8List.fromList(cubeText.codeUnits);
    final lBytes = Uint8List.fromList(label.codeUnits);
    final cPtr = calloc<ffi.Uint8>(cBytes.length);
    final lPtr = calloc<ffi.Uint8>(lBytes.isEmpty ? 1 : lBytes.length);
    final outPtr = calloc<ffi.Uint8>(1024);
    try {
      cPtr.asTypedList(cBytes.length).setAll(0, cBytes);
      if (lBytes.isNotEmpty) lPtr.asTypedList(lBytes.length).setAll(0, lBytes);
      final written = _cubeToYf4(cPtr, cBytes.length, lPtr, lBytes.length, outPtr, 1024);
      if (written != 1024) return null;
      return Uint8List.fromList(outPtr.asTypedList(1024));
    } finally {
      calloc.free(cPtr);
      calloc.free(lPtr);
      calloc.free(outPtr);
    }
  }

  Uint8List? cubeToDltpV5Yf4(String cubeText, String label) {
    final fn = _cubeToDltpV5;
    if (fn == null) return null;
    final cBytes = Uint8List.fromList(cubeText.codeUnits);
    final lBytes = Uint8List.fromList(label.codeUnits);
    final cPtr = calloc<ffi.Uint8>(cBytes.length);
    final lPtr = calloc<ffi.Uint8>(lBytes.isEmpty ? 1 : lBytes.length);
    final outPtr = calloc<ffi.Uint8>(dltpV5FileBytes);
    try {
      cPtr.asTypedList(cBytes.length).setAll(0, cBytes);
      if (lBytes.isNotEmpty) lPtr.asTypedList(lBytes.length).setAll(0, lBytes);
      final written = fn(cPtr, cBytes.length, lPtr, lBytes.length, outPtr, dltpV5FileBytes);
      if (written != dltpV5FileBytes) return null;
      return Uint8List.fromList(outPtr.asTypedList(dltpV5FileBytes));
    } finally {
      calloc.free(cPtr);
      calloc.free(lPtr);
      calloc.free(outPtr);
    }
  }

  Uint8List? cubeToLinearV1Yf4(String cubeText, String label) {
    final fn = _cubeToLinearV1;
    if (fn == null) return null;
    final cBytes = Uint8List.fromList(cubeText.codeUnits);
    final lBytes = Uint8List.fromList(label.codeUnits);
    final cPtr = calloc<ffi.Uint8>(cBytes.length);
    final lPtr = calloc<ffi.Uint8>(lBytes.isEmpty ? 1 : lBytes.length);
    final outPtr = calloc<ffi.Uint8>(linearV1FileBytes);
    try {
      cPtr.asTypedList(cBytes.length).setAll(0, cBytes);
      if (lBytes.isNotEmpty) lPtr.asTypedList(lBytes.length).setAll(0, lBytes);
      final written = fn(cPtr, cBytes.length, lPtr, lBytes.length, outPtr, linearV1FileBytes);
      if (written != linearV1FileBytes) return null;
      return Uint8List.fromList(outPtr.asTypedList(linearV1FileBytes));
    } finally {
      calloc.free(cPtr);
      calloc.free(lPtr);
      calloc.free(outPtr);
    }
  }

  Uint8List? np3ToDirectIspYf4(Uint8List np3Bytes) {
    final fn = _np3ToYf4;
    if (fn == null || np3Bytes.isEmpty) return null;
    final inPtr = calloc<ffi.Uint8>(np3Bytes.length);
    final outPtr = calloc<ffi.Uint8>(1024);
    try {
      inPtr.asTypedList(np3Bytes.length).setAll(0, np3Bytes);
      final written = fn(inPtr, np3Bytes.length, outPtr, 1024);
      if (written != 1024) return null;
      return Uint8List.fromList(outPtr.asTypedList(1024));
    } finally {
      calloc.free(inPtr);
      calloc.free(outPtr);
    }
  }

  Uint8List? applyNp3Rgba(Uint8List np3Bytes, Uint8List rgba, int width, int height) {
    final fn = _applyNp3Rgba;
    if (fn == null || np3Bytes.isEmpty) return null;
    final inPtr = calloc<ffi.Uint8>(np3Bytes.length);
    final pPtr = calloc<ffi.Uint8>(rgba.length);
    try {
      inPtr.asTypedList(np3Bytes.length).setAll(0, np3Bytes);
      pPtr.asTypedList(rgba.length).setAll(0, rgba);
      if (fn(inPtr, np3Bytes.length, pPtr, width, height) != 1) return null;
      return Uint8List.fromList(pPtr.asTypedList(rgba.length));
    } finally {
      calloc.free(inPtr);
      calloc.free(pPtr);
    }
  }

  AudioAnalysisResult? analyzeAudio(Uint8List rawAudio, {int peakBins = 160}) {
    final fn = _audioAnalyze;
    if (fn == null || rawAudio.isEmpty) return null;
    final inPtr = calloc<ffi.Uint8>(rawAudio.length);
    final infoPtr = calloc<ffi.Uint32>(4);
    final peaksPtr = calloc<ffi.Float>(peakBins);
    try {
      inPtr.asTypedList(rawAudio.length).setAll(0, rawAudio);
      if (fn(inPtr, rawAudio.length, infoPtr, peaksPtr, peakBins) != 1) return null;
      final info = infoPtr.asTypedList(4);
      final pk = peaksPtr.asTypedList(peakBins);
      return AudioAnalysisResult(
        sampleRate: info[0],
        durationMs: info[1],
        autoStartMs: info[2],
        autoEndMs: info[3],
        peaks: [for (var i = 0; i < peakBins; i++) pk[i]],
      );
    } finally {
      calloc.free(inPtr);
      calloc.free(infoPtr);
      calloc.free(peaksPtr);
    }
  }

  Uint8List? renderShutterWav(
    Uint8List rawAudio, {
    required int startMs,
    required int endMs,
    int targetSampleRate = 8000,
    bool normalize = true,
    int fadeOutMs = 12,
  }) {
    final fn = _audioRenderWav;
    if (fn == null || rawAudio.isEmpty) return null;
    const cap = 512 * 1024; // Plenty for 1.5s @ 48kHz mono PCM (~144 KB)
    final inPtr = calloc<ffi.Uint8>(rawAudio.length);
    final outPtr = calloc<ffi.Uint8>(cap);
    try {
      inPtr.asTypedList(rawAudio.length).setAll(0, rawAudio);
      final written = fn(
        inPtr,
        rawAudio.length,
        startMs,
        endMs,
        targetSampleRate,
        normalize ? 1 : 0,
        fadeOutMs,
        outPtr,
        cap,
      );
      if (written <= 44) return null;
      return Uint8List.fromList(outPtr.asTypedList(written));
    } finally {
      calloc.free(inPtr);
      calloc.free(outPtr);
    }
  }

  Uint8List? synthShutterPresetWav(int presetId, {int targetSampleRate = 8000}) {
    final fn = _audioPresetWav;
    if (fn == null) return null;
    const cap = 512 * 1024;
    final outPtr = calloc<ffi.Uint8>(cap);
    try {
      final written = fn(presetId, targetSampleRate, outPtr, cap);
      if (written <= 44) return null;
      return Uint8List.fromList(outPtr.asTypedList(written));
    } finally {
      calloc.free(outPtr);
    }
  }

  Uint8List? applyCubeRgba(String cubeText, Uint8List rgba, int width, int height) {
    final fn = _applyCubeRgba;
    if (fn == null) return null;
    final cBytes = Uint8List.fromList(cubeText.codeUnits);
    final cPtr = calloc<ffi.Uint8>(cBytes.length);
    final pPtr = calloc<ffi.Uint8>(rgba.length);
    try {
      cPtr.asTypedList(cBytes.length).setAll(0, cBytes);
      pPtr.asTypedList(rgba.length).setAll(0, rgba);
      if (fn(cPtr, cBytes.length, pPtr, width, height) != 1) return null;
      return Uint8List.fromList(pPtr.asTypedList(rgba.length));
    } finally {
      calloc.free(cPtr);
      calloc.free(pPtr);
    }
  }

  Uint8List? applyYf4Rgba(Uint8List yf4, Uint8List rgba, int width, int height) {
    final fn = _applyYf4Rgba;
    if (fn == null) return null;
    final yPtr = calloc<ffi.Uint8>(yf4.length);
    final pPtr = calloc<ffi.Uint8>(rgba.length);
    try {
      yPtr.asTypedList(yf4.length).setAll(0, yf4);
      pPtr.asTypedList(rgba.length).setAll(0, rgba);
      if (fn(yPtr, yf4.length, pPtr, width, height) != 1) return null;
      return Uint8List.fromList(pPtr.asTypedList(rgba.length));
    } finally {
      calloc.free(yPtr);
      calloc.free(pPtr);
    }
  }

  QualityResult? analyzeQualityRgba(Uint8List rgba, int width, int height) {
    final fnV2 = _analyzeQualityV2;
    if (fnV2 != null) {
      final pPtr = calloc<ffi.Uint8>(rgba.length);
      final dhashPtr = calloc<ffi.Uint64>(1);
      final phashPtr = calloc<ffi.Uint64>(1);
      final metricsPtr = calloc<ffi.Float>(4);
      try {
        pPtr.asTypedList(rgba.length).setAll(0, rgba);
        if (fnV2(pPtr, width, height, dhashPtr, phashPtr, metricsPtr) != 1) return null;
        final m = metricsPtr.asTypedList(4);
        return QualityResult(
          dhash: dhashPtr.value,
          phash: phashPtr.value,
          sharpness: m[0],
          highlightClipPct: m[1],
          shadowClipPct: m[2],
          meanLuma: m[3],
        );
      } finally {
        calloc.free(pPtr);
        calloc.free(dhashPtr);
        calloc.free(phashPtr);
        calloc.free(metricsPtr);
      }
    }
    final fn = _analyzeQuality;
    if (fn == null) return null;
    final pPtr = calloc<ffi.Uint8>(rgba.length);
    final dhashPtr = calloc<ffi.Uint64>(1);
    final metricsPtr = calloc<ffi.Float>(4);
    try {
      pPtr.asTypedList(rgba.length).setAll(0, rgba);
      if (fn(pPtr, width, height, dhashPtr, metricsPtr) != 1) return null;
      final m = metricsPtr.asTypedList(4);
      return QualityResult(
        dhash: dhashPtr.value,
        phash: dhashPtr.value,
        sharpness: m[0],
        highlightClipPct: m[1],
        shadowClipPct: m[2],
        meanLuma: m[3],
      );
    } finally {
      calloc.free(pPtr);
      calloc.free(dhashPtr);
      calloc.free(metricsPtr);
    }
  }

  double? regionSharpnessRgba(
    Uint8List rgba,
    int width,
    int height, {
    required double cx,
    required double cy,
    double halfW = 0.14,
    double halfH = 0.14,
  }) {
    final fn = _regionSharpness;
    if (fn == null || rgba.isEmpty) return null;
    final pPtr = calloc<ffi.Uint8>(rgba.length);
    try {
      pPtr.asTypedList(rgba.length).setAll(0, rgba);
      return fn(pPtr, width, height, cx, cy, halfW, halfH);
    } finally {
      calloc.free(pPtr);
    }
  }

  Map<String, dynamic>? extractExifJson(Uint8List fileBytes) {
    final fn = _extractExifJson;
    if (fn == null || fileBytes.isEmpty) return null;
    final inPtr = calloc<ffi.Uint8>(fileBytes.length);
    const cap = 4096;
    final outPtr = calloc<ffi.Uint8>(cap);
    try {
      inPtr.asTypedList(fileBytes.length).setAll(0, fileBytes);
      final n = fn(inPtr, fileBytes.length, outPtr, cap);
      if (n <= 0) return null;
      final text = utf8.decode(outPtr.asTypedList(n), allowMalformed: true);
      return jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      return null;
    } finally {
      calloc.free(inPtr);
      calloc.free(outPtr);
    }
  }

  String? md5Hex(Uint8List bytes) {
    final fn = _md5Hex;
    if (fn == null) return null;
    final inPtr = calloc<ffi.Uint8>(bytes.isEmpty ? 1 : bytes.length);
    final outPtr = calloc<ffi.Uint8>(32);
    try {
      if (bytes.isNotEmpty) inPtr.asTypedList(bytes.length).setAll(0, bytes);
      final n = fn(inPtr, bytes.length, outPtr, 32);
      if (n != 32) return null;
      return ascii.decode(outPtr.asTypedList(32));
    } catch (_) {
      return null;
    } finally {
      calloc.free(inPtr);
      calloc.free(outPtr);
    }
  }

  static int hammingDistance(int a, int b) {
    var x = a ^ b;
    var count = 0;
    while (x != 0) {
      x &= x - 1;
      count++;
    }
    return count;
  }

  List<List<int>> extractPoseSegments(
    Uint8List gray,
    int width,
    int height, {
    int threshold = 160,
    bool darkIsStroke = true,
    int maxSegments = 200,
  }) {
    final gPtr = calloc<ffi.Uint8>(gray.length);
    final outPtr = calloc<ffi.Uint16>(maxSegments * 4);
    try {
      gPtr.asTypedList(gray.length).setAll(0, gray);
      final count = _extractPose(
        gPtr,
        width,
        height,
        threshold,
        darkIsStroke ? 1 : 0,
        outPtr,
        maxSegments,
      );
      if (count <= 0) return const [];
      final flat = outPtr.asTypedList(count * 4);
      return [
        for (var i = 0; i < count; i++)
          [flat[i * 4], flat[i * 4 + 1], flat[i * 4 + 2], flat[i * 4 + 3]],
      ];
    } finally {
      calloc.free(gPtr);
      calloc.free(outPtr);
    }
  }

  List<double>? fitColorRecipeRgba(
    Uint8List refRgba,
    int refW,
    int refH, {
    Uint8List? srcRgba,
    int srcW = 0,
    int srcH = 0,
  }) {
    final fn = _fitRecipe;
    if (fn == null || refRgba.isEmpty || refW <= 0 || refH <= 0) return null;
    final refPtr = calloc<ffi.Uint8>(refRgba.length);
    ffi.Pointer<ffi.Uint8> srcPtr = ffi.nullptr;
    final outPtr = calloc<ffi.Float>(aiRecipeFloatCount);
    try {
      refPtr.asTypedList(refRgba.length).setAll(0, refRgba);
      if (srcRgba != null && srcRgba.isNotEmpty && srcW > 0 && srcH > 0) {
        srcPtr = calloc<ffi.Uint8>(srcRgba.length);
        srcPtr.asTypedList(srcRgba.length).setAll(0, srcRgba);
      }
      final n = fn(refPtr, refW, refH, srcPtr, srcW, srcH, outPtr, aiRecipeFloatCount);
      if (n != aiRecipeFloatCount) return null;
      final list = outPtr.asTypedList(aiRecipeFloatCount);
      return [for (var i = 0; i < aiRecipeFloatCount; i++) list[i].toDouble()];
    } finally {
      calloc.free(refPtr);
      if (srcPtr != ffi.nullptr) calloc.free(srcPtr);
      calloc.free(outPtr);
    }
  }

  Uint8List? applyColorRecipeRgba(List<double> floats107, Uint8List rgba, int width, int height) {
    final fn = _applyRecipeRgba;
    if (fn == null || floats107.length < aiRecipeFloatCount || rgba.isEmpty) return null;
    final fPtr = calloc<ffi.Float>(aiRecipeFloatCount);
    final pPtr = calloc<ffi.Uint8>(rgba.length);
    try {
      final fList = fPtr.asTypedList(aiRecipeFloatCount);
      for (var i = 0; i < aiRecipeFloatCount; i++) {
        fList[i] = floats107[i];
      }
      pPtr.asTypedList(rgba.length).setAll(0, rgba);
      if (fn(fPtr, aiRecipeFloatCount, pPtr, width, height) != 1) return null;
      return Uint8List.fromList(pPtr.asTypedList(rgba.length));
    } finally {
      calloc.free(fPtr);
      calloc.free(pPtr);
    }
  }

  Uint8List? colorRecipeToDirectIspYf4(List<double> floats107, String label) {
    final fn = _recipeToYf4;
    if (fn == null || floats107.length < aiRecipeFloatCount) return null;
    final fPtr = calloc<ffi.Float>(aiRecipeFloatCount);
    final lBytes = Uint8List.fromList(utf8.encode(label));
    final lPtr = calloc<ffi.Uint8>(lBytes.isEmpty ? 1 : lBytes.length);
    final outPtr = calloc<ffi.Uint8>(1024);
    try {
      final fList = fPtr.asTypedList(aiRecipeFloatCount);
      for (var i = 0; i < aiRecipeFloatCount; i++) {
        fList[i] = floats107[i];
      }
      if (lBytes.isNotEmpty) lPtr.asTypedList(lBytes.length).setAll(0, lBytes);
      final n = fn(fPtr, aiRecipeFloatCount, lPtr, lBytes.length, outPtr, 1024);
      if (n != 1024) return null;
      return Uint8List.fromList(outPtr.asTypedList(1024));
    } finally {
      calloc.free(fPtr);
      calloc.free(lPtr);
      calloc.free(outPtr);
    }
  }

  String? colorRecipeToCubeText(List<double> floats107, String title, {int size = 33}) {
    final fn = _recipeToCube;
    if (fn == null || floats107.length < aiRecipeFloatCount) return null;
    final fPtr = calloc<ffi.Float>(aiRecipeFloatCount);
    final tBytes = Uint8List.fromList(utf8.encode(title));
    final tPtr = calloc<ffi.Uint8>(tBytes.isEmpty ? 1 : tBytes.length);
    const cap = 2 * 1024 * 1024; // Plenty for 33^3 .cube (~1.0 MiB)
    final outPtr = calloc<ffi.Uint8>(cap);
    try {
      final fList = fPtr.asTypedList(aiRecipeFloatCount);
      for (var i = 0; i < aiRecipeFloatCount; i++) {
        fList[i] = floats107[i];
      }
      if (tBytes.isNotEmpty) tPtr.asTypedList(tBytes.length).setAll(0, tBytes);
      final n = fn(fPtr, aiRecipeFloatCount, size, tPtr, tBytes.length, outPtr, cap);
      if (n <= 0) return null;
      return String.fromCharCodes(outPtr.asTypedList(n));
    } finally {
      calloc.free(fPtr);
      calloc.free(tPtr);
      calloc.free(outPtr);
    }
  }

  /// Decodes raw NEF Bayer sensor data to sRGB RGBA (bypassing in-camera JPEG look).
  DecodedRgbaImage? decodeNefRgba(Uint8List nefBytes, {int maxDim = 1600}) {
    final fn = _decodeNefRgba;
    if (fn == null || nefBytes.isEmpty) return null;
    final inPtr = calloc<ffi.Uint8>(nefBytes.length);
    final edge = maxDim > 0 ? maxDim : 6400;
    final cap = edge * edge * 4;
    final outPtr = calloc<ffi.Uint8>(cap);
    final wPtr = calloc<ffi.Uint32>(1);
    final hPtr = calloc<ffi.Uint32>(1);
    try {
      inPtr.asTypedList(nefBytes.length).setAll(0, nefBytes);
      final n = fn(inPtr, nefBytes.length, maxDim, outPtr, cap, wPtr, hPtr);
      if (n <= 0) return null;
      return DecodedRgbaImage(
        rgba: Uint8List.fromList(outPtr.asTypedList(n)),
        width: wPtr.value,
        height: hPtr.value,
      );
    } finally {
      calloc.free(inPtr);
      calloc.free(outPtr);
      calloc.free(wPtr);
      calloc.free(hPtr);
    }
  }

  /// Computes 256-bin R, G, B, Luma histogram for an RGBA buffer.
  HistogramData? computeHistogramRgba(Uint8List rgba, int width, int height) {
    final fn = _computeHistogram;
    if (fn == null || rgba.isEmpty || width <= 0 || height <= 0) return null;
    final pPtr = calloc<ffi.Uint8>(rgba.length);
    final outPtr = calloc<ffi.Uint32>(1024);
    try {
      pPtr.asTypedList(rgba.length).setAll(0, rgba);
      if (fn(pPtr, width, height, outPtr) != 1) return null;
      final flat = outPtr.asTypedList(1024);
      return HistogramData(
        r: List<int>.from(flat.sublist(0, 256)),
        g: List<int>.from(flat.sublist(256, 512)),
        b: List<int>.from(flat.sublist(512, 768)),
        luma: List<int>.from(flat.sublist(768, 1024)),
      );
    } finally {
      calloc.free(pPtr);
      calloc.free(outPtr);
    }
  }

  /// Fast film darkroom pipeline in-place copy on RGBA.
  Uint8List? developFilmRgba(
    Uint8List rgba,
    int width,
    int height, {
    String? cubeText,
    double strength = 1.0,
    double exposureEv = 0.0,
    double tempShift = 0.0,
    double grainLevel = 0.0,
    int burnMode = 0,
    int seed = 0,
  }) {
    final fn = _developFilmRgba;
    if (fn == null || rgba.isEmpty || width <= 0 || height <= 0) return null;
    final pPtr = calloc<ffi.Uint8>(rgba.length);
    final cubeBytes = (cubeText != null && cubeText.isNotEmpty)
        ? Uint8List.fromList(utf8.encode(cubeText))
        : null;
    final cPtr = cubeBytes != null ? calloc<ffi.Uint8>(cubeBytes.length) : ffi.nullptr;
    try {
      pPtr.asTypedList(rgba.length).setAll(0, rgba);
      if (cubeBytes != null) {
        cPtr.asTypedList(cubeBytes.length).setAll(0, cubeBytes);
      }
      final ret = fn(
        pPtr,
        width,
        height,
        cPtr,
        cubeBytes?.length ?? 0,
        strength,
        exposureEv,
        tempShift,
        grainLevel,
        burnMode,
        seed,
      );
      if (ret != 1) return null;
      return Uint8List.fromList(pPtr.asTypedList(rgba.length));
    } finally {
      calloc.free(pPtr);
      if (cPtr != ffi.nullptr) calloc.free(cPtr);
    }
  }

  static Future<DecodedRgbaImage?> decodeNefRgbaAsync(Uint8List nefBytes, {int maxDim = 1600}) {
    final libPath = libraryPath;
    return Isolate.run(() {
      final core = (libPath != null ? Z30NativeCore.openAt(libPath) : null) ?? Z30NativeCore.tryLoad();
      return core?.decodeNefRgba(nefBytes, maxDim: maxDim);
    });
  }

  /// Decodes a `.NEF`/RAW file via `rawler` full Bayer demosaicing directly into a 16-bit sRGB TIFF file.
  ({int width, int height})? decodeNefToTiff16File(String srcPath, String dstPath) {
    final fn = _decodeNefToTiff16File;
    if (fn == null || srcPath.isEmpty || dstPath.isEmpty) return null;
    final srcBytes = Uint8List.fromList(utf8.encode(srcPath));
    final dstBytes = Uint8List.fromList(utf8.encode(dstPath));
    final srcPtr = calloc<ffi.Uint8>(srcBytes.length);
    final dstPtr = calloc<ffi.Uint8>(dstBytes.length);
    final wPtr = calloc<ffi.Uint32>(1);
    final hPtr = calloc<ffi.Uint32>(1);
    try {
      srcPtr.asTypedList(srcBytes.length).setAll(0, srcBytes);
      dstPtr.asTypedList(dstBytes.length).setAll(0, dstBytes);
      final rc = fn(srcPtr, srcBytes.length, dstPtr, dstBytes.length, wPtr, hPtr);
      if (rc != 1) return null;
      return (width: wPtr.value, height: hPtr.value);
    } finally {
      calloc.free(srcPtr);
      calloc.free(dstPtr);
      calloc.free(wPtr);
      calloc.free(hPtr);
    }
  }

  /// Encodes an RGBA8 buffer directly into a true JPEG file on disk (`quality` 1..100).
  bool encodeRgbaToJpegFile(
    Uint8List rgba,
    int width,
    int height,
    String dstPath, {
    int quality = 92,
  }) {
    final fn = _encodeRgbaJpegFile;
    if (fn == null || rgba.isEmpty || width <= 0 || height <= 0 || dstPath.isEmpty) {
      return false;
    }
    final pathBytes = Uint8List.fromList(utf8.encode(dstPath));
    final rgbaPtr = calloc<ffi.Uint8>(rgba.length);
    final pathPtr = calloc<ffi.Uint8>(pathBytes.length);
    try {
      rgbaPtr.asTypedList(rgba.length).setAll(0, rgba);
      pathPtr.asTypedList(pathBytes.length).setAll(0, pathBytes);
      final rc = fn(rgbaPtr, width, height, quality.clamp(1, 100), pathPtr, pathBytes.length);
      return rc == 1;
    } finally {
      calloc.free(rgbaPtr);
      calloc.free(pathPtr);
    }
  }

  /// Encodes an RGBA8 buffer as a true baseline JPEG, preserving EXIF APP1 metadata from [srcPath]
  /// (with Orientation reset to 1 so viewers never double-rotate). Falls back cleanly to plain JPEG
  /// encoding if the older DLL symbol isn't present.
  bool encodeRgbaToJpegWithExifFile(
    Uint8List rgba,
    int width,
    int height,
    String dstPath, {
    String? srcPath,
    int quality = 92,
  }) {
    final fn = _encodeRgbaJpegWithExifFile;
    if (fn == null) {
      return encodeRgbaToJpegFile(rgba, width, height, dstPath, quality: quality);
    }
    if (rgba.isEmpty || width <= 0 || height <= 0 || dstPath.isEmpty) return false;
    final dstBytes = Uint8List.fromList(utf8.encode(dstPath));
    final srcBytes = (srcPath != null && srcPath.isNotEmpty)
        ? Uint8List.fromList(utf8.encode(srcPath))
        : null;
    final rgbaPtr = calloc<ffi.Uint8>(rgba.length);
    final dstPtr = calloc<ffi.Uint8>(dstBytes.length);
    final srcPtr = srcBytes != null ? calloc<ffi.Uint8>(srcBytes.length) : ffi.nullptr;
    try {
      rgbaPtr.asTypedList(rgba.length).setAll(0, rgba);
      dstPtr.asTypedList(dstBytes.length).setAll(0, dstBytes);
      if (srcBytes != null) {
        srcPtr.asTypedList(srcBytes.length).setAll(0, srcBytes);
      }
      final rc = fn(
        rgbaPtr,
        width,
        height,
        quality.clamp(1, 100),
        srcPtr,
        srcBytes?.length ?? 0,
        dstPtr,
        dstBytes.length,
      );
      return rc == 1;
    } finally {
      calloc.free(rgbaPtr);
      calloc.free(dstPtr);
      if (srcPtr != ffi.nullptr) calloc.free(srcPtr);
    }
  }

  static Future<bool> encodeRgbaToJpegWithExifFileAsync(
    Uint8List rgba,
    int width,
    int height,
    String dstPath, {
    String? srcPath,
    int quality = 92,
  }) {
    final libPath = libraryPath;
    return Isolate.run(() {
      final core = (libPath != null ? Z30NativeCore.openAt(libPath) : null) ?? Z30NativeCore.tryLoad();
      return core?.encodeRgbaToJpegWithExifFile(
            rgba,
            width,
            height,
            dstPath,
            srcPath: srcPath,
            quality: quality,
          ) ??
          false;
    });
  }

  /// Writes an RGBA8 buffer as a lossless uncompressed 16-bit RGB TIFF file (for Portrait Darkroom handoff).
  bool encodeRgbaToTiff16File(Uint8List rgba, int width, int height, String dstPath) {
    final fn = _encodeRgbaTiff16File;
    if (fn == null || rgba.isEmpty || width <= 0 || height <= 0 || dstPath.isEmpty) {
      return false;
    }
    final pathBytes = Uint8List.fromList(utf8.encode(dstPath));
    final rgbaPtr = calloc<ffi.Uint8>(rgba.length);
    final pathPtr = calloc<ffi.Uint8>(pathBytes.length);
    try {
      rgbaPtr.asTypedList(rgba.length).setAll(0, rgba);
      pathPtr.asTypedList(pathBytes.length).setAll(0, pathBytes);
      return fn(rgbaPtr, width, height, pathPtr, pathBytes.length) == 1;
    } finally {
      calloc.free(rgbaPtr);
      calloc.free(pathPtr);
    }
  }

  /// Decodes an image file (including 8/16-bit compressed or uncompressed `.tif`/`.tiff`) to RGBA8.
  DecodedRgbaImage? decodeImageFileRgba(String srcPath, {int maxDim = 1280}) {
    final fn = _decodeImageFileRgba;
    if (fn == null || srcPath.isEmpty) return null;
    final pathBytes = Uint8List.fromList(utf8.encode(srcPath));
    final pathPtr = calloc<ffi.Uint8>(pathBytes.length);
    final wPtr = calloc<ffi.Uint32>(1);
    final hPtr = calloc<ffi.Uint32>(1);
    try {
      pathPtr.asTypedList(pathBytes.length).setAll(0, pathBytes);
      // Fast single-pass attempt for preview sizes; probe-then-allocate for full-res
      final guessCap = maxDim > 0 ? maxDim * maxDim * 4 : 0;
      ffi.Pointer<ffi.Uint8> outPtr = guessCap > 0 ? calloc<ffi.Uint8>(guessCap) : ffi.nullptr;
      try {
        var rc = fn(pathPtr, pathBytes.length, maxDim, outPtr, guessCap, wPtr, hPtr);
        if (rc == -3 && wPtr.value > 0 && hPtr.value > 0) {
          if (outPtr != ffi.nullptr) calloc.free(outPtr);
          final exactCap = wPtr.value * hPtr.value * 4;
          outPtr = calloc<ffi.Uint8>(exactCap);
          rc = fn(pathPtr, pathBytes.length, maxDim, outPtr, exactCap, wPtr, hPtr);
        }
        if (rc <= 0 || wPtr.value <= 0 || hPtr.value <= 0) return null;
        return DecodedRgbaImage(
          rgba: Uint8List.fromList(outPtr.asTypedList(rc)),
          width: wPtr.value,
          height: hPtr.value,
        );
      } finally {
        if (outPtr != ffi.nullptr) calloc.free(outPtr);
      }
    } finally {
      calloc.free(pathPtr);
      calloc.free(wPtr);
      calloc.free(hPtr);
    }
  }

  static Future<DecodedRgbaImage?> decodeImageFileRgbaAsync(String srcPath, {int maxDim = 1280}) {
    final libPath = libraryPath;
    return Isolate.run(() {
      final core = (libPath != null ? Z30NativeCore.openAt(libPath) : null) ?? Z30NativeCore.tryLoad();
      return core?.decodeImageFileRgba(srcPath, maxDim: maxDim);
    });
  }

  static Future<bool> encodeRgbaToTiff16FileAsync(
    Uint8List rgba,
    int width,
    int height,
    String dstPath,
  ) {
    final libPath = libraryPath;
    return Isolate.run(() {
      final core = (libPath != null ? Z30NativeCore.openAt(libPath) : null) ?? Z30NativeCore.tryLoad();
      return core?.encodeRgbaToTiff16File(rgba, width, height, dstPath) ?? false;
    });
  }

  static Future<bool> encodeRgbaToJpegFileAsync(
    Uint8List rgba,
    int width,
    int height,
    String dstPath, {
    int quality = 92,
  }) {
    final libPath = libraryPath;
    return Isolate.run(() {
      final core = (libPath != null ? Z30NativeCore.openAt(libPath) : null) ?? Z30NativeCore.tryLoad();
      return core?.encodeRgbaToJpegFile(rgba, width, height, dstPath, quality: quality) ?? false;
    });
  }

  static Future<({int width, int height})?> decodeNefToTiff16FileAsync(String srcPath, String dstPath) {
    final libPath = libraryPath;
    return Isolate.run(() {
      final core = (libPath != null ? Z30NativeCore.openAt(libPath) : null) ?? Z30NativeCore.tryLoad();
      return core?.decodeNefToTiff16File(srcPath, dstPath);
    });
  }

  static Future<HistogramData?> computeHistogramRgbaAsync(Uint8List rgba, int width, int height) {
    final libPath = libraryPath;
    return Isolate.run(() {
      final core = (libPath != null ? Z30NativeCore.openAt(libPath) : null) ?? Z30NativeCore.tryLoad();
      return core?.computeHistogramRgba(rgba, width, height);
    });
  }

  static Future<Uint8List?> developFilmRgbaAsync(
    Uint8List rgba,
    int width,
    int height, {
    String? cubeText,
    double strength = 1.0,
    double exposureEv = 0.0,
    double tempShift = 0.0,
    double grainLevel = 0.0,
    int burnMode = 0,
    int seed = 0,
  }) {
    final libPath = libraryPath;
    return Isolate.run(() {
      final core = (libPath != null ? Z30NativeCore.openAt(libPath) : null) ?? Z30NativeCore.tryLoad();
      return core?.developFilmRgba(
        rgba,
        width,
        height,
        cubeText: cubeText,
        strength: strength,
        exposureEv: exposureEv,
        tempShift: tempShift,
        grainLevel: grainLevel,
        burnMode: burnMode,
        seed: seed,
      );
    });
  }
}
