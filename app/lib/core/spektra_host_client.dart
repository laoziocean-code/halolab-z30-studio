import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'spektra_models.dart';

/// 将 RPC 请求编码为 spektralab-host 二进制帧：[u32 LE headerLen][u32 LE 0][JSON bytes]。
Uint8List encodeSpektraFrame(Map<String, dynamic> message) {
  final jsonBytes = utf8.encode(jsonEncode(message));
  final out = Uint8List(8 + jsonBytes.length);
  final bd = ByteData.sublistView(out);
  bd.setUint32(0, jsonBytes.length, Endian.little);
  bd.setUint32(4, 0, Endian.little);
  out.setRange(8, 8 + jsonBytes.length, jsonBytes);
  return out;
}

/// 单帧解码结果。
class SpektraDecodedFrame {
  const SpektraDecodedFrame(this.header, this.payload);
  final Map<String, dynamic> header;
  final Uint8List payload;
}

/// 增量二进制帧解码器，正确处理粘包/半包与超大帧防护。
class SpektraFrameDecoder {
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  static const int _maxHeaderBytes = 32 * 1024 * 1024;
  static const int _maxPayloadBytes = 128 * 1024 * 1024;

  List<SpektraDecodedFrame> add(List<int> chunk) {
    _buffer.add(chunk);
    var data = _buffer.takeBytes();
    final frames = <SpektraDecodedFrame>[];
    var offset = 0;

    while (data.length - offset >= 8) {
      final bd = ByteData.sublistView(data, offset, offset + 8);
      final headerLen = bd.getUint32(0, Endian.little);
      final payloadLen = bd.getUint32(4, Endian.little);
      if (headerLen > _maxHeaderBytes || payloadLen > _maxPayloadBytes) {
        throw const FormatException('Spektra 宿主返回了超出上限的数据帧');
      }
      final totalLen = 8 + headerLen + payloadLen;
      if (data.length - offset < totalLen) break;

      final headerBytes = data.sublist(offset + 8, offset + 8 + headerLen);
      final payloadBytes = payloadLen > 0
          ? Uint8List.fromList(data.sublist(offset + 8 + headerLen, offset + totalLen))
          : Uint8List(0);
      final decoded = jsonDecode(utf8.decode(headerBytes));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Spektra 宿主响应头不是 JSON 对象');
      }
      frames.add(SpektraDecodedFrame(decoded, payloadBytes));
      offset += totalLen;
    }

    if (offset < data.length) {
      _buffer.add(data.sublist(offset));
    }
    return frames;
  }

  void clear() {
    _buffer.clear();
  }
}

class SpektraHostException implements Exception {
  const SpektraHostException(this.message, {this.code});
  final String message;
  final String? code;

  bool get looksLikeOom {
    final lower = message.toLowerCase();
    return lower.contains('out of memory') ||
        lower.contains('out_of_device_memory') ||
        lower.contains('out_of_host_memory') ||
        lower.contains('vram') ||
        lower.contains('memory allocation') ||
        lower.contains('vulkan');
  }

  @override
  String toString() => message;
}

class _PendingCall {
  _PendingCall(this.completer, this.timer);
  final Completer<SpektraDecodedFrame> completer;
  final Timer timer;
}

/// 外部进程桥接：仅通过 stdio RPC 调用用户本机安装的 Spektra Studio 原生宿主。
/// 与 HaloLab Z30 Studio（MIT）严格进程隔离，不包含任何 GPL 源码。
class SpektraHostClient {
  SpektraHostClient();

  Process? _proc;
  StreamSubscription<List<int>>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  final SpektraFrameDecoder _decoder = SpektraFrameDecoder();
  final Map<int, _PendingCall> _pending = {};
  int _nextId = 1;
  bool _runningCpu = false;
  String? _installDir;
  String? _resourcesDir;
  String? _activeSession;
  String? _activeSourcePath;
  String? _activeSourceStamp;
  Future<void> _serialTail = Future.value();
  final List<String> _recentStderr = [];

  SpektraHostStatus status = const SpektraHostStatus();
  void Function(String msg)? onLog;

