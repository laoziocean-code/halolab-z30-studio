import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'studio_platform.dart';

typedef _InitUtf16Native = ffi.Int32 Function(ffi.Pointer<Utf16>, ffi.Pointer<Utf16>);
typedef _InitUtf16Dart = int Function(ffi.Pointer<Utf16>, ffi.Pointer<Utf16>);

typedef _InitUtf8Native = ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);
typedef _InitUtf8Dart = int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);

typedef _AnalyzeNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Int32,
  ffi.Int32,
  ffi.Float,
  ffi.Pointer<ffi.Float>,
  ffi.Pointer<ffi.Float>,
  ffi.Int32,
);
typedef _AnalyzeDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  double,
  ffi.Pointer<ffi.Float>,
  ffi.Pointer<ffi.Float>,
  int,
);

typedef _InitAestheticUtf16Native = ffi.Int32 Function(ffi.Pointer<Utf16>);
typedef _InitAestheticUtf16Dart = int Function(ffi.Pointer<Utf16>);

typedef _InitAestheticUtf8Native = ffi.Int32 Function(ffi.Pointer<Utf8>);
typedef _InitAestheticUtf8Dart = int Function(ffi.Pointer<Utf8>);

typedef _ScoreAestheticNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Int32,
  ffi.Int32,
  ffi.Pointer<ffi.Float>,
  ffi.Pointer<ffi.Float>,
);
typedef _ScoreAestheticDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Float>,
  ffi.Pointer<ffi.Float>,
);

class AestheticResult {
  const AestheticResult({
    required this.mean10,
    required this.std10,
  });

  /// Raw NIMA AVA score in 1.0..10.0.
  final double mean10;
  final double std10;

  /// Calibrated 0..100 score mapping typical MobileNet-NIMA range [2.6, 7.2] smoothly to [18, 96].
  double get score100 => (((mean10 - 2.6) / (7.2 - 2.6)) * 78.0 + 18.0).clamp(0.0, 100.0);
}

class FaceEyeResult {
  const FaceEyeResult({
    required this.faceCount,
    required this.minOpenProb,
    required this.bestFaceSharpness,
  });

  final int faceCount;
  /// Minimum open-eye probability across all detected eyes (0..1), or -1 if no face/eye.
  final double minOpenProb;
  final double bestFaceSharpness;

  bool get hasClosedEye => faceCount > 0 && minOpenProb >= 0.0 && minOpenProb < 0.45;
}

/// Optional MIT/Apache-2.0 ONNX Runtime bridge for local:
/// - YuNet (face + 5 kps, MIT) + OCEC-S (blink/eye state, MIT)
/// - NIMA MobileNet (AVA aesthetic pre-screening, Apache-2.0)
class Z30OnnxEyeBridge {
  Z30OnnxEyeBridge._(this._analyze, this._scoreAesthetic);

  final _AnalyzeDart? _analyze;
  final _ScoreAestheticDart? _scoreAesthetic;
  static Z30OnnxEyeBridge? _instance;
  static bool _attempted = false;
  static String statusText = '未初始化';

  bool get eyeReady => _analyze != null;
  bool get aestheticReady => _scoreAesthetic != null;

