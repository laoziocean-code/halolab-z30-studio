import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

typedef _InitNative = ffi.Int32 Function(ffi.Pointer<Utf16>, ffi.Pointer<Utf16>);
typedef _InitDart = int Function(ffi.Pointer<Utf16>, ffi.Pointer<Utf16>);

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

/// Optional MIT ONNX Runtime bridge for local YuNet (face + 5 kps) + OCEC-S (blink/eye state).
class Z30OnnxEyeBridge {
  Z30OnnxEyeBridge._(this._analyze);

  final _AnalyzeDart _analyze;
  static Z30OnnxEyeBridge? _instance;
  static bool _attempted = false;
  static String statusText = '未初始化';

  static Z30OnnxEyeBridge? tryLoadAndInit() {
    if (_attempted) return _instance;
    _attempted = true;
    if (!Platform.isWindows) {
      statusText = '当前平台暂未绑定 ONNX DLL（已启用纯 Rust 清晰度/去重）';
      return null;
    }

    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final sep = Platform.pathSeparator;
    final dllCandidates = [
      '$exeDir${sep}z30_onnx_eye.dll',
      'native${sep}build${sep}z30_onnx_eye.dll',
      '..${sep}native${sep}build${sep}z30_onnx_eye.dll',
    ];
    final modelRoots = [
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
    for (final root in modelRoots) {
      final y = '$root${sep}face_detection_yunet_2023mar.onnx';
      final o = '$root${sep}ocec_s.onnx';
      if (File(y).existsSync() && File(o).existsSync()) {
        yunetPath = y;
        ocecPath = o;
        break;
      }
    }

    if (dllPath == null || yunetPath == null || ocecPath == null) {
      statusText = 'ONNX 模型未就绪（已启用纯 Rust 去重/锐度引擎）';
      return null;
    }

    try {
      // Preload bundled onnxruntime.dll alongside z30_onnx_eye.dll to avoid System32 version conflicts
      final ortPath = '${File(dllPath).parent.path}${sep}onnxruntime.dll';
      if (File(ortPath).existsSync()) {
        ffi.DynamicLibrary.open(ortPath);
      }
      final lib = ffi.DynamicLibrary.open(dllPath);
      final initFn = lib.lookupFunction<_InitNative, _InitDart>('z30_onnx_init');
      final analyzeFn = lib.lookupFunction<_AnalyzeNative, _AnalyzeDart>('z30_onnx_analyze_rgba');
      final yPtr = yunetPath.toNativeUtf16();
      final oPtr = ocecPath.toNativeUtf16();
      try {
        final rc = initFn(yPtr, oPtr);
        if (rc != 1) {
          statusText = 'ONNX 初始化返回 $rc（已回退纯 Rust 引擎）';
          return null;
        }
      } finally {
        calloc.free(yPtr);
        calloc.free(oPtr);
      }
      statusText = 'YuNet + OCEC-S (MIT) 已就绪';
      _instance = Z30OnnxEyeBridge._(analyzeFn);
      return _instance;
    } catch (e) {
      statusText = 'ONNX 加载失败：$e';
      return null;
    }
  }

  FaceEyeResult? analyzeRgba(Uint8List rgba, int width, int height, {double scoreThreshold = 0.65}) {
    final pPtr = calloc<ffi.Uint8>(rgba.length);
    final minOpenPtr = calloc<ffi.Float>(1);
    const maxFaces = 8;
    final facesPtr = calloc<ffi.Float>(maxFaces * 8);
    try {
      pPtr.asTypedList(rgba.length).setAll(0, rgba);
      final n = _analyze(pPtr, width, height, scoreThreshold, minOpenPtr, facesPtr, maxFaces);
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
}
