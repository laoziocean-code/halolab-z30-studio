import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'frame_rpc.dart';
import 'studio_platform.dart';

/// 协议常量（对齐 docs/portrait/PORTRAIT_ENGINE_PROTOCOL.md V1.0）。
const String kPortraitProtocolVersion = '1.0.0';

/// 开发环境回退模型目录；正式运行时优先使用 UI 配置 → `HALOLAB_PORTRAIT_MODELS` → `<exeDir>\models\portrait`。
const String kDefaultPortraitModelsDir = r'E:\HaloLabModels\portrait';

/// 人像引擎 RPC 异常（保留结构化错误码与是否可重试）。
class PortraitEngineException implements Exception {
  const PortraitEngineException(
    this.message, {
    this.code = 'INTERNAL_ERROR',
    this.retryable = false,
    this.detail = const {},
  });

  final String message;
  final String code;
  final bool retryable;
  final Map<String, dynamic> detail;

  bool get isSuperseded => code == 'SUPERSEDED';
  bool get isCancelled => code == 'CANCELLED';
  bool get isOomFallback => code == 'GPU_OOM_FALLBACK';

  @override
  String toString() => '[$code] $message';
}

/// 异步事件对象（`ready` / `progress` / `warning` / `deviceChanged` / `jobFinished`）。
class PortraitEngineEvent {
  const PortraitEngineEvent({
    required this.event,
    required this.data,
    this.jobId,
  });

  final String event;
  final Map<String, dynamic> data;
  final String? jobId;
}

/// `initialize` 返回状态。
class PortraitInitResult {
  const PortraitInitResult({
    required this.engineVersion,
    required this.protocol,
    required this.protocolCompatible,
    required this.activeDevice,
    required this.degraded,
    this.fallbackCode,
    this.isMock = false,
  });

  final String engineVersion;
  final String protocol;
  final bool protocolCompatible;
  final String activeDevice;
  final bool degraded;
  final String? fallbackCode;
  final bool isMock;

  factory PortraitInitResult.fromJson(Map<String, dynamic> json) =>
      PortraitInitResult(
        engineVersion: (json['engineVersion'] as String?) ?? 'unknown',
        protocol: (json['protocol'] as String?) ?? kPortraitProtocolVersion,
        protocolCompatible: json['protocolCompatible'] != false,
        activeDevice: (json['activeDevice'] as String?) ?? 'cpu',
        degraded: json['degraded'] == true,
        fallbackCode: json['fallbackCode'] as String?,
        isMock: json['isMock'] == true,
      );
}

/// `getCapabilities` 返回能力清单。
class PortraitCapabilities {
  const PortraitCapabilities({
    required this.engineVersion,
    required this.activeDevice,
    required this.birefnetMaxEdge,
    required this.maxPreviewEdge,
    required this.supportedFormats,
    required this.supportedModules,
    required this.models,
    this.isMock = false,
  });

  final String engineVersion;
  final String activeDevice;
  final int birefnetMaxEdge;
  final int maxPreviewEdge;
  final List<String> supportedFormats;
  final List<String> supportedModules;
  final List<Map<String, dynamic>> models;
  final bool isMock;

