import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/spektra_host_client.dart';
import '../core/spektra_models.dart';
import '../core/studio_state.dart';
import '../core/theme.dart';
import '../widgets/liquid_glass.dart';
import 'color_grading_workbench.dart';

/// 桌面端专业「色彩管理」工作台：默认内置轻量化 Lightroom 调色 + 经典胶片质感精调，
/// 并支持一键切换至本机 Spektra Studio 多片胶片对比墙。
class FilmDevelopPage extends StatefulWidget {
  const FilmDevelopPage({super.key, required this.state});
  final StudioState state;

  @override
  State<FilmDevelopPage> createState() => _FilmDevelopPageState();
}

class _FilmDevelopPageState extends State<FilmDevelopPage> {
  final SpektraHostClient _client = SpektraHostClient();
  final FocusNode _focusNode = FocusNode();

  late SpektraPrefs _prefs;
  SpektraHostStatus _hostStatus = const SpektraHostStatus();
  List<SpektraStock> _catalog = const [];
  List<SpektraPreset> _spektraUserPresets = const [];
  final Set<String> _activePresetIds = {};

  final List<String> _photos = [];
  int _selectedIdx = 0;

  SpektraSimpleAdjust _adjust = const SpektraSimpleAdjust();
  SpektraExportConfig _exportCfg = const SpektraExportConfig();
  bool _proSingleMode = true; // true: 专业单图精调（默认）; false: Spektra 胶片对比墙
  bool _matrixMode = false;
  bool _showOriginal = false;
  bool _busyPreview = false;
  bool _cancelPreview = false;
  bool _busyExport = false;
  bool _cancelExport = false;
  bool _initializing = true;

  String _statusText = '正在探测本机 Spektra Studio 引擎…';
  int _previewDone = 0;
  int _previewTotal = 0;
  int _exportDone = 0;
  int _exportTotal = 0;
  int _exportSkipped = 0;
  int _exportFailed = 0;
  String? _lastExportDir;

  int _renderEpoch = 0;
  Timer? _adjustDebounce;

  /// 已选导出组合：photoPath -> {presetId}
  final Map<String, Set<String>> _checkedCombos = {};

  /// 照片级/单格级真实错误原因，以及损坏 RAW 回退的内嵌高清 JPEG 临时路径
  final Map<String, String> _photoErrors = {};
  final Map<String, String> _comboErrors = {};
  final Map<String, String> _embeddedFallbackPaths = {};
  bool _autoFallbackCorruptRaw = false;

  /// 内存 LRU 预览缓存
  final Map<String, ui.Image> _sourceThumbs = {};
  final Map<String, ui.Image> _previewCache = {};
  final List<String> _previewLruOrder = [];
  final Set<String> _renderingKeys = {};
  static const int _maxCachedPreviews = 180;

