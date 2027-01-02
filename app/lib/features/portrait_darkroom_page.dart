import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/ai_color_service.dart';
import '../core/native_core.dart';
import '../core/portrait_engine_client.dart';
import '../core/studio_platform.dart';
import '../core/studio_state.dart';
import '../core/theme.dart';
import '../widgets/ai_hub_dialog.dart';
import '../widgets/liquid_glass.dart';
import 'portrait/portrait_ai_service.dart';
import 'portrait/portrait_history.dart';
import 'portrait/portrait_models.dart';
import 'portrait/portrait_sidecar_store.dart';
import 'portrait/portrait_workflow.dart';

/// 桌面端人像暗房工作台（对接协议 V1.0，默认 real 进程级 backend）。
class PortraitDarkroomPage extends StatefulWidget {
  const PortraitDarkroomPage({
    super.key,
    required this.state,
    this.client,
    this.sidecarStore,
    this.exportPathPicker,
  });

  final StudioState state;
  final PortraitEngineClient? client;
  final PortraitSidecarStore? sidecarStore;
  final Future<String?> Function(String defaultPath, String extension)?
      exportPathPicker;

  @override
  State<PortraitDarkroomPage> createState() => _PortraitDarkroomPageState();
}

class _PortraitDarkroomPageState extends State<PortraitDarkroomPage> {
  late final PortraitEngineClient _client =
      widget.client ?? PortraitEngineClient();
  late final PortraitSidecarStore _store =
      widget.sidecarStore ?? PortraitSidecarStore();
  PortraitHistory _history = PortraitHistory();
  final PortraitPresetStore _presetStore = PortraitPresetStore();
  final FocusNode _focusNode = FocusNode();

  final List<String> _photos = [];
  bool _sendingToColor = false;
  int _selectedIdx = 0;

  PortraitEditState _edit = const PortraitEditState();
  PortraitCapabilities? _caps;
  PortraitInitResult? _init;
  List<PortraitFaceBox> _faces = const [];
  ui.Image? _previewImage;
  ui.Image? _originalImage;
  ui.Image? _beforeCropImage;
  Map<String, dynamic> _beforeCropRegion = const {};
  int _previewW = 0;
  int _previewH = 0;

  String _viewMode = 'effect'; // original | mask | effect | split | side_by_side
  double _splitPos = 0.5;
  bool _holdBefore = false;
  bool _zoom100 = false;
  final Map<String, dynamic> _region = const {
    'x': 0.25,
    'y': 0.25,
    'w': 0.5,
    'h': 0.5
  };
  bool _engineReady = false;
  Future<bool>? _initFuture;
  bool _rendering = false;
  bool _exporting = false;
  bool _crashed = false;
  bool _diagnosticsExpanded = false;

  // RAW -> cached 16-bit TIFF mapping for native NEF/RAW editing
  final Map<String, String> _rawDecodedPaths = <String, String>{};

  // AI Portrait Director (4-plan full-dimension diagnosis)
  final TextEditingController _aiIntentCtrl = TextEditingController();
  bool _aiAnalyzing = false;
  PortraitAiAdvice? _aiAdvice;
  String? _aiError;
  bool _aiIncludeShape = true;
  String? _appliedAiPlanId;

  // Evoto / 像素蛋糕风格右侧竖排图标分类栏当前选中项
  String _activeControlTab = 'ai'; // ai | tone | skin | face | shape | style | repair | preset
  bool _filmstripCollapsed = false;
  bool _hasBiRefNet = false;

  static const Set<String> _perFaceModules = {
    'skin',
    'eyes',
    'mouth',
    'shape',
    'relight',
  };

  String get _resolvedModelsDir => PortraitEngineClient.resolveModelsDir(
        configuredDir: widget.state.portraitModelsDir,
      );

  String _modelsStatus = '未核验';
  String _statusText = '引擎待机（打开照片时懒启动）';
  String? _degradedBanner;
  String? _exportError;
  double? _jobProgress;
  String? _activeExportJobId;
  int _revisionSeq = 1;
  String? _activeSessionId;
  String? _sourceSha256;
  int _sessionEpoch = 0;
  int _previewGeneration = 0;
  Timer? _previewDebounce;
  String? _lastExportPath;
  final Map<String, PortraitHistory> _histories = <String, PortraitHistory>{};
  final Map<String, PortraitEditState> _editCache = <String, PortraitEditState>{};
  final Set<String> _checkedPhotos = <String>{};
  List<PortraitPreset> _customPresets = const [];
  Map<String, dynamic>? _clipboardParams;
  bool _copyIncludeFace = true;
  bool _relightDragMode = false;
  bool _liquifyBrushMode = false;
  double _liquifyRadius = 0.065;
  double _liquifyStrength = 0.55;
  Offset? _liquifyDragStart;
  Offset? _liquifyDragCur;
  Offset? _liquifyNormStart;
  String _repairTool = 'remove'; // remove | patch
  bool _repairBrushMode = false;
  double _repairBrushRadius = 0.025;
  double _patchDx = 60;
  double _patchDy = 0;
  bool _repairRunning = false;
  List<PortraitMaskStroke> _repairDraft = const [];
  final List<PortraitStrokePoint> _activeStrokePts = [];
  String _repairStatus = '';
  bool _batchRunning = false;
  double _batchProgress = 0.0;
  String _batchStatus = '';
  PortraitBatchQueue? _batchQueue;

  bool get _isMock => _init?.isMock ?? _caps?.isMock ?? false;

  String get _deviceLabel {
    final dev =
        (_init?.activeDevice ?? _caps?.activeDevice ?? _client.activeDevice)
            .toLowerCase();
    if (dev.contains('coreml')) return 'CoreML';
    return dev.contains('directml') || dev == 'gpu' || dev == 'cuda'
        ? 'DirectML'
        : 'CPU';
  }

  String? get _currentPhoto => _photos.isEmpty
      ? null
      : _photos[_selectedIdx.clamp(0, _photos.length - 1)];

  bool get _effectiveBefore => _viewMode == 'original' || _holdBefore;

  Map<String, dynamic> get _activeRegion =>
      _zoom100 ? _region : const {'x': 0.0, 'y': 0.0, 'w': 1.0, 'h': 1.0};

