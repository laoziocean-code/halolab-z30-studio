import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/ai_color_recipe.dart';
import '../core/ai_color_service.dart';
import '../core/native_core.dart';
import '../core/portrait_engine_client.dart';
import '../core/studio_state.dart';
import '../core/theme.dart';
import '../widgets/ai_color_sheet.dart';
import '../widgets/ai_hub_dialog.dart';
import '../widgets/liquid_glass.dart';
import 'color_grading_curve.dart';
import 'color_grading_presets.dart';
import 'color_grading_state.dart';
import 'color_grading_widgets.dart';

/// Professional Lightroom-style Color Grading + Film Character workbench.
/// Modularized across:
/// - `color_grading_presets.dart` (40 presets, Linear-Light engine, Auto Tone/WB, Presence, Geometry)
/// - `color_grading_state.dart` (ColorGradeState, Sidecar persistence, Curves & Mask pixel ops, Isolates)
/// - `color_grading_curve.dart` (Interactive 4-channel Tone Curve editor)
/// - `color_grading_widgets.dart` (Thumbnail cards, detail banner, color wheels, handoff card)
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
  final FocusNode _focusNode = FocusNode();
  final Map<String, ColorGradeState> _grades = {};
  final Set<String> _loadedSidecarPaths = {};
  final Map<String, List<ColorGradeState>> _undoStacks = {};
  final Map<String, List<ColorGradeState>> _redoStacks = {};
  final Map<String, LoadedImage> _decodedCache = {};
  final Map<String, ui.Image> _queueThumbs = {};
  final Map<String, String> _cubeTextCache = {};

  /// Bounded thumbnail worker pool (max 2 concurrent Isolates to avoid CPU spikes)
  final Map<String, ui.Image> _presetThumbs = {};
  final Set<String> _thumbInflight = {};
  int _thumbEpoch = 0;
  int _thumbWorkersActive = 0;
  static const int _maxThumbWorkers = 2;
  final List<({int epoch, String key, LrColorPreset? lr, FilmLutItem? film, ({Uint8List rgba, int width, int height}) thumb})>
      _thumbQueue = [];
  String? _thumbPhotoPath;
  String _thumbGeomSig = '0|false|false';

  List<FilmLutItem> _filmLuts = const [];
  List<AiColorRecipe> _savedRecipes = const [];
  List<LrColorPreset> _customPresets = [];
  Set<String> _favoritePresetIds = {};

  // Presets tab state
  String _presetSubMode = 'lr'; // lr | film | mine
  String _lrCategory = '全部';
  String _lrSearch = '';
  String _filmCategory = 'all';
  String _filmSearch = '';
  int _filmDisplayLimit = 24;
  String? _hoveredPresetKind;
  LrColorPreset? _hoveredLrPreset;
  FilmLutItem? _hoveredFilmLut;
  Timer? _hoverDebounce;
  Timer? _sidecarDebounce;

  // Mask state
  bool _previewMaskOverlay = false;
  bool _detectingSubject = false;
  String? _maskStatus;

  String _activeTab = 'presets'; // presets | basic | curve | mask | crop | hsl | grading | film | ai
  int _selectedHslBand = 0;
  int _selectedGradeZone = 0;
  String? _cropDragHandle;
  Offset? _cropDragPrevNorm;

  String _viewMode = 'effect';
  double _splitPos = 0.5;
  bool _holdBefore = false;
  bool _queueCollapsed = false;
  String? _loadedPath;

  ColorGradeState? _clipboardGrade;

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

  ColorGradeState get _grade {
    final p = _currentPath;
    if (p == null) return const ColorGradeState();
    return _grades[p] ?? const ColorGradeState();
  }

  List<LrColorPreset> get _allLrPresets => [..._customPresets, ...kBuiltInLrPresets];

  List<String> get _modifiedPhotoPaths =>
      widget.photos.where((p) => _grades[p]?.isIdentity == false).toList();

  List<ColorGradeState> get _undoList => _currentPath == null ? const [] : (_undoStacks[_currentPath!] ?? const []);
  List<ColorGradeState> get _redoList => _currentPath == null ? const [] : (_redoStacks[_currentPath!] ?? const []);

  @override
  void initState() {
    super.initState();
    final prefs = LrPresetStore.load();
    _customPresets = prefs.customPresets;
    _favoritePresetIds = prefs.favorites;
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
    _hoverDebounce?.cancel();
    _sidecarDebounce?.cancel();
    _focusNode.dispose();
    _originalImg?.dispose();
    _gradedImg?.dispose();
    for (final img in _presetThumbs.values) {
      img.dispose();
    }
    _presetThumbs.clear();
    for (final img in _queueThumbs.values) {
      img.dispose();
    }
    _queueThumbs.clear();
    super.dispose();
  }

  void _savePresetPrefs() =>
      LrPresetStore.save(customPresets: _customPresets, favorites: _favoritePresetIds);

  void _toggleFavorite(String id) {
    setState(() {
      if (!_favoritePresetIds.remove(id)) _favoritePresetIds.add(id);
    });
    _savePresetPrefs();
  }

  void _scheduleSidecarSave(String path, ColorGradeState state) {
    _sidecarDebounce?.cancel();
    _sidecarDebounce = Timer(const Duration(milliseconds: 350), () {
      ColorGradeSidecarStore.save(path, state);
    });
  }

  void _hydrateSidecarIfNeeded(String path) {
    if (_loadedSidecarPaths.contains(path)) return;
    _loadedSidecarPaths.add(path);
    if (_grades.containsKey(path)) return;
    final saved = ColorGradeSidecarStore.load(path);
    if (saved != null && !saved.isIdentity) {
      _grades[path] = saved;
    }
  }

  Future<void> _loadCatalogs() async {
    final items = <FilmLutItem>[];
    try {
      final raw = await rootBundle.loadString('assets/presets_library/library_manifest.json');
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      for (final m in (decoded['presets'] as List? ?? const [])) {
        if (m is! Map) continue;
        if (m['kind'] == 'np3_1kb') continue;
        final rel = (m['rel_path']?.toString() ?? '').replaceAll('\\', '/');
        if (!rel.toLowerCase().endsWith('.cube')) continue;
        items.add(FilmLutItem(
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
        FilmLutItem(id: 'k2383', title: 'Kodak 2383 电影胶片', category: 'cinema', assetPath: 'assets/presets/video_lut/07_sdr_kodak_2383.cube'),
        FilmLutItem(id: 'fuji_c', title: 'Fuji Classic 胶片', category: 'vintage', assetPath: 'assets/presets/video_lut/08_sdr_fuji_classic.cube'),
        FilmLutItem(id: 'jp_clean', title: '日系清透空气感', category: 'negative', assetPath: 'assets/presets/video_lut/04_nlog_jp_clean.cube'),
        FilmLutItem(id: 'warm_hk', title: '港风复古暖调', category: 'cinema', assetPath: 'assets/presets/video_lut/09_nlog_warm_hk.cube'),
        FilmLutItem(id: 'bw_film', title: '经典黑白胶片', category: 'bw', assetPath: 'assets/presets/video_lut/10_nlog_film_bw.cube'),
      ]);
    }
    final recipes = AiColorService.loadMyRecipes();
    if (mounted) {
      setState(() {
        _filmLuts = items;
        _savedRecipes = recipes;
      });
      _scheduleVisiblePresetThumbs();
    }
  }

  Future<LoadedImage?> _decodePhoto(String path, {int maxEdge = 1280}) async {
    final file = File(path);
    if (!await file.exists()) return null;
    final lower = path.toLowerCase();
    // Flutter's instantiateImageCodec cannot decode 8/16-bit TIFF files returned by Portrait Darkroom or Lightroom.
    if (lower.endsWith('.tif') || lower.endsWith('.tiff')) {
      final tiff = await Z30NativeCore.decodeImageFileRgbaAsync(path, maxDim: maxEdge);
      if (tiff != null) {
        final img = await _rgbaToUiImage(tiff.rgba, tiff.width, tiff.height);
        Uint8List aiPng;
        try {
          aiPng = await AiColorService.encodeUiImageToPng(img, maxEdge: 512);
        } catch (_) {
          aiPng = Uint8List(0);
        }
        img.dispose();
        final thumb = downsampleRgba(tiff.rgba, tiff.width, tiff.height, maxEdge: 164);
        return LoadedImage(
          rgba: tiff.rgba,
          width: tiff.width,
          height: tiff.height,
          encodedForAi: aiPng,
          thumbRgba: thumb.rgba,
          thumbW: thumb.width,
          thumbH: thumb.height,
        );
      }
      throw StateError('TIFF 解码失败（请确认 z30_core_api.dll 已随最新版部署）');
    }
    final bytes = await file.readAsBytes();
    if (lower.endsWith('.nef') || lower.endsWith('.dng') || lower.endsWith('.cr2') || lower.endsWith('.arw')) {
      final raw = await Z30NativeCore.decodeNefRgbaAsync(bytes, maxDim: maxEdge);
      if (raw != null) {
        final img = await _rgbaToUiImage(raw.rgba, raw.width, raw.height);
        final png = await AiColorService.encodeUiImageToPng(img, maxEdge: 512);
        img.dispose();
        final thumb = downsampleRgba(raw.rgba, raw.width, raw.height, maxEdge: 164);
        return LoadedImage(
          rgba: raw.rgba,
          width: raw.width,
          height: raw.height,
          encodedForAi: png,
          thumbRgba: thumb.rgba,
          thumbW: thumb.width,
          thumbH: thumb.height,
        );
      }
    }
    final probe = await ui.instantiateImageCodec(bytes);
    final first = await probe.getNextFrame();
    final sw = first.image.width;
    final sh = first.image.height;
    first.image.dispose();
    final longEdge = math.max(sw, sh);
    final codec = (maxEdge > 0 && longEdge > maxEdge)
        ? (sw >= sh
            ? await ui.instantiateImageCodec(bytes, targetWidth: maxEdge)
            : await ui.instantiateImageCodec(bytes, targetHeight: maxEdge))
        : await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final bd = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final w = frame.image.width;
    final h = frame.image.height;
    Uint8List aiPng;
    try {
      aiPng = await AiColorService.encodeUiImageToPng(frame.image, maxEdge: 512);
    } catch (_) {
      aiPng = bytes;
    }
    frame.image.dispose();
    if (bd == null) return null;
    final rgba = Uint8List.fromList(bd.buffer.asUint8List());
    final thumb = downsampleRgba(rgba, w, h, maxEdge: 164);
    return LoadedImage(
      rgba: rgba,
      width: w,
      height: h,
      encodedForAi: aiPng,
      thumbRgba: thumb.rgba,
      thumbW: thumb.width,
      thumbH: thumb.height,
    );
  }

  Future<ui.Image> _rgbaToUiImage(Uint8List rgba, int w, int h) {
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(rgba, w, h, ui.PixelFormat.rgba8888, c.complete);
    return c.future;
  }

  String _geomSigOf(ColorGradeState g) => '${g.rotationQuarter % 4}|${g.flipH}|${g.flipV}';

  ({Uint8List rgba, int width, int height}) _orientedThumb(LoadedImage loaded, ColorGradeState g) {
    final q = g.rotationQuarter % 4;
    final swap = q == 1 || q == 3;
    final rw = swap ? loaded.thumbH : loaded.thumbW;
    final rh = swap ? loaded.thumbW : loaded.thumbH;
    final rotated = q == 0 ? loaded.thumbRgba : rotateRgbaQuarter(loaded.thumbRgba, loaded.thumbW, loaded.thumbH, q);
    if (!g.flipH && !g.flipV) return (rgba: rotated, width: rw, height: rh);
    return applyGeometryTransformRgba(src: rotated, w: rw, h: rh, flipH: g.flipH, flipV: g.flipV, applyCrop: false);
  }

  void _resetPresetThumbCacheForPhoto(String? path, {String? geomSig}) {
    final sig = geomSig ?? _geomSigOf(_grade);
    if (_thumbPhotoPath == path && _thumbGeomSig == sig) return;
    _thumbEpoch++;
    _thumbPhotoPath = path;
    _thumbGeomSig = sig;
    _thumbQueue.clear();
    for (final img in _presetThumbs.values) {
      img.dispose();
    }
    _presetThumbs.clear();
    _thumbInflight.clear();
  }

  Future<void> _refreshQueueThumb(String path, LoadedImage loaded, ColorGradeState g) async {
    final oriented = _orientedThumb(loaded, g);
    final qImg = await _rgbaToUiImage(oriented.rgba, oriented.width, oriented.height);
    if (!mounted) {
      qImg.dispose();
      return;
    }
    final old = _queueThumbs[path];
    setState(() => _queueThumbs[path] = qImg);
    old?.dispose();
  }

  Future<void> _loadCurrentPhoto() async {
    final path = _currentPath;
    _loadedPath = path;
    _hoveredPresetKind = null;
    _hoveredLrPreset = null;
    _hoveredFilmLut = null;
    if (path != null) _hydrateSidecarIfNeeded(path);
    _resetPresetThumbCacheForPhoto(path);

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
    final restoredSidecar = _grades[path]?.isIdentity == false;
    final epoch = ++_renderEpoch;
    setState(() {
      _loadingPhoto = true;
      _statusMsg = restoredSidecar ? '正在载入 ${_fileName(path)}（已自动恢复上次调色）…' : '正在载入 ${_fileName(path)}…';
    });
    try {
      var loaded = _decodedCache[path];
      if (loaded == null) {
        loaded = await _decodePhoto(path, maxEdge: 1280);
        if (loaded != null) {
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
      await _refreshQueueThumb(path, loaded, _grade);
      setState(() => _loadingPhoto = false);
      await _renderNow(epochOverride: epoch);
      _scheduleVisiblePresetThumbs();
    } catch (e) {
      if (!mounted || epoch != _renderEpoch) return;
      setState(() {
        _loadingPhoto = false;
        _statusMsg = '载入失败：$e';
      });
    }
  }

  void _scheduleVisiblePresetThumbs() {
    final path = _currentPath;
    if (path == null || _activeTab != 'presets') return;
    final loaded = _decodedCache[path];
    if (loaded == null) return;

    final epoch = _thumbEpoch;
    final oriented = _orientedThumb(loaded, _grade);
    if (_presetSubMode == 'lr' || _presetSubMode == 'mine') {
      final list = _presetSubMode == 'mine' ? _customPresets : _filteredLrPresets();
      for (final p in list.take(40)) {
        final key = 'lr:${p.id}';
        if (_presetThumbs.containsKey(key) || _thumbInflight.contains(key)) continue;
        _thumbInflight.add(key);
        _thumbQueue.add((epoch: epoch, key: key, lr: p, film: null, thumb: oriented));
      }
    } else if (_presetSubMode == 'film') {
      final list = _filteredFilmLuts().take(_filmDisplayLimit).toList();
      for (final f in list) {
        final key = 'film:${f.id}';
        if (_presetThumbs.containsKey(key) || _thumbInflight.contains(key)) continue;
        _thumbInflight.add(key);
        _thumbQueue.add((epoch: epoch, key: key, lr: null, film: f, thumb: oriented));
      }
    }
    _pumpThumbWorkers();
  }

  void _pumpThumbWorkers() {
    while (_thumbWorkersActive < _maxThumbWorkers && _thumbQueue.isNotEmpty) {
      final task = _thumbQueue.removeAt(0);
      _thumbWorkersActive++;
      unawaited(_runThumbTask(task).whenComplete(() {
        _thumbWorkersActive--;
        _thumbInflight.remove(task.key);
        if (mounted) _pumpThumbWorkers();
      }));
    }
  }

  Future<void> _runThumbTask(
    ({int epoch, String key, LrColorPreset? lr, FilmLutItem? film, ({Uint8List rgba, int width, int height}) thumb}) task,
  ) async {
    if (!mounted || task.epoch != _thumbEpoch) return;
    try {
      Uint8List? rgba;
      if (task.lr != null) {
        final p = task.lr!;
        final recipe = const ColorGradeState().applyLrPreset(p).toAiColorRecipe(name: p.name, includeBasicTone: false);
        rgba = await renderThumbInIsolate(
          libPath: Z30NativeCore.libraryPath,
          srcRgba: task.thumb.rgba,
          w: task.thumb.width,
          h: task.thumb.height,
          recipeFloats: recipe.toFloatList(),
          exposure: p.exposure,
          contrast: p.contrast,
          highlights: p.highlights,
          shadows: p.shadows,
          whites: p.whites,
          blacks: p.blacks,
          temperature: p.temperature,
          tint: p.tint,
          clarity: p.clarity,
          dehaze: p.dehaze,
          vignette: p.vignette,
        );
      } else if (task.film != null) {
        final cubeText = await _loadCubeText(task.film!.assetPath);
        if (cubeText == null || !mounted || task.epoch != _thumbEpoch) return;
        rgba = await renderThumbInIsolate(
          libPath: Z30NativeCore.libraryPath,
          srcRgba: task.thumb.rgba,
          w: task.thumb.width,
          h: task.thumb.height,
          cubeText: cubeText,
          filmStrength: 0.85,
        );
      }
      if (!mounted || task.epoch != _thumbEpoch || rgba == null) return;
      final img = await _rgbaToUiImage(rgba, task.thumb.width, task.thumb.height);
      if (!mounted || task.epoch != _thumbEpoch) {
        img.dispose();
        return;
      }
      setState(() => _presetThumbs[task.key] = img);
    } catch (_) {}
  }

  List<LrColorPreset> _filteredLrPresets() {
    final q = _lrSearch.trim().toLowerCase();
    final filtered = _allLrPresets.where((p) {
      if (_lrCategory == '收藏' && !_favoritePresetIds.contains(p.id)) return false;
      if (_lrCategory != '全部' && _lrCategory != '收藏' && p.category != _lrCategory) return false;
      if (q.isNotEmpty) {
        final blob = '${p.name} ${p.category} ${p.tagline} ${p.toneStyle} ${p.scenes.join(' ')}'.toLowerCase();
        if (!blob.contains(q)) return false;
      }
      return true;
    }).toList();
    filtered.sort((a, b) => (_favoritePresetIds.contains(a.id) ? 0 : 1).compareTo(_favoritePresetIds.contains(b.id) ? 0 : 1));
    return filtered;
  }

  List<FilmLutItem> _filteredFilmLuts() {
    final q = _filmSearch.trim().toLowerCase();
    final filtered = _filmLuts.where((item) {
      if (_filmCategory == 'fav' && !_favoritePresetIds.contains('film:${item.id}')) return false;
      if (_filmCategory != 'all' && _filmCategory != 'fav' && !item.category.contains(_filmCategory)) return false;
      if (q.isNotEmpty) {
        final g = item.guide;
        final blob = '${item.title} ${item.subtitle ?? ''} ${g.shortTag} ${g.summary} ${g.scenes.join(' ')}'.toLowerCase();
        if (!blob.contains(q)) return false;
      }
      return true;
    }).toList();
    filtered.sort((a, b) => (_favoritePresetIds.contains('film:${a.id}') ? 0 : 1).compareTo(_favoritePresetIds.contains('film:${b.id}') ? 0 : 1));
    return filtered;
  }

  void _updateGrade(ColorGradeState next, {bool recordUndo = true, bool immediate = false}) {
    final p = _currentPath;
    if (p == null) return;
    final prev = _grade;
    final geomChanged = _geomSigOf(prev) != _geomSigOf(next);
    if (recordUndo) {
      final stack = _undoStacks.putIfAbsent(p, () => []);
      stack.add(prev);
      if (stack.length > 50) stack.removeAt(0);
      _redoStacks[p]?.clear();
    }
    setState(() {
      _grades[p] = next;
      // 若停留在「原图」视图，一旦点击预设或调整参数，自动切回「效果」避免误以为未生效
      if (_viewMode == 'original') {
        _viewMode = 'effect';
      }
    });
    _scheduleSidecarSave(p, next);
    _scheduleRender(immediate: immediate);
    if (geomChanged) {
      _resetPresetThumbCacheForPhoto(p, geomSig: _geomSigOf(next));
      final loaded = _decodedCache[p];
      if (loaded != null) unawaited(_refreshQueueThumb(p, loaded, next));
      _scheduleVisiblePresetThumbs();
    }
  }

  void _applyAutoTone({bool withWb = false}) {
    final path = _currentPath;
    final loaded = path != null ? _decodedCache[path] : null;
    if (path == null || loaded == null) return;
    final tone = estimateAutoTone(loaded.rgba, loaded.width, loaded.height);
    if (withWb) {
      final wb = estimateAutoWhiteBalance(loaded.rgba, loaded.width, loaded.height);
      _updateGrade(
        _grade.copyWith(
          exposure: tone.exposure,
          contrast: tone.contrast,
          highlights: tone.highlights,
          shadows: tone.shadows,
          whites: tone.whites,
          blacks: tone.blacks,
          temperature: wb.temperature,
          tint: wb.tint,
        ),
        immediate: true,
      );
      widget.state.showToast('一键自动：EV ${(tone.exposure * 2).toStringAsFixed(2)} · 阴影 ${(tone.shadows * 100).round()} · 高光 ${(tone.highlights * 100).round()} · 色温 ${(wb.temperature * 100).round()}');
    } else {
      _updateGrade(
        _grade.copyWith(
          exposure: tone.exposure,
          contrast: tone.contrast,
          highlights: tone.highlights,
          shadows: tone.shadows,
          whites: tone.whites,
          blacks: tone.blacks,
        ),
        immediate: true,
      );
      widget.state.showToast('已自动调色：EV ${(tone.exposure * 2).toStringAsFixed(2)} · 阴影 ${(tone.shadows * 100).round()} · 高光 ${(tone.highlights * 100).round()}');
    }
  }

  void _applyAutoWhiteBalanceOnly() {
    final path = _currentPath;
    final loaded = path != null ? _decodedCache[path] : null;
    if (path == null || loaded == null) return;
    final wb = estimateAutoWhiteBalance(loaded.rgba, loaded.width, loaded.height);
    _updateGrade(_grade.copyWith(temperature: wb.temperature, tint: wb.tint), immediate: true);
    widget.state.showToast('已自动校正白平衡（色温 ${(wb.temperature * 100).round()} / 色调 ${(wb.tint * 100).round()}）');
  }

  Future<void> _detectSubjectMaskWithAi() async {
    final path = _currentPath;
    final loaded = path != null ? _decodedCache[path] : null;
    if (path == null || loaded == null || _detectingSubject) return;
    setState(() {
      _detectingSubject = true;
      _maskStatus = '正在调用本机 AI 人像引擎识别主体位置…';
    });
    PortraitEngineClient? client;
    String? tempPngPath;
    try {
      final tmpDir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}halolab_mask_probe');
      if (!await tmpDir.exists()) await tmpDir.create(recursive: true);
      final q = _grade.rotationQuarter % 4;
      final swap = q == 1 || q == 3;
      final rw = swap ? loaded.height : loaded.width;
      final rh = swap ? loaded.width : loaded.height;
      final rotated = q == 0 ? loaded.rgba : rotateRgbaQuarter(loaded.rgba, loaded.width, loaded.height, q);
      final img = await _rgbaToUiImage(rotated, rw, rh);
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      if (bd == null) throw StateError('临时识别图编码失败');
      tempPngPath = '${tmpDir.path}${Platform.pathSeparator}probe_${DateTime.now().millisecondsSinceEpoch}.png';
      await File(tempPngPath).writeAsBytes(bd.buffer.asUint8List(), flush: true);

      client = PortraitEngineClient();
      await client.ensureStarted();
      await client.initialize(modelsDir: '');
      final sid = 'mask_probe_${DateTime.now().millisecondsSinceEpoch}';
      await client.createEditSession(sessionId: sid, sourcePath: tempPngPath);
      final faces = await client.detectFaces(sessionId: sid);
      await client.closeSession(sessionId: sid);
      if (!mounted) return;
      if (faces.isEmpty) {
        setState(() {
          _detectingSubject = false;
          _maskStatus = '未检测到清晰人脸；你可点击下方「添加居中人像蒙版」手动启用。';
        });
        return;
      }
      final boxes = faces.map((f) {
        final x0 = f.x.clamp(0.0, 0.95);
        final y0 = f.y.clamp(0.0, 0.95);
        final x1 = (f.x + f.w).clamp(x0 + 0.05, 1.0);
        final y1 = (f.y + f.h).clamp(y0 + 0.05, 1.0);
        return SubjectMaskBox(x0: x0, y0: y0, x1: x1, y1: y1);
      }).toList();
      _updateGrade(
        _grade.copyWith(
          subjectBoxes: boxes,
          subjectLift: _grade.subjectLift.abs() < 1e-3 ? 0.25 : _grade.subjectLift,
        ),
        immediate: true,
      );
      setState(() {
        _detectingSubject = false;
        _maskStatus = '已精准识别 ${boxes.length} 位人物主体，可独立调节人物亮度与背景压暗。';
      });
      widget.state.showToast('AI 已生成 ${boxes.length} 位人物主体蒙版');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _detectingSubject = false;
        _maskStatus = 'AI 引擎暂不可用（$e）；可点击下方「添加居中人像蒙版」立即试用局部调节。';
      });
    } finally {
      if (client != null) {
        unawaited(client.shutdown().catchError((_) {}));
      }
      if (tempPngPath != null) {
        try {
          File(tempPngPath).deleteSync();
        } catch (_) {}
      }
    }
  }

  void _undo() {
    final p = _currentPath;
    if (p == null) return;
    final stack = _undoStacks[p];
    if (stack == null || stack.isEmpty) return;
    final cur = _grade;
    final prev = stack.removeLast();
    _redoStacks.putIfAbsent(p, () => []).add(cur);
    setState(() => _grades[p] = prev);
    _scheduleSidecarSave(p, prev);
    _scheduleRender(immediate: true);
    if (_geomSigOf(cur) != _geomSigOf(prev)) {
      _resetPresetThumbCacheForPhoto(p, geomSig: _geomSigOf(prev));
      final loaded = _decodedCache[p];
      if (loaded != null) unawaited(_refreshQueueThumb(p, loaded, prev));
      _scheduleVisiblePresetThumbs();
    }
  }

  void _redo() {
    final p = _currentPath;
    if (p == null) return;
    final stack = _redoStacks[p];
    if (stack == null || stack.isEmpty) return;
    final cur = _grade;
    final next = stack.removeLast();
    _undoStacks.putIfAbsent(p, () => []).add(cur);
    setState(() => _grades[p] = next);
    _scheduleSidecarSave(p, next);
    _scheduleRender(immediate: true);
    if (_geomSigOf(cur) != _geomSigOf(next)) {
      _resetPresetThumbCacheForPhoto(p, geomSig: _geomSigOf(next));
      final loaded = _decodedCache[p];
      if (loaded != null) unawaited(_refreshQueueThumb(p, loaded, next));
      _scheduleVisiblePresetThumbs();
    }
  }

  void _scheduleRender({bool immediate = false}) {
    _renderDebounce?.cancel();
    if (immediate) {
      unawaited(_renderNow());
      return;
    }
    _renderDebounce = Timer(const Duration(milliseconds: 50), () => unawaited(_renderNow()));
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

  ColorGradeState _effectiveRenderGrade() {
    final g = _grade;
    if (_hoveredPresetKind == 'lr' && _hoveredLrPreset != null) {
      return g.applyLrPreset(_hoveredLrPreset!, strength: g.lrPresetStrength);
    }
    if (_hoveredPresetKind == 'film' && _hoveredFilmLut != null) {
      return g.copyWith(
        filmLutId: _hoveredFilmLut!.id,
        filmLutTitle: _hoveredFilmLut!.title,
        filmLutAsset: _hoveredFilmLut!.assetPath,
        filmStrength: g.filmStrength < 0.05 ? 0.8 : g.filmStrength,
      );
    }
    return g;
  }

  Future<void> _renderNow({int? epochOverride}) async {
    final path = _currentPath;
    if (path == null) return;
    final loaded = _decodedCache[path];
    if (loaded == null) return;
    final epoch = epochOverride ?? ++_renderEpoch;
    final g = _effectiveRenderGrade();
    final isHover = _hoveredPresetKind != null;
    setState(() => _rendering = true);

    try {
      final cubeText = await _loadCubeText(g.filmLutAsset);
      final result = await runGradeInIsolate(
        libPath: Z30NativeCore.libraryPath,
        srcRgba: loaded.rgba,
        srcW: loaded.width,
        srcH: loaded.height,
        grade: g,
        applyCrop: _activeTab != 'crop',
        cubeText: cubeText,
        seed: path.hashCode & 0xFFFF,
        previewMaskOverlay: _previewMaskOverlay && _activeTab == 'mask',
      );
      if (!mounted || epoch != _renderEpoch || result == null) {
        if (mounted && epoch == _renderEpoch) setState(() => _rendering = false);
        return;
      }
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
        _statusMsg = isHover
            ? '悬停预览：${_hoveredPresetKind == 'lr' ? _hoveredLrPreset?.name : _hoveredFilmLut?.title}（移开恢复当前参数）'
            : '${_fileName(path)} · ${result.width}×${result.height}'
                '${g.filmLutTitle != null ? ' · 胶片: ${g.filmLutTitle}' : ''}';
      });
      oldOrig?.dispose();
      oldGraded?.dispose();
    } catch (e) {
      if (mounted && epoch == _renderEpoch) {
        setState(() {
          _rendering = false;
          _statusMsg = '渲染失败：$e';
        });
      }
    }
  }

  void _onHoverLrPreset(LrColorPreset preset, bool hovering) {
    _hoverDebounce?.cancel();
    if (hovering) {
      _hoverDebounce = Timer(const Duration(milliseconds: 90), () {
        if (!mounted) return;
        setState(() {
          _hoveredPresetKind = 'lr';
          _hoveredLrPreset = preset;
          _hoveredFilmLut = null;
        });
        _scheduleRender(immediate: true);
      });
    } else if (_hoveredLrPreset?.id == preset.id) {
      setState(() {
        _hoveredPresetKind = null;
        _hoveredLrPreset = null;
      });
      _scheduleRender(immediate: true);
    }
  }

  void _onHoverFilmLut(FilmLutItem item, bool hovering) {
    _hoverDebounce?.cancel();
    if (hovering) {
      _hoverDebounce = Timer(const Duration(milliseconds: 90), () {
        if (!mounted) return;
        setState(() {
          _hoveredPresetKind = 'film';
          _hoveredFilmLut = item;
          _hoveredLrPreset = null;
        });
        _scheduleRender(immediate: true);
      });
    } else if (_hoveredFilmLut?.id == item.id) {
      setState(() {
        _hoveredPresetKind = null;
        _hoveredFilmLut = null;
      });
      _scheduleRender(immediate: true);
    }
  }

  Future<void> _saveCurrentAsCustomPreset() async {
    final g = _grade;
    if (g.isIdentity) {
      widget.state.showToast('当前未调整参数，无法保存为空白预设', isError: true);
      return;
    }
    final nameCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('保存为我的预设'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: nameCtrl, autofocus: true, decoration: const InputDecoration(labelText: '预设名称', hintText: '例如：夏日逆光通透肤色')),
            const SizedBox(height: 10),
            TextField(controller: descCtrl, decoration: const InputDecoration(labelText: '一句话说明（选填）', hintText: '适用光线或风格特点')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存预设')),
        ],
      ),
    );
    final name = nameCtrl.text.trim();
    final desc = descCtrl.text.trim();
    nameCtrl.dispose();
    descCtrl.dispose();
    if (ok != true || name.isEmpty) return;

    final preset = g.toCustomPreset(id: 'custom_${DateTime.now().millisecondsSinceEpoch}', name: name, tagline: desc);
    setState(() {
      _customPresets.insert(0, preset);
      _presetSubMode = 'mine';
    });
    _savePresetPrefs();
    _scheduleVisiblePresetThumbs();
    widget.state.showToast('已保存自定义预设「$name」');
  }

  void _deleteCustomPreset(LrColorPreset p) {
    setState(() {
      _customPresets.removeWhere((e) => e.id == p.id);
      _favoritePresetIds.remove(p.id);
      _presetThumbs.remove('lr:${p.id}')?.dispose();
    });
    _savePresetPrefs();
    widget.state.showToast('已删除自定义预设「${p.name}」');
  }

  void _applyCurrentGradeToAllPhotos() {
    if (widget.photos.length <= 1) return;
    final src = _grade;
    var count = 0;
    setState(() {
      for (final p in widget.photos) {
        if (p == _currentPath) continue;
        final existing = _grades[p] ?? const ColorGradeState();
        _undoStacks.putIfAbsent(p, () => []).add(existing);
        final next = existing.copyColorFrom(src);
        _grades[p] = next;
        ColorGradeSidecarStore.save(p, next);
        count++;
      }
      _statusMsg = '已将当前色彩、曲线与胶片配方同步到其余 $count 张照片';
    });
    widget.state.showToast('已同步调色参数到全部 ${widget.photos.length} 张照片');
  }

  Future<void> _openAiColorReverse() async {
    final path = _currentPath;
    final loaded = path != null ? _decodedCache[path] : null;
    if (path == null || loaded == null) return;
    final ready = await AiHubDialog.ensureAiReady(context, widget.state, featureName: 'AI 色彩逆向');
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
      onExportYf4ToActiveSlot: (recipe, _, __) async => _updateGrade(_grade.applyAiRecipe(recipe), immediate: true),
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

  Future<({Uint8List rgba, int width, int height})?> _renderFullResolution(String path, ColorGradeState g) async {
    final full = await _decodePhoto(path, maxEdge: 0);
    if (full == null) return null;
    final cubeText = await _loadCubeText(g.filmLutAsset);
    final res = await runGradeInIsolate(
      libPath: Z30NativeCore.libraryPath,
      srcRgba: full.rgba,
      srcW: full.width,
      srcH: full.height,
      grade: g,
      applyCrop: true,
      cubeText: cubeText,
      seed: path.hashCode & 0xFFFF,
      computeHistogram: false,
    );
    if (res == null) return null;
    return (rgba: res.rgba, width: res.width, height: res.height);
  }

  Future<({String format, int quality})?> _pickExportFormatAndQuality({required String title, required String note}) {
    var format = 'jpg';
    var quality = 92.0;
    return showDialog<({String format, int quality})>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(note, style: TextStyle(fontSize: 12, color: HaloColors.inkSecondary)),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: ChoiceChip(
                        label: const Center(child: Text('JPEG (保留 EXIF)')),
                        selected: format == 'jpg',
                        onSelected: (_) => setDlgState(() => format = 'jpg'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ChoiceChip(
                        label: const Center(child: Text('无损 PNG')),
                        selected: format == 'png',
                        onSelected: (_) => setDlgState(() => format = 'png'),
                      ),
                    ),
                  ],
                ),
                if (format == 'jpg') ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Text('JPEG 画质', style: TextStyle(fontSize: 12)),
                      const Spacer(),
                      Text('${quality.round()}%', style: TextStyle(fontSize: 12, fontFamily: 'JetBrainsMono', color: HaloColors.tealBright)),
                    ],
                  ),
                  Slider(value: quality, min: 60, max: 100, divisions: 40, onChanged: (v) => setDlgState(() => quality = v)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, (format: format, quality: quality.round())), child: const Text('下一步选择路径')),
          ],
        ),
      ),
    );
  }

  Future<void> _writeGradedOutput(
    ({Uint8List rgba, int width, int height}) res,
    String outPath, {
    required String srcPath,
    required String format,
    required int quality,
  }) async {
    if (format == 'jpg') {
      final ok = await Z30NativeCore.encodeRgbaToJpegWithExifFileAsync(
        res.rgba,
        res.width,
        res.height,
        outPath,
        srcPath: srcPath,
        quality: quality,
      );
      if (!ok) throw StateError('原生 JPEG 编码失败（请确认 z30_core_api.dll 已随最新版部署）');
      return;
    }
    final img = await _rgbaToUiImage(res.rgba, res.width, res.height);
    final bd = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    if (bd == null) throw StateError('PNG 编码失败');
    await File(outPath).writeAsBytes(bd.buffer.asUint8List(), flush: true);
  }

  Future<void> _exportCurrentPhoto() async {
    final path = _currentPath;
    if (path == null || _exporting) return;
    final choice = await _pickExportFormatAndQuality(title: '导出色彩管理成片', note: 'JPEG 自动保留原图 EXIF 元数据（Orientation 归正），禁止覆盖原图：');
    if (choice == null) return;
    final ext = choice.format == 'jpg' ? 'jpg' : 'png';
    final baseName = _fileName(path).replaceAll(RegExp(r'\.[^.]+$'), '');
    final savePath = await FilePicker.platform.saveFile(
      dialogTitle: choice.format == 'jpg' ? '导出色彩管理成片（JPEG ${choice.quality}% · 含 EXIF）' : '导出色彩管理成片（全分辨率无损 PNG）',
      fileName: '${baseName}_graded.$ext',
      type: FileType.custom,
      allowedExtensions: ext == 'jpg' ? const ['jpg', 'jpeg'] : const ['png'],
    );
    if (savePath == null || savePath.trim().isEmpty) return;
    final lower = savePath.toLowerCase();
    final outPath = (ext == 'jpg' ? (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) : lower.endsWith('.png')) ? savePath : '$savePath.$ext';
    if (outPath.toLowerCase() == path.toLowerCase()) {
      widget.state.showToast('禁止覆盖原始照片，请选择其他文件名', isError: true);
      return;
    }
    setState(() {
      _exporting = true;
      _statusMsg = '正在渲染全分辨率成片…';
    });
    try {
      final res = await _renderFullResolution(path, _grade);
      if (res == null) throw StateError('色彩渲染管线返回为空');
      await _writeGradedOutput(res, outPath, srcPath: path, format: choice.format, quality: choice.quality);
      if (!mounted) return;
      setState(() {
        _exporting = false;
        _statusMsg = '已导出 ${res.width}×${res.height} ${ext.toUpperCase()} 成片：$outPath';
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

  Future<void> _batchExportModifiedPhotos() async {
    final targets = _modifiedPhotoPaths;
    if (targets.isEmpty) {
      widget.state.showToast('当前队列没有已调色的照片可批量导出', isError: true);
      return;
    }
    final choice = await _pickExportFormatAndQuality(title: '批量导出已调色照片 (${targets.length} 张)', note: 'JPEG 自动保留各自原图 EXIF 元数据（绝不覆盖原图）：');
    if (choice == null) return;
    final dirPath = await FilePicker.platform.getDirectoryPath(dialogTitle: '选择批量导出目录');
    if (dirPath == null || dirPath.trim().isEmpty) return;

    final ext = choice.format == 'jpg' ? 'jpg' : 'png';
    setState(() => _exporting = true);
    var ok = 0;
    var failed = 0;
    String? lastErr;
    for (var i = 0; i < targets.length; i++) {
      final p = targets[i];
      if (mounted) setState(() => _statusMsg = '批量导出 ${i + 1}/${targets.length}：${_fileName(p)}…');
      try {
        final res = await _renderFullResolution(p, _grades[p]!);
        if (res == null) throw StateError('渲染为空');
        final base = _fileName(p).replaceAll(RegExp(r'\.[^.]+$'), '');
        final outPath = '$dirPath${Platform.pathSeparator}${base}_graded.$ext';
        await _writeGradedOutput(res, outPath, srcPath: p, format: choice.format, quality: choice.quality);
        ok++;
      } catch (e) {
        failed++;
        lastErr = e.toString();
      }
    }
    if (!mounted) return;
    setState(() {
      _exporting = false;
      _statusMsg = failed > 0 ? '批量导出完成：成功 $ok 张，失败 $failed 张（$lastErr）' : '批量导出完成：成功 $ok 张 ${ext.toUpperCase()} 成片';
    });
    widget.state.showToast('已批量导出 $ok 张 ${ext.toUpperCase()} 成片', isError: ok == 0 && failed > 0);
  }

  /// Lossless 16-bit uncompressed RGB TIFF handoff to Portrait Darkroom (falls back to PNG only if DLL lacks TIFF16 symbol).
  Future<String> _renderHandoffTiff16(String path, ColorGradeState g) async {
    if (g.isIdentity) return path;
    final res = await _renderFullResolution(path, g);
    if (res == null) throw StateError('色彩渲染管线返回为空');
    final handoffDir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}halolab_color_handoff');
    if (!await handoffDir.exists()) await handoffDir.create(recursive: true);
    try {
      final existing = handoffDir.listSync().whereType<File>().toList()
        ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
      for (final old in existing.skip(20)) {
        old.deleteSync();
      }
    } catch (_) {}
    final baseName = _fileName(path).replaceAll(RegExp(r'\.[^.]+$'), '').replaceAll(RegExp(r'[^\w\u4e00-\u9fa5-]'), '_');
    final ts = DateTime.now().millisecondsSinceEpoch;
    final tifPath = '${handoffDir.path}${Platform.pathSeparator}${baseName}_graded_$ts.tif';
    final tifOk = await Z30NativeCore.encodeRgbaToTiff16FileAsync(res.rgba, res.width, res.height, tifPath);
    if (tifOk) return tifPath;

    final img = await _rgbaToUiImage(res.rgba, res.width, res.height);
    final bd = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    if (bd == null) throw StateError('无损交接编码失败');
    final pngPath = '${handoffDir.path}${Platform.pathSeparator}${baseName}_graded_$ts.png';
    await File(pngPath).writeAsBytes(bd.buffer.asUint8List(), flush: true);
    return pngPath;
  }

  Future<void> _sendCurrentPhotoToPortrait({bool forceNewCopy = false}) async {
    final path = _currentPath;
    if (path == null || _sendingToPortrait) return;
    final linkedOld = forceNewCopy ? null : widget.state.linkedPortraitPathFor(path);
    if (_grade.isIdentity && linkedOld == null) {
      widget.state.registerPortraitLink(path, path);
      widget.onSendToPortrait([path]);
      return;
    }
    setState(() {
      _sendingToPortrait = true;
      _statusMsg = linkedOld != null
          ? '正在重烘新版 16-bit TIFF 并原地更新人像暗房底图（保留人像参数）…'
          : '正在将已调好色的成片以无损 16-bit TIFF 交接至人像暗房…';
    });
    try {
      final outPath = await _renderHandoffTiff16(path, _grade);
      if (!mounted) return;
      setState(() {
        _sendingToPortrait = false;
        _statusMsg = linkedOld != null ? '已同步更新底图至人像暗房（保留人像参数）' : '已将无损交接成片送入人像暗房';
      });
      if (linkedOld != null) {
        widget.state.showToast('已同步更新底图至人像暗房（保留磨皮/美型参数）');
        widget.state.syncUpdatedBaseToPortraitDarkroom(
          sourcePath: path,
          oldPath: linkedOld,
          newPath: outPath,
        );
      } else {
        widget.state.registerPortraitLink(path, outPath);
        widget.state.showToast('已携带色彩管理调色结果（16-bit TIFF）送入人像暗房');
        widget.onSendToPortrait([outPath]);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sendingToPortrait = false;
        _statusMsg = '色彩交接失败：$e';
      });
      widget.state.showToast('色彩交接失败：$e', isError: true);
    }
  }

  Future<void> _sendAllModifiedToPortrait() async {
    final targets = _modifiedPhotoPaths;
    if (targets.isEmpty || _sendingToPortrait) return;
    setState(() {
      _sendingToPortrait = true;
      _statusMsg = '正在批量交接 ${targets.length} 张已调色成片（16-bit TIFF）至人像暗房…';
    });
    try {
      final outs = <String>[];
      for (var i = 0; i < targets.length; i++) {
        final p = targets[i];
        if (mounted) setState(() => _statusMsg = '交接进度 ${i + 1}/${targets.length}：${_fileName(p)}…');
        outs.add(await _renderHandoffTiff16(p, _grades[p]!));
      }
      if (!mounted) return;
      setState(() {
        _sendingToPortrait = false;
        _statusMsg = '已批量交接 ${outs.length} 张调色成片至人像暗房';
      });
      widget.state.showToast('已携带 ${outs.length} 张调色结果（16-bit TIFF）送入人像暗房');
      widget.onSendToPortrait(outs);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sendingToPortrait = false;
        _statusMsg = '批量交接失败：$e';
      });
      widget.state.showToast('批量交接失败：$e', isError: true);
    }
  }

  KeyEventResult _handleShortcutKey(FocusNode node, KeyEvent event) {
    if (FocusManager.instance.primaryFocus?.context?.widget is EditableText) return KeyEventResult.ignored;
    if (event is KeyDownEvent) {
      final ctrl = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
      final shift = HardwareKeyboard.instance.isShiftPressed;
      if (ctrl && event.logicalKey == LogicalKeyboardKey.keyZ) {
        shift ? _redo() : _undo();
        return KeyEventResult.handled;
      }
      if (ctrl && event.logicalKey == LogicalKeyboardKey.keyY) {
        _redo();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowLeft && widget.selectedIdx > 0) {
        widget.onSelectPhoto(widget.selectedIdx - 1);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowRight && widget.selectedIdx < widget.photos.length - 1) {
        widget.onSelectPhoto(widget.selectedIdx + 1);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.space && !_holdBefore) {
        setState(() => _holdBefore = true);
        return KeyEventResult.handled;
      }
    } else if (event is KeyUpEvent && event.logicalKey == LogicalKeyboardKey.space && _holdBefore) {
      setState(() => _holdBefore = false);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String _fileName(String p) => p.split(RegExp(r'[/\\]')).last;

  @override
  Widget build(BuildContext context) {
    if (widget.photos.isEmpty) return _buildEmptyState();
    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleShortcutKey,
      child: Row(
        children: [
          if (!_queueCollapsed) ...[
            SizedBox(width: 190, child: _buildPhotoQueue()),
            const SizedBox(width: 10),
          ],
          Expanded(child: _buildCanvasPanel()),
          const SizedBox(width: 10),
          SizedBox(width: 396, child: _buildRightWorkbench()),
        ],
      ),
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
            Text('导入照片开始专业色彩管理与胶片调色', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: HaloColors.ink)),
            const SizedBox(height: 6),
            Text(
              '40 套分类 LR 预设 · 204 套胶片 LUT · 4 通道曲线 · AI 人物局部提亮 · Sidecar 自动保存 · EXIF JPEG & 16-bit TIFF 交接',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: HaloColors.inkSecondary),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              children: [
                GlassButton(label: '导入照片（支持 NEF/JPG/PNG）', icon: Icons.add_photo_alternate_outlined, primary: true, onPressed: widget.onImportFiles),
                GlassButton(label: '导入整个文件夹', icon: Icons.folder_open_outlined, onPressed: widget.onImportFolder),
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
              Text('照片列表 (${widget.photos.length})', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: HaloColors.ink)),
              const Spacer(),
              if (_modifiedPhotoPaths.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(4), color: HaloColors.tealSoftBg),
                  child: Text('已调 ${_modifiedPhotoPaths.length}', style: TextStyle(fontSize: 9.5, color: HaloColors.tealBright, fontWeight: FontWeight.w600)),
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
                final memThumb = _queueThumbs[p];
                final lower = p.toLowerCase();
                final isRawOrTiff = lower.endsWith('.nef') || lower.endsWith('.dng') || lower.endsWith('.arw') || lower.endsWith('.cr2') || lower.endsWith('.tif') || lower.endsWith('.tiff');
                return InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => widget.onSelectPhoto(idx),
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      color: sel ? HaloColors.tealSoftBg : HaloColors.surfaceSunken,
                      border: Border.all(color: sel ? HaloColors.tealBright.withValues(alpha: 0.7) : HaloColors.hairline),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(borderRadius: BorderRadius.circular(6), color: HaloColors.wellDark),
                          clipBehavior: Clip.antiAlias,
                          child: memThumb != null
                              ? RawImage(image: memThumb, fit: BoxFit.contain)
                              : (!isRawOrTiff && File(p).existsSync()
                                  ? Image.file(File(p), fit: BoxFit.contain, cacheWidth: 120, errorBuilder: (_, __, ___) => Icon(Icons.image_outlined, size: 16, color: HaloColors.inkMuted))
                                  : Icon(Icons.raw_on_rounded, size: 17, color: sel ? HaloColors.tealBright : HaloColors.inkMuted)),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(_fileName(p), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10.5, fontWeight: sel ? FontWeight.w600 : FontWeight.w400, color: sel ? HaloColors.ink : HaloColors.inkSecondary, height: 1.25)),
                              if (p.contains('halolab_portrait_handoff') || p.contains('_retouched_'))
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Row(
                                    children: [
                                      Container(width: 5, height: 5, decoration: BoxDecoration(shape: BoxShape.circle, color: HaloColors.tealBright)),
                                      const SizedBox(width: 4),
                                      Text('人像交接', style: TextStyle(fontSize: 9.0, color: HaloColors.tealBright)),
                                    ],
                                  ),
                                )
                              else if (modified)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Row(
                                    children: [
                                      Container(width: 5, height: 5, decoration: BoxDecoration(shape: BoxShape.circle, color: HaloColors.tealBright)),
                                      const SizedBox(width: 4),
                                      Text('已调色 · 已存', style: TextStyle(fontSize: 9.0, color: HaloColors.tealBright)),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                        InkWell(onTap: () => widget.onRemovePhoto(p), child: Icon(Icons.close_rounded, size: 13, color: HaloColors.inkMuted)),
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

  Widget _toolbarIconBtn({required IconData icon, required String tooltip, required VoidCallback? onPressed, bool active = false}) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onPressed,
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6),
            color: active ? HaloColors.tealSoftBg : Colors.transparent,
            border: Border.all(color: active ? HaloColors.teal.withValues(alpha: 0.5) : Colors.transparent),
          ),
          child: Icon(icon, size: 16, color: onPressed == null ? HaloColors.inkMuted.withValues(alpha: 0.45) : (active ? HaloColors.tealBright : HaloColors.inkSecondary)),
        ),
      ),
    );
  }

  Widget _buildCanvasPanel() {
    final g = _grade;
    // 悬停预览预设时临时显示效果，移开自动恢复「原图」视图
    final showOrig = (_viewMode == 'original' && _hoveredPresetKind == null) || _holdBefore;
    final modifiedCount = _modifiedPhotoPaths.length;

    return LiquidGlassPanel(
      padding: const EdgeInsets.all(10),
      interactive: false,
      child: Column(
        children: [
          LayoutBuilder(
            builder: (_, barConstraints) => SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: barConstraints.maxWidth),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _toolbarIconBtn(
                          icon: _queueCollapsed ? Icons.view_sidebar_outlined : Icons.view_sidebar_rounded,
                          tooltip: _queueCollapsed ? '展开照片列表' : '收起照片列表',
                          onPressed: () => setState(() => _queueCollapsed = !_queueCollapsed),
                        ),
                        const SizedBox(width: 4),
                        Container(
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(borderRadius: BorderRadius.circular(7), color: HaloColors.surfaceSunken, border: Border.all(color: HaloColors.hairline)),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              GlassCapsule(label: '原图', padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3), selected: _viewMode == 'original', onTap: () => setState(() => _viewMode = 'original')),
                              GlassCapsule(label: '拉线', padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3), selected: _viewMode == 'split', onTap: () => setState(() => _viewMode = 'split')),
                              GlassCapsule(label: '分屏', padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3), selected: _viewMode == 'side_by_side', onTap: () => setState(() => _viewMode = 'side_by_side')),
                              GlassCapsule(label: '效果', padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3), selected: _viewMode == 'effect', onTap: () => setState(() => _viewMode = 'effect')),
                            ],
                          ),
                        ),
                        const SizedBox(width: 4),
                        Tooltip(
                          message: '按住对比原图（快捷键 Space）',
                          child: GestureDetector(
                            onTapDown: (_) => setState(() => _holdBefore = true),
                            onTapUp: (_) => setState(() => _holdBefore = false),
                            onTapCancel: () => setState(() => _holdBefore = false),
                            child: GlassCapsule(label: '按住对比', padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5), selected: _holdBefore, onTap: () {}),
                          ),
                        ),
                        Container(width: 1, height: 18, margin: const EdgeInsets.symmetric(horizontal: 8), color: HaloColors.hairline),
                        _toolbarIconBtn(icon: Icons.undo_rounded, tooltip: '撤销 (Ctrl+Z)', onPressed: _undoList.isEmpty ? null : _undo),
                        _toolbarIconBtn(icon: Icons.redo_rounded, tooltip: '重做 (Ctrl+Shift+Z)', onPressed: _redoList.isEmpty ? null : _redo),
                        _toolbarIconBtn(icon: Icons.rotate_left_rounded, tooltip: '左旋 90°', onPressed: () => _updateGrade(g.copyWith(rotationQuarter: g.rotationQuarter - 1), immediate: true)),
                        _toolbarIconBtn(icon: Icons.rotate_right_rounded, tooltip: '右旋 90°', onPressed: () => _updateGrade(g.copyWith(rotationQuarter: g.rotationQuarter + 1), immediate: true)),
                        _toolbarIconBtn(icon: Icons.copy_rounded, tooltip: '复制当前调色配方', onPressed: () { setState(() => _clipboardGrade = _grade); widget.state.showToast('已复制当前调色与胶片配方'); }),
                        _toolbarIconBtn(icon: Icons.paste_rounded, tooltip: '粘贴调色配方到当前照片', onPressed: _clipboardGrade == null ? null : () => _updateGrade(_grade.copyColorFrom(_clipboardGrade!), immediate: true)),
                        if (widget.photos.length > 1)
                          _toolbarIconBtn(icon: Icons.done_all_rounded, tooltip: '将当前色彩/曲线/胶片参数同步应用到队列全部照片', onPressed: _applyCurrentGradeToAllPhotos),
                        Tooltip(
                          message: '一键还原至未调色状态（保留旋转/翻转/裁剪，按 Ctrl+Z 可撤销）',
                          child: Opacity(
                            opacity: g.isIdentity ? 0.45 : 1.0,
                            child: GlassCapsule(
                              key: const ValueKey('color_restore_original_btn'),
                              label: '还原原图',
                              icon: Icons.history_rounded,
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                              onTap: g.isIdentity
                                  ? () {}
                                  : () {
                                      _updateGrade(
                                        ColorGradeState(
                                          rotationQuarter: g.rotationQuarter,
                                          straightenDeg: g.straightenDeg,
                                          flipH: g.flipH,
                                          flipV: g.flipV,
                                          cropLeft: g.cropLeft,
                                          cropTop: g.cropTop,
                                          cropRight: g.cropRight,
                                          cropBottom: g.cropBottom,
                                          cropAspect: g.cropAspect,
                                        ),
                                        immediate: true,
                                      );
                                      widget.state.showToast('已还原色彩（保留旋转/裁剪），按 Ctrl+Z 可撤销');
                                    },
                            ),
                          ),
                        ),
                        PopupMenuButton<String>(
                          key: const ValueKey('color_restore_menu_btn'),
                          tooltip: '更多还原选项',
                          padding: EdgeInsets.zero,
                          onSelected: (v) {
                            if (v == 'all') {
                              _updateGrade(const ColorGradeState(), immediate: true);
                              widget.state.showToast('已彻底还原全部调色、旋转与裁剪（按 Ctrl+Z 可撤销）');
                            }
                          },
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              value: 'all',
                              enabled: !g.isIdentity,
                              child: const Text('彻底还原（含旋转与裁剪）'),
                            ),
                          ],
                          child: Icon(Icons.arrow_drop_down_rounded, size: 18, color: g.isIdentity ? HaloColors.inkMuted.withValues(alpha: 0.45) : HaloColors.inkSecondary),
                        ),
                        Container(width: 1, height: 18, margin: const EdgeInsets.symmetric(horizontal: 6), color: HaloColors.hairline),
                        Tooltip(
                          message: 'Lightroom 风格一键自动：线性光曝光 + 局部高光阴影 + 自动白平衡',
                          child: GlassCapsule(label: '一键自动', icon: Icons.auto_awesome_rounded, padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5), onTap: () => _applyAutoTone(withWb: true)),
                        ),
                      ],
                    ),
                    const SizedBox(width: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        PopupMenuButton<String>(
                          tooltip: '更多导出选项',
                          onSelected: (v) {
                            if (v == 'cube') _exportCubeLut();
                            if (v == 'batch') _batchExportModifiedPhotos();
                          },
                          itemBuilder: (_) => [
                            const PopupMenuItem(value: 'cube', child: Text('导出 33³ .cube LUT')),
                            PopupMenuItem(value: 'batch', enabled: modifiedCount > 0 && !_exporting, child: Text('批量导出已调色照片 ($modifiedCount 张)')),
                          ],
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                            decoration: BoxDecoration(borderRadius: BorderRadius.circular(7), color: HaloColors.surfaceSunken, border: Border.all(color: HaloColors.hairline)),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.more_horiz_rounded, size: 15, color: HaloColors.inkSecondary),
                                const SizedBox(width: 3),
                                Text('更多导出', style: TextStyle(fontSize: 10.5, color: HaloColors.inkSecondary)),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        GlassButton(label: _exporting ? '导出中…' : '导出成片', icon: Icons.file_download_outlined, primary: true, compact: true, onPressed: _exporting ? null : _exportCurrentPhoto),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), color: HaloColors.wellDark, border: Border.all(color: HaloColors.hairline)),
              clipBehavior: Clip.antiAlias,
              child: _loadingPhoto
                  ? Center(child: CircularProgressIndicator(color: HaloColors.tealBright))
                  : (_gradedImg == null && _originalImg == null)
                      ? Center(child: Text('等待渲染预览…', style: TextStyle(color: HaloColors.inkMuted)))
                      : LayoutBuilder(
                          builder: (_, constraints) {
                            final orig = _originalImg ?? _gradedImg!;
                            final eff = _gradedImg ?? _originalImg!;
                            if (_activeTab == 'crop') return _buildInteractiveCropOverlay(eff, constraints);
                            if (_viewMode == 'side_by_side' && !_holdBefore) {
                              return Row(
                                children: [
                                  Expanded(child: Stack(fit: StackFit.expand, children: [InteractiveViewer(maxScale: 5.0, child: Center(child: RawImage(image: orig, fit: BoxFit.contain))), Positioned(left: 10, bottom: 10, child: GlassBadge(label: '原图 Before', color: HaloColors.inkSecondary))])),
                                  Container(width: 1.5, color: HaloColors.hairlineStrong),
                                  Expanded(child: Stack(fit: StackFit.expand, children: [InteractiveViewer(maxScale: 5.0, child: Center(child: RawImage(image: eff, fit: BoxFit.contain))), Positioned(right: 10, bottom: 10, child: GlassBadge(label: '调色后 After', color: HaloColors.tealBright))])),
                                ],
                              );
                            }
                            if (_viewMode == 'split' && !_holdBefore) {
                              final splitX = constraints.maxWidth * _splitPos;
                              return MouseRegion(
                                cursor: SystemMouseCursors.resizeLeftRight,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onHorizontalDragUpdate: (d) => setState(() => _splitPos = (d.localPosition.dx / constraints.maxWidth).clamp(0.05, 0.95)),
                                  onTapDown: (d) => setState(() => _splitPos = (d.localPosition.dx / constraints.maxWidth).clamp(0.05, 0.95)),
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      RawImage(image: eff, fit: BoxFit.contain),
                                      ClipRect(clipper: _LeftSplitClipper(_splitPos), child: RawImage(image: orig, fit: BoxFit.contain)),
                                      Positioned(left: splitX - 1, top: 0, bottom: 0, child: Container(width: 2, color: HaloColors.tealBright)),
                                      Positioned(
                                        left: splitX - 15,
                                        top: constraints.maxHeight / 2 - 15,
                                        child: Container(
                                          width: 30,
                                          height: 30,
                                          decoration: BoxDecoration(shape: BoxShape.circle, color: HaloColors.surface.withValues(alpha: 0.92), border: Border.all(color: HaloColors.tealBright, width: 1.8)),
                                          child: Icon(Icons.code_rounded, size: 16, color: HaloColors.tealBright),
                                        ),
                                      ),
                                      Positioned(left: 10, bottom: 10, child: GlassBadge(label: '原图 Before', color: HaloColors.inkSecondary)),
                                      Positioned(right: 10, bottom: 10, child: GlassBadge(label: '调色后 After', color: HaloColors.tealBright)),
                                    ],
                                  ),
                                ),
                              );
                            }
                            return InteractiveViewer(maxScale: 5.0, child: Center(child: RawImage(image: showOrig ? orig : eff, fit: BoxFit.contain)));
                          },
                        ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              if (_rendering) ...[
                SizedBox(width: 11, height: 11, child: CircularProgressIndicator(strokeWidth: 1.6, color: HaloColors.tealBright)),
                const SizedBox(width: 6),
              ],
              Expanded(child: Text(_statusMsg ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10.5, color: HaloColors.inkMuted))),
              Text('Space 对比 · Ctrl+Z 撤销 · ←/→ 切图 · 双击归零', style: TextStyle(fontSize: 9.5, color: HaloColors.inkMuted.withValues(alpha: 0.78))),
              if (g.filmLutTitle != null) ...[
                const SizedBox(width: 8),
                GlassBadge(label: '胶片 · ${g.filmLutTitle}', color: HaloColors.tealBright),
              ],
            ],
          ),
          const SizedBox(height: 7),
          PortraitHandoffCard(
            busy: _sendingToPortrait,
            hasModifiedGrade: !g.isIdentity,
            modifiedCount: modifiedCount,
            linkedToPortrait: _currentPath != null && widget.state.linkedPortraitPathFor(_currentPath!) != null,
            onSendCurrent: _currentPath == null ? null : () => _sendCurrentPhotoToPortrait(),
            onSendAsCopy: _currentPath == null ? null : () => _sendCurrentPhotoToPortrait(forceNewCopy: true),
            onSendAllModified: modifiedCount > 1 ? _sendAllModifiedToPortrait : null,
          ),
        ],
      ),
    );
  }

  Widget _buildRightWorkbench() {
    final g = _grade;
    const tabs = [
      (id: 'presets', label: '预设', icon: Icons.auto_fix_high_rounded, tip: '40 套分类 LR 风格 + 204 套完整胶片 LUT 实时预览'),
      (id: 'basic', label: '基础', icon: Icons.tune_rounded, tip: '线性光自动调色 · 自动白平衡 · 曝光对比 · 质感细节'),
      (id: 'curve', label: '曲线', icon: Icons.show_chart_rounded, tip: '4 通道交互式色调曲线（明度 / 红 / 绿 / 蓝）'),
      (id: 'mask', label: '蒙版', icon: Icons.auto_fix_normal_rounded, tip: 'AI 人物局部提亮与背景压暗保护'),
      (id: 'crop', label: '裁剪', icon: Icons.crop_rotate_rounded, tip: '构图比例裁剪 · -15°~+15° 自由拉直 · 旋转翻转'),
      (id: 'hsl', label: 'HSL', icon: Icons.color_lens_outlined, tip: '8 色相精准混色器（点色即调）'),
      (id: 'grading', label: '分级', icon: Icons.tonality_rounded, tip: '阴影 / 中间调 / 高光可视化色轮分级'),
      (id: 'film', label: '胶片', icon: Icons.movie_filter_outlined, tip: '胶片 LUT 强度 · 35mm 颗粒 · 漏光烧片'),
      (id: 'ai', label: 'AI', icon: Icons.auto_awesome_rounded, tip: 'AI 色彩逆向 · 3 档方案 · 我的配方'),
    ];
    bool tabModified(String id) => switch (id) {
          'presets' => g.activeLrPresetId != null || g.filmLutAsset != null,
          'basic' => g.isBasicModified,
          'curve' => g.isCurvesModified,
          'mask' => g.isMaskModified,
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
                Container(
                  height: 62,
                  width: double.infinity,
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), color: HaloColors.wellDark, border: Border.all(color: HaloColors.hairline)),
                  child: _histogram == null
                      ? Center(child: Text('RGB 直方图', style: TextStyle(fontSize: 10.5, color: HaloColors.inkMuted)))
                      : CustomPaint(painter: _ColorHistogramPainter(_histogram!), size: Size.infinite),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: _activeTab == 'presets'
                      ? _buildPresetsWorkbench()
                      : ListView(key: const ValueKey('color_grading_controls_list'), children: _buildActiveTabContent()),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 6),
        Container(
          width: 54,
          padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: HaloColors.sidebar, border: Border.all(color: HaloColors.hairline)),
          child: SingleChildScrollView(
            child: Column(
              children: [
                for (final tab in tabs)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Tooltip(
                      message: tab.tip,
                      child: InkWell(
                        key: ValueKey('color_tab_${tab.id}'),
                        borderRadius: BorderRadius.circular(9),
                        onTap: () {
                          final wasCrop = _activeTab == 'crop';
                          final wasMask = _activeTab == 'mask';
                          setState(() => _activeTab = tab.id);
                          if (wasCrop != (tab.id == 'crop') || wasMask != (tab.id == 'mask')) _scheduleRender(immediate: true);
                          if (tab.id == 'presets') _scheduleVisiblePresetThumbs();
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 140),
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(vertical: 6.5),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(9),
                            color: _activeTab == tab.id ? HaloColors.tealSoftBg : Colors.transparent,
                            border: Border.all(color: _activeTab == tab.id ? HaloColors.teal.withValues(alpha: 0.55) : Colors.transparent, width: 0.9),
                          ),
                          child: Stack(
                            clipBehavior: Clip.none,
                            alignment: Alignment.center,
                            children: [
                              Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(tab.icon, size: 17, color: _activeTab == tab.id ? HaloColors.tealBright : HaloColors.inkSecondary),
                                  const SizedBox(height: 1.5),
                                  Text(tab.label, style: TextStyle(fontSize: 9.5, fontWeight: _activeTab == tab.id ? FontWeight.w700 : FontWeight.w500, color: _activeTab == tab.id ? HaloColors.tealBright : HaloColors.inkMuted)),
                                ],
                              ),
                              if (tabModified(tab.id))
                                Positioned(top: -1, right: 5, child: Container(width: 5.5, height: 5.5, decoration: BoxDecoration(shape: BoxShape.circle, color: HaloColors.tealBright))),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPresetsWorkbench() {
    final g = _grade;
    final activeLrPreset = g.activeLrPresetId == null ? null : _allLrPresets.where((e) => e.id == g.activeLrPresetId).firstOrNull;
    final activeFilmLut = g.filmLutId == null ? null : _filmLuts.where((e) => e.id == g.filmLutId).firstOrNull;

    Widget? detailBanner;
    if (_hoveredPresetKind == 'lr' && _hoveredLrPreset != null) {
      final p = _hoveredLrPreset!;
      detailBanner = PresetDetailBanner(title: p.name, category: p.category, summary: p.tagline, toneStyle: p.toneStyle, lightTip: p.lightTip, scenes: p.scenes, isHovering: true);
    } else if (_hoveredPresetKind == 'film' && _hoveredFilmLut != null) {
      final f = _hoveredFilmLut!;
      final info = f.guide;
      detailBanner = PresetDetailBanner(title: f.title, category: filmCategoryLabel(f.category), summary: info.summary, toneStyle: info.toneStyle, lightTip: info.lightTip, scenes: info.scenes, isHovering: true);
    } else if (_presetSubMode != 'film' && activeLrPreset != null) {
      detailBanner = PresetDetailBanner(title: activeLrPreset.name, category: activeLrPreset.category, summary: activeLrPreset.tagline, toneStyle: activeLrPreset.toneStyle, lightTip: activeLrPreset.lightTip, scenes: activeLrPreset.scenes);
    } else if (_presetSubMode == 'film' && activeFilmLut != null) {
      final info = activeFilmLut.guide;
      detailBanner = PresetDetailBanner(title: activeFilmLut.title, category: filmCategoryLabel(activeFilmLut.category), summary: info.summary, toneStyle: info.toneStyle, lightTip: info.lightTip, scenes: info.scenes);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(2.5),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), color: HaloColors.surfaceSunken, border: Border.all(color: HaloColors.hairline)),
          child: Row(
            children: [
              for (final (mode, lbl) in [('lr', 'LR 风格 (${kBuiltInLrPresets.length})'), ('film', '胶片 (${_filmLuts.length})'), ('mine', '我的 (${_customPresets.length})')])
                Expanded(
                  child: GestureDetector(
                    onTap: () {
                      setState(() {
                        _presetSubMode = mode;
                        _hoveredPresetKind = null;
                      });
                      _scheduleVisiblePresetThumbs();
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(6),
                        color: _presetSubMode == mode ? HaloColors.tealSoftBg : Colors.transparent,
                        border: Border.all(color: _presetSubMode == mode ? HaloColors.teal.withValues(alpha: 0.55) : Colors.transparent),
                      ),
                      child: Center(child: Text(lbl, style: TextStyle(fontSize: 10.5, fontWeight: _presetSubMode == mode ? FontWeight.w700 : FontWeight.w500, color: _presetSubMode == mode ? HaloColors.tealBright : HaloColors.inkSecondary))),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: TextField(
                decoration: InputDecoration(
                  isDense: true,
                  hintText: _presetSubMode == 'film' ? '搜索胶片（Kodak / Fuji / 黑白）…' : '搜索预设名称、场景或风格…',
                  hintStyle: TextStyle(fontSize: 10.5, color: HaloColors.inkMuted),
                  prefixIcon: Icon(Icons.search_rounded, size: 14, color: HaloColors.inkMuted),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(7)),
                ),
                style: TextStyle(fontSize: 11, color: HaloColors.ink),
                onChanged: (v) {
                  setState(() {
                    if (_presetSubMode == 'film') {
                      _filmSearch = v;
                      _filmDisplayLimit = 24;
                    } else {
                      _lrSearch = v;
                    }
                  });
                  _scheduleVisiblePresetThumbs();
                },
              ),
            ),
            const SizedBox(width: 6),
            Tooltip(
              message: '将当前照片调色保存为「我的预设」',
              child: InkWell(
                borderRadius: BorderRadius.circular(7),
                onTap: _saveCurrentAsCustomPreset,
                child: Container(
                  height: 31,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(7), color: HaloColors.surfaceSunken, border: Border.all(color: HaloColors.hairline)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.bookmark_add_outlined, size: 14, color: HaloColors.tealBright), const SizedBox(width: 3), Text('存预设', style: TextStyle(fontSize: 10, color: HaloColors.tealBright))]),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (_presetSubMode == 'lr')
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final cat in kLrPresetCategories)
                GlassCapsule(label: cat, selected: _lrCategory == cat, padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5), onTap: () { setState(() => _lrCategory = cat); _scheduleVisiblePresetThumbs(); }),
            ],
          )
        else if (_presetSubMode == 'film')
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final (cat, lbl) in kFilmCategories)
                GlassCapsule(label: lbl, selected: _filmCategory == cat, padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5), onTap: () { setState(() { _filmCategory = cat; _filmDisplayLimit = 24; }); _scheduleVisiblePresetThumbs(); }),
            ],
          ),
        if (_presetSubMode != 'film' && activeLrPreset != null) ...[
          const SizedBox(height: 4),
          _slider('预设强度 · ${activeLrPreset.name}', g.lrPresetStrength, 0.0, 1.5, defaultValue: 1.0, display: '${(g.lrPresetStrength * 100).round()}%', onChanged: (v) => _updateGrade(g.applyLrPreset(activeLrPreset, strength: v), recordUndo: false), onEnd: (v) => _updateGrade(g.applyLrPreset(activeLrPreset, strength: v), immediate: true)),
        ] else if (_presetSubMode == 'film' && g.filmLutAsset != null) ...[
          const SizedBox(height: 4),
          _slider('胶片强度 · ${g.filmLutTitle ?? ""}', g.filmStrength, 0.0, 1.0, defaultValue: 0.75, display: '${(g.filmStrength * 100).round()}%', onChanged: (v) => _updateGrade(g.copyWith(filmStrength: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(filmStrength: v), immediate: true)),
        ] else
          const SizedBox(height: 6),
        Expanded(child: _buildPresetGridBody()),
        if (detailBanner != null) ...[const SizedBox(height: 6), detailBanner],
      ],
    );
  }

  Widget _buildPresetGridBody() {
    final g = _grade;
    if (_presetSubMode == 'mine') {
      if (_customPresets.isEmpty) {
        return Center(child: Text('还没有保存自定义预设。\n调好满意的色彩后点击右上「存预设」，即可持久化保存在本机。', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: HaloColors.inkMuted, height: 1.5)));
      }
      return GridView.builder(
        padding: const EdgeInsets.only(bottom: 4),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, crossAxisSpacing: 6, mainAxisSpacing: 6, childAspectRatio: 0.96),
        itemCount: _customPresets.length,
        itemBuilder: (_, idx) {
          final p = _customPresets[idx];
          return PresetThumbCard(
            title: p.name,
            shortTag: p.tagline,
            badgeLabel: '我的',
            swatches: p.swatches,
            selected: g.activeLrPresetId == p.id,
            isFavorite: _favoritePresetIds.contains(p.id),
            previewImage: _presetThumbs['lr:${p.id}'],
            onTap: () { _updateGrade(g.applyLrPreset(p, strength: 1.0), immediate: true); widget.state.showToast('已应用自定义预设「${p.name}」'); },
            onToggleFavorite: () => _toggleFavorite(p.id),
            onHoverChanged: (h) => _onHoverLrPreset(p, h),
            trailingAction: InkWell(onTap: () => _deleteCustomPreset(p), child: Icon(Icons.delete_outline_rounded, size: 14, color: HaloColors.inkMuted)),
          );
        },
      );
    }

    if (_presetSubMode == 'film') {
      final allFiltered = _filteredFilmLuts();
      final visible = allFiltered.take(_filmDisplayLimit).toList();
      final hasMore = allFiltered.length > visible.length;
      if (allFiltered.isEmpty) return Center(child: Text('未找到匹配的胶片 LUT', style: TextStyle(fontSize: 11, color: HaloColors.inkMuted)));
      return CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  Text('共 ${allFiltered.length} 套胶片预设', style: TextStyle(fontSize: 10, color: HaloColors.inkMuted)),
                  const Spacer(),
                  if (g.filmLutAsset != null)
                    InkWell(onTap: () => _updateGrade(g.copyWith(filmLutId: null, filmLutTitle: null, filmLutAsset: null), immediate: true), child: Text('移除胶片滤镜', style: TextStyle(fontSize: 10, color: HaloColors.tealBright))),
                ],
              ),
            ),
          ),
          SliverGrid(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, crossAxisSpacing: 6, mainAxisSpacing: 6, childAspectRatio: 0.96),
            delegate: SliverChildBuilderDelegate((_, idx) {
              final item = visible[idx];
              final favKey = 'film:${item.id}';
              return PresetThumbCard(
                title: item.title,
                shortTag: item.guide.shortTag,
                badgeLabel: filmCategoryLabel(item.category),
                swatches: item.swatches,
                selected: g.filmLutId == item.id,
                isFavorite: _favoritePresetIds.contains(favKey),
                previewImage: _presetThumbs[favKey],
                onTap: () { _updateGrade(g.copyWith(filmLutId: item.id, filmLutTitle: item.title, filmLutAsset: item.assetPath, filmStrength: g.filmStrength < 0.05 ? 0.75 : g.filmStrength), immediate: true); widget.state.showToast('已套用胶片「${item.title}」'); },
                onToggleFavorite: () => _toggleFavorite(favKey),
                onHoverChanged: (h) => _onHoverFilmLut(item, h),
              );
            }, childCount: visible.length),
          ),
          if (hasMore)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: OutlinedButton(
                  onPressed: () { setState(() => _filmDisplayLimit += 24); _scheduleVisiblePresetThumbs(); },
                  child: Text('加载更多（剩余 ${allFiltered.length - visible.length} 套）', style: TextStyle(fontSize: 10.5, color: HaloColors.tealBright)),
                ),
              ),
            ),
        ],
      );
    }

    final filtered = _filteredLrPresets();
    if (filtered.isEmpty) return Center(child: Text('未找到匹配的 LR 预设', style: TextStyle(fontSize: 11, color: HaloColors.inkMuted)));
    return GridView.builder(
      padding: const EdgeInsets.only(bottom: 4),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, crossAxisSpacing: 6, mainAxisSpacing: 6, childAspectRatio: 0.96),
      itemCount: filtered.length,
      itemBuilder: (_, idx) {
        final p = filtered[idx];
        return PresetThumbCard(
          key: ValueKey('lr_preset_${p.id}'),
          title: p.name,
          shortTag: p.tagline,
          badgeLabel: p.category,
          swatches: p.swatches,
          selected: g.activeLrPresetId == p.id,
          isFavorite: _favoritePresetIds.contains(p.id),
          previewImage: _presetThumbs['lr:${p.id}'],
          onTap: () { _updateGrade(g.applyLrPreset(p, strength: 1.0), immediate: true); widget.state.showToast('已应用 LR 预设「${p.name}」'); },
          onToggleFavorite: () => _toggleFavorite(p.id),
          onHoverChanged: (h) => _onHoverLrPreset(p, h),
        );
      },
    );
  }

  List<Widget> _buildActiveTabContent() => switch (_activeTab) {
        'basic' => _buildBasicTab(),
        'curve' => _buildCurveTab(),
        'mask' => _buildMaskTab(),
        'crop' => _buildCropTab(),
        'hsl' => _buildHslTab(),
        'grading' => _buildGradingTab(),
        'film' => _buildFilmTab(),
        _ => _buildAiTab(),
      };

  List<Widget> _buildCurveTab() {
    final g = _grade;
    return [
      _sectionHeader('4 通道色调曲线', onReset: () {
        final id = identityCurveNodes();
        _updateGrade(g.copyWith(curveMaster: id, curveR: id, curveG: id, curveB: id), immediate: true);
      }),
      ToneCurveEditor(
        curveMaster: g.curveMaster,
        curveR: g.curveR,
        curveG: g.curveG,
        curveB: g.curveB,
        histogram: _histogram,
        onChanged: (ch, nodes) {
          final next = switch (ch) {
            'r' => g.copyWith(curveR: nodes),
            'g' => g.copyWith(curveG: nodes),
            'b' => g.copyWith(curveB: nodes),
            _ => g.copyWith(curveMaster: nodes),
          };
          _updateGrade(next, recordUndo: false);
        },
        onChangeEnd: (ch, nodes) {
          final next = switch (ch) {
            'r' => g.copyWith(curveR: nodes),
            'g' => g.copyWith(curveG: nodes),
            'b' => g.copyWith(curveB: nodes),
            _ => g.copyWith(curveMaster: nodes),
          };
          _updateGrade(next, immediate: true);
        },
      ),
    ];
  }

  List<Widget> _buildMaskTab() {
    final g = _grade;
    final hasMask = g.subjectBoxes.isNotEmpty;
    return [
      _sectionHeader('AI 人物局部蒙版', onReset: hasMask ? () => _updateGrade(g.copyWith(subjectBoxes: const [], subjectLift: 0, subjectWarmth: 0, bgDarken: 0, bgDesaturate: 0), immediate: true) : null),
      Text('逆光人像神器：仅提亮人物面部与上半身，同时柔和压暗或降低杂乱背景饱和度。', style: TextStyle(fontSize: 10.5, color: HaloColors.inkMuted, height: 1.4)),
      const SizedBox(height: 8),
      Row(
        children: [
          Expanded(
            child: GlassButton(
              label: _detectingSubject ? 'AI 识别中…' : 'AI 识别人物蒙版',
              icon: Icons.face_retouching_natural_rounded,
              primary: true,
              compact: true,
              onPressed: _detectingSubject ? null : _detectSubjectMaskWithAi,
            ),
          ),
          const SizedBox(width: 6),
          GlassButton(
            label: '居中框',
            icon: Icons.crop_free_rounded,
            compact: true,
            onPressed: () {
              _updateGrade(g.copyWith(subjectBoxes: const [SubjectMaskBox(x0: 0.34, y0: 0.20, x1: 0.66, y1: 0.56)], subjectLift: g.subjectLift.abs() < 1e-3 ? 0.25 : g.subjectLift), immediate: true);
              setState(() => _maskStatus = '已添加居中人像蒙版框。');
            },
          ),
        ],
      ),
      if (_maskStatus != null) ...[
        const SizedBox(height: 6),
        Text(_maskStatus!, style: TextStyle(fontSize: 10, color: HaloColors.inkSecondary, height: 1.35)),
      ],
      if (hasMask) ...[
        const SizedBox(height: 6),
        Row(
          children: [
            Text('叠加预览青色蒙版区域', style: TextStyle(fontSize: 11, color: HaloColors.inkSecondary)),
            const Spacer(),
            Switch(
              value: _previewMaskOverlay,
              onChanged: (v) {
                setState(() => _previewMaskOverlay = v);
                _scheduleRender(immediate: true);
              },
            ),
          ],
        ),
        _slider('人物提亮 / 压暗', g.subjectLift, -1.0, 1.0, display: '${(g.subjectLift * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(subjectLift: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(subjectLift: v), immediate: true)),
        _slider('人物肤色暖润', g.subjectWarmth, -1.0, 1.0, display: '${(g.subjectWarmth * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(subjectWarmth: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(subjectWarmth: v), immediate: true)),
        Divider(height: 14, color: HaloColors.hairline),
        _slider('背景亮度', g.bgDarken, -1.0, 1.0, display: '${(g.bgDarken * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(bgDarken: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(bgDarken: v), immediate: true)),
        _slider('背景饱和度', g.bgDesaturate, -1.0, 1.0, display: '${(g.bgDesaturate * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(bgDesaturate: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(bgDesaturate: v), immediate: true)),
      ],
    ];
  }

  List<Widget> _buildBasicTab() {
    final g = _grade;
    return [
      _sectionHeader('光影与白平衡（线性光引擎）', onReset: () => _updateGrade(g.copyWith(exposure: 0, contrast: 0, highlights: 0, shadows: 0, whites: 0, blacks: 0, temperature: 0, tint: 0, saturation: 0, clarity: 0, dehaze: 0, sharpen: 0, vignette: 0), immediate: true)),
      Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(child: GlassButton(key: const ValueKey('basic_auto_tone_btn'), label: '自动调色 (Auto)', icon: Icons.brightness_auto_rounded, primary: true, compact: true, onPressed: () => _applyAutoTone(withWb: false))),
                const SizedBox(width: 6),
                Expanded(child: GlassButton(key: const ValueKey('basic_auto_wb_btn'), label: '自动白平衡 (WB)', icon: Icons.wb_auto_outlined, compact: true, onPressed: _applyAutoWhiteBalanceOnly)),
              ],
            ),
            const SizedBox(height: 4),
            SizedBox(
              width: double.infinity,
              child: TextButton.icon(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(vertical: 3), foregroundColor: HaloColors.tealBright),
                onPressed: () => _applyAutoTone(withWb: true),
                icon: const Icon(Icons.auto_awesome_rounded, size: 13.5),
                label: const Text('一键自动（影调 + 白平衡）', style: TextStyle(fontSize: 10.8, fontWeight: FontWeight.w600)),
              ),
            ),
          ],
        ),
      ),
      _slider('曝光 EV', g.exposure, -1.0, 1.0, display: '${g.exposure >= 0 ? '+' : ''}${(g.exposure * 2.0).toStringAsFixed(2)}', onChanged: (v) => _updateGrade(g.copyWith(exposure: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(exposure: v), immediate: true)),
      _slider('对比度', g.contrast, -1.0, 1.0, display: '${(g.contrast * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(contrast: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(contrast: v), immediate: true)),
      _slider('高光', g.highlights, -1.0, 1.0, display: '${(g.highlights * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(highlights: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(highlights: v), immediate: true)),
      _slider('阴影', g.shadows, -1.0, 1.0, display: '${(g.shadows * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(shadows: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(shadows: v), immediate: true)),
      _slider('白色色阶', g.whites, -1.0, 1.0, display: '${(g.whites * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(whites: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(whites: v), immediate: true)),
      _slider('黑色色阶', g.blacks, -1.0, 1.0, display: '${(g.blacks * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(blacks: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(blacks: v), immediate: true)),
      Divider(height: 14, color: HaloColors.hairline),
      _slider('色温（冷 ↔ 暖）', g.temperature, -1.0, 1.0, display: '${(g.temperature * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(temperature: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(temperature: v), immediate: true)),
      _slider('色调（绿 ↔ 品红）', g.tint, -1.0, 1.0, display: '${(g.tint * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(tint: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(tint: v), immediate: true)),
      _slider('饱和度', g.saturation, -1.0, 1.0, display: '${(g.saturation * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(saturation: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(saturation: v), immediate: true)),
      Divider(height: 14, color: HaloColors.hairline),
      Text('质感与细节', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: HaloColors.ink)),
      const SizedBox(height: 4),
      _slider('清晰度 Clarity', g.clarity, -1.0, 1.0, display: '${(g.clarity * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(clarity: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(clarity: v), immediate: true)),
      _slider('去朦胧 Dehaze', g.dehaze, -1.0, 1.0, display: '${(g.dehaze * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(dehaze: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(dehaze: v), immediate: true)),
      _slider('锐化 Sharpen', g.sharpen, 0.0, 1.0, display: '${(g.sharpen * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(sharpen: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(sharpen: v), immediate: true)),
      _slider('暗角 Vignette', g.vignette, -1.0, 1.0, display: '${(g.vignette * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(vignette: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(vignette: v), immediate: true)),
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
    final targetRatio = switch (aspectId) { 'orig' => imgAspect, '1:1' => 1.0, '4:3' => 4.0 / 3.0, '3:2' => 3.0 / 2.0, '4:5' => 4.0 / 5.0, '16:9' => 16.0 / 9.0, '9:16' => 9.0 / 16.0, _ => imgAspect };
    final double wNorm = targetRatio > imgAspect ? 1.0 : (targetRatio / imgAspect).clamp(0.1, 1.0);
    final double hNorm = targetRatio > imgAspect ? (imgAspect / targetRatio).clamp(0.1, 1.0) : 1.0;
    final l = (1.0 - wNorm) * 0.5;
    final t = (1.0 - hNorm) * 0.5;
    _updateGrade(g.copyWith(cropAspect: aspectId, cropLeft: l, cropTop: t, cropRight: l + wNorm, cropBottom: t + hNorm), immediate: false);
  }

  List<Widget> _buildCropTab() {
    final g = _grade;
    const ratios = [('free', '自由'), ('orig', '原比例'), ('1:1', '1:1'), ('4:3', '4:3'), ('3:2', '3:2'), ('4:5', '4:5'), ('16:9', '16:9'), ('9:16', '9:16')];
    return [
      _sectionHeader('裁剪与自由拉直', onReset: () => _updateGrade(g.copyWith(rotationQuarter: 0, straightenDeg: 0.0, flipH: false, flipV: false, cropLeft: 0.0, cropTop: 0.0, cropRight: 1.0, cropBottom: 1.0, cropAspect: 'free'), immediate: true)),
      Text('直接在左侧画布拖动裁剪框四边/四角或框内平移；切换回其他分类或导出时自动应用裁剪。', style: TextStyle(fontSize: 10.5, color: HaloColors.inkMuted, height: 1.4)),
      const SizedBox(height: 8),
      Wrap(spacing: 5, runSpacing: 5, children: [for (final (id, lbl) in ratios) GlassCapsule(label: lbl, selected: g.cropAspect == id, padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4), onTap: () => _applyCropAspect(id))]),
      Divider(height: 16, color: HaloColors.hairline),
      _slider('自由角度拉直（自动防黑边）', g.straightenDeg, -15.0, 15.0, display: '${g.straightenDeg >= 0 ? '+' : ''}${g.straightenDeg.toStringAsFixed(1)}°', onChanged: (v) => _updateGrade(g.copyWith(straightenDeg: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(straightenDeg: v), immediate: true)),
      const SizedBox(height: 6),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          GlassButton(label: '左旋 90°', icon: Icons.rotate_left_rounded, compact: true, onPressed: () => _updateGrade(g.copyWith(rotationQuarter: g.rotationQuarter - 1), immediate: true)),
          GlassButton(label: '右旋 90°', icon: Icons.rotate_right_rounded, compact: true, onPressed: () => _updateGrade(g.copyWith(rotationQuarter: g.rotationQuarter + 1), immediate: true)),
          GlassCapsule(label: '水平镜像', icon: Icons.flip_rounded, selected: g.flipH, onTap: () => _updateGrade(g.copyWith(flipH: !g.flipH), immediate: true)),
          GlassCapsule(label: '垂直翻转', icon: Icons.flip_rounded, selected: g.flipV, onTap: () => _updateGrade(g.copyWith(flipV: !g.flipV), immediate: true)),
        ],
      ),
      const SizedBox(height: 12),
      SizedBox(width: double.infinity, child: GlassButton(label: '完成裁剪并查看成片', icon: Icons.check_rounded, primary: true, compact: true, onPressed: () { setState(() => _activeTab = 'basic'); _scheduleRender(immediate: true); })),
    ];
  }

  Widget _buildInteractiveCropOverlay(ui.Image img, BoxConstraints constraints) {
    final g = _grade;
    final boxW = constraints.maxWidth;
    final boxH = constraints.maxHeight;
    final imgAspect = img.width / math.max(1, img.height);
    final boxAspect = boxW / math.max(1, boxH);
    final double fitW = boxAspect > imgAspect ? boxH * imgAspect : boxW;
    final double fitH = boxAspect > imgAspect ? boxH : boxW / imgAspect;
    final offX = (boxW - fitW) * 0.5;
    final offY = (boxH - fitH) * 0.5;
    final imgRect = Rect.fromLTWH(offX, offY, fitW, fitH);
    final cropRect = Rect.fromLTRB(offX + g.cropLeft * fitW, offY + g.cropTop * fitH, offX + g.cropRight * fitW, offY + g.cropBottom * fitH);
    Offset toNorm(Offset local) => Offset(((local.dx - offX) / math.max(1.0, fitW)).clamp(0.0, 1.0), ((local.dy - offY) / math.max(1.0, fitH)).clamp(0.0, 1.0));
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
      return cropRect.contains(local) ? 'move' : '';
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (d) { _cropDragHandle = pickHandle(d.localPosition); _cropDragPrevNorm = toNorm(d.localPosition); },
      onPanUpdate: (d) {
        final handle = _cropDragHandle;
        final prev = _cropDragPrevNorm;
        if (handle == null || handle.isEmpty || prev == null) return;
        final cur = toNorm(d.localPosition);
        final dx = cur.dx - prev.dx;
        final dy = cur.dy - prev.dy;
        _cropDragPrevNorm = cur;
        var l = g.cropLeft, t = g.cropTop, r = g.cropRight, b = g.cropBottom;
        const minSpan = 0.08;
        if (handle == 'move') {
          final wSpan = r - l, hSpan = b - t;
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
        _updateGrade(g.copyWith(cropLeft: l, cropTop: t, cropRight: r, cropBottom: b, cropAspect: 'free'), recordUndo: false, immediate: false);
      },
      onPanEnd: (_) { _cropDragHandle = null; _cropDragPrevNorm = null; },
      child: Stack(fit: StackFit.expand, children: [RawImage(image: img, fit: BoxFit.contain), CustomPaint(painter: _CropBoxOverlayPainter(imgRect: imgRect, cropRect: cropRect))]),
    );
  }

  List<Widget> _buildHslTab() {
    final g = _grade;
    const bandColors = [Color(0xFFE5484D), Color(0xFFF76B15), Color(0xFFF5D90A), Color(0xFF46A758), Color(0xFF12A594), Color(0xFF3E63DD), Color(0xFF8E4EC6), Color(0xFFD6409F)];
    final idx = _selectedHslBand.clamp(0, 7);
    List<double> withAt(List<double> list, int i, double v) => List<double>.from(list)..[i] = v;
    return [
      _sectionHeader('8 色相混色器 · ${hslBandLabels[idx]}', onReset: () => _updateGrade(g.copyWith(hslHue: const [0, 0, 0, 0, 0, 0, 0, 0], hslSat: const [0, 0, 0, 0, 0, 0, 0, 0], hslLum: const [0, 0, 0, 0, 0, 0, 0, 0]), immediate: true)),
      const SizedBox(height: 6),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (var i = 0; i < 8; i++)
            InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: () => setState(() => _selectedHslBand = i),
              child: Column(
                children: [
                  Container(width: 24, height: 24, decoration: BoxDecoration(shape: BoxShape.circle, color: bandColors[i], border: Border.all(color: idx == i ? Colors.white : Colors.transparent, width: 2.2))),
                  const SizedBox(height: 3),
                  Text(hslBandLabels[i], style: TextStyle(fontSize: 9.5, fontWeight: idx == i ? FontWeight.w700 : FontWeight.w400, color: idx == i ? HaloColors.ink : HaloColors.inkMuted)),
                ],
              ),
            ),
        ],
      ),
      const SizedBox(height: 12),
      _slider('色相 Hue', g.hslHue[idx], -1.0, 1.0, display: '${(g.hslHue[idx] * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(hslHue: withAt(g.hslHue, idx, v)), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(hslHue: withAt(g.hslHue, idx, v)), immediate: true)),
      _slider('饱和度 Saturation', g.hslSat[idx], -1.0, 1.0, display: '${(g.hslSat[idx] * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(hslSat: withAt(g.hslSat, idx, v)), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(hslSat: withAt(g.hslSat, idx, v)), immediate: true)),
      _slider('明度 Luminance', g.hslLum[idx], -1.0, 1.0, display: '${(g.hslLum[idx] * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(hslLum: withAt(g.hslLum, idx, v)), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(hslLum: withAt(g.hslLum, idx, v)), immediate: true)),
    ];
  }

  List<Widget> _buildGradingTab() {
    final g = _grade;
    final z = _selectedGradeZone.clamp(0, 2);
    List<double> withAt(List<double> list, int i, double v) => List<double>.from(list)..[i] = v;
    return [
      _sectionHeader('三区可视化色轮 (双击复位)', onReset: () => _updateGrade(g.copyWith(gradingHue: const [0, 0, 0], gradingSat: const [0, 0, 0], gradingLum: const [0, 0, 0], gradingBalance: 0.0), immediate: true)),
      const SizedBox(height: 6),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (var i = 0; i < 3; i++)
            ColorGradingWheel(
              label: gradingZoneLabels[i],
              hue: g.gradingHue[i],
              saturation: g.gradingSat[i],
              selected: z == i,
              size: 92,
              onSelect: () => setState(() => _selectedGradeZone = i),
              onChanged: (hue, sat) => _updateGrade(g.copyWith(gradingHue: withAt(g.gradingHue, i, hue), gradingSat: withAt(g.gradingSat, i, sat)), recordUndo: false),
              onChangeEnd: (hue, sat) => _updateGrade(g.copyWith(gradingHue: withAt(g.gradingHue, i, hue), gradingSat: withAt(g.gradingSat, i, sat)), immediate: true),
              onReset: () => _updateGrade(g.copyWith(gradingHue: withAt(g.gradingHue, i, 0), gradingSat: withAt(g.gradingSat, i, 0), gradingLum: withAt(g.gradingLum, i, 0)), immediate: true),
            ),
        ],
      ),
      Divider(height: 16, color: HaloColors.hairline),
      _slider('色相角 · ${gradingZoneLabels[z]}', g.gradingHue[z], 0.0, 360.0, display: '${g.gradingHue[z].round()}°', onChanged: (v) => _updateGrade(g.copyWith(gradingHue: withAt(g.gradingHue, z, v)), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(gradingHue: withAt(g.gradingHue, z, v)), immediate: true)),
      _slider('染色强度', g.gradingSat[z], 0.0, 1.0, display: '${(g.gradingSat[z] * 100).round()}%', onChanged: (v) => _updateGrade(g.copyWith(gradingSat: withAt(g.gradingSat, z, v)), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(gradingSat: withAt(g.gradingSat, z, v)), immediate: true)),
      _slider('明度', g.gradingLum[z], -1.0, 1.0, display: '${(g.gradingLum[z] * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(gradingLum: withAt(g.gradingLum, z, v)), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(gradingLum: withAt(g.gradingLum, z, v)), immediate: true)),
      _slider('阴影/高光平衡', g.gradingBalance, -1.0, 1.0, display: '${(g.gradingBalance * 100).round()}', onChanged: (v) => _updateGrade(g.copyWith(gradingBalance: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(gradingBalance: v), immediate: true)),
    ];
  }

  List<Widget> _buildFilmTab() {
    final g = _grade;
    final activeFilmLut = g.filmLutId == null ? null : _filmLuts.where((e) => e.id == g.filmLutId).firstOrNull;
    const burnLabels = ['无', '轻漏光', '暖边烧片', '双边映画', '随机烧片'];
    return [
      _sectionHeader('胶片质感与颗粒漏光', onReset: () => _updateGrade(g.copyWith(filmLutId: null, filmLutTitle: null, filmLutAsset: null, filmStrength: 0.75, grainLevel: 0.0, burnMode: 0), immediate: true)),
      SizedBox(width: double.infinity, child: GlassButton(label: '打开预设库浏览全部 ${_filmLuts.length} 套胶片预览', icon: Icons.grid_view_rounded, primary: g.filmLutAsset == null, compact: true, onPressed: () { setState(() { _activeTab = 'presets'; _presetSubMode = 'film'; }); _scheduleVisiblePresetThumbs(); })),
      if (activeFilmLut != null) ...[
        const SizedBox(height: 8),
        PresetDetailBanner(title: activeFilmLut.title, category: filmCategoryLabel(activeFilmLut.category), summary: activeFilmLut.guide.summary, toneStyle: activeFilmLut.guide.toneStyle, lightTip: activeFilmLut.guide.lightTip, scenes: activeFilmLut.guide.scenes),
      ],
      const SizedBox(height: 10),
      _slider('胶片 LUT 强度', g.filmStrength, 0.0, 1.0, defaultValue: 0.75, display: '${(g.filmStrength * 100).round()}%', onChanged: (v) => _updateGrade(g.copyWith(filmStrength: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(filmStrength: v), immediate: true)),
      _slider('35mm 胶片颗粒', g.grainLevel, 0.0, 1.0, display: '${(g.grainLevel * 100).round()}%', onChanged: (v) => _updateGrade(g.copyWith(grainLevel: v), recordUndo: false), onEnd: (v) => _updateGrade(g.copyWith(grainLevel: v), immediate: true)),
      const SizedBox(height: 6),
      Text('电影漏光 / 烧片', style: TextStyle(fontSize: 11, color: HaloColors.inkSecondary)),
      const SizedBox(height: 6),
      Wrap(spacing: 5, runSpacing: 5, children: [for (var i = 0; i < burnLabels.length; i++) GlassCapsule(label: burnLabels[i], selected: g.burnMode == i, padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5), onTap: () => _updateGrade(g.copyWith(burnMode: i), immediate: true))]),
    ];
  }

  List<Widget> _buildAiTab() => [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), color: HaloColors.tealSoftBg, border: Border.all(color: HaloColors.teal.withValues(alpha: 0.35))),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [Icon(Icons.auto_awesome_rounded, size: 16, color: HaloColors.tealBright), const SizedBox(width: 6), Text('AI 色彩逆向工作台', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: HaloColors.ink))]),
              const SizedBox(height: 5),
              Text('导入任意参考样片，自动提取 8 色相 + 三区色相角 + 5 分位曲线，一键应用。', style: TextStyle(fontSize: 11, height: 1.45, color: HaloColors.inkSecondary)),
              const SizedBox(height: 8),
              SizedBox(width: double.infinity, child: GlassButton(label: '打开 AI 色彩逆向（3 档方案）', icon: Icons.auto_awesome_rounded, primary: true, compact: true, onPressed: _openAiColorReverse)),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Text('我的 AI 色彩配方 (${_savedRecipes.length})', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: HaloColors.ink)),
        const SizedBox(height: 6),
        if (_savedRecipes.isEmpty)
          Text('暂无已保存配方。', style: TextStyle(fontSize: 11, color: HaloColors.inkMuted))
        else
          for (final r in _savedRecipes)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => _updateGrade(_grade.applyAiRecipe(r), immediate: true),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), color: HaloColors.surfaceSunken, border: Border.all(color: HaloColors.hairline)),
                  child: Row(children: [Icon(Icons.palette_rounded, size: 15, color: HaloColors.tealBright), const SizedBox(width: 8), Expanded(child: Text(r.name, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: HaloColors.ink))), Text('套用', style: TextStyle(fontSize: 11, color: HaloColors.tealBright))]),
                ),
              ),
            ),
      ];

  Widget _sectionHeader(String title, {VoidCallback? onReset}) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(children: [Expanded(child: Text(title, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: HaloColors.ink))), if (onReset != null) InkWell(onTap: onReset, child: Text('重置', style: TextStyle(fontSize: 11, color: HaloColors.tealBright)))]),
      );

  Widget _slider(String label, double value, double min, double max, {double defaultValue = 0.0, required String display, required ValueChanged<double> onChanged, required ValueChanged<double> onEnd}) {
    void reset() { onChanged(defaultValue); onEnd(defaultValue); }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          onDoubleTap: reset,
          child: Row(children: [Expanded(child: Text(label, style: TextStyle(fontSize: 11.2, color: HaloColors.inkSecondary))), Text(display, style: TextStyle(fontSize: 10.8, fontFamily: 'JetBrainsMono', color: (value - defaultValue).abs() > 1e-3 ? HaloColors.tealBright : HaloColors.inkMuted))]),
        ),
        GestureDetector(
          onDoubleTap: reset,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(trackHeight: 2.5, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5), overlayShape: const RoundSliderOverlayShape(overlayRadius: 10)),
            child: Slider(value: value.clamp(min, max), min: min, max: max, onChanged: onChanged, onChangeEnd: onEnd),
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
  bool shouldReclip(covariant _LeftSplitClipper old) => old.fraction != fraction;
}