  /// 自动探测本机 Spektra Studio 安装目录。
  static String? detectInstallDir({String? preferredDir}) {
    if (!Platform.isWindows) return null;
    final localApp = Platform.environment['LOCALAPPDATA'] ?? '';
    final progFiles = Platform.environment['ProgramFiles'] ?? '';
    final candidates = <String>[
      if (preferredDir != null && preferredDir.trim().isNotEmpty) preferredDir.trim(),
      r'D:\Spektra-Studio',
      r'C:\Spektra-Studio',
      if (localApp.isNotEmpty) '$localApp\\Programs\\Spektra Studio',
      if (localApp.isNotEmpty) '$localApp\\Spektra Studio',
      if (progFiles.isNotEmpty) '$progFiles\\Spektra Studio',
      if (progFiles.isNotEmpty) '$progFiles\\SpektraLab',
      r'E:\Spektra-Studio',
    ];
    for (final dir in candidates) {
      if (isValidInstallDir(dir)) return dir;
    }
    return null;
  }

  static bool isValidInstallDir(String dir) {
    final exe = File('$dir${Platform.pathSeparator}spektralab-host.exe');
    return exe.existsSync() && findResourcesDir(dir) != null;
  }

  static String? findResourcesDir(String dir) {
    final sep = Platform.pathSeparator;
    final candidates = [
      '$dir${sep}host${sep}engine',
      '$dir${sep}engine',
    ];
    for (final c in candidates) {
      if (Directory(c).existsSync()) return c;
    }
    return null;
  }

