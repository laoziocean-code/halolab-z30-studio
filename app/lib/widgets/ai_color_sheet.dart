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
import '../core/theme.dart';
import 'ios_liquid_glass.dart';
import 'liquid_glass.dart';

Future<Uint8List?> _compileRecipeDltpInIsolate(
  String libPath,
  List<double> floats,
  String name,
) =>
    Isolate.run(() {
      final bg = Z30NativeCore.openAt(libPath);
      if (bg == null) return null;
      final cubeText = bg.colorRecipeToCubeText(floats, name, size: 33);
      return cubeText == null ? null : bg.cubeToDltpV5Yf4(cubeText, name);
    });

/// Opens the AI & local-statistical color-matching workbench dialog / sheet.
Future<void> showAiColorSheet({
  required BuildContext context,
  required Z30NativeCore? nativeCore,
  required Uint8List? previewRgba,
  required int previewW,
  required int previewH,
  required Uint8List? previewEncodedBytes,
  required ValueChanged<AiColorRecipe> onApplyRecipe,
  required Future<void> Function(AiColorRecipe recipe, Uint8List yf4Bytes, String formatLabel) onExportYf4ToActiveSlot,
  String? targetSlotLabel,
  bool defaultDltpV5 = false,
  AiColorRecipe? initialRecipe,
  int initialTab = 0,
  VoidCallback? onRecipesChanged,
}) {
  final isMobile = isMobileIosLayout(context);
  if (isMobile) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (ctx) => Scaffold(
          backgroundColor: HaloColors.surface,
          body: SafeArea(
            child: _AiColorWorkbench(
              nativeCore: nativeCore,
              previewRgba: previewRgba,
              previewW: previewW,
              previewH: previewH,
              previewEncodedBytes: previewEncodedBytes,
              onApplyRecipe: onApplyRecipe,
              onExportYf4ToActiveSlot: onExportYf4ToActiveSlot,
              targetSlotLabel: targetSlotLabel,
              defaultDltpV5: defaultDltpV5,
              initialRecipe: initialRecipe,
              initialTab: initialTab,
              onRecipesChanged: onRecipesChanged,
              onClose: () => Navigator.of(ctx).pop(),
            ),
          ),
        ),
      ),
    );
  }
  return showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: HaloColors.surface,
      insetPadding: const EdgeInsets.all(24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: HaloColors.hairline),
      ),
      child: SizedBox(
        width: 820,
        height: 640,
        child: _AiColorWorkbench(
          nativeCore: nativeCore,
          previewRgba: previewRgba,
          previewW: previewW,
          previewH: previewH,
          previewEncodedBytes: previewEncodedBytes,
          onApplyRecipe: onApplyRecipe,
          onExportYf4ToActiveSlot: onExportYf4ToActiveSlot,
          targetSlotLabel: targetSlotLabel,
          defaultDltpV5: defaultDltpV5,
          initialRecipe: initialRecipe,
          initialTab: initialTab,
          onRecipesChanged: onRecipesChanged,
          onClose: () => Navigator.of(ctx).pop(),
        ),
      ),
    ),
  );
}

class _AiColorWorkbench extends StatefulWidget {
  const _AiColorWorkbench({
    required this.nativeCore,
    required this.previewRgba,
    required this.previewW,
    required this.previewH,
    required this.previewEncodedBytes,
    required this.onApplyRecipe,
    required this.onExportYf4ToActiveSlot,
    required this.onClose,
    this.targetSlotLabel,
    this.defaultDltpV5 = false,
    this.initialRecipe,
    this.initialTab = 0,
    this.onRecipesChanged,
  });

  final Z30NativeCore? nativeCore;
  final Uint8List? previewRgba;
  final int previewW;
  final int previewH;
  final Uint8List? previewEncodedBytes;
  final ValueChanged<AiColorRecipe> onApplyRecipe;
  final Future<void> Function(AiColorRecipe recipe, Uint8List yf4Bytes, String formatLabel) onExportYf4ToActiveSlot;
  final VoidCallback onClose;
  final String? targetSlotLabel;
  final bool defaultDltpV5;
  final AiColorRecipe? initialRecipe;
  final int initialTab;
  final VoidCallback? onRecipesChanged;

  @override
  State<_AiColorWorkbench> createState() => _AiColorWorkbenchState();
}

class _AiColorWorkbenchState extends State<_AiColorWorkbench> {
  int _tab = 0; // 0: 仿色生成, 1: 参数微调, 2: 我的配方, 3: API 配置
  int _curveChannel = 0; // 0: M, 1: R, 2: G, 3: B
  int _hslBand = 0; // 0..7
  int _gradingZone = 0; // 0..2

  late AiColorConfig _config;
  late List<AiColorRecipe> _myRecipes;
  AiColorRecipe _recipe = AiColorRecipe(id: 'draft', name: 'AI Draft', source: '未生成');

  Uint8List? _refEncoded;
  Uint8List? _refRgba;
  int _refW = 0;
  int _refH = 0;
  String? _refName;

  bool _compareWithPreview = false;
  bool _exportDltpV5 = false;
  bool _busy = false;
  bool _showApiOverlay = false;
  bool _holdingOrigPreview = false;
  int _previewEpoch = 0;
  ui.Image? _adjustOrigImg;
  ui.Image? _adjustGradedImg;
  Uint8List? _fastSrcRgba;
  int _fastSrcW = 0;
  int _fastSrcH = 0;
  Uint8List? _fastSrcRef;
  Timer? _previewThrottleTimer;
  bool _pendingFastRefresh = false;
  String? _previewErr;
  final ValueNotifier<int> _previewRev = ValueNotifier<int>(0);
  String _status = '选一张参考图即可「本地统计」或「AI 逆向」。';

  final _hintCtrl = TextEditingController();
  final _refineCtrl = TextEditingController();
  final _nameCtrl = TextEditingController(text: 'AI Draft');
  List<({String tierId, String tierLabel, String tierDesc, AiColorRecipe recipe})> _proVariants = const [];
  String? _activeTierId;
  ImageToneSummary? _refSummary;
  ImageToneSummary? _gradedSummary;
  bool _refining = false;
  final _baseUrlCtrl = TextEditingController();
  final _modelCtrl = TextEditingController();
  final _apiKeyCtrl = TextEditingController();
  bool _obscureKey = true;

  @override
  void initState() {
    super.initState();
    _config = AiColorService.loadConfig();
    final rawList = AiColorService.loadMyRecipes().where((r) => r.source != '未生成').toList();
    final seen = <String>{};
    _myRecipes = [];
    for (final r in rawList) {
      final key = '${r.name}|${r.source}|${r.analysis}';
      if (seen.add(key)) _myRecipes.add(r);
    }
    if (_myRecipes.length != rawList.length) {
      AiColorService.saveMyRecipes(_myRecipes);
    }
    _exportDltpV5 = widget.defaultDltpV5;
    _tab = widget.initialTab.clamp(0, 2);
    if (widget.initialTab == 3) _showApiOverlay = true;
    if (widget.initialRecipe != null) {
      _recipe = widget.initialRecipe!.clone();
      _nameCtrl.text = AiColorRecipe.sanitizeCameraName(_recipe.name, fallback: 'AI Look');
    }
    _syncConfigControllers();
    _refreshAdjustPreview();
  }

  @override
  void dispose() {
    _previewEpoch++;
    _previewThrottleTimer?.cancel();
    _previewRev.dispose();
    _adjustOrigImg?.dispose();
    _adjustGradedImg?.dispose();
    _hintCtrl.dispose();
    _refineCtrl.dispose();
    _nameCtrl.dispose();
    _baseUrlCtrl.dispose();
    _modelCtrl.dispose();
    _apiKeyCtrl.dispose();
    super.dispose();
  }

