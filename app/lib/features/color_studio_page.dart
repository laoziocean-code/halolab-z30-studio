import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:z30_ptpip/z30_ptpip.dart';

import '../core/ai_color_recipe.dart';
import '../core/ai_color_service.dart';
import '../core/android_platform.dart';
import '../core/camera_sim.dart';
import '../core/native_core.dart';
import '../core/preset_guide.dart';
import '../core/studio_state.dart';
import '../core/theme.dart';
import '../widgets/ai_color_sheet.dart';
import '../widgets/camera_sim_preview.dart';
import '../widgets/ios_liquid_glass.dart';
import '../widgets/liquid_glass.dart';

enum _ColorMode { cloudNp3, filmLut }

enum _FilmExportFormat { dltpV5, linearV1, directIsp1kb }

enum _PresetKind { cloudNp3Yf4, cloudNp3Raw, filmCube, filmYf4 }

class _PresetDef {
  _PresetDef({
    required this.id,
    required this.title,
    required this.category,
    required this.source,
    required this.license,
    required this.kind,
    this.subtitle,
    this.assetPath,
    this.filePath,
    this.memoryBytes,
  });

  final String id;
  final String title;
  final String? subtitle;
  final String category;
  final String source;
  final String license;
  final _PresetKind kind;
  final String? assetPath;
  final String? filePath;
  final Uint8List? memoryBytes;

  bool get isCloud => kind == _PresetKind.cloudNp3Yf4 || kind == _PresetKind.cloudNp3Raw;
  bool get isRawNp3 => kind == _PresetKind.cloudNp3Raw;

  ui.Image? miniPreview;
  bool thumbDone = false;
  bool thumbInFlight = false;

  Future<Uint8List> loadBytes() async {
    if (memoryBytes != null) return memoryBytes!;
    if (filePath != null) return File(filePath!).readAsBytes();
    final bd = await rootBundle.load(assetPath!);
    return bd.buffer.asUint8List();
  }
}

class ColorStudioPage extends StatefulWidget {
  const ColorStudioPage({super.key, required this.state});
  final StudioState state;

  @override
  State<ColorStudioPage> createState() => _ColorStudioPageState();
}

// Top-level isolate entry points so closures never capture `_ColorStudioPageState` (which holds unsendable `dart:ui.Image`).
Future<Uint8List?> _compileNp3InIsolate(String libPath, Uint8List raw) => Isolate.run(() {
      final bg = Z30NativeCore.openAt(libPath);
      return bg?.np3ToDirectIspYf4(raw);
    });

Future<Uint8List?> _compileCubeInIsolate(
  String libPath,
  String cubeText,
  String title,
  _FilmExportFormat fmt,
) =>
    Isolate.run(() {
      final bg = Z30NativeCore.openAt(libPath);
      if (bg == null) return null;
      return switch (fmt) {
        _FilmExportFormat.dltpV5 => bg.cubeToDltpV5Yf4(cubeText, title),
        _FilmExportFormat.linearV1 => bg.cubeToLinearV1Yf4(cubeText, title),
        _FilmExportFormat.directIsp1kb => bg.cubeToDirectIspYf4(cubeText, title),
      };
    });

class _ColorStudioPageState extends State<ColorStudioPage> {
  _ColorMode _mode = _ColorMode.cloudNp3;
  _FilmExportFormat _filmExportFormat = Platform.isAndroid
      ? _FilmExportFormat.directIsp1kb
      : _FilmExportFormat.dltpV5;
  int _cloudSlot = 1;
  int _lutSlot = 1;
  int _mobileEditorTab = 0; // 0: 色彩配方, 1: 光晕与质感, 2: 水印与相框

  static const List<({String label, String asset})> _builtInSamples = [
    (label: '默认', asset: 'assets/presets/sample_preview.jpg'),
    (label: '人像', asset: 'assets/presets/samples/sample_02_portrait.jpg'),
    (label: '夜景', asset: 'assets/presets/samples/sample_03_night.jpg'),
    (label: '风光', asset: 'assets/presets/samples/sample_04_landscape.jpg'),
  ];

  final List<CameraSimProfile> _simProfiles = CameraSimCodec.createFactoryProfiles();
  List<AiColorRecipe> _aiRecipes = const [];
  String? _activeAiRecipeId;
  String? _activeSampleAsset = 'assets/presets/sample_preview.jpg';
  final Map<String, String> _writtenSlotByPresetId = {}; // presetId -> 'C03' / 'F12'
  bool _autoRenameOnWrite = true;

  File get _prefsFile {
    if (Platform.isAndroid) {
      final base = AndroidPlatformBridge.cachedAppFilesDir ?? Directory.systemTemp.path;
      return File('$base${Platform.pathSeparator}camera_sims_prefs.json');
    }
    final appData = Platform.environment['APPDATA'] ?? Platform.environment['HOME'] ?? '.';
    return File('$appData${Platform.pathSeparator}HaloLabZ30Studio${Platform.pathSeparator}camera_sims_prefs.json');
  }

  void _loadStudioPrefs() {
    try {
      final f = _prefsFile;
      if (!f.existsSync()) return;
      final decoded = jsonDecode(f.readAsStringSync());
      if (decoded is Map && decoded['autoRenameOnWrite'] is bool) {
        _autoRenameOnWrite = decoded['autoRenameOnWrite'] as bool;
      }
    } catch (_) {}
  }