class _ColorHistogramPainter extends CustomPainter {
  const _ColorHistogramPainter(this.hist);
  final HistogramData hist;
  @override
  void paint(Canvas canvas, Size size) {
    final maxVal = math.max(1, [...hist.r, ...hist.g, ...hist.b].fold<int>(1, (a, b) => a > b ? a : b));
    void draw(List<int> bins, Color color) {
      if (bins.isEmpty) return;
      final p = Path()..moveTo(0, size.height);
      for (var i = 0; i < bins.length; i++) {
        p.lineTo((i / (bins.length - 1)) * size.width, size.height - (bins[i] / maxVal).clamp(0.0, 1.0) * size.height);
      }
      p..lineTo(size.width, size.height)..close();
      canvas.drawPath(p, Paint()..color = color.withValues(alpha: 0.30));
      canvas.drawPath(p, Paint()..color = color.withValues(alpha: 0.85)..style = PaintingStyle.stroke..strokeWidth = 1.0);
    }
    draw(hist.r, const Color(0xFFFF5A67));
    draw(hist.g, const Color(0xFF34D399));
    draw(hist.b, const Color(0xFF4CA3FF));
  }
  @override
  bool shouldRepaint(covariant _ColorHistogramPainter old) => old.hist != hist;
}

class _CropBoxOverlayPainter extends CustomPainter {
  const _CropBoxOverlayPainter({required this.imgRect, required this.cropRect});
  final Rect imgRect;
  final Rect cropRect;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(Path.combine(PathOperation.difference, Path()..addRect(imgRect), Path()..addRect(cropRect)), Paint()..color = const Color(0x96000000));
    final g = Paint()..color = const Color(0x70FFFFFF)..strokeWidth = 0.8;
    for (var i = 1; i <= 2; i++) {
      final gx = cropRect.left + cropRect.width * (i / 3.0);
      final gy = cropRect.top + cropRect.height * (i / 3.0);
      canvas.drawLine(Offset(gx, cropRect.top), Offset(gx, cropRect.bottom), g);
      canvas.drawLine(Offset(cropRect.left, gy), Offset(cropRect.right, gy), g);
    }
    canvas.drawRect(cropRect, Paint()..style = PaintingStyle.stroke..strokeWidth = 1.6..color = Colors.white);
    final c = Paint()..style = PaintingStyle.stroke..strokeWidth = 3.2..strokeCap = StrokeCap.square..color = const Color(0xFF28D6C8);
    const len = 14.0;
    canvas.drawLine(cropRect.topLeft, cropRect.topLeft + const Offset(len, 0), c);
    canvas.drawLine(cropRect.topLeft, cropRect.topLeft + const Offset(0, len), c);
    canvas.drawLine(cropRect.topRight, cropRect.topRight + const Offset(-len, 0), c);
    canvas.drawLine(cropRect.topRight, cropRect.topRight + const Offset(0, len), c);
    canvas.drawLine(cropRect.bottomLeft, cropRect.bottomLeft + const Offset(len, 0), c);
    canvas.drawLine(cropRect.bottomLeft, cropRect.bottomLeft + const Offset(0, -len), c);
    canvas.drawLine(cropRect.bottomRight, cropRect.bottomRight + const Offset(-len, 0), c);
    canvas.drawLine(cropRect.bottomRight, cropRect.bottomRight + const Offset(0, -len), c);
  }
  @override
  bool shouldRepaint(covariant _CropBoxOverlayPainter old) => old.imgRect != imgRect || old.cropRect != cropRect;
}