  void _ensureFastSource(Uint8List srcRgba, int srcW, int srcH) {
    if (identical(_fastSrcRef, srcRgba) && _fastSrcRgba != null) return;
    _fastSrcRef = srcRgba;
    const maxEdge = 480;
    final longest = math.max(srcW, srcH);
    if (longest <= maxEdge) {
      _fastSrcRgba = srcRgba;
      _fastSrcW = srcW;
      _fastSrcH = srcH;
      return;
    }
    final scale = maxEdge / longest;
    final dstW = math.max(1, (srcW * scale).round());
    final dstH = math.max(1, (srcH * scale).round());
    final dst = Uint8List(dstW * dstH * 4);
    for (var y = 0; y < dstH; y++) {
      final sy = ((y * srcH) ~/ dstH).clamp(0, srcH - 1);
      final srcRow = sy * srcW * 4;
      final dstRow = y * dstW * 4;
      for (var x = 0; x < dstW; x++) {
        final sx = ((x * srcW) ~/ dstW).clamp(0, srcW - 1);
        final si = srcRow + sx * 4;
        final di = dstRow + x * 4;
        dst[di] = srcRgba[si];
        dst[di + 1] = srcRgba[si + 1];
        dst[di + 2] = srcRgba[si + 2];
        dst[di + 3] = srcRgba[si + 3];
      }
    }
    _fastSrcRgba = dst;
    _fastSrcW = dstW;
    _fastSrcH = dstH;
  }

  void _scheduleFastPreview() {
    _pendingFastRefresh = true;
    if (_previewThrottleTimer?.isActive ?? false) return;
    _refreshAdjustPreview(fast: true);
    _pendingFastRefresh = false;
    _previewThrottleTimer = Timer(const Duration(milliseconds: 33), () {
      if (_pendingFastRefresh && mounted) {
        _pendingFastRefresh = false;
        _refreshAdjustPreview(fast: true);
      }
    });
  }

  Future<ui.Image?> _decodeRgbaImage(Uint8List rgba, int w, int h) async {
    if (w <= 0 || h <= 0 || rgba.length < w * h * 4) return null;
    final comp = Completer<ui.Image>();
    ui.decodeImageFromPixels(rgba, w, h, ui.PixelFormat.rgba8888, comp.complete);
    return comp.future;
  }