  void _setAutoRenameOnWrite(bool value) {
    setState(() => _autoRenameOnWrite = value);
    try {
      final f = _prefsFile;
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode({'autoRenameOnWrite': value}));
    } catch (_) {}
  }

  String? get _suggestedActivePresetName {
    final preset = _activePreset;
    if (preset == null) return null;
    return CameraSimConstants.suggestPresetName(preset.title);
  }

  bool _applyAutoRenameIfEnabled(CameraSimProfile prof) {
    if (!_autoRenameOnWrite) return false;
    final nextName = _suggestedActivePresetName;
    if (nextName == null || nextName.isEmpty || nextName == prof.name) return false;
    prof.name = nextName;
    _persistSimProfiles();
    _camNamesCtrl.text = utf8.decode(CameraSimCodec.buildCamNamesTxt(_simProfiles));
    return true;
  }

  File get _writtenSlotsFile {
    if (Platform.isAndroid) {
      final base = AndroidPlatformBridge.cachedAppFilesDir ?? Directory.systemTemp.path;
      return File('$base${Platform.pathSeparator}camera_sims_written.json');
    }
    final appData = Platform.environment['APPDATA'] ?? Platform.environment['HOME'] ?? '.';
    return File('$appData${Platform.pathSeparator}HaloLabZ30Studio${Platform.pathSeparator}camera_sims_written.json');
  }

  void _loadWrittenSlots() {
    try {
      final f = _writtenSlotsFile;
      if (!f.existsSync()) return;
      final decoded = jsonDecode(f.readAsStringSync());
      if (decoded is Map) {
        _writtenSlotByPresetId.clear();
        for (final e in decoded.entries) {
          _writtenSlotByPresetId[e.key.toString()] = e.value.toString();
        }
      }
    } catch (_) {}
  }

  void _persistWrittenSlots() {
    try {
      final f = _writtenSlotsFile;
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode(_writtenSlotByPresetId));
    } catch (_) {}
  }

  void _recordWrittenPreset(String slotCode) {
    final pid = _activePresetId;
    if (pid == null) return;
    // Clear any previous preset mapped to the exact same slot code so each slot badge stays accurate.
    _writtenSlotByPresetId.removeWhere((_, v) => v == slotCode);
    _writtenSlotByPresetId[pid] = slotCode;
    _persistWrittenSlots();
  }

  String _slotCode(int slotNum) => '${_isCloud ? 'C' : 'F'}${slotNum.toString().padLeft(2, '0')}';

  CameraSimProfile get _activeProfile =>
      _isCloud ? _simProfiles[_cloudSlot - 1] : _simProfiles[CameraSimConstants.filmStart + _lutSlot - 1];

  File get _simProfilesFile {
    if (Platform.isAndroid) {
      final base = AndroidPlatformBridge.cachedAppFilesDir ?? Directory.systemTemp.path;
      return File('$base${Platform.pathSeparator}camera_sims.json');
    }
    final appData = Platform.environment['APPDATA'] ?? Platform.environment['HOME'] ?? '.';
    return File('$appData${Platform.pathSeparator}HaloLabZ30Studio${Platform.pathSeparator}camera_sims.json');
  }

  void _loadSavedSimProfiles() {
    try {
      final f = _simProfilesFile;
      if (!f.existsSync()) return;
      final list = jsonDecode(f.readAsStringSync()) as List<dynamic>;
      for (final item in list) {
        if (item is! Map<String, dynamic>) continue;
        final id = (item['id'] as num?)?.toInt();
        if (id == null || id < 0 || id >= _simProfiles.length) continue;
        final name = item['name'] as String?;
        if (name != null && name.isNotEmpty) {
          final safe = CameraSimConstants.sanitizeAsciiName(name);
          if (safe.isNotEmpty) _simProfiles[id].name = safe;
        }
        final w1 = (item['w1'] as num?)?.toInt();
        final w2 = (item['w2'] as num?)?.toInt();
        if (w1 != null && w2 != null) {
          _simProfiles[id].applyWords(w1, w2);
        }
      }
    } catch (_) {}
  }

  void _persistSimProfiles() {
    try {
      final f = _simProfilesFile;
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode([for (final p in _simProfiles) p.toJson()]));
    } catch (_) {}
  }

  void _mutateProfile(VoidCallback fn) {
    setState(fn);
    _persistSimProfiles();
  }

  void _resetActiveProfileToFactory() {
    final defaults = CameraSimCodec.createFactoryProfiles();
    final idx = _activeProfile.id;
    final def = defaults[idx];
    final (w1, w2) = def.packWords();
    _mutateProfile(() {
      _simProfiles[idx].name = def.name;
      _simProfiles[idx].applyWords(w1, w2);
    });
    widget.state.showToast('已恢复 ${def.codeLabel} 出厂默认配置');
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) widget.state.clearToast();
    });
  }

  Future<void> _renameActiveProfile() async {
    final p = _activeProfile;
    final ctrl = TextEditingController(text: p.name);
    final suggestedName = _suggestedActivePresetName;
    final t = isMobileIosLayout(context) ? IosGlassTokens.of(context) : null;
    String? res;

    if (isMobileIosLayout(context) && t != null) {
      res = await showGeneralDialog<String>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'rename',
        barrierColor: Colors.black.withValues(alpha: t.isLight ? 0.25 : 0.55),
        transitionDuration: const Duration(milliseconds: 240),
        pageBuilder: (ctx, _, __) => StatefulBuilder(
          builder: (ctx2, setLocal) {
            final raw = ctrl.text;
            final hasCn = CameraSimConstants.hasNonAscii(raw);
            final preview = CameraSimConstants.sanitizeAsciiName(raw);
            return Center(
              child: Padding(
                padding: EdgeInsets.fromLTRB(24, 24, 24, MediaQuery.viewInsetsOf(ctx2).bottom + 24),
                child: Material(
                  color: Colors.transparent,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 360),
                    child: IosGlassSurface(
                      radius: 26,
                      blur: 28,
                      strong: true,
                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('重命名模拟相机 ${p.codeLabel}', style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700, color: t.ink)),
                          const SizedBox(height: 6),
                          Text(
                            '机内 CAM_NAMES.TXT 仅支持英文、数字与常用符号（ASCII，最多 16 字符），中文无法在机内显示。',
                            style: TextStyle(fontSize: 12, height: 1.45, color: t.inkSecondary),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: ctrl,
                            autofocus: true,
                            maxLength: CameraSimConstants.customNameMaxLen,
                            onChanged: (_) => setLocal(() {}),
                            style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 14, color: t.ink),
                            decoration: const InputDecoration(hintText: '例如：Portra 400 / Street B&W'),
                          ),
                          if (hasCn)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(
                                '检测到中文或非 ASCII 字符，保存时将自动过滤为：${preview.isEmpty ? '(空)' : preview}',
                                style: TextStyle(fontSize: 11.5, color: t.warn),
                              ),
                            ),
                          if (suggestedName != null && suggestedName != raw.trim())
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: GestureDetector(
                                onTap: () {
                                  ctrl.text = suggestedName;
                                  ctrl.selection = TextSelection.collapsed(offset: suggestedName.length);
                                  setLocal(() {});
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(10),
                                    color: t.accent.withValues(alpha: 0.12),
                                    border: Border.all(color: t.accent.withValues(alpha: 0.28)),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.auto_fix_high_rounded, size: 13.5, color: t.accent),
                                      const SizedBox(width: 5),
                                      Text(
                                        '填入当前滤镜名：$suggestedName',
                                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: t.accent),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              IosGlassButton(label: '取消', compact: true, onPressed: () => Navigator.of(ctx).pop()),
                              const SizedBox(width: 8),
                              IosGlassButton(
                                label: '确认改名',
                                primary: true,
                                compact: true,
                                onPressed: () => Navigator.of(ctx).pop(ctrl.text),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
    } else {
      res = await showDialog<String>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx2, setLocal) => AlertDialog(
            backgroundColor: HaloColors.surface,
            title: Text('重命名模拟相机 ${p.codeLabel}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('机内仅支持英文/数字/符号（ASCII，最多 16 字符）。', style: TextStyle(fontSize: 12, color: HaloColors.inkSecondary)),
                const SizedBox(height: 10),
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  maxLength: CameraSimConstants.customNameMaxLen,
                  onChanged: (_) => setLocal(() {}),
                  style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
                ),
                if (suggestedName != null && suggestedName != ctrl.text.trim()) ...[
                  const SizedBox(height: 6),
                  GlassCapsule(
                    label: '填入当前滤镜名：$suggestedName',
                    icon: Icons.auto_fix_high_rounded,
                    onTap: () {
                      ctrl.text = suggestedName;
                      ctrl.selection = TextSelection.collapsed(offset: suggestedName.length);
                      setLocal(() {});
                    },
                  ),
                ],
              ],
            ),
            actions: [
              GlassButton(label: '取消', compact: true, onPressed: () => Navigator.of(ctx).pop()),
              GlassButton(label: '确定', primary: true, compact: true, onPressed: () => Navigator.of(ctx).pop(ctrl.text)),
            ],
          ),
        ),
      );
    }
    if (res != null) {
      final safe = CameraSimConstants.sanitizeAsciiName(res);
      if (safe.isNotEmpty) {
        _mutateProfile(() {
          p.name = safe;
          _camNamesCtrl.text = utf8.decode(CameraSimCodec.buildCamNamesTxt(_simProfiles));
        });
      }
    }
  }

  Uint8List? _pendingBytes;
  Uint8List? _activeRawBytes;
  String? _pendingName;
  String? _activePresetId;
  _PresetDef? _activePreset;

  final _camNamesCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();
  String _category = 'all';
  String _query = '';
  bool _busy = false;
  double _progress = 0;
  double _splitPos = 0.5;
  PreviewCompareMode _compareMode = PreviewCompareMode.effect;
  PreviewCompareMode _lastNonOrigMode = PreviewCompareMode.effect;
  bool _holdingOrigKey = false;
  String _status = '正在加载预设配方库…';

  final List<_PresetDef> _library = [];
  Uint8List? _previewEncodedBytes;
  Uint8List? _baseRgba;
  int _baseW = 0;
  int _baseH = 0;
  ui.Image? _origImage;
  ui.Image? _gradedImage;
  Uint8List? _miniBaseRgba;
  int _miniW = 0;
  int _miniH = 0;

  final List<_PresetDef> _thumbQueue = [];
  int _activeThumbJobs = 0;
  int _thumbEpoch = 0;

  static const _cloudCategories = [
    ('all', '全部'),
    ('movie', '电影'),
    ('fresh', '清新'),
    ('vintage', '复古'),
    ('film', '胶片'),
    ('portrait', '人像'),
    ('custom', '自定义'),
  ];

  static const _lutCategories = [
    ('all', '全部'),
    ('negative', '彩色负片'),
    ('slide', '反转片'),
    ('cinema', '电影'),
    ('bw', '黑白'),
    ('instant', '拍立得'),
    ('vintage', '复古'),
    ('portrait', '人像'),
    ('custom', '自定义'),
  ];

  bool get _isCloud => _mode == _ColorMode.cloudNp3;
  int get _selectedSlot => _isCloud ? _cloudSlot : _lutSlot;
  set _selectedSlot(int v) {
    if (_isCloud) {
      _cloudSlot = v;
    } else {
      _lutSlot = v;
    }
  }

  List<(String, String)> get _currentCategories => _isCloud ? _cloudCategories : _lutCategories;

  List<_PresetDef> get _modeLibrary => _library.where((p) => p.isCloud == _isCloud).toList();

  List<_PresetDef> get _filteredPresets {
    final q = _query.toLowerCase();
    return _library.where((p) {
      if (p.isCloud != _isCloud) return false;
      if (_category != 'all' && p.category != _category) return false;
      if (q.isNotEmpty) {
        final guide = PresetGuide.describe(
          id: p.id,
          title: p.title,
          subtitle: p.subtitle,
          category: p.category,
          isCloud: p.isCloud,
        );
        return p.title.toLowerCase().contains(q) ||
            (p.subtitle?.toLowerCase().contains(q) ?? false) ||
            p.source.toLowerCase().contains(q) ||
            p.category.toLowerCase().contains(q) ||
            guide.shortTag.toLowerCase().contains(q) ||
            guide.summary.toLowerCase().contains(q) ||
            guide.scenes.any((s) => s.toLowerCase().contains(q));
      }
      return true;
    }).toList();
  }

  void _showPresetDetailSheet(_PresetDef p) {
    final guide = PresetGuide.describe(
      id: p.id,
      title: p.title,
      subtitle: p.subtitle,
      category: p.category,
      isCloud: p.isCloud,
    );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final t = IosGlassTokens.of(ctx);
        return Padding(
          padding: EdgeInsets.fromLTRB(12, 0, 12, MediaQuery.of(ctx).padding.bottom + 12),
          child: IosGlassSurface(
            radius: 26,
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: t.inkMuted.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    if (p.miniPreview != null) ...[
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: SizedBox(
                          width: 58,
                          height: 58,
                          child: RawImage(image: p.miniPreview, fit: BoxFit.cover),
                        ),
                      ),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  p.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: t.ink),
                                ),
                              ),
                              const SizedBox(width: 6),
                              IosStatusPill(label: guide.shortTag, color: t.accent, dot: false),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${p.isCloud ? '云创 NP3 · 1KB 秒推' : '3D LUT 胶片库'} · ${p.source}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11.5, color: t.inkSecondary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  guide.summary,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink, height: 1.45),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: t.glassFillSunken,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: t.borderBottom),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.palette_outlined, size: 15, color: t.accent),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              '色调特征：${guide.toneStyle}',
                              style: TextStyle(fontSize: 12, color: t.inkSecondary, height: 1.4),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.wb_sunny_outlined, size: 15, color: t.warn),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              '光线建议：${guide.lightTip}',
                              style: TextStyle(fontSize: 12, color: t.inkSecondary, height: 1.4),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final s in guide.scenes)
                      IosStatusPill(label: '# $s', color: t.ok, dot: false),
                  ],
                ),
                const SizedBox(height: 16),
                IosGlassButton(
                  label: '选用并实时预览此配方',
                  icon: Icons.check_circle_outline_rounded,
                  primary: true,
                  expanded: true,
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    _selectPreset(p);
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  int get _cloudCount => _library.where((p) => p.isCloud).length;
  int get _lutCount => _library.where((p) => !p.isCloud).length;

  @override
  void initState() {
    super.initState();
    _loadStudioPrefs();
    _loadSavedSimProfiles();
    _loadWrittenSlots();
    _reloadAiRecipes();
    _camNamesCtrl.text = utf8.decode(CameraSimCodec.buildCamNamesTxt(_simProfiles));
    _initLibraryAndPreview();
  }

  void _reloadAiRecipes() {
    final loaded = AiColorService.loadMyRecipes()
        .where((r) => r.source != '未生成')
        .toList();
    if (mounted) {
      setState(() => _aiRecipes = loaded);
    } else {
      _aiRecipes = loaded;
    }
  }

  @override
  void dispose() {
    _thumbEpoch++;
    _camNamesCtrl.dispose();
    _searchCtrl.dispose();
    _origImage?.dispose();
    _gradedImage?.dispose();
    for (final p in _library) {
      p.miniPreview?.dispose();
    }
    super.dispose();
  }

  Future<void> _initLibraryAndPreview() async {
    _library.clear();

    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final libCandidates = [
      '$exeDir${Platform.pathSeparator}presets_library',
      'presets_library',
      '..${Platform.pathSeparator}presets_library',
    ];
    String? loadedLibRoot;
    for (final root in libCandidates) {
      final mf = File('$root${Platform.pathSeparator}library_manifest.json');
      if (mf.existsSync()) {
        try {
          final decoded = jsonDecode(mf.readAsStringSync()) as Map<String, dynamic>;
          for (final m in (decoded['presets'] as List? ?? const [])) {
            final rel = (m['rel_path'] as String).replaceAll('/', Platform.pathSeparator);
            final full = '$root${Platform.pathSeparator}$rel';
            if (!File(full).existsSync()) continue;
            final isNp3 = m['kind'] == 'np3_1kb';
            _library.add(_PresetDef(
              id: m['id'] as String,
              title: m['title'] as String,
              subtitle: m['subtitle'] as String?,
              category: (m['category'] as String?) ?? (isNp3 ? 'film' : 'vintage'),
              source: (m['source'] as String?) ?? 'Local',
              license: (m['license'] as String?) ?? 'MIT',
              kind: isNp3 ? _PresetKind.cloudNp3Yf4 : _PresetKind.filmCube,
              filePath: full,
            ));
          }
          loadedLibRoot = root;
          break;
        } catch (_) {}
      }
    }

    // Load full 335-preset desktop-parity mother library from APK assets when local folder isn't beside exe
    if (_library.isEmpty) {
      try {
        final rawManifest = await rootBundle.loadString('assets/presets_library/library_manifest.json');
        final decoded = jsonDecode(rawManifest) as Map<String, dynamic>;
        for (final m in (decoded['presets'] as List? ?? const [])) {
          final rel = (m['rel_path'] as String).replaceAll('\\', '/');
          final isNp3 = m['kind'] == 'np3_1kb';
          _library.add(_PresetDef(
            id: m['id'] as String,
            title: m['title'] as String,
            subtitle: m['subtitle'] as String?,
            category: (m['category'] as String?) ?? (isNp3 ? 'film' : 'vintage'),
            source: (m['source'] as String?) ?? 'Built-in',
            license: (m['license'] as String?) ?? 'MIT',
            kind: isNp3 ? _PresetKind.cloudNp3Yf4 : _PresetKind.filmCube,
            assetPath: 'assets/presets_library/$rel',
          ));
        }
        loadedLibRoot = 'assets/presets_library';
      } catch (e) {
        widget.state.log('加载完整内置母库失败，尝试精简资源：$e');
      }
    }

    if (_library.isEmpty) {
      try {
        final rawCat = await rootBundle.loadString('assets/presets/presets_catalog.json');
        final cat = jsonDecode(rawCat) as Map<String, dynamic>;
        for (final m in (cat['np3'] as List? ?? const [])) {
          _library.add(_PresetDef(
            id: 'a_${m['id']}',
            title: m['title'] as String,
            subtitle: m['slot_hint'] as String?,
            category: 'film',
            source: 'Wonder Lantern',
            license: 'MIT',
            kind: _PresetKind.cloudNp3Yf4,
            assetPath: m['asset'] as String,
          ));
        }
        for (final m in (cat['film'] as List? ?? const [])) {
          _library.add(_PresetDef(
            id: 'a_${m['id']}',
            title: m['title'] as String,
            subtitle: 'Built-in Film',
            category: 'negative',
            source: 'SpektraFilm',
            license: 'CC-BY-SA-4.0',
            kind: _PresetKind.filmCube,
            assetPath: m['asset'] as String,
          ));
        }
      } catch (e) {
        widget.state.log('加载内置预设失败：$e');
      }
    }

    final savedPath = widget.state.lastPreviewImagePath;
    if (savedPath != null && File(savedPath).existsSync()) {
      _activeSampleAsset = null;
      await _loadPreviewFromFile(savedPath, silent: true);
    } else {
      _activeSampleAsset = 'assets/presets/sample_preview.jpg';
      final bd = await rootBundle.load('assets/presets/sample_preview.jpg');
      await _setPreviewBytes(bd.buffer.asUint8List());
    }

    if (mounted) {
      setState(() {
        _status =
            '已载入云创 $_cloudCount 套 · 胶片 LUT $_lutCount 套${loadedLibRoot != null ? '（两库已彻底隔离）' : ''}，切换顶部模式可分别预览与写入。';
      });
    }
    final firstInMode = _modeLibrary.firstOrNull;
    if (firstInMode != null) {
      await _selectPreset(firstInMode);
    }
  }

  Future<void> _switchMode(_ColorMode next) async {
    if (_mode == next) return;
    _thumbEpoch++;
    _thumbQueue.clear();
    _searchCtrl.clear();
    setState(() {
      _mode = next;
      _category = 'all';
      _query = '';
      _pendingBytes = null;
      _activeRawBytes = null;
      _pendingName = null;
      _activePresetId = null;
      _activePreset = null;
      _gradedImage?.dispose();
      _gradedImage = null;
      _status = next == _ColorMode.cloudNp3
          ? '已切换到「云创 NP3」模式（仅展示 1KB 云创 .YF4 / .NP3，写入 B01~B32）。'
          : '已切换到「胶片 LUT」模式（仅展示 .cube / 全尺寸 .YF4，写入 LUT01~LUT32）。';
    });
    final first = _modeLibrary.firstOrNull;
    if (first != null) {
      await _selectPreset(first);
    }
  }

  Future<ui.Image> _rgbaToImage(Uint8List rgba, int w, int h) async {
    final buf = await ui.ImmutableBuffer.fromUint8List(rgba);
    final desc = ui.ImageDescriptor.raw(buf, width: w, height: h, pixelFormat: ui.PixelFormat.rgba8888);
    final codec = await desc.instantiateCodec();
    final frame = await codec.getNextFrame();
    desc.dispose();
    buf.dispose();
    return frame.image;
  }

  Future<void> _setPreviewBytes(Uint8List encodedBytes) async {
    _previewEncodedBytes = encodedBytes;
    final codec = await ui.instantiateImageCodec(encodedBytes, targetWidth: 520);
    final frame = await codec.getNextFrame();
    final img = frame.image;
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (bd == null) return;
    _origImage?.dispose();
    _origImage = img;
    _baseW = img.width;
    _baseH = img.height;
    _baseRgba = bd.buffer.asUint8List();

    final miniCodec = await ui.instantiateImageCodec(encodedBytes, targetWidth: 120);
    final miniFrame = await miniCodec.getNextFrame();
    final miniImg = miniFrame.image;
    final miniBd = await miniImg.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (miniBd != null) {
      _miniW = miniImg.width;
      _miniH = miniImg.height;
      _miniBaseRgba = miniBd.buffer.asUint8List();
    }
    miniImg.dispose();

    _thumbEpoch++;
    _thumbQueue.clear();
    for (final p in _library) {
      p.miniPreview?.dispose();
      p.miniPreview = null;
      p.thumbDone = false;
      p.thumbInFlight = false;
    }
  }

  void _enqueueMiniThumb(_PresetDef p) {
    if (p.thumbDone || p.thumbInFlight || p.miniPreview != null) return;
    if (p.kind == _PresetKind.filmYf4) return;
    if (_thumbQueue.contains(p)) return;
    _thumbQueue.add(p);
    _pumpThumbQueue();
  }

  void _pumpThumbQueue() {
    final core = widget.state.nativeCore;
    final base = _miniBaseRgba;
    if (core == null || base == null) return;
    while (_activeThumbJobs < 2 && _thumbQueue.isNotEmpty) {
      final p = _thumbQueue.removeAt(0);
      if (p.isCloud != _isCloud || p.thumbDone || p.thumbInFlight) continue;
      p.thumbInFlight = true;
      _activeThumbJobs++;
      final epoch = _thumbEpoch;
      _renderOneMiniThumb(p, core, base, epoch);
    }
  }

  Future<void> _renderOneMiniThumb(_PresetDef p, Z30NativeCore core, Uint8List base, int epoch) async {
    try {
      final raw = await p.loadBytes();
      if (!mounted || epoch != _thumbEpoch) return;
      final out = switch (p.kind) {
        _PresetKind.cloudNp3Yf4 => core.applyYf4Rgba(raw, base, _miniW, _miniH),
        _PresetKind.cloudNp3Raw => core.applyNp3Rgba(raw, base, _miniW, _miniH),
        _PresetKind.filmCube => core.applyCubeRgba(utf8.decode(raw, allowMalformed: true), base, _miniW, _miniH),
        _PresetKind.filmYf4 => null,
      };
      if (out != null && mounted && epoch == _thumbEpoch) {
        final img = await _rgbaToImage(out, _miniW, _miniH);
        if (mounted && epoch == _thumbEpoch) {
          setState(() {
            p.miniPreview?.dispose();
            p.miniPreview = img;
            p.thumbDone = true;
          });
        } else {
          img.dispose();
        }
      } else {
        p.thumbDone = true;
      }
    } catch (_) {
      p.thumbDone = true;
    } finally {
      p.thumbInFlight = false;
      _activeThumbJobs--;
      if (mounted) _pumpThumbQueue();
    }
  }

  Future<void> _loadPreviewFromFile(String path, {bool silent = false}) async {
    try {
      var bytes = await File(path).readAsBytes();
      if (path.toLowerCase().endsWith('.nef')) {
        final ext = widget.state.nativeCore?.extractNefJpeg(bytes);
        if (ext == null) throw StateError('无法提取 .NEF 预览');
        bytes = ext;
      }
      await _setPreviewBytes(bytes);
      final cur = _library.where((p) => p.id == _activePresetId).firstOrNull;
      if (cur != null) await _selectPreset(cur);
      if (!silent && mounted) {
        setState(() => _status = '已切换预览样张：${path.split(Platform.pathSeparator).last}');
      }
    } catch (e) {
      if (!silent && mounted) setState(() => _status = '样张加载失败：$e');
    }
  }

  Future<void> _pickPreviewImage() async {
    final res = await FilePicker.platform.pickFiles(
      dialogTitle: '选择预览样张（JPG / PNG / NEF）',
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png', 'nef'],
    );
    if (res == null || res.files.single.path == null) return;
    final path = res.files.single.path!;
    _activeSampleAsset = null;
    widget.state.setPreviewImagePath(path);
    await _loadPreviewFromFile(path);
  }

  Future<void> _selectBuiltInSample(String assetPath) async {
    try {
      final bd = await rootBundle.load(assetPath);
      setState(() => _activeSampleAsset = assetPath);
      await _setPreviewBytes(bd.buffer.asUint8List());
      final cur = _library.where((p) => p.id == _activePresetId).firstOrNull;
      if (cur != null) await _selectPreset(cur);
    } catch (e) {
      if (mounted) setState(() => _status = '切换内置样张失败：$e');
    }
  }

  Widget _buildSampleStrip({required bool mobile}) {
    final t = mobile ? IosGlassTokens.of(context) : null;
    return SizedBox(
      height: mobile ? 48 : 42,
      child: Row(
        children: [
          for (final sample in _builtInSamples) ...[
            Expanded(
              child: GestureDetector(
                onTap: () => _selectBuiltInSample(sample.asset),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(mobile ? 10 : 7),
                    border: Border.all(
                      color: _activeSampleAsset == sample.asset
                          ? (mobile ? t!.accent : HaloColors.tealBright)
                          : (mobile ? t!.borderTop : HaloColors.hairline),
                      width: _activeSampleAsset == sample.asset ? 1.8 : 1.0,
                    ),
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Image.asset(sample.asset, fit: BoxFit.cover, cacheWidth: 160),
                      Container(
                        alignment: Alignment.bottomCenter,
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.transparent, Color(0xB8000000)],
                          ),
                        ),
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Text(
                          sample.label,
                          style: const TextStyle(color: Colors.white, fontSize: 9.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
          GestureDetector(
            onTap: _pickPreviewImage,
            child: Container(
              width: mobile ? 50 : 48,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(mobile ? 10 : 7),
                color: _activeSampleAsset == null
                    ? (mobile ? t!.accent.withValues(alpha: 0.2) : HaloColors.tealSoftBg)
                    : (mobile ? t!.glassFillSunken : HaloColors.surfaceSunken),
                border: Border.all(
                  color: _activeSampleAsset == null
                      ? (mobile ? t!.accent : HaloColors.tealBright)
                      : (mobile ? t!.borderTop : HaloColors.hairline),
                ),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.add_photo_alternate_outlined,
                    size: 14,
                    color: mobile ? t!.ink : HaloColors.inkSecondary,
                  ),
                  Text(
                    '自选',
                    style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w600,
                      color: mobile ? t!.ink : HaloColors.inkSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _swapSlots(int slotA, int slotB) async {
    if (slotA == slotB || _busy) return;
    final kind = _isCloud ? WlSlotKind.np3 : WlSlotKind.lut;
    final card = widget.state.activeCard;
    final client = widget.state.client;
    if (card == null && (client == null || !client.isConnected)) {
      widget.state.showToast('请先插入 SD 卡或连接相机后再拖拽排序', isError: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final ok = card != null && !Platform.isAndroid
          ? await card.swapSlots(kind: kind, slotA: slotA, slotB: slotB)
          : (client != null && client.isConnected
              ? await client.swapSlots(kind: kind, slotA: slotA, slotB: slotB)
              : await card!.swapSlots(kind: kind, slotA: slotA, slotB: slotB));
      if (!ok) {
        if (mounted) widget.state.showToast('交换槽位失败，请确认固件为 halolab-v24', isError: true);
        return;
      }
      final base = _isCloud ? 0 : CameraSimConstants.filmStart;
      final pa = _simProfiles[base + slotA - 1];
      final pb = _simProfiles[base + slotB - 1];
      final nameA = pa.name;
      final (w1a, w2a) = pa.packWords();
      final nameB = pb.name;
      final (w1b, w2b) = pb.packWords();
      pa.name = nameB;
      pa.applyWords(w1b, w2b);
      pb.name = nameA;
      pb.applyWords(w1a, w2a);
      _persistSimProfiles();

      final codeA = _slotCode(slotA);
      final codeB = _slotCode(slotB);
      final keysA = _writtenSlotByPresetId.entries.where((e) => e.value == codeA).map((e) => e.key).toList();
      final keysB = _writtenSlotByPresetId.entries.where((e) => e.value == codeB).map((e) => e.key).toList();
      for (final k in keysA) {
        _writtenSlotByPresetId[k] = codeB;
      }
      for (final k in keysB) {
        _writtenSlotByPresetId[k] = codeA;
      }
      _persistWrittenSlots();
      widget.state.refreshCards();
      if (mounted) {
        setState(() {
          _selectedSlot = slotB;
          _status = '已原子交换槽位 $codeA ↔ $codeB';
        });
        widget.state.showToast('已交换 $codeA ↔ $codeB');
      }
    } catch (e) {
      if (mounted) widget.state.showToast('交换槽位失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmDeleteSlot(int slotNum) async {
    if (_busy) return;
    final code = _slotCode(slotNum);
    final kind = _isCloud ? WlSlotKind.np3 : WlSlotKind.lut;
    final card = widget.state.activeCard;
    final client = widget.state.client;
    if (card == null && (client == null || !client.isConnected)) {
      widget.state.showToast('请先插入 SD 卡或连接相机', isError: true);
      return;
    }
    final confirmed = isMobileIosLayout(context)
        ? await showIosGlassDialog(
            context,
            title: '确认删除槽位 $code',
            message: '此操作会从相机/SD 卡删除 $code 的色彩文件并清空该槽位的已写标记，不可恢复。',
            confirmLabel: '删除此槽',
            cancelLabel: '取消',
            danger: true,
          )
        : await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              backgroundColor: HaloColors.surface,
              title: Text('确认删除槽位 $code', style: TextStyle(color: HaloColors.ink, fontSize: 15, fontWeight: FontWeight.w600)),
              content: Text('将删除 $code 对应的色彩文件并清除槽位记录，是否继续？', style: TextStyle(color: HaloColors.inkSecondary, fontSize: 12.5)),
              actions: [
                GlassButton(label: '取消', compact: true, onPressed: () => Navigator.of(ctx).pop(false)),
                GlassButton(label: '删除此槽', compact: true, onPressed: () => Navigator.of(ctx).pop(true)),
              ],
            ),
          );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final ok = card != null && !Platform.isAndroid
          ? await card.deleteSlot(kind: kind, slot: slotNum)
          : (client != null && client.isConnected
              ? await client.deleteSlot(kind: kind, slot: slotNum)
              : await card!.deleteSlot(kind: kind, slot: slotNum));
      if (!ok) {
        if (mounted) widget.state.showToast('删除槽位失败，请确认固件为 halolab-v24', isError: true);
        return;
      }
      _writtenSlotByPresetId.removeWhere((_, v) => v == code);
      _persistWrittenSlots();
      widget.state.refreshCards();
      if (mounted) {
        setState(() => _status = '已删除槽位 $code');
        widget.state.showToast('已删除槽位 $code');
      }
    } catch (e) {
      if (mounted) widget.state.showToast('删除槽位失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importPresetFolder() async {
    final modeLabel = _isCloud ? '云创' : 'LUT';
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: _isCloud ? '选择云创文件夹（仅导入 1KB .YF4 / .NP3 / .NCP）' : '选择胶片 LUT 文件夹（仅导入 .cube / 大尺寸 .YF4）',
    );
    if (dir == null) return;
    var added = 0;
    var skippedOtherMode = 0;
    for (final entity in Directory(dir).listSync(recursive: true)) {
      if (entity is! File) continue;
      final lower = entity.path.toLowerCase();
      final len = entity.lengthSync();
      final name = entity.path.split(Platform.pathSeparator).last;
      final stem = name.replaceAll(RegExp(r'\.(cube|yf4|np3|ncp)$', caseSensitive: false), '');

      if (_isCloud) {
        if (lower.endsWith('.cube') || (lower.endsWith('.yf4') && len > 2048)) {
          skippedOtherMode++;
          continue;
        }
        final isSmallYf4 = lower.endsWith('.yf4') && len <= 2048;
        final isNp3Raw = lower.endsWith('.np3') || lower.endsWith('.ncp');
        if (!isSmallYf4 && !isNp3Raw) continue;
        final id = 'custom_cloud_${entity.path.hashCode}';
        if (_library.any((e) => e.id == id)) continue;
        _library.add(_PresetDef(
          id: id,
          title: stem,
          subtitle: isNp3Raw ? '本地 .NP3/.NCP' : '本地云创',
          category: 'custom',
          source: '本地导入',
          license: 'User',
          kind: isNp3Raw ? _PresetKind.cloudNp3Raw : _PresetKind.cloudNp3Yf4,
          filePath: entity.path,
        ));
        added++;
      } else {
        if (lower.endsWith('.np3') || lower.endsWith('.ncp') || (lower.endsWith('.yf4') && len <= 2048)) {
          skippedOtherMode++;
          continue;
        }
        final isCube = lower.endsWith('.cube');
        final isLargeYf4 = lower.endsWith('.yf4') && len > 2048;
        if (!isCube && !isLargeYf4) continue;
        final id = 'custom_lut_${entity.path.hashCode}';
        if (_library.any((e) => e.id == id)) continue;
        _library.add(_PresetDef(
          id: id,
          title: stem,
          subtitle: isLargeYf4 ? '全尺寸 .YF4' : '本地 .cube',
          category: 'custom',
          source: '本地导入',
          license: 'User',
          kind: isLargeYf4 ? _PresetKind.filmYf4 : _PresetKind.filmCube,
          filePath: entity.path,
        ));
        added++;
      }
    }
    setState(() {
      if (added > 0) _category = 'custom';
      final skipHint = skippedOtherMode > 0 ? '（已自动隔离忽略 $skippedOtherMode 个另一模式文件）' : '';
      _status = added > 0
          ? '已导入 $added 个自定义$modeLabel预设$skipHint。'
          : '该目录下未找到符合$modeLabel模式的文件$skipHint。';
    });
    widget.state.log('导入自定义$modeLabel目录：$dir（+$added，隔离忽略 $skippedOtherMode）');
  }

  Future<void> _selectPreset(_PresetDef preset) async {
    if (preset.isCloud != _isCloud) return;
    final core = widget.state.nativeCore;
    final base = _baseRgba;
    final raw = await preset.loadBytes();

    Uint8List? pendingYf4;
    Uint8List? gradedRgba;
    String nextStatus;

    if (preset.kind == _PresetKind.cloudNp3Raw) {
      if (core != null && base != null) {
        gradedRgba = core.applyNp3Rgba(raw, base, _baseW, _baseH);
      }
      nextStatus =
          '已套用原始 .NP3/.NCP「${preset.title}」实时预览（${raw.length} B）· 写入 B${_cloudSlot.toString().padLeft(2, '0')} 时将自动以 DE2000 编译为 1KB Direct-ISP .YF4。';
    } else if (preset.kind == _PresetKind.cloudNp3Yf4) {
      pendingYf4 = raw;
      if (core != null && base != null) {
        gradedRgba = core.applyYf4Rgba(raw, base, _baseW, _baseH);
      }
      nextStatus =
          '已套用云创「${preset.title}」（${raw.length} B Direct-ISP .YF4，含 32 扇区 HS01 渲染），可直接写入 B${_cloudSlot.toString().padLeft(2, '0')}。';
    } else if (preset.kind == _PresetKind.filmYf4) {
      pendingYf4 = raw;
      if (core != null && base != null) {
        gradedRgba = core.applyYf4Rgba(raw, base, _baseW, _baseH);
      }
      final mb = (raw.length / 1048576).toStringAsFixed(1);
      nextStatus =
          '已载入全尺寸 .YF4「${preset.title}」（$mb MiB）并完成实时预览，可直接写入 LUT${_lutSlot.toString().padLeft(2, '0')}。';
    } else {
      final cubeText = utf8.decode(raw, allowMalformed: true);
      if (core != null && base != null) {
        gradedRgba = core.applyCubeRgba(cubeText, base, _baseW, _baseH);
      }
      final fmtLabel = switch (_filmExportFormat) {
        _FilmExportFormat.dltpV5 => '16.5 MiB DLTP v5 完整 3D LUT',
        _FilmExportFormat.linearV1 => '64 MiB Linear v1 完整 3D LUT',
        _FilmExportFormat.directIsp1kb => '1KB DE2000 Direct-ISP',
      };
      nextStatus =
          '已套用胶片 LUT「${preset.title}」实时预览 · 写入 LUT${_lutSlot.toString().padLeft(2, '0')} 时将按「$fmtLabel」在后台编译输出。';
    }

    ui.Image? newImg;
    if (gradedRgba != null) {
      newImg = await _rgbaToImage(gradedRgba, _baseW, _baseH);
    }

    if (!mounted) {
      newImg?.dispose();
      return;
    }
    setState(() {
      _activePresetId = preset.id;
      _activePreset = preset;
      _activeRawBytes = raw;
      _pendingBytes = pendingYf4;
      _pendingName = '${preset.title} (${preset.source})';
      _gradedImage?.dispose();
      _gradedImage = newImg;
      _status = nextStatus;
    });
  }

  bool get _hasWritablePreset => _pendingBytes != null || _activeRawBytes != null;

  Future<Uint8List?> _compileActivePresetForWrite({bool forceDirectIsp1kb = false}) async {
    final preset = _activePreset;
    if (preset == null) return _pendingBytes;
    if (!forceDirectIsp1kb && _pendingBytes != null) return _pendingBytes;
    final raw = _activeRawBytes ?? await preset.loadBytes();
    final libPath = Z30NativeCore.libraryPath;
    if (libPath == null) return null;

    if (preset.kind == _PresetKind.cloudNp3Raw) {
      if (mounted) setState(() => _status = '正在以 DE2000 拟合将「${preset.title}」编译为 1KB Direct-ISP .YF4…');
      return _compileNp3InIsolate(libPath, raw);
    }
    if (preset.kind == _PresetKind.filmCube) {
      final cubeText = utf8.decode(raw, allowMalformed: true);
      final title = preset.title;
      final fmt = forceDirectIsp1kb ? _FilmExportFormat.directIsp1kb : _filmExportFormat;
      if (mounted) {
        final msg = switch (fmt) {
          _FilmExportFormat.dltpV5 => '正在后台编码「$title」为 16.5 MiB DLTP v5 完整 3D LUT（含实时取景头）…',
          _FilmExportFormat.linearV1 => '正在后台编码「$title」为 64 MiB Linear v1 完整 3D LUT…',
          _FilmExportFormat.directIsp1kb => '正在后台以 CIEDE2000 拟合「$title」为 1KB Direct-ISP .YF4…',
        };
        setState(() => _status = msg);
      }
      return _compileCubeInIsolate(libPath, cubeText, title, fmt);
    }
    return _pendingBytes;
  }

  Future<void> _importSingleFile() async {
    final res = await FilePicker.platform.pickFiles(
      dialogTitle: _isCloud ? '导入云创文件（仅 .YF4 ≤2KB / .NP3 / .NCP）' : '导入胶片 LUT 文件（仅 .cube / 大尺寸 .YF4）',
      type: FileType.custom,
      allowedExtensions: _isCloud ? ['yf4', 'np3', 'ncp'] : ['cube', 'yf4'],
    );
    if (res == null || res.files.single.path == null) return;
    final path = res.files.single.path!;
    final name = path.split(Platform.pathSeparator).last;
    final stem = name.replaceAll(RegExp(r'\.(cube|yf4|np3|ncp)$', caseSensitive: false), '');
    final lower = name.toLowerCase();
    final bytes = await File(path).readAsBytes();

    if (_isCloud) {
      if (lower.endsWith('.cube')) {
        setState(() => _status = '当前为「云创 NP3」模式，不支持直接导入 .cube；请切换到「胶片 LUT」模式。');
        return;
      }
      if (lower.endsWith('.np3') || lower.endsWith('.ncp')) {
        final def = _PresetDef(
          id: 'single_cloud_${path.hashCode}',
          title: stem,
          subtitle: '本地 .NP3/.NCP',
          category: 'custom',
          source: '本地导入',
          license: 'User',
          kind: _PresetKind.cloudNp3Raw,
          filePath: path,
        );
        if (!_library.any((e) => e.id == def.id)) _library.add(def);
        setState(() => _category = 'custom');
        await _selectPreset(def);
        return;
      }
      if (bytes.length < 16 || String.fromCharCodes(bytes.sublist(0, 4)) != 'ZYF4') {
        setState(() => _status = '无效的 .YF4 文件头。');
        return;
      }
      if (bytes.length > 2048) {
        setState(() => _status = '$name 为大尺寸 LUT .YF4（${(bytes.length / 1048576).toStringAsFixed(1)} MiB），请切换到「胶片 LUT」模式导入。');
        return;
      }
      final def = _PresetDef(
        id: 'single_cloud_${path.hashCode}',
        title: stem,
        subtitle: '本地 1KB 云创',
        category: 'custom',
        source: '本地导入',
        license: 'User',
        kind: _PresetKind.cloudNp3Yf4,
        filePath: path,
      );
      if (!_library.any((e) => e.id == def.id)) _library.add(def);
      setState(() => _category = 'custom');
      await _selectPreset(def);
      return;
    }

    // Film LUT mode
    if (lower.endsWith('.np3') || lower.endsWith('.ncp')) {
      setState(() => _status = '当前为「胶片 LUT」模式，请切换到「云创 NP3」模式导入 .NP3/.NCP。');
      return;
    }
    if (lower.endsWith('.cube')) {
      final def = _PresetDef(
        id: 'single_lut_${path.hashCode}',
        title: stem,
        subtitle: '本地 .cube',
        category: 'custom',
        source: '本地导入',
        license: 'User',
        kind: _PresetKind.filmCube,
        filePath: path,
      );
      if (!_library.any((e) => e.id == def.id)) _library.add(def);
      setState(() => _category = 'custom');
      await _selectPreset(def);
      return;
    }
    if (bytes.length < 16 || String.fromCharCodes(bytes.sublist(0, 4)) != 'ZYF4') {
      setState(() => _status = '无效的 .YF4 文件头。');
      return;
    }
    if (bytes.length <= 2048) {
      setState(() => _status = '$name 为 1KB 云创 .YF4，请切换到「云创 NP3」模式导入。');
      return;
    }
    final def = _PresetDef(
      id: 'single_lut_${path.hashCode}',
      title: stem,
      subtitle: '全尺寸 .YF4',
      category: 'custom',
      source: '本地导入',
      license: 'User',
      kind: _PresetKind.filmYf4,
      filePath: path,
    );
    if (!_library.any((e) => e.id == def.id)) _library.add(def);
    setState(() => _category = 'custom');
    await _selectPreset(def);
  }

  Future<void> _saveCurrentLutAsCloudPreset() async {
    final src = _activePreset;
    if (_isCloud || src == null || src.kind != _PresetKind.filmCube || _busy) return;
    setState(() => _busy = true);
    try {
      final bytes = await _compileActivePresetForWrite(forceDirectIsp1kb: true);
      if (bytes == null || bytes.length != 1024) {
        if (mounted) setState(() => _status = '编译 1KB 云创版本失败。');
        return;
      }
      final newId = 'saved_cloud_${src.id}';
      _library.removeWhere((e) => e.id == newId);
      _library.insert(
        0,
        _PresetDef(
          id: newId,
          title: src.title,
          subtitle: 'DE2000 转换自胶片 LUT',
          category: 'custom',
          source: src.source,
          license: src.license,
          kind: _PresetKind.cloudNp3Yf4,
          memoryBytes: Uint8List.fromList(bytes),
        ),
      );
      if (mounted) {
        setState(() => _status = '已以 CIEDE2000 拟合将「${src.title}」另存到「云创 NP3 · 自定义」（1,024 B），切回云创模式即可写入 B01~B32。');
      }
      widget.state.log('DE2000 另存 LUT 为云创：${src.title} (1024 B)');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _writeToCard() async {
    final card = widget.state.activeCard;
    if (card == null || !_hasWritablePreset) {
      setState(() => _status = '请先选好 SD 卡并点选一个可用预设。');
      return;
    }
    final target = _isCloud ? card.np3SlotPath(_cloudSlot) : card.lutSlotPath(_lutSlot);
    setState(() {
      _busy = true;
      _progress = 0;
    });
    try {
      final bytes = await _compileActivePresetForWrite();
      if (bytes == null) {
        setState(() => _status = '编译失败，请确认 z30_core_api.dll 已正确加载。');
        return;
      }
      await card.writeAtomic(target, bytes);
      // Sync simulated camera name only after color file write succeeds.
      final prof = _activeProfile;
      final renamed = _applyAutoRenameIfEnabled(prof);
      // Sync simulated camera names & full WL-CAMS.CFG (halation/grain/watermark/frame) together.
      final namesBytes = CameraSimCodec.buildCamNamesTxt(_simProfiles);
      final cfgBytes = CameraSimCodec.packCamsCfg(
        _simProfiles,
        activeId: prof.id,
        lastCloudId: _cloudSlot - 1,
        lastFilmId: CameraSimConstants.filmStart + _lutSlot - 1,
      );
      await card.writeAtomic(card.camNamesPath, namesBytes);
      await card.writeAtomic(card.camsCfgPath, cfgBytes);
      final sz = bytes.length >= 1048576
          ? '${(bytes.length / 1048576).toStringAsFixed(1)} MiB'
          : '${bytes.length} B';
      setState(() {
        _recordWrittenPreset(prof.codeLabel);
        final renameNote = renamed ? '，已同步改名为「${prof.name}」' : '';
        _status = '已一键保存模拟相机 ${prof.codeLabel}（色彩 $sz + CAM_NAMES.TXT + WL-CAMS.CFG$renameNote）。';
      });
      widget.state.log('写卡成功：$target（$sz）+ CAM_NAMES.TXT (${prof.name}) + WL-CAMS.CFG');
      widget.state.refreshCards();
    } catch (e) {
      setState(() => _status = '写卡失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreStockCameraNow() async {
    final c = widget.state.client;
    if (c == null || !c.isConnected) {
      widget.state.showToast('请先连接 Z30（USB-C / 5GHz STA / 相机 Wi-Fi 均可）', isError: true);
      return;
    }
    setState(() => _busy = true);
    try {
      await c.setCameraParam(9, 0);
      await c.setCameraParam(1, 0);
      if (!mounted) return;
      setState(() => _status = '已恢复原相机直出（全部模拟相机、LUT、颗粒与水印均已关闭）');
      widget.state.showToast('已恢复原相机直出');
    } catch (e) {
      if (mounted) widget.state.showToast('恢复原相机失败（请确认相机已同步 v21 固件）：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (mounted) widget.state.clearToast();
      });
    }
  }

  Future<void> _activateProfileNow() async {
    final c = widget.state.client;
    if (c == null || !c.isConnected) {
      widget.state.showToast('请先连接 Z30（USB-C / 5GHz STA / 相机 Wi-Fi 均可）', isError: true);
      return;
    }
    final prof = _activeProfile;
    setState(() => _busy = true);
    try {
      final ok = await c.setCameraParam(9, prof.id + 1);
      if (!mounted) return;
      if (ok) {
        setState(() => _status = '相机屏幕已立即切换至 ${prof.codeLabel}「${prof.name}」');
        widget.state.showToast('已立即生效：${prof.codeLabel}「${prof.name}」');
      } else {
        widget.state.showToast('立即生效失败，请确认固件已更新至 v21 补丁', isError: true);
      }
    } catch (e) {
      if (mounted) widget.state.showToast('立即生效失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (mounted) widget.state.clearToast();
      });
    }
  }

  Future<void> _pushWifi() async {
    if (!_hasWritablePreset) {
      setState(() => _status = '请先选择一个可用预设。');
      widget.state.showToast('请先选择一个预设再推送', isError: true);
      return;
    }
    setState(() {
      _busy = true;
      _progress = 0;
    });
    widget.state.showToast('正在检测相机无线扩展状态…', progress: 0);
    try {
      final err = await widget.state.checkExtWriteReady();
      if (err != null) {
        widget.state.clearToast();
        setState(() => _status = err);
        if (mounted && isMobileIosLayout(context)) {
          final goFw = await showIosGlassDialog(
            context,
            title: '无法无线推送云创',
            message: err,
            confirmLabel: widget.state.isWifiConnected ? '去固件热更' : '去连接相机',
            cancelLabel: '稍后',
          );
          if (goFw == true) {
            widget.state.requestTabJump(widget.state.isWifiConnected ? 3 : 0);
          }
        }
        return;
      }

      final client = widget.state.client!;
      widget.state.showToast('正在准备写入数据…', progress: 0);
      final bytes = await _compileActivePresetForWrite();
      if (bytes == null) {
        widget.state.showToast('编译预设失败，请检查引擎状态', isError: true);
        setState(() => _status = '编译失败，无法推送。');
        return;
      }
      if (bytes.length > 5 * 1024 * 1024 && mounted) {
        final mb = (bytes.length / 1048576).toStringAsFixed(1);
        final proceed = isMobileIosLayout(context)
            ? await showIosGlassDialog(
                context,
                title: '大尺寸 LUT 无线推送提示',
                message: '当前完整 3D LUT 体积为 $mb MiB，Wi-Fi 推送耗时较长。建议切换「1KB Direct-ISP」秒推，或使用电脑读卡器写卡。仍要继续 Wi-Fi 推送吗？',
                confirmLabel: '继续推送',
                cancelLabel: '取消',
              )
            : await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  backgroundColor: HaloColors.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: HaloColors.hairlineStrong),
                  ),
                  title: Text('大尺寸 LUT 无线推送提示', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: HaloColors.ink)),
                  content: Text(
                    '当前生成的完整 3D LUT 体积为 $mb MiB。\n\n'
                    '通过 Z30 机内 Wi-Fi 传输大文件耗时较长且容易受信号干扰，建议优先使用「写入 SD 卡」（读卡器几秒完成），或切为「1KB Direct-ISP」秒推。\n\n'
                    '仍要通过 Wi-Fi 0x9F81 继续推送吗？',
                    style: TextStyle(fontSize: 12.5, height: 1.5, color: HaloColors.inkSecondary),
                  ),
                  actions: [
                    GlassButton(label: '改用读卡器', compact: true, onPressed: () => Navigator.of(ctx).pop(false)),
                    GlassButton(label: '继续 Wi-Fi 推送', primary: true, compact: true, onPressed: () => Navigator.of(ctx).pop(true)),
                  ],
                ),
              );
        if (proceed != true) {
          widget.state.clearToast();
          setState(() => _status = '已取消大文件 Wi-Fi 推送，建议切换「1KB Direct-ISP」秒推或使用读卡器。');
          return;
        }
      }
      final prof = _activeProfile;
      final slotLabel = prof.colorFileLabel;
      // 1/3: Push color profile (.YF4)
      await client.writeExtFile(
        _isCloud ? WlExtKind.np3DirectIsp : WlExtKind.photoLut,
        _selectedSlot,
        bytes,
        onProgress: (sent, total) {
          final p = total > 0 ? (sent / total) * 0.75 : 0.0;
          if (mounted) setState(() => _progress = p);
          widget.state.showToast('正在保存 ${prof.codeLabel} 色彩 (${(p * 100).round()}%)…', progress: p);
        },
      );
      _recordWrittenPreset(prof.codeLabel);
      _applyAutoRenameIfEnabled(prof);

      // 2/3: Push updated ASCII camera name list (Z30/CAM_NAMES.TXT, kind=3)
      widget.state.showToast('正在同步相机名称 CAM_NAMES.TXT…', progress: 0.82);
      final namesBytes = CameraSimCodec.buildCamNamesTxt(_simProfiles);
      await client.writeExtFile(WlExtKind.camNames, 0, namesBytes);

      // 3/3: Push full 364B simulated camera parameters (Z30/WL-CAMS.CFG, kind=7)
      widget.state.showToast('正在同步光晕/颗粒/水印/音效配置…', progress: 0.90);
      final cfgBytes = CameraSimCodec.packCamsCfg(
        _simProfiles,
        activeId: prof.id,
        lastCloudId: _cloudSlot - 1,
        lastFilmId: CameraSimConstants.filmStart + _lutSlot - 1,
      );
      bool cfgSaved = false;
      if (widget.state.supportsExtKind(WlExtKind.camsCfg)) {
        try {
          await client.writeExtFile(WlExtKind.camsCfg, 0, cfgBytes);
          cfgSaved = true;
        } catch (cfgErr) {
          widget.state.log('WL-CAMS.CFG (kind=7) 写入失败：$cfgErr');
        }
      } else {
        widget.state.log('当前机身 WL.PATCH 未声明 kind=7 (camsCfg)，已跳过全参数同步');
      }

      // 4/4: Trigger zero-reboot live reload (0x9F85) so camera activates immediately without dropping Wi-Fi
      final reloadMask = (_isCloud ? WlReloadMask.np3 : WlReloadMask.lut) |
          (cfgSaved ? WlReloadMask.cams : 0) |
          (prof.shutterEn == 1 ? WlReloadMask.sound : 0);
      bool reloaded = false;
      if (cfgSaved) {
        widget.state.showToast('正在通知相机免重启即时生效…', progress: 0.96);
        reloaded = await client.reloadHaloLab(reloadMask);
      }

      if (cfgSaved && reloaded) {
        setState(() => _status = '已一键保存并即时生效：${prof.codeLabel}「${prof.name}」（色彩 + 命名 + 水印/颗粒/光晕/音效全部已激活，无需重启）。');
        widget.state.log('一键保存并热重载成功：${prof.codeLabel} (${prof.name})');
        widget.state.showToast('已生效：${prof.codeLabel}「${prof.name}」（无需重启）');
        Future<void>.delayed(const Duration(seconds: 3), () {
          if (mounted) widget.state.clearToast();
        });
      } else if (cfgSaved) {
        setState(() => _status = '已一键保存 ${prof.codeLabel}「${prof.name}」全参数；请更新含 0x9F85 的 m4-v18 补丁以开启免重启生效。');
        widget.state.log('无线一键保存模拟相机成功（待热重载）：${prof.codeLabel} (${prof.name})');
        widget.state.showToast('已保存 ${prof.codeLabel}「${prof.name}」（更新补丁后可免重启）');
        Future<void>.delayed(const Duration(seconds: 3), () {
          if (mounted) widget.state.clearToast();
        });
      } else {
        setState(() => _status = '色彩 $slotLabel 与命名「${prof.name}」已推送；光晕/水印等 WL-CAMS.CFG 需先在「更多 → 固件更新」热更含 kind=7 的新版 WL.PATCH。');
        widget.state.showToast('色彩与命名已保存（光晕/水印同步需更新 WL.PATCH）');
        if (mounted && isMobileIosLayout(context)) {
          await showIosGlassDialog(
            context,
            title: '色彩与名称已推送成功',
            message: '已将「${prof.name}」的色彩配方 ($slotLabel) 与英文名称同步到相机。\n\n'
                '当前相机内的 WL.PATCH 尚未支持 kind=7 无线写入 WL-CAMS.CFG（光晕/柔焦/颗粒/相框/独立水印）。'
                '在「更多 → 固件更新」推送新版 WL.PATCH 后，即可实现全参数一键无线保存！',
            confirmLabel: '知道了',
          );
        }
      }
    } catch (e) {
      setState(() => _status = '推送失败：$e');
      widget.state.log('无线推送失败：$e');
      widget.state.showToast('推送失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadCamNames() async {
    final card = widget.state.activeCard;
    if (card == null) return;
    final f = File(card.camNamesPath);
    if (!f.existsSync()) {
      setState(() => _status = 'SD 卡上暂无 Z30/CAM_NAMES.TXT。');
      return;
    }
    _camNamesCtrl.text = await f.readAsString();
    setState(() => _status = '已读取 ${card.camNamesPath}');
  }

  Future<void> _saveCamNamesToCard() async {
    final card = widget.state.activeCard;
    if (card == null) return;
    final bytes = Uint8List.fromList(ascii.encode(_camNamesCtrl.text.replaceAll('\r\n', '\n')));
    await card.writeAtomic(card.camNamesPath, bytes);
    setState(() => _status = '已保存 CAM_NAMES.TXT 到 SD 卡。');
    widget.state.log('已保存 CAM_NAMES.TXT');
  }

  Future<void> _pushCamNamesWifi() async {
    final client = widget.state.client;
    if (client == null || !client.isConnected) {
      setState(() => _status = '请先连接相机 Wi-Fi。');
      return;
    }
    setState(() => _busy = true);
    try {
      final bytes = Uint8List.fromList(ascii.encode(_camNamesCtrl.text.replaceAll('\r\n', '\n')));
      await client.writeExtFile(WlExtKind.camNames, 0, bytes);
      setState(() => _status = '已通过 Wi-Fi (kind=3) 推送 CAM_NAMES.TXT（${bytes.length} B）。');
      widget.state.log('Wi-Fi 推送 CAM_NAMES.TXT 成功');
    } catch (e) {
      setState(() => _status = 'CAM_NAMES Wi-Fi 推送失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showCommunityNp3Dialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: HaloColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: HaloColors.hairlineStrong),
        ),
        title: Text('社区 .NP3 云创配方源', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: HaloColors.ink)),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '以下公开仓库未附统一 MIT / CC0 协议，HaloLab Z30 Studio 遵循开源合规原则未将其二进制打包进安装包。你可以自行下载后，在本页点击「导入云创」或「导入云创目录」加入本地库：',
                style: TextStyle(fontSize: 12.5, color: HaloColors.inkSecondary, height: 1.5),
              ),
              SizedBox(height: 12),
              _SourceInfoRow(name: 'Timor88/NikonNP3', desc: '尼康官方创作者云创灵感合集（29 套 .NP3）'),
              SizedBox(height: 8),
              _SourceInfoRow(name: 'shouryan01/Nikon-Recipes', desc: 'Nikon Creators / NikonPC / 第三方创作者合集（140+）'),
              SizedBox(height: 8),
              _SourceInfoRow(name: 'Cicakb1661/Nikon-Recipes', desc: 'Nikon Z 自定义优化校准大合集（186+）'),
              SizedBox(height: 8),
              _SourceInfoRow(name: 'yunmin311/nikon-np3-recipes', desc: 'GR IV 风格（正片 / 负片 / 漂白绕过，附 33³ .cube）'),
              SizedBox(height: 12),
              Text(
                '提示：本应用已内置纯 Rust MIT 版 .NP3/.NCP 解析器与 CIEDE2000 Direct-ISP 编译器，导入原始 .NP3 后可直接实时分屏预览并编译写入 B01~B32。',
                style: TextStyle(fontSize: 11.5, color: HaloColors.ok, height: 1.45),
              ),
            ],
          ),
        ),
        actions: [
          GlassButton(label: '知道了', primary: true, compact: true, onPressed: () => Navigator.of(ctx).pop()),
        ],
      ),
    );
  }

  void _onCompareModeChanged(PreviewCompareMode next) {
    setState(() {
      _compareMode = next;
      if (next != PreviewCompareMode.original) {
        _lastNonOrigMode = next;
      }
    });
  }

  KeyEventResult _handleCompareKey(FocusNode node, KeyEvent event) {
    // Never hijack Space / backslash while user is typing in a TextField.
    final primary = FocusManager.instance.primaryFocus;
    if (primary?.context?.widget is EditableText) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.space) {
      if (event is KeyDownEvent && !_holdingOrigKey && _compareMode != PreviewCompareMode.original) {
        setState(() => _holdingOrigKey = true);
        return KeyEventResult.handled;
      }
      if (event is KeyUpEvent && _holdingOrigKey) {
        setState(() => _holdingOrigKey = false);
        return KeyEventResult.handled;
      }
    } else if (event.logicalKey == LogicalKeyboardKey.backslash && event is KeyDownEvent) {
      if (_compareMode == PreviewCompareMode.original) {
        _onCompareModeChanged(_lastNonOrigMode);
      } else {
        _onCompareModeChanged(PreviewCompareMode.original);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  int _aiPreviewEpoch = 0;

  Future<void> _applyAiRecipePreview(AiColorRecipe recipe) async {
    final core = widget.state.nativeCore;
    final base = _baseRgba;
    if (core == null || base == null) return;
    final epoch = ++_aiPreviewEpoch;
    final out = core.applyColorRecipeRgba(recipe.toFloatList(), base, _baseW, _baseH);
    if (out == null || epoch != _aiPreviewEpoch) return;
    final img = await _rgbaToImage(out, _baseW, _baseH);
    if (!mounted || epoch != _aiPreviewEpoch) {
      img.dispose();
      return;
    }
    setState(() {
      _gradedImage?.dispose();
      _gradedImage = img;
      _pendingName = '${recipe.name} (${recipe.source})';
      _status = '正在实时预览 AI 仿色配方「${recipe.name}」· 按住画面或点「原图」快速对比。';
    });
  }

  Future<void> _loadAiRecipeIntoCurrentSlot(AiColorRecipe recipe) async {
    final core = widget.state.nativeCore;
    if (core == null) return;
    final useDltp = !Platform.isAndroid && !_isCloud;
    final safeName = AiColorRecipe.sanitizeCameraName(recipe.name, fallback: 'AI Look');
    final formatLabel = useDltp ? 'DLTP v5 16.5MB' : '1KB Direct-ISP';
    setState(() {
      _busy = true;
      _status = '正在将「$safeName」编译为 $formatLabel 并装入 ${_activeProfile.codeLabel}…';
    });
    try {
      Uint8List? yf4;
      if (useDltp) {
        final libPath = Z30NativeCore.libraryPath;
        if (libPath != null) {
          yf4 = await _compileCubeInIsolate(
            libPath,
            core.colorRecipeToCubeText(recipe.toFloatList(), safeName, size: 33) ?? '',
            safeName,
            _FilmExportFormat.dltpV5,
          );
        }
      } else {
        yf4 = core.colorRecipeToDirectIspYf4(recipe.toFloatList(), safeName);
      }
      if (yf4 == null) {
        if (mounted) setState(() => _status = '编译失败：请确认核心库已更新。');
        return;
      }
      final preset = _PresetDef(
        id: 'ai_${DateTime.now().microsecondsSinceEpoch}',
        title: safeName,
        subtitle: formatLabel,
        category: 'custom',
        source: recipe.source,
        license: 'Local/User',
        kind: useDltp ? _PresetKind.filmYf4 : _PresetKind.cloudNp3Yf4,
        memoryBytes: yf4,
      );
      ui.Image? img;
      if (_baseRgba != null) {
        final graded = core.applyYf4Rgba(yf4, _baseRgba!, _baseW, _baseH);
        if (graded != null) img = await _rgbaToImage(graded, _baseW, _baseH);
      }
      if (!mounted) {
        img?.dispose();
        return;
      }
      setState(() {
        _activeAiRecipeId = recipe.id;
        _library.insert(0, preset);
        _activePresetId = preset.id;
        _activePreset = preset;
        _activeRawBytes = yf4;
        _pendingBytes = yf4;
        _pendingName = '$safeName ($formatLabel)';
        if (img != null) {
          _gradedImage?.dispose();
          _gradedImage = img;
        }
        _status = '已将「$safeName」装入 ${_activeProfile.codeLabel}（$formatLabel），点击上方「一键保存到相机」即可写入！';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openAiColorSheet({AiColorRecipe? initialRecipe, int initialTab = 0}) async {
    await showAiColorSheet(
      context: context,
      nativeCore: widget.state.nativeCore,
      previewRgba: _baseRgba,
      previewW: _baseW,
      previewH: _baseH,
      previewEncodedBytes: _previewEncodedBytes,
      targetSlotLabel: _activeProfile.codeLabel,
      defaultDltpV5: !Platform.isAndroid && !_isCloud,
      initialRecipe: initialRecipe,
      initialTab: initialTab,
      onRecipesChanged: _reloadAiRecipes,
      onApplyRecipe: (r) {
        setState(() => _activeAiRecipeId = r.id);
        _applyAiRecipePreview(r);
      },
      onExportYf4ToActiveSlot: (recipe, yf4Bytes, formatLabel) async {
        final isDltp = formatLabel.contains('DLTP');
        final safeName = AiColorRecipe.sanitizeCameraName(recipe.name, fallback: 'AI Look');
        final preset = _PresetDef(
          id: 'ai_${DateTime.now().microsecondsSinceEpoch}',
          title: safeName,
          subtitle: formatLabel,
          category: 'custom',
          source: recipe.source,
          license: 'Local/User',
          kind: isDltp ? _PresetKind.filmYf4 : _PresetKind.cloudNp3Yf4,
          memoryBytes: yf4Bytes,
        );
        final core = widget.state.nativeCore;
        ui.Image? img;
        if (core != null && _baseRgba != null) {
          final graded = core.applyYf4Rgba(yf4Bytes, _baseRgba!, _baseW, _baseH);
          if (graded != null) img = await _rgbaToImage(graded, _baseW, _baseH);
        }
        if (!mounted) {
          img?.dispose();
          return;
        }
        setState(() {
          _activeAiRecipeId = recipe.id;
          _library.insert(0, preset);
          _activePresetId = preset.id;
          _activePreset = preset;
          _activeRawBytes = yf4Bytes;
          _pendingBytes = yf4Bytes;
          _pendingName = '$safeName ($formatLabel)';
          if (img != null) {
            _gradedImage?.dispose();
            _gradedImage = img;
          }
          _status = '已将「$safeName」编译为 $formatLabel 并装入当前槽位 ${_activeProfile.codeLabel}，点击「一键保存到相机」即可写入。';
        });
        _reloadAiRecipes();
      },
    );
    _reloadAiRecipes();
  }

  @override
  Widget build(BuildContext context) {
    final incomingRecipe = widget.state.consumePendingCullRecipe();
    if (incomingRecipe != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _reloadAiRecipes();
        _applyAiRecipePreview(incomingRecipe);
      });
    }
    final card = widget.state.activeCard;
    final slots = card == null ? const [] : (_isCloud ? card.listNp3Slots() : card.listLutSlots());
    final modeTotal = _modeLibrary.length;
    final presets = _filteredPresets;
    final prefix = _isCloud ? 'B' : 'LUT';
    final canSaveLutAsCloud = !_isCloud && _activePreset?.kind == _PresetKind.filmCube;

    if (isMobileIosLayout(context)) {
      return _buildMobileView(context, presets, prefix, canSaveLutAsCloud);
    }

    return Focus(
      autofocus: true,
      onKeyEvent: _handleCompareKey,
      child: ListView(
      padding: const EdgeInsets.fromLTRB(12, 20, 12, 28),
      children: [
        StaggerReveal(
          index: 0,
          child: HaloPageHeader(
            eyebrow: _isCloud
                ? 'CLOUD PICTURE CONTROL · $_cloudCount NP3 PRESETS · B01~B32'
                : 'FILM LUT LIBRARY · $_lutCount CUBE PRESETS · LUT01~LUT32',
            title: _isCloud ? '云创 NP3 工作台' : '胶片 LUT 工作台',
            subtitle: _status,
            trailing: Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _ModeSegmentedControl(
                  mode: _mode,
                  cloudCount: _cloudCount,
                  lutCount: _lutCount,
                  onChanged: _switchMode,
                ),
                const SizedBox(width: 2),
                GlassButton(
                  label: 'AI 仿色',
                  icon: Icons.auto_awesome_rounded,
                  primary: true,
                  compact: true,
                  onPressed: _busy ? null : _openAiColorSheet,
                ),
                const SizedBox(width: 2),
                GlassButton(
                  label: _isCloud ? '导入云创' : '导入 LUT',
                  icon: Icons.upload_file_rounded,
                  compact: true,
                  onPressed: _busy ? null : _importSingleFile,
                ),
                GlassButton(
                  label: _isCloud ? '导入云创目录' : '导入 LUT 目录',
                  icon: Icons.create_new_folder_outlined,
                  compact: true,
                  onPressed: _busy ? null : _importPresetFolder,
                ),
                if (_isCloud)
                  GlassButton(
                    label: '社区配方源',
                    icon: Icons.travel_explore_rounded,
                    compact: true,
                    onPressed: _showCommunityNp3Dialog,
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        StaggerReveal(
          index: 1,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final narrow = constraints.maxWidth < 760;
              final previewPanel = LiquidGlassPanel(
                radius: 12,
                padding: const EdgeInsets.all(12),
                interactive: false,
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _pendingName ?? (_isCloud ? '未选择云创预设' : '未选择胶片 LUT'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: HaloColors.ink),
                          ),
                        ),
                        if (canSaveLutAsCloud) ...[
                          const SizedBox(width: 6),
                          GlassButton(
                            label: '另存云创',
                            icon: Icons.drive_file_move_outlined,
                            compact: true,
                            onPressed: _saveCurrentLutAsCloudPreset,
                          ),
                        ],
                        const SizedBox(width: 6),
                        GlassButton(label: '换样张', icon: Icons.image_outlined, compact: true, onPressed: _pickPreviewImage),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: CameraSimPreviewCanvas(
                        origImage: _origImage,
                        gradedImage: _gradedImage,
                        profile: _activeProfile,
                        splitPos: _splitPos,
                        onSplitChanged: (v) => setState(() => _splitPos = v),
                        compareMode: _compareMode,
                        onCompareModeChanged: _onCompareModeChanged,
                        holdingOriginal: _holdingOrigKey,
                        showCompareControls: false,
                      ),
                    ),
                    const SizedBox(height: 8),
                    _buildSampleStrip(mobile: false),
                    const SizedBox(height: 8),
                    Center(
                      child: PreviewCompareBar(
                        mode: _compareMode,
                        holdingOriginal: _holdingOrigKey,
                        onModeSelected: _onCompareModeChanged,
                        onHoldOriginalChanged: (v) => setState(() => _holdingOrigKey = v),
                      ),
                    ),
                  ],
                ),
              );

              final libraryPanel = LiquidGlassPanel(
                radius: 12,
                padding: const EdgeInsets.all(12),
                interactive: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 34,
                            child: TextField(
                              controller: _searchCtrl,
                              onChanged: (v) => setState(() => _query = v.trim()),
                              style: TextStyle(fontSize: 12.5, color: HaloColors.ink),
                              decoration: InputDecoration(
                                hintText: _isCloud
                                    ? '搜索云创配方（如 Filmic、Teal…）'
                                    : '搜索胶片 LUT（如 Portra、Velvia…）',
                                prefixIcon: Icon(Icons.search_rounded, size: 16, color: HaloColors.inkMuted),
                                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        GlassBadge(
                          label: '${presets.length} / $modeTotal',
                          color: _isCloud ? HaloColors.tealBright : HaloColors.skyGlow,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final pair in _currentCategories)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: GlassCapsule(
                                label: pair.$2,
                                selected: _category == pair.$1,
                                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                onTap: () => setState(() => _category = pair.$1),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: presets.isEmpty
                          ? Center(
                              child: Text(
                                _isCloud ? '未匹配到云创预设，换个关键词或导入 .YF4 / .NP3' : '未匹配到胶片 LUT，换个关键词或导入 .cube',
                                style: TextStyle(fontSize: 12, color: HaloColors.inkMuted),
                              ),
                            )
                          : GridView.builder(
                              itemCount: presets.length,
                              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: narrow ? 3 : 4,
                                mainAxisSpacing: 8,
                                crossAxisSpacing: 8,
                                childAspectRatio: 1.08,
                              ),
                              itemBuilder: (_, i) {
                                final p = presets[i];
                                if (p.miniPreview == null && !p.thumbDone && !p.thumbInFlight) {
                                  WidgetsBinding.instance.addPostFrameCallback((_) => _enqueueMiniThumb(p));
                                }
                                final selected = p.id == _activePresetId;
                                final badgeText = switch (p.kind) {
                                  _PresetKind.cloudNp3Yf4 => 'YF4',
                                  _PresetKind.cloudNp3Raw => 'NP3',
                                  _PresetKind.filmCube => 'LUT',
                                  _PresetKind.filmYf4 => 'YF4',
                                };
                                final badgeColor = switch (p.kind) {
                                  _PresetKind.cloudNp3Yf4 => HaloColors.tealBright,
                                  _PresetKind.cloudNp3Raw => HaloColors.ok,
                                  _PresetKind.filmCube => HaloColors.inkSecondary,
                                  _PresetKind.filmYf4 => HaloColors.skyGlow,
                                };
                                return SpringPress(
                                  pressedScale: 0.96,
                                  onTap: () => _selectPreset(p),
                                  child: Container(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(8),
                                      color: HaloColors.surfaceSunken,
                                      border: Border.all(
                                        color: selected ? HaloColors.tealBright : HaloColors.hairline,
                                        width: selected ? 1.4 : 1.0,
                                      ),
                                    ),
                                    clipBehavior: Clip.antiAlias,
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.stretch,
                                      children: [
                                        Expanded(
                                          child: Stack(
                                            fit: StackFit.expand,
                                            children: [
                                              p.miniPreview != null
                                                  ? RawImage(image: p.miniPreview, fit: BoxFit.cover)
                                                  : Container(
                                                      color: HaloColors.wellDark,
                                                      alignment: Alignment.center,
                                                      child: p.isRawNp3
                                                          ? Icon(Icons.pending_outlined, size: 18, color: HaloColors.warn)
                                                          : null,
                                                    ),
                                              Positioned(
                                                top: 4,
                                                right: 4,
                                                child: Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                                  decoration: BoxDecoration(
                                                    color: _writtenSlotByPresetId.containsKey(p.id)
                                                        ? const Color(0xE610B981)
                                                        : const Color(0xBA0D0E10),
                                                    borderRadius: BorderRadius.circular(4),
                                                  ),
                                                  child: Text(
                                                    _writtenSlotByPresetId.containsKey(p.id)
                                                        ? '已写 ${_writtenSlotByPresetId[p.id]}'
                                                        : badgeText,
                                                    maxLines: 1,
                                                    style: TextStyle(
                                                      fontSize: 8.5,
                                                      fontWeight: _writtenSlotByPresetId.containsKey(p.id)
                                                          ? FontWeight.w700
                                                          : FontWeight.w500,
                                                      fontFamily: 'JetBrainsMono',
                                                      color: _writtenSlotByPresetId.containsKey(p.id)
                                                          ? Colors.white
                                                          : badgeColor,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        Padding(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                          child: Text(
                                            p.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                                              color: selected ? HaloColors.tealBright : HaloColors.ink,
                                            ),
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

              if (narrow) {
                return Column(
                  children: [
                    SizedBox(height: 255, child: previewPanel),
                    const SizedBox(height: 12),
                    SizedBox(height: 320, child: libraryPanel),
                  ],
                );
              }
              return SizedBox(
                height: 390,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: 5, child: previewPanel),
                    const SizedBox(width: 14),
                    Expanded(flex: 6, child: libraryPanel),
                  ],
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 14),
        StaggerReveal(
          index: 2,
          child: LiquidGlassPanel(
            radius: 12,
            highlight: _hasWritablePreset,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 9,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      _isCloud
                          ? '云创目标槽位：$prefix${_cloudSlot.toString().padLeft(2, '0')}.YF4'
                          : 'LUT 目标槽位：$prefix${_lutSlot.toString().padLeft(2, '0')}.YF4',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: HaloColors.ink),
                    ),
                    if (!Platform.isAndroid)
                      GlassButton(
                        label: '写入 $prefix${_selectedSlot.toString().padLeft(2, '0')} 到 SD 卡',
                        icon: Icons.sd_card_rounded,
                        primary: true,
                        loading: _busy,
                        onPressed: _busy || !_hasWritablePreset ? null : _writeToCard,
                      ),
                    GlassButton(
                      label: Platform.isAndroid ? 'Wi-Fi 秒推到 $prefix${_selectedSlot.toString().padLeft(2, '0')}' : 'Wi-Fi 推送',
                      icon: Icons.wifi_rounded,
                      primary: Platform.isAndroid,
                      loading: Platform.isAndroid && _busy,
                      onPressed: _busy || !_hasWritablePreset ? null : _pushWifi,
                    ),
                    if ((slots.length >= _selectedSlot && slots[_selectedSlot - 1].exists) ||
                        _writtenSlotByPresetId.values.contains(_slotCode(_selectedSlot)))
                      GlassButton(
                        label: '删除此槽',
                        icon: Icons.delete_outline_rounded,
                        compact: true,
                        onPressed: _busy ? null : () => _confirmDeleteSlot(_selectedSlot),
                      ),
                    if (!_isCloud && _activePreset?.kind == _PresetKind.filmCube) ...[
                      GlassCapsule(
                        label: 'DLTP v5 (16.5M·推荐)',
                        selected: _filmExportFormat == _FilmExportFormat.dltpV5,
                        onTap: () => setState(() => _filmExportFormat = _FilmExportFormat.dltpV5),
                      ),
                      GlassCapsule(
                        label: 'Linear v1 (64M)',
                        selected: _filmExportFormat == _FilmExportFormat.linearV1,
                        onTap: () => setState(() => _filmExportFormat = _FilmExportFormat.linearV1),
                      ),
                      GlassCapsule(
                        label: '1KB Direct-ISP',
                        selected: _filmExportFormat == _FilmExportFormat.directIsp1kb,
                        onTap: () => setState(() => _filmExportFormat = _FilmExportFormat.directIsp1kb),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                _buildAutoRenameToggle(mobile: false),
                if (_busy) ...[
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(value: _progress > 0 ? _progress : null, minHeight: 4),
                  ),
                ],
                const SizedBox(height: 10),
                LayoutBuilder(
                  builder: (_, box) => GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: 32,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: box.maxWidth < 620 ? 4 : 8,
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      childAspectRatio: box.maxWidth < 620 ? 1.65 : 1.75,
                    ),
                  itemBuilder: (_, idx) {
                    final slotNum = idx + 1;
                    final info = slots.length > idx ? slots[idx] : null;
                    final exists = info?.exists ?? false;
                    final active = _selectedSlot == slotNum;
                    final sizeText = !exists
                        ? '空'
                        : (info!.bytes >= 1048576
                            ? '${(info.bytes / 1048576).toStringAsFixed(0)}M'
                            : '${info.bytes}B');
                    Widget buildTile({bool highlightDrop = false}) => Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            color: highlightDrop
                                ? HaloColors.tealSoftBg.withValues(alpha: 0.9)
                                : (active ? HaloColors.tealSoftBg : HaloColors.surfaceSunken),
                            border: Border.all(
                              color: highlightDrop
                                  ? HaloColors.tealBright
                                  : (active ? HaloColors.teal.withValues(alpha: 0.65) : HaloColors.hairline),
                              width: (highlightDrop || active) ? 1.4 : 1.0,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(shape: BoxShape.circle, color: exists ? HaloColors.ok : HaloColors.inkMuted),
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    '$prefix${slotNum.toString().padLeft(2, '0')}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: active ? HaloColors.tealBright : HaloColors.ink,
                                    ),
                                  ),
                                ],
                              ),
                              Text(sizeText, style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 10, color: HaloColors.inkMuted)),
                            ],
                          ),
                        );
                    return DragTarget<int>(
                      onAcceptWithDetails: (d) => _swapSlots(d.data, slotNum),
                      builder: (_, cand, __) => LongPressDraggable<int>(
                        data: slotNum,
                        feedback: Material(
                          color: Colors.transparent,
                          child: SizedBox(width: 96, height: 52, child: buildTile(highlightDrop: true)),
                        ),
                        childWhenDragging: Opacity(opacity: 0.35, child: buildTile()),
                        child: SpringPress(
                          pressedScale: 0.95,
                          onTap: () => setState(() => _selectedSlot = slotNum),
                          child: buildTile(highlightDrop: cand.isNotEmpty),
                        ),
                      ),
                    );
                  },
                ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        StaggerReveal(
          index: 3,
          child: LiquidGlassPanel(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(child: Text('CAM_NAMES.TXT', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600))),
                    if (!Platform.isAndroid) ...[
                      GlassButton(label: '读取 SD 卡', compact: true, onPressed: _loadCamNames),
                      const SizedBox(width: 6),
                      GlassButton(label: '保存 SD 卡', primary: true, compact: true, onPressed: _saveCamNamesToCard),
                      const SizedBox(width: 6),
                    ],
                    GlassButton(label: 'Wi-Fi 推送', icon: Icons.wifi_rounded, primary: Platform.isAndroid, compact: true, onPressed: _busy ? null : _pushCamNamesWifi),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _camNamesCtrl,
                  maxLines: 4,
                  style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12),
                  decoration: const InputDecoration(hintText: 'ASCII 编码，最长 16 字符'),
                ),
              ],
            ),
          ),
        ),
      ],
      ),
    );
  }

  Widget _buildMobileView(
    BuildContext context,
    List<_PresetDef> presets,
    String prefix,
    bool canSaveLutAsCloud,
  ) {
    final t = IosGlassTokens.of(context);
    final prof = _activeProfile;
    final groupOffset = _isCloud ? 0 : CameraSimConstants.filmStart;

    Widget optionGroup(String label, List<String> labels, int selectedIdx, ValueChanged<int> onPick) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.inkSecondary)),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < labels.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: IosGlassChip(
                      label: labels[i],
                      selected: selectedIdx == i,
                      onTap: () => onPick(i),
                    ),
                  ),
              ],
            ),
          ),
        ],
      );
    }

    return ListView(
      padding: iosPageScrollPadding(context),
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      children: [
        // 1. Cloud Cameras (C01..C32) vs Film Cameras (F01..F32) — full-width row so labels never truncate
        IosGlassSegmentedControl<_ColorMode>(
          value: _mode,
          items: const [
            (value: _ColorMode.cloudNp3, label: '云创 C01~32', icon: Icons.cloud_outlined),
            (value: _ColorMode.filmLut, label: 'LUT F01~32', icon: Icons.camera_roll_outlined),
          ],
          onChanged: _switchMode,
        ),
        const SizedBox(height: 8),

        // 1.5 Quick 4-group selector (matches Z30 camera i-menu dual-row Plan A groups)
        SizedBox(
          height: 34,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: CameraSimConstants.groupCount,
            separatorBuilder: (_, __) => const SizedBox(width: 6),
            itemBuilder: (_, gIdx) {
              final labels = _isCloud ? CameraSimConstants.cloudGroupLabels : CameraSimConstants.filmGroupLabels;
              final activeGroup = ((_selectedSlot - 1) ~/ CameraSimConstants.groupSize).clamp(0, 3);
              final startSlot = gIdx * CameraSimConstants.groupSize + 1;
              return IosGlassChip(
                label: '${gIdx + 1}·${labels[gIdx]} ($startSlot~${startSlot + 7})',
                selected: activeGroup == gIdx,
                onTap: () => setState(() => _selectedSlot = startSlot),
              );
            },
          ),
        ),
        const SizedBox(height: 8),

        // 2. Horizontal 8-Camera Slot Strip for the active group (32 total per engine)
        SizedBox(
          height: 54,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: CameraSimConstants.groupSize,
            separatorBuilder: (_, __) => const SizedBox(width: 6),
            itemBuilder: (_, idx) {
              final activeGroup = ((_selectedSlot - 1) ~/ CameraSimConstants.groupSize).clamp(0, 3);
              final slotNum = activeGroup * CameraSimConstants.groupSize + idx + 1;
              final item = _simProfiles[groupOffset + slotNum - 1];
              final active = _selectedSlot == slotNum;
              Widget buildCard({bool dropTarget = false}) => AnimatedContainer(
                    duration: const Duration(milliseconds: 140),
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                    decoration: BoxDecoration(
                      color: dropTarget
                          ? t.accent.withValues(alpha: 0.34)
                          : (active ? t.accent.withValues(alpha: 0.22) : t.glassFillSunken),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: (active || dropTarget) ? t.accent : t.borderTop,
                        width: (active || dropTarget) ? 1.4 : 1,
                      ),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${item.codeLabel} ${item.zhTitle}',
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                            color: active ? t.accent : t.ink,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          item.sceneTag,
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 10,
                            color: active ? t.accent.withValues(alpha: 0.9) : t.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  );
              return DragTarget<int>(
                onAcceptWithDetails: (d) => _swapSlots(d.data, slotNum),
                builder: (_, cand, __) => LongPressDraggable<int>(
                  data: slotNum,
                  feedback: Material(
                    color: Colors.transparent,
                    child: SizedBox(height: 54, child: buildCard(dropTarget: true)),
                  ),
                  childWhenDragging: Opacity(opacity: 0.35, child: buildCard()),
                  child: GestureDetector(
                    onTap: () => setState(() => _selectedSlot = slotNum),
                    child: buildCard(dropTarget: cand.isNotEmpty),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 10),

        // 3. Hero WYSIWYG Simulated Camera Preview Card (Color + Halation + Grain + Frame + Watermark + Date)
        IosGlassSurface(
          radius: 24,
          padding: const EdgeInsets.all(12),
          highlight: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      onTap: _renameActiveProfile,
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              '${prof.codeLabel} · ${prof.name}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink),
                            ),
                          ),
                          const SizedBox(width: 5),
                          Icon(Icons.edit_rounded, size: 14, color: t.accent),
                        ],
                      ),
                    ),
                  ),
                  IosGlassIconButton(
                    icon: Icons.upload_file_rounded,
                    size: 32,
                    tooltip: _isCloud ? '导入云创 (.YF4 / .NP3)' : '导入胶片 (.cube)',
                    onTap: _busy ? null : _importSingleFile,
                  ),
                  const SizedBox(width: 6),
                  IosGlassIconButton(
                    icon: Icons.restart_alt_rounded,
                    size: 32,
                    tooltip: '恢复此相机出厂配置',
                    onTap: _resetActiveProfileToFactory,
                  ),
                  const SizedBox(width: 6),
                  IosGlassButton(
                    label: '换样张',
                    icon: Icons.image_outlined,
                    compact: true,
                    onPressed: _pickPreviewImage,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // Chinese scene recommendation card for the currently selected preset
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: t.accent.withValues(alpha: 0.09),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: t.accent.withValues(alpha: 0.22)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: t.accent.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        prof.sceneTag,
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: t.accent),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        prof.sceneDesc,
                        style: TextStyle(fontSize: 11.5, color: t.inkSecondary, height: 1.35),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              AspectRatio(
                aspectRatio: 3 / 2,
                child: CameraSimPreviewCanvas(
                  origImage: _origImage,
                  gradedImage: _gradedImage,
                  profile: prof,
                  splitPos: _splitPos,
                  onSplitChanged: (v) => setState(() => _splitPos = v),
                  compareMode: _compareMode,
                  onCompareModeChanged: _onCompareModeChanged,
                  holdingOriginal: _holdingOrigKey,
                  showCompareControls: false,
                ),
              ),
              const SizedBox(height: 8),
              _buildSampleStrip(mobile: true),
              const SizedBox(height: 8),
              Center(
                child: PreviewCompareBar(
                  mode: _compareMode,
                  holdingOriginal: _holdingOrigKey,
                  onModeSelected: _onCompareModeChanged,
                  onHoldOriginalChanged: (v) => setState(() => _holdingOrigKey = v),
                ),
              ),
              const SizedBox(height: 10),
              // Live active effect summary chips
              Wrap(
                spacing: 6,
                runSpacing: 5,
                children: [
                  IosStatusPill(
                    label: '色彩 ${_pendingName?.split(' (').first ?? prof.colorFileLabel}',
                    color: t.accent,
                    dot: false,
                  ),
                  if (prof.halation > 0)
                    IosStatusPill(label: '光晕·${CameraSimConstants.halationLabels[prof.halation]}', color: t.warn, dot: false),
                  if (prof.softStyle > 0)
                    IosStatusPill(label: '${CameraSimConstants.softStyleLabels[prof.softStyle]}柔焦', color: t.inkSecondary, dot: false),
                  if (prof.grainStyle > 0)
                    IosStatusPill(label: '${CameraSimConstants.grainStyleLabels[prof.grainStyle]}颗粒', color: t.inkSecondary, dot: false),
                  if (prof.wmStyle > 0)
                    IosStatusPill(label: '水印·${CameraSimConstants.wmLabels[prof.wmStyle]}', color: t.ok, dot: false),
                  if (prof.frameMode > 0)
                    IosStatusPill(label: CameraSimConstants.frameLabels[prof.frameMode], color: t.ok, dot: false),
                ],
              ),
              const SizedBox(height: 10),
              _buildAutoRenameToggle(mobile: true),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: IosGlassButton(
                      label: '保存到相机 (${prof.codeLabel})',
                      icon: Icons.save_rounded,
                      loading: _busy,
                      expanded: true,
                      onPressed: _busy || !_hasWritablePreset ? null : _pushWifi,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: IosGlassButton(
                      label: '立即生效',
                      icon: Icons.bolt_rounded,
                      primary: true,
                      loading: _busy,
                      expanded: true,
                      onPressed: _busy ? null : _activateProfileNow,
                    ),
                  ),
                  const SizedBox(width: 6),
                  IosGlassIconButton(
                    icon: Icons.drive_file_rename_outline_rounded,
                    size: 38,
                    tooltip: '改名',
                    onTap: _renameActiveProfile,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: IosGlassButton(
                      label: '恢复原相机直出',
                      icon: Icons.layers_clear_rounded,
                      compact: true,
                      expanded: true,
                      onPressed: _busy ? null : _restoreStockCameraNow,
                    ),
                  ),
                  if (_writtenSlotByPresetId.values.contains(_slotCode(_selectedSlot)) ||
                      widget.state.activeCard != null) ...[
                    const SizedBox(width: 8),
                    IosGlassButton(
                      label: '删除此槽',
                      icon: Icons.delete_outline_rounded,
                      compact: true,
                      danger: true,
                      onPressed: _busy ? null : () => _confirmDeleteSlot(_selectedSlot),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // 4. 4-Tab Simulated Camera Studio Controls (including AI Color Match)
        IosGlassSegmentedControl<int>(
          value: _mobileEditorTab,
          items: const [
            (value: 0, label: '色彩', icon: Icons.palette_outlined),
            (value: 1, label: '光晕', icon: Icons.flare_rounded),
            (value: 2, label: '水印', icon: Icons.branding_watermark_outlined),
            (value: 3, label: 'AI仿色', icon: Icons.auto_awesome_rounded),
          ],
          onChanged: (v) => setState(() => _mobileEditorTab = v),
        ),
        const SizedBox(height: 12),

        if (_mobileEditorTab == 3)
          IosGlassSurface(
            radius: 24,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'AI 逆向仿色（${_aiRecipes.length}）',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink),
                      ),
                    ),
                    IosGlassButton(
                      label: '打开工作台',
                      icon: Icons.auto_awesome_rounded,
                      primary: true,
                      compact: true,
                      onPressed: _busy ? null : _openAiColorSheet,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (_aiRecipes.isEmpty)
                  Text(
                    '还没有已生成的配方。点「打开工作台」选参考图即可秒出纯英文相机兼容配方，生成后会直接出现在这里预览和一键装槽。',
                    style: TextStyle(fontSize: 12, color: t.inkSecondary, height: 1.45),
                  )
                else ...[
                  Text(
                    '点击配方即可在上方大图实时预览；点右侧按钮直接装入 ${_activeProfile.codeLabel}。',
                    style: TextStyle(fontSize: 11.5, color: t.inkSecondary),
                  ),
                  const SizedBox(height: 10),
                  for (var i = 0; i < _aiRecipes.length; i++) ...[
                    Builder(
                      builder: (_) {
                        final item = _aiRecipes[i];
                        final selected = _activeAiRecipeId == item.id;
                        final camName = AiColorRecipe.sanitizeCameraName(item.name, fallback: 'AI Look ${i + 1}');
                        final hasLegacyCn = camName != item.name;
                        return InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () {
                            setState(() => _activeAiRecipeId = item.id);
                            _applyAiRecipePreview(item);
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                            decoration: BoxDecoration(
                              color: selected ? t.accent.withValues(alpha: 0.14) : Colors.white.withValues(alpha: 0.04),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: selected ? t.accent : Colors.white.withValues(alpha: 0.10),
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        hasLegacyCn ? '$camName (${item.name})' : camName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                          color: selected ? t.accent : t.ink,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${item.source}${item.analysis.isEmpty ? "" : " · ${item.analysis}"}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(fontSize: 11, color: t.inkSecondary),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 6),
                                IosGlassButton(
                                  label: '装入${_activeProfile.codeLabel}',
                                  compact: true,
                                  primary: selected,
                                  onPressed: _busy ? null : () => _loadAiRecipeIntoCurrentSlot(item),
                                ),
                                IconButton(
                                  tooltip: '微调',
                                  visualDensity: VisualDensity.compact,
                                  icon: Icon(Icons.tune_rounded, size: 17, color: t.inkSecondary),
                                  onPressed: _busy
                                      ? null
                                      : () => _openAiColorSheet(initialRecipe: item, initialTab: 1),
                                ),
                                IconButton(
                                  tooltip: '删除',
                                  visualDensity: VisualDensity.compact,
                                  icon: Icon(Icons.delete_outline_rounded, size: 17, color: t.inkSecondary),
                                  onPressed: _busy
                                      ? null
                                      : () {
                                          final next = List<AiColorRecipe>.of(_aiRecipes)..removeAt(i);
                                          AiColorService.saveMyRecipes(next);
                                          setState(() {
                                            _aiRecipes = next;
                                            if (_activeAiRecipeId == item.id) _activeAiRecipeId = null;
                                          });
                                        },
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                    if (i < _aiRecipes.length - 1) const SizedBox(height: 8),
                  ],
                ],
              ],
            ),
          )
        else if (_mobileEditorTab == 0)
          IosGlassSurface(
            radius: 24,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text('色彩强度', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.inkSecondary)),
                    const Spacer(),
                    Text(
                      '${(10 - prof.lutStrength.clamp(0, 9)) * 10}%',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: t.accent),
                    ),
                  ],
                ),
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 4,
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
                  ),
                  child: Slider(
                    value: (10 - prof.lutStrength.clamp(0, 9)).toDouble(),
                    min: 1,
                    max: 10,
                    divisions: 9,
                    activeColor: t.accent,
                    onChanged: (v) {
                      final idx = (10 - v.round()).clamp(0, 9);
                      _mutateProfile(() => prof.lutStrength = idx);
                    },
                  ),
                ),
                if (!_isCloud && _activePreset?.kind == _PresetKind.filmCube) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      IosGlassChip(
                        label: '1KB 无线秒推',
                        selected: _filmExportFormat == _FilmExportFormat.directIsp1kb,
                        onTap: () => setState(() => _filmExportFormat = _FilmExportFormat.directIsp1kb),
                      ),
                      const SizedBox(width: 6),
                      IosGlassChip(
                        label: 'DLTP v5 (16.5M)',
                        selected: _filmExportFormat == _FilmExportFormat.dltpV5,
                        onTap: () => setState(() => _filmExportFormat = _FilmExportFormat.dltpV5),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _searchCtrl,
                        onChanged: (v) => setState(() => _query = v.trim()),
                        style: TextStyle(fontSize: 13, color: t.ink),
                        decoration: InputDecoration(
                          hintText: _isCloud ? '搜云创名或中文场景（如 人像/电影/日系）…' : '搜 LUT 名或中文场景（如 柯达/富士/夜景）…',
                          prefixIcon: const Icon(Icons.search_rounded, size: 17),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IosStatusPill(label: '${presets.length}', color: t.accent, dot: false),
                  ],
                ),
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final pair in _currentCategories)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: IosGlassChip(
                            label: pair.$2,
                            selected: _category == pair.$1,
                            onTap: () => setState(() => _category = pair.$1),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                if (_activePreset != null && _activePreset!.isCloud == _isCloud) ...[
                  Builder(
                    builder: (_) {
                      final ap = _activePreset!;
                      final g = PresetGuide.describe(
                        id: ap.id,
                        title: ap.title,
                        subtitle: ap.subtitle,
                        category: ap.category,
                        isCloud: ap.isCloud,
                      );
                      return GestureDetector(
                        onTap: () => _showPresetDetailSheet(ap),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                          decoration: BoxDecoration(
                            color: t.accent.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: t.accent.withValues(alpha: 0.28)),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            ap.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: t.ink),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                          decoration: BoxDecoration(
                                            color: t.accent.withValues(alpha: 0.22),
                                            borderRadius: BorderRadius.circular(6),
                                          ),
                                          child: Text(
                                            g.shortTag,
                                            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: t.accent),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      g.summary,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 11, color: t.inkSecondary, height: 1.35),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 6),
                              Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.info_outline_rounded, size: 16, color: t.accent),
                                  const SizedBox(height: 2),
                                  Text('详介', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: t.accent)),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 10),
                ],
                if (presets.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Center(
                      child: Text('没有匹配的色彩配方', style: TextStyle(fontSize: 12.5, color: t.inkMuted)),
                    ),
                  )
                else
                  GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: presets.length,
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisSpacing: 9,
                      crossAxisSpacing: 9,
                      childAspectRatio: 0.84,
                    ),
                    itemBuilder: (_, i) {
                      final p = presets[i];
                      if (p.miniPreview == null && !p.thumbDone && !p.thumbInFlight) {
                        WidgetsBinding.instance.addPostFrameCallback((_) => _enqueueMiniThumb(p));
                      }
                      final selected = p.id == _activePresetId;
                      final guide = PresetGuide.describe(
                        id: p.id,
                        title: p.title,
                        subtitle: p.subtitle,
                        category: p.category,
                        isCloud: p.isCloud,
                      );
                      return IosSpringTap(
                        pressedScale: 0.94,
                        onTap: () => _selectPreset(p),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            color: t.glassFillSunken,
                            border: Border.all(
                              color: selected ? t.accent : t.borderBottom,
                              width: selected ? 1.8 : 1.0,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    p.miniPreview != null
                                        ? RawImage(image: p.miniPreview, fit: BoxFit.cover)
                                        : Container(
                                            color: const Color(0xFF0A0E16),
                                            alignment: Alignment.center,
                                            child: Icon(Icons.palette_outlined, size: 18, color: t.inkMuted),
                                          ),
                                    if (_writtenSlotByPresetId.containsKey(p.id))
                                      Positioned(
                                        top: 4,
                                        right: 4,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                          decoration: BoxDecoration(
                                            color: const Color(0xE610B981),
                                            borderRadius: BorderRadius.circular(5),
                                          ),
                                          child: Text(
                                            '已写 ${_writtenSlotByPresetId[p.id]}',
                                            maxLines: 1,
                                            style: const TextStyle(
                                              fontSize: 8.5,
                                              fontWeight: FontWeight.w700,
                                              color: Colors.white,
                                            ),
                                          ),
                                        ),
                                      ),
                                    Positioned(
                                      top: 4,
                                      left: 4,
                                      child: GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: () => _showPresetDetailSheet(p),
                                        child: Container(
                                          width: 20,
                                          height: 20,
                                          decoration: BoxDecoration(
                                            color: Colors.black.withValues(alpha: 0.56),
                                            shape: BoxShape.circle,
                                          ),
                                          alignment: Alignment.center,
                                          child: const Icon(Icons.info_outline_rounded, size: 12.5, color: Colors.white),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(5, 4, 5, 4),
                                child: Column(
                                  children: [
                                    Text(
                                      p.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 10.8,
                                        fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                                        color: selected ? t.accent : t.ink,
                                      ),
                                    ),
                                    const SizedBox(height: 1),
                                    Text(
                                      guide.shortTag,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 9.5,
                                        color: selected ? t.accent.withValues(alpha: 0.9) : t.inkMuted,
                                      ),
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
              ],
            ),
          )
        else if (_mobileEditorTab == 1)
          IosGlassSurface(
            radius: 24,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                optionGroup(
                  '胶片光晕（Halation）',
                  CameraSimConstants.halationLabels,
                  prof.halation,
                  (v) => _mutateProfile(() => prof.halation = v),
                ),
                const SizedBox(height: 14),
                optionGroup(
                  '柔焦风格（Soft Focus）',
                  CameraSimConstants.softStyleLabels,
                  prof.softStyle,
                  (v) => _mutateProfile(() => prof.softStyle = v),
                ),
                if (prof.softStyle > 0) ...[
                  const SizedBox(height: 10),
                  optionGroup(
                    '柔焦强度',
                    CameraSimConstants.softLevelLabels,
                    prof.softLevel,
                    (v) => _mutateProfile(() => prof.softLevel = v),
                  ),
                ],
                const SizedBox(height: 14),
                optionGroup(
                  '胶片颗粒（Film Grain）',
                  CameraSimConstants.grainStyleLabels,
                  prof.grainStyle,
                  (v) => _mutateProfile(() => prof.grainStyle = v),
                ),
                if (prof.grainStyle > 0) ...[
                  const SizedBox(height: 10),
                  optionGroup(
                    '颗粒强度',
                    const ['1 极细', '2 细腻', '3 标准', '4 质感', '5 粗犷', '6 浓郁'],
                    (CameraSimConstants.grainLevelForCode(prof.grainStrengthCode) - 1).clamp(0, 5),
                    (idx) => _mutateProfile(() => prof.grainStrengthCode = CameraSimConstants.grainCodeForLevel(idx + 1)),
                  ),
                ],
                const SizedBox(height: 14),
                optionGroup(
                  '美颜磨皮（Skin Soften）',
                  CameraSimConstants.skinLabels,
                  prof.skinLevel,
                  (v) => _mutateProfile(() => prof.skinLevel = v),
                ),
                const SizedBox(height: 14),
                optionGroup(
                  '光学暗角（Vignette）',
                  CameraSimConstants.vignetteLabels,
                  prof.vignette,
                  (v) => _mutateProfile(() => prof.vignette = v),
                ),
                const SizedBox(height: 14),
                optionGroup(
                  '胶片漏光（Light Leak）',
                  CameraSimConstants.leakLabels,
                  prof.leakMode,
                  (v) => _mutateProfile(() => prof.leakMode = v),
                ),
              ],
            ),
          )
        else
          IosGlassSurface(
            radius: 24,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                optionGroup(
                  '左下角品牌水印（独立开关）',
                  CameraSimConstants.wmLabels,
                  prof.wmStyle,
                  (v) => _mutateProfile(() => prof.setWatermarkSplit(badge: v)),
                ),
                const SizedBox(height: 10),
                Text('右下角信息（与左侧品牌独立开关）', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.inkSecondary)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    IosGlassChip(
                      label: prof.effectiveExifOn ? 'EXIF 参数：开' : 'EXIF 参数：关',
                      icon: Icons.camera_alt_outlined,
                      selected: prof.effectiveExifOn,
                      onTap: () => _mutateProfile(() => prof.setWatermarkSplit(exifOn: !prof.effectiveExifOn)),
                    ),
                    IosGlassChip(
                      label: prof.effectiveDateOn ? '日期时间：开' : '日期时间：关',
                      icon: Icons.schedule_rounded,
                      selected: prof.effectiveDateOn,
                      onTap: () => _mutateProfile(() => prof.setWatermarkSplit(dateOn: !prof.effectiveDateOn)),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                optionGroup(
                  '艺术相框（Frame）',
                  CameraSimConstants.frameLabels,
                  prof.frameMode,
                  (v) => _mutateProfile(() => prof.frameMode = v),
                ),
                const SizedBox(height: 14),
                optionGroup(
                  '照片画幅（Aspect）',
                  CameraSimConstants.aspectLabels,
                  prof.aspectIdx,
                  (v) => _mutateProfile(() => prof.aspectIdx = v),
                ),
                const SizedBox(height: 14),
                optionGroup(
                  '联动快门音效',
                  const ['关闭', '主槽 SHUTTER', '槽位 1', '槽位 2', '槽位 3', '槽位 4'],
                  prof.shutterEn == 0 ? 0 : (prof.shutterIdx + 1),
                  (v) => _mutateProfile(() {
                    if (v == 0) {
                      prof.shutterEn = 0;
                    } else {
                      prof.shutterEn = 1;
                      prof.shutterIdx = v - 1;
                    }
                  }),
                ),
                const SizedBox(height: 12),
                optionGroup(
                  '联动半按对焦音（HALF.WAV）',
                  CameraSimConstants.halfSoundLabels,
                  prof.halfSoundMode,
                  (v) => _mutateProfile(() => prof.halfSoundMode = v),
                ),
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    color: t.glassFillSunken,
                    border: Border.all(color: t.borderBottom),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '机内显示名：${prof.name}',
                              style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, fontWeight: FontWeight.w700, color: t.ink),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '仅支持英文 / 数字 / 符号（ASCII ≤ 16 字符）',
                              style: TextStyle(fontSize: 11, color: t.inkSecondary),
                            ),
                          ],
                        ),
                      ),
                      IosGlassButton(
                        label: '重命名',
                        compact: true,
                        onPressed: _renameActiveProfile,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildAutoRenameToggle({required bool mobile}) {
    final preset = _activePreset;
    final suggested = _suggestedActivePresetName;
    final prof = _activeProfile;
    final String previewText;
    final Color previewColor;
    if (preset == null) {
      previewText = '未选滤镜';
      previewColor = mobile ? IosGlassTokens.of(context).inkMuted : HaloColors.inkMuted;
    } else if (suggested == null) {
      previewText = '非ASCII名，保留原名「${prof.name}」';
      previewColor = mobile ? IosGlassTokens.of(context).warn : HaloColors.warn;
    } else if (suggested == prof.name) {
      previewText = '与当前同名：$suggested';
      previewColor = mobile ? IosGlassTokens.of(context).inkMuted : HaloColors.inkMuted;
    } else {
      previewText = '→ $suggested';
      previewColor = mobile ? IosGlassTokens.of(context).accent : HaloColors.tealBright;
    }

    if (mobile) {
      final t = IosGlassTokens.of(context);
      return GestureDetector(
        onTap: () => _setAutoRenameOnWrite(!_autoRenameOnWrite),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: _autoRenameOnWrite ? t.accent.withValues(alpha: 0.1) : t.glassFillSunken,
            border: Border.all(
              color: _autoRenameOnWrite ? t.accent.withValues(alpha: 0.35) : t.borderBottom,
            ),
          ),
          child: Row(
            children: [
              Icon(
                _autoRenameOnWrite ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                size: 18,
                color: _autoRenameOnWrite ? t.accent : t.inkMuted,
              ),
              const SizedBox(width: 7),
              Text(
                '替换时同步为滤镜名',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _autoRenameOnWrite ? previewText : '已关闭（保留原名）',
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: 'JetBrainsMono',
                    fontSize: 11,
                    color: _autoRenameOnWrite ? previewColor : t.inkMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        GlassCapsule(
          label: '写入/推送时同步为滤镜名',
          icon: _autoRenameOnWrite ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
          selected: _autoRenameOnWrite,
          onTap: () => _setAutoRenameOnWrite(!_autoRenameOnWrite),
        ),
        Text(
          _autoRenameOnWrite ? previewText : '已关闭（保留「${prof.name}」）',
          style: TextStyle(
            fontFamily: 'JetBrainsMono',
            fontSize: 11.5,
            color: _autoRenameOnWrite ? previewColor : HaloColors.inkMuted,
          ),
        ),
      ],
    );
  }
}

class _ModeSegmentedControl extends StatelessWidget {
  const _ModeSegmentedControl({
    required this.mode,
    required this.cloudCount,
    required this.lutCount,
    required this.onChanged,
  });

  final _ColorMode mode;
  final int cloudCount;
  final int lutCount;
  final ValueChanged<_ColorMode> onChanged;

  @override
  Widget build(BuildContext context) {
    Widget seg(_ColorMode m, String label, int count, IconData icon) {
      final selected = mode == m;
      return SpringPress(
        pressedScale: 0.96,
        onTap: () => onChanged(m),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6),
            color: selected ? HaloColors.tealSoftBg : Colors.transparent,
            border: Border.all(
              color: selected ? HaloColors.teal.withValues(alpha: 0.55) : Colors.transparent,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: selected ? HaloColors.tealBright : HaloColors.inkMuted),
              const SizedBox(width: 5),
              Text(
                '$label ($count)',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? HaloColors.tealBright : HaloColors.inkSecondary,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: HaloColors.surfaceSunken,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: HaloColors.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          seg(_ColorMode.cloudNp3, '云创 NP3', cloudCount, Icons.cloud_outlined),
          seg(_ColorMode.filmLut, '胶片 LUT', lutCount, Icons.filter_vintage_outlined),
        ],
      ),
    );
  }
}

class _SourceInfoRow extends StatelessWidget {
  const _SourceInfoRow({required this.name, required this.desc});
  final String name;
  final String desc;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: HaloColors.surfaceSunken,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: HaloColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(name, style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, fontWeight: FontWeight.w600, color: HaloColors.tealBright)),
          const SizedBox(height: 2),
          Text(desc, style: TextStyle(fontSize: 11.5, color: HaloColors.inkSecondary)),
        ],
      ),
    );
  }
}