  /// 读取本机 StockCatalog.json（138 项胶片/相纸档案）。
  static List<SpektraStock> loadStockCatalog(String installDir) {
    final sep = Platform.pathSeparator;
    final f = File('$installDir${sep}agents${sep}StockCatalog.json');
    if (!f.existsSync()) return const [];
    try {
      final j = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      return (j['stocks'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(SpektraStock.fromJson)
          .where((s) => s.id.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// 容错读取 Spektra Studio 用户目录里保存的收藏与自定义配方（不修改任何原文件）。
  static List<SpektraPreset> loadSpektraUserPresets({
    required List<SpektraStock> catalog,
    String? appDataRoot,
  }) {
    final appData = appDataRoot ?? Platform.environment['APPDATA'] ?? '';
    if (appData.isEmpty) return const [];
    final sep = Platform.pathSeparator;
    final root = Directory('$appData${sep}app.spektralab.desktop');
    if (!root.existsSync()) return const [];

    final byId = {for (final s in catalog) s.id: s};
    final out = <SpektraPreset>[];
    final seen = <String>{};

    void tryAddStockFavorite(String stockId) {
      final st = byId[stockId];
      if (st == null || !st.isFilm) return;
      final id = 'spk_fav_$stockId';
      if (!seen.add(id)) return;
      out.add(SpektraPreset(
        id: id,
        title: st.name,
        subtitle: 'Spektra 收藏置顶',
        filmStock: st.id,
        printStock: st.isPositive ? '' : (st.targetPrint ?? ''),
        isPositive: st.isPositive,
        isMonochrome: st.monochrome,
        noAntihalationLayer: st.noAntihalationLayer,
        source: 'Spektra',
      ));
    }

    // 扫描可能包含收藏/配方配置的轻量 JSON 文件
    try {
      for (final ent in root.listSync(recursive: true, followLinks: false)) {
        if (ent is! File) continue;
        final name = spektraBaseName(ent.path).toLowerCase();
        if (!name.endsWith('.json')) continue;
        if (!name.contains('favorite') &&
            !name.contains('recipe') &&
            !name.contains('preset') &&
            !name.contains('setting') &&
            !name.contains('look')) {
          continue;
        }
        if (ent.lengthSync() > 4 * 1024 * 1024) continue;
        final decoded = jsonDecode(ent.readAsStringSync());
        if (decoded is Map<String, dynamic>) {
          // 常见结构 1：favoriteFilms / favorites 列表
          for (final key in const ['favoriteFilms', 'favorites', 'pinnedFilms', 'favorite_stocks']) {
            final list = decoded[key];
            if (list is List) {
              for (final item in list) {
                if (item is String) tryAddStockFavorite(item);
              }
            }
          }
          // 常见结构 2：recipes / looks 列表
          final recipes = decoded['recipes'] ?? decoded['looks'] ?? decoded['presets'];
          if (recipes is List) {
            for (final r in recipes) {
              if (r is! Map<String, dynamic>) continue;
              final rName = (r['name'] ?? r['title']) as String?;
              final p = (r['params'] is Map<String, dynamic>)
                  ? r['params'] as Map<String, dynamic>
                  : r;
              final film = (p['filmStock'] ?? p['film_stock']) as String?;
              if (rName == null || rName.trim().isEmpty || film == null || film.isEmpty) continue;
              final st = byId[film];
              final paper = ((p['printStock'] ?? p['print_stock']) as String?) ??
                  (st?.isPositive == true ? '' : (st?.targetPrint ?? ''));
              final id = 'spk_rec_${rName.trim().hashCode.toRadixString(16)}';
              if (!seen.add(id)) continue;
              out.add(SpektraPreset(
                id: id,
                title: rName.trim(),
                subtitle: st != null ? 'Spektra 配方 · ${st.name}' : 'Spektra 自定义配方',
                filmStock: film,
                printStock: st?.isPositive == true ? '' : paper,
                isPositive: st?.isPositive ?? false,
                isMonochrome: st?.monochrome ?? false,
                noAntihalationLayer: st?.noAntihalationLayer ?? false,
                source: 'Spektra',
              ));
            }
          }
        }
      }
    } catch (_) {
      // 容错忽略损坏或不兼容的用户 JSON
    }
    return out;
  }

  /// 在串行队列中执行，保证同一进程同一时刻只有一个 RPC 在飞。
  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _serialTail = _serialTail.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  bool get isRunning => _proc != null;

  Future<SpektraHostStatus> start({
    required String installDir,
    bool forceCpu = false,
  }) =>
      _serialized(() => _startUnlocked(installDir: installDir, forceCpu: forceCpu));

  Future<SpektraHostStatus> _startUnlocked({
    required String installDir,
    required bool forceCpu,
    String? fallbackNote,
  }) async {
    if (_proc != null && _installDir == installDir && _runningCpu == forceCpu && status.available) {
      return status;
    }
    await _stopUnlocked();

    final resources = findResourcesDir(installDir);
    final exe = '$installDir${Platform.pathSeparator}spektralab-host.exe';
    if (resources == null || !File(exe).existsSync()) {
      status = SpektraHostStatus(
        available: false,
        installDir: installDir,
        error: '目录中缺少 spektralab-host.exe 或 host\\engine 资源目录',
      );
      return status;
    }

    final args = <String>[
      '--resources',
      resources,
      if (forceCpu) '--cpu',
    ];
    try {
      _recentStderr.clear();
      _decoder.clear();
      final proc = await Process.start(
        exe,
        args,
        workingDirectory: installDir,
        runInShell: false,
      );
      _proc = proc;
      _installDir = installDir;
      _resourcesDir = resources;
      _runningCpu = forceCpu;

      _stdoutSub = proc.stdout.listen(
        _onStdout,
        onError: (Object e) => _failAllPending(SpektraHostException('读取宿主输出失败：$e')),
        onDone: () => _failAllPending(const SpektraHostException('Spektra 引擎进程已退出')),
      );
      _stderrSub = proc.stderr.transform(const Utf8Decoder(allowMalformed: true)).listen((s) {
        final line = s.trim();
        if (line.isEmpty) return;
        _recentStderr.add(line);
        if (_recentStderr.length > 20) _recentStderr.removeAt(0);
      });
      unawaited(proc.exitCode.then((code) {
        if (_proc == proc) {
          _proc = null;
          _activeSession = null;
          _activeSourcePath = null;
          _activeSourceStamp = null;
          _failAllPending(SpektraHostException('Spektra 引擎意外退出 (code $code)'));
        }
      }));

      final resp = await _callRaw('hello', const {}, timeout: const Duration(seconds: 25));
      final backend = ((resp.header['result'] as Map<String, dynamic>?)?['capabilities']
              as Map<String, dynamic>?)?['backend'] as Map<String, dynamic>? ??
          const {};
      final gpu = backend['gpu'] as String?;
      final core = backend['render_core'] as String?;
      final cpuMode = forceCpu || backend['processing_device'] == 'cpu';
      status = SpektraHostStatus(
        available: true,
        installDir: installDir,
        gpuName: gpu,
        renderCore: core,
        isCpu: cpuMode,
        fallbackNote: fallbackNote,
      );
      onLog?.call('Spektra 引擎已就绪：${status.badgeText}');
      return status;
    } catch (e) {
      await _stopUnlocked();
      if (!forceCpu) {
        onLog?.call('Vulkan 启动失败，自动切换 CPU FP64 模式：$e');
        return _startUnlocked(
          installDir: installDir,
          forceCpu: true,
          fallbackNote: 'Vulkan 初始化失败，已自动回退 CPU FP64',
        );
      }
      final tail = _recentStderr.isNotEmpty ? '（${_recentStderr.last}）' : '';
      status = SpektraHostStatus(
        available: false,
        installDir: installDir,
        error: '无法启动 Spektra 引擎：$e$tail',
      );
      return status;
    }
  }

  void _onStdout(List<int> chunk) {
    try {
      final frames = _decoder.add(chunk);
      for (final f in frames) {
        final id = f.header['id'];
        if (id is! int) continue;
        final pending = _pending.remove(id);
        if (pending == null) continue;
        pending.timer.cancel();
        if (f.header['ok'] == false) {
          final errObj = f.header['error'];
          final msg = errObj is String
              ? errObj
              : (errObj is Map<String, dynamic>
                  ? (errObj['message'] as String? ?? '引擎调用失败')
                  : '引擎调用失败');
          final code = errObj is Map<String, dynamic> ? errObj['code'] as String? : null;
          pending.completer.completeError(SpektraHostException(msg, code: code));
        } else {
          pending.completer.complete(f);
        }
      }
    } catch (e) {
      _failAllPending(SpektraHostException('解析引擎响应失败：$e'));
    }
  }

  void _failAllPending(Object err) {
    final entries = _pending.values.toList();
    _pending.clear();
    for (final p in entries) {
      p.timer.cancel();
      if (!p.completer.isCompleted) p.completer.completeError(err);
    }
  }

  Future<SpektraDecodedFrame> _callRaw(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 120),
  }) {
    final proc = _proc;
    if (proc == null) {
      throw const SpektraHostException('Spektra 引擎未启动');
    }
    final id = _nextId++;
    final completer = Completer<SpektraDecodedFrame>();
    final timer = Timer(timeout, () {
      _pending.remove(id);
      if (!completer.isCompleted) {
        completer.completeError(SpektraHostException('引擎请求超时：$method'));
      }
    });
    _pending[id] = _PendingCall(completer, timer);
    try {
      proc.stdin.add(encodeSpektraFrame({
        'id': id,
        'method': method,
        'params': params,
      }));
    } catch (e) {
      timer.cancel();
      _pending.remove(id);
      completer.completeError(SpektraHostException('发送命令失败：$e'));
    }
    return completer.future;
  }

  Future<void> _ensureOpenUnlocked(String path, Map<String, dynamic> openParams) async {
    final f = File(path);
    final stat = await f.stat();
    final stamp = '${stat.size}:${stat.modified.millisecondsSinceEpoch}';
    if (_activeSession != null && _activeSourcePath == path && _activeSourceStamp == stamp) {
      return;
    }
    if (_activeSession != null) {
      try {
        await _callRaw('close', {'session': _activeSession}, timeout: const Duration(seconds: 10));
      } catch (_) {}
      _activeSession = null;
      _activeSourcePath = null;
      _activeSourceStamp = null;
    }
    final resp = await _callRaw(
      'open',
      {
        'path': path,
        'params': openParams,
      },
      timeout: const Duration(seconds: 90),
    );
    final res = resp.header['result'] as Map<String, dynamic>?;
    final sid = res?['session'] as String?;
    if (sid == null || sid.isEmpty) {
      throw const SpektraHostException('打开照片会话失败：未返回 session');
    }
    _activeSession = sid;
    _activeSourcePath = path;
    _activeSourceStamp = stamp;
  }

  Future<SpektraRgbaFrame> _readRgbaFrame(SpektraDecodedFrame frame) async {
    final res = frame.header['result'] as Map<String, dynamic>? ?? const {};
    final img = res['image'] as Map<String, dynamic>? ?? const {};
    final w = (img['width'] as num?)?.toInt() ?? 0;
    final h = (img['height'] as num?)?.toInt() ?? 0;
    if (w <= 0 || h <= 0 || frame.payload.length < w * h * 4) {
      throw const SpektraHostException('引擎返回的预览图像数据无效');
    }
    return SpektraRgbaFrame(
      rgba: Uint8List.sublistView(frame.payload, 0, w * h * 4),
      width: w,
      height: h,
    );
  }

  /// 生成原图缩略图（不套胶片模拟）。
  Future<SpektraRgbaFrame> renderSourcePreview(
    String path, {
    int longEdge = 360,
  }) =>
      _serialized(() async {
        await _ensureReadyForCall();
        final frame = await _callRaw(
          'thumbnail',
          {'path': path, 'long_edge': longEdge},
          timeout: const Duration(seconds: 45),
        );
        return _readRgbaFrame(frame);
      });

  /// 渲染当前照片 + 预设的 RGBA8 预览（内存直返，不落盘，RTX 2060 下单张约 0.18s~0.4s）。
  Future<SpektraRgbaFrame> renderPreview({
    required String path,
    required SpektraPreset preset,
    required SpektraSimpleAdjust adjust,
    int longEdge = 480,
    int seed = 42,
    int generation = 1,
  }) =>
      _serialized(() => _renderPreviewWithFallback(
            path: path,
            preset: preset,
            adjust: adjust,
            longEdge: longEdge,
            seed: seed,
            generation: generation,
          ));

  Future<SpektraRgbaFrame> _renderPreviewWithFallback({
    required String path,
    required SpektraPreset preset,
    required SpektraSimpleAdjust adjust,
    required int longEdge,
    required int seed,
    required int generation,
  }) async {
    await _ensureReadyForCall();
    final params = preset.toWireParams(adjust);
    final adjustments = adjust.toHostAdjustments(presetOverrides: preset.adjustmentsOverride);
    try {
      await _ensureOpenUnlocked(path, params);
      final frame = await _callRaw(
        'render_view',
        {
          'session': _activeSession,
          'stochastic_seed': seed,
          'params': params,
          'adjustments': adjustments,
          'tier': 'preview',
          'display': 'srgb',
          'long_edge': longEdge,
          'generation': generation,
        },
        timeout: const Duration(seconds: 120),
      );
      return await _readRgbaFrame(frame);
    } on SpektraHostException catch (e) {
      if (!_runningCpu && e.looksLikeOom && _installDir != null) {
        onLog?.call('显存不足，自动切换 CPU FP64 重试预览：$e');
        await _startUnlocked(
          installDir: _installDir!,
          forceCpu: true,
          fallbackNote: 'Vulkan 显存不足，已自动回退 CPU FP64',
        );
        await _ensureOpenUnlocked(path, params);
        final frame = await _callRaw(
          'render_view',
          {
            'session': _activeSession,
            'stochastic_seed': seed,
            'params': params,
            'adjustments': adjustments,
            'tier': 'preview',
            'display': 'srgb',
            'long_edge': longEdge,
            'generation': generation,
          },
          timeout: const Duration(seconds: 180),
        );
        return await _readRgbaFrame(frame);
      }
      rethrow;
    }
  }

  /// 高清导出单个「照片 × 胶片预设」组合。
  /// [outputBasePath] 用于计算输出目录和原文件名（当源 RAW 损坏而改用临时内嵌 JPEG 渲染时传入原 RAW 路径）。
  Future<SpektraExportOutcome> exportCombo({
    required String sourcePath,
    String? outputBasePath,
    required SpektraPreset preset,
    required SpektraSimpleAdjust adjust,
    required SpektraExportConfig config,
    int seed = 42,
  }) =>
      _serialized(() => _exportComboUnlocked(
            sourcePath: sourcePath,
            outputBasePath: outputBasePath,
            preset: preset,
            adjust: adjust,
            config: config,
            seed: seed,
          ));

  Future<SpektraExportOutcome> _exportComboUnlocked({
    required String sourcePath,
    String? outputBasePath,
    required SpektraPreset preset,
    required SpektraSimpleAdjust adjust,
    required SpektraExportConfig config,
    required int seed,
  }) async {
    final nameBase = outputBasePath ?? sourcePath;
    final outPath = config.resolveOutputPath(nameBase, preset.title);
    if (outPath.toLowerCase() == nameBase.toLowerCase() ||
        outPath.toLowerCase() == sourcePath.toLowerCase()) {
      throw const SpektraHostException('禁止覆盖源照片');
    }
    final outFile = File(outPath);
    if (config.skipExisting && outFile.existsSync()) {
      return SpektraExportOutcome(path: outPath, skipped: true);
    }
    await outFile.parent.create(recursive: true);

    await _ensureReadyForCall();
    final params = preset.toWireParams(adjust);
    final adjustments = adjust.toHostAdjustments(presetOverrides: preset.adjustmentsOverride);
    final req = <String, dynamic>{
      'source_path': sourcePath,
      'stochastic_seed': seed,
      'params': params,
      'adjustments': adjustments,
      'path': outPath,
      'format': config.preset.hostFormat,
      if (config.preset.hostFormat == 'jpeg') 'quality': config.preset.quality,
      'color_space': config.preset.colorSpace,
      'long_edge': config.preset.longEdge,
      'overwrite': !config.skipExisting,
    };

    try {
      await _ensureOpenUnlocked(sourcePath, params);
      req['session'] = _activeSession;
      final resp = await _callRaw('export_frame', req, timeout: const Duration(minutes: 10));
      final r = resp.header['result'] as Map<String, dynamic>? ?? const {};
      final fb = (r['output_fallback'] as String?)?.trim();
      return SpektraExportOutcome(
        path: (r['path'] as String?) ?? outPath,
        width: (r['width'] as num?)?.toInt() ?? 0,
        height: (r['height'] as num?)?.toInt() ?? 0,
        fallbackNote: (fb != null && fb.isNotEmpty) ? fb : null,
      );
    } on SpektraHostException catch (e) {
      if (!_runningCpu && e.looksLikeOom && _installDir != null) {
        onLog?.call('导出显存不足，自动切换 CPU FP64 重试原尺寸导出：$e');
        await _startUnlocked(
          installDir: _installDir!,
          forceCpu: true,
          fallbackNote: 'Vulkan 显存不足，已自动回退 CPU FP64 继续原尺寸导出',
        );
        await _ensureOpenUnlocked(sourcePath, params);
        req['session'] = _activeSession;
        final resp = await _callRaw('export_frame', req, timeout: const Duration(minutes: 20));
        final r = resp.header['result'] as Map<String, dynamic>? ?? const {};
        return SpektraExportOutcome(
          path: (r['path'] as String?) ?? outPath,
          width: (r['width'] as num?)?.toInt() ?? 0,
          height: (r['height'] as num?)?.toInt() ?? 0,
          fallbackNote: '已自动切换 CPU FP64 完成原尺寸导出',
        );
      }
      rethrow;
    }
  }

  Future<void> _ensureReadyForCall() async {
    if (_proc != null && status.available) return;
    final dir = _installDir ?? detectInstallDir();
    if (dir == null) {
      throw const SpektraHostException('未找到本机 Spektra Studio 安装目录，请在右上角手动选择。');
    }
    final s = await _startUnlocked(installDir: dir, forceCpu: _runningCpu);
    if (!s.available) {
      throw SpektraHostException(s.error ?? 'Spektra 引擎无法启动');
    }
  }

  Future<void> stop() => _serialized(_stopUnlocked);

  Future<void> _stopUnlocked() async {
    final proc = _proc;
    _proc = null;
    _activeSession = null;
    _activeSourcePath = null;
    _activeSourceStamp = null;
    _resourcesDir = null;
    if (proc != null) {
      try {
        proc.stdin.add(encodeSpektraFrame({
          'id': _nextId++,
          'method': 'shutdown',
          'params': const {},
        }));
      } catch (_) {}
      _failAllPending(const SpektraHostException('Spektra 引擎已关闭'));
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

  String? get resourcesDir => _resourcesDir;

  /// 一键唤起本机 Spektra Studio 桌面版进行深度精调。
  static Future<bool> openInSpektraStudio(String installDir, {String? filePath}) async {
    final exe = File('$installDir${Platform.pathSeparator}Spektra Studio.exe');
    if (!exe.existsSync()) return false;
    try {
      await Process.start(
        exe.path,
        filePath != null && File(filePath).existsSync() ? [filePath] : const [],
        workingDirectory: installDir,
        mode: ProcessStartMode.detached,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 打开输出文件夹或在资源管理器中高亮目标文件。
  static Future<void> revealInExplorer(String path) async {
    if (!Platform.isWindows) return;
    if (Directory(path).existsSync()) {
      await Process.start('explorer.exe', [path], mode: ProcessStartMode.detached);
    } else if (File(path).existsSync()) {
      await Process.start('explorer.exe', ['/select,', path], mode: ProcessStartMode.detached);
    }
  }
}