  void _disposeImageAfterFrame(ui.Image? img) {
    if (img == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      img.dispose();
    });
  }

  Future<void> _refreshAdjustPreview({bool fast = false}) async {
    final fullRgba = (widget.previewRgba != null && widget.previewW > 0) ? widget.previewRgba : _refRgba;
    final fullW = (widget.previewRgba != null && widget.previewW > 0) ? widget.previewW : _refW;
    final fullH = (widget.previewRgba != null && widget.previewH > 0) ? widget.previewH : _refH;
    if (fullRgba == null || fullW <= 0 || fullH <= 0) return;

    _ensureFastSource(fullRgba, fullW, fullH);
    final srcRgba = fast ? _fastSrcRgba! : fullRgba;
    final srcW = fast ? _fastSrcW : fullW;
    final srcH = fast ? _fastSrcH : fullH;

    final epoch = ++_previewEpoch;
    final core = widget.nativeCore;
    final prevOrig = _adjustOrigImg;
    final prevGraded = _adjustGradedImg;
    final orig = prevOrig ?? await _decodeRgbaImage(fullRgba, fullW, fullH);
    ui.Image? graded;
    String? err;
    if (core == null) {
      err = '调色引擎未加载';
    } else {
      final out = core.applyColorRecipeRgba(_recipe.toFloatList(), srcRgba, srcW, srcH);
      if (out != null) {
        graded = await _decodeRgbaImage(out, srcW, srcH);
        _gradedSummary = ImageToneSummary.fromRgba(out, srcW, srcH);
      } else {
        err = '调色预览计算失败';
      }
    }
    if (!mounted || epoch != _previewEpoch) {
      if (orig != _adjustOrigImg) orig?.dispose();
      graded?.dispose();
      return;
    }
    if (orig != null && orig != prevOrig) {
      _adjustOrigImg = orig;
      _disposeImageAfterFrame(prevOrig);
    }
    if (graded != null) {
      _adjustGradedImg = graded;
      _disposeImageAfterFrame(prevGraded);
      _previewErr = null;
    } else {
      _previewErr = err;
    }
    _previewRev.value++;
  }

  void _syncConfigControllers() {
    _baseUrlCtrl.text = _config.baseUrl;
    _modelCtrl.text = _config.model;
    _apiKeyCtrl.text = _config.apiKey;
  }

  void _selectPresetProvider(AiProviderPreset p) {
    setState(() {
      _config.providerId = p.id;
      if (p.baseUrl.isNotEmpty) _config.baseUrl = p.baseUrl;
      if (p.defaultModel.isNotEmpty) _config.model = p.defaultModel;
      _config.supportsVision = p.supportsVision;
      _syncConfigControllers();
    });
    AiColorService.saveConfig(_config);
  }

  void _saveConfig() {
    _config.baseUrl = _baseUrlCtrl.text.trim();
    _config.model = _modelCtrl.text.trim();
    _config.apiKey = _apiKeyCtrl.text.trim();
    AiColorService.saveConfig(_config);
    setState(() => _status = _config.isConfigured ? 'API 配置已安全保存到本机。' : '已保存，填写 API Key 后即可启用 Vision AI。');
  }

  Future<void> _pickReferenceImage() async {
    final res = await FilePicker.platform.pickFiles(
      dialogTitle: '选择仿色参考图',
      type: FileType.image,
    );
    if (res == null || res.files.single.path == null) return;
    final path = res.files.single.path!;
    final bytes = await File(path).readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 420);
    final frame = await codec.getNextFrame();
    final bd = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final w = frame.image.width;
    final h = frame.image.height;
    frame.image.dispose();
    if (bd == null) return;

    if (!mounted) return;
    setState(() {
      _refEncoded = bytes;
      _refRgba = bd.buffer.asUint8List();
      _refW = w;
      _refH = h;
      _refName = path.split(Platform.pathSeparator).last;
      _refSummary = ImageToneSummary.fromRgba(_refRgba!, w, h);
      _proVariants = const [];
      _activeTierId = null;
      if (widget.previewRgba == null) {
        final oldOrig = _adjustOrigImg;
        final oldGraded = _adjustGradedImg;
        _adjustOrigImg = null;
        _adjustGradedImg = null;
        _fastSrcRef = null;
        _fastSrcRgba = null;
        _disposeImageAfterFrame(oldOrig);
        _disposeImageAfterFrame(oldGraded);
      }
      _holdingOrigPreview = false;
      _status = '已载入参考图「$_refName」（$w×$h），点击下方按钮开始逆向拟合。';
    });
    _refreshAdjustPreview();
  }

  void _runLocalFit() {
    final core = widget.nativeCore;
    final ref = _refRgba;
    if (core == null || ref == null) {
      setState(() => _status = '请先选择一张参考图（并确认 Rust 核心库已加载）。');
      return;
    }
    final useSrc = _compareWithPreview && widget.previewRgba != null && widget.previewW > 0;
    final floats = core.fitColorRecipeRgba(
      ref,
      _refW,
      _refH,
      srcRgba: useSrc ? widget.previewRgba : null,
      srcW: useSrc ? widget.previewW : 0,
      srcH: useSrc ? widget.previewH : 0,
    );
    if (floats == null) {
      setState(() => _status = '本地仿色引擎返回空结果，请确认 Rust DLL/SO 已更新至最新版本。');
      return;
    }
    final baseName = (_refName ?? '').replaceAll(RegExp(r'\.[^.]+$'), '');
    final seq = (_myRecipes.length + 1).toString().padLeft(2, '0');
    final fallback = useSrc ? 'AI Match $seq' : 'AI Look $seq';
    final safeName = AiColorRecipe.sanitizeCameraName(baseName, fallback: fallback);
    final next = AiColorRecipe.fromFloatList(
      floats,
      name: safeName,
      source: useSrc ? '本地对比拟合' : '本地统计仿色',
      analysis: useSrc
          ? '已根据当前预览图与参考图的动态范围、三区色偏和 8 色相饱和度增量拟合。'
          : '已从参考图提取亮度分布、冷暖倾向、三区色调分离及 8 色相特征（离线零消耗）。',
    );
    if (next.recommendedScenes.isEmpty) {
      next.recommendedScenes = AiColorRecipe.inferRecommendedScenes(
        temperature: next.temperature,
        saturation: next.saturation,
        contrast: next.contrast,
        shadowHue: next.gradingHue[0],
        shadowSat: next.gradingSat[0],
      );
    }
    if (next.shootingTips.isEmpty) {
      next.shootingTips = AiColorRecipe.inferShootingTips(
        temperature: next.temperature,
        contrast: next.contrast,
        exposure: next.exposure,
      );
    }
    setState(() {
      _recipe = next;
      _nameCtrl.text = next.name;
      _holdingOrigPreview = false;
      _status = '本地统计完成并已存入配方：$safeName';
    });
    _autoSaveRecipe(next);
    _showSnack('已生成并保存：$safeName');
    widget.onApplyRecipe(next);
  }

  Future<void> _runVisionAi() async {
    final refEnc = _refEncoded;
    final refRgba = _refRgba;
    if (refEnc == null || refRgba == null) {
      setState(() => _status = '请先选择一张参考图。');
      return;
    }
    _config = AiColorService.loadConfig();
    if (!_config.enabled) {
      setState(() {
        _status = '全局 AI 总控开关已关闭：请先在桌面左下角「AI 中心」打开总开关。';
      });
      _showSnack('全局 AI 总控开关已关闭，已拦截请求', isError: true);
      return;
    }
    if (!_config.isConfigured) {
      setState(() {
        _showApiOverlay = true;
        _status = '请先配置免费 API Key（推荐智谱 glm-4.6v-flash）。';
      });
      return;
    }
    setState(() {
      _busy = true;
      _status = '正在进行 8 色相色度学测绘并调用 ${_config.preset.label}（${_config.model}）生成 3 档专业逆向方案…';
    });
    try {
      final refSummary = _refSummary ?? ImageToneSummary.fromRgba(refRgba, _refW, _refH);
      _refSummary = refSummary;
      final useSrc = _compareWithPreview && widget.previewRgba != null && widget.previewEncodedBytes != null;
      final srcSummary = useSrc
          ? ImageToneSummary.fromRgba(widget.previewRgba!, widget.previewW, widget.previewH)
          : null;
      final seq = (_myRecipes.length + 1).toString().padLeft(2, '0');
      final variants = await AiColorService.analyzeProMultiVariants(
        config: _config,
        refImageBytes: refEnc,
        refSummary: refSummary,
        srcImageBytes: useSrc ? widget.previewEncodedBytes : null,
        srcSummary: srcSummary,
        userHint: _hintCtrl.text,
      );
      if (!mounted) return;
      for (final v in variants) {
        v.recipe.name = AiColorRecipe.sanitizeCameraName(v.recipe.name, fallback: 'AI Look $seq');
      }
      final first = variants.first;
      setState(() {
        _proVariants = variants;
        _activeTierId = first.tierId;
        _recipe = first.recipe.clone();
        _nameCtrl.text = _recipe.name;
        _holdingOrigPreview = false;
        _status = 'AI 专业逆向完成：已生成 ${variants.length} 档方案（当前：${first.tierLabel} · ${_recipe.name}）';
      });
      _autoSaveRecipe(_recipe);
      _showSnack('已生成 ${variants.length} 档专业方案：${first.tierLabel}');
      widget.onApplyRecipe(_recipe);
    } catch (e) {
      if (mounted) setState(() => _status = 'AI 调用失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _selectProVariant(({String tierId, String tierLabel, String tierDesc, AiColorRecipe recipe}) v) {
    setState(() {
      _activeTierId = v.tierId;
      _recipe = v.recipe.clone();
      _nameCtrl.text = _recipe.name;
      _holdingOrigPreview = false;
      _status = '已切换至「${v.tierLabel}」：${v.recipe.name}';
    });
    _refreshAdjustPreview(fast: false);
    widget.onApplyRecipe(_recipe);
  }

  Future<void> _runIterativeRefine() async {
    final text = _refineCtrl.text.trim();
    if (text.isEmpty || _refining || _busy || _recipe.source == '未生成') return;
    _config = AiColorService.loadConfig();
    if (!_config.enabled || !_config.isConfigured) {
      _showSnack(!_config.enabled ? '全局 AI 总控开关已关闭' : '请先配置 API Key', isError: true);
      return;
    }
    setState(() {
      _refining = true;
      _status = '正在按指令「$text」增量精修当前配方…';
    });
    try {
      final refined = await AiColorService.refineRecipeWithInstruction(
        config: _config,
        currentRecipe: _recipe,
        instruction: text,
        refSummary: _refSummary,
      );
      if (!mounted) return;
      _refineCtrl.clear();
      setState(() {
        _recipe = refined;
        _nameCtrl.text = refined.name;
        _holdingOrigPreview = false;
        _status = '已按指令完成增量微调：${refined.analysis}';
      });
      _autoSaveRecipe(refined);
      _showSnack('已完成对话微调');
      widget.onApplyRecipe(refined);
    } catch (e) {
      if (mounted) setState(() => _status = '微调失败：$e');
    } finally {
      if (mounted) setState(() => _refining = false);
    }
  }

  void _showSnack(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg, style: const TextStyle(fontSize: 12.5, color: Colors.white)),
          backgroundColor: isError ? const Color(0xFF7F2A2A) : const Color(0xFF1A3A36),
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: isError ? 4 : 2),
        ),
      );
  }

  void _upsertRecipe(AiColorRecipe item, {bool notifySnack = false, String? snackLabel}) {
    final safeName = AiColorRecipe.sanitizeCameraName(item.name, fallback: 'AI Look');
    item.name = safeName;
    item.updatedAtMs = DateTime.now().millisecondsSinceEpoch;
    final copy = item.clone(newName: safeName);
    _myRecipes.removeWhere((r) =>
        r.source == '未生成' ||
        r.id == copy.id ||
        (r.name == copy.name && r.source == copy.source && r.analysis == copy.analysis));
    _myRecipes.insert(0, copy);
    AiColorService.saveMyRecipes(_myRecipes);
    widget.onRecipesChanged?.call();
    if (notifySnack) _showSnack(snackLabel ?? '已保存配方：$safeName');
  }

  void _autoSaveRecipe(AiColorRecipe item) {
    _upsertRecipe(item);
    _refreshAdjustPreview();
  }

  void _emitRecipeUpdate({bool commit = true}) {
    _recipe.name = AiColorRecipe.sanitizeCameraName(_nameCtrl.text, fallback: 'AI Look');
    _recipe.updatedAtMs = DateTime.now().millisecondsSinceEpoch;
    // Automatically jump back to graded view when user starts tweaking any slider/curve.
    _holdingOrigPreview = false;
    setState(() {});
    if (commit) {
      _previewThrottleTimer?.cancel();
      _pendingFastRefresh = false;
      _refreshAdjustPreview(fast: false);
      widget.onApplyRecipe(_recipe);
    } else {
      _scheduleFastPreview();
    }
  }

  void _saveToMyRecipes() {
    if (_recipe.source == '未生成') {
      setState(() => _status = '请先选图生成配方后再保存。');
      _showSnack('请先选图生成配方后再保存', isError: true);
      return;
    }
    final safeName = AiColorRecipe.sanitizeCameraName(_nameCtrl.text, fallback: 'AI Look');
    _nameCtrl.text = safeName;
    _recipe.name = safeName;
    setState(() {
      _upsertRecipe(_recipe, notifySnack: true, snackLabel: '已更新并保存：$safeName');
      _status = '已保存配方（已自动去重）：$safeName';
    });
  }

  Future<void> _exportCubeFile() async {
    final core = widget.nativeCore;
    if (core == null) return;
    if (_recipe.source == '未生成') {
      setState(() => _status = '请先选图生成配方后再导出 .cube。');
      return;
    }
    final name = AiColorRecipe.sanitizeCameraName(_nameCtrl.text, fallback: 'AI Look');
    final safeName = name.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
    setState(() => _busy = true);
    try {
      final cubeText = core.colorRecipeToCubeText(_recipe.toFloatList(), name, size: 33);
      if (cubeText == null) {
        if (mounted) setState(() => _status = '导出 .cube 失败：核心库未就绪。');
        return;
      }
      final bytes = Uint8List.fromList(utf8.encode(cubeText));
      if (Platform.isAndroid) {
        final saved = await FilePicker.platform.saveFile(
          dialogTitle: '导出通用 .cube 文件',
          fileName: '$safeName.cube',
          type: FileType.any,
          bytes: bytes,
        );
        if (mounted && saved != null) setState(() => _status = '已导出 .cube：$safeName.cube');
      } else {
        final savePath = await FilePicker.platform.saveFile(
          dialogTitle: '导出 33³ 通用 .cube 文件',
          fileName: '$safeName.cube',
          type: FileType.custom,
          allowedExtensions: ['cube'],
        );
        if (savePath == null) return;
        await File(savePath).writeAsBytes(bytes);
        if (mounted) setState(() => _status = '已导出通用 .cube：$savePath');
      }
    } catch (e) {
      if (mounted) setState(() => _status = '导出 .cube 失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportYf4File({bool dltpV5 = false}) async {
    final core = widget.nativeCore;
    if (core == null) return;
    if (_recipe.source == '未生成') {
      setState(() => _status = '请先选图生成配方后再导出 .YF4。');
      return;
    }
    final name = AiColorRecipe.sanitizeCameraName(_nameCtrl.text, fallback: 'AI Look');
    final safeName = name.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
    setState(() {
      _busy = true;
      _status = dltpV5 ? '正在编译 16.5MB DLTP v5 .YF4…' : '正在编译 1KB Direct-ISP .YF4…';
    });
    try {
      Uint8List? yf4;
      if (dltpV5) {
        final libPath = Z30NativeCore.libraryPath;
        final floats = _recipe.toFloatList();
        if (libPath != null) {
          yf4 = await _compileRecipeDltpInIsolate(libPath, floats, name);
        }
      } else {
        yf4 = core.colorRecipeToDirectIspYf4(_recipe.toFloatList(), name);
      }
      if (yf4 == null) {
        if (mounted) setState(() => _status = '编译 .YF4 失败：请确认核心库版本。');
        return;
      }
      final byteLen = yf4.length;
      if (Platform.isAndroid) {
        final saved = await FilePicker.platform.saveFile(
          dialogTitle: dltpV5 ? '导出 16.5MB DLTP v5 .YF4' : '导出 1KB Direct-ISP .YF4',
          fileName: '$safeName.YF4',
          type: FileType.any,
          bytes: yf4,
        );
        if (mounted && saved != null) setState(() => _status = '已导出 $safeName.YF4（$byteLen B）');
      } else {
        final savePath = await FilePicker.platform.saveFile(
          dialogTitle: dltpV5 ? '导出 16.5 MiB DLTP v5 .YF4' : '导出 1KB Direct-ISP .YF4',
          fileName: '$safeName.YF4',
          type: FileType.custom,
          allowedExtensions: ['yf4', 'YF4'],
        );
        if (savePath == null) return;
        await File(savePath).writeAsBytes(yf4);
        if (mounted) setState(() => _status = '已导出 .YF4（$byteLen B）：$savePath');
      }
    } catch (e) {
      if (mounted) setState(() => _status = '导出 .YF4 失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadIntoActiveSlot({bool dltpV5 = false}) async {
    final core = widget.nativeCore;
    if (core == null) {
      _showSnack('核心库未就绪，无法编译装槽', isError: true);
      return;
    }
    if (_recipe.source == '未生成') {
      _showSnack('请先选图生成配方后再装入槽位', isError: true);
      return;
    }
    final name = AiColorRecipe.sanitizeCameraName(_nameCtrl.text, fallback: 'AI Look');
    _nameCtrl.text = name;
    setState(() {
      _busy = true;
      _status = dltpV5 ? '正在编译 16.5MB DLTP v5（手机约需数秒）…' : '正在编译 1KB Direct-ISP 并装入槽位…';
    });
    try {
      Uint8List? yf4;
      if (dltpV5) {
        final libPath = Z30NativeCore.libraryPath;
        final floats = _recipe.toFloatList();
        if (libPath != null) {
          yf4 = await _compileRecipeDltpInIsolate(libPath, floats, name);
        }
      } else {
        yf4 = core.colorRecipeToDirectIspYf4(_recipe.toFloatList(), name);
      }
      if (yf4 == null) {
        if (mounted) setState(() => _status = '编译 .YF4 失败，请确认核心库已更新。');
        _showSnack('编译 .YF4 失败，请重试或切换 1KB 格式', isError: true);
        return;
      }
      final r = _recipe.clone(newName: name);
      await widget.onExportYf4ToActiveSlot(r, yf4, dltpV5 ? 'DLTP v5 16.5MB' : '1KB Direct-ISP');
      if (mounted) widget.onClose();
    } catch (e) {
      if (mounted) setState(() => _status = '装入槽位失败：$e');
      _showSnack('装入失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<CurveNode> get _activeCurveNodes => switch (_curveChannel) {
        1 => _recipe.curveR,
        2 => _recipe.curveG,
        3 => _recipe.curveB,
        _ => _recipe.curveMaster,
      };

  Color get _activeCurveColor => switch (_curveChannel) {
        1 => const Color(0xFFFF6B6B),
        2 => const Color(0xFF4ADE80),
        3 => const Color(0xFF60A5FA),
        _ => Colors.white,
      };

  @override
  Widget build(BuildContext context) {
    final slotLabel = widget.targetSlotLabel != null ? '装入 ${widget.targetSlotLabel}' : (_exportDltpV5 ? '装入 LUT' : '装入云创');
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 12, 0, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
            children: [
              Icon(Icons.auto_awesome_rounded, color: HaloColors.teal, size: 19),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  'AI 逆向',
                  style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700, color: HaloColors.ink),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => setState(() => _showApiOverlay = !_showApiOverlay),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: _showApiOverlay
                        ? HaloColors.teal.withValues(alpha: 0.22)
                        : (_config.isConfigured
                            ? const Color(0xFF1F3B36)
                            : Colors.white.withValues(alpha: 0.06)),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: _showApiOverlay || _config.isConfigured ? HaloColors.teal : HaloColors.hairline,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.key_rounded,
                        size: 13,
                        color: _config.isConfigured || _showApiOverlay ? HaloColors.teal : HaloColors.inkMuted,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _showApiOverlay ? '返回' : (_config.isConfigured ? 'API 已配置' : '配置 API'),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: _config.isConfigured || _showApiOverlay ? HaloColors.ink : HaloColors.inkMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                onPressed: widget.onClose,
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.close_rounded, color: HaloColors.inkMuted, size: 20),
                tooltip: '关闭',
              ),
            ],
            ),
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              _status,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted),
            ),
          ),
          const SizedBox(height: 10),
          if (!_showApiOverlay) ...[
            // Clean 3-tab primary bar
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(child: _tabPill(0, '生成', Icons.image_search_rounded)),
                  const SizedBox(width: 6),
                  Expanded(child: _tabPill(1, '微调', Icons.tune_rounded)),
                  const SizedBox(width: 6),
                  Expanded(child: _tabPill(2, '配方(${_myRecipes.length})', Icons.bookmarks_outlined)),
                ],
              ),
            ),
            const SizedBox(height: 10),
          ],
          Expanded(
            child: _showApiOverlay
                ? Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: _buildApiConfigTab(),
                  )
                : IndexedStack(
                    index: _tab,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: _buildGenerateTab(),
                      ),
                      _buildAdjustTab(),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: _buildMyRecipesTab(),
                      ),
                    ],
                  ),
          ),
          if (!_showApiOverlay) ...[
            const SizedBox(height: 8),
            Divider(height: 1, color: HaloColors.hairline),
            const SizedBox(height: 8),
            // Ultra-clean 3-control bottom bar (More Export menu + Save + explicit Load to slot)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
              children: [
                PopupMenuButton<String>(
                  tooltip: '更多导出',
                  color: HaloColors.popupBg,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: HaloColors.hairline),
                  ),
                  onSelected: (v) {
                    if (v == 'cube') _exportCubeFile();
                    if (v == 'yf4_1k') _exportYf4File(dltpV5: false);
                    if (v == 'yf4_dltp') _exportYf4File(dltpV5: true);
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'cube',
                      child: Text('导出通用 .cube (33³ LUT)', style: TextStyle(fontSize: 12.5, color: HaloColors.ink)),
                    ),
                    PopupMenuItem(
                      value: 'yf4_1k',
                      child: Text('导出 1KB 云创 .YF4', style: TextStyle(fontSize: 12.5, color: HaloColors.ink)),
                    ),
                    PopupMenuItem(
                      value: 'yf4_dltp',
                      child: Text('导出 16.5MB DLTP .YF4', style: TextStyle(fontSize: 12.5, color: HaloColors.ink)),
                    ),
                  ],
                  child: Container(
                    height: 36,
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: HaloColors.hairline),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.more_horiz_rounded, size: 17, color: HaloColors.inkMuted),
                        SizedBox(width: 4),
                        Text('导出', style: TextStyle(fontSize: 12, color: HaloColors.ink)),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                GlassButton(
                  label: '.cube LUT',
                  icon: Icons.grid_3x3_rounded,
                  compact: true,
                  onPressed: _busy || _recipe.source == '未生成' ? null : _exportCubeFile,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: GlassButton(
                    label: '保存',
                    icon: Icons.bookmark_add_outlined,
                    compact: true,
                    onPressed: _saveToMyRecipes,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: GlassButton(
                    label: _busy ? '处理中…' : slotLabel,
                    icon: Icons.bolt_rounded,
                    primary: true,
                    compact: true,
                    onPressed: _busy ? null : () => _loadIntoActiveSlot(dltpV5: _exportDltpV5),
                  ),
                ),
              ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _tabPill(int idx, String label, IconData icon) {
    final active = _tab == idx;
    return GestureDetector(
      onTap: () {
        setState(() => _tab = idx);
        if (idx == 1) _refreshAdjustPreview(fast: false);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6.5),
        decoration: BoxDecoration(
          color: active ? HaloColors.teal.withValues(alpha: 0.22) : Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: active ? HaloColors.teal : HaloColors.hairline),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: active ? HaloColors.teal : HaloColors.inkMuted),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: active ? HaloColors.ink : HaloColors.inkMuted,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGenerateTab() {
    return ListView(
      children: [
        // 1. Pro side-by-side Reference vs Graded comparison + RGB Histogram Scope
        SizedBox(
          height: 176,
          child: Row(
            children: [
              Expanded(
                child: GestureDetector(
                  onTap: _busy ? null : _pickReferenceImage,
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.36),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: _refEncoded != null ? HaloColors.teal.withValues(alpha: 0.45) : HaloColors.hairline,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: _refEncoded != null
                        ? Stack(
                            fit: StackFit.expand,
                            children: [
                              Image.memory(_refEncoded!, fit: BoxFit.cover),
                              Positioned(
                                left: 8,
                                top: 8,
                                child: GlassBadge(label: '参考图', color: HaloColors.tealBright),
                              ),
                              Positioned(
                                right: 8,
                                top: 8,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.62),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: const Text('换图', style: TextStyle(fontSize: 10.5, color: Colors.white)),
                                ),
                              ),
                            ],
                          )
                        : Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.add_photo_alternate_outlined, size: 30, color: HaloColors.teal),
                              const SizedBox(height: 6),
                              Text('点击选择参考图', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: HaloColors.ink)),
                              const SizedBox(height: 3),
                              Text('512px 视觉识图 + 8色相色度测绘', style: TextStyle(fontSize: 10.5, color: HaloColors.inkMuted)),
                            ],
                          ),
                  ),
                ),
              ),
              if (_refEncoded != null && _adjustGradedImg != null) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: ValueListenableBuilder<int>(
                    valueListenable: _previewRev,
                    builder: (_, __, ___) => Container(
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.36),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: HaloColors.hairlineStrong),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (_adjustGradedImg != null)
                            RawImage(image: _adjustGradedImg, fit: BoxFit.cover),
                          Positioned(
                            left: 8,
                            top: 8,
                            child: GlassBadge(label: '逆向成品', color: HaloColors.ok),
                          ),
                          if (_gradedSummary != null && _gradedSummary!.rHist32.isNotEmpty)
                            Positioned(
                              left: 6,
                              right: 6,
                              bottom: 6,
                              height: 44,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.58),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                padding: const EdgeInsets.all(4),
                                child: CustomPaint(
                                  painter: _RgbScopePainter(_gradedSummary!),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (_proVariants.isNotEmpty) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              for (var i = 0; i < _proVariants.length; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(9),
                    onTap: () => _selectProVariant(_proVariants[i]),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(9),
                        color: _activeTierId == _proVariants[i].tierId
                            ? HaloColors.tealBright.withValues(alpha: 0.16)
                            : HaloColors.surfaceSunken,
                        border: Border.all(
                          color: _activeTierId == _proVariants[i].tierId
                              ? HaloColors.tealBright
                              : HaloColors.hairline,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _proVariants[i].tierLabel,
                            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: HaloColors.ink),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _proVariants[i].tierDesc,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 10, color: HaloColors.inkMuted),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
        if (_recipe.source != '未生成') ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _refineCtrl,
                  style: TextStyle(fontSize: 12, color: HaloColors.ink),
                  onSubmitted: (_) => _runIterativeRefine(),
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '对话式微调当前配方（如：暗部再压深偏青、肤色透亮些）',
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              GlassButton(
                label: _refining ? '精修中…' : 'AI 微调',
                icon: Icons.auto_fix_high_rounded,
                compact: true,
                onPressed: _refining || _busy ? null : _runIterativeRefine,
              ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        // 2. Minimal English camera-safe name + optional style hint
        TextField(
          controller: _nameCtrl,
          onChanged: (_) => _recipe.name = _nameCtrl.text.trim(),
          style: TextStyle(fontSize: 13, color: HaloColors.ink),
          decoration: const InputDecoration(
            isDense: true,
            labelText: '配方名称（英文短名，≤16字符）',
            border: OutlineInputBorder(),
            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _hintCtrl,
          style: TextStyle(fontSize: 12.5, color: HaloColors.ink),
          decoration: const InputDecoration(
            isDense: true,
            hintText: '可选风格词（如：肤色通透、暗部微青、日系低反差）',
            border: OutlineInputBorder(),
            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          ),
        ),
        const SizedBox(height: 12),
        // 3. One crisp primary dual-action row
        Row(
          children: [
            Expanded(
              child: GlassButton(
                label: '本地统计',
                icon: Icons.flash_on_rounded,
                onPressed: _busy || _refRgba == null ? null : _runLocalFit,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: GlassButton(
                label: _busy ? '逆向中…' : 'AI 逆向',
                icon: Icons.auto_awesome_rounded,
                primary: true,
                onPressed: _busy || _refRgba == null ? null : _runVisionAi,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        // 4. Advanced options collapsed by default for clean minimal UX
        Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: 4),
            childrenPadding: const EdgeInsets.only(bottom: 8),
            iconColor: HaloColors.inkMuted,
            collapsedIconColor: HaloColors.inkMuted,
            title: Text('高级选项（对比底图 / 文件格式）', style: TextStyle(fontSize: 12, color: HaloColors.inkMuted)),
            children: [
              CheckboxListTile(
                value: _compareWithPreview,
                dense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                activeColor: HaloColors.teal,
                onChanged: widget.previewRgba == null ? null : (v) => setState(() => _compareWithPreview = v ?? false),
                title: Text('结合当前预览图做增量对比拟合', style: TextStyle(fontSize: 12, color: HaloColors.ink)),
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('装槽格式：', style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted)),
                    ChoiceChip(
                      label: const Text('1KB 云创', style: TextStyle(fontSize: 11)),
                      selected: !_exportDltpV5,
                      visualDensity: VisualDensity.compact,
                      onSelected: _busy ? null : (_) => setState(() => _exportDltpV5 = false),
                    ),
                    ChoiceChip(
                      label: const Text('16.5MB DLTP', style: TextStyle(fontSize: 11)),
                      selected: _exportDltpV5,
                      visualDensity: VisualDensity.compact,
                      onSelected: _busy ? null : (_) => setState(() => _exportDltpV5 = true),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (_recipe.analysis.isNotEmpty || _recipe.recommendedScenes.isNotEmpty) ...[
          const SizedBox(height: 6),
          LiquidGlassPanel(
            radius: 12,
            padding: const EdgeInsets.all(12),
            interactive: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${_recipe.name} · ${_recipe.source}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: HaloColors.teal),
                      ),
                    ),
                    TextButton(
                      onPressed: () => setState(() => _tab = 1),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      ),
                      child: Text('去微调 →', style: TextStyle(fontSize: 11.5, color: HaloColors.ink)),
                    ),
                  ],
                ),
                if (_recipe.analysis.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(_recipe.analysis, style: TextStyle(fontSize: 12, color: HaloColors.ink, height: 1.42)),
                ],
                if (_recipe.recommendedScenes.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text('推荐拍摄场景', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: HaloColors.inkMuted)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final sc in _recipe.recommendedScenes)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: HaloColors.teal.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: HaloColors.teal.withValues(alpha: 0.35)),
                          ),
                          child: Text(sc, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: HaloColors.ink)),
                        ),
                    ],
                  ),
                ],
                if (_recipe.shootingTips.isNotEmpty) ...[
                  const SizedBox(height: 9),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.lightbulb_outline_rounded, size: 14, color: HaloColors.teal),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          _recipe.shootingTips,
                          style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted, height: 1.38),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildAdjustTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Full-bleed pinned live preview canvas (252px high, contain) driven by ValueListenableBuilder
        // so dragging sliders updates only this canvas at ~30fps without rebuilding the whole tab.
        ValueListenableBuilder<int>(
          valueListenable: _previewRev,
          builder: (_, __, ___) {
            final showImg = _holdingOrigPreview ? _adjustOrigImg : (_adjustGradedImg ?? _adjustOrigImg);
            final hasCompare = _adjustOrigImg != null;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onLongPressStart: (_) {
                if (!hasCompare) return;
                _holdingOrigPreview = true;
                _previewRev.value++;
              },
              onLongPressEnd: (_) {
                if (!hasCompare) return;
                _holdingOrigPreview = false;
                _previewRev.value++;
              },
              onLongPressCancel: () {
                if (!hasCompare) return;
                _holdingOrigPreview = false;
                _previewRev.value++;
              },
              onTap: () {
                if (!hasCompare) return;
                _holdingOrigPreview = !_holdingOrigPreview;
                _previewRev.value++;
              },
              child: Container(
                height: 252,
                decoration: BoxDecoration(
                  color: const Color(0xFF070A10),
                  border: Border.symmetric(
                    horizontal: BorderSide(
                      color: _holdingOrigPreview ? Color(0xFFF59E0B) : HaloColors.hairline,
                      width: _holdingOrigPreview ? 1.5 : 1.0,
                    ),
                  ),
                ),
                child: showImg == null
                    ? Center(
                        child: Text('选一张参考图后，微调时可在此实时看效果', style: TextStyle(fontSize: 12, color: HaloColors.inkMuted)),
                      )
                    : Stack(
                        fit: StackFit.expand,
                        children: [
                          RepaintBoundary(
                            child: RawImage(
                              image: showImg,
                              fit: BoxFit.contain,
                              filterQuality: FilterQuality.low,
                            ),
                          ),
                          Positioned(
                            left: 12,
                            top: 10,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                              decoration: BoxDecoration(
                                color: _holdingOrigPreview
                                    ? const Color(0xE6B45309)
                                    : Colors.black.withValues(alpha: 0.65),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                _holdingOrigPreview
                                    ? '原图（对比中）'
                                    : (_previewErr ?? '${_recipe.name} · 轻触对比'),
                                style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: Colors.white),
                              ),
                            ),
                          ),
                          Positioned(
                            right: 12,
                            top: 10,
                            child: Container(
                              padding: const EdgeInsets.all(2),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.65),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _miniCompareChip('原图', _holdingOrigPreview, () {
                                    if (!hasCompare) return;
                                    _holdingOrigPreview = true;
                                    _previewRev.value++;
                                  }),
                                  _miniCompareChip('效果', !_holdingOrigPreview, () {
                                    if (!hasCompare) return;
                                    _holdingOrigPreview = false;
                                    _previewRev.value++;
                                  }),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            );
          },
        ),
        const SizedBox(height: 8),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            children: [
        // 1. Basic sliders
        Text('基础影调', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: HaloColors.ink)),
        _sliderRow('曝光', _recipe.exposure, -1, 1, (v) {
          _recipe.exposure = v;
          _emitRecipeUpdate(commit: false);
        }),
        _sliderRow('对比度', _recipe.contrast, -1, 1, (v) {
          _recipe.contrast = v;
          _emitRecipeUpdate(commit: false);
        }),
        _sliderRow('饱和度', _recipe.saturation, -1, 1, (v) {
          _recipe.saturation = v;
          _emitRecipeUpdate(commit: false);
        }),
        _sliderRow('色温（冷↔暖）', _recipe.temperature, -1, 1, (v) {
          _recipe.temperature = v;
          _emitRecipeUpdate(commit: false);
        }),
        _sliderRow('色调（绿↔品）', _recipe.tint, -1, 1, (v) {
          _recipe.tint = v;
          _emitRecipeUpdate(commit: false);
        }),
        const SizedBox(height: 10),
        // 2. Curves (Master / R / G / B)
        Row(
          children: [
            Text('曲线', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: HaloColors.ink)),
            const SizedBox(width: 10),
            for (final item in const [(0, '主'), (1, 'R'), (2, 'G'), (3, 'B')])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(item.$2, style: const TextStyle(fontSize: 11)),
                  selected: _curveChannel == item.$1,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => setState(() => _curveChannel = item.$1),
                ),
              ),
            const Spacer(),
            TextButton(
              onPressed: () {
                final id = List<CurveNode>.of(identityCurveNodes());
                switch (_curveChannel) {
                  case 1:
                    _recipe.curveR = id;
                  case 2:
                    _recipe.curveG = id;
                  case 3:
                    _recipe.curveB = id;
                  default:
                    _recipe.curveMaster = id;
                }
                _emitRecipeUpdate();
              },
              child: const Text('重置曲线', style: TextStyle(fontSize: 11)),
            ),
          ],
        ),
        Center(
          child: SizedBox(
            width: 240,
            height: 180,
            child: _InteractiveCurveEditor(
              nodes: _activeCurveNodes,
              lineColor: _activeCurveColor,
              onChanged: (next) {
                switch (_curveChannel) {
                  case 1:
                    _recipe.curveR = next;
                  case 2:
                    _recipe.curveG = next;
                  case 3:
                    _recipe.curveB = next;
                  default:
                    _recipe.curveMaster = next;
                }
                _emitRecipeUpdate(commit: false);
              },
              onChangeEnd: () => _emitRecipeUpdate(commit: true),
            ),
          ),
        ),
        const SizedBox(height: 12),
        // 3. 8-band HSL
        Text('8 色相 HSL', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: HaloColors.ink)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 5,
          runSpacing: 5,
          children: [
            for (var i = 0; i < 8; i++)
              ChoiceChip(
                label: Text(hslBandLabels[i], style: const TextStyle(fontSize: 11)),
                selected: _hslBand == i,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => setState(() => _hslBand = i),
              ),
          ],
        ),
        _sliderRow('${hslBandLabels[_hslBand]} · 色相', _recipe.hslHue[_hslBand], -1, 1, (v) {
          _recipe.hslHue[_hslBand] = v;
          _emitRecipeUpdate(commit: false);
        }),
        _sliderRow('${hslBandLabels[_hslBand]} · 饱和度', _recipe.hslSat[_hslBand], -1, 1, (v) {
          _recipe.hslSat[_hslBand] = v;
          _emitRecipeUpdate(commit: false);
        }),
        _sliderRow('${hslBandLabels[_hslBand]} · 明度', _recipe.hslLum[_hslBand], -1, 1, (v) {
          _recipe.hslLum[_hslBand] = v;
          _emitRecipeUpdate(commit: false);
        }),
        const SizedBox(height: 10),
        // 4. 3-way Color Grading
        Text('三轮分离色调', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: HaloColors.ink)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          children: [
            for (var i = 0; i < 3; i++)
              ChoiceChip(
                label: Text(gradingZoneLabels[i], style: const TextStyle(fontSize: 11)),
                selected: _gradingZone == i,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => setState(() => _gradingZone = i),
              ),
          ],
        ),
        _sliderRow('${gradingZoneLabels[_gradingZone]} · 色相 (°)', _recipe.gradingHue[_gradingZone], 0, 360, (v) {
          _recipe.gradingHue[_gradingZone] = v;
          _emitRecipeUpdate(commit: false);
        }),
        _sliderRow('${gradingZoneLabels[_gradingZone]} · 饱和度', _recipe.gradingSat[_gradingZone], 0, 1, (v) {
          _recipe.gradingSat[_gradingZone] = v;
          _emitRecipeUpdate(commit: false);
        }),
        _sliderRow('${gradingZoneLabels[_gradingZone]} · 明度', _recipe.gradingLum[_gradingZone], -1, 1, (v) {
          _recipe.gradingLum[_gradingZone] = v;
          _emitRecipeUpdate(commit: false);
        }),
        _sliderRow('平衡（阴影↔高光）', _recipe.gradingBalance, -1, 1, (v) {
          _recipe.gradingBalance = v;
          _emitRecipeUpdate(commit: false);
        }),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMyRecipesTab() {
    if (_myRecipes.isEmpty) {
      return Center(
        child: Text(
          '还没有保存的配方。\n生成或微调满意后点击下方「存为我的配方」即可持久保存、随时回来修改。',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12.5, color: HaloColors.inkMuted),
        ),
      );
    }
    return ListView.separated(
      itemCount: _myRecipes.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, idx) {
        final item = _myRecipes[idx];
        return LiquidGlassPanel(
          radius: 10,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          interactive: false,
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(item.name, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: HaloColors.ink)),
                    Text(
                      '${item.source}${item.analysis.isEmpty ? "" : " · ${item.analysis}"}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: HaloColors.inkMuted),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: () {
                  _holdingOrigPreview = false;
                  setState(() {
                    _recipe = item.clone();
                    _nameCtrl.text = AiColorRecipe.sanitizeCameraName(_recipe.name);
                    _tab = 1;
                    _status = '已载入配方「${_nameCtrl.text}」并实时预览，可继续微调。';
                  });
                  _refreshAdjustPreview();
                  widget.onApplyRecipe(_recipe);
                },
                child: const Text('微调', style: TextStyle(fontSize: 12)),
              ),
              TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        setState(() {
                          _recipe = item.clone();
                          _nameCtrl.text = AiColorRecipe.sanitizeCameraName(_recipe.name);
                        });
                        _loadIntoActiveSlot(dltpV5: _exportDltpV5);
                      },
                child: Text(
                  widget.targetSlotLabel != null ? '装入 ${widget.targetSlotLabel}' : '装入',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: HaloColors.teal),
                ),
              ),
              IconButton(
                icon: Icon(Icons.delete_outline_rounded, size: 18, color: HaloColors.inkMuted),
                onPressed: () {
                  setState(() => _myRecipes.removeAt(idx));
                  AiColorService.saveMyRecipes(_myRecipes);
                  widget.onRecipesChanged?.call();
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildApiConfigTab() {
    return ListView(
      children: [
        Text(
          '免费 / 低门槛视觉模型申请入口（API Key 仅保存在本机）：',
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: HaloColors.ink),
        ),
        const SizedBox(height: 8),
        for (final p in kAiProviderPresets) ...[
          LiquidGlassPanel(
            radius: 10,
            padding: const EdgeInsets.all(10),
            interactive: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Radio<String>(
                      value: p.id,
                      groupValue: _config.providerId,
                      visualDensity: VisualDensity.compact,
                      activeColor: HaloColors.teal,
                      onChanged: (_) => _selectPresetProvider(p),
                    ),
                    Text(p.label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: HaloColors.ink)),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: HaloColors.teal.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(p.badge, style: TextStyle(fontSize: 10, color: HaloColors.teal)),
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 12),
                  child: Text(p.note, style: TextStyle(fontSize: 11, color: HaloColors.inkMuted)),
                ),
                if (p.signupUrl.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 6, top: 2),
                    child: Wrap(
                      spacing: 4,
                      children: [
                        TextButton.icon(
                          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                          onPressed: () async {
                            await Clipboard.setData(ClipboardData(text: p.signupUrl));
                            if (mounted) setState(() => _status = '已复制申请链接：${p.signupUrl}');
                          },
                          icon: const Icon(Icons.copy_rounded, size: 13),
                          label: const Text('复制链接', style: TextStyle(fontSize: 11)),
                        ),
                        TextButton.icon(
                          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                          onPressed: () async {
                            final ok = await AiColorService.openExternalUrl(p.signupUrl);
                            if (!ok && mounted) {
                              await Clipboard.setData(ClipboardData(text: p.signupUrl));
                              if (mounted) setState(() => _status = '无法自动打开浏览器，已复制链接：${p.signupUrl}');
                            }
                          },
                          icon: const Icon(Icons.open_in_new_rounded, size: 13),
                          label: const Text('打开申请页', style: TextStyle(fontSize: 11)),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
        ],
        const SizedBox(height: 8),
        TextField(
          controller: _baseUrlCtrl,
          style: TextStyle(fontSize: 12.5, color: HaloColors.ink),
          decoration: const InputDecoration(
            isDense: true,
            labelText: 'Base URL（OpenAI 兼容端点）',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _modelCtrl,
          style: TextStyle(fontSize: 12.5, color: HaloColors.ink),
          decoration: const InputDecoration(
            isDense: true,
            labelText: '模型名称（例如 glm-4.6v-flash）',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _apiKeyCtrl,
          obscureText: _obscureKey,
          style: TextStyle(fontSize: 12.5, color: HaloColors.ink),
          decoration: InputDecoration(
            isDense: true,
            labelText: 'API Key（仅存本机）',
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              icon: Icon(_obscureKey ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 18),
              onPressed: () => setState(() => _obscureKey = !_obscureKey),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerRight,
          child: GlassButton(
            label: '保存 API 配置',
            icon: Icons.save_outlined,
            primary: true,
            onPressed: _saveConfig,
          ),
        ),
      ],
    );
  }

  Widget _miniCompareChip(String label, bool active, VoidCallback onTap) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(
          color: active ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            color: active ? const Color(0xFF0E131B) : Colors.white.withValues(alpha: 0.85),
          ),
        ),
      ),
    );
  }

  Widget _sliderRow(String label, double val, double min, double max, ValueChanged<double> onChanged) {
    final text = max > 10 ? val.round().toString() : val.toStringAsFixed(2);
    final labelW = MediaQuery.sizeOf(context).width < 520 ? 86.0 : 112.0;
    return Row(
      children: [
        SizedBox(
          width: labelW,
          child: Text(label, style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted)),
        ),
        Expanded(
          child: Slider(
            value: val.clamp(min, max),
            min: min,
            max: max,
            onChanged: onChanged,
            onChangeEnd: (_) => _emitRecipeUpdate(commit: true),
          ),
        ),
        SizedBox(
          width: 42,
          child: Text(
            text,
            textAlign: TextAlign.right,
            style: TextStyle(fontSize: 11, fontFamily: 'JetBrainsMono', color: HaloColors.ink),
          ),
        ),
      ],
    );
  }
}