  factory PortraitCapabilities.fromJson(Map<String, dynamic> json) =>
      PortraitCapabilities(
        engineVersion: (json['engineVersion'] as String?) ?? 'unknown',
        activeDevice: (json['activeDevice'] as String?) ?? 'cpu',
        birefnetMaxEdge: (json['birefnetMaxEdge'] as num?)?.toInt() ?? 1024,
        maxPreviewEdge: (json['maxPreviewEdge'] as num?)?.toInt() ?? 2048,
        supportedFormats: (json['supportedFormats'] as List? ?? const [])
            .whereType<String>()
            .toList(),
        supportedModules: (json['supportedModules'] as List? ?? const [])
            .whereType<String>()
            .toList(),
        models: (json['models'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList(),
        isMock: json['isMock'] == true,
      );
}

/// `importImage` 返回原图只读元信息。
class PortraitImportedImage {
  const PortraitImportedImage({
    required this.path,
    required this.fileSize,
    required this.sha256,
    required this.width,
    required this.height,
    required this.exifOrientation,
    required this.colorSpace,
    required this.isRaw,
  });

  final String path;
  final int fileSize;
  final String sha256;
  final int width;
  final int height;
  final int exifOrientation;
  final String colorSpace;
  final bool isRaw;

  factory PortraitImportedImage.fromJson(Map<String, dynamic> json) =>
      PortraitImportedImage(
        path: (json['path'] as String?) ?? '',
        fileSize: (json['fileSize'] as num?)?.toInt() ?? 0,
        sha256: (json['sha256'] as String?) ?? '',
        width: (json['width'] as num?)?.toInt() ?? 0,
        height: (json['height'] as num?)?.toInt() ?? 0,
        exifOrientation: (json['exifOrientation'] as num?)?.toInt() ?? 1,
        colorSpace: (json['colorSpace'] as String?) ?? 'srgb',
        isRaw: json['isRaw'] == true,
      );
}

/// `generatePreview` / `renderFullResolution` 返回的 `RGBA8` 二进制帧。
class PortraitRgbaFrame {
  const PortraitRgbaFrame({
    required this.rgba,
    required this.width,
    required this.height,
    required this.revision,
    required this.colorSpace,
    required this.activeDevice,
    this.degraded = false,
    this.fallbackCode,
    this.stageTimingsMs = const {},
  });

  final Uint8List rgba;
  final int width;
  final int height;
  final int revision;
  final String colorSpace;
  final String activeDevice;
  final bool degraded;
  final String? fallbackCode;
  final Map<String, dynamic> stageTimingsMs;
}

/// `renderFullResolution` 返回结果（tile 或临时文件）。
class PortraitFullResResult {
  const PortraitFullResResult({
    required this.sessionId,
    required this.revision,
    required this.width,
    required this.height,
    required this.sourceWidth,
    required this.sourceHeight,
    required this.outputFormat,
    this.tempPath,
    this.rgba,
  });

  final String sessionId;
  final int revision;
  final int width;
  final int height;
  final int sourceWidth;
  final int sourceHeight;
  final String outputFormat;
  final String? tempPath;
  final Uint8List? rgba;
}

/// `exportImage` 返回结果。
class PortraitExportResult {
  const PortraitExportResult({
    required this.outputPath,
    required this.format,
    required this.width,
    required this.height,
    required this.bytes,
    required this.atomic,
    this.bitDepth = 8,
  });

  final String outputPath;
  final String format;
  final int width;
  final int height;
  final int bytes;
  final bool atomic;
  final int bitDepth;

  factory PortraitExportResult.fromJson(Map<String, dynamic> json) =>
      PortraitExportResult(
        outputPath: (json['outputPath'] as String?) ?? '',
        format: (json['format'] as String?) ?? 'jpeg',
        width: (json['width'] as num?)?.toInt() ?? 0,
        height: (json['height'] as num?)?.toInt() ?? 0,
        bytes: (json['bytes'] as num?)?.toInt() ?? 0,
        atomic: json['atomic'] == true,
        bitDepth: (json['bitDepth'] as num?)?.toInt() ?? 8,
      );
}

/// `detectFaces` 返回的归一化人脸框与关键点（相对 EXIF 转正后的图像）。
class PortraitFaceBox {
  const PortraitFaceBox({
    required this.faceId,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.score,
    this.kps = const <List<double>>[],
    this.eyeState,
  });

  final String faceId;
  final double x;
  final double y;
  final double w;
  final double h;
  final double score;
  final List<List<double>> kps;
  final String? eyeState;

  factory PortraitFaceBox.fromJson(Map<String, dynamic> json, {int index = 0}) =>
      PortraitFaceBox(
        faceId: (json['faceId'] ?? 'face_$index').toString(),
        x: ((json['x'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
        y: ((json['y'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
        w: ((json['w'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
        h: ((json['h'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
        score: (json['score'] as num?)?.toDouble() ?? 0.0,
        kps: [
          for (final p in (json['kps'] as List? ?? const []))
            if (p is List && p.length >= 2)
              [
                (p[0] as num?)?.toDouble() ?? 0.0,
                (p[1] as num?)?.toDouble() ?? 0.0,
              ],
        ],
        eyeState: json['eyeState'] as String?,
      );
}

class _PendingPortraitCall {
  _PendingPortraitCall(this.completer, this.timer);
  final Completer<FrameRpcDecoded> completer;
  final Timer timer;
}

/// Windows 独立人像暗房引擎客户端（基于 `frame_rpc.dart` 二进制帧协议）。
///
/// 全部进程探测/启动逻辑均受 `Platform.isWindows` 守卫，保证 Android AOT 零报错。
class PortraitEngineClient {
  PortraitEngineClient({this.preferredExecutablePath});

  final String? preferredExecutablePath;

  Process? _proc;
  Future<void>? _startingFuture;
  StreamSubscription<List<int>>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  final FrameRpcDecoder _decoder = FrameRpcDecoder(
    maxHeaderBytes: FrameRpcDecoder.defaultMaxHeaderBytes,
    maxPayloadBytes: FrameRpcDecoder.defaultMaxPayloadBytes,
    label: '人像暗房引擎',
  );
  final Map<String, _PendingPortraitCall> _pending = {};
  final List<String> _stderrRing = [];
  static const int maxStderrLines = 50;

  int _nextReqSeq = 1;
  int _nextJobSeq = 1;
  bool _stopping = false;
  String? _activeExecutable;
  String _activeDevice = 'unknown';

  PortraitInitResult? initResult;
  void Function(PortraitEngineEvent event)? onEvent;
  void Function(String message, String code)? onDegraded;
  void Function(int exitCode, List<String> stderrTail)? onCrash;
  void Function(String line)? onLog;

  bool get isRunning => _proc != null;
  String? get activeExecutable => _activeExecutable;
  String get activeDevice => _activeDevice;
  List<String> get recentStderr => List.unmodifiable(_stderrRing);

  /// 探测人像引擎可执行文件路径（Windows / macOS 桌面端生效）。
  /// 优先级：用户配置 → macOS Bundle / Windows 便携目录 → 开发构建产物路径。
  static String? detectExecutable({String? preferredPath}) {
    if (!StudioPlatform.supportsPortraitEngine) return null;
    final sep = Platform.pathSeparator;
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final cwd = Directory.current.path;
    final binName = StudioPlatform.portraitExecutableName;
    final macContents = StudioPlatform.macOsBundleContentsDir;

    final candidates = <String>[
      if (preferredPath != null && preferredPath.trim().isNotEmpty)
        preferredPath.trim(),
      if (macContents != null) '$macContents/MacOS/$binName',
      if (macContents != null) '$macContents/Resources/engines/portrait/$binName',
      '$exeDir${sep}engines${sep}portrait$sep$binName',
      if (Platform.isMacOS) '$exeDir$sep$binName',
      if (Platform.isWindows) r'D:\devtools\target_portrait\release\halolab-portrait-engine.exe',
      if (Platform.isWindows) r'D:\devtools\target_portrait\debug\halolab-portrait-engine.exe',
      '$cwd${sep}engines${sep}portrait${sep}target${sep}release$sep$binName',
      '$cwd$sep..${sep}engines${sep}portrait${sep}target${sep}release$sep$binName',
      '$cwd${sep}engines${sep}portrait${sep}target${sep}debug$sep$binName',
      '$cwd$sep..${sep}engines${sep}portrait${sep}target${sep}debug$sep$binName',
    ];

    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
    return null;
  }

  /// 解析最终生效的人像模型目录：
  /// 优先级：UI 持久化目录 → `HALOLAB_PORTRAIT_MODELS` 环境变量 → Bundle/便携目录 `models/portrait` → 用户目录 / 开发目录。
  static String resolveModelsDir({String? configuredDir}) {
    if (configuredDir != null && configuredDir.trim().isNotEmpty) {
      return configuredDir.trim();
    }
    final envDir = Platform.environment['HALOLAB_PORTRAIT_MODELS']?.trim() ?? '';
    if (envDir.isNotEmpty) return envDir;
    final sep = Platform.pathSeparator;
    final macRes = StudioPlatform.macOsBundleResourcesDir;
    if (macRes != null) {
      final macBundled = '$macRes/models/portrait';
      if (File('$macBundled/manifest.json').existsSync() || Directory(macBundled).existsSync()) {
        return macBundled;
      }
    }
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final bundled = '$exeDir${sep}models${sep}portrait';
    if (File('$bundled${sep}manifest.json').existsSync() || Directory(bundled).existsSync()) {
      return bundled;
    }
    if (Platform.isMacOS) {
      return '${StudioPlatform.appSupportDir}${sep}models${sep}portrait';
    }
    if (Directory(kDefaultPortraitModelsDir).existsSync()) {
      return kDefaultPortraitModelsDir;
    }
    return bundled;
  }

  /// 仅在尚未启动时懒启动进程（带单飞锁防并发拉起孤儿进程）。
  Future<void> ensureStarted({String? executablePath}) async {
    if (!StudioPlatform.supportsPortraitEngine) {
      throw const PortraitEngineException(
        '人像暗房引擎仅在桌面端（Windows / macOS）受支持',
        code: 'INVALID_PARAMS',
      );
    }
    if (_proc != null) return;
    final inflight = _startingFuture;
    if (inflight != null) {
      await inflight;
      return;
    }
    final fut = _startProcess(executablePath: executablePath);
    _startingFuture = fut;
    try {
      await fut;
    } finally {
      if (identical(_startingFuture, fut)) _startingFuture = null;
    }
  }

  Future<void> _startProcess({String? executablePath}) async {
    if (_proc != null) return;

    final exe = executablePath ??
        detectExecutable(preferredPath: preferredExecutablePath);
    if (exe == null || !File(exe).existsSync()) {
      throw PortraitEngineException(
        '未找到 ${StudioPlatform.portraitExecutableName}，请先编译或检查安装目录',
        code: 'INTERNAL_ERROR',
      );
    }

    _stopping = false;
    _stderrRing.clear();
    _decoder.clear();
    final proc = await Process.start(
      exe,
      const [],
      runInShell: false,
    );
    _proc = proc;
    _activeExecutable = exe;
    onLog?.call('已启动人像暗房引擎：$exe');

    _stdoutSub = proc.stdout.listen(
      _onStdout,
      onError: (Object e) {
        _failAllPending(PortraitEngineException('引擎 stdout 读取异常：$e'));
      },
      onDone: () {
        _failAllPending(
          const PortraitEngineException('人像暗房引擎连接已关闭', code: 'INTERNAL_ERROR'),
        );
      },
    );

    _stderrSub = proc.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) return;
      _stderrRing.add(trimmed);
      if (_stderrRing.length > maxStderrLines) {
        _stderrRing.removeAt(0);
      }
      onLog?.call('[engine stderr] $trimmed');
    });

    unawaited(proc.exitCode.then((code) {
      final wasCurrent = identical(_proc, proc);
      if (wasCurrent) {
        _proc = null;
        final wasStopping = _stopping;
        _failAllPending(
          PortraitEngineException(
            '人像暗房引擎进程已退出 (code $code)',
            code: 'INTERNAL_ERROR',
          ),
        );
        if (!wasStopping && code != 0) {
          onCrash?.call(code, List.unmodifiable(_stderrRing));
        }
      }
    }));
  }

  /// 一键重启引擎（用于崩溃恢复）。
  Future<PortraitInitResult> restart({
    String? executablePath,
    String modelsDir = '',
    String cacheDir = '',
    String preferredDevice = 'auto',
    int ramBudgetMb = 4096,
    int vramLimitMb = 4096,
    String engineMode = 'real',
  }) async {
    await shutdown();
    return initialize(
      executablePath: executablePath,
      modelsDir: modelsDir,
      cacheDir: cacheDir,
      preferredDevice: preferredDevice,
      ramBudgetMb: ramBudgetMb,
      vramLimitMb: vramLimitMb,
      engineMode: engineMode,
    );
  }

  void _onStdout(List<int> chunk) {
    try {
      final frames = _decoder.add(chunk);
      for (final frame in frames) {
        final type = frame.header['type'] as String?;
        if (type == 'event') {
          _handleEvent(frame.header);
          continue;
        }
        final requestId = frame.header['requestId'] as String?;
        if (requestId == null || requestId.isEmpty) continue;
        final pending = _pending.remove(requestId);
        if (pending == null) continue;
        pending.timer.cancel();

        if (frame.header['ok'] == false) {
          final err = frame.header['error'];
          if (err is Map) {
            final map = Map<String, dynamic>.from(err);
            pending.completer.completeError(
              PortraitEngineException(
                (map['message'] as String?) ?? '引擎调用失败',
                code: (map['code'] as String?) ?? 'INTERNAL_ERROR',
                retryable: map['retryable'] == true,
                detail: map['detail'] is Map
                    ? Map<String, dynamic>.from(map['detail'] as Map)
                    : const {},
              ),
            );
          } else {
            pending.completer.completeError(
              PortraitEngineException(err?.toString() ?? '引擎调用失败'),
            );
          }
        } else {
          pending.completer.complete(frame);
        }
      }
    } catch (e) {
      _failAllPending(PortraitEngineException('解析人像引擎响应帧失败：$e'));
    }
  }

  void _handleEvent(Map<String, dynamic> header) {
    final name = (header['event'] as String?) ?? '';
    final jobId = header['jobId'] as String?;
    final data = header['data'] is Map
        ? Map<String, dynamic>.from(header['data'] as Map)
        : const <String, dynamic>{};

    if (name == 'deviceChanged') {
      final dev = data['activeDevice'] as String?;
      if (dev != null && dev.isNotEmpty) {
        _activeDevice = dev;
      }
    }
    if (name == 'warning') {
      final code = data['code'] as String? ?? '';
      if (code == 'GPU_OOM_FALLBACK') {
        final msg = (data['message'] as String?) ?? '显存不足，已自动降级到 CPU 模式';
        onDegraded?.call(msg, code);
      }
    }
    onEvent?.call(PortraitEngineEvent(event: name, data: data, jobId: jobId));
  }

  void _failAllPending(Object error) {
    final entries = _pending.values.toList();
    _pending.clear();
    for (final p in entries) {
      p.timer.cancel();
      if (!p.completer.isCompleted) {
        p.completer.completeError(error);
      }
    }
  }

  String _nextRequestId() => 'req-${(_nextReqSeq++).toString().padLeft(5, '0')}';
  String nextJobId([String prefix = 'job']) =>
      '$prefix-${(_nextJobSeq++).toString().padLeft(5, '0')}';

  /// 底层帧发送，支持并发请求与即时 `cancelJob`。
  Future<FrameRpcDecoded> callRaw(
    String method,
    Map<String, dynamic> params, {
    String? jobId,
    String? requestId,
    Duration timeout = const Duration(seconds: 30),
    String protocolVersion = kPortraitProtocolVersion,
  }) async {
    await ensureStarted();
    final proc = _proc;
    if (proc == null) {
      throw const PortraitEngineException('人像暗房引擎未启动');
    }
    final reqId = requestId ?? _nextRequestId();
    final completer = Completer<FrameRpcDecoded>();
    final timer = Timer(timeout, () {
      _pending.remove(reqId);
      if (!completer.isCompleted) {
        completer.completeError(
          PortraitEngineException(
            '人像引擎请求超时：$method',
            code: 'INTERNAL_ERROR',
            retryable: true,
          ),
        );
      }
    });
    _pending[reqId] = _PendingPortraitCall(completer, timer);

    final envelope = <String, dynamic>{
      'protocol': protocolVersion,
      'type': 'request',
      'requestId': reqId,
      if (jobId != null && jobId.isNotEmpty) 'jobId': jobId,
      'method': method,
      'params': params,
    };

    try {
      proc.stdin.add(encodeFrameRpc(envelope));
    } catch (e) {
      timer.cancel();
      _pending.remove(reqId);
      completer.completeError(PortraitEngineException('发送人像引擎请求失败：$e'));
    }
    return completer.future;
  }

  Map<String, dynamic> _resultMap(FrameRpcDecoded frame) {
    final res = frame.header['result'];
    return res is Map ? Map<String, dynamic>.from(res) : const {};
  }

  // ── 11 个核心协议方法强类型封装 ──────────────────────────────────────

  Future<PortraitInitResult> initialize({
    String? executablePath,
    String modelsDir = '',
    String cacheDir = '',
    String preferredDevice = 'auto',
    int ramBudgetMb = 4096,
    int vramLimitMb = 4096,
    String engineMode = 'real',
    String? mockFault,
  }) async {
    await ensureStarted(executablePath: executablePath);
    final frame = await callRaw(
      'initialize',
      {
        'modelsDir': modelsDir,
        'cacheDir': cacheDir,
        'preferredDevice': preferredDevice,
        'ramBudgetMb': ramBudgetMb,
        'vramLimitMb': vramLimitMb,
        'engineMode': engineMode,
        if (mockFault != null) 'mockFault': mockFault,
      },
      timeout: const Duration(seconds: 30),
    );
    final parsed = PortraitInitResult.fromJson(_resultMap(frame));
    initResult = parsed;
    _activeDevice = parsed.activeDevice;
    return parsed;
  }

  Future<PortraitCapabilities> getCapabilities({String? mockFault}) async {
    final frame = await callRaw(
      'getCapabilities',
      {if (mockFault != null) 'mockFault': mockFault},
      timeout: const Duration(seconds: 10),
    );
    final caps = PortraitCapabilities.fromJson(_resultMap(frame));
    _activeDevice = caps.activeDevice;
    return caps;
  }

  /// 校验模型目录 `manifest.json`：缺失返回 `MODEL_MISSING`，
  /// SHA-256 / sizeBytes 不符返回 `MODEL_HASH_MISMATCH`。
  Future<Map<String, dynamic>> verifyModels({String modelsDir = ''}) async {
    final frame = await callRaw(
      'verifyModels',
      {if (modelsDir.isNotEmpty) 'modelsDir': modelsDir},
      timeout: const Duration(seconds: 30),
    );
    return _resultMap(frame);
  }

  Future<PortraitImportedImage> importImage(
    String path, {
    bool generateThumbnail = false,
  }) async {
    final frame = await callRaw(
      'importImage',
      {
        'path': path,
        'generateThumbnail': generateThumbnail,
      },
      timeout: const Duration(seconds: 60),
    );
    return PortraitImportedImage.fromJson(_resultMap(frame));
  }

  Future<Map<String, dynamic>> createEditSession({
    required String sessionId,
    required String sourcePath,
    Map<String, dynamic>? initialState,
  }) async {
    final frame = await callRaw(
      'createEditSession',
      {
        'sessionId': sessionId,
        'sourcePath': sourcePath,
        if (initialState != null) 'initialState': initialState,
      },
      timeout: const Duration(seconds: 30),
    );
    return _resultMap(frame);
  }

  Future<Map<String, dynamic>> applyAdjustment({
    required String sessionId,
    required int revision,
    required Map<String, dynamic> params,
  }) async {
    final frame = await callRaw(
      'applyAdjustment',
      {
        'sessionId': sessionId,
        'revision': revision,
        'params': params,
      },
      timeout: const Duration(seconds: 30),
    );
    return _resultMap(frame);
  }

  Future<Map<String, dynamic>> updateMask({
    required String sessionId,
    required String target,
    required String op,
    Map<String, dynamic>? stroke,
    List<Map<String, dynamic>>? strokes,
  }) async {
    final frame = await callRaw(
      'updateMask',
      {
        'sessionId': sessionId,
        'target': target,
        'op': op,
        if (stroke != null) 'stroke': stroke,
        if (strokes != null) 'strokes': strokes,
      },
      timeout: const Duration(seconds: 30),
    );
    return _resultMap(frame);
  }

  Future<Map<String, dynamic>> applyRepair({
    required String sessionId,
    String tool = 'remove',
    String op = 'apply',
    List<Map<String, dynamic>>? strokes,
    int dx = 0,
    int dy = 0,
    List<Map<String, dynamic>>? layers,
    bool includeRgba = false,
  }) async {
    final frame = await callRaw(
      'applyRepair',
      {
        'sessionId': sessionId,
        'tool': tool,
        'op': op,
        if (strokes != null) 'strokes': strokes,
        'dx': dx,
        'dy': dy,
        if (layers != null) 'layers': layers,
        if (includeRgba) 'includeRgba': true,
      },
      jobId: nextJobId('repair'),
      timeout: const Duration(seconds: 300),
    );
    final r = _resultMap(frame);
    if (frame.payload.isNotEmpty) {
      r['rgbaPayload'] = frame.payload;
    }
    return r;
  }

  Future<PortraitRgbaFrame> generatePreview({
    required String sessionId,
    required int revision,
    int maxEdge = 2048,
    Map<String, dynamic>? region,
    bool includeMaskOverlay = false,
    bool includeRepairs = true,
    bool flipHorizontal = false,
    String? jobId,
    String? mockFault,
    int? mockDelayMs,
  }) async {
    final frame = await callRaw(
      'generatePreview',
      {
        'sessionId': sessionId,
        'revision': revision,
        'maxEdge': maxEdge,
        if (region != null) 'region': region,
        if (includeMaskOverlay) 'includeMaskOverlay': true,
        if (!includeRepairs) 'includeRepairs': false,
        if (flipHorizontal) 'flipHorizontal': true,
        if (mockFault != null) 'mockFault': mockFault,
        if (mockDelayMs != null) 'mockDelayMs': mockDelayMs,
      },
      jobId: jobId ?? nextJobId('preview'),
      timeout: const Duration(seconds: 120),
    );
    final r = _resultMap(frame);
    final w = (r['width'] as num?)?.toInt() ?? 0;
    final h = (r['height'] as num?)?.toInt() ?? 0;
    if (w <= 0 || h <= 0 || frame.payload.length < w * h * 4) {
      throw const PortraitEngineException('预览帧 RGBA8 数据长度不合法');
    }
    final dev = (r['activeDevice'] as String?) ?? _activeDevice;
    _activeDevice = dev;
    return PortraitRgbaFrame(
      rgba: Uint8List.sublistView(frame.payload, 0, w * h * 4),
      width: w,
      height: h,
      revision: (r['revision'] as num?)?.toInt() ?? revision,
      colorSpace: (r['colorSpace'] as String?) ?? 'srgb',
      activeDevice: dev,
      degraded: r['degraded'] == true,
      fallbackCode: r['fallbackCode'] as String?,
      stageTimingsMs: r['stageTimingsMs'] is Map
          ? Map<String, dynamic>.from(r['stageTimingsMs'] as Map)
          : const {},
    );
  }

  Future<PortraitFullResResult> renderFullResolution({
    required String sessionId,
    int? revision,
    String? jobId,
    Map<String, dynamic>? region,
    bool flipHorizontal = false,
    String outputFormat = 'rgbaTile',
  }) async {
    final frame = await callRaw(
      'renderFullResolution',
      {
        'sessionId': sessionId,
        if (revision != null) 'revision': revision,
        if (region != null) 'region': region,
        if (flipHorizontal) 'flipHorizontal': true,
        'outputFormat': outputFormat,
      },
      jobId: jobId ?? nextJobId('full'),
      timeout: const Duration(seconds: 300),
    );
    final r = _resultMap(frame);
    final w = (r['width'] as num?)?.toInt() ?? 0;
    final h = (r['height'] as num?)?.toInt() ?? 0;
    return PortraitFullResResult(
      sessionId: (r['sessionId'] as String?) ?? sessionId,
      revision: (r['revision'] as num?)?.toInt() ?? 0,
      width: w,
      height: h,
      sourceWidth: (r['sourceWidth'] as num?)?.toInt() ?? w,
      sourceHeight: (r['sourceHeight'] as num?)?.toInt() ?? h,
      outputFormat: (r['outputFormat'] as String?) ?? outputFormat,
      tempPath: r['tempPath'] as String?,
      rgba: frame.payload.isNotEmpty ? frame.payload : null,
    );
  }

  Future<PortraitExportResult> exportImage({
    required String sessionId,
    required String outputPath,
    String format = 'jpeg',
    int quality = 92,
    String subsampling = '444',
    String tiffCompression = 'deflate',
    String colorSpace = 'srgb',
    bool preserveExif = true,
    bool preserveIcc = true,
    String? jobId,
    int? mockDelayMs,
  }) async {
    final frame = await callRaw(
      'exportImage',
      {
        'sessionId': sessionId,
        'outputPath': outputPath,
        'format': format,
        'quality': quality,
        'subsampling': subsampling,
        'tiffCompression': tiffCompression,
        'colorSpace': colorSpace,
        'preserveExif': preserveExif,
        'preserveIcc': preserveIcc,
        if (mockDelayMs != null) 'mockDelayMs': mockDelayMs,
      },
      jobId: jobId ?? nextJobId('export'),
      timeout: const Duration(seconds: 600),
    );
    return PortraitExportResult.fromJson(_resultMap(frame));
  }

  Future<List<PortraitFaceBox>> detectFaces({required String sessionId}) async {
    final frame = await callRaw(
      'detectFaces',
      {'sessionId': sessionId},
      timeout: const Duration(seconds: 60),
    );
    final list = (_resultMap(frame)['faces'] as List? ?? const [])
        .whereType<Map>()
        .toList();
    return [
      for (var i = 0; i < list.length; i++)
        PortraitFaceBox.fromJson(
          Map<String, dynamic>.from(list[i]),
          index: i,
        ),
    ];
  }

  Future<Map<String, dynamic>> closeSession({
    required String sessionId,
  }) async {
    final frame = await callRaw('closeSession', {'sessionId': sessionId}, timeout: const Duration(seconds: 15));
    return _resultMap(frame);
  }

  Future<bool> cancelJob({String? jobId, String? requestId}) async {
    if (_proc == null) return false;
    final frame = await callRaw(
      'cancelJob',
      {
        if (jobId != null) 'jobId': jobId,
        if (requestId != null) 'requestId': requestId,
      },
      timeout: const Duration(seconds: 5),
    );
    return _resultMap(frame)['cancelled'] == true;
  }

  /// 平稳关闭：先发 `shutdown`，等待 2s，超时强杀。
  Future<void> shutdown() async {
    final proc = _proc;
    if (proc == null) return;
    _stopping = true;
    try {
      await callRaw('shutdown', const {}, timeout: const Duration(seconds: 2));
    } catch (_) {
      // 忽略关闭阶段连接中断
    }
    _proc = null;
    _failAllPending(
      const PortraitEngineException('人像暗房引擎已关闭', code: 'CANCELLED'),
    );
    await _stdoutSub?.cancel();
    await _stderrSub?.cancel();
    _stdoutSub = null;
    _stderrSub = null;
    try {
      await proc.exitCode.timeout(const Duration(seconds: 2));
    } catch (_) {
      proc.kill();
    }
  }
}