  @override
  void initState() {
    super.initState();
    _prefs = SpektraPrefs.load();
    _client.onLog = (m) => widget.state.log(m);
    _activePresetIds.addAll(_favoritePresets.map((e) => e.id));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _probeLocalInstall();
    });
  }

  @override
  void dispose() {
    _adjustDebounce?.cancel();
    _cancelPreview = true;
    _cancelExport = true;
    _focusNode.dispose();
    for (final img in _sourceThumbs.values) {
      img.dispose();
    }
    for (final img in _previewCache.values) {
      img.dispose();
    }
    _sourceThumbs.clear();
    _previewCache.clear();
    for (final tmpPath in _embeddedFallbackPaths.values) {
      try {
        final f = File(tmpPath);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
    _embeddedFallbackPaths.clear();
    unawaited(_client.stop());
    super.dispose();
  }

  List<SpektraPreset> get _allPresets {
    final out = <SpektraPreset>[
      ...kDefaultSpektraPresets,
      ..._spektraUserPresets,
      ..._prefs.customPresets,
    ];
    final seen = <String>{};
    return out.where((p) => seen.add(p.id)).toList();
  }

  List<SpektraPreset> get _favoritePresets {
    final byId = {for (final p in _allPresets) p.id: p};
    final out = <SpektraPreset>[];
    for (final id in _prefs.favoriteIds) {
      final p = byId[id];
      if (p != null) out.add(p);
    }
    return out.isEmpty ? kDefaultSpektraPresets.toList() : out;
  }

  List<SpektraPreset> get _activePresets {
    final favs = _favoritePresets;
    final chosen = favs.where((p) => _activePresetIds.contains(p.id)).toList();
    return chosen.isEmpty ? favs : chosen;
  }

  String? get _currentPhoto =>
      (_photos.isNotEmpty && _selectedIdx >= 0 && _selectedIdx < _photos.length)
          ? _photos[_selectedIdx]
          : null;

  int get _totalCheckedCombos {
    var count = 0;
    for (final set in _checkedCombos.values) {
      count += set.length;
    }
    return count;
  }

  String _cacheKey(String photoPath, String presetId) =>
      '$photoPath|${_embeddedFallbackPaths.containsKey(photoPath) ? 'emb' : 'raw'}|$presetId|${_adjust.cacheSignature}';

  String _effectiveInputPath(String photoPath) => _embeddedFallbackPaths[photoPath] ?? photoPath;

  bool _looksLikeCorruptRawError(Object e) {
    final s = e.toString().toLowerCase();
    return s.contains('decode_failed') ||
        s.contains('corrupt') ||
        s.contains('raw unpack') ||
        s.contains('unsupported file format');
  }

  Future<String?> _extractEmbeddedJpegFallback(String rawPath) async {
    if (_embeddedFallbackPaths.containsKey(rawPath)) {
      final cached = _embeddedFallbackPaths[rawPath]!;
      if (File(cached).existsSync()) return cached;
    }
    final core = widget.state.nativeCore;
    if (core == null || !isSpektraRawPath(rawPath)) return null;
    try {
      final bytes = await File(rawPath).readAsBytes();
      final jpg = core.extractNefJpeg(bytes);
      if (jpg == null || jpg.length < 1024) return null;
      final tmpDir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}halolab_spektra_fallback');
      await tmpDir.create(recursive: true);
      final outPath =
          '${tmpDir.path}${Platform.pathSeparator}${rawPath.toLowerCase().hashCode.toRadixString(16)}_${spektraStem(rawPath)}.jpg';
      await File(outPath).writeAsBytes(jpg, flush: true);
      return outPath;
    } catch (e) {
      widget.state.log('提取内嵌 JPEG 失败 ${spektraBaseName(rawPath)}：$e');
      return null;
    }
  }

  Future<void> _useEmbeddedFallbackForPhoto(String photo, {bool enableForBatch = false}) async {
    if (enableForBatch) {
      setState(() => _autoFallbackCorruptRaw = true);
    }
    setState(() => _statusText = '正在从 ${spektraBaseName(photo)} 提取内嵌高清 JPEG…');
    final extracted = await _extractEmbeddedJpegFallback(photo);
    if (!mounted) return;
    if (extracted == null) {
      setState(() => _statusText = '未能从 ${spektraBaseName(photo)} 提取出有效内嵌 JPEG。');
      return;
    }
    setState(() {
      _embeddedFallbackPaths[photo] = extracted;
      _photoErrors.remove(photo);
      _comboErrors.removeWhere((k, _) => k.startsWith('$photo|'));
      _statusText = '已提取 ${spektraBaseName(photo)} 的内嵌高清 JPEG（将以 JPEG 源进行胶片模拟）';
    });
    widget.state.log('RAW 损坏回退：${spektraBaseName(photo)} → 使用内嵌高清 JPEG');
    unawaited(_renderCurrentPhotoWall());
  }

  /// 仅探测本地安装路径与材料目录，不提前拉起子进程占用显存；真正需要渲染时再按需启动。
  void _probeLocalInstall({String? customDir}) {
    final dir = SpektraHostClient.detectInstallDir(
      preferredDir: customDir ?? _prefs.installDir ?? widget.state.spektraInstallDir,
    );
    if (dir == null) {
      setState(() {
        _initializing = false;
        _hostStatus = const SpektraHostStatus(
          available: false,
          error: '未在常见位置检测到 Spektra Studio（需包含 spektralab-host.exe 与 host\\engine）。',
        );
        _statusText = '未找到 Spektra Studio，请点击右上角手动选择安装目录。';
      });
      return;
    }

    _prefs.installDir = dir;
    _prefs.save();
    if (widget.state.spektraInstallDir != dir) {
      widget.state.setSpektraInstallDir(dir);
    }

    final catalog = SpektraHostClient.loadStockCatalog(dir);
    final spkUsers = SpektraHostClient.loadSpektraUserPresets(catalog: catalog);
    setState(() {
      _catalog = catalog;
      _spektraUserPresets = spkUsers;
      _hostStatus = SpektraHostStatus(available: true, installDir: dir);
      _initializing = false;
      _activePresetIds
        ..clear()
        ..addAll(_favoritePresets.map((e) => e.id));
      _statusText = '已就绪（按需启动）· ${catalog.length} 项材料档案'
          '${spkUsers.isNotEmpty ? ' · 已同步 ${spkUsers.length} 项 Spektra 收藏/配方' : ''}';
    });
  }

  Future<bool> _ensureEngineStarted({String? customDir, bool? forceCpu}) async {
    final dir = customDir ??
        _prefs.installDir ??
        SpektraHostClient.detectInstallDir(preferredDir: widget.state.spektraInstallDir);
    if (dir == null) {
      _probeLocalInstall();
      return false;
    }
    if (_client.isRunning && _client.status.available && customDir == null && forceCpu == null) {
      return true;
    }
    return _initEngine(customDir: dir, forceCpu: forceCpu);
  }

  Future<bool> _initEngine({String? customDir, bool? forceCpu}) async {
    setState(() {
      _initializing = true;
      _statusText = '正在启动本机 Spektra Studio 引擎…';
    });

    final dir = SpektraHostClient.detectInstallDir(
      preferredDir: customDir ?? _prefs.installDir ?? widget.state.spektraInstallDir,
    );
    if (dir == null) {
      if (!mounted) return false;
      setState(() {
        _initializing = false;
        _hostStatus = const SpektraHostStatus(
          available: false,
          error: '未在常见位置检测到 Spektra Studio（需包含 spektralab-host.exe 与 host\\engine）。',
        );
        _statusText = '未找到 Spektra Studio，请点击右上角手动选择安装目录。';
      });
      return false;
    }

    _prefs.installDir = dir;
    _prefs.save();
    if (widget.state.spektraInstallDir != dir) {
      widget.state.setSpektraInstallDir(dir);
    }

    final catalog = SpektraHostClient.loadStockCatalog(dir);
    final spkUsers = SpektraHostClient.loadSpektraUserPresets(catalog: catalog);
    final useCpu = forceCpu ?? _prefs.preferCpu;
    final status = await _client.start(installDir: dir, forceCpu: useCpu);

    if (!mounted) return false;
    setState(() {
      _catalog = catalog;
      _spektraUserPresets = spkUsers;
      _hostStatus = status;
      _initializing = false;
      if (_activePresetIds.isEmpty) {
        _activePresetIds.addAll(_favoritePresets.map((e) => e.id));
      }
      _statusText = status.available
          ? '引擎就绪（${status.badgeText}）· 已加载 ${catalog.length} 项材料档案'
              '${spkUsers.isNotEmpty ? ' · 已同步 ${spkUsers.length} 项 Spektra 收藏/配方' : ''}'
          : (status.error ?? '引擎启动失败');
    });

    return status.available;
  }

  Future<ui.Image> _rgbaToImage(Uint8List rgba, int w, int h) async {
    final buf = await ui.ImmutableBuffer.fromUint8List(rgba);
    final desc = ui.ImageDescriptor.raw(
      buf,
      width: w,
      height: h,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final codec = await desc.instantiateCodec();
    final frame = await codec.getNextFrame();
    desc.dispose();
    buf.dispose();
    return frame.image;
  }

  void _storePreview(String key, ui.Image image) {
    final old = _previewCache[key];
    if (old != null) {
      _previewLruOrder.remove(key);
    }
    _previewCache[key] = image;
    _previewLruOrder.add(key);
    while (_previewLruOrder.length > _maxCachedPreviews) {
      final evict = _previewLruOrder.removeAt(0);
      _previewCache.remove(evict);
    }
  }

  void _appendPhotos(List<String> incoming, {bool jumpToFirst = false}) {
    final existing = _photos.map((e) => e.toLowerCase()).toSet();
    final added = <String>[];
    for (final raw in incoming) {
      if (!isSpektraSupportedPath(raw)) continue;
      if (!File(raw).existsSync()) continue;
      if (existing.add(raw.toLowerCase())) {
        added.add(raw);
      }
    }
    if (added.isEmpty) return;
    final firstNewIdx = _photos.length;
    setState(() {
      _photos.addAll(added);
      if (jumpToFirst || firstNewIdx == 0) {
        _selectedIdx = firstNewIdx;
      }
      _statusText = '已加入 ${added.length} 张照片（共 ${_photos.length} 张）';
    });
    if (_hostStatus.available) {
      unawaited(_renderCurrentPhotoWall());
    }
  }

  Future<void> _pickFiles() async {
    final res = await FilePicker.platform.pickFiles(
      dialogTitle: '导入 RAW / 照片进行胶片冲印',
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: kSpektraSupportedExtensions.toList(),
    );
    if (res == null) return;
    final paths = res.paths.whereType<String>().toList();
    _appendPhotos(paths, jumpToFirst: true);
  }

  Future<void> _pickFolder() async {
    final dirPath = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择包含 RAW / 照片的文件夹',
    );
    if (dirPath == null) return;
    final dir = Directory(dirPath);
    if (!dir.existsSync()) return;
    final paths = <String>[];
    for (final ent in dir.listSync(recursive: false, followLinks: false)) {
      if (ent is File && isSpektraSupportedPath(ent.path)) {
        paths.add(ent.path);
      }
    }
    paths.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    if (paths.isEmpty) {
      setState(() => _statusText = '所选文件夹中没有找到支持的 RAW / JPG / TIFF 照片。');
      return;
    }
    _appendPhotos(paths, jumpToFirst: true);
  }

  Future<void> _pickSpektraDir() async {
    final dirPath = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择 Spektra Studio 安装目录（含 spektralab-host.exe）',
    );
    if (dirPath == null) return;
    if (!SpektraHostClient.isValidInstallDir(dirPath)) {
      setState(() => _statusText = '该目录缺少 spektralab-host.exe 或 host\\engine 资源目录，请重新选择。');
      return;
    }
    await _initEngine(customDir: dirPath);
  }

  void _selectPhoto(int idx) {
    if (idx < 0 || idx >= _photos.length || idx == _selectedIdx) return;
    setState(() => _selectedIdx = idx);
    if (_hostStatus.available) {
      unawaited(_renderCurrentPhotoWall());
    }
  }

  void _removePhoto(int idx) {
    if (idx < 0 || idx >= _photos.length) return;
    final path = _photos[idx];
    final tmp = _embeddedFallbackPaths.remove(path);
    if (tmp != null) {
      try {
        final f = File(tmp);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
    setState(() {
      _photos.removeAt(idx);
      _checkedCombos.remove(path);
      _photoErrors.remove(path);
      _comboErrors.removeWhere((k, _) => k.startsWith('$path|'));
      if (_selectedIdx >= _photos.length) {
        _selectedIdx = (_photos.length - 1).clamp(0, 1 << 20);
      }
      _statusText = _photos.isEmpty ? '队列已清空，请导入 RAW 或照片。' : '已移除 ${spektraBaseName(path)}';
    });
  }

  void _onAdjustChanged(SpektraSimpleAdjust next) {
    setState(() => _adjust = next);
    _adjustDebounce?.cancel();
    _adjustDebounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted && _hostStatus.available && _currentPhoto != null) {
        unawaited(_renderCurrentPhotoWall());
      }
    });
  }

  Future<void> _ensureSourceThumb(String path) async {
    if (_sourceThumbs.containsKey(path)) return;
    try {
      final frame = await _client.renderSourcePreview(path, longEdge: 420);
      final img = await _rgbaToImage(frame.rgba, frame.width, frame.height);
      if (!mounted) {
        img.dispose();
        return;
      }
      setState(() => _sourceThumbs[path] = img);
    } catch (_) {}
  }

  Future<void> _renderCurrentPhotoWall() async {
    final photo = _currentPhoto;
    if (photo == null || !_hostStatus.available || _busyExport) return;
    if (!await _ensureEngineStarted()) return;
    final presets = _activePresets;
    final epoch = ++_renderEpoch;
    _cancelPreview = false;

    unawaited(_ensureSourceThumb(photo));

    final pending = presets.where((p) => !_previewCache.containsKey(_cacheKey(photo, p.id))).toList();
    if (pending.isEmpty) return;

    setState(() {
      _busyPreview = true;
      _previewDone = 0;
      _previewTotal = pending.length;
      _statusText = '正在生成 ${spektraBaseName(photo)} 的 ${pending.length} 套胶片预览…';
    });

    var okCount = 0;
    var failCount = 0;
    String? lastError;

    for (var i = 0; i < pending.length; i++) {
      if (!mounted || _cancelPreview || epoch != _renderEpoch) break;
      final preset = pending[i];
      final key = _cacheKey(photo, preset.id);
      if (_previewCache.containsKey(key)) {
        okCount++;
        _previewDone = i + 1;
        continue;
      }
      setState(() => _renderingKeys.add(key));
      try {
        final inputPath = _effectiveInputPath(photo);
        final frame = await _client.renderPreview(
          path: inputPath,
          preset: preset,
          adjust: _adjust,
          longEdge: 440,
          generation: epoch * 100 + i,
        );
        final img = await _rgbaToImage(frame.rgba, frame.width, frame.height);
        if (!mounted || epoch != _renderEpoch) {
          img.dispose();
          break;
        }
        okCount++;
        setState(() {
          _storePreview(key, img);
          _comboErrors.remove(key);
          _photoErrors.remove(photo);
          _hostStatus = _client.status;
          _previewDone = i + 1;
        });
      } catch (e) {
        if (!mounted || epoch != _renderEpoch) break;
        final errText = e.toString();
        lastError = errText;
        widget.state.log('预览失败 ${spektraBaseName(photo)} / ${preset.title}：$errText');

        // 若 RAW 解码失败且开启了整批自动回退，则立即提取内嵌高清 JPEG 重试本张
        if (!_embeddedFallbackPaths.containsKey(photo) &&
            isSpektraRawPath(photo) &&
            _looksLikeCorruptRawError(e)) {
          if (_autoFallbackCorruptRaw) {
            final extracted = await _extractEmbeddedJpegFallback(photo);
            if (!mounted || epoch != _renderEpoch) break;
            if (extracted != null) {
              setState(() {
                _embeddedFallbackPaths[photo] = extracted;
                _photoErrors.remove(photo);
                _renderingKeys.remove(key);
              });
              widget.state.log('自动回退内嵌高清 JPEG：${spektraBaseName(photo)}');
              unawaited(_renderCurrentPhotoWall());
              return;
            }
          }
          failCount = pending.length - i;
          setState(() {
            _photoErrors[photo] = errText;
            _comboErrors[key] = errText;
            _previewDone = pending.length;
            _renderingKeys.remove(key);
          });
          break;
        }

        failCount++;
        setState(() {
          _comboErrors[key] = errText;
          _previewDone = i + 1;
          _statusText = '预览 ${preset.title} 失败：$errText';
        });
      } finally {
        if (mounted) {
          setState(() => _renderingKeys.remove(key));
        }
      }
    }

    if (mounted && epoch == _renderEpoch) {
      setState(() {
        _busyPreview = false;
        if (_cancelPreview) {
          _statusText = '已暂停预览生成';
        } else if (failCount > 0 && _photoErrors.containsKey(photo)) {
          _statusText = '${spektraBaseName(photo)} RAW 无法解码（可能文件像素流损坏）· 可改用内嵌高清预览继续';
        } else if (failCount > 0) {
          _statusText = '${spektraBaseName(photo)}：成功 $okCount 张，失败 $failCount 张（${lastError ?? "见运行日志"}）';
        } else {
          final srcTag = _embeddedFallbackPaths.containsKey(photo) ? ' [内嵌高清预览]' : '';
          _statusText = '${spektraBaseName(photo)}$srcTag · ${_activePresets.length} 套预览就绪（勾选心仪组合后高清导出）';
        }
      });
    }
  }

  Future<void> _renderAllMatrixPreviews() async {
    if (_photos.isEmpty || !_hostStatus.available || _busyExport) return;
    if (!await _ensureEngineStarted()) return;
    final presets = _activePresets;
    final epoch = ++_renderEpoch;
    _cancelPreview = false;

    final tasks = <(String, SpektraPreset)>[];
    for (final p in _photos) {
      for (final pr in presets) {
        if (!_previewCache.containsKey(_cacheKey(p, pr.id))) {
          tasks.add((p, pr));
        }
      }
    }
    if (tasks.isEmpty) {
      setState(() => _statusText = '全部预览已缓存，可以直接勾选导出。');
      return;
    }

    setState(() {
      _busyPreview = true;
      _previewDone = 0;
      _previewTotal = tasks.length;
      _statusText = '正在批量生成 ${_photos.length} 张 × ${presets.length} 套预览（共 ${tasks.length} 格）…';
    });

    for (var i = 0; i < tasks.length; i++) {
      if (!mounted || _cancelPreview || epoch != _renderEpoch) break;
      final (photo, preset) = tasks[i];
      final key = _cacheKey(photo, preset.id);
      if (!_sourceThumbs.containsKey(photo)) {
        await _ensureSourceThumb(photo);
      }
      setState(() => _renderingKeys.add(key));
      try {
        final frame = await _client.renderPreview(
          path: _effectiveInputPath(photo),
          preset: preset,
          adjust: _adjust,
          longEdge: 320,
          generation: epoch * 1000 + i,
        );
        final img = await _rgbaToImage(frame.rgba, frame.width, frame.height);
        if (!mounted || epoch != _renderEpoch) {
          img.dispose();
          break;
        }
        setState(() {
          _storePreview(key, img);
          _hostStatus = _client.status;
          _previewDone = i + 1;
          _statusText = '预览进度：${i + 1}/${tasks.length}（${spektraBaseName(photo)} · ${preset.title}）';
        });
      } catch (e) {
        if (!mounted || epoch != _renderEpoch) break;
        setState(() {
          _previewDone = i + 1;
          _statusText = '预览失败：$e';
        });
      } finally {
        if (mounted) setState(() => _renderingKeys.remove(key));
      }
    }

    if (mounted && epoch == _renderEpoch) {
      setState(() {
        _busyPreview = false;
        _statusText = _cancelPreview ? '已停止批量预览' : '全部矩阵预览生成完成！';
      });
    }
  }

  void _toggleCombo(String photoPath, String presetId) {
    setState(() {
      final set = _checkedCombos.putIfAbsent(photoPath, () => <String>{});
      if (!set.remove(presetId)) {
        set.add(presetId);
      }
      if (set.isEmpty) _checkedCombos.remove(photoPath);
    });
  }

  void _selectAllForCurrentPhoto(bool select) {
    final photo = _currentPhoto;
    if (photo == null) return;
    setState(() {
      if (select) {
        _checkedCombos[photo] = _activePresets.map((e) => e.id).toSet();
      } else {
        _checkedCombos.remove(photo);
      }
    });
  }

  void _applyCurrentSelectionToAllPhotos() {
    final photo = _currentPhoto;
    if (photo == null) return;
    final picked = _checkedCombos[photo] ?? const <String>{};
    if (picked.isEmpty) return;
    setState(() {
      for (final p in _photos) {
        _checkedCombos[p] = Set<String>.from(picked);
      }
      _statusText = '已将当前 ${picked.length} 套胶片勾选应用到全部 ${_photos.length} 张照片';
    });
  }

  Future<void> _startExport({required bool exportAllMatrix}) async {
    if (!_hostStatus.available || _photos.isEmpty || _busyExport) return;
    final byId = {for (final p in _allPresets) p.id: p};
    final jobs = <(String, SpektraPreset)>[];

    if (exportAllMatrix) {
      final presets = _activePresets;
      for (final photo in _photos) {
        for (final pr in presets) {
          jobs.add((photo, pr));
        }
      }
    } else {
      for (final photo in _photos) {
        final ids = _checkedCombos[photo];
        if (ids == null || ids.isEmpty) continue;
        for (final id in ids) {
          final pr = byId[id];
          if (pr != null) jobs.add((photo, pr));
        }
      }
    }

    if (jobs.isEmpty) {
      setState(() => _statusText = '请先勾选至少 1 个「照片 × 胶片」组合，或点击「直接全量导出」。');
      return;
    }
    if (!await _ensureEngineStarted()) return;

    _cancelPreview = true;
    _cancelExport = false;
    setState(() {
      _busyPreview = false;
      _busyExport = true;
      _exportDone = 0;
      _exportTotal = jobs.length;
      _exportSkipped = 0;
      _exportFailed = 0;
      _lastExportDir = null;
      _statusText = '准备高清导出 ${jobs.length} 张成片…';
    });

    for (var i = 0; i < jobs.length; i++) {
      if (!mounted || _cancelExport) break;
      final (photo, preset) = jobs[i];
      setState(() {
        _statusText = '导出中 ${i + 1}/${jobs.length}：${spektraBaseName(photo)} → ${preset.title}';
      });
      try {
        var inputPath = _effectiveInputPath(photo);
        if (_autoFallbackCorruptRaw && _photoErrors.containsKey(photo) && inputPath == photo) {
          final extPath = await _extractEmbeddedJpegFallback(photo);
          if (extPath != null) {
            _embeddedFallbackPaths[photo] = extPath;
            _photoErrors.remove(photo);
            inputPath = extPath;
          }
        }
        final outcome = await _client.exportCombo(
          sourcePath: inputPath,
          outputBasePath: photo,
          preset: preset,
          adjust: _adjust,
          config: _exportCfg,
        );
        if (!mounted) break;
        setState(() {
          _hostStatus = _client.status;
          _exportDone = i + 1;
          if (outcome.skipped) _exportSkipped++;
          _lastExportDir = '${spektraDirName(photo)}${Platform.pathSeparator}${_exportCfg.subfolder}';
        });
        if (outcome.fallbackNote != null) {
          widget.state.log('提示：${outcome.fallbackNote}');
        }
      } catch (e) {
        widget.state.log('导出失败 ${spektraBaseName(photo)} / ${preset.title}：$e');
        if (!mounted) break;
        setState(() {
          _exportDone = i + 1;
          _exportFailed++;
        });
      }
    }

    if (!mounted) return;
    final okCount = _exportDone - _exportSkipped - _exportFailed;
    setState(() {
      _busyExport = false;
      _statusText = _cancelExport
          ? '导出已取消（已完成 $okCount，跳过 $_exportSkipped，失败 $_exportFailed）'
          : '导出完成！新增 $okCount 张 · 跳过已存在 $_exportSkipped · 失败 $_exportFailed';
    });
    widget.state.log(_statusText);
  }

  Future<void> _openInSpektra() async {
    final dir = _prefs.installDir ?? SpektraHostClient.detectInstallDir();
    if (dir == null) {
      setState(() => _statusText = '未找到 Spektra Studio 可执行文件。');
      return;
    }
    final ok = await SpektraHostClient.openInSpektraStudio(dir, filePath: _currentPhoto);
    if (!ok) {
      setState(() => _statusText = '未能启动 Spektra Studio.exe，请检查安装目录。');
    } else {
      widget.state.log('已唤起 Spektra Studio 桌面版');
    }
  }

  Future<void> _openPresetManager() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => _PresetManagerDialog(
        catalog: _catalog,
        allPresets: _allPresets,
        favoriteIds: List<String>.from(_prefs.favoriteIds),
        customPresets: List<SpektraPreset>.from(_prefs.customPresets),
        onChanged: (nextFavs, nextCustoms) {
          setState(() {
            _prefs.favoriteIds = nextFavs;
            _prefs.customPresets = nextCustoms;
            _activePresetIds.retainAll(nextFavs);
            if (_activePresetIds.isEmpty) _activePresetIds.addAll(nextFavs);
            _prefs.save();
          });
          if (_hostStatus.available && _currentPhoto != null) {
            unawaited(_renderCurrentPhotoWall());
          }
        },
        onResetDefaults: () {
          setState(() {
            _prefs.favoriteIds = kDefaultSpektraPresets.map((e) => e.id).toList();
            _activePresetIds
              ..clear()
              ..addAll(_prefs.favoriteIds);
            _prefs.save();
          });
          if (_hostStatus.available && _currentPhoto != null) {
            unawaited(_renderCurrentPhotoWall());
          }
        },
      ),
    );
  }

  Future<void> _openLightbox(String photoPath, int initialPresetIdx) async {
    final presets = _activePresets;
    if (presets.isEmpty) return;
    var idx = initialPresetIdx.clamp(0, presets.length - 1);
    var compareOrig = false;

    await showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.86),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final pr = presets[idx];
          final key = _cacheKey(photoPath, pr.id);
          final img = compareOrig ? _sourceThumbs[photoPath] : _previewCache[key];
          final checked = _checkedCombos[photoPath]?.contains(pr.id) == true;

          return Dialog(
            backgroundColor: HaloColors.surface,
            insetPadding: const EdgeInsets.all(28),
            child: SizedBox(
              width: 980,
              height: 680,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
                    child: Row(
                      children: [
                        GlassBadge(label: pr.categoryLabel, color: HaloColors.tealBright),
                        const SizedBox(width: 8),
                        Text(
                          '${pr.title}  ·  ${spektraBaseName(photoPath)}',
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: HaloColors.ink),
                        ),
                        const Spacer(),
                        GlassCapsule(
                          label: compareOrig ? '正在看原图' : '按住/点击看原图',
                          icon: Icons.compare_rounded,
                          selected: compareOrig,
                          onTap: () => setDlg(() => compareOrig = !compareOrig),
                        ),
                        const SizedBox(width: 8),
                        GlassButton(
                          label: checked ? '已勾选导出' : '勾选导出',
                          icon: checked ? Icons.check_circle_rounded : Icons.circle_outlined,
                          primary: checked,
                          compact: true,
                          onPressed: () {
                            _toggleCombo(photoPath, pr.id);
                            setDlg(() {});
                          },
                        ),
                        const SizedBox(width: 8),
                        IconButton(
                          icon: Icon(Icons.close_rounded, color: HaloColors.inkSecondary, size: 18),
                          onPressed: () => Navigator.of(ctx).pop(),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: HaloColors.hairline),
                  Expanded(
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: Container(
                            color: HaloColors.wellDark,
                            alignment: Alignment.center,
                            child: img != null
                                ? RawImage(image: img, fit: BoxFit.contain)
                                : Text('该组合尚未生成预览', style: TextStyle(color: HaloColors.inkMuted)),
                          ),
                        ),
                        if (idx > 0)
                          Positioned(
                            left: 14,
                            top: 0,
                            bottom: 0,
                            child: Center(
                              child: IconButton.filledTonal(
                                icon: const Icon(Icons.chevron_left_rounded),
                                onPressed: () => setDlg(() => idx--),
                              ),
                            ),
                          ),
                        if (idx < presets.length - 1)
                          Positioned(
                            right: 14,
                            top: 0,
                            bottom: 0,
                            child: Center(
                              child: IconButton.filledTonal(
                                icon: const Icon(Icons.chevron_right_rounded),
                                onPressed: () => setDlg(() => idx++),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: HaloColors.hairline),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    child: Row(
                      children: [
                        Text(pr.subtitle, style: TextStyle(fontSize: 12, color: HaloColors.inkSecondary)),
                        const Spacer(),
                        GlassButton(
                          label: '在 Spektra Studio 中深调',
                          icon: Icons.open_in_new_rounded,
                          compact: true,
                          onPressed: _openInSpektra,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    // 专业单图精调模式由 ColorGradingWorkbench 自行处理快捷键，避免对比墙拦截
    if (_proSingleMode) return KeyEventResult.ignored;
    if (event is KeyDownEvent) {
      if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
          event.logicalKey == LogicalKeyboardKey.arrowUp) {
        _selectPhoto(_selectedIdx - 1);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowRight ||
          event.logicalKey == LogicalKeyboardKey.arrowDown) {
        _selectPhoto(_selectedIdx + 1);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.space) {
        setState(() => _showOriginal = true);
        return KeyEventResult.handled;
      }
    } else if (event is KeyUpEvent && event.logicalKey == LogicalKeyboardKey.space) {
      setState(() => _showOriginal = false);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final incoming = widget.state.consumePendingFilmDevelopPaths();
    if (incoming.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _appendPhotos(incoming, jumpToFirst: true);
      });
    }

    final favs = _favoritePresets;
    final active = _activePresets;
    final checkedTotal = _totalCheckedCombos;
    final matrixTotal = _photos.length * active.length;

    return Focus(
      focusNode: _focusNode,
      autofocus: false,
      onKeyEvent: _handleKey,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildHeader(checkedTotal),
            const SizedBox(height: 8),
            if (_proSingleMode)
              Expanded(
                child: ColorGradingWorkbench(
                  state: widget.state,
                  photos: List<String>.unmodifiable(_photos),
                  selectedIdx: _selectedIdx,
                  onSelectPhoto: (idx) => setState(() => _selectedIdx = idx),
                  onImportFiles: _pickFiles,
                  onImportFolder: _pickFolder,
                  onRemovePhoto: (path) {
                    final idx = _photos.indexOf(path);
                    if (idx >= 0) _removePhoto(idx);
                  },
                  onSendToPortrait: (paths) {
                    widget.state.sendPhotosToPortraitDarkroom(paths);
                  },
                ),
              )
            else if (!_initializing && !_hostStatus.available)
              Expanded(child: _buildEngineMissingState())
            else ...[
              _buildControlBar(favs, active, checkedTotal, matrixTotal),
              const SizedBox(height: 10),
              if (_busyPreview || _busyExport) _buildProgressStrip(),
              Expanded(
                child: _photos.isEmpty
                    ? _buildEmptyPhotosState()
                    : Row(
                        children: [
                          _buildPhotoQueueRail(),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _matrixMode
                                ? _buildMatrixView(active)
                                : _buildWallView(active),
                          ),
                        ],
                      ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(int checkedTotal) {
    final badgeColor = !_hostStatus.available
        ? HaloColors.warn
        : (_hostStatus.isCpu ? HaloColors.warmCaustic : HaloColors.ok);
    return Row(
      children: [
        Text(
          '色彩管理',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: HaloColors.ink),
        ),
        const SizedBox(width: 10),
        Container(
          padding: const EdgeInsets.all(2.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: HaloColors.surfaceSunken,
            border: Border.all(color: HaloColors.hairline),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              GlassCapsule(
                key: const ValueKey('color_mode_pro'),
                label: '专业单图精调',
                icon: Icons.tune_rounded,
                selected: _proSingleMode,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                onTap: () => setState(() => _proSingleMode = true),
              ),
              const SizedBox(width: 3),
              GlassCapsule(
                key: const ValueKey('color_mode_wall'),
                label: '胶片对比墙',
                icon: Icons.view_module_rounded,
                selected: !_proSingleMode,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                onTap: () => setState(() => _proSingleMode = false),
              ),
            ],
          ),
        ),
        if (!_proSingleMode) ...[
          const SizedBox(width: 8),
          Tooltip(
            message: _hostStatus.fallbackNote ?? (_hostStatus.installDir ?? '点击右侧重选目录'),
            child: GlassBadge(label: _hostStatus.badgeText, color: badgeColor, dot: true),
          ),
        ],
        const Spacer(),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            GlassButton(
              label: '导入照片',
              icon: Icons.add_photo_alternate_outlined,
              primary: _photos.isEmpty,
              compact: true,
              onPressed: _busyExport ? null : _pickFiles,
            ),
            GlassButton(
              label: '选文件夹',
              icon: Icons.folder_open_outlined,
              compact: true,
              onPressed: _busyExport ? null : _pickFolder,
            ),
            if (!_proSingleMode) ...[
              GlassButton(
                label: '在 Spektra 中打开',
                icon: Icons.open_in_new_rounded,
                compact: true,
                onPressed: _hostStatus.available ? _openInSpektra : null,
              ),
              Tooltip(
                message: '重新指定本机 Spektra Studio 安装路径',
                child: IconButton(
                  icon: Icon(Icons.settings_outlined, size: 17, color: HaloColors.inkSecondary),
                  onPressed: _pickSpektraDir,
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildControlBar(
    List<SpektraPreset> favs,
    List<SpektraPreset> active,
    int checkedTotal,
    int matrixTotal,
  ) {
    return LiquidGlassPanel(
      radius: 12,
      interactive: false,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 第一行：我的常用胶片预设（点击启用/停用本次对比墙）
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('常用预设', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: HaloColors.inkSecondary)),
              for (final p in favs)
                GlassCapsule(
                  label: p.title,
                  selected: _activePresetIds.contains(p.id),
                  accent: p.isMonochrome
                      ? HaloColors.ink
                      : (p.isPositive ? HaloColors.skyGlow : HaloColors.tealBright),
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  onTap: () {
                    setState(() {
                      if (_activePresetIds.contains(p.id)) {
                        if (_activePresetIds.length > 1) _activePresetIds.remove(p.id);
                      } else {
                        _activePresetIds.add(p.id);
                      }
                    });
                    if (_hostStatus.available && _currentPhoto != null) {
                      unawaited(_renderCurrentPhotoWall());
                    }
                  },
                ),
              GlassCapsule(
                label: '+ 管理 (${_allPresets.length})',
                icon: Icons.star_outline_rounded,
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                onTap: _openPresetManager,
              ),
            ],
          ),
          const SizedBox(height: 9),
          Divider(height: 1, color: HaloColors.hairline),
          const SizedBox(height: 8),
          // 第二行：极简 4 项滑块 + 导出规格 + 操作按钮
          Wrap(
            spacing: 14,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _MiniSlider(
                label: '曝光',
                valueText: '${_adjust.exposureEv >= 0 ? '+' : ''}${_adjust.exposureEv.toStringAsFixed(1)} EV',
                value: _adjust.exposureEv,
                min: -2.0,
                max: 2.0,
                onChanged: (v) => _onAdjustChanged(_adjust.copyWith(exposureEv: v)),
              ),
              _MiniSlider(
                label: '冷暖',
                valueText: '${_adjust.warmth >= 0 ? '+' : ''}${_adjust.warmth.round()}',
                value: _adjust.warmth,
                min: -50,
                max: 50,
                onChanged: (v) => _onAdjustChanged(_adjust.copyWith(warmth: v)),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('颗粒', style: TextStyle(fontSize: 11.5, color: HaloColors.inkSecondary)),
                  const SizedBox(width: 6),
                  for (final lv in SpektraGrainLevel.values)
                    Padding(
                      padding: const EdgeInsets.only(right: 3),
                      child: GlassCapsule(
                        label: lv.label,
                        selected: _adjust.grainLevel == lv,
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        onTap: () => _onAdjustChanged(_adjust.copyWith(grainLevel: lv)),
                      ),
                    ),
                ],
              ),
              GlassCapsule(
                label: '卤晕',
                icon: _adjust.halationEnabled ? Icons.flare_rounded : Icons.blur_off_rounded,
                selected: _adjust.halationEnabled,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                onTap: () => _onAdjustChanged(_adjust.copyWith(halationEnabled: !_adjust.halationEnabled)),
              ),
              if (!_adjust.isDefault)
                InkWell(
                  onTap: () => _onAdjustChanged(const SpektraSimpleAdjust()),
                  child: Text('重置', style: TextStyle(fontSize: 11.5, color: HaloColors.tealBright)),
                ),
              // 导出规格与组织
              _DropdownPill<SpektraExportPreset>(
                value: _exportCfg.preset,
                items: SpektraExportPreset.values,
                labelOf: (p) => '${p.label} · ${p.detail}',
                onChanged: (v) => setState(() => _exportCfg = _exportCfg.copyWith(preset: v)),
              ),
              _DropdownPill<SpektraOutputLayout>(
                value: _exportCfg.layout,
                items: SpektraOutputLayout.values,
                labelOf: (l) => '目录：${l.label}',
                onChanged: (v) => setState(() => _exportCfg = _exportCfg.copyWith(layout: v)),
              ),
              GlassCapsule(
                label: _matrixMode ? '矩阵总览' : '单张对比墙',
                icon: _matrixMode ? Icons.grid_on_rounded : Icons.view_module_rounded,
                selected: _matrixMode,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                onTap: () => setState(() => _matrixMode = !_matrixMode),
              ),
              GlassButton(
                label: _busyExport ? '导出中…' : '导出已选 ($checkedTotal)',
                icon: Icons.download_rounded,
                primary: checkedTotal > 0 && !_busyExport,
                compact: true,
                onPressed: _busyExport || checkedTotal == 0
                    ? null
                    : () => _startExport(exportAllMatrix: false),
              ),
              GlassButton(
                label: '直接全量导出 ($matrixTotal)',
                compact: true,
                onPressed: _busyExport || _photos.isEmpty
                    ? null
                    : () => _startExport(exportAllMatrix: true),
              ),
              if (_lastExportDir != null)
                GlassButton(
                  label: '打开输出',
                  icon: Icons.folder_outlined,
                  compact: true,
                  onPressed: () => SpektraHostClient.revealInExplorer(_lastExportDir!),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildProgressStrip() {
    final total = _busyExport ? _exportTotal : _previewTotal;
    final done = _busyExport ? _exportDone : _previewDone;
    final ratio = total <= 0 ? 0.0 : (done / total).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: ratio, minHeight: 5),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            '$done / $total',
            style: TextStyle(fontSize: 11, fontFamily: 'JetBrainsMono', color: HaloColors.inkSecondary),
          ),
          const SizedBox(width: 8),
          GlassButton(
            label: '取消',
            danger: true,
            compact: true,
            onPressed: () {
              setState(() {
                if (_busyExport) _cancelExport = true;
                if (_busyPreview) _cancelPreview = true;
              });
            },
          ),
        ],
      ),
    );
  }

  Widget _buildPhotoQueueRail() {
    return SizedBox(
      width: 212,
      child: LiquidGlassPanel(
        radius: 12,
        interactive: false,
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 2, 4, 6),
              child: Row(
                children: [
                  Text('照片队列 (${_photos.length})', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: HaloColors.ink)),
                  const Spacer(),
                  InkWell(
                    onTap: _busyExport
                        ? null
                        : () => setState(() {
                              _photos.clear();
                              _checkedCombos.clear();
                              _selectedIdx = 0;
                            }),
                    child: Text('清空', style: TextStyle(fontSize: 11, color: HaloColors.inkMuted)),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView.separated(
                itemCount: _photos.length,
                separatorBuilder: (_, __) => const SizedBox(height: 5),
                itemBuilder: (_, i) {
                  final path = _photos[i];
                  final selected = i == _selectedIdx;
                  final ext = spektraFileExt(path).toUpperCase();
                  final isRaw = isSpektraRawPath(path);
                  final hasFallback = _embeddedFallbackPaths.containsKey(path);
                  final hasError = _photoErrors.containsKey(path);
                  final checkedCnt = _checkedCombos[path]?.length ?? 0;
                  final thumb = _sourceThumbs[path];
                  return InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _selectPhoto(i),
                    child: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        color: selected ? HaloColors.navActive : HaloColors.surfaceSunken,
                        border: Border.all(
                          color: selected ? HaloColors.tealBright.withValues(alpha: 0.65) : HaloColors.hairline,
                        ),
                      ),
                      child: Row(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(5),
                            child: SizedBox(
                              width: 44,
                              height: 36,
                              child: thumb != null
                                  ? RawImage(image: thumb, fit: BoxFit.cover)
                                  : Container(
                                      color: HaloColors.wellDark,
                                      alignment: Alignment.center,
                                      child: Icon(Icons.image_outlined, size: 16, color: HaloColors.inkMuted),
                                    ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  spektraBaseName(path),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: HaloColors.ink),
                                ),
                                const SizedBox(height: 2),
                                Row(
                                  children: [
                                    Text(
                                      hasFallback ? '内嵌JPG' : (hasError ? 'RAW损坏' : ext),
                                      style: TextStyle(
                                        fontSize: 9.5,
                                        fontFamily: 'JetBrainsMono',
                                        color: hasError
                                            ? HaloColors.danger
                                            : (hasFallback
                                                ? HaloColors.warn
                                                : (isRaw ? HaloColors.tealBright : HaloColors.inkMuted)),
                                      ),
                                    ),
                                    if (checkedCnt > 0) ...[
                                      const SizedBox(width: 6),
                                      Text(
                                        '✓ $checkedCnt',
                                        style: TextStyle(
                                          fontSize: 9.5,
                                          fontFamily: 'JetBrainsMono',
                                          fontWeight: FontWeight.w600,
                                          color: HaloColors.ok,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                          InkWell(
                            onTap: () => _removePhoto(i),
                            child: Icon(Icons.close_rounded, size: 14, color: HaloColors.inkMuted),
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
      ),
    );
  }

  Widget _buildWallView(List<SpektraPreset> active) {
    final photo = _currentPhoto;
    if (photo == null) return _buildEmptyPhotosState();
    final photoChecks = _checkedCombos[photo] ?? const <String>{};

    return LiquidGlassPanel(
      radius: 12,
      interactive: false,
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                spektraBaseName(photo),
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: HaloColors.ink),
              ),
              const SizedBox(width: 8),
              GlassBadge(label: '本张已勾 ${photoChecks.length}/${active.length}', color: photoChecks.isNotEmpty ? HaloColors.ok : null),
              const Spacer(),
              Text('←/→ 翻片 · 空格看原图', style: TextStyle(fontSize: 11, color: HaloColors.inkMuted)),
              const SizedBox(width: 10),
              GlassButton(
                label: _showOriginal ? '松开回胶片' : '看原图',
                icon: Icons.compare_rounded,
                compact: true,
                onPressed: () => setState(() => _showOriginal = !_showOriginal),
              ),
              const SizedBox(width: 6),
              GlassButton(
                label: '全选本张',
                compact: true,
                onPressed: () => _selectAllForCurrentPhoto(true),
              ),
              const SizedBox(width: 6),
              GlassButton(
                label: '应用到全部',
                compact: true,
                onPressed: photoChecks.isEmpty ? null : _applyCurrentSelectionToAllPhotos,
              ),
              const SizedBox(width: 6),
              GlassButton(
                label: '清空本张',
                compact: true,
                onPressed: photoChecks.isEmpty ? null : () => _selectAllForCurrentPhoto(false),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_photoErrors.containsKey(photo))
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                color: HaloColors.warn.withValues(alpha: 0.12),
                border: Border.all(color: HaloColors.warn.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded, size: 17, color: HaloColors.warn),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '该 RAW 像素流无法解码（LibRaw 报错数据损坏），已跳过其余预设避免重复等待。',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: HaloColors.ink),
                        ),
                        Text(
                          _photoErrors[photo]!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 10.5, fontFamily: 'JetBrainsMono', color: HaloColors.inkSecondary),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  if (isSpektraRawPath(photo)) ...[
                    GlassButton(
                      label: '本张改用内嵌预览',
                      compact: true,
                      primary: true,
                      onPressed: () => _useEmbeddedFallbackForPhoto(photo),
                    ),
                    const SizedBox(width: 6),
                    GlassButton(
                      label: '整批自动回退',
                      compact: true,
                      onPressed: () => _useEmbeddedFallbackForPhoto(photo, enableForBatch: true),
                    ),
                  ],
                ],
              ),
            ),
          Expanded(
            child: LayoutBuilder(
              builder: (_, box) {
                final cols = box.maxWidth > 1120 ? 5 : (box.maxWidth > 820 ? 4 : (box.maxWidth > 580 ? 3 : 2));
                return GridView.builder(
                  itemCount: active.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 0.92,
                  ),
                  itemBuilder: (_, idx) {
                    final pr = active[idx];
                    final key = _cacheKey(photo, pr.id);
                    final img = _showOriginal ? _sourceThumbs[photo] : _previewCache[key];
                    final loading = _renderingKeys.contains(key);
                    final comboErr = _comboErrors[key] ?? _photoErrors[photo];
                    final checked = photoChecks.contains(pr.id);

                    return Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        color: HaloColors.surfaceSunken,
                        border: Border.all(
                          color: checked ? HaloColors.tealBright : HaloColors.hairline,
                          width: checked ? 1.6 : 1.0,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: Stack(
                              children: [
                                Positioned.fill(
                                  child: InkWell(
                                    onTap: () => _openLightbox(photo, idx),
                                    child: ClipRRect(
                                      borderRadius: const BorderRadius.vertical(top: Radius.circular(9)),
                                      child: Container(
                                        color: HaloColors.wellDark,
                                        alignment: Alignment.center,
                                        child: img != null
                                            ? RawImage(image: img, fit: BoxFit.contain)
                                            : (loading
                                                ? const SizedBox(
                                                    width: 20,
                                                    height: 20,
                                                    child: CircularProgressIndicator(strokeWidth: 2),
                                                  )
                                                : (comboErr != null
                                                    ? Tooltip(
                                                        message: comboErr,
                                                        child: Column(
                                                          mainAxisSize: MainAxisSize.min,
                                                          children: [
                                                            Icon(Icons.error_outline_rounded,
                                                                color: HaloColors.danger, size: 22),
                                                            const SizedBox(height: 4),
                                                            Text(
                                                              'RAW 解码失败',
                                                              style: TextStyle(fontSize: 10, color: HaloColors.danger),
                                                            ),
                                                          ],
                                                        ),
                                                      )
                                                    : Icon(Icons.photo_outlined,
                                                        color: HaloColors.inkMuted, size: 24))),
                                      ),
                                    ),
                                  ),
                                ),
                                Positioned(
                                  top: 6,
                                  right: 6,
                                  child: InkWell(
                                    onTap: () => _toggleCombo(photo, pr.id),
                                    child: Container(
                                      width: 24,
                                      height: 24,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: checked
                                            ? HaloColors.teal
                                            : Colors.black.withValues(alpha: 0.55),
                                        border: Border.all(
                                          color: checked ? HaloColors.tealBright : Colors.white54,
                                        ),
                                      ),
                                      child: checked
                                          ? Icon(Icons.check_rounded, size: 15, color: HaloColors.onPrimary)
                                          : null,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          InkWell(
                            onTap: () => _toggleCombo(photo, pr.id),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(8, 6, 8, 7),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          pr.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: HaloColors.ink),
                                        ),
                                        Text(
                                          pr.subtitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(fontSize: 10, color: HaloColors.inkMuted),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Text(
                                    pr.categoryLabel,
                                    style: TextStyle(fontSize: 9.5, color: HaloColors.inkSecondary),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMatrixView(List<SpektraPreset> active) {
    return LiquidGlassPanel(
      radius: 12,
      interactive: false,
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '全量矩阵总览（${_photos.length} 张 × ${active.length} 套）',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: HaloColors.ink),
              ),
              const Spacer(),
              GlassButton(
                label: '批量生成全部预览',
                icon: Icons.auto_awesome_motion_rounded,
                primary: !_busyPreview,
                compact: true,
                onPressed: _busyPreview || _busyExport ? null : _renderAllMatrixPreviews,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SingleChildScrollView(
                child: DataTable(
                  headingRowHeight: 36,
                  dataRowMinHeight: 74,
                  dataRowMaxHeight: 78,
                  columnSpacing: 10,
                  horizontalMargin: 8,
                  columns: [
                    DataColumn(label: Text('原片', style: TextStyle(fontSize: 11.5, color: HaloColors.inkSecondary))),
                    for (final pr in active)
                      DataColumn(
                        label: Text(
                          pr.title,
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: HaloColors.ink),
                        ),
                      ),
                  ],
                  rows: [
                    for (var r = 0; r < _photos.length; r++)
                      DataRow(
                        cells: [
                          DataCell(
                            SizedBox(
                              width: 110,
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    spektraBaseName(_photos[r]),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: HaloColors.ink),
                                  ),
                                  Text(
                                    spektraFileExt(_photos[r]).toUpperCase(),
                                    style: TextStyle(fontSize: 9.5, fontFamily: 'JetBrainsMono', color: HaloColors.inkMuted),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          for (var c = 0; c < active.length; c++)
                            DataCell(
                              _buildMatrixCell(_photos[r], active[c], c),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMatrixCell(String photo, SpektraPreset pr, int presetIdx) {
    final key = _cacheKey(photo, pr.id);
    final img = _previewCache[key];
    final checked = _checkedCombos[photo]?.contains(pr.id) == true;
    final loading = _renderingKeys.contains(key);

    return InkWell(
      onTap: () => _toggleCombo(photo, pr.id),
      onDoubleTap: () => _openLightbox(photo, presetIdx),
      child: Container(
        width: 88,
        height: 64,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6),
          color: HaloColors.wellDark,
          border: Border.all(
            color: checked ? HaloColors.tealBright : HaloColors.hairline,
            width: checked ? 1.8 : 1.0,
          ),
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(5),
                child: img != null
                    ? RawImage(image: img, fit: BoxFit.cover)
                    : Center(
                        child: loading
                            ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 1.6))
                            : Text('待生成', style: TextStyle(fontSize: 9.5, color: HaloColors.inkMuted)),
                      ),
              ),
            ),
            if (checked)
              Positioned(
                top: 3,
                right: 3,
                child: Container(
                  width: 16,
                  height: 16,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: HaloColors.teal),
                  child: Icon(Icons.check_rounded, size: 11, color: HaloColors.onPrimary),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyPhotosState() {
    return LiquidGlassPanel(
      radius: 12,
      interactive: false,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.filter_vintage_outlined, size: 42, color: HaloColors.tealBright),
            const SizedBox(height: 12),
            Text(
              '导入 RAW 或照片，一屏对比 10 套物理光谱胶片',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: HaloColors.ink),
            ),
            const SizedBox(height: 6),
            Text(
              '支持 NEF / ARW / CR3 / DNG / RAF / JPG / TIFF · 也可以在「传图归档」或「暗房筛图」中一键送过来',
              style: TextStyle(fontSize: 12, color: HaloColors.inkSecondary),
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                GlassButton(
                  label: '导入照片',
                  icon: Icons.add_photo_alternate_outlined,
                  primary: true,
                  onPressed: _pickFiles,
                ),
                const SizedBox(width: 10),
                GlassButton(
                  label: '选择文件夹',
                  icon: Icons.folder_open_outlined,
                  onPressed: _pickFolder,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEngineMissingState() {
    return LiquidGlassPanel(
      radius: 12,
      interactive: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.extension_off_outlined, size: 42, color: HaloColors.warn),
              const SizedBox(height: 12),
              Text(
                '尚未连接到本机 Spektra Studio 引擎',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: HaloColors.ink),
              ),
              const SizedBox(height: 8),
              Text(
                _hostStatus.error ?? '请选择包含 spektralab-host.exe 与 host\\engine 的 Spektra Studio 安装目录。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, height: 1.5, color: HaloColors.inkSecondary),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  GlassButton(
                    label: '选择安装目录',
                    icon: Icons.folder_open_outlined,
                    primary: true,
                    onPressed: _pickSpektraDir,
                  ),
                  const SizedBox(width: 10),
                  GlassButton(
                    label: '重新检测',
                    icon: Icons.refresh_rounded,
                    onPressed: () => _initEngine(),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniSlider extends StatelessWidget {
  const _MiniSlider({
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyle(fontSize: 11.5, color: HaloColors.inkSecondary)),
        SizedBox(
          width: 96,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2.5,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
            ),
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              onChanged: onChanged,
            ),
          ),
        ),
        SizedBox(
          width: 52,
          child: Text(
            valueText,
            style: TextStyle(fontSize: 10.5, fontFamily: 'JetBrainsMono', color: HaloColors.ink),
          ),
        ),
      ],
    );
  }
}

class _DropdownPill<T> extends StatelessWidget {
  const _DropdownPill({
    required this.value,
    required this.items,
    required this.labelOf,
    required this.onChanged,
  });

  final T value;
  final List<T> items;
  final String Function(T) labelOf;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(7),
        color: HaloColors.surfaceSunken,
        border: Border.all(color: HaloColors.hairline),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          dropdownColor: HaloColors.popupBg,
          iconSize: 15,
          isDense: true,
          style: TextStyle(fontSize: 11.5, color: HaloColors.ink),
          items: [
            for (final it in items)
              DropdownMenuItem<T>(value: it, child: Text(labelOf(it))),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }
}

class _PresetManagerDialog extends StatefulWidget {
  const _PresetManagerDialog({
    required this.catalog,
    required this.allPresets,
    required this.favoriteIds,
    required this.customPresets,
    required this.onChanged,
    required this.onResetDefaults,
  });

  final List<SpektraStock> catalog;
  final List<SpektraPreset> allPresets;
  final List<String> favoriteIds;
  final List<SpektraPreset> customPresets;
  final void Function(List<String> favIds, List<SpektraPreset> customs) onChanged;
  final VoidCallback onResetDefaults;

  @override
  State<_PresetManagerDialog> createState() => _PresetManagerDialogState();
}

class _PresetManagerDialogState extends State<_PresetManagerDialog> {
  final TextEditingController _search = TextEditingController();
  late List<String> _favs;
  late List<SpektraPreset> _customs;
  String _filter = 'ALL';

  @override
  void initState() {
    super.initState();
    _favs = List<String>.from(widget.favoriteIds);
    _customs = List<SpektraPreset>.from(widget.customPresets);
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _toggleFav(String id) {
    setState(() {
      if (_favs.contains(id)) {
        if (_favs.length > 1) _favs.remove(id);
      } else {
        _favs.add(id);
      }
    });
    widget.onChanged(List<String>.from(_favs), List<SpektraPreset>.from(_customs));
  }

  void _toggleStockAsFavorite(SpektraStock st) {
    final existing = _customs.where((p) => p.filmStock == st.id).firstOrNull;
    if (existing != null) {
      _toggleFav(existing.id);
      return;
    }
    final id = 'cust_${st.id}';
    final preset = SpektraPreset(
      id: id,
      title: st.name,
      subtitle: st.isPositive ? '反转正片 · 材料档案' : '胶片档案 · 默认配对相纸',
      filmStock: st.id,
      printStock: st.isPositive ? '' : (st.targetPrint ?? ''),
      isPositive: st.isPositive,
      isMonochrome: st.monochrome,
      noAntihalationLayer: st.noAntihalationLayer,
      source: '档案',
    );
    setState(() {
      _customs.add(preset);
      if (!_favs.contains(id)) _favs.add(id);
    });
    widget.onChanged(List<String>.from(_favs), List<SpektraPreset>.from(_customs));
  }

  @override
  Widget build(BuildContext context) {
    final q = _search.text.trim().toLowerCase();
    final filmStocks = widget.catalog.where((s) => s.isFilm).where((s) {
      if (_filter == 'POS' && !s.isPositive) return false;
      if (_filter == 'BW' && !s.monochrome) return false;
      if (_filter == 'NEG' && (s.isPositive || s.monochrome)) return false;
      if (q.isEmpty) return true;
      return s.name.toLowerCase().contains(q) || s.id.toLowerCase().contains(q);
    }).toList();

    final builtinAndSpk = widget.allPresets.where((p) {
      if (p.source == '档案') return false;
      if (q.isEmpty) return true;
      return p.title.toLowerCase().contains(q) ||
          p.subtitle.toLowerCase().contains(q) ||
          p.filmStock.toLowerCase().contains(q);
    }).toList();

    return Dialog(
      backgroundColor: HaloColors.surface,
      child: SizedBox(
        width: 720,
        height: 580,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 14, 10),
              child: Row(
                children: [
                  Text('管理常用胶片预设（已星标 ${_favs.length} 套）',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: HaloColors.ink)),
                  const Spacer(),
                  GlassButton(
                    label: '恢复默认 10 套',
                    compact: true,
                    onPressed: () {
                      widget.onResetDefaults();
                      setState(() => _favs = kDefaultSpektraPresets.map((e) => e.id).toList());
                    },
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    icon: Icon(Icons.close_rounded, color: HaloColors.inkSecondary, size: 18),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        hintText: '搜索胶片名（如 Portra、Velvia、Tri-X、Cinestill）…',
                        prefixIcon: Icon(Icons.search_rounded, size: 17),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  for (final (k, label) in const [('ALL', '全部'), ('NEG', '彩负'), ('POS', '正片'), ('BW', '黑白')])
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: GlassCapsule(
                        label: label,
                        selected: _filter == k,
                        onTap: () => setState(() => _filter = k),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Divider(height: 1, color: HaloColors.hairline),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(14),
                children: [
                  if (builtinAndSpk.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.only(left: 4, bottom: 6),
                      child: Text('精选预设与 Spektra 同步配方',
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: HaloColors.inkSecondary)),
                    ),
                    for (final p in builtinAndSpk)
                      ListTile(
                        dense: true,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        title: Text(p.title, style: TextStyle(fontSize: 13, color: HaloColors.ink)),
                        subtitle: Text('${p.subtitle} · 来源：${p.source}',
                            style: TextStyle(fontSize: 11, color: HaloColors.inkMuted)),
                        trailing: IconButton(
                          icon: Icon(
                            _favs.contains(p.id) ? Icons.star_rounded : Icons.star_outline_rounded,
                            color: _favs.contains(p.id) ? HaloColors.warn : HaloColors.inkMuted,
                          ),
                          onPressed: () => _toggleFav(p.id),
                        ),
                      ),
                    const SizedBox(height: 10),
                  ],
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 6),
                    child: Text('本机 Spektra 全部胶片档案 (${filmStocks.length})',
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: HaloColors.inkSecondary)),
                  ),
                  for (final st in filmStocks)
                    Builder(
                      builder: (_) {
                        final customId = _customs.where((p) => p.filmStock == st.id).firstOrNull?.id;
                        final starred = customId != null && _favs.contains(customId);
                        return ListTile(
                          dense: true,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          title: Text(st.name, style: TextStyle(fontSize: 12.5, color: HaloColors.ink)),
                          subtitle: Text(
                            '${st.isPositive ? '反转正片' : (st.monochrome ? '黑白负片' : '彩色负片')}'
                            '${st.targetPrint != null ? ' · 默认相纸 ${st.targetPrint}' : ''}',
                            style: TextStyle(fontSize: 10.5, color: HaloColors.inkMuted),
                          ),
                          trailing: IconButton(
                            icon: Icon(
                              starred ? Icons.star_rounded : Icons.star_outline_rounded,
                              color: starred ? HaloColors.warn : HaloColors.inkMuted,
                            ),
                            onPressed: () => _toggleStockAsFavorite(st),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