/// Interactive monotonic 5-node curve editor painted with Fritsch–Carlson spline preview.
class _InteractiveCurveEditor extends StatefulWidget {
  const _InteractiveCurveEditor({
    required this.nodes,
    required this.lineColor,
    required this.onChanged,
    this.onChangeEnd,
  });

  final List<CurveNode> nodes;
  final Color lineColor;
  final ValueChanged<List<CurveNode>> onChanged;
  final VoidCallback? onChangeEnd;

  @override
  State<_InteractiveCurveEditor> createState() => _InteractiveCurveEditorState();
}

class _InteractiveCurveEditorState extends State<_InteractiveCurveEditor> {
  int? _dragIdx;

  void _updateNode(Offset local, Size size) {
    final idx = _dragIdx;
    if (idx == null || idx < 0 || idx >= widget.nodes.length) return;
    final list = List<CurveNode>.of(widget.nodes);
    final isFirst = idx == 0;
    final isLast = idx == list.length - 1;
    final minX = isFirst ? 0.0 : list[idx - 1].x + 0.05;
    final maxX = isLast ? 1.0 : list[idx + 1].x - 0.05;
    final nx = isFirst ? 0.0 : (isLast ? 1.0 : (local.dx / size.width).clamp(minX, maxX));
    final minY = isFirst ? 0.0 : list[idx - 1].y;
    final maxY = isLast ? 1.0 : list[idx + 1].y;
    final ny = (1.0 - local.dy / size.height).clamp(minY, maxY);
    list[idx] = CurveNode(nx, ny);
    widget.onChanged(list);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (_, box) {
        final size = Size(box.maxWidth, box.maxHeight);
        return GestureDetector(
          onPanStart: (d) {
            var best = -1;
            var bestDist = 26.0;
            for (var i = 0; i < widget.nodes.length; i++) {
              final pt = Offset(widget.nodes[i].x * size.width, (1 - widget.nodes[i].y) * size.height);
              final dist = (d.localPosition - pt).distance;
              if (dist < bestDist) {
                bestDist = dist;
                best = i;
              }
            }
            if (best >= 0) {
              _dragIdx = best;
              _updateNode(d.localPosition, size);
            }
          },
          onPanUpdate: (d) => _updateNode(d.localPosition, size),
          onPanEnd: (_) {
            _dragIdx = null;
            widget.onChangeEnd?.call();
          },
          child: Container(
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: HaloColors.hairline),
            ),
            child: CustomPaint(
              painter: _CurvePainter(nodes: widget.nodes, color: widget.lineColor),
            ),
          ),
        );
      },
    );
  }
}