  @override
  void initState() {
    super.initState();
    _client.onLog = widget.state.log;
    _client.onEvent = _handleEngineEvent;
    _client.onDegraded = (msg, code) {
      if (!mounted) return;
      setState(() {
        _degradedBanner = '$msg ($code)';
        _statusText = '已降级至 CPU 模式';
      });
    };
    _client.onCrash = (code, tail) {
      if (!mounted) return;
      setState(() {
        _crashed = true;
        _engineReady = false;
        _rendering = false;
        _exporting = false;
        _jobProgress = null;
        _statusText = '引擎异常退出 (code $code)，点击「重启引擎」自动恢复当前修图状态';
      });
    };
    unawaited(_loadCustomPresets());
    widget.state.addListener(_onStudioStateChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _consumeIncomingPhotos();
    });
  }

  void _onStudioStateChanged() {
    if (!mounted) return;
    _consumeIncomingPhotos();
  }

  @override
  void dispose() {
    _sessionEpoch++;
    widget.state.removeListener(_onStudioStateChanged);
    _previewDebounce?.cancel();
    _aiIntentCtrl.dispose();
    _focusNode.dispose();
    _previewImage?.dispose();
    _originalImage?.dispose();
    _beforeCropImage?.dispose();
    if (widget.client == null && StudioPlatform.supportsPortraitEngine) {
      unawaited(_client.shutdown());
    }
    super.dispose();
  }

  void _consumeIncomingPhotos() {
    if (!StudioPlatform.supportsPortraitEngine) return;
    final baseUpdates = widget.state.consumePendingPortraitBaseUpdates();
    if (baseUpdates.isNotEmpty) {
      unawaited(_applyPortraitBaseUpdates(baseUpdates));
    }
    final incoming = widget.state.consumePendingPortraitDarkroomPaths();
    if (incoming.isEmpty) return;
    unawaited(_addPhotos(incoming));
  }

  /// Swaps the underlying color-graded base image in-place while preserving all portrait retouch edits,
  /// masks, liquify strokes, undo history, and sidecar state.
  Future<void> _applyPortraitBaseUpdates(
    List<({String sourcePath, String oldPath, String newPath})> updates,
  ) async {
    String? targetToOpen;
    var preservedCount = 0;
    for (final u in updates) {
      final idx = _photos.indexOf(u.oldPath);
      if (idx >= 0) {
        final preservedEdit = _currentPhoto == u.oldPath
            ? _edit
            : (_editCache[u.oldPath] ?? await _store.load(u.oldPath) ?? const PortraitEditState());
        final preservedHistory = _histories[u.oldPath];
        _editCache[u.newPath] = preservedEdit;
        if (preservedHistory != null) {
          _histories[u.newPath] = preservedHistory;
        }
        _photos[idx] = u.newPath;
        if (_checkedPhotos.remove(u.oldPath)) {
          _checkedPhotos.add(u.newPath);
        }
        unawaited(_store.save(u.newPath, preservedEdit));
        _selectedIdx = idx;
        targetToOpen = u.newPath;
        preservedCount++;
      } else {
        if (!_photos.contains(u.newPath)) {
          _photos.add(u.newPath);
        }
        _selectedIdx = _photos.indexOf(u.newPath);
        targetToOpen = u.newPath;
      }
    }
    if (!mounted) return;
    setState(() {
      _statusText = preservedCount > 0
          ? '已同步更新色彩底图，原有人像精修参数已完整保留'
          : '已载入更新后的色彩底图';
    });
    if (preservedCount > 0) {
      widget.state.showToast('已同步更新色彩底图，原有人像精修参数已完整保留');
    }
    if (targetToOpen != null) {
      await _openPhotoSession(targetToOpen);
    }
  }

  /// Losslessly exports the current retouched portrait as an uncompressed 16-bit TIFF
  /// and sends it directly back to Color Grading for further film/color finishing.
  Future<void> _sendCurrentToColorGrading() async {
    final path = _currentPhoto;
    final sid = _activeSessionId;
    if (path == null || _sendingToColor) return;
    if (sid == null || !_engineReady || _crashed) {
      widget.state.sendPhotosToFilmDevelop([path]);
      return;
    }
    setState(() {
      _sendingToColor = true;
      _statusText = '正在将人像精修成片无损（16-bit TIFF）送回色彩管理…';
    });
    try {
      final handoffDir = Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}halolab_portrait_handoff',
      );
      if (!await handoffDir.exists()) {
        await handoffDir.create(recursive: true);
      }
      try {
        final existing = handoffDir.listSync().whereType<File>().toList()
          ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
        for (final old in existing.skip(20)) {
          old.deleteSync();
        }
      } catch (_) {}
      final base = _fileName(path)
          .replaceAll(RegExp(r'\.[^.]+$'), '')
          .replaceAll(RegExp(r'[^\w\u4e00-\u9fa5-]'), '_');
      final ts = DateTime.now().millisecondsSinceEpoch;
      final outPath =
          '${handoffDir.path}${Platform.pathSeparator}${base}_retouched_$ts.tif';
      final res = await _client.exportImage(
        sessionId: sid,
        outputPath: outPath,
        format: 'tiff',
        tiffCompression: 'none',
        colorSpace: 'srgb',
        preserveExif: true,
        preserveIcc: true,
      );
      if (!mounted) return;
      setState(() {
        _sendingToColor = false;
        _statusText = '已将人像精修成片送回色彩管理';
      });
      widget.state.showToast('已携带人像精修结果（16-bit TIFF）送回色彩管理');
      widget.state.sendPhotosToFilmDevelop([res.outputPath]);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sendingToColor = false;
        _statusText = '送回色彩管理失败：$e';
      });
      widget.state.showToast('送回色彩管理失败：$e', isError: true);
    }
  }

  void _handleEngineEvent(PortraitEngineEvent ev) {
    if (!mounted) return;
    final exportJob = _activeExportJobId;
    if (exportJob != null && ev.jobId != exportJob) {
      // 导出期间只接收当前导出 jobId 的事件，避免预览进度污染导出进度条。
      if (ev.event == 'progress' || ev.event == 'jobFinished') return;
    }
    if (ev.event == 'progress') {
      final frac = (ev.data['fraction'] as num?)?.toDouble();
      final msg = ev.data['message'] as String?;
      setState(() {
        if (exportJob == null || ev.jobId == exportJob) _jobProgress = frac;
        if (msg != null &&
            msg.isNotEmpty &&
            (exportJob == null || ev.jobId == exportJob)) {
          _statusText = msg;
        }
      });
    } else if (ev.event == 'jobFinished') {
      if (exportJob == null || ev.jobId == exportJob) {
        setState(() => _jobProgress = null);
      }
    }
  }

  Future<bool> _ensureEngineInitialized({String? mockFault}) async {
    if (!StudioPlatform.supportsPortraitEngine) {
      if (mounted) {
        setState(() => _statusText = '人像暗房引擎仅在桌面端（Windows / macOS）受支持');
      }
      return false;
    }
    if (_engineReady && !_crashed && mockFault == null) return true;
    final existing = _initFuture;
    if (existing != null && mockFault == null) return existing;
    final fut = _doInitializeEngine(mockFault: mockFault);
    if (mockFault == null) _initFuture = fut;
    try {
      return await fut;
    } finally {
      if (identical(_initFuture, fut)) _initFuture = null;
    }
  }

  Future<bool> _doInitializeEngine({String? mockFault}) async {
    final modelsDir = _resolvedModelsDir;
    if (mounted) {
      setState(() {
        _statusText = '正在启动人像暗房引擎…';
      });
    }
    try {
      final init = await _client.initialize(
        modelsDir: modelsDir,
        cacheDir: _store.cacheDir.path,
        preferredDevice: 'auto',
        engineMode: 'real',
        mockFault: mockFault,
      );
      final caps = await _client.getCapabilities();
      String modelStatus;
      var hasBiRef = false;
      try {
        final verify = await _client.verifyModels(modelsDir: modelsDir);
        final rawList = (verify['models'] as List? ?? const []);
        var okCount = 0;
        var reqTotal = 0;
        var reqOk = 0;
        for (final item in rawList) {
          if (item is Map) {
            final status = item['status']?.toString() ?? '';
            final req = item['required'] == true;
            if (status == 'ok') {
              okCount++;
              if (item['id']?.toString() == 'birefnet_lite') hasBiRef = true;
            }
            if (req) {
              reqTotal++;
              if (status == 'ok') reqOk++;
            }
          }
        }
        if (rawList.isNotEmpty) {
          final allOk = reqTotal > 0 ? reqOk == reqTotal : okCount == rawList.length;
          modelStatus = allOk
              ? '$okCount/${rawList.length} 通过'
              : '$okCount/${rawList.length} 就绪';
        } else {
          final verified = (verify['verifiedCount'] as num?)?.toInt() ?? 0;
          modelStatus = '$verified/$verified 通过';
        }
      } on PortraitEngineException catch (e) {
        modelStatus = '失败 ${e.code}';
      } catch (e) {
        modelStatus = '失败 INTERNAL_ERROR';
      }
      if (!mounted) return false;
      setState(() {
        _engineReady = true;
        _crashed = false;
        _init = init;
        _caps = caps;
        _hasBiRefNet = hasBiRef;
        _modelsStatus = modelStatus;
        if (init.degraded) {
          _degradedBanner =
              '引擎已自动降级为 ${init.activeDevice} (${init.fallbackCode ?? 'GPU_OOM_FALLBACK'})';
        }
        _statusText =
            '引擎就绪 · ${init.isMock ? 'MOCK' : 'REAL'} · ${init.activeDevice}';
      });
      return true;
    } on PortraitEngineException catch (e) {
      if (!mounted) return false;
      setState(() {
        _engineReady = false;
        _statusText = '启动失败：${e.code} ${e.message}';
      });
      return false;
    } catch (e) {
      if (!mounted) return false;
      setState(() {
        _engineReady = false;
        _statusText = '启动失败：INTERNAL_ERROR $e';
      });
      return false;
    }
  }

  Future<void> _pickModelsDirectory() async {
    if (!StudioPlatform.supportsPortraitEngine) return;
    final selected = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择人像模型目录（含 manifest.json 与 .onnx）',
      initialDirectory: Directory(_resolvedModelsDir).existsSync() ? _resolvedModelsDir : null,
    );
    if (selected == null || selected.trim().isEmpty || !mounted) return;
    widget.state.setPortraitModelsDir(selected.trim());
    setState(() => _statusText = '已切换模型目录：$selected，正在重启引擎校验…');
    await _restartAndRecover();
  }

  Future<void> _restartAndRecover() async {
    if (!StudioPlatform.supportsPortraitEngine) return;
    final epoch = ++_sessionEpoch;
    setState(() {
      _crashed = false;
      _degradedBanner = null;
      _engineReady = false;
      _activeSessionId = null;
    });
    await _client.shutdown();
    if (!mounted || epoch != _sessionEpoch) return;
    final ok = await _ensureEngineInitialized();
    if (ok && mounted && epoch == _sessionEpoch && _currentPhoto != null) {
      await _openPhotoSession(_currentPhoto!);
    }
  }

  Future<void> _pickPhotos() async {
    if (!StudioPlatform.supportsPortraitEngine) return;
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const [
        'jpg',
        'jpeg',
        'png',
        'bmp',
        'tif',
        'tiff',
        'nef'
      ],
      allowMultiple: true,
    );
    if (result == null) return;
    final paths = result.paths.whereType<String>().toList();
    if (paths.isNotEmpty) await _addPhotos(paths);
  }

  Future<void> _addPhotos(List<String> paths) async {
    if (!StudioPlatform.supportsPortraitEngine) return;
    final added = <String>[];
    for (final p in paths) {
      if (p.trim().isEmpty) continue;
      if (!_photos.contains(p)) {
        _photos.add(p);
        added.add(p);
      }
    }
    if (added.isEmpty && _photos.isNotEmpty) {
      final idx = _photos.indexOf(paths.first);
      await _selectPhoto(idx < 0 ? 0 : idx);
      return;
    }
    setState(() {});
    if (_photos.isNotEmpty) {
      final targetIdx = _photos.indexOf(added.first);
      await _selectPhoto(targetIdx < 0 ? 0 : targetIdx);
    }
  }

  Future<void> _selectPhoto(int index) async {
    if (index < 0 || index >= _photos.length) return;
    final prevPath = _currentPhoto;
    if (prevPath != null && prevPath != _photos[index]) {
      _histories[prevPath] = _history;
      _editCache[prevPath] = _edit;
    }
    setState(() => _selectedIdx = index);
    await _openPhotoSession(_photos[index]);
  }

  Future<void> _openPhotoSession(String path) async {
    if (!StudioPlatform.supportsPortraitEngine) return;
    final epoch = ++_sessionEpoch;
    final prevSessionId = _activeSessionId;
    _previewDebounce?.cancel();
    if (prevSessionId != null && _engineReady && !_crashed) {
      unawaited(_client.closeSession(sessionId: prevSessionId).catchError((_) => const <String, dynamic>{}));
    }
    final cached = _editCache[path];
    final restored = cached ?? await _store.load(path);
    if (!mounted || epoch != _sessionEpoch) return;
    final initial = restored ?? const PortraitEditState();
    if (initial.revision >= _revisionSeq) _revisionSeq = initial.revision;
    _history = _histories.putIfAbsent(path, () => PortraitHistory(initial: initial));
    setState(() {
      _edit = initial;
      _viewMode = 'effect';
      _holdBefore = false;
      _zoom100 = false;
      _faces = const [];
      _sourceSha256 = null;
      _aiAdvice = null;
      _aiError = null;
      _appliedAiPlanId = null;
      _beforeCropImage?.dispose();
      _beforeCropImage = null;
      _beforeCropRegion = const {};
    });

    final enginePath = await _resolveEngineSourcePath(path, epoch);
    if (enginePath == null || !mounted || epoch != _sessionEpoch) return;

    final ok = await _ensureEngineInitialized();
    if (!ok || !mounted || epoch != _sessionEpoch) return;

    final sessionId =
        'sess-${path.hashCode.toUnsigned(32).toRadixString(16)}-${epoch % 100000}';
    try {
      final info = await _client.importImage(enginePath);
      if (!mounted || epoch != _sessionEpoch) return;
      _sourceSha256 = info.sha256;
      await _client.createEditSession(
        sessionId: sessionId,
        sourcePath: enginePath,
        initialState:
            initial.toJson(sourcePath: enginePath, sourceSha256: info.sha256),
      );
      // 恢复会话后将 sidecar 中的画笔蒙版以 op:'replace' 重放到引擎。
      for (final entry in initial.masks.entries) {
        await _client.updateMask(
          sessionId: sessionId,
          target: entry.key,
          op: 'replace',
          strokes: [for (final s in entry.value) s.toJson()],
        );
      }
      if (!mounted || epoch != _sessionEpoch) return;
      _activeSessionId = sessionId;
      if (prevSessionId != null && prevSessionId != sessionId) {
        try {
          await _client.closeSession(sessionId: prevSessionId);
        } catch (_) {}
      }
      await _renderOriginalFrame(sessionId, epoch);
      if (!mounted || epoch != _sessionEpoch) return;
      try {
        final faces = await _client.detectFaces(sessionId: sessionId);
        if (mounted && epoch == _sessionEpoch) {
          setState(() {
            _faces = faces;
            if (_edit.selectedFaceId != null &&
                !faces.any((f) => f.faceId == _edit.selectedFaceId)) {
              _edit = _edit.copyWith(selectedFaceId: null);
            }
          });
        }
      } catch (_) {
        if (mounted && epoch == _sessionEpoch)
          setState(() => _faces = const []);
      }
      _requestPreview(immediate: true);
      if (mounted && epoch == _sessionEpoch) {
        final rawTag = _isRawPath(path) ? ' · RAW 16-bit 原生解码' : '';
        setState(() {
          _statusText =
              '${_fileName(path)} · ${info.width}×${info.height}$rawTag · ${restored != null ? '已恢复 sidecar 参数' : '新会话'} · 人脸 ${_faces.length}';
        });
      }
    } on PortraitEngineException catch (e) {
      if (!mounted || epoch != _sessionEpoch) return;
      setState(() => _statusText = '打开失败：${e.code} ${e.message}');
    } catch (e) {
      if (!mounted || epoch != _sessionEpoch) return;
      setState(() => _statusText = '打开失败：INTERNAL_ERROR $e');
    }
  }

  static bool _isRawPath(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.nef') ||
        lower.endsWith('.nrw') ||
        lower.endsWith('.dng') ||
        lower.endsWith('.cr2') ||
        lower.endsWith('.arw');
  }

  /// 将 `.NEF`/RAW 通过宿主 `z30_core_api`（`rawler`）原生全尺寸 16-bit 解码为缓存 TIFF16；
  /// 非 RAW 原样透传。
  Future<String?> _resolveEngineSourcePath(String path, int epoch) async {
    if (!_isRawPath(path)) return path;
    final cached = _rawDecodedPaths[path];
    if (cached != null && File(cached).existsSync()) return cached;
    final stat = await File(path).stat();
    final key = '${path.toLowerCase()}|${stat.size}|${stat.modified.millisecondsSinceEpoch}'.hashCode.toUnsigned(32).toRadixString(16);
    final cacheDir = _store.cacheDir;
    await cacheDir.create(recursive: true);
    final tiffPath = '${cacheDir.path}${Platform.pathSeparator}raw16_$key.tif';
    if (File(tiffPath).existsSync()) {
      _rawDecodedPaths[path] = tiffPath;
      return tiffPath;
    }
    if (mounted && epoch == _sessionEpoch) {
      setState(() => _statusText = '正在通过原生 16-bit RAW 管线解码 ${_fileName(path)}…');
    }
    final decoded = await Z30NativeCore.decodeNefToTiff16FileAsync(path, tiffPath);
    if (decoded == null || !File(tiffPath).existsSync()) {
      if (mounted && epoch == _sessionEpoch) {
        setState(() => _statusText = 'RAW 16-bit 解码失败：请确认 z30_core_api.dll 已加载且文件完好');
      }
      return null;
    }
    _rawDecodedPaths[path] = tiffPath;
    return tiffPath;
  }

  Future<void> _renderOriginalFrame(String sessionId, int epoch) async {
    final neutral = await _client.applyAdjustment(
      sessionId: sessionId,
      revision: _revisionSeq,
      params: const PortraitEditState().toParamsJson(),
    );
    if (!mounted || epoch != _sessionEpoch) return;
    if (neutral['revision'] is num) {
      _revisionSeq = (neutral['revision'] as num).toInt();
    }
    final raw = await _client.generatePreview(
      sessionId: sessionId,
      revision: _revisionSeq,
      maxEdge: 1280,
      includeRepairs: false,
    );
    final img = await _decodeRgba(raw.rgba, raw.width, raw.height);
    if (!mounted || epoch != _sessionEpoch) {
      img.dispose();
      return;
    }
    final old = _originalImage;
    setState(() => _originalImage = img);
    old?.dispose();
    await _updateBeforeCrop();
  }

  Future<ui.Image> _decodeRgba(Uint8List bytes, int w, int h) {
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(bytes, w, h, ui.PixelFormat.rgba8888, c.complete);
    return c.future;
  }

  Future<void> _updateBeforeCrop() async {
    final src = _originalImage;
    if (src == null) return;
    final r = _activeRegion;
    final q = _edit.rotationQuarter % 4;
    final flip = _edit.flipHorizontal;
    final key = '${r['x']},${r['y']},${r['w']},${r['h']},q=$q,f=$flip';
    final oldKey = _beforeCropRegion['__key']?.toString() ?? '';
    if (_beforeCropImage != null && key == oldKey) return;

    // First orient full original image by rotationQuarter & flipHorizontal so Before matches canvas.
    final swapped = q == 1 || q == 3;
    final fullW = swapped ? src.height : src.width;
    final fullH = swapped ? src.width : src.height;
    final rx = ((r['x'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0);
    final ry = ((r['y'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0);
    final rw = ((r['w'] as num?)?.toDouble() ?? 1.0).clamp(0.01, 1.0 - rx);
    final rh = ((r['h'] as num?)?.toDouble() ?? 1.0).clamp(0.01, 1.0 - ry);
    final outW = (rw * fullW).round().clamp(1, 4096);
    final outH = (rh * fullH).round().clamp(1, 4096);

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    // Map full oriented canvas into cropped output rect.
    canvas.translate(-rx * fullW, -ry * fullH);
    if (flip) {
      canvas.translate(fullW.toDouble(), 0);
      canvas.scale(-1.0, 1.0);
    }
    canvas.translate(fullW / 2.0, fullH / 2.0);
    if (q != 0) {
      canvas.rotate(q * math.pi / 2.0);
    }
    canvas.translate(-src.width / 2.0, -src.height / 2.0);
    canvas.drawImage(src, Offset.zero, Paint()..filterQuality = FilterQuality.medium);
    final pic = recorder.endRecording();
    final img = await pic.toImage(outW, outH);
    pic.dispose();
    if (!mounted) {
      img.dispose();
      return;
    }
    final old = _beforeCropImage;
    setState(() {
      _beforeCropImage = img;
      _beforeCropRegion = {'__key': key};
    });
    old?.dispose();
  }

  void _rotateCanvas(int deltaQuarter) {
    final nextQ = ((_edit.rotationQuarter + deltaQuarter) % 4 + 4) % 4;
    _commitEdit(_edit.copyWith(rotationQuarter: nextQ), immediate: true);
  }

  void _commitEdit(
    PortraitEditState next, {
    String? coalesceKey,
    bool immediate = false,
  }) {
    final rotChanged = next.rotationQuarter != _edit.rotationQuarter;
    final flipChanged = next.flipHorizontal != _edit.flipHorizontal;
    final stamped = next.copyWith(revision: ++_revisionSeq);
    _history.push(stamped, coalesceKey: coalesceKey);
    setState(() => _edit = stamped);
    final path = _currentPhoto;
    if (path != null) {
      _editCache[path] = stamped;
      unawaited(_store.save(path, stamped, sourceSha256: _sourceSha256));
    }
    if (rotChanged || flipChanged) {
      _beforeCropRegion = const {};
      unawaited(_updateBeforeCrop());
    }
    _requestPreview(immediate: immediate);
    if (rotChanged && _activeSessionId != null && _engineReady && !_crashed) {
      final sid = _activeSessionId!;
      final epoch = _sessionEpoch;
      final rotRev = stamped.revision;
      unawaited(() async {
        await Future<void>.delayed(const Duration(milliseconds: 220));
        if (!mounted || epoch != _sessionEpoch || _edit.revision != rotRev) return;
        try {
          final faces = await _client.detectFaces(sessionId: sid);
          if (mounted && epoch == _sessionEpoch) {
            setState(() => _faces = faces);
          }
        } catch (_) {}
      }());
    }
  }

  void _requestPreview({bool immediate = false, String? mockFault}) {
    _previewDebounce?.cancel();
    if (immediate || mockFault != null) {
      unawaited(_runPreview(mockFault: mockFault));
      return;
    }
    _previewDebounce = Timer(const Duration(milliseconds: 100), () {
      unawaited(_runPreview());
    });
  }

  Future<void> _runPreview({String? mockFault}) async {
    final sid = _activeSessionId;
    if (sid == null || !_engineReady || _crashed) return;
    final epoch = _sessionEpoch;
    final gen = ++_previewGeneration;
    final rev = _revisionSeq;
    final region = _zoom100 ? Map<String, dynamic>.from(_region) : null;
    final wantMask = _viewMode == 'mask';
    setState(() => _rendering = true);
    try {
      await _client.applyAdjustment(
        sessionId: sid,
        revision: rev,
        params: _edit.toParamsJson(),
      );
      int w;
      int h;
      Uint8List rgba;
      bool degraded = false;
      String? fallbackCode;
      String device = _client.activeDevice;

      if (_zoom100) {
        final tile = await _client.renderFullResolution(
          sessionId: sid,
          revision: rev,
          region: region,
          flipHorizontal: _edit.flipHorizontal,
          outputFormat: 'rgbaTile',
        );
        w = tile.width;
        h = tile.height;
        rgba = tile.rgba ?? Uint8List(0);
      } else {
        final frame = await _client.generatePreview(
          sessionId: sid,
          revision: rev,
          maxEdge: 1280,
          region: region,
          includeMaskOverlay: wantMask,
          flipHorizontal: _edit.flipHorizontal,
          mockFault: mockFault,
        );
        w = frame.width;
        h = frame.height;
        rgba = frame.rgba;
        degraded = frame.degraded;
        fallbackCode = frame.fallbackCode;
        device = frame.activeDevice;
      }
      if (w <= 0 || h <= 0 || rgba.length < w * h * 4) {
        throw const PortraitEngineException('预览帧 RGBA8 数据长度不合法');
      }
      final img = await _decodeRgba(rgba, w, h);
      if (!mounted || epoch != _sessionEpoch || gen != _previewGeneration) {
        img.dispose();
        return;
      }
      final old = _previewImage;
      setState(() {
        _previewImage = img;
        _previewW = w;
        _previewH = h;
        _rendering = false;
        if (degraded) {
          _degradedBanner =
              '已触发 ${fallbackCode ?? 'GPU_OOM_FALLBACK'}，切换至 $device 并限制预览分辨率';
        }
        _statusText = _zoom100
            ? '1:1 ROI · $w×$h RGBA8'
            : '${wantMask ? '掩码叠加' : '预览'} rev $rev · $w×$h · $device';
      });
      old?.dispose();
      await _updateBeforeCrop();
    } on PortraitEngineException catch (e) {
      if (e.isSuperseded || e.isCancelled) {
        if (mounted && epoch == _sessionEpoch && gen == _previewGeneration) {
          setState(() => _rendering = false);
        }
        return;
      }
      if (!mounted || epoch != _sessionEpoch || gen != _previewGeneration)
        return;
      setState(() {
        _rendering = false;
        _statusText = '预览错误：${e.code} ${e.message}';
      });
    } catch (e) {
      if (!mounted || epoch != _sessionEpoch || gen != _previewGeneration)
        return;
      setState(() {
        _rendering = false;
        _statusText = '预览错误：INTERNAL_ERROR $e';
      });
    }
  }

  bool _sameRepairLayers(List<PortraitRepairLayer> a, List<PortraitRepairLayer> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].tool != b[i].tool || a[i].dx != b[i].dx || a[i].dy != b[i].dy || a[i].strokes.length != b[i].strokes.length) {
        return false;
      }
    }
    return true;
  }

  Future<void> _applyHistorySnapshot(PortraitEditState target) async {
    final prevLayers = _edit.repairLayers;
    final stamped = target.copyWith(revision: ++_revisionSeq);
    setState(() => _edit = stamped);
    if (_currentPhoto != null) {
      _editCache[_currentPhoto!] = stamped;
      unawaited(
          _store.save(_currentPhoto!, stamped, sourceSha256: _sourceSha256));
    }
    final sid = _activeSessionId;
    if (sid != null && _engineReady && !_sameRepairLayers(prevLayers, stamped.repairLayers)) {
      try {
        await _client.applyRepair(
          sessionId: sid,
          op: 'replace',
          layers: [for (final l in stamped.repairLayers) l.toJson()],
        );
      } catch (_) {}
    }
    if (mounted) _requestPreview(immediate: true);
  }

  void _undo() {
    final prev = _history.undo();
    if (prev == null) return;
    unawaited(_applyHistorySnapshot(prev));
  }

  void _redo() {
    final next = _history.redo();
    if (next == null) return;
    unawaited(_applyHistorySnapshot(next));
  }

  Future<void> _exportCurrent() async {
    final src = _currentPhoto;
    final sid = _activeSessionId;
    if (src == null || sid == null || _exporting) return;

    var format = 'jpeg';
    var quality = 95.0;
    var subsampling = '444';
    var tiffCompression = 'deflate';
    var colorSpace = 'srgb';
    var preserveExif = true;
    var preserveIcc = true;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('导出参数'),
          content: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('JPEG'),
                        selected: format == 'jpeg',
                        onSelected: (_) =>
                            setDialogState(() => format = 'jpeg'),
                      ),
                      ChoiceChip(
                        label: const Text('16-bit TIFF'),
                        selected: format == 'tiff16',
                        onSelected: (_) =>
                            setDialogState(() => format = 'tiff16'),
                      ),
                    ],
                  ),
                  if (format == 'jpeg') ...[
                    Text('质量 ${quality.round()} (1–100)'),
                    Slider(
                      value: quality,
                      min: 1,
                      max: 100,
                      divisions: 99,
                      onChanged: (v) => setDialogState(() => quality = v),
                    ),
                    Wrap(
                      spacing: 8,
                      children: [
                        ChoiceChip(
                          label: const Text('4:4:4'),
                          selected: subsampling == '444',
                          onSelected: (_) =>
                              setDialogState(() => subsampling = '444'),
                        ),
                        ChoiceChip(
                          label: const Text('4:2:0'),
                          selected: subsampling == '420',
                          onSelected: (_) =>
                              setDialogState(() => subsampling = '420'),
                        ),
                      ],
                    ),
                  ] else
                    Wrap(
                      spacing: 8,
                      children: [
                        ChoiceChip(
                          label: const Text('TIFF 无压缩'),
                          selected: tiffCompression == 'none',
                          onSelected: (_) =>
                              setDialogState(() => tiffCompression = 'none'),
                        ),
                        ChoiceChip(
                          label: const Text('TIFF Deflate'),
                          selected: tiffCompression == 'deflate',
                          onSelected: (_) =>
                              setDialogState(() => tiffCompression = 'deflate'),
                        ),
                      ],
                    ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    initialValue: colorSpace,
                    decoration: const InputDecoration(labelText: '色彩空间'),
                    items: const [
                      DropdownMenuItem(value: 'srgb', child: Text('sRGB')),
                      DropdownMenuItem(value: 'keep', child: Text('保留源色彩空间')),
                    ],
                    onChanged: (v) =>
                        setDialogState(() => colorSpace = v ?? 'srgb'),
                  ),
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('保留 EXIF'),
                    value: preserveExif,
                    onChanged: (v) =>
                        setDialogState(() => preserveExif = v ?? true),
                  ),
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('保留 ICC'),
                    value: preserveIcc,
                    onChanged: (v) =>
                        setDialogState(() => preserveIcc = v ?? true),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('开始导出'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;

    final ext = format == 'tiff16' ? 'tiff' : 'jpg';
    final defaultOut = _defaultExportPath(src, ext);
    final String? selected;
    if (widget.exportPathPicker != null) {
      selected = await widget.exportPathPicker!(defaultOut, ext);
    } else {
      selected = await FilePicker.platform.saveFile(
        dialogTitle: '导出人像成片（禁止覆盖原图）',
        fileName: _fileName(defaultOut),
        allowedExtensions:
            format == 'tiff16' ? const ['tif', 'tiff'] : const ['jpg', 'jpeg'],
        type: FileType.custom,
      );
    }
    if (selected == null || selected.trim().isEmpty || !mounted) return;

    var outPath = selected.trim();
    if (!outPath.toLowerCase().endsWith('.$ext') &&
        !(format == 'tiff16' && outPath.toLowerCase().endsWith('.tif'))) {
      outPath = '$outPath.$ext';
    }

    final jobId = _client.nextJobId('export');
    setState(() {
      _exporting = true;
      _activeExportJobId = jobId;
      _jobProgress = 0.0;
      _exportError = null;
      _statusText = '正在导出…';
    });
    try {
      final res = await _client.exportImage(
        sessionId: sid,
        outputPath: outPath,
        format: format,
        quality: quality.round().clamp(1, 100),
        subsampling: subsampling,
        tiffCompression: tiffCompression,
        colorSpace: colorSpace,
        preserveExif: preserveExif,
        preserveIcc: preserveIcc,
        jobId: jobId,
      );
      if (!mounted) return;
      setState(() {
        _lastExportPath = res.outputPath;
        _statusText =
            '导出成功：${_fileName(res.outputPath)} (${res.width}×${res.height}, ${res.bitDepth}-bit)';
      });
    } on PortraitEngineException catch (e) {
      if (!mounted) return;
      setState(() {
        if (e.isCancelled) {
          _statusText = '已取消导出';
        } else {
          _exportError = '${e.code}: ${e.message}';
          _statusText = '导出失败 ${e.code}';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _exportError = 'INTERNAL_ERROR: $e';
        _statusText = '导出失败 INTERNAL_ERROR';
      });
    } finally {
      if (mounted) {
        setState(() {
          _exporting = false;
          _activeExportJobId = null;
          _jobProgress = null;
        });
      }
    }
  }

  Future<void> _cancelActiveExport() async {
    final jid = _activeExportJobId;
    if (jid == null) return;
    try {
      await _client.cancelJob(jobId: jid);
    } catch (_) {}
  }

  Future<void> _injectCrashForTest() async {
    try {
      await _client.getCapabilities(mockFault: 'crash');
    } catch (_) {}
  }

  String _fileName(String path) => path.split(RegExp(r'[\\/]')).last;

  String _defaultExportPath(String src, String ext) {
    final sep = Platform.pathSeparator;
    final idx = src.lastIndexOf(sep);
    final dir = idx >= 0 ? src.substring(0, idx) : '.';
    final name = idx >= 0 ? src.substring(idx + 1) : src;
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    return '$dir${sep}${stem}_portrait.$ext';
  }

  // ── 参数读写：全局或选中人脸 faceParams[faceId] ───────────────────────

  Map<String, dynamic>? _faceOverride(String faceId, String module) {
    final entry = _edit.faceParams[faceId]?[module];
    return entry is Map ? Map<String, dynamic>.from(entry) : null;
  }

  double _toneValue(String key, double fallback) {
    final json = _edit.tone.toJson();
    return (json[key] as num?)?.toDouble() ?? fallback;
  }

  Map<String, dynamic> _globalModuleJson(String module) {
    return _globalModuleJsonOf(_edit, module);
  }

  Map<String, dynamic> _globalModuleJsonOf(PortraitEditState s, String module) {
    switch (module) {
      case 'tone':
        return s.tone.toJson();
      case 'skin':
        return s.skin.toJson();
      case 'eyes':
        return s.eyes.toJson();
      case 'mouth':
        return s.mouth.toJson();
      case 'backdrop':
        return s.backdrop.toJson();
      case 'dodgeBurn':
        return s.dodgeBurn.toJson();
      case 'shape':
        return s.shape.toJson();
      case 'hair':
        return s.hair.toJson();
      case 'relight':
        return s.relight.toJson();
      case 'clothes':
        return s.clothes.toJson();
      default:
        return const <String, dynamic>{};
    }
  }

  double _moduleValue(String module, String key, double fallback) {
    final fid = _edit.selectedFaceId;
    if (fid != null && _perFaceModules.contains(module)) {
      final v = _faceOverride(fid, module)?[key];
      if (v is num) return v.toDouble();
    }
    return (_globalModuleJson(module)[key] as num?)?.toDouble() ?? fallback;
  }

  PortraitEditState _withModuleValue(
    String module,
    String key,
    double value, {
    String? globalModule,
  }) =>
      _withModuleValueOn(_edit, module, key, value, globalModule: globalModule);

  void _restorePortraitToOriginal({required bool keepOrientation}) {
    if (_currentPhoto == null) return;
    final next = keepOrientation
        ? PortraitEditState(
            rotationQuarter: _edit.rotationQuarter,
            flipHorizontal: _edit.flipHorizontal,
            revision: _edit.revision,
          )
        : PortraitEditState(revision: _edit.revision);
    _commitEdit(next, immediate: true);
    setState(() {
      _appliedAiPlanId = null;
      _statusText = keepOrientation
          ? '已还原至原图（保留旋转/翻转），按 Ctrl+Z 可撤销'
          : '已彻底还原至原图（含旋转/翻转），按 Ctrl+Z 可撤销';
    });
    widget.state.showToast(_statusText);
  }

  void _resetModule(String moduleId) {
    final fid = _edit.selectedFaceId;
    if (fid != null && fid.isNotEmpty && _perFaceModules.contains(moduleId)) {
      final nextFaces = <String, Map<String, dynamic>>{
        for (final e in _edit.faceParams.entries)
          e.key: Map<String, dynamic>.from(e.value),
      };
      final entry = Map<String, dynamic>.from(nextFaces[fid] ?? {});
      entry.remove(moduleId);
      nextFaces[fid] = entry;
      _commitEdit(_edit.copyWith(faceParams: nextFaces), immediate: true);
      return;
    }
    switch (moduleId) {
      case 'tone':
        _commitEdit(_edit.copyWith(tone: const PortraitToneParams()), immediate: true);
      case 'skin':
        _commitEdit(_edit.copyWith(skin: const PortraitSkinParams()), immediate: true);
      case 'eyes':
        _commitEdit(_edit.copyWith(eyes: const PortraitEyesParams()), immediate: true);
      case 'mouth':
        _commitEdit(_edit.copyWith(mouth: const PortraitMouthParams()), immediate: true);
      case 'backdrop':
        _commitEdit(_edit.copyWith(backdrop: const PortraitBackdropParams()), immediate: true);
      case 'dodgeBurn':
        _commitEdit(_edit.copyWith(dodgeBurn: const PortraitDodgeBurnParams()), immediate: true);
      case 'shape':
        _commitEdit(_edit.copyWith(shape: const PortraitShapeParams()), immediate: true);
      case 'hair':
        _commitEdit(_edit.copyWith(hair: const PortraitHairParams()), immediate: true);
      case 'relight':
        _commitEdit(_edit.copyWith(relight: const PortraitRelightParams()), immediate: true);
      case 'clothes':
        _commitEdit(_edit.copyWith(clothes: const PortraitClothesParams()), immediate: true);
    }
  }

  Future<void> _loadCustomPresets() async {
    final list = await _presetStore.loadCustom();
    if (mounted) setState(() => _customPresets = list);
  }

  Future<void> _applyPreset(PortraitPreset preset) async {
    _commitEdit(
      pastePortraitParams(_edit, preset.params, includeFaceParams: true),
      immediate: true,
    );
    if (mounted) setState(() => _statusText = '已应用预设「${preset.name}」');
  }

  Future<void> _saveCurrentAsPreset() async {
    final ctrl = TextEditingController(text: '我的预设 ${_customPresets.length + 1}');
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('保存自定义预设'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: '预设名称'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty || !mounted) return;
    final preset = PortraitPreset(
      id: 'custom_${DateTime.now().millisecondsSinceEpoch}',
      name: name,
      params: copyPortraitParams(_edit, includeFaceParams: false),
    );
    final saved = await _presetStore.upsertCustom(preset);
    if (mounted) {
      setState(() {
        _customPresets = saved;
        _statusText = '已保存预设「$name」';
      });
    }
  }

  Future<void> _deleteCustomPreset(String id) async {
    final next = await _presetStore.deleteCustom(id);
    if (mounted) setState(() => _customPresets = next);
  }

  void _copyCurrentParams() {
    final clip = copyPortraitParams(_edit, includeFaceParams: _copyIncludeFace);
    setState(() {
      _clipboardParams = clip;
      _statusText = '已复制修图参数（${_copyIncludeFace ? '含' : '不含'}单脸参数）';
    });
  }

  Future<PortraitEditState> _stateForPhoto(String path) async {
    final cached = _editCache[path];
    if (cached != null) return cached;
    if (path == _currentPhoto) return _edit;
    return (await _store.load(path)) ?? const PortraitEditState();
  }

  Future<void> _pasteParamsTo({bool checkedTargets = false}) async {
    final clip = _clipboardParams;
    if (clip == null) {
      setState(() => _statusText = '剪贴板为空：请先点击「复制参数」');
      return;
    }
    if (!checkedTargets) {
      _commitEdit(
        pastePortraitParams(_edit, clip, includeFaceParams: _copyIncludeFace),
        immediate: true,
      );
      return;
    }
    final targets = _checkedPhotos.isEmpty
        ? List<String>.from(_photos)
        : _photos.where(_checkedPhotos.contains).toList();
    var count = 0;
    for (final path in targets) {
      final base = await _stateForPhoto(path);
      final next = pastePortraitParams(base, clip,
              includeFaceParams: _copyIncludeFace)
          .copyWith(revision: base.revision + 1);
      _editCache[path] = next;
      await _store.save(path, next);
      if (path == _currentPhoto) {
        final stamped = next.copyWith(revision: ++_revisionSeq);
        _history.push(stamped);
        setState(() => _edit = stamped);
        _requestPreview(immediate: true);
      }
      count++;
    }
    if (mounted) {
      setState(() => _statusText = '已批量粘贴参数到 $count 张照片（Relight 自动贴合新脸中心）');
    }
  }

  Future<void> _openBatchExportDialog() async {
    if (_photos.isEmpty || _batchRunning) return;
    var format = 'jpeg';
    var quality = 95.0;
    final firstDir = Directory(_photos.first).parent.path;
    final dirCtrl = TextEditingController(
        text: '${firstDir}${Platform.pathSeparator}portrait_batch_out');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('批量导出队列'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('将串行处理 ${_checkedPhotos.isEmpty ? _photos.length : _checkedPhotos.length} 张照片（每张完成即释放会话缓冲）'),
                const SizedBox(height: 8),
                Wrap(spacing: 8, children: [
                  ChoiceChip(label: const Text('JPEG'), selected: format == 'jpeg', onSelected: (_) => setD(() => format = 'jpeg')),
                  ChoiceChip(label: const Text('16-bit TIFF'), selected: format == 'tiff16', onSelected: (_) => setD(() => format = 'tiff16')),
                ]),
                if (format == 'jpeg') ...[
                  Text('JPEG 质量 ${quality.round()}'),
                  Slider(value: quality, min: 1, max: 100, onChanged: (v) => setD(() => quality = v)),
                ],
                TextField(controller: dirCtrl, decoration: const InputDecoration(labelText: '输出目录（禁止覆盖源文件）')),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('开始批量')),
          ],
        ),
      ),
    );
    final outDir = dirCtrl.text.trim();
    dirCtrl.dispose();
    if (confirmed != true || outDir.isEmpty || !mounted) return;
    if (!await _ensureEngineInitialized()) return;

    final sources = _checkedPhotos.isEmpty
        ? List<String>.from(_photos)
        : _photos.where(_checkedPhotos.contains).toList();
    final items = [for (final s in sources) PortraitBatchItem(sourcePath: s)];
    final queue = PortraitBatchQueue();
    _batchQueue = queue;
    setState(() {
      _batchRunning = true;
      _batchProgress = 0.0;
      _batchStatus = '批处理队列启动（0/${items.length}）';
    });
    await queue.run(
      items: items,
      format: format,
      quality: quality.round(),
      outputDir: outDir,
      prepareSession: (src, _) async {
        final state = await _stateForPhoto(src);
        final resolved = await _resolveEngineSourcePath(src, _sessionEpoch) ?? src;
        final sid = 'batch-${src.hashCode.toUnsigned(32)}-${DateTime.now().microsecondsSinceEpoch}';
        await _client.createEditSession(
          sessionId: sid,
          sourcePath: resolved,
          initialState: state.toJson(sourcePath: resolved),
        );
        return sid;
      },
      paramsFor: (_) => null,
      exportOne: (sid, out, fmt, q, jobId) async {
        await _client.exportImage(
          sessionId: sid,
          outputPath: out,
          format: fmt,
          quality: q,
          preserveExif: true,
          preserveIcc: true,
          jobId: jobId,
        );
      },
      closeSession: (sid) async {
        await _client.closeSession(sessionId: sid);
      },
      cancelJob: (jobId) async {
        await _client.cancelJob(jobId: jobId);
      },
      onUpdate: (item) {
        if (!mounted) return;
        final done = items.where((e) => e.status == PortraitBatchStatus.success || e.status == PortraitBatchStatus.failed || e.status == PortraitBatchStatus.cancelled).length;
        setState(() {
          _batchProgress = done / items.length;
          final okCount = items.where((e) => e.status == PortraitBatchStatus.success).length;
          final failCount = items.where((e) => e.status == PortraitBatchStatus.failed).length;
          _batchStatus = '批量 $done/${items.length} · 成功 $okCount · 失败 $failCount · ${_fileName(item.sourcePath)}';
        });
      },
    );
    if (mounted) {
      setState(() {
        _batchRunning = false;
        _batchProgress = 1.0;
        final okCount = items.where((e) => e.status == PortraitBatchStatus.success).length;
        final failCount = items.where((e) => e.status == PortraitBatchStatus.failed).length;
        _batchStatus = queue.isCancelled ? '批量已取消（成功 $okCount 张）' : '批量完成：成功 $okCount 张，失败 $failCount 张';
        _statusText = _batchStatus;
      });
    }
  }

  void _dragRelightCenter(DragUpdateDetails d, Size canvasSize, double imageAspect) {
    final faces = _faces;
    if (faces.isEmpty) return;
    final sel = _edit.selectedFaceId;
    final face = faces.firstWhere((f) => f.faceId == sel, orElse: () => faces.first);
    double fw;
    double fh;
    if (canvasSize.width / canvasSize.height > imageAspect) {
      fh = canvasSize.height;
      fw = fh * imageAspect;
    } else {
      fw = canvasSize.width;
      fh = fw / imageAspect;
    }
    final r = _activeRegion;
    final rx = (r['w'] as num?)?.toDouble() ?? 1.0;
    final ry = (r['h'] as num?)?.toDouble() ?? 1.0;
    final faceScreenW = (face.w / rx) * fw;
    final faceScreenH = (face.h / ry) * fh;
    if (faceScreenW <= 1 || faceScreenH <= 1) return;
    final nx = _moduleValue('relight', 'offsetX', 0.0) + d.delta.dx / faceScreenW;
    final ny = _moduleValue('relight', 'offsetY', 0.0) + d.delta.dy / faceScreenH;
    var next = _withModuleValue('relight', 'offsetX', nx.clamp(-1.5, 1.5));
    next = _withModuleValueOn(next, 'relight', 'offsetY', ny.clamp(-1.5, 1.5));
    _commitEdit(next, coalesceKey: 'relight.drag');
  }

  PortraitEditState _withModuleValueOn(
    PortraitEditState base,
    String module,
    String key,
    double value, {
    String? globalModule,
  }) {
    final fid = base.selectedFaceId;
    if (fid != null && fid.isNotEmpty && _perFaceModules.contains(module)) {
      final nextFaces = <String, Map<String, dynamic>>{
        for (final e in base.faceParams.entries) e.key: Map<String, dynamic>.from(e.value),
      };
      final existing = nextFaces[fid]?[module];
      final existingMap = existing is Map ? Map<String, dynamic>.from(existing) : null;
      final section = <String, dynamic>{..._globalModuleJsonOf(base, module), ...?existingMap, key: value};
      nextFaces[fid] = <String, dynamic>{...?nextFaces[fid], module: section};
      return base.copyWith(faceParams: nextFaces);
    }
    final merged = <String, dynamic>{..._globalModuleJsonOf(base, module), key: value};
    switch (globalModule ?? module) {
      case 'tone':
        return base.copyWith(tone: PortraitToneParams.fromJson(merged));
      case 'skin':
        return base.copyWith(skin: PortraitSkinParams.fromJson(merged));
      case 'eyes':
        return base.copyWith(eyes: PortraitEyesParams.fromJson(merged));
      case 'mouth':
        return base.copyWith(mouth: PortraitMouthParams.fromJson(merged));
      case 'backdrop':
        return base.copyWith(backdrop: PortraitBackdropParams.fromJson(merged));
      case 'dodgeBurn':
        return base.copyWith(dodgeBurn: PortraitDodgeBurnParams.fromJson(merged));
      case 'shape':
        return base.copyWith(shape: PortraitShapeParams.fromJson(merged));
      case 'hair':
        return base.copyWith(hair: PortraitHairParams.fromJson(merged));
      case 'relight':
        return base.copyWith(relight: PortraitRelightParams.fromJson(merged));
      case 'clothes':
        return base.copyWith(clothes: PortraitClothesParams.fromJson(merged));
      default:
        return base;
    }
  }

  Widget _groupSlider(String module, String label, String key, double fallback,
      {double min = 0.0, double max = 1.0, int? decimals}) {
    final v = _moduleValue(module, key, fallback);
    final d = decimals ?? (min < 0 || max <= 2 && max != 1 ? 2 : 0);
    final display = d == 0
        ? '${(v * (max <= 1 && min >= 0 ? 100 : 1)).round()}'
        : v.toStringAsFixed(d);
    final scope = _edit.selectedFaceId ?? 'global';
    return _buildSliderRow(
      label: label,
      value: v,
      min: min,
      max: max,
      display: display,
      onChanged: (nv) => _commitEdit(_withModuleValue(module, key, nv),
          coalesceKey: '$module.$key.$scope'),
    );
  }

  void _selectFace(String? faceId) {
    if (_edit.selectedFaceId == faceId) return;
    _commitEdit(_edit.copyWith(selectedFaceId: faceId), immediate: true);
  }

  Future<void> _runAiPortraitDirector() async {
    final photo = _currentPhoto;
    if (photo == null || _aiAnalyzing) return;
    final ready = await AiHubDialog.ensureAiReady(
      context,
      widget.state,
      featureName: '人像暗房 AI 精修建议',
    );
    if (!ready || !mounted) return;
    final epoch = _sessionEpoch;
    final engineSrc = _rawDecodedPaths[photo] ?? photo;
    setState(() {
      _aiAnalyzing = true;
      _aiError = null;
      _statusText = 'AI 商业人像总监正在分析面相、光影、肤质、姿势与背景…';
    });
    try {
      // 优先从当前正方向已解码的预览/原图编码 512px PNG，彻底兼容 .NEF / 16-bit TIFF / 所有格式
      Uint8List? predecodedPng;
      final uiImg = _beforeCropImage ?? _originalImage ?? _previewImage;
      if (uiImg != null) {
        try {
          predecodedPng = await AiColorService.encodeUiImageToPng(uiImg, maxEdge: 512);
        } catch (_) {}
      }
      final advice = await PortraitAiService.analyzePortrait(
        config: widget.state.aiConfig,
        imagePath: engineSrc,
        predecodedImageBytes: predecodedPng,
        faceCount: _faces.length,
        imageWidth: uiImg?.width ?? _originalImage?.width,
        imageHeight: uiImg?.height ?? _originalImage?.height,
        userIntent: _aiIntentCtrl.text,
      );
      if (!mounted || epoch != _sessionEpoch) return;
      setState(() {
        _aiAnalyzing = false;
        _aiAdvice = advice;
        _appliedAiPlanId = null;
        _statusText = 'AI 已生成全维度诊断与 ${advice.plans.length} 套精修方案（含 1 套最佳推荐）';
      });
    } catch (e) {
      if (!mounted || epoch != _sessionEpoch) return;
      setState(() {
        _aiAnalyzing = false;
        _aiError = e.toString().replaceFirst('Bad state: ', '');
        _statusText = 'AI 建议生成失败';
      });
    }
  }

  void _applyAiPlan(PortraitAiPlan plan) {
    final advice = _aiAdvice;
    if (advice == null) return;
    final next = plan.applyTo(
      _edit,
      hasPortrait: advice.hasPortrait,
      includeShape: _aiIncludeShape,
    );
    setState(() => _appliedAiPlanId = plan.id);
    _commitEdit(next, immediate: true);
    setState(() => _statusText = '已应用 AI 方案「${plan.name}」（可随时 Ctrl+Z 撤销或微调滑块）');
  }

  @override
  Widget build(BuildContext context) {
    if (!StudioPlatform.supportsPortraitEngine) {
      return const Center(child: Text('人像暗房仅在桌面端（Windows / macOS）可用'));
    }

    return Focus(
      focusNode: _focusNode,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        final ctrl = HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isMetaPressed;
        if (ctrl && event.logicalKey == LogicalKeyboardKey.keyZ) {
          if (HardwareKeyboard.instance.isShiftPressed) {
            _redo();
          } else {
            _undo();
          }
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
        child: Column(
          children: [
            // Responsive single/wrapping header (zero clipping at 980px / 1280px / 4K)
            SizedBox(
              width: double.infinity,
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '人像暗房',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: HaloColors.ink,
                        ),
                      ),
                      GlassBadge(
                        label: _engineReady ? (_isMock ? 'MOCK' : 'REAL') : '待机',
                        color: _engineReady
                            ? (_crashed
                                ? HaloColors.danger
                                : _isMock
                                    ? HaloColors.warn
                                    : HaloColors.ok)
                            : HaloColors.inkMuted,
                        dot: true,
                      ),
                      GlassBadge(
                        label: _deviceLabel,
                        color: (_deviceLabel == 'DirectML' || _deviceLabel == 'CoreML')
                            ? HaloColors.tealBright
                            : HaloColors.inkSecondary,
                      ),
                      Tooltip(
                        message: '点击切换模型目录\n当前: $_resolvedModelsDir',
                        child: InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: _pickModelsDirectory,
                          child: GlassBadge(
                            label: '模型 $_modelsStatus',
                            color: _modelsStatus.contains('通过')
                                ? HaloColors.ok
                                : HaloColors.inkMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      GlassButton(
                        label: '导入照片',
                        icon: Icons.add_photo_alternate_outlined,
                        compact: true,
                        onPressed: _pickPhotos,
                      ),
                      GlassButton(
                        label: '复制参数',
                        icon: Icons.copy_rounded,
                        compact: true,
                        onPressed: _currentPhoto == null ? null : _copyCurrentParams,
                      ),
                      GlassButton(
                        label: '粘贴参数',
                        icon: Icons.paste_rounded,
                        compact: true,
                        onPressed: _clipboardParams == null ? null : () => _pasteParamsTo(),
                      ),
                      GlassButton(
                        label: _batchRunning ? '批量中…' : '批量导出',
                        icon: Icons.burst_mode_rounded,
                        compact: true,
                        onPressed: (_photos.isEmpty || _batchRunning) ? null : _openBatchExportDialog,
                      ),
                      if (_batchRunning)
                        GlassButton(
                          label: '取消批量',
                          compact: true,
                          danger: true,
                          onPressed: () => _batchQueue?.cancel(),
                        ),
                      GlassButton(
                        label: '重启引擎',
                        icon: Icons.restart_alt_rounded,
                        compact: true,
                        onPressed: _restartAndRecover,
                      ),
                      Tooltip(
                        message: '将当前已精修的人像以无损 16-bit TIFF 直接送回色彩管理继续调色/加胶片',
                        child: GlassButton(
                          key: const ValueKey('portrait_send_back_color_btn'),
                          label: _sendingToColor ? '回传中…' : '送回色彩管理',
                          icon: Icons.palette_outlined,
                          compact: true,
                          onPressed: (_currentPhoto == null || _sendingToColor || _exporting)
                              ? null
                              : _sendCurrentToColorGrading,
                        ),
                      ),
                      if (_exporting)
                        GlassButton(
                          label: '取消导出',
                          icon: Icons.stop_rounded,
                          danger: true,
                          compact: true,
                          onPressed: _cancelActiveExport,
                        )
                      else
                        GlassButton(
                          label: '导出成片',
                          icon: Icons.file_download_outlined,
                          primary: true,
                          compact: true,
                          onPressed: _currentPhoto == null ? null : _exportCurrent,
                        ),
                    ],
                  ),
                ],
              ),
            ),
            if (_degradedBanner != null) ...[
              const SizedBox(height: 6),
              _buildBanner(
                icon: Icons.warning_amber_rounded,
                color: HaloColors.warn,
                text: _degradedBanner!,
                onClose: () => setState(() => _degradedBanner = null),
              ),
            ],
            if (_exportError != null) ...[
              const SizedBox(height: 6),
              _buildBanner(
                icon: Icons.error_outline_rounded,
                color: HaloColors.danger,
                text: '导出失败 · $_exportError',
                onClose: () => setState(() => _exportError = null),
              ),
            ],
            if (_crashed) ...[
              const SizedBox(height: 6),
              _buildBanner(
                icon: Icons.error_outline_rounded,
                color: HaloColors.danger,
                text: '引擎意外退出。本地 `.portrait.json` 已保留，点击「重启引擎」恢复。',
                actionLabel: '立即重启',
                onAction: _restartAndRecover,
              ),
            ],
            const SizedBox(height: 8),
            Expanded(
              child: Row(
                children: [
                  if (!_filmstripCollapsed) ...[
                    SizedBox(width: 176, child: _buildFilmstrip()),
                    const SizedBox(width: 10),
                  ],
                  Expanded(child: _buildCanvasPanel()),
                  const SizedBox(width: 10),
                  SizedBox(width: 356, child: _buildControlsPanel()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBanner({
    required IconData icon,
    required Color color,
    required String text,
    String? actionLabel,
    VoidCallback? onAction,
    VoidCallback? onClose,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        color: color.withValues(alpha: 0.12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text,
                style: TextStyle(fontSize: 12, color: HaloColors.ink)),
          ),
          if (actionLabel != null && onAction != null)
            GlassButton(label: actionLabel, compact: true, onPressed: onAction),
          if (onClose != null)
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.close_rounded,
                  size: 15, color: HaloColors.inkMuted),
              onPressed: onClose,
            ),
        ],
      ),
    );
  }

  Widget _buildFilmstrip() {
    return LiquidGlassPanel(
      padding: const EdgeInsets.all(10),
      interactive: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('胶片条',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: HaloColors.ink)),
              const Spacer(),
              Text('${_photos.length}',
                  style: TextStyle(
                      fontSize: 11,
                      fontFamily: 'JetBrainsMono',
                      color: HaloColors.inkMuted)),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: _photos.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.photo_library_outlined,
                            size: 26, color: HaloColors.inkMuted),
                        const SizedBox(height: 8),
                        Text('暂无照片',
                            style: TextStyle(
                                fontSize: 12, color: HaloColors.inkMuted)),
                        const SizedBox(height: 8),
                        GlassButton(
                            label: '选择照片',
                            compact: true,
                            onPressed: _pickPhotos),
                      ],
                    ),
                  )
                : ListView.separated(
                    itemCount: _photos.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (_, idx) {
                      final p = _photos[idx];
                      final selected = idx == _selectedIdx;
                      return SpringPress(
                        pressedScale: 0.98,
                        onTap: () => _selectPhoto(idx),
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            color: selected
                                ? HaloColors.tealSoftBg
                                : HaloColors.surfaceSunken,
                            border: Border.all(
                                color: selected
                                    ? HaloColors.teal.withValues(alpha: 0.55)
                                    : HaloColors.hairline),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 38,
                                height: 38,
                                decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(5),
                                    color: HaloColors.wellDark),
                                clipBehavior: Clip.antiAlias,
                                child: File(p).existsSync() &&
                                        !p.toLowerCase().endsWith('.nef')
                                    ? Image.file(File(p),
                                        fit: BoxFit.cover,
                                        cacheWidth: 120,
                                        errorBuilder: (_, __, ___) => Icon(
                                            Icons.image_outlined,
                                            size: 16,
                                            color: HaloColors.inkMuted))
                                    : Icon(Icons.raw_on_rounded,
                                        size: 16, color: HaloColors.inkMuted),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(_fileName(p),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 11,
                                            color: selected
                                                ? HaloColors.ink
                                                : HaloColors.inkSecondary)),
                                    if (p.contains('halolab_color_handoff') ||
                                        p.contains('_graded_'))
                                      Padding(
                                        padding: const EdgeInsets.only(top: 2),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 4.5, vertical: 1),
                                          decoration: BoxDecoration(
                                            borderRadius:
                                                BorderRadius.circular(4),
                                            color: HaloColors.tealSoftBg,
                                            border: Border.all(
                                                color: HaloColors.teal
                                                    .withValues(alpha: 0.45),
                                                width: 0.7),
                                          ),
                                          child: Text(
                                            '已调色交接',
                                            style: TextStyle(
                                              fontSize: 8.8,
                                              fontWeight: FontWeight.w600,
                                              color: HaloColors.tealBright,
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                               SizedBox(
                                 width: 26,
                                 height: 26,
                                 child: Checkbox(
                                   key: ValueKey('batch_check_$idx'),
                                   value: _checkedPhotos.contains(p),
                                   onChanged: (v) => setState(() {
                                     if (v == true) {
                                       _checkedPhotos.add(p);
                                     } else {
                                       _checkedPhotos.remove(p);
                                     }
                                   }),
                                 ),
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
    final showingBefore = _effectiveBefore;
    final activeImg = showingBefore
        ? (_beforeCropImage ?? _originalImage ?? _previewImage)
        : _previewImage;
    return LiquidGlassPanel(
      padding: const EdgeInsets.all(12),
      interactive: false,
      child: Column(
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Tooltip(
                message: _filmstripCollapsed ? '展开胶片条' : '收起胶片条扩大画布',
                child: GlassCapsule(
                  label: _filmstripCollapsed ? '展开列表' : '收起列表',
                  icon: _filmstripCollapsed
                      ? Icons.view_sidebar_outlined
                      : Icons.view_sidebar_rounded,
                  selected: false,
                  onTap: () => setState(
                      () => _filmstripCollapsed = !_filmstripCollapsed),
                ),
              ),
              GlassCapsule(
                label: '精修效果',
                selected: _viewMode == 'effect',
                onTap: () {
                  setState(() => _viewMode = 'effect');
                  _requestPreview(immediate: true);
                },
              ),
              GlassCapsule(
                key: const ValueKey('portrait_compare_split'),
                label: '拉线对比',
                icon: Icons.compare_rounded,
                selected: _viewMode == 'split',
                onTap: () {
                  setState(() => _viewMode = 'split');
                  unawaited(_updateBeforeCrop());
                },
              ),
              GlassCapsule(
                key: const ValueKey('portrait_compare_side'),
                label: '左右分屏',
                icon: Icons.view_column_rounded,
                selected: _viewMode == 'side_by_side',
                onTap: () {
                  setState(() => _viewMode = 'side_by_side');
                  unawaited(_updateBeforeCrop());
                },
              ),
              GlassCapsule(
                label: '原图',
                selected: _viewMode == 'original',
                onTap: () {
                  setState(() => _viewMode = 'original');
                  unawaited(_updateBeforeCrop());
                },
              ),
              GlassCapsule(
                label: '掩码叠加',
                selected: _viewMode == 'mask',
                onTap: () {
                  setState(() => _viewMode = 'mask');
                  _requestPreview(immediate: true);
                },
              ),
              GestureDetector(
                onTapDown: (_) => setState(() => _holdBefore = true),
                onTapUp: (_) => setState(() => _holdBefore = false),
                onTapCancel: () => setState(() => _holdBefore = false),
                child: GlassCapsule(
                  label: '按住 Before',
                  selected: _holdBefore,
                  onTap: () {},
                ),
              ),
              GlassCapsule(
                label: '适应窗口',
                selected: !_zoom100,
                onTap: () {
                  if (!_zoom100) return;
                  setState(() => _zoom100 = false);
                  _requestPreview(immediate: true);
                },
              ),
              GlassCapsule(
                label: '100% / 1:1',
                selected: _zoom100,
                onTap: () {
                  if (_zoom100) return;
                  setState(() => _zoom100 = true);
                  _requestPreview(immediate: true);
                },
              ),
              Tooltip(
                message: '逆时针旋转 90°（同步预览、检测与导出）',
                child: GlassButton(
                  key: const ValueKey('portrait_rotate_ccw'),
                  label: '左旋',
                  icon: Icons.rotate_left_rounded,
                  compact: true,
                  onPressed:
                      _currentPhoto == null ? null : () => _rotateCanvas(-1),
                ),
              ),
              Tooltip(
                message: '顺时针旋转 90°（同步预览、检测与导出）',
                child: GlassButton(
                  key: const ValueKey('portrait_rotate_cw'),
                  label: '右旋',
                  icon: Icons.rotate_right_rounded,
                  compact: true,
                  onPressed:
                      _currentPhoto == null ? null : () => _rotateCanvas(1),
                ),
              ),
              Tooltip(
                message: '水平镜像翻转预览',
                child: GlassCapsule(
                  label: '镜像',
                  icon: Icons.flip_rounded,
                  selected: _edit.flipHorizontal,
                  onTap: () => _commitEdit(
                    _edit.copyWith(flipHorizontal: !_edit.flipHorizontal),
                    immediate: true,
                  ),
                ),
              ),
              GlassButton(
                  label: '撤销',
                  icon: Icons.undo_rounded,
                  compact: true,
                  onPressed: _history.canUndo ? _undo : null),
              GlassButton(
                  label: '重做',
                  icon: Icons.redo_rounded,
                  compact: true,
                  onPressed: _history.canRedo ? _redo : null),
              Tooltip(
                message: '一键还原至未精修原图（保留旋转/翻转，按 Ctrl+Z 可撤销）',
                child: GlassButton(
                  key: const ValueKey('portrait_restore_original_btn'),
                  label: '还原原图',
                  icon: Icons.history_rounded,
                  compact: true,
                  onPressed: _currentPhoto == null
                      ? null
                      : () => _restorePortraitToOriginal(keepOrientation: true),
                ),
              ),
              PopupMenuButton<String>(
                key: const ValueKey('portrait_restore_menu_btn'),
                tooltip: '更多还原选项',
                padding: EdgeInsets.zero,
                onSelected: (v) {
                  if (v == 'all') {
                    _restorePortraitToOriginal(keepOrientation: false);
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'all',
                    enabled: _currentPhoto != null,
                    child: const Text('彻底还原（含旋转与翻转）'),
                  ),
                ],
                child: Icon(
                  Icons.arrow_drop_down_rounded,
                  size: 18,
                  color: _currentPhoto == null
                      ? HaloColors.inkMuted.withValues(alpha: 0.45)
                      : HaloColors.inkSecondary,
                ),
              ),
              if (_rendering)
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                      strokeWidth: 1.8, color: HaloColors.tealBright),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                color: HaloColors.wellDark,
                border: Border.all(color: HaloColors.hairline),
              ),
              alignment: Alignment.center,
              child: activeImg == null
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.face_retouching_natural_outlined,
                            size: 40, color: HaloColors.inkMuted),
                        const SizedBox(height: 10),
                        Text(
                          _currentPhoto == null
                              ? '导入或从暗房筛图发送人像照片开始精修'
                              : '等待引擎返回 RGBA8 预览帧…',
                          style: TextStyle(
                              fontSize: 12.5, color: HaloColors.inkMuted),
                        ),
                      ],
                    )
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        final beforeImg = _beforeCropImage ?? _originalImage ?? activeImg;
                        final afterImg = _previewImage ?? activeImg;
                        final activeBrush = _repairBrushMode || _relightDragMode || _liquifyBrushMode;
                        if (!_holdBefore && !activeBrush && _viewMode == 'side_by_side') {
                          return Row(
                            children: [
                              Expanded(
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    RawImage(
                                      image: beforeImg,
                                      fit: BoxFit.contain,
                                      filterQuality: FilterQuality.medium,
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
                                    RawImage(
                                      image: afterImg,
                                      fit: BoxFit.contain,
                                      filterQuality: FilterQuality.medium,
                                    ),
                                    Positioned(
                                      right: 10,
                                      bottom: 10,
                                      child: GlassBadge(label: '精修后 After', color: HaloColors.tealBright),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          );
                        }
                        if (!_holdBefore && !activeBrush && _viewMode == 'split') {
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
                                  RawImage(
                                    image: afterImg,
                                    fit: BoxFit.contain,
                                    filterQuality: FilterQuality.medium,
                                  ),
                                  ClipRect(
                                    clipper: _PortraitSplitClipper(_splitPos),
                                    child: RawImage(
                                      image: beforeImg,
                                      fit: BoxFit.contain,
                                      filterQuality: FilterQuality.medium,
                                    ),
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
                                    child: GlassBadge(label: '精修后 After', color: HaloColors.tealBright),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }
                        final painter = _FaceBoxesPainter(
                          faces: _faces,
                          imageAspect: activeImg.width / activeImg.height,
                          region: _activeRegion,
                          selectedFaceId: _edit.selectedFaceId,
                          onFaceTap: _selectFace,
                        );
                        return GestureDetector(
                          onPanStart: _repairBrushMode
                              ? (d) => _beginRepairStroke(
                                  d.localPosition,
                                  Size(constraints.maxWidth, constraints.maxHeight),
                                  activeImg.width / activeImg.height,
                                )
                              : (_liquifyBrushMode
                                  ? (d) => _beginLiquifyDrag(
                                      d.localPosition,
                                      Size(constraints.maxWidth, constraints.maxHeight),
                                      activeImg.width / activeImg.height,
                                    )
                                  : null),
                          onPanUpdate: _repairBrushMode
                              ? (d) => _extendRepairStroke(
                                  d.localPosition,
                                  Size(constraints.maxWidth, constraints.maxHeight),
                                  activeImg.width / activeImg.height,
                                )
                              : (_liquifyBrushMode
                                  ? (d) => setState(() => _liquifyDragCur = d.localPosition)
                                  : (_relightDragMode
                                      ? (d) => _dragRelightCenter(
                                          d, Size(constraints.maxWidth, constraints.maxHeight),
                                          activeImg.width / activeImg.height,
                                        )
                                      : null)),
                          onPanEnd: _repairBrushMode
                              ? (_) => _endRepairStroke()
                              : (_liquifyBrushMode
                                  ? (_) => _endLiquifyDrag(
                                      Size(constraints.maxWidth, constraints.maxHeight),
                                      activeImg.width / activeImg.height,
                                    )
                                  : null),
                          onPanCancel: _repairBrushMode
                              ? _endRepairStroke
                              : (_liquifyBrushMode ? _cancelLiquifyDrag : null),
                          onTapUp: (d) {
                            final hit = painter.faceAt(
                                d.localPosition,
                                Size(constraints.maxWidth,
                                    constraints.maxHeight));
                            if (hit != null) _selectFace(hit);
                          },
                          onHorizontalDragUpdate: activeBrush
                              ? null
                              : (d) {
                                  if (d.localPosition.dx <
                                      constraints.maxWidth * 0.35) {
                                    if (!_holdBefore)
                                      setState(() => _holdBefore = true);
                                  } else if (_holdBefore) {
                                    setState(() => _holdBefore = false);
                                  }
                                },
                          onHorizontalDragEnd: activeBrush
                              ? null
                              : (_) => setState(() => _holdBefore = false),
                          onHorizontalDragCancel: activeBrush
                              ? null
                              : () => setState(() => _holdBefore = false),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              RawImage(
                                image: activeImg,
                                fit: BoxFit.contain,
                                filterQuality: FilterQuality.medium,
                              ),
                              Positioned.fill(
                                child: CustomPaint(painter: painter),
                              ),
                              if (_liquifyBrushMode && _liquifyDragStart != null && _liquifyDragCur != null)
                                Positioned.fill(
                                  child: CustomPaint(
                                    painter: _LiquifyDragOverlayPainter(
                                      start: _liquifyDragStart!,
                                      end: _liquifyDragCur!,
                                      radiusPx: _liquifyRadius * math.min(constraints.maxWidth, constraints.maxHeight),
                                    ),
                                  ),
                                ),
                              if (_repairDraft.isNotEmpty || _activeStrokePts.isNotEmpty)
                                Positioned.fill(
                                  child: CustomPaint(
                                    painter: _RepairDraftPainter(
                                      strokes: [
                                        ..._repairDraft,
                                        if (_activeStrokePts.isNotEmpty)
                                          PortraitMaskStroke(points: List<PortraitStrokePoint>.from(_activeStrokePts), radius: _repairBrushRadius),
                                      ],
                                      region: _activeRegion,
                                      imageAspect: activeImg.width / activeImg.height,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ),
          if (_jobProgress != null) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(value: _jobProgress!.clamp(0.0, 1.0)),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  '$_statusText · modelsDir: $_resolvedModelsDir',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 11,
                      fontFamily: 'JetBrainsMono',
                      color: HaloColors.inkSecondary),
                ),
              ),
              if (_previewW > 0 && _previewH > 0)
                Text('$_previewW×$_previewH RGBA8',
                    style: TextStyle(
                        fontSize: 11,
                        fontFamily: 'JetBrainsMono',
                        color: HaloColors.inkMuted)),
              if (_lastExportPath != null) ...[
                const SizedBox(width: 10),
                Text('已存 ${_fileName(_lastExportPath!)}',
                    style: TextStyle(fontSize: 11, color: HaloColors.ok)),
              ],
            ],
          ),
        ],
      ),
    );
  }

  bool _isControlTabModified(String tabId) {
    switch (tabId) {
      case 'ai':
        return _appliedAiPlanId != null;
      case 'tone':
        return _edit.tone.exposureEv != 0 ||
            _edit.tone.contrast != 0 ||
            _edit.tone.highlights != 0 ||
            _edit.tone.shadows != 0 ||
            _edit.tone.warmth != 0 ||
            (_edit.tone.saturation - 1.0).abs() > 0.005 ||
            _edit.dodgeBurn.amount != 0 ||
            _edit.dodgeBurn.dodge != 0 ||
            _edit.dodgeBurn.burn != 0 ||
            _edit.relight.exposureEv != 0 ||
            _edit.relight.warmth != 0;
      case 'skin':
        return _edit.skin.smooth > 0 ||
            _edit.skin.faceSmooth > 0 ||
            _edit.skin.neckSmooth > 0 ||
            _edit.skin.bodySmooth > 0 ||
            _edit.skin.blemish > 0 ||
            _edit.skin.oilControl > 0 ||
            _edit.skin.evenTone > 0;
      case 'face':
        return _edit.eyes.amount > 0 ||
            _edit.eyes.darkCircle > 0 ||
            _edit.eyes.eyeBag > 0 ||
            _edit.eyes.eyeWhite > 0 ||
            _edit.eyes.redness > 0 ||
            _edit.mouth.amount > 0 ||
            _edit.mouth.teethWhiten > 0 ||
            _edit.mouth.lipColor != 0;
      case 'shape':
        return _edit.shape.slimFace != 0 ||
            _edit.shape.jawline != 0 ||
            _edit.shape.headSize != 0 ||
            _edit.shape.faceSymmetry > 0 ||
            _edit.shape.eyeEnlarge != 0 ||
            _edit.shape.eyeHeight != 0 ||
            _edit.shape.eyeTilt != 0 ||
            _edit.shape.noseSlim != 0 ||
            _edit.shape.noseBridge != 0 ||
            _edit.shape.noseLength != 0 ||
            _edit.shape.mouthSmile != 0 ||
            _edit.shape.mouthWidth != 0 ||
            _edit.shape.mouthThickness != 0 ||
            _edit.shape.waistSlim != 0 ||
            _edit.shape.shoulderSlim != 0 ||
            _edit.shape.legLength > 0 ||
            _edit.liquifyStrokes.isNotEmpty;
      case 'style':
        return _edit.hair.exposure != 0 ||
            _edit.hair.highlight != 0 ||
            _edit.hair.smooth > 0 ||
            _edit.clothes.smooth > 0 ||
            _edit.clothes.brightness != 0 ||
            _edit.backdrop.amount > 0 ||
            _edit.backdrop.brightness != 0 ||
            _edit.backdrop.uniformity > 0 ||
            _edit.backdrop.spotSuppress > 0;
      case 'repair':
        return _edit.repairLayers.isNotEmpty || _repairDraft.isNotEmpty;
      default:
        return false;
    }
  }

  Widget _buildControlsPanel() {
    final selectedFace = _edit.selectedFaceId;
    const tabs = [
      (id: 'ai', label: 'AI', icon: Icons.auto_awesome_rounded, tip: 'AI 商业人像总监（4 套专属方案）'),
      (id: 'tone', label: '光影', icon: Icons.wb_sunny_outlined, tip: '色调 Tone · 中性灰光影 · 径向补光'),
      (id: 'skin', label: '皮肤', icon: Icons.spa_outlined, tip: '质感磨皮 · 祛痘去油 · 分区磨皮'),
      (id: 'face', label: '眼唇', icon: Icons.visibility_outlined, tip: '黑眼圈眼袋 · 眼白明眸 · 唇齿美妆'),
      (id: 'shape', label: '液化', icon: Icons.face_retouching_natural, tip: '五官自然微调与脸型液化'),
      (id: 'style', label: '发衣', icon: Icons.checkroom_outlined, tip: '主体抠图 · 头发 · 服装 · 背景'),
      (id: 'repair', label: '修复', icon: Icons.healing_rounded, tip: '局部消除 Remove / 克隆修补 Patch'),
      (id: 'preset', label: '预设', icon: Icons.style_outlined, tip: '预设库 · 批量同步 · 引擎诊断'),
    ];
    final activeMeta = tabs.firstWhere((t) => t.id == _activeControlTab, orElse: () => tabs.first);

    return Row(
      children: [
        // 左侧：精简当前分类参数区（零超长瀑布流）
        Expanded(
          child: LiquidGlassPanel(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
            interactive: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 固定顶栏：当前分类名 + 对象选择（全局/单脸）+ 全局不透明度
                Row(
                  children: [
                    Icon(activeMeta.icon, size: 15, color: HaloColors.tealBright),
                    const SizedBox(width: 6),
                    Text(
                      activeMeta.label,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: HaloColors.ink,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      'rev ${_edit.revision}',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontFamily: 'JetBrainsMono',
                        color: HaloColors.inkMuted,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    GlassCapsule(
                      label: '全局',
                      selected: selectedFace == null,
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      onTap: () => _selectFace(null),
                    ),
                    for (var i = 0; i < _faces.length; i++)
                      GlassCapsule(
                        label: '脸 ${_faces[i].faceId}',
                        selected: selectedFace == _faces[i].faceId,
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        onTap: () => _selectFace(_faces[i].faceId),
                      ),
                  ],
                ),
                if (selectedFace != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      '当前调参写入 faceParams[$selectedFace]',
                      style: TextStyle(fontSize: 10.5, color: HaloColors.tealBright),
                    ),
                  ),
                const SizedBox(height: 4),
                _buildSliderRow(
                  label: '全局强度',
                  value: _edit.opacity,
                  min: 0.0,
                  max: 1.0,
                  display: '${(_edit.opacity * 100).round()}%',
                  onChanged: (v) =>
                      _commitEdit(_edit.copyWith(opacity: v), coalesceKey: 'opacity'),
                ),
                Divider(height: 12, color: HaloColors.hairline),
                // 下方仅渲染当前选中的 1 个分类
                Expanded(
                  child: ListView(
                    key: const ValueKey('portrait_controls_list'),
                    children: _buildActiveControlTabChildren(),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 6),
        // 最右侧：Evoto / 像素蛋糕风格竖排图标分类栏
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
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Tooltip(
                    message: tab.tip,
                    preferBelow: false,
                    child: InkWell(
                      key: ValueKey('portrait_tab_${tab.id}'),
                      borderRadius: BorderRadius.circular(9),
                      onTap: () => setState(() => _activeControlTab = tab.id),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(9),
                          color: _activeControlTab == tab.id
                              ? HaloColors.tealSoftBg
                              : Colors.transparent,
                          border: Border.all(
                            color: _activeControlTab == tab.id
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
                                  color: _activeControlTab == tab.id
                                      ? HaloColors.tealBright
                                      : HaloColors.inkSecondary,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  tab.label,
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: _activeControlTab == tab.id
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: _activeControlTab == tab.id
                                        ? HaloColors.tealBright
                                        : HaloColors.inkMuted,
                                  ),
                                ),
                              ],
                            ),
                            if (_isControlTabModified(tab.id))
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

  List<Widget> _buildActiveControlTabChildren() {
    switch (_activeControlTab) {
      case 'ai':
        return [
          _buildAiDirectorCard(),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: HaloColors.surfaceSunken,
              border: Border.all(color: HaloColors.hairline),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('快速直达微调',
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: HaloColors.ink)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final (id, lbl) in const [
                      ('tone', '光影调色'),
                      ('skin', '皮肤磨皮'),
                      ('face', '眼唇精修'),
                      ('shape', '五官液化'),
                      ('repair', '消除修补'),
                      ('preset', '预设批导'),
                    ])
                      GlassCapsule(
                        label: lbl,
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                        onTap: () => setState(() => _activeControlTab = id),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ];
      case 'tone':
        return [
          _buildModuleSection(
            moduleId: PortraitModuleIds.tone,
            title: '色调 (Tone · 全局)',
            onReset: () => _resetModule('tone'),
            children: [
              _buildSliderRow(
                label: '曝光 EV',
                value: _toneValue('exposureEv', 0.0),
                min: -2.0,
                max: 2.0,
                display:
                    '${_toneValue('exposureEv', 0.0) >= 0 ? '+' : ''}${_toneValue('exposureEv', 0.0).toStringAsFixed(2)}',
                onChanged: (v) => _commitEdit(
                    _withModuleValue('tone', 'exposureEv', v),
                    coalesceKey: 'tone.exposureEv.global'),
              ),
              _buildSliderRow(
                label: '对比度',
                value: _toneValue('contrast', 0.0),
                min: -1.0,
                max: 1.0,
                display: _toneValue('contrast', 0.0).toStringAsFixed(2),
                onChanged: (v) => _commitEdit(
                    _withModuleValue('tone', 'contrast', v),
                    coalesceKey: 'tone.contrast.global'),
              ),
              _buildSliderRow(
                label: '高光',
                value: _toneValue('highlights', 0.0),
                min: -1.0,
                max: 1.0,
                display: _toneValue('highlights', 0.0).toStringAsFixed(2),
                onChanged: (v) => _commitEdit(
                    _withModuleValue('tone', 'highlights', v),
                    coalesceKey: 'tone.highlights.global'),
              ),
              _buildSliderRow(
                label: '阴影',
                value: _toneValue('shadows', 0.0),
                min: -1.0,
                max: 1.0,
                display: _toneValue('shadows', 0.0).toStringAsFixed(2),
                onChanged: (v) => _commitEdit(
                    _withModuleValue('tone', 'shadows', v),
                    coalesceKey: 'tone.shadows.global'),
              ),
              _buildSliderRow(
                label: '色温偏移',
                value: _toneValue('warmth', 0.0),
                min: -1.0,
                max: 1.0,
                display: _toneValue('warmth', 0.0).toStringAsFixed(2),
                onChanged: (v) => _commitEdit(
                    _withModuleValue('tone', 'warmth', v),
                    coalesceKey: 'tone.warmth.global'),
              ),
              _buildSliderRow(
                label: '饱和度',
                value: _toneValue('saturation', 1.0),
                min: 0.0,
                max: 2.0,
                display: _toneValue('saturation', 1.0).toStringAsFixed(2),
                onChanged: (v) => _commitEdit(
                    _withModuleValue('tone', 'saturation', v),
                    coalesceKey: 'tone.saturation.global'),
              ),
            ],
          ),
          _buildModuleSection(
            moduleId: PortraitModuleIds.dodgeBurn,
            title: '中性灰光影 (Dodge & Burn · 全局)',
            onReset: () => _resetModule('dodgeBurn'),
            children: [
              _groupSlider('dodgeBurn', '立体光影', 'amount', 0.0),
              _groupSlider('dodgeBurn', '局部提亮 Dodge', 'dodge', 0.0),
              _groupSlider('dodgeBurn', '局部压暗 Burn', 'burn', 0.0),
            ],
          ),
          _buildModuleSection(
            moduleId: PortraitModuleIds.relight,
            title: '径向补光 (Relight)',
            onReset: () => _resetModule('relight'),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text('画布拖拽光心',
                        style: TextStyle(fontSize: 11.5, color: HaloColors.inkSecondary)),
                  ),
                  Switch.adaptive(
                    value: _relightDragMode,
                    onChanged: (v) => setState(() {
                      _relightDragMode = v;
                      if (v) _repairBrushMode = false;
                    }),
                  ),
                ],
              ),
              _groupSlider('relight', '补光曝光 EV', 'exposureEv', 0.0, min: -2.0, max: 2.0, decimals: 2),
              _groupSlider('relight', '冷暖色温', 'warmth', 0.0, min: -1.0, max: 1.0, decimals: 2),
              _groupSlider('relight', '中心偏移 X', 'offsetX', 0.0, min: -1.0, max: 1.0, decimals: 2),
              _groupSlider('relight', '中心偏移 Y', 'offsetY', 0.0, min: -1.0, max: 1.0, decimals: 2),
              _groupSlider('relight', '补光半径', 'radius', 1.0, min: 0.3, max: 2.2, decimals: 2),
              _groupSlider('relight', '羽化程度', 'feather', 0.7, min: 0.05, max: 1.0, decimals: 2),
            ],
          ),
        ];
      case 'skin':
        return [
          _buildModuleSection(
            moduleId: PortraitModuleIds.skin,
            title: '皮肤 (Skin)',
            onReset: () => _resetModule('skin'),
            children: [
              _groupSlider('skin', '质感磨皮', 'smooth', 0.0),
              _groupSlider('skin', '毛孔纹理保留', 'texturePreserve', 0.65),
              _groupSlider('skin', '祛痘/斑点', 'blemish', 0.0),
              _groupSlider('skin', '油光抑制', 'oilControl', 0.0),
              _groupSlider('skin', '肤色均匀', 'evenTone', 0.0),
              const Divider(height: 10),
              Text('Face / Neck / Body 分区磨皮',
                  style: TextStyle(fontSize: 11, color: HaloColors.inkMuted)),
              _groupSlider('skin', '面部磨皮 (Face)', 'faceSmooth', 0.0),
              _groupSlider('skin', '颈部磨皮 (Neck)', 'neckSmooth', 0.0),
              _groupSlider('skin', '身体磨皮 (Body)', 'bodySmooth', 0.0),
              Row(
                children: [
                  Expanded(
                      child: Text('保护痣',
                          style: TextStyle(
                              fontSize: 11.5, color: HaloColors.inkSecondary))),
                  Switch(
                    value: _edit.skin.protectMoles,
                    onChanged: (v) => _commitEdit(_edit.copyWith(
                        skin: _edit.skin.copyWith(protectMoles: v))),
                  ),
                ],
              ),
              _groupSlider('skin', '痣保护阈值', 'moleThreshold', 12.0,
                  min: 2.0, max: 40.0, decimals: 1),
            ],
          ),
        ];
      case 'face':
        return [
          _buildModuleSection(
            moduleId: PortraitModuleIds.eyes,
            title: '眼部 (Eyes)',
            onReset: () => _resetModule('eyes'),
            children: [
              _groupSlider('eyes', '明眸增强', 'amount', 0.0),
              _groupSlider('eyes', '黑眼圈', 'darkCircle', 0.0),
              _groupSlider('eyes', '眼袋', 'eyeBag', 0.0),
              _groupSlider('eyes', '眼白提亮', 'eyeWhite', 0.0),
              _groupSlider('eyes', '去红血丝', 'redness', 0.0),
            ],
          ),
          _buildModuleSection(
            moduleId: PortraitModuleIds.mouth,
            title: '唇齿 (Mouth)',
            onReset: () => _resetModule('mouth'),
            children: [
              _groupSlider('mouth', '气色润泽', 'amount', 0.0),
              _groupSlider('mouth', '牙齿美白', 'teethWhiten', 0.0),
              _groupSlider('mouth', '唇色浓淡', 'lipColor', 0.0,
                  min: -1.0, max: 1.0, decimals: 2),
              _groupSlider('mouth', '唇色色相偏移', 'lipHue', 0.0,
                  min: -1.0, max: 1.0, decimals: 2),
              _groupSlider('mouth', '唇色饱和度', 'lipSaturation', 0.0,
                  min: -1.0, max: 1.0, decimals: 2),
            ],
          ),
        ];
      case 'shape':
        return [
          // 1. 手动画布推拉液化画笔（想推哪就推哪，预览与导出全分辨率一致）
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: _liquifyBrushMode ? HaloColors.tealSoftBg : HaloColors.surfaceSunken,
              border: Border.all(
                color: _liquifyBrushMode
                    ? HaloColors.teal.withValues(alpha: 0.55)
                    : HaloColors.hairline,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.touch_app_rounded, size: 14, color: HaloColors.tealBright),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text('手动推拉液化画笔',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: HaloColors.ink)),
                    ),
                    Text('${_edit.liquifyStrokes.length} 笔',
                        style: TextStyle(fontSize: 10.5, fontFamily: 'JetBrainsMono', color: HaloColors.inkMuted)),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  _liquifyBrushMode
                      ? '已开启：直接在左侧画布按住拖推任意局部（脸颊/腰身/肩颈/手臂），松手即生效。'
                      : '像美图秀秀一样自由推拉塑形，支持 Ctrl+Z 逐步撤销。',
                  style: TextStyle(fontSize: 10.5, color: HaloColors.inkSecondary),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    GlassButton(
                      key: const ValueKey('liquify_brush_toggle'),
                      label: _liquifyBrushMode ? '结束推拉' : '开启画布推拉',
                      icon: _liquifyBrushMode ? Icons.check_rounded : Icons.brush_rounded,
                      primary: _liquifyBrushMode,
                      compact: true,
                      onPressed: () => setState(() {
                        _liquifyBrushMode = !_liquifyBrushMode;
                        if (_liquifyBrushMode) {
                          _repairBrushMode = false;
                          _relightDragMode = false;
                          if (_viewMode != 'effect') _viewMode = 'effect';
                        } else {
                          _cancelLiquifyDrag();
                        }
                      }),
                    ),
                    GlassButton(
                      label: '撤销一笔',
                      compact: true,
                      onPressed: _edit.liquifyStrokes.isEmpty
                          ? null
                          : () {
                              final next = List<PortraitLiquifyStroke>.from(_edit.liquifyStrokes)..removeLast();
                              _commitEdit(_edit.copyWith(liquifyStrokes: next), immediate: true);
                            },
                    ),
                    GlassButton(
                      label: '清空推拉',
                      compact: true,
                      onPressed: _edit.liquifyStrokes.isEmpty
                          ? null
                          : () => _commitEdit(_edit.copyWith(liquifyStrokes: const []), immediate: true),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                _buildSliderRow(
                  label: '推拉笔刷半径',
                  value: _liquifyRadius,
                  min: 0.02,
                  max: 0.22,
                  display: '${(_liquifyRadius * 100).round()}%',
                  onChanged: (v) => setState(() => _liquifyRadius = v),
                ),
                _buildSliderRow(
                  label: '推拉力度',
                  value: _liquifyStrength,
                  min: 0.15,
                  max: 0.90,
                  display: '${(_liquifyStrength * 100).round()}%',
                  onChanged: (v) => setState(() => _liquifyStrength = v),
                ),
              ],
            ),
          ),
          // 2. 面部精修（头部旋转对齐 + 防折叠自然算法 + 左右对称矫正 + 小头 + 下颌线）
          _buildModuleSection(
            moduleId: PortraitModuleIds.shape,
            title: '五官变形 (Shape · 液化)',
            onReset: () => _resetModule('shape'),
            children: [
              _groupSlider('shape', '面部左右对称矫正', 'faceSymmetry', 0.0, min: 0, max: 100, decimals: 0),
              _groupSlider('shape', '瘦脸 slimFace', 'slimFace', 0.0, min: -100, max: 100, decimals: 0),
              _groupSlider('shape', '下颌角紧致 jawline', 'jawline', 0.0, min: -100, max: 100, decimals: 0),
              _groupSlider('shape', '小头 headSize', 'headSize', 0.0, min: -100, max: 100, decimals: 0),
              const Divider(height: 10),
              _groupSlider('shape', '大眼 eyeEnlarge', 'eyeEnlarge', 0.0, min: -100, max: 100, decimals: 0),
              _groupSlider('shape', '眼睛开合 eyeHeight', 'eyeHeight', 0.0, min: -100, max: 100, decimals: 0),
              _groupSlider('shape', '外眼角微提 eyeTilt', 'eyeTilt', 0.0, min: -100, max: 100, decimals: 0),
              _groupSlider('shape', '鼻翼收窄 noseSlim', 'noseSlim', 0.0, min: -100, max: 100, decimals: 0),
              _groupSlider('shape', '鼻梁收挺 noseBridge', 'noseBridge', 0.0, min: -100, max: 100, decimals: 0),
              _groupSlider('shape', '缩鼻长 noseLength', 'noseLength', 0.0, min: -100, max: 100, decimals: 0),
              _groupSlider('shape', '嘴角微笑 mouthSmile', 'mouthSmile', 0.0, min: -100, max: 100, decimals: 0),
              _groupSlider('shape', '樱桃小口 mouthWidth', 'mouthWidth', 0.0, min: -100, max: 100, decimals: 0),
              _groupSlider('shape', '嘴唇厚薄 mouthThickness', 'mouthThickness', 0.0, min: -100, max: 100, decimals: 0),
              const Divider(height: 12),
              Text('智能美体瘦身（主体保护防背景变形）',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: HaloColors.tealBright)),
              const SizedBox(height: 4),
              _groupSlider('shape', '瘦腰收腹 waistSlim', 'waistSlim', 0.0, min: -100, max: 100, decimals: 0),
              _groupSlider('shape', '瘦肩/直角肩 shoulderSlim', 'shoulderSlim', 0.0, min: -100, max: 100, decimals: 0),
              _groupSlider('shape', '长腿增高 legLength', 'legLength', 0.0, min: 0, max: 100, decimals: 0),
            ],
          ),
        ];
      case 'style':
        return [
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: HaloColors.surfaceSunken,
              border: Border.all(color: HaloColors.hairline),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('主体抠图模式',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: HaloColors.ink)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    ChoiceChip(
                      key: const ValueKey('matting_selfie_only'),
                      label: const Text('轻量快速 Selfie'),
                      selected: _edit.subjectMatting == 'selfie_only',
                      onSelected: (_) => _commitEdit(
                          _edit.copyWith(subjectMatting: 'selfie_only'),
                          immediate: true),
                    ),
                    ChoiceChip(
                      key: const ValueKey('matting_birefnet'),
                      label: Text(_hasBiRefNet || _isMock
                          ? '高质量 BiRefNet'
                          : 'BiRefNet (未装可选包)'),
                      selected: _edit.subjectMatting == 'birefnet',
                      onSelected: (_) => _commitEdit(
                          _edit.copyWith(subjectMatting: 'birefnet'),
                          immediate: true),
                    ),
                  ],
                ),
              ],
            ),
          ),
          _buildModuleSection(
            moduleId: PortraitModuleIds.hair,
            title: '头发精修 (Hair)',
            onReset: () => _resetModule('hair'),
            children: [
              _groupSlider('hair', '头发明暗', 'exposure', 0.0, min: -1.0, max: 1.0, decimals: 2),
              _groupSlider('hair', '高光提亮/压暗', 'highlight', 0.0, min: -1.0, max: 1.0, decimals: 2),
              _groupSlider('hair', '杂发柔化', 'smooth', 0.0),
            ],
          ),
          _buildModuleSection(
            moduleId: PortraitModuleIds.clothes,
            title: '服装精修 (Clothes)',
            onReset: () => _resetModule('clothes'),
            children: [
              _groupSlider('clothes', '褶皱柔化（保留版型阴影）', 'smooth', 0.0),
              _groupSlider('clothes', '衣物明暗', 'brightness', 0.0, min: -1.0, max: 1.0, decimals: 2),
            ],
          ),
          _buildModuleSection(
            moduleId: PortraitModuleIds.backdrop,
            title: '背景平滑与亮度 (Backdrop · 全局)',
            onReset: () => _resetModule('backdrop'),
            children: [
              _groupSlider('backdrop', '背景平滑', 'amount', 0.0),
              _groupSlider('backdrop', '背景亮度均匀', 'brightness', 0.0,
                  min: -1.0, max: 1.0, decimals: 2),
              _groupSlider('backdrop', '背景均匀度', 'uniformity', 0.0),
              _groupSlider('backdrop', '背景杂点抑制', 'spotSuppress', 0.0),
            ],
          ),
        ];
      case 'repair':
        return [_buildRepairPanel()];
      case 'preset':
      default:
        return [
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: HaloColors.surfaceSunken,
              border: Border.all(color: HaloColors.hairline),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('预设 / 复制粘贴 / 批处理',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: HaloColors.ink)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final p in builtInPortraitPresets())
                      GlassCapsule(key: ValueKey('preset_${p.id}'), label: p.name, onTap: () => _applyPreset(p)),
                    for (final p in _customPresets)
                      InputChip(
                        label: Text(p.name, style: const TextStyle(fontSize: 11)),
                        onPressed: () => _applyPreset(p),
                        onDeleted: () => _deleteCustomPreset(p.id),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    GlassButton(label: '存为预设', compact: true, onPressed: _saveCurrentAsPreset),
                    GlassButton(label: '粘贴到勾选/全部', compact: true, onPressed: _clipboardParams == null ? null : () => _pasteParamsTo(checkedTargets: true)),
                    GlassButton(label: '批量导出', compact: true, onPressed: (_photos.isEmpty || _batchRunning) ? null : _openBatchExportDialog),
                  ],
                ),
                Row(
                  children: [
                    Expanded(child: Text('包含单脸 faceParams', style: TextStyle(fontSize: 11, color: HaloColors.inkSecondary))),
                    Switch(
                      value: _copyIncludeFace,
                      onChanged: (v) => setState(() => _copyIncludeFace = v),
                    ),
                  ],
                ),
                if (_batchStatus.isNotEmpty) ...[
                  LinearProgressIndicator(value: _batchProgress.clamp(0.0, 1.0)),
                  const SizedBox(height: 4),
                  Text(_batchStatus, style: TextStyle(fontSize: 11, color: HaloColors.inkSecondary)),
                ],
              ],
            ),
          ),
          const Divider(height: 16),
          InkWell(
            onTap: () =>
                setState(() => _diagnosticsExpanded = !_diagnosticsExpanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Text('引擎诊断与故障注入',
                      style: TextStyle(
                          fontSize: 11.5, color: HaloColors.inkMuted)),
                  const Spacer(),
                  Icon(
                      _diagnosticsExpanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: 16,
                      color: HaloColors.inkMuted),
                ],
              ),
            ),
          ),
          if (_diagnosticsExpanded) ...[
            const SizedBox(height: 6),
            Text(
                '引擎: ${_init?.engineVersion ?? '未连接'} · 模型数: ${_caps?.models.length ?? 0}',
                style: TextStyle(
                    fontSize: 11,
                    fontFamily: 'JetBrainsMono',
                    color: HaloColors.inkSecondary)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                GlassButton(
                  label: '模拟 OOM 降级',
                  compact: true,
                  onPressed: _isMock && _activeSessionId != null
                      ? () => _requestPreview(immediate: true, mockFault: 'oom')
                      : null,
                ),
                GlassButton(
                  label: '模拟崩溃',
                  compact: true,
                  danger: true,
                  onPressed:
                      _isMock && _engineReady ? _injectCrashForTest : null,
                ),
              ],
            ),
          ],
        ];
    }
  }

  Widget _buildRepairPanel() {
    final models = _caps?.models ?? const <Map<String, dynamic>>[];
    final lamaInfo = lamaModelReadiness(models, modelsDir: _resolvedModelsDir);
    final lamaReady = lamaInfo['ready'] == true || _isMock;
    final removeCount =
        _edit.repairLayers.where((l) => l.tool == 'remove').length;
    final patchCount =
        _edit.repairLayers.where((l) => l.tool == 'patch').length;
    final currentCount = _repairTool == 'remove' ? removeCount : patchCount;
    return Container(
      key: const ValueKey('repair_panel'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        color: HaloColors.surfaceSunken,
        border: Border.all(color: HaloColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('局部修复 Remove / Patch',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: HaloColors.ink)),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            GlassCapsule(
              key: const ValueKey('repair_tool_remove'),
              label: '消除画笔 Remove',
              selected: _repairTool == 'remove',
              onTap: () => setState(() => _repairTool = 'remove'),
            ),
            GlassCapsule(
              key: const ValueKey('repair_tool_patch'),
              label: '修补 Patch',
              selected: _repairTool == 'patch',
              onTap: () => setState(() => _repairTool = 'patch'),
            ),
          ]),
          const SizedBox(height: 6),
          Text(
            _repairTool == 'remove'
                ? (lamaReady
                    ? 'LaMa (Apache-2.0) 已就绪 · 512 ROI 懒加载 · ${lamaInfo['path']}'
                    : 'LaMa 模型缺失：请将 lama_fp32.onnx 放入 ${lamaInfo['path']} 上级目录并通过 manifest.json 校验（Patch 无需模型）')
                : '经典 Patch：零模型零显存 · 源偏移纹理克隆 + 低频泊松融合 + 宽羽化',
            key: const ValueKey('repair_model_status'),
            style: TextStyle(
                fontSize: 11,
                color: (_repairTool == 'patch' || lamaReady)
                    ? HaloColors.inkSecondary
                    : HaloColors.warn),
          ),
          _buildSliderRow(
            label: '笔刷大小',
            value: _repairBrushRadius,
            min: 0.005,
            max: 0.15,
            display: (_repairBrushRadius * 100).toStringAsFixed(1),
            onChanged: (v) => setState(() => _repairBrushRadius = v),
          ),
          if (_repairTool == 'patch') ...[
            _buildSliderRow(
              label: '源偏移 X (px)',
              value: _patchDx,
              min: -400,
              max: 400,
              display: _patchDx.round().toString(),
              onChanged: (v) => setState(() => _patchDx = v),
            ),
            _buildSliderRow(
              label: '源偏移 Y (px)',
              value: _patchDy,
              min: -400,
              max: 400,
              display: _patchDy.round().toString(),
              onChanged: (v) => setState(() => _patchDy = v),
            ),
          ],
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            GlassButton(
              key: const ValueKey('repair_brush_toggle'),
              label: _repairBrushMode ? '画笔开启（画布涂抹）' : '开启画布笔刷',
              compact: true,
              onPressed: _activeSessionId == null
                  ? null
                  : () => setState(() {
                        _repairBrushMode = !_repairBrushMode;
                        if (_repairBrushMode) _relightDragMode = false;
                        if (_repairBrushMode) _relightDragMode = false;
                      }),
            ),
            GlassButton(
              key: const ValueKey('repair_quick_dot'),
              label: '中心试涂一点',
              compact: true,
              onPressed: _activeSessionId == null
                  ? null
                  : () => setState(() {
                        _repairDraft = [
                          ..._repairDraft,
                          PortraitMaskStroke(
                            points: const [
                              PortraitStrokePoint(x: 0.5, y: 0.5)
                            ],
                            radius: _repairBrushRadius,
                            hardness: 0.85,
                          )
                        ];
                      }),
            ),
            GlassButton(
              key: const ValueKey('repair_apply'),
              label: _repairRunning ? '修复中…' : '执行修复',
              compact: true,
              onPressed: (_repairRunning ||
                      _activeSessionId == null ||
                      _repairDraft.isEmpty)
                  ? null
                  : () => _runRepair('apply'),
            ),
          ]),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            GlassButton(
              key: const ValueKey('repair_undo'),
              label: '撤销修复',
              compact: true,
              onPressed: (_repairRunning || currentCount == 0)
                  ? null
                  : () => _runRepair('undo'),
            ),
            GlassButton(
              key: const ValueKey('repair_clear'),
              label: '清除本工具修复',
              compact: true,
              onPressed: (_repairRunning || currentCount == 0)
                  ? null
                  : () => _runRepair('clear'),
            ),
            GlassButton(
              key: const ValueKey('repair_clear_draft'),
              label: '清除草稿',
              compact: true,
              onPressed: _repairDraft.isEmpty
                  ? null
                  : () => setState(() => _repairDraft = const []),
            ),
          ]),
          const SizedBox(height: 4),
          Text(
            _repairStatus.isEmpty
                ? '草稿 ${_repairDraft.length} 笔 · 已应用 Remove $removeCount / Patch $patchCount 层 · 按住「按住 Before」对比原图'
                : _repairStatus,
            key: const ValueKey('repair_feedback'),
            style: TextStyle(fontSize: 11, color: HaloColors.inkSecondary),
          ),
        ],
      ),
    );
  }

  Offset? _canvasToNorm(Offset local, Size size, double aspect) {
    final canvasAspect = size.width / size.height;
    double w, h;
    if (canvasAspect > aspect) {
      h = size.height;
      w = h * aspect;
    } else {
      w = size.width;
      h = w / aspect;
    }
    final left = (size.width - w) / 2;
    final top = (size.height - h) / 2;
    final fx = (local.dx - left) / w;
    final fy = (local.dy - top) / h;
    if (fx < 0 || fx > 1 || fy < 0 || fy > 1) return null;
    final rx = (_activeRegion['x'] as num?)?.toDouble() ?? 0.0;
    final ry = (_activeRegion['y'] as num?)?.toDouble() ?? 0.0;
    final rw = (_activeRegion['w'] as num?)?.toDouble() ?? 1.0;
    final rh = (_activeRegion['h'] as num?)?.toDouble() ?? 1.0;
    return Offset(rx + fx * rw, ry + fy * rh);
  }

  void _beginLiquifyDrag(Offset local, Size size, double aspect) {
    final norm = _canvasToNorm(local, size, aspect);
    if (norm == null) return;
    setState(() {
      _liquifyDragStart = local;
      _liquifyDragCur = local;
      _liquifyNormStart = norm;
    });
  }

  void _endLiquifyDrag(Size size, double aspect) {
    final startNorm = _liquifyNormStart;
    final endLocal = _liquifyDragCur;
    _cancelLiquifyDrag();
    if (startNorm == null || endLocal == null) return;
    final endNorm = _canvasToNorm(endLocal, size, aspect);
    if (endNorm == null) return;
    final dist = (endNorm - startNorm).distance;
    if (dist < 0.002) return;
    final stroke = PortraitLiquifyStroke(
      fromX: startNorm.dx,
      fromY: startNorm.dy,
      toX: endNorm.dx,
      toY: endNorm.dy,
      radius: _liquifyRadius,
      strength: _liquifyStrength,
    );
    _commitEdit(
      _edit.copyWith(liquifyStrokes: [..._edit.liquifyStrokes, stroke]),
      immediate: true,
    );
  }

  void _cancelLiquifyDrag() {
    if (_liquifyDragStart != null || _liquifyDragCur != null) {
      setState(() {
        _liquifyDragStart = null;
        _liquifyDragCur = null;
        _liquifyNormStart = null;
      });
    }
  }

  void _beginRepairStroke(Offset local, Size size, double aspect) {
    final p = _canvasToNorm(local, size, aspect);
    if (p == null) return;
    setState(() => _activeStrokePts
        .add(PortraitStrokePoint(x: p.dx, y: p.dy)));
  }

  void _extendRepairStroke(Offset local, Size size, double aspect) {
    final p = _canvasToNorm(local, size, aspect);
    if (p == null || _activeStrokePts.isEmpty) return;
    setState(() => _activeStrokePts
        .add(PortraitStrokePoint(x: p.dx, y: p.dy)));
  }

  void _endRepairStroke() {
    if (_activeStrokePts.isEmpty) return;
    final stroke = PortraitMaskStroke(
      points: List<PortraitStrokePoint>.from(_activeStrokePts),
      radius: _repairBrushRadius,
      hardness: 0.85,
    );
    setState(() {
      _repairDraft = [..._repairDraft, stroke];
      _activeStrokePts.clear();
    });
  }

  Future<void> _runRepair(String op) async {
    final sid = _activeSessionId;
    if (sid == null || _repairRunning) return;
    final epoch = _sessionEpoch;
    final tool = _repairTool;
    final draft = List<PortraitMaskStroke>.from(_repairDraft);
    setState(() {
      _repairRunning = true;
      _repairStatus = op == 'apply'
          ? (tool == 'patch' ? '正在执行经典 Patch 修补…' : '正在执行 LaMa 512 ROI 消除…')
          : '正在更新非破坏修复图层…';
    });
    try {
      final res = await _client.applyRepair(
        sessionId: sid,
        tool: tool,
        op: op,
        strokes: op == 'apply' ? [for (final s in draft) s.toJson()] : null,
        dx: _patchDx.round(),
        dy: _patchDy.round(),
      );
      if (!mounted || epoch != _sessionEpoch) return;
      final layersRaw = res['repairLayers'] as List? ?? const [];
      final layers = [
        for (final e in layersRaw)
          if (e is Map) PortraitRepairLayer.fromJson(Map<String, dynamic>.from(e))
      ];
      final rev = (res['revision'] as num?)?.toInt() ?? (_revisionSeq + 1);
      _revisionSeq = rev > _revisionSeq ? rev : _revisionSeq + 1;
      final targetKey = tool == 'patch' ? 'patch' : 'heal';
      final next = _edit.copyWith(
        repairLayers: layers,
        revision: _revisionSeq,
        masks: {..._edit.masks, targetKey: const <PortraitMaskStroke>[]},
      );
      final fb = res['gpuOomFallback'] == true ? ' · GPU_OOM_FALLBACK→CPU' : '';
      setState(() {
        _edit = next;
        _history.push(next);
        if (op == 'apply') _repairDraft = const [];
        _repairRunning = false;
        _repairStatus =
            '完成 · ${res['usedDevice'] ?? 'cpu'} · 层 ${layers.length} · 掩码外 diff=${res['outsideMaskMaxAbsDiff']}$fb';
        _statusText = _repairStatus;
      });
      final path = _currentPhoto;
      if (path != null) {
        _editCache[path] = next;
        unawaited(_store.save(path, next, sourceSha256: _sourceSha256));
      }
      if (mounted && epoch == _sessionEpoch) _requestPreview(immediate: true);
    } on PortraitEngineException catch (e) {
      if (!mounted) return;
      setState(() {
        _repairRunning = false;
        _repairStatus = e.code == 'MODEL_MISSING'
            ? 'LaMa 模型缺失：请放入 lama_fp32.onnx 并通过 manifest 校验 (${e.code})'
            : '修复失败：${e.code} ${e.message}';
        _statusText = _repairStatus;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _repairRunning = false;
        _repairStatus = '修复失败：$e';
      });
    }
  }

  Widget _buildAiDirectorCard() {
    final aiCfg = widget.state.aiConfig;
    final advice = _aiAdvice;
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: HaloColors.tealBright.withValues(alpha: 0.06),
        border: Border.all(color: HaloColors.tealBright.withValues(alpha: 0.30)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome_rounded, size: 15, color: HaloColors.tealBright),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'AI 商业人像总监（只修人像 · 不动色调 · 4 档）',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: HaloColors.ink),
                ),
              ),
              GlassBadge(
                label: aiCfg.isActive ? '就绪' : (aiCfg.enabled ? '未配Key' : '已关闭'),
                color: aiCfg.isActive ? HaloColors.ok : HaloColors.inkMuted,
              ),
            ],
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _aiIntentCtrl,
            style: const TextStyle(fontSize: 11.5),
            decoration: const InputDecoration(
              hintText: '可选精修要求（如：保留雀斑 / 重点去黑眼圈 / 轻度瘦脸大眼 / 0液化）',
              isDense: true,
              contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 7),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 7),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              GlassButton(
                key: const ValueKey('portrait_ai_suggest'),
                label: _aiAnalyzing ? 'AI 分析中…' : 'AI 诊断 · 4方案',
                icon: Icons.auto_awesome_rounded,
                primary: true,
                compact: true,
                onPressed: (_currentPhoto == null || _aiAnalyzing) ? null : _runAiPortraitDirector,
              ),
              Tooltip(
                message: '勾选后应用 AI 方案时同步套用克制的五官微调液化',
                child: FilterChip(
                  label: const Text('含液化', style: TextStyle(fontSize: 11)),
                  selected: _aiIncludeShape,
                  onSelected: (v) => setState(() => _aiIncludeShape = v),
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ],
          ),
          if (_aiError != null) ...[
            const SizedBox(height: 6),
            Text(_aiError!, style: TextStyle(fontSize: 11, color: HaloColors.danger)),
          ],
          if (advice != null) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(7),
                color: HaloColors.surfaceSunken,
                border: Border.all(color: HaloColors.hairline),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      GlassBadge(
                        label: advice.hasPortrait ? '人像主体已识别 · 不动色调' : '未检出人像 · 保持原图',
                        color: advice.hasPortrait ? HaloColors.tealBright : HaloColors.warn,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          advice.providerTag,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 10, color: HaloColors.inkMuted),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(advice.summary, style: TextStyle(fontSize: 11.5, height: 1.45, color: HaloColors.ink)),
                  if (advice.subjectProfile.isNotEmpty)
                    Text('• 人物/气质：${advice.subjectProfile}', style: TextStyle(fontSize: 10.8, color: HaloColors.inkSecondary)),
                  if (advice.poseAndFraming.isNotEmpty)
                    Text('• 姿势/构图：${advice.poseAndFraming}', style: TextStyle(fontSize: 10.8, color: HaloColors.inkSecondary)),
                  if (advice.lightingAndColor.isNotEmpty)
                    Text('• 光影/色彩：${advice.lightingAndColor}', style: TextStyle(fontSize: 10.8, color: HaloColors.inkSecondary)),
                  if (advice.skinAndDetail.isNotEmpty)
                    Text('• 肤质/细节：${advice.skinAndDetail}', style: TextStyle(fontSize: 10.8, color: HaloColors.inkSecondary)),
                  if (advice.backgroundNote.isNotEmpty)
                    Text('• 背景处理：${advice.backgroundNote}', style: TextStyle(fontSize: 10.8, color: HaloColors.inkSecondary)),
                ],
              ),
            ),
            const SizedBox(height: 6),
            for (final plan in advice.plans)
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(7),
                  color: _appliedAiPlanId == plan.id
                      ? HaloColors.tealBright.withValues(alpha: 0.14)
                      : HaloColors.surfaceSunken,
                  border: Border.all(
                    color: plan.isBest || _appliedAiPlanId == plan.id
                        ? HaloColors.tealBright.withValues(alpha: 0.45)
                        : HaloColors.hairline,
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              if (plan.isBest)
                                Padding(
                                  padding: const EdgeInsets.only(right: 5),
                                  child: GlassBadge(label: '★ 最佳推荐', color: HaloColors.tealBright),
                                ),
                              Expanded(
                                child: Text(
                                  plan.name,
                                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: HaloColors.ink),
                                ),
                              ),
                            ],
                          ),
                          if (plan.tagline.isNotEmpty)
                            Text(plan.tagline, style: TextStyle(fontSize: 10.8, color: HaloColors.tealBright)),
                          if (plan.reason.isNotEmpty)
                            Text(plan.reason, style: TextStyle(fontSize: 10.5, height: 1.35, color: HaloColors.inkMuted)),
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 4,
                            runSpacing: 4,
                            children: [
                              for (final badge in plan.parameterBadges(
                                includeShape: _aiIncludeShape,
                                hasPortrait: advice.hasPortrait,
                              ))
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(4),
                                    color: badge == '不动色调'
                                        ? HaloColors.tealSoftBg
                                        : HaloColors.surface,
                                    border: Border.all(
                                      color: badge == '不动色调'
                                          ? HaloColors.teal.withValues(alpha: 0.40)
                                          : HaloColors.hairline,
                                    ),
                                  ),
                                  child: Text(
                                    badge,
                                    style: TextStyle(
                                      fontSize: 9.8,
                                      color: badge == '不动色调'
                                          ? HaloColors.tealBright
                                          : HaloColors.inkSecondary,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    GlassButton(
                      label: _appliedAiPlanId == plan.id ? '已应用' : '应用',
                      compact: true,
                      primary: plan.isBest,
                      onPressed: () => _applyAiPlan(plan),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildModuleSection({
    required String moduleId,
    required String title,
    required List<Widget> children,
    bool m3Disabled = false,
    VoidCallback? onReset,
  }) {
    final enabled = !m3Disabled && _edit.isModuleEnabled(moduleId);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        color: HaloColors.surfaceSunken,
        border: Border.all(color: HaloColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                  child: Text(title,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color:
                              enabled ? HaloColors.ink : HaloColors.inkMuted))),
              if (onReset != null && !m3Disabled)
                IconButton(
                  key: ValueKey('reset_$moduleId'),
                  visualDensity: VisualDensity.compact,
                  tooltip: '重置本组参数',
                  icon: Icon(Icons.restart_alt_rounded,
                      size: 16, color: HaloColors.inkMuted),
                  onPressed: enabled ? onReset : null,
                ),
              SizedBox(
                height: 24,
                child: Switch(
                  value: enabled,
                  onChanged: m3Disabled
                      ? null
                      : (_) => _commitEdit(_edit.toggleModule(moduleId),
                          immediate: true),
                ),
              ),
            ],
          ),
          if (enabled || m3Disabled) ...children,
        ],
      ),
    );
  }

  Widget _buildSliderRow({
    required String label,
    required double value,
    required double min,
    required double max,
    required String display,
    required ValueChanged<double>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        children: [
          Row(
            children: [
              Text(label,
                  style: TextStyle(
                      fontSize: 11.5,
                      color: onChanged == null
                          ? HaloColors.inkMuted
                          : HaloColors.inkSecondary)),
              const Spacer(),
              Text(display,
                  style: TextStyle(
                      fontSize: 11,
                      fontFamily: 'JetBrainsMono',
                      color: HaloColors.inkMuted)),
            ],
          ),
          Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              onChanged: onChanged),
        ],
      ),
    );
  }
}