  static Z30OnnxEyeBridge? tryLoadAndInit() {
    if (_attempted) return _instance;
    _attempted = true;
    if (!StudioPlatform.supportsLocalOnnx) {
      statusText = '当前平台暂未绑定本地 ONNX 桥接（已启用纯 Rust 清晰度/去重）';
      return null;
    }

    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final sep = Platform.pathSeparator;
    final bridgeLibName = StudioPlatform.onnxBridgeLibraryName;
    final ortLibName = StudioPlatform.onnxRuntimeLibraryName;
    final macFrameworks = StudioPlatform.macOsBundleFrameworksDir;
    final macResources = StudioPlatform.macOsBundleResourcesDir;

    final dllCandidates = [
      if (macFrameworks != null) '$macFrameworks$sep$bridgeLibName',
      '$exeDir$sep$bridgeLibName',
      'native${sep}build$sep$bridgeLibName',
      '..${sep}native${sep}build$sep$bridgeLibName',
    ];
    final modelRoots = [
      if (macResources != null) '$macResources${sep}models',
      '$exeDir${sep}models',
      'models',
      '..${sep}models',
    ];

    String? dllPath;
    for (final p in dllCandidates) {
      if (File(p).existsSync()) {
        dllPath = p;
        break;
      }
    }
    String? yunetPath;
    String? ocecPath;
    String? nimaPath;
    for (final root in modelRoots) {
      final y = '$root${sep}face_detection_yunet_2023mar.onnx';
      final o = '$root${sep}ocec_s.onnx';
      final n = '$root${sep}nima_mobilenet_aesthetic.onnx';
      if (yunetPath == null && File(y).existsSync() && File(o).existsSync()) {
        yunetPath = y;
        ocecPath = o;
      }
      if (nimaPath == null && File(n).existsSync()) {
        nimaPath = n;
      }
    }

    if (dllPath == null || (yunetPath == null && nimaPath == null)) {
      statusText = 'ONNX 模型未就绪（已启用纯 Rust 去重/锐度引擎）';
      return null;
    }

    try {
      // Preload bundled onnxruntime library alongside z30_onnx_eye to avoid system conflicts
      final ortPath = '${File(dllPath).parent.path}$sep$ortLibName';
      if (File(ortPath).existsSync()) {
        ffi.DynamicLibrary.open(ortPath);
      }
      final lib = ffi.DynamicLibrary.open(dllPath);
      _AnalyzeDart? analyzeFn;
      _ScoreAestheticDart? aestheticFn;
      final parts = <String>[];

      if (yunetPath != null && ocecPath != null) {
        try {
          final fn = lib.lookupFunction<_AnalyzeNative, _AnalyzeDart>('z30_onnx_analyze_rgba');
          final int initRc;
          if (Platform.isWindows) {
            final initFn = lib.lookupFunction<_InitUtf16Native, _InitUtf16Dart>('z30_onnx_init');
            final yPtr = yunetPath.toNativeUtf16();
            final oPtr = ocecPath.toNativeUtf16();
            try {
              initRc = initFn(yPtr, oPtr);
            } finally {
              calloc.free(yPtr);
              calloc.free(oPtr);
            }
          } else {
            final initFn = lib.lookupFunction<_InitUtf8Native, _InitUtf8Dart>('z30_onnx_init');
            final yPtr = yunetPath.toNativeUtf8();
            final oPtr = ocecPath.toNativeUtf8();
            try {
              initRc = initFn(yPtr, oPtr);
            } finally {
              calloc.free(yPtr);
              calloc.free(oPtr);
            }
          }
          if (initRc == 1) {
            analyzeFn = fn;
            parts.add('YuNet + OCEC-S 闭眼');
          }
        } catch (_) {}
      }

      if (nimaPath != null) {
        try {
          final scoreNima = lib.lookupFunction<_ScoreAestheticNative, _ScoreAestheticDart>('z30_onnx_score_aesthetic_rgba');
          final int initRc;
          if (Platform.isWindows) {
            final initNima = lib.lookupFunction<_InitAestheticUtf16Native, _InitAestheticUtf16Dart>('z30_onnx_init_aesthetic');
            final nPtr = nimaPath.toNativeUtf16();
            try {
              initRc = initNima(nPtr);
            } finally {
              calloc.free(nPtr);
            }
          } else {
            final initNima = lib.lookupFunction<_InitAestheticUtf8Native, _InitAestheticUtf8Dart>('z30_onnx_init_aesthetic');
            final nPtr = nimaPath.toNativeUtf8();
            try {
              initRc = initNima(nPtr);
            } finally {
              calloc.free(nPtr);
            }
          }
          if (initRc == 1) {
            aestheticFn = scoreNima;
            parts.add('NIMA 离线审美');
          }
        } catch (_) {}
      }

      if (analyzeFn == null && aestheticFn == null) {
        statusText = 'ONNX 初始化失败（已回退纯 Rust 引擎）';
        return null;
      }
      statusText = '${parts.join(' · ')} 已就绪';
      _instance = Z30OnnxEyeBridge._(analyzeFn, aestheticFn);
      return _instance;
    } catch (e) {
      statusText = 'ONNX 加载失败：$e';
      return null;
    }
  }

  FaceEyeResult? analyzeRgba(Uint8List rgba, int width, int height, {double scoreThreshold = 0.65}) {
    final fn = _analyze;
    if (fn == null) return null;
    final pPtr = calloc<ffi.Uint8>(rgba.length);
    final minOpenPtr = calloc<ffi.Float>(1);
    const maxFaces = 8;
    final facesPtr = calloc<ffi.Float>(maxFaces * 8);
    try {
      pPtr.asTypedList(rgba.length).setAll(0, rgba);
      final n = fn(pPtr, width, height, scoreThreshold, minOpenPtr, facesPtr, maxFaces);
      if (n < 0) return null;
      double bestSharp = 0;
      final data = facesPtr.asTypedList(maxFaces * 8);
      final count = n < maxFaces ? n : maxFaces;
      for (var i = 0; i < count; i++) {
        final s = data[i * 8 + 7];
        if (s > bestSharp) bestSharp = s;
      }
      return FaceEyeResult(
        faceCount: n,
        minOpenProb: minOpenPtr.value,
        bestFaceSharpness: bestSharp,
      );
    } finally {
      calloc.free(pPtr);
      calloc.free(minOpenPtr);
      calloc.free(facesPtr);
    }
  }

  AestheticResult? scoreAestheticRgba(Uint8List rgba, int width, int height) {
    final fn = _scoreAesthetic;
    if (fn == null || rgba.isEmpty || width < 4 || height < 4) return null;
    final pPtr = calloc<ffi.Uint8>(rgba.length);
    final meanPtr = calloc<ffi.Float>(1);
    final stdPtr = calloc<ffi.Float>(1);
    try {
      pPtr.asTypedList(rgba.length).setAll(0, rgba);
      if (fn(pPtr, width, height, meanPtr, stdPtr) != 1) return null;
      return AestheticResult(mean10: meanPtr.value, std10: stdPtr.value);
    } finally {
      calloc.free(pPtr);
      calloc.free(meanPtr);
      calloc.free(stdPtr);
    }
  }
}