class _CurvePainter extends CustomPainter {
  _CurvePainter({required this.nodes, required this.color});
  final List<CurveNode> nodes;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = Colors.white.withValues(alpha: 0.08)
      ..strokeWidth = 0.8;
    for (var i = 1; i < 4; i++) {
      final f = i / 4.0;
      canvas.drawLine(Offset(size.width * f, 0), Offset(size.width * f, size.height), grid);
      canvas.drawLine(Offset(0, size.height * f), Offset(size.width, size.height * f), grid);
    }
    canvas.drawLine(Offset(0, size.height), Offset(size.width, 0), grid..color = Colors.white.withValues(alpha: 0.16));

    final samples = sampleMonotonicCurve(nodes, samples: 33);
    final path = Path();
    for (var i = 0; i < samples.length; i++) {
      final x = (i / (samples.length - 1)) * size.width;
      final y = (1.0 - samples[i]) * size.height;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0,
    );

    final dotFill = Paint()..color = color;
    final dotStroke = Paint()
      ..color = Colors.black
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    for (final n in nodes) {
      final c = Offset(n.x * size.width, (1.0 - n.y) * size.height);
      canvas.drawCircle(c, math.max(5.0, 5.5), dotFill);
      canvas.drawCircle(c, math.max(5.0, 5.5), dotStroke);
    }
  }

  @override
  bool shouldRepaint(covariant _CurvePainter old) => old.nodes != nodes || old.color != color;
}

class _RgbScopePainter extends CustomPainter {
  _RgbScopePainter(this.summary);
  final ImageToneSummary summary;

  @override
  void paint(Canvas canvas, Size size) {
    final n = summary.rHist32.length;
    if (n == 0 || size.width <= 0 || size.height <= 0) return;
    var maxV = 1;
    for (var i = 0; i < n; i++) {
      maxV = math.max(maxV, summary.rHist32[i]);
      maxV = math.max(maxV, summary.gHist32[i]);
      maxV = math.max(maxV, summary.bHist32[i]);
    }
    void drawChannel(List<int> bins, Color col) {
      final path = Path();
      for (var i = 0; i < n; i++) {
        final x = (i / (n - 1)) * size.width;
        final y = size.height * (1.0 - (bins[i] / maxV).clamp(0.0, 1.0));
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = col
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.25
          ..isAntiAlias = true,
      );
    }

    drawChannel(summary.rHist32, const Color(0xCCFF6B6B));
    drawChannel(summary.gHist32, const Color(0xCC4ADE80));
    drawChannel(summary.bHist32, const Color(0xCC60A5FA));
  }

  @override
  bool shouldRepaint(covariant _RgbScopePainter old) => old.summary != summary;
}