class _RepairDraftPainter extends CustomPainter {
  _RepairDraftPainter({required this.strokes, required this.region, required this.imageAspect});
  final List<PortraitMaskStroke> strokes;
  final Map<String, dynamic> region;
  final double imageAspect;

  @override
  void paint(Canvas canvas, Size size) {
    final canvasAspect = size.width / size.height;
    double w, h;
    if (canvasAspect > imageAspect) { h = size.height; w = h * imageAspect; }
    else { w = size.width; h = w / imageAspect; }
    final left = (size.width - w) / 2;
    final top = (size.height - h) / 2;
    final rx = (region['x'] as num?)?.toDouble() ?? 0.0;
    final ry = (region['y'] as num?)?.toDouble() ?? 0.0;
    final rw = (region['w'] as num?)?.toDouble() ?? 1.0;
    final rh = (region['h'] as num?)?.toDouble() ?? 1.0;
    final paint = Paint()
      ..color = const Color(0xCC2DD4BF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;
    final fill = Paint()..color = const Color(0x442DD4BF);
    for (final s in strokes) {
      for (final p in s.points) {
        final lx = ((p.x - rx) / rw) * w + left;
        final ly = ((p.y - ry) / rh) * h + top;
        final r = (s.radius / rw) * w;
        canvas.drawCircle(Offset(lx, ly), r, fill);
        canvas.drawCircle(Offset(lx, ly), r, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _RepairDraftPainter oldDelegate) => true;
}

class _FaceBoxesPainter extends CustomPainter {
  _FaceBoxesPainter({
    required this.faces,
    required this.imageAspect,
    required this.region,
    required this.selectedFaceId,
    required this.onFaceTap,
  });

  final List<PortraitFaceBox> faces;
  final double imageAspect;
  final Map<String, dynamic> region;
  final String? selectedFaceId;
  final void Function(String? faceId) onFaceTap;

  Rect _fittedRect(Size size) {
    final canvasAspect = size.width / size.height;
    double w;
    double h;
    if (canvasAspect > imageAspect) {
      h = size.height;
      w = h * imageAspect;
    } else {
      w = size.width;
      h = w / imageAspect;
    }
    return Rect.fromLTWH((size.width - w) / 2, (size.height - h) / 2, w, h);
  }

  Rect _boxRect(PortraitFaceBox f, Rect fitted) {
    final rx = (region['x'] as num?)?.toDouble() ?? 0.0;
    final ry = (region['y'] as num?)?.toDouble() ?? 0.0;
    final rw = ((region['w'] as num?)?.toDouble() ?? 1.0).clamp(0.0001, 1.0);
    final rh = ((region['h'] as num?)?.toDouble() ?? 1.0).clamp(0.0001, 1.0);
    final localX = ((f.x - rx) / rw).clamp(0.0, 1.0);
    final localY = ((f.y - ry) / rh).clamp(0.0, 1.0);
    final localW = (f.w / rw).clamp(0.0, 1.0 - localX);
    final localH = (f.h / rh).clamp(0.0, 1.0 - localY);
    return Rect.fromLTWH(
      fitted.left + localX * fitted.width,
      fitted.top + localY * fitted.height,
      localW * fitted.width,
      localH * fitted.height,
    );
  }

  String? faceAt(Offset local, Size size) {
    final fitted = _fittedRect(size);
    for (final f in faces.reversed) {
      final r = _boxRect(f, fitted).inflate(4);
      if (r.contains(local)) return f.faceId;
    }
    return null;
  }

  @override
  void paint(Canvas canvas, Size size) {
    // Do not cover a single-portrait face with a distracting white box in global mode;
    // only draw subtle camera-viewfinder corner ticks when a face is selected or multiple faces exist.
    if (selectedFaceId == null && faces.length <= 1) return;
    final fitted = _fittedRect(size);
    for (final f in faces) {
      final r = _boxRect(f, fitted);
      if (r.width <= 0 || r.height <= 0) continue;
      final selected = f.faceId == selectedFaceId;
      if (selectedFaceId != null && !selected) continue;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = selected ? 2.0 : 1.2
        ..strokeCap = StrokeCap.round
        ..color = selected ? const Color(0xCC2DD4BF) : const Color(0x77FFFFFF);
      final arm = math.min(r.width, r.height) * 0.16;
      canvas.drawLine(r.topLeft, r.topLeft + Offset(arm, 0), paint);
      canvas.drawLine(r.topLeft, r.topLeft + Offset(0, arm), paint);
      canvas.drawLine(r.topRight, r.topRight + Offset(-arm, 0), paint);
      canvas.drawLine(r.topRight, r.topRight + Offset(0, arm), paint);
      canvas.drawLine(r.bottomLeft, r.bottomLeft + Offset(arm, 0), paint);
      canvas.drawLine(r.bottomLeft, r.bottomLeft + Offset(0, -arm), paint);
      canvas.drawLine(r.bottomRight, r.bottomRight + Offset(-arm, 0), paint);
      canvas.drawLine(r.bottomRight, r.bottomRight + Offset(0, -arm), paint);
      final hitPaint = Paint()..color = Colors.transparent;
      canvas.drawRect(r.inflate(4), hitPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _FaceBoxesPainter oldDelegate) =>
      oldDelegate.faces != faces ||
      oldDelegate.selectedFaceId != selectedFaceId ||
      oldDelegate.imageAspect != imageAspect ||
      oldDelegate.region != region;
}

class _PortraitSplitClipper extends CustomClipper<Rect> {
  const _PortraitSplitClipper(this.fraction);
  final double fraction;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width * fraction, size.height);

  @override
  bool shouldReclip(covariant _PortraitSplitClipper oldClipper) =>
      oldClipper.fraction != fraction;
}

class _LiquifyDragOverlayPainter extends CustomPainter {
  const _LiquifyDragOverlayPainter({
    required this.start,
    required this.end,
    required this.radiusPx,
  });

  final Offset start;
  final Offset end;
  final double radiusPx;

  @override
  void paint(Canvas canvas, Size size) {
    final circlePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..color = const Color(0xCC28D6C8);
    canvas.drawCircle(start, radiusPx.clamp(10.0, 220.0), circlePaint);
    final arrowPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..color = const Color(0xFF4CF0E3);
    canvas.drawLine(start, end, arrowPaint);
    canvas.drawCircle(end, 4.0, Paint()..color = const Color(0xFF4CF0E3));
  }

  @override
  bool shouldRepaint(covariant _LiquifyDragOverlayPainter oldDelegate) =>
      oldDelegate.start != start ||
      oldDelegate.end != end ||
      oldDelegate.radiusPx != radiusPx;
}
