import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:z30_ptpip/z30_ptpip.dart';

import '../core/android_platform.dart';
import '../core/pose_ai_service.dart';
import '../core/pose_codec.dart';
import '../core/studio_state.dart';
import '../core/theme.dart';
import '../widgets/ai_hub_dialog.dart';
import '../widgets/ios_liquid_glass.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/pose_director_sheet.dart';
import '../widgets/pose_painter.dart';
import '../widgets/pose_sketch_editor.dart';

class _MasterPose {
  _MasterPose({
    required this.id,
    required this.name,
    required this.pack,
    required this.category,
    required this.segs,
    this.tip = '',
    this.isCustom = false,
  });

  final String id;
  final String name;
  final String pack;
  final String category;
  final List<PoseSegment> segs;
  final String tip;
  final bool isCustom;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'pack': pack,
        'category': category,
        'tip': tip,
        'isCustom': isCustom,
        'segs': [
          for (final s in segs) [s.x0, s.y0, s.x1, s.y1],
        ],
      };

  static _MasterPose fromJson(Map<String, dynamic> m) => _MasterPose(
        id: m['id'] as String,
        name: m['name'] as String,
        pack: (m['pack'] as String?) ?? 'custom',
        category: (m['category'] as String?) ?? '自定义',
        tip: (m['tip'] as String?) ?? '',
        isCustom: (m['isCustom'] as bool?) ?? false,
        segs: [
          for (final s in (m['segs'] as List))
            PoseSegment((s[0] as num).toInt(), (s[1] as num).toInt(), (s[2] as num).toInt(), (s[3] as num).toInt()),
        ],
      );
}

class _PosePack {
  _PosePack({
    required this.id,
    required this.title,
    required this.desc,
    required this.categories,
    required this.slotIds,
  });

  final String id;
  final String title;
  final String desc;
  final List<String> categories;
  final List<String> slotIds;

  static _PosePack fromJson(Map<String, dynamic> m) => _PosePack(
        id: m['id'] as String,
        title: m['title'] as String,
        desc: (m['desc'] as String?) ?? '',
        categories: [for (final c in (m['categories'] as List? ?? const [])) c.toString()],
        slotIds: [for (final s in (m['slot_ids'] as List? ?? const [])) s.toString()],
      );
}

class PoseStudioPage extends StatefulWidget {
  const PoseStudioPage({super.key, required this.state});
  final StudioState state;

  @override
  State<PoseStudioPage> createState() => _PoseStudioPageState();
}

class _PoseStudioPageState extends State<PoseStudioPage> {
  final List<_PosePack> _packs = [];
  final List<_MasterPose> _master = [];
  Set<int> _fontRunes = {};

  // Active 6x5 camera assembly (30 slots)
  final List<String> _catNames = ['怼脸甜妹', '氛围侧颜', '显腿站姿', '探店坐姿', '街拍动态', '海边旅拍'];
  final List<String> _slotNames = List<String>.from(PoseTableData.defaultPoseNames);
  final List<List<PoseSegment>> _slotSegs = List.generate(30, (_) => const <PoseSegment>[]);
  final List<String> _slotTips = List<String>.filled(30, '');

  // Live pose rendering style (synced bidirectionally with firmware param_id = 21 / 0x9F8D)
  static const List<Color> _poseStyleColors = [
    Color(0xFFF2FEFC), // 0: White
    Color(0xFFFFD166), // 1: Warm Gold
    Color(0xFF28E8D8), // 2: Cyan
    Color(0xFFFF5252), // 3: Night Red
  ];
  static const List<String> _poseStyleColorLabels = ['白', '暖金', '青', '红'];

  bool _poseMirror = false;
  int _poseColorIdx = 0;
  int _poseScalePct = 100; // 70..130 in 5% steps (13 levels)

  Color get _activePoseColor => _poseStyleColors[_poseColorIdx.clamp(0, 3)];
  double get _activePoseScale => _poseScalePct / 100.0;

  String _activePackFilter = 'all';
  String _query = '';
  String? _selectedMasterId;
  int _selectedSlot = 0; // 0..29
  int _mobileSubTab = 0; // desktop narrow fallback tab index
  bool _previewingMaster = false;
  bool _dirty = false;
  bool _vertical = false;
  PoseGuideOverlay _guideOverlay = PoseGuideOverlay.thirds;
  int _threshold = 204;
  bool _busy = false;
  bool _aiExtracting = false;
  String _status = '正在加载姿势框母库与 30 槽装配台…';

  void _syncOverlayState() {
    widget.state.updatePoseOverlayData(
      slots: List<List<PoseSegment>>.from(_slotSegs),
      names: List<String>.from(_slotNames),
      selectedIndex: _selectedSlot,
    );
  }

  final _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadLibrary();
    if (_master.isEmpty) {
      _loadBundledAssetsFallback();
    }
    _syncPoseStyleFromCamera();
  }

  Future<void> _syncPoseStyleFromCamera() async {
    final c = widget.state.client;
    if (c == null || !c.isConnected) return;
    try {
      final st = await c.getModeLookState();
      if (st != null && mounted) {
        setState(() {
          _poseMirror = st.poseMirror;
          _poseColorIdx = st.poseColorIdx.clamp(0, 3);
          _poseScalePct = st.poseScalePct;
        });
      }
    } catch (_) {}
  }

  Future<void> _applyPoseStyle({bool? mirror, int? colorIdx, int? scalePct, bool syncCamera = true}) async {
    setState(() {
      if (mirror != null) _poseMirror = mirror;
      if (colorIdx != null) _poseColorIdx = colorIdx.clamp(0, 3);
      if (scalePct != null) _poseScalePct = ((scalePct / 5).round() * 5).clamp(70, 130);
    });
    if (!syncCamera) return;
    final c = widget.state.client;
    if (c != null && c.isConnected) {
      final ok = await c.setPoseStyle(
        mirror: _poseMirror,
        colorIdx: _poseColorIdx,
        scaleIdx: ModeLookState.scaleIdxForPct(_poseScalePct),
      );
      if (!ok && mounted) {
        widget.state.showToast('当前固件未支持实时样式（需 halolab-v25）', isError: true);
      }
    }
  }

  void _transformCurrentSlot(List<PoseSegment> Function(List<PoseSegment>) fn, String label) {
    final cur = _slotSegs[_selectedSlot];
    if (cur.isEmpty) return;
    setState(() {
      _previewingMaster = false;
      _slotSegs[_selectedSlot] = fn(cur);
      _dirty = true;
      _status = '槽位 #${(_selectedSlot + 1).toString().padLeft(2, '0')} 已$label';
    });
    _syncOverlayState();
  }

  Future<void> _aiExtractFromReferencePhoto() async {
    if (_aiExtracting) return;
    final ready = await AiHubDialog.ensureAiReady(
      context,
      widget.state,
      featureName: '姿势框 AI 参考图智能提线',
    );
    if (!ready || !mounted) return;
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.image,
      withData: true,
    );
    if (picked == null || picked.files.isEmpty || !mounted) return;
    final f = picked.files.first;
    final bytes = f.bytes ?? (f.path != null ? await File(f.path!).readAsBytes() : null);
    if (bytes == null || bytes.isEmpty || !mounted) return;

    setState(() {
      _aiExtracting = true;
      _status = 'AI 正在识别人物骨架与构图轮廓，生成极简矢量姿势线框…';
    });
    try {
      final result = await PoseAiService.extractPoseFromReference(
        config: widget.state.aiConfig,
        imageBytes: bytes,
        verticalFraming: _vertical,
      );
      if (!mounted) return;
      setState(() => _aiExtracting = false);

      final nameCtrl = TextEditingController(text: result.name);
      var segs = result.segments;
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setD) => AlertDialog(
            title: Row(
              children: [
                Icon(Icons.auto_awesome_rounded, size: 18, color: HaloColors.tealBright),
                const SizedBox(width: 8),
                const Text('AI 参考图智能提线预览', style: TextStyle(fontSize: 15)),
              ],
            ),
            content: SizedBox(
              width: 680,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    height: 260,
                    child: Row(
                      children: [
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Container(
                              color: HaloColors.wellDark,
                              child: Image.memory(bytes, fit: BoxFit.contain),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(8),
                              color: HaloColors.wellDark,
                              border: Border.all(color: HaloColors.hairlineStrong),
                            ),
                            child: CustomPaint(
                              size: Size.infinite,
                              painter: _PosePainter(
                                segs,
                                strokeWidth: 2.0,
                                dashed: true,
                                viewfinder: true,
                                verticalFraming: _vertical,
                                guideOverlay: _guideOverlay,
                                color: HaloColors.tealBright,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      GlassBadge(label: '${segs.length} 段极简矢量', color: HaloColors.tealBright),
                      if (result.focalLength.isNotEmpty) GlassBadge(label: '焦段 ${result.focalLength}'),
                      if (result.cameraAngle.isNotEmpty) GlassBadge(label: '机位 ${result.cameraAngle}'),
                      if (result.lighting.isNotEmpty) GlassBadge(label: '光位 ${result.lighting}'),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                        onPressed: () => setD(() => segs = PoseAiService.centerAndNormalize(segs)),
                        icon: const Icon(Icons.center_focus_strong_rounded, size: 14),
                        label: const Text('一键居中归一化', style: TextStyle(fontSize: 11.5)),
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                        onPressed: () => setD(() => segs = PoseAiService.mirrorHorizontal(segs)),
                        icon: const Icon(Icons.flip_rounded, size: 14),
                        label: const Text('水平镜像', style: TextStyle(fontSize: 11.5)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text('导演口播建议：${result.coachingTip}', style: TextStyle(fontSize: 12, color: HaloColors.ink)),
                  if (result.composition.isNotEmpty)
                    Text('构图要点：${result.composition}', style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted)),
                  const SizedBox(height: 8),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: '姿势名称（装入当前槽位并加入自定义母库）',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
              FilledButton.icon(
                onPressed: () => Navigator.pop(ctx, true),
                icon: const Icon(Icons.check_rounded, size: 15),
                label: Text('装入槽位 #${(_selectedSlot + 1).toString().padLeft(2, '0')}'),
              ),
            ],
          ),
        ),
      );
      final finalName = nameCtrl.text.trim().isNotEmpty ? nameCtrl.text.trim() : result.name;
      nameCtrl.dispose();
      if (confirm != true || !mounted) return;

      final structuredTip = result.toStructuredTip();
      final custom = _MasterPose(
        id: 'ai_${DateTime.now().millisecondsSinceEpoch}',
        name: finalName,
        pack: 'custom',
        category: result.category,
        segs: segs,
        tip: structuredTip,
        isCustom: true,
      );
      setState(() {
        _master.insert(0, custom);
        _slotSegs[_selectedSlot] = segs;
        _slotNames[_selectedSlot] = finalName;
        _slotTips[_selectedSlot] = structuredTip;
        _previewingMaster = false;
        _dirty = true;
        _status = '已将 AI 提取的「$finalName」(${segs.length} 段) 装入槽位 #${(_selectedSlot + 1).toString().padLeft(2, '0')}';
      });
      _syncOverlayState();
      widget.state.log('AI 姿势框提线成功：「$finalName」（${segs.length} 段，${result.providerTag}）');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _aiExtracting = false;
        _status = 'AI 提线失败：${e.toString().replaceFirst('Bad state: ', '')}';
      });
    }
  }

  Future<void> _openDirectorMode() async {
    await Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        opaque: true,
        pageBuilder: (_, __, ___) => PoseDirectorSheet(
          slotNames: _slotNames,
          slotSegs: _slotSegs,
          slotTips: _slotTips,
          initialIndex: _selectedSlot,
          mirror: _poseMirror,
          color: _activePoseColor,
          scale: _activePoseScale,
          client: widget.state.client,
          onIndexChanged: (idx) {
            if (!mounted) return;
            setState(() => _selectedSlot = idx);
            widget.state.setPoseOverlayIndex(idx);
          },
        ),
      ),
    );
  }

  Future<void> _openSketchEditor() async {
    final result = await showModalBottomSheet<PoseSketchResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => PoseSketchEditor(
        initialName: _slotNames[_selectedSlot],
        initialSegs: _slotSegs[_selectedSlot],
        fontRunes: _fontRunes,
        nativeCore: widget.state.nativeCore,
        initialThreshold: _threshold,
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      _slotNames[_selectedSlot] = _sanitizeName(result.name);
      _slotSegs[_selectedSlot] = List<PoseSegment>.from(result.segs);
      _previewingMaster = false;
      _dirty = true;
      _status = '已精修槽位 #${(_selectedSlot + 1).toString().padLeft(2, '0')}「${result.name}」（${result.segs.length} 段）';
    });
    _syncOverlayState();
  }

  Widget _buildPoseStyleChips({required bool mobile}) {
    final t = mobile ? IosGlassTokens.of(context) : null;
    Widget chip(String label, bool selected, VoidCallback onTap, {Color? swatch, IconData? icon}) {
      if (mobile && t != null) {
        return GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
            decoration: BoxDecoration(
              color: selected ? t.accent.withValues(alpha: 0.22) : t.glassFillSunken,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: selected ? t.accent : t.borderTop),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 13, color: selected ? t.accent : t.inkSecondary),
                  const SizedBox(width: 4),
                ],
                if (swatch != null) ...[
                  Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: swatch,
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.black.withValues(alpha: 0.28), width: 0.6),
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
                Text(
                  label,
                  style: TextStyle(fontSize: 11, fontWeight: selected ? FontWeight.w700 : FontWeight.w500, color: selected ? t.accent : t.inkSecondary),
                ),
              ],
            ),
          ),
        );
      }
      return GlassCapsule(
        label: label,
        selected: selected,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        onTap: onTap,
      );
    }

    final accentColor = mobile && t != null ? t.accent : HaloColors.tealBright;
    final labelColor = mobile && t != null ? t.inkSecondary : HaloColors.inkSecondary;
    final boxBg = mobile && t != null ? t.glassFillSunken : HaloColors.surfaceSunken;
    final boxBorder = mobile && t != null ? t.borderTop : HaloColors.hairline;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Row 1: Mirror + 4 Color swatches (always visible without scrolling)
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            chip('镜像', _poseMirror, () => _applyPoseStyle(mirror: !_poseMirror), icon: Icons.flip_rounded),
            for (var c = 0; c < 4; c++)
              chip(_poseStyleColorLabels[c], _poseColorIdx == c, () => _applyPoseStyle(colorIdx: c), swatch: _poseStyleColors[c]),
          ],
        ),
        const SizedBox(height: 8),
        // Row 2: Dedicated prominent Size Scale slider (70% - 130%, 5% steps) + quick 100% reset
        Container(
          padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
          decoration: BoxDecoration(
            color: boxBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: boxBorder),
          ),
          child: Row(
            children: [
              Icon(Icons.aspect_ratio_rounded, size: 15, color: accentColor),
              const SizedBox(width: 5),
              Text('大小', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: labelColor)),
              const SizedBox(width: 6),
              Container(
                width: 44,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '$_poseScalePct%',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: accentColor),
                ),
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3.5,
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                    activeTrackColor: accentColor,
                    thumbColor: accentColor,
                    inactiveTrackColor: accentColor.withValues(alpha: 0.20),
                  ),
                  child: Slider(
                    value: _poseScalePct.toDouble(),
                    min: 70,
                    max: 130,
                    divisions: 12,
                    onChanged: (v) => _applyPoseStyle(scalePct: v.round(), syncCamera: false),
                    onChangeEnd: (v) => _applyPoseStyle(scalePct: v.round(), syncCamera: true),
                  ),
                ),
              ),
              if (_poseScalePct != 100)
                GestureDetector(
                  onTap: () => _applyPoseStyle(scalePct: 100),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                    decoration: BoxDecoration(
                      color: accentColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text('复位', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: accentColor)),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _loadBundledAssetsFallback() async {
    try {
      // First try loading the full desktop-parity 5-pack pose mother library bundled in APK assets.
      final manifestStr = await rootBundle.loadString('assets/pose_library/pose_library_manifest.json');
      final m = jsonDecode(manifestStr) as Map<String, dynamic>;
      final loadedPacks = <_PosePack>[
        for (final p in (m['packs'] as List? ?? const [])) _PosePack.fromJson(p as Map<String, dynamic>),
      ];
      final loadedPoses = <_MasterPose>[
        for (final p in (m['poses'] as List? ?? const [])) _MasterPose.fromJson(p as Map<String, dynamic>),
      ];
      Set<int> runes = {};
      try {
        final chars = await rootBundle.loadString('assets/pose_library/z30_cjk_chars.txt');
        runes = chars.runes.toSet();
      } catch (_) {}
      // Merge persisted custom poses
      try {
        final uf = _userLibraryFile;
        if (uf.existsSync()) {
          final raw = jsonDecode(uf.readAsStringSync()) as List<dynamic>;
          for (final it in raw) {
            final mp = _MasterPose.fromJson(it as Map<String, dynamic>);
            if (!loadedPoses.any((e) => e.id == mp.id)) loadedPoses.add(mp);
          }
        }
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _packs
          ..clear()
          ..addAll(loadedPacks);
        _master
          ..clear()
          ..addAll(loadedPoses);
        if (runes.isNotEmpty) _fontRunes = runes;
        for (var i = 0; i < 30; i++) {
          final targetId = 'girl_${(i + 1).toString().padLeft(2, '0')}';
          final match = _master.where((e) => e.id == targetId).firstOrNull ?? (i < _master.length ? _master[i] : null);
          if (match != null) {
            _slotSegs[i] = List<PoseSegment>.from(match.segs);
            _slotNames[i] = match.name;
            _slotTips[i] = match.tip;
          }
        }
        _selectedMasterId = _master.firstOrNull?.id;
        _status =
            '已载入完整母库 ${_master.length} 套（${_packs.length} 大主题包，与电脑版完全一致）· 约 ${(_estimateBinBytes() / 1024).toStringAsFixed(1)} KB / 64 KB。';
      });
      _syncOverlayState();
      return;
    } catch (_) {}

    // Fallback: legacy 30-slot golden binary
    try {
      final bd = await rootBundle.load('assets/pose/golden_pose_table.bin');
      final parsed = PoseTableData.parse(bd.buffer.asUint8List());
      Set<int> runes = {};
      try {
        final chars = await rootBundle.loadString('assets/pose/z30_cjk_chars.txt');
        runes = chars.runes.toSet();
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        if (runes.isNotEmpty) _fontRunes = runes;
        for (var i = 0; i < parsed.poses.length && i < 30; i++) {
          final mp = _MasterPose(
            id: 'girl_${(i + 1).toString().padLeft(2, '0')}',
            name: i < PoseTableData.defaultPoseNames.length ? PoseTableData.defaultPoseNames[i] : '姿势 ${i + 1}',
            pack: 'girl_default',
            category: _catNames[(i ~/ 5).clamp(0, 5)],
            segs: parsed.poses[i],
          );
          _master.add(mp);
          _slotSegs[i] = List<PoseSegment>.from(mp.segs);
          _slotNames[i] = mp.name;
        }
        _selectedMasterId = _master.firstOrNull?.id;
        _status = '已从内置资源载入 ${_master.length} 套默认女生姿势框 · 约 ${(_estimateBinBytes() / 1024).toStringAsFixed(1)} KB / 64 KB。';
      });
      _syncOverlayState();
    } catch (_) {}
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  File get _userLibraryFile {
    if (Platform.isAndroid) {
      final base = AndroidPlatformBridge.cachedAppFilesDir ?? Directory.systemTemp.path;
      return File('$base${Platform.pathSeparator}user_poses${Platform.pathSeparator}library.json');
    }
    final appData = Platform.environment['APPDATA'] ?? Platform.environment['HOME'] ?? '.';
    return File('$appData${Platform.pathSeparator}HaloLabZ30Studio${Platform.pathSeparator}user_poses${Platform.pathSeparator}library.json');
  }

  void _loadLibrary() {
    _packs.clear();
    _master.clear();
    _fontRunes = {};

    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final libCandidates = [
      '$exeDir${Platform.pathSeparator}pose_library',
      'pose_library',
      '..${Platform.pathSeparator}pose_library',
    ];
    String? loadedRoot;
    for (final root in libCandidates) {
      final mf = File('$root${Platform.pathSeparator}pose_library_manifest.json');
      if (mf.existsSync()) {
        try {
          final m = jsonDecode(mf.readAsStringSync()) as Map<String, dynamic>;
          for (final p in (m['packs'] as List? ?? const [])) {
            _packs.add(_PosePack.fromJson(p as Map<String, dynamic>));
          }
          for (final p in (m['poses'] as List? ?? const [])) {
            _master.add(_MasterPose.fromJson(p as Map<String, dynamic>));
          }
          final cf = File('$root${Platform.pathSeparator}z30_cjk_chars.txt');
          if (cf.existsSync()) {
            _fontRunes = cf.readAsStringSync().runes.toSet();
          }
          loadedRoot = root;
          break;
        } catch (_) {}
      }
    }

    // Fallback to golden_pose_table.bin if pose_library not present
    if (_master.isEmpty) {
      final binCandidates = [
        '$exeDir${Platform.pathSeparator}fixtures${Platform.pathSeparator}golden_pose_table.bin',
        'fixtures/golden_pose_table.bin',
        '../fixtures/golden_pose_table.bin',
      ];
      for (final p in binCandidates) {
        final f = File(p);
        if (!f.existsSync()) continue;
        try {
          final parsed = PoseTableData.parse(f.readAsBytesSync());
          for (var i = 0; i < parsed.poses.length && i < 30; i++) {
            _master.add(_MasterPose(
              id: 'girl_${(i + 1).toString().padLeft(2, '0')}',
              name: i < PoseTableData.defaultPoseNames.length ? PoseTableData.defaultPoseNames[i] : '姿势 ${i + 1}',
              pack: 'girl_default',
              category: _catNames[(i ~/ 5).clamp(0, 5)],
              segs: parsed.poses[i],
            ));
          }
          break;
        } catch (_) {}
      }
    }

    // Append persisted custom user poses
    try {
      final uf = _userLibraryFile;
      if (uf.existsSync()) {
        final raw = jsonDecode(uf.readAsStringSync()) as List<dynamic>;
        for (final it in raw) {
          final mp = _MasterPose.fromJson(it as Map<String, dynamic>);
          if (!_master.any((e) => e.id == mp.id)) {
            _master.add(mp);
          }
        }
      }
    } catch (_) {}

    // Initialize 30-slot camera assembly with default girl pack
    for (var i = 0; i < 30; i++) {
      final targetId = 'girl_${(i + 1).toString().padLeft(2, '0')}';
      final match = _master.where((e) => e.id == targetId).firstOrNull ?? (i < _master.length ? _master[i] : null);
      if (match != null) {
        _slotSegs[i] = List<PoseSegment>.from(match.segs);
        _slotNames[i] = match.name;
      }
    }
    _selectedMasterId = _master.firstOrNull?.id;
    final binBytes = _estimateBinBytes();
    _status =
        '已载入母库 ${_master.length} 套${loadedRoot != null ? '（含 5 大主题包框架）' : ''} · 当前 30 槽装配表约 ${(binBytes / 1024).toStringAsFixed(1)} KB / 64 KB。';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncOverlayState();
    });
  }

  Future<void> _saveUserLibrary() async {
    try {
      final customs = _master.where((p) => p.isCustom).map((p) => p.toJson()).toList();
      final f = _userLibraryFile;
      await f.parent.create(recursive: true);
      await f.writeAsString(jsonEncode(customs));
    } catch (_) {}
  }

  int _estimateBinBytes() {
    var total = 4 + 30 * 2;
    for (final s in _slotSegs) {
      total += 4 + s.length * 8;
    }
    return total;
  }

  List<String> _missingGlyphs() {
    if (_fontRunes.isEmpty) return const [];
    final missing = <String>{};
    for (final txt in [..._catNames, ..._slotNames]) {
      for (final rune in txt.runes) {
        if (rune < 0x80) continue; // printable ASCII always included
        if (!_fontRunes.contains(rune)) {
          missing.add(String.fromCharCode(rune));
        }
      }
    }
    return missing.toList();
  }

  Uint8List _buildPoseNamesTxt() {
    final sb = StringBuffer('# HaloLab Z30 Studio POSE_NAMES (UTF-8)\n');
    for (var r = 0; r < 6; r++) {
      sb.writeln('C${r + 1}=${_sanitizeName(_catNames[r])}');
    }
    for (var i = 0; i < 30; i++) {
      final num = (i + 1).toString().padLeft(2, '0');
      sb.writeln('P$num=${_sanitizeName(_slotNames[i])}');
    }
    return Uint8List.fromList(utf8.encode(sb.toString()));
  }

  String _sanitizeName(String raw) {
    final clean = raw.replaceAll(RegExp(r'[\r\n=]'), ' ').trim();
    if (clean.runes.length <= 12) return clean;
    return String.fromCharCodes(clean.runes.take(12));
  }

  List<_MasterPose> get _filteredMaster {
    final q = _query.toLowerCase();
    return _master.where((p) {
      if (_activePackFilter == 'custom') {
        if (!p.isCustom) return false;
      } else if (_activePackFilter != 'all' && p.pack != _activePackFilter) {
        return false;
      }
      if (q.isNotEmpty) {
        return p.name.toLowerCase().contains(q) || p.category.toLowerCase().contains(q) || p.pack.toLowerCase().contains(q);
      }
      return true;
    }).toList();
  }

  _PosePack? get _currentFilteredPack =>
      _packs.where((p) => p.id == _activePackFilter).firstOrNull;

  void _applyPackToCamera(_PosePack pack) {
    if (pack.slotIds.isEmpty) {
      setState(() => _status = '「${pack.title}」当前尚未补齐模板，请等待打样完成后自动入库。');
      return;
    }
    var filled = 0;
    final limit = pack.slotIds.length.clamp(0, 30);
    setState(() {
      for (var r = 0; r < 6 && r < pack.categories.length; r++) {
        _catNames[r] = pack.categories[r];
      }
      for (var i = 0; i < limit; i++) {
        final mp = _master.where((e) => e.id == pack.slotIds[i]).firstOrNull;
        if (mp != null) {
          _slotSegs[i] = List<PoseSegment>.from(mp.segs);
          _slotNames[i] = mp.name;
          _slotTips[i] = mp.tip;
          filled++;
        }
      }
      _previewingMaster = false;
      _dirty = true;
      final hint = limit < 30 ? '（仅覆盖前 $filled 槽，其余保持不变）' : '';
      _status = '已套用「${pack.title}」（填入 $filled/30 槽$hint，约 ${(_estimateBinBytes() / 1024).toStringAsFixed(1)} KB）。';
    });
    _syncOverlayState();
    if (isMobileIosLayout(context)) {
      widget.state.showToast('已套用「${pack.title}」，点击推送生效');
    }
  }

  void _assignMasterToSelectedSlot(_MasterPose mp) {
    final slotLabel = '#${(_selectedSlot + 1).toString().padLeft(2, '0')}';
    setState(() {
      _slotSegs[_selectedSlot] = List<PoseSegment>.from(mp.segs);
      _slotNames[_selectedSlot] = _sanitizeName(mp.name);
      _slotTips[_selectedSlot] = mp.tip;
      _previewingMaster = false;
      _dirty = true;
      _status = '已将母库「${mp.name}」填入槽位 $slotLabel（${mp.segs.length} 线段）。';
    });
    _syncOverlayState();
    if (isMobileIosLayout(context)) {
      widget.state.showToast('已填入槽位 $slotLabel「${mp.name}」，点击推送生效');
    }
  }

  Future<void> _editNameDialog({required String title, required String initial, required ValueChanged<String> onSave}) async {
    final ctrl = TextEditingController(text: initial);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: HaloColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: HaloColors.hairlineStrong),
        ),
        title: Text(title, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: HaloColors.ink)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 12,
          style: TextStyle(fontSize: 13, color: HaloColors.ink),
          decoration: const InputDecoration(hintText: '最多 12 字（同步到 Z30/POSE_NAMES.TXT）'),
          onSubmitted: (v) => Navigator.of(ctx).pop(v),
        ),
        actions: [
          GlassButton(label: '取消', compact: true, onPressed: () => Navigator.of(ctx).pop()),
          GlassButton(label: '保存', primary: true, compact: true, onPressed: () => Navigator.of(ctx).pop(ctrl.text)),
        ],
      ),
    );
    if (res != null && res.trim().isNotEmpty) {
      setState(() => onSave(_sanitizeName(res)));
    }
  }

  Future<List<PoseSegment>?> _extractFromPickedImage() async {
    final core = widget.state.nativeCore;
    if (core == null) {
      setState(() => _status = '需要 z30_core_api.dll 执行轮廓提取。');
      return null;
    }
    final res = await FilePicker.platform.pickFiles(dialogTitle: '选择白底黑线人像参考图', type: FileType.image);
    if (res == null || res.files.single.path == null) return null;
    final raw = await File(res.files.single.path!).readAsBytes();
    final codec = await ui.instantiateImageCodec(raw, targetWidth: 240);
    final frame = await codec.getNextFrame();
    final img = frame.image;
    final byteData = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (byteData == null) throw StateError('无法读取像素');
    final w = img.width;
    final h = img.height;
    final rgba = byteData.buffer.asUint8List();
    final gray = Uint8List(w * h);
    for (var i = 0; i < w * h; i++) {
      gray[i] = (0.299 * rgba[i * 4] + 0.587 * rgba[i * 4 + 1] + 0.114 * rgba[i * 4 + 2]).round();
    }
    final extracted = core.extractPoseSegments(gray, w, h, threshold: _threshold, darkIsStroke: true, maxSegments: 215);
    if (extracted.isEmpty) {
      setState(() => _status = '未提取到有效轮廓，请调整阈值重试。');
      return null;
    }
    return [for (final s in extracted) PoseSegment(s[0], s[1], s[2], s[3])];
  }

  Future<void> _importLineartToMaster() async {
    setState(() => _busy = true);
    try {
      final segs = await _extractFromPickedImage();
      if (segs == null) return;
      if (!mounted) return;
      final nameCtrl = TextEditingController(text: '自定义姿势');
      var targetPack = 'custom';
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx2, setLocal) => AlertDialog(
            backgroundColor: HaloColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: HaloColors.hairlineStrong),
            ),
            title: Text('入母库（${segs.length} 条线段）', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: HaloColors.ink)),
            content: SizedBox(
              width: 340,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    height: 150,
                    child: Container(
                      decoration: BoxDecoration(
                        color: HaloColors.wellDark,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: HaloColors.hairline),
                      ),
                      child: CustomPaint(
                        size: Size.infinite,
                        painter: _PosePainter(segs, strokeWidth: 1.8, color: HaloColors.tealBright),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: nameCtrl,
                    maxLength: 12,
                    decoration: const InputDecoration(labelText: '姿势名称（最多 12 字）'),
                  ),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<String>(
                    initialValue: targetPack,
                    dropdownColor: HaloColors.surface,
                    decoration: const InputDecoration(labelText: '归属主题包'),
                    items: [
                      const DropdownMenuItem(value: 'custom', child: Text('我的自定义')),
                      for (final p in _packs) DropdownMenuItem(value: p.id, child: Text(p.title)),
                    ],
                    onChanged: (v) => setLocal(() => targetPack = v ?? 'custom'),
                  ),
                ],
              ),
            ),
            actions: [
              GlassButton(label: '取消', compact: true, onPressed: () => Navigator.of(ctx).pop(false)),
              GlassButton(label: '保存到母库', primary: true, compact: true, onPressed: () => Navigator.of(ctx).pop(true)),
            ],
          ),
        ),
      );
      if (confirmed != true) return;
      final mp = _MasterPose(
        id: 'user_${DateTime.now().millisecondsSinceEpoch}',
        name: _sanitizeName(nameCtrl.text.isEmpty ? '自定义姿势' : nameCtrl.text),
        pack: targetPack,
        category: '自定义',
        segs: segs,
        isCustom: true,
      );
      setState(() {
        _master.insert(0, mp);
        _activePackFilter = targetPack;
        _selectedMasterId = mp.id;
        _previewingMaster = true;
        _status = '已将「${mp.name}」永久加入母库（共 ${_master.length} 套）。';
      });
      await _saveUserLibrary();
      widget.state.log('自定义姿势入母库：${mp.name}（${segs.length} 线段）');
    } catch (e) {
      setState(() => _status = '提取失败：$e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _importPoseBin() async {
    final res = await FilePicker.platform.pickFiles(dialogTitle: '选择 POSE.BIN (0x5047)', type: FileType.any);
    if (res == null || res.files.single.path == null) return;
    final bytes = await File(res.files.single.path!).readAsBytes();
    final rustCount = widget.state.nativeCore?.validatePoseBin(bytes);
    try {
      final parsed = PoseTableData.parse(bytes);
      setState(() {
        for (var i = 0; i < parsed.poses.length && i < 30; i++) {
          _slotSegs[i] = List<PoseSegment>.from(parsed.poses[i]);
        }
        _selectedSlot = 0;
        _previewingMaster = false;
        _status = '已载入外部 POSE.BIN（${parsed.poses.length} 套，${bytes.length} B${rustCount != null ? '，Rust 校验通过' : ''}）。';
      });
    } catch (e) {
      setState(() => _status = '校验失败：$e');
    }
  }

  PoseTableData _buildActiveTable() => PoseTableData(_slotSegs);

  Future<void> _writeToCard() async {
    final card = widget.state.activeCard;
    if (card == null) {
      setState(() => _status = '请先连接或选择 SD 卡工作目录。');
      return;
    }
    try {
      final binBytes = _buildActiveTable().encode();
      final namesBytes = _buildPoseNamesTxt();
      await card.writeAtomic(card.poseBinPath, binBytes);
      await card.writeAtomic(card.poseNamesPath, namesBytes);
      setState(() => _status = '已同步写入 POSE.BIN（${binBytes.length} B）+ POSE_NAMES.TXT（${namesBytes.length} B）。');
      widget.state.log('写入 POSE.BIN + POSE_NAMES.TXT 成功');
      widget.state.refreshCards();
    } catch (e) {
      setState(() => _status = '写入失败：$e');
    }
  }

  Future<void> _clearPoseNow() async {
    final c = widget.state.client;
    if (c == null || !c.isConnected) {
      widget.state.showToast('请先连接 Z30（USB-C / 5GHz STA / 相机 Wi-Fi 均可）', isError: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final ok = await c.setCameraParam(10, 0);
      if (!mounted) return;
      if (ok) {
        setState(() => _status = '已关闭相机屏幕姿势框（恢复纯净取景）');
        widget.state.showToast('已关闭姿势框');
      } else {
        widget.state.showToast('关闭姿势框失败，请确认固件已同步至 v21 补丁', isError: true);
      }
    } catch (e) {
      if (mounted) widget.state.showToast('关闭姿势框失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (mounted) widget.state.clearToast();
      });
    }
  }

  Future<void> _activatePoseNow() async {
    final c = widget.state.client;
    if (c == null || !c.isConnected) {
      widget.state.showToast('请先连接 Z30（USB-C / 5GHz STA / 相机 Wi-Fi 均可）', isError: true);
      return;
    }
    if (_dirty) {
      await _pushWifi();
      if (_dirty || !mounted) return;
    }
    setState(() => _busy = true);
    try {
      final poseId = _selectedSlot + 1; // 1..30
      final ok = await c.setCameraParam(10, poseId);
      if (!mounted) return;
      final label = 'P${poseId.toString().padLeft(2, '0')}「${_slotNames[_selectedSlot]}」';
      if (ok) {
        setState(() => _status = '相机屏幕已立即显示姿势框：$label');
        widget.state.showToast('相机已立即显示：$label');
      } else {
        widget.state.showToast('立即显示失败，请确认固件已同步至 v21 补丁', isError: true);
      }
    } catch (e) {
      if (mounted) widget.state.showToast('立即显示失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (mounted) widget.state.clearToast();
      });
    }
  }

  Future<void> _pushWifi() async {
    setState(() => _busy = true);
    widget.state.showToast('正在检测相机无线扩展状态…', progress: 0);
    try {
      final err = await widget.state.checkExtWriteReady();
      if (err != null) {
        widget.state.clearToast();
        setState(() => _status = err);
        if (mounted && isMobileIosLayout(context)) {
          final goFw = await showIosGlassDialog(
            context,
            title: '无法无线推送姿势框',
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
      final binBytes = _buildActiveTable().encode();
      final namesBytes = _buildPoseNamesTxt();
      widget.state.showToast('正在推送 POSE.BIN (${binBytes.length} B)…', progress: 0.4);
      await client.writeExtFile(WlExtKind.poseBin, 0, binBytes);

      bool namesSynced = false;
      if (widget.state.supportsExtKind(WlExtKind.poseNames)) {
        widget.state.showToast('正在同步中文名称 POSE_NAMES.TXT…', progress: 0.85);
        try {
          await client.writeExtFile(WlExtKind.poseNames, 0, namesBytes);
          namesSynced = true;
        } catch (nameErr) {
          widget.state.log('POSE_NAMES.TXT 同步跳过：$nameErr');
        }
      } else {
        widget.state.log('当前机身 WL.PATCH 未声明 kind=6 (poseNames)，已跳过中文名称同步');
      }

      widget.state.showToast('正在通知相机免重启重载姿势框…', progress: 0.94);
      final reloaded = await client.reloadHaloLab(WlReloadMask.pose);

      if (mounted) setState(() => _dirty = false);
      if (namesSynced && reloaded) {
        setState(() => _status = '已一键保存并即时生效：POSE.BIN（${binBytes.length} B）+ 中文名称（无需重启）。');
        widget.state.log('推送并免重启重载姿势框成功');
        widget.state.showToast('姿势框已生效（无需重启）');
      } else if (namesSynced) {
        setState(() => _status = '已保存 POSE.BIN（${binBytes.length} B）+ POSE_NAMES.TXT，重启生效（升级 m4-v18 补丁后可免重启）。');
        widget.state.log('Wi-Fi 推送 POSE.BIN + POSE_NAMES.TXT 成功');
        widget.state.showToast('姿势框与名称已保存至相机');
      } else if (reloaded) {
        setState(() => _status = '已推送 POSE.BIN（${binBytes.length} B）并即时生效（无需重启）。');
        widget.state.showToast('姿势框已即时生效（无需重启）');
      } else {
        setState(() => _status = '已推送 POSE.BIN（${binBytes.length} B），重启相机生效。');
        widget.state.log('推送 POSE.BIN 成功');
        widget.state.showToast('姿势框已保存到相机');
      }
      Future<void>.delayed(const Duration(seconds: 3), () {
        if (mounted) widget.state.clearToast();
      });
    } catch (e) {
      setState(() => _status = '推送失败：$e');
      widget.state.showToast('推送失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportPair() async {
    final dir = await FilePicker.platform.getDirectoryPath(dialogTitle: '选择导出目录（将写入 POSE.BIN + POSE_NAMES.TXT）');
    if (dir == null) return;
    try {
      final binBytes = _buildActiveTable().encode();
      final namesBytes = _buildPoseNamesTxt();
      await File('$dir${Platform.pathSeparator}POSE.BIN').writeAsBytes(binBytes);
      await File('$dir${Platform.pathSeparator}POSE_NAMES.TXT').writeAsBytes(namesBytes);
      setState(() => _status = '已导出 POSE.BIN + POSE_NAMES.TXT 至 $dir');
    } catch (e) {
      setState(() => _status = '导出失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final masterList = _filteredMaster;
    final activeMaster = _master.where((e) => e.id == _selectedMasterId).firstOrNull;
    final activeSegs = _previewingMaster && activeMaster != null ? activeMaster.segs : _slotSegs[_selectedSlot];
    final previewTitle = _previewingMaster && activeMaster != null
        ? '母库预览 · ${activeMaster.name}'
        : '槽位 #${(_selectedSlot + 1).toString().padLeft(2, '0')} · ${_slotNames[_selectedSlot]}';
    final binBytes = _estimateBinBytes();
    final overSize = binBytes > PoseTableData.maxBytes;
    final missing = _missingGlyphs();
    final activePackObj = _currentFilteredPack;

    if (isMobileIosLayout(context)) {
      return _buildMobileView(
        context,
        masterList: masterList,
        activeMaster: activeMaster,
        activeSegs: activeSegs,
        previewTitle: previewTitle,
        binBytes: binBytes,
        overSize: overSize,
        activePackObj: activePackObj,
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 20, 12, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          StaggerReveal(
            index: 0,
            child: HaloPageHeader(
              eyebrow: 'POSE LIBRARY · ${_master.length} TEMPLATES · 6×5 ASSEMBLY',
              title: '姿势框母库',
              subtitle: _status,
              trailing: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  GlassButton(label: '线稿入母库', icon: Icons.add_photo_alternate_outlined, primary: !Platform.isAndroid, compact: true, onPressed: _busy ? null : _importLineartToMaster),
                  GlassButton(label: '导入 BIN', icon: Icons.upload_file_rounded, compact: true, onPressed: _busy ? null : _importPoseBin),
                  if (!Platform.isAndroid)
                    GlassButton(label: '写 SD 卡', icon: Icons.sd_card_rounded, compact: true, onPressed: _busy || overSize ? null : _writeToCard),
                  GlassButton(label: 'Wi-Fi 推送', icon: Icons.wifi_rounded, primary: Platform.isAndroid, compact: true, onPressed: _busy || overSize ? null : _pushWifi),
                  if (!Platform.isAndroid)
                    GlassButton(label: '导出', icon: Icons.save_alt_rounded, compact: true, onPressed: overSize ? null : _exportPair),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: StaggerReveal(
              index: 1,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final narrow = constraints.maxWidth < 760;
                  final masterPane = LiquidGlassPanel(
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
                                height: 32,
                                child: TextField(
                                  controller: _searchCtrl,
                                  onChanged: (v) => setState(() => _query = v.trim()),
                                  style: TextStyle(fontSize: 12, color: HaloColors.ink),
                                  decoration: InputDecoration(
                                    hintText: '搜索母库姿势名/分类…',
                                    prefixIcon: Icon(Icons.search_rounded, size: 15, color: HaloColors.inkMuted),
                                    contentPadding: EdgeInsets.symmetric(horizontal: 10),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            GlassBadge(label: '${masterList.length} / ${_master.length}', color: HaloColors.tealBright),
                          ],
                        ),
                        const SizedBox(height: 8),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(right: 5),
                                child: GlassCapsule(
                                  label: '全部',
                                  selected: _activePackFilter == 'all',
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  onTap: () => setState(() => _activePackFilter = 'all'),
                                ),
                              ),
                              for (final p in _packs)
                                Padding(
                                  padding: const EdgeInsets.only(right: 5),
                                  child: GlassCapsule(
                                    label: p.title.replaceAll(RegExp(r'\s+\d+(/\d+)?$'), ''),
                                    selected: _activePackFilter == p.id,
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                    onTap: () => setState(() => _activePackFilter = p.id),
                                  ),
                                ),
                              GlassCapsule(
                                label: '我的自定义',
                                selected: _activePackFilter == 'custom',
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                onTap: () => setState(() => _activePackFilter = 'custom'),
                              ),
                            ],
                          ),
                        ),
                        if (activePackObj != null) ...[
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                            decoration: BoxDecoration(
                              color: HaloColors.surfaceSunken,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: HaloColors.hairline),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(activePackObj.desc, style: TextStyle(fontSize: 11, color: HaloColors.inkSecondary)),
                                ),
                                if (activePackObj.slotIds.isNotEmpty)
                                  GlassButton(
                                    label: activePackObj.slotIds.length >= 30 ? '整包套用' : '填入前 ${activePackObj.slotIds.length} 槽',
                                    compact: true,
                                    onPressed: () => _applyPackToCamera(activePackObj),
                                  ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),
                        Expanded(
                          child: masterList.isEmpty
                              ? Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(20),
                                    child: Text(
                                      _activePackFilter == 'custom'
                                          ? '暂无自定义姿势，点击顶部「线稿入母库」导入白底黑线图。'
                                          : '该主题包模板正在打样规划中，你可以先点「线稿入母库」导入自己的参考线稿。',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(fontSize: 12, color: HaloColors.inkMuted, height: 1.5),
                                    ),
                                  ),
                                )
                              : GridView.builder(
                                  itemCount: masterList.length,
                                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: narrow ? 3 : 4,
                                    mainAxisSpacing: 7,
                                    crossAxisSpacing: 7,
                                    childAspectRatio: 0.96,
                                  ),
                                  itemBuilder: (_, i) {
                                    final mp = masterList[i];
                                    final sel = _previewingMaster && _selectedMasterId == mp.id;
                                    return SpringPress(
                                      pressedScale: 0.95,
                                      onTap: () => setState(() {
                                        _selectedMasterId = mp.id;
                                        _previewingMaster = true;
                                      }),
                                      child: Container(
                                        padding: const EdgeInsets.all(5),
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(8),
                                          color: sel ? HaloColors.tealSoftBg : HaloColors.surfaceSunken,
                                          border: Border.all(
                                            color: sel ? HaloColors.tealBright : HaloColors.hairline,
                                            width: sel ? 1.2 : 1.0,
                                          ),
                                        ),
                                        child: Column(
                                          children: [
                                            Expanded(
                                              child: CustomPaint(
                                                size: Size.infinite,
                                                painter: _PosePainter(
                                                  mp.segs,
                                                  strokeWidth: 1.15,
                                                  color: sel ? HaloColors.tealBright : HaloColors.inkSecondary,
                                                ),
                                              ),
                                            ),
                                            Text(
                                              mp.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 9.5,
                                                color: sel ? HaloColors.ink : HaloColors.inkMuted,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    );
                                  },
                                ),
                        ),
                        if (activeMaster != null) ...[
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '选中：${activeMaster.name}（${activeMaster.segs.length} 段）',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11.5, color: HaloColors.inkSecondary),
                                ),
                              ),
                              GlassButton(
                                label: '填入槽位 #${(_selectedSlot + 1).toString().padLeft(2, '0')}',
                                icon: Icons.input_rounded,
                                primary: true,
                                compact: true,
                                onPressed: () => _assignMasterToSelectedSlot(activeMaster),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  );

                  final boardPane = LiquidGlassPanel(
                    radius: 12,
                    padding: const EdgeInsets.all(10),
                    interactive: false,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text('相机 30 槽装配板（6×5）', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: HaloColors.ink)),
                            const Spacer(),
                            GlassBadge(
                              label: missing.isEmpty ? '字库 OK' : '缺 ${missing.length} 字',
                              color: missing.isEmpty ? HaloColors.ok : HaloColors.warn,
                            ),
                            const SizedBox(width: 6),
                            GlassBadge(
                              label: '${(binBytes / 1024).toStringAsFixed(1)} / 64 KB',
                              color: overSize ? HaloColors.danger : HaloColors.teal,
                            ),
                          ],
                        ),
                        if (missing.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            '以下字符不在 Z30 unified 字库中，机内可能显示空白：${missing.take(8).join('')}',
                            style: TextStyle(fontSize: 10.5, color: HaloColors.warn),
                          ),
                        ],
                        const SizedBox(height: 6),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              for (var r = 0; r < 6; r++)
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 2),
                                    child: Row(
                                      children: [
                                        SizedBox(
                                          width: narrow ? 62 : 78,
                                          child: InkWell(
                                            borderRadius: BorderRadius.circular(5),
                                            onTap: () => _editNameDialog(
                                              title: '编辑分类名 C${r + 1}',
                                              initial: _catNames[r],
                                              onSave: (v) => _catNames[r] = v,
                                            ),
                                            child: Padding(
                                              padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
                                              child: Row(
                                                children: [
                                                  Expanded(
                                                    child: Text(
                                                      _catNames[r],
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: TextStyle(fontSize: 10, fontWeight: FontWeight.w500, color: HaloColors.inkSecondary),
                                                    ),
                                                  ),
                                                  Icon(Icons.edit_outlined, size: 10, color: HaloColors.inkMuted),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                        for (var c = 0; c < 5; c++) ...[
                                          const SizedBox(width: 4),
                                          Expanded(child: _buildSlotCell(r * 5 + c)),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );

                  final previewPane = LiquidGlassPanel(
                    radius: 12,
                    highlight: true,
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                previewTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                              ),
                            ),
                            const SizedBox(width: 6),
                            GlassBadge(label: '${activeSegs.length} 段', color: HaloColors.teal),
                            const SizedBox(width: 6),
                            if (!_previewingMaster)
                              GlassButton(
                                label: '改名',
                                compact: true,
                                onPressed: () => _editNameDialog(
                                  title: '编辑槽位 #${(_selectedSlot + 1).toString().padLeft(2, '0')} 名称',
                                  initial: _slotNames[_selectedSlot],
                                  onSave: (v) => _slotNames[_selectedSlot] = v,
                                ),
                              ),
                            const SizedBox(width: 6),
                            GlassCapsule(label: '3:2', selected: !_vertical, onTap: () => setState(() => _vertical = false)),
                            const SizedBox(width: 4),
                            GlassCapsule(label: '2:3', selected: _vertical, onTap: () => setState(() => _vertical = true)),
                          ],
                        ),
                        const SizedBox(height: 6),
                        _buildPoseStyleChips(mobile: false),
                        const SizedBox(height: 6),
                        Expanded(
                          child: Center(
                            child: TweenAnimationBuilder<double>(
                              tween: Tween<double>(end: _vertical ? 2 / 3 : 3 / 2),
                              duration: const Duration(milliseconds: 260),
                              curve: HaloMotion.silky,
                              builder: (_, ratio, __) => AspectRatio(
                                aspectRatio: ratio,
                                child: Container(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(10),
                                    color: HaloColors.wellDark,
                                    border: Border.all(color: HaloColors.hairlineStrong),
                                  ),
                                  child: CustomPaint(
                                    size: Size.infinite,
                                    painter: _PosePainter(
                                      activeSegs,
                                      strokeWidth: 1.65,
                                      dashed: true,
                                      viewfinder: true,
                                      verticalFraming: _vertical,
                                      mirror: _poseMirror,
                                      scale: _activePoseScale,
                                      color: _activePoseColor,
                                      guideOverlay: _guideOverlay,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          alignment: WrapAlignment.center,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            GlassButton(
                              label: _aiExtracting ? 'AI 提线中…' : 'AI 参考图提线',
                              icon: Icons.auto_awesome_rounded,
                              primary: true,
                              compact: true,
                              onPressed: _aiExtracting ? null : _aiExtractFromReferencePhoto,
                            ),
                            GlassButton(
                              label: '导演提词',
                              icon: Icons.record_voice_over_rounded,
                              compact: true,
                              onPressed: _openDirectorMode,
                            ),
                            GlassButton(
                              label: '画板精修',
                              icon: Icons.draw_rounded,
                              compact: true,
                              onPressed: _openSketchEditor,
                            ),
                            GlassCapsule(
                              label: '构图:${_guideOverlay.label}',
                              selected: _guideOverlay != PoseGuideOverlay.none,
                              onTap: () {
                                final vals = PoseGuideOverlay.values;
                                setState(() => _guideOverlay = vals[(vals.indexOf(_guideOverlay) + 1) % vals.length]);
                              },
                            ),
                            GlassButton(
                              label: '居中',
                              icon: Icons.center_focus_strong_rounded,
                              compact: true,
                              onPressed: () => _transformCurrentSlot(PoseAiService.centerAndNormalize, '居中归一化'),
                            ),
                            GlassButton(
                              label: '镜像',
                              icon: Icons.flip_rounded,
                              compact: true,
                              onPressed: () => _transformCurrentSlot(PoseAiService.mirrorHorizontal, '矢量水平翻转'),
                            ),
                            GlassButton(
                              label: '+5%',
                              compact: true,
                              onPressed: () => _transformCurrentSlot((s) => PoseAiService.scaleAroundCenter(s, 1.05), '放大 5%'),
                            ),
                            GlassButton(
                              label: '-5%',
                              compact: true,
                              onPressed: () => _transformCurrentSlot((s) => PoseAiService.scaleAroundCenter(s, 0.95), '缩小 5%'),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                              decoration: BoxDecoration(borderRadius: BorderRadius.circular(999), color: HaloColors.surfaceSunken),
                              child: Tooltip(
                                message: '仅在点「线稿提取」导入新图时生效：线条断了往右调，背景杂点多了往左调（常见白底黑线图保持 190~220 即可）。',
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.tune_rounded, size: 14, color: HaloColors.teal),
                                    const SizedBox(width: 6),
                                    Text('提取阈值', style: TextStyle(fontSize: 11.5, color: HaloColors.inkSecondary)),
                                    SizedBox(
                                      width: narrow ? 105 : 140,
                                      child: Slider(
                                        value: _threshold.toDouble(),
                                        min: 40,
                                        max: 240,
                                        onChanged: (v) => setState(() => _threshold = v.round()),
                                      ),
                                    ),
                                    Text('$_threshold', style: const TextStyle(fontSize: 11.5, fontFamily: 'JetBrainsMono', fontWeight: FontWeight.w600)),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );

                  if (narrow) {
                    return Column(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: GlassCapsule(
                                label: '取景预览',
                                selected: _mobileSubTab == 0,
                                onTap: () => setState(() => _mobileSubTab = 0),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: GlassCapsule(
                                label: '30 槽装配',
                                selected: _mobileSubTab == 1,
                                onTap: () => setState(() => _mobileSubTab = 1),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: GlassCapsule(
                                label: '姿势母库 (${_master.length})',
                                selected: _mobileSubTab == 2,
                                onTap: () => setState(() => _mobileSubTab = 2),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Expanded(
                          child: IndexedStack(
                            index: _mobileSubTab,
                            children: [previewPane, boardPane, masterPane],
                          ),
                        ),
                      ],
                    );
                  }

                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(flex: 5, child: masterPane),
                      const SizedBox(width: 14),
                      Expanded(
                        flex: 6,
                        child: Column(
                          children: [
                            Expanded(flex: 5, child: boardPane),
                            const SizedBox(height: 12),
                            Expanded(flex: 6, child: previewPane),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSlotCell(int idx) {
    final selected = !_previewingMaster && _selectedSlot == idx;
    final focused = _selectedSlot == idx;
    return SpringPress(
      pressedScale: 0.95,
      onTap: () => setState(() {
        _selectedSlot = idx;
        _previewingMaster = false;
      }),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6),
          color: selected ? HaloColors.tealSoftBg : HaloColors.surfaceSunken,
          border: Border.all(
            color: focused ? HaloColors.tealBright : HaloColors.hairline,
            width: focused ? 1.2 : 0.9,
          ),
        ),
        child: Row(
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: CustomPaint(
                painter: _PosePainter(
                  _slotSegs[idx],
                  strokeWidth: 0.9,
                  color: focused ? HaloColors.tealBright : HaloColors.inkSecondary,
                ),
              ),
            ),
            const SizedBox(width: 3),
            Expanded(
              child: Text(
                _slotNames[idx],
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 9, color: focused ? HaloColors.ink : HaloColors.inkMuted),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMobileView(
    BuildContext context, {
    required List<_MasterPose> masterList,
    required _MasterPose? activeMaster,
    required List<PoseSegment> activeSegs,
    required String previewTitle,
    required int binBytes,
    required bool overSize,
    required _PosePack? activePackObj,
  }) {
    final t = IosGlassTokens.of(context);
    final slotCode = '#${(_selectedSlot + 1).toString().padLeft(2, '0')}';

    return ListView(
      padding: iosPageScrollPadding(context),
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      children: [
        // Step 1: WYSIWYG Preview + Horizontal 30-Slot Camera Strip + Direct Push
        IosGlassSurface(
          radius: 24,
          padding: const EdgeInsets.all(14),
          highlight: _dirty,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              '正在编辑槽位 $slotCode',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.accent),
                            ),
                            if (_dirty) ...[
                              const SizedBox(width: 6),
                              IosStatusPill(label: '未同步', color: const Color(0xFFF5A623)),
                            ],
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _slotNames[_selectedSlot],
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink),
                        ),
                      ],
                    ),
                  ),
                  IosGlassIconButton(
                    icon: Icons.edit_rounded,
                    size: 32,
                    tooltip: '改槽位名',
                    onTap: () => _editNameDialog(
                      title: '编辑槽位 $slotCode 名称',
                      initial: _slotNames[_selectedSlot],
                      onSave: (v) {
                        _slotNames[_selectedSlot] = v;
                        _dirty = true;
                        _syncOverlayState();
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  IosGlassChip(
                    label: '3:2',
                    selected: !_vertical,
                    onTap: () => setState(() => _vertical = false),
                  ),
                  const SizedBox(width: 4),
                  IosGlassChip(
                    label: '2:3',
                    selected: _vertical,
                    onTap: () => setState(() => _vertical = true),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _buildPoseStyleChips(mobile: true),
              const SizedBox(height: 8),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 200),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween<double>(end: _vertical ? 2 / 3 : 3 / 2),
                    duration: const Duration(milliseconds: 260),
                    curve: IosSpringPhysics.smoothOut,
                    builder: (_, ratio, __) => AspectRatio(
                      aspectRatio: ratio,
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          color: const Color(0xFF070A10),
                          border: Border.all(color: t.borderTop),
                        ),
                        child: CustomPaint(
                          size: Size.infinite,
                          painter: PoseOverlayPainter(
                            _slotSegs[_selectedSlot],
                            strokeWidth: 1.7,
                            dashed: true,
                            viewfinder: true,
                            verticalFraming: _vertical,
                            mirror: _poseMirror,
                            scale: _activePoseScale,
                            color: _activePoseColor,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              // Horizontal 30-slot camera strip (what you tap is what you edit)
              SizedBox(
                height: 70,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: 30,
                  separatorBuilder: (_, __) => const SizedBox(width: 6),
                  itemBuilder: (_, idx) => SizedBox(
                    width: 64,
                    child: _buildMobileSlotTile(idx, t),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: IosGlassButton(
                      label: _dirty ? '保存到相机*' : '保存到相机',
                      icon: Icons.save_alt_rounded,
                      loading: _busy,
                      expanded: true,
                      onPressed: _busy || overSize ? null : _pushWifi,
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
                      onPressed: _busy || overSize ? null : _activatePoseNow,
                    ),
                  ),
                  const SizedBox(width: 6),
                  IosGlassIconButton(
                    icon: Icons.add_photo_alternate_outlined,
                    size: 38,
                    tooltip: '线稿提取',
                    onTap: _busy ? null : _importLineartToMaster,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: IosGlassButton(
                      label: '导演提词',
                      icon: Icons.record_voice_over_rounded,
                      compact: true,
                      expanded: true,
                      onPressed: _openDirectorMode,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: IosGlassButton(
                      label: '画板精修',
                      icon: Icons.draw_rounded,
                      compact: true,
                      expanded: true,
                      onPressed: _openSketchEditor,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: IosGlassButton(
                  label: '关闭姿势框（立即撤销）',
                  icon: Icons.layers_clear_rounded,
                  compact: true,
                  expanded: true,
                  onPressed: _busy ? null : _clearPoseNow,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Step 2: Tap any theme pack to apply all 30, or tap any pose to replace current slot directly
        IosGlassSurface(
          radius: 24,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '点选姿势直接替换槽位 $slotCode',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink),
                    ),
                  ),
                  Text(
                    '母库 ${_master.length} 套',
                    style: TextStyle(fontSize: 11.5, color: t.inkSecondary),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _searchCtrl,
                onChanged: (v) => setState(() => _query = v.trim()),
                style: TextStyle(fontSize: 13, color: t.ink),
                decoration: const InputDecoration(
                  hintText: '搜索姿势名或分类…',
                  prefixIcon: Icon(Icons.search_rounded, size: 17),
                ),
              ),
              const SizedBox(height: 10),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: IosGlassChip(
                        label: '全部',
                        selected: _activePackFilter == 'all',
                        onTap: () => setState(() => _activePackFilter = 'all'),
                      ),
                    ),
                    for (final p in _packs)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: IosGlassChip(
                          label: p.title.replaceAll(RegExp(r'\s+\d+(/\d+)?$'), ''),
                          selected: _activePackFilter == p.id,
                          onTap: () => setState(() => _activePackFilter = p.id),
                        ),
                      ),
                    IosGlassChip(
                      label: '自定义',
                      selected: _activePackFilter == 'custom',
                      onTap: () => setState(() => _activePackFilter = 'custom'),
                    ),
                  ],
                ),
              ),
              if (activePackObj != null && activePackObj.slotIds.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    color: t.accentBg,
                    border: Border.all(color: t.borderAccent.withValues(alpha: 0.4)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          activePackObj.desc,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: t.inkSecondary),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IosGlassButton(
                        label: '整包套用 30 槽',
                        primary: true,
                        compact: true,
                        onPressed: () => _applyPackToCamera(activePackObj),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: masterList.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 0.92,
                ),
                itemBuilder: (_, i) {
                  final mp = masterList[i];
                  final isInSlot = _slotNames[_selectedSlot] == mp.name;
                  return IosSpringTap(
                    pressedScale: 0.94,
                    onTap: () {
                      setState(() => _selectedMasterId = mp.id);
                      _assignMasterToSelectedSlot(mp);
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        color: isInSlot ? t.accentBg : t.glassFillSunken,
                        border: Border.all(
                          color: isInSlot ? t.accent : t.borderBottom,
                          width: isInSlot ? 1.6 : 1.0,
                        ),
                      ),
                      child: Column(
                        children: [
                          Expanded(
                            child: CustomPaint(
                              size: Size.infinite,
                              painter: PoseOverlayPainter(
                                mp.segs,
                                strokeWidth: 1.25,
                                color: isInSlot ? t.accent : t.ink,
                              ),
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            mp.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: isInSlot ? FontWeight.w700 : FontWeight.w500,
                              color: isInSlot ? t.accent : t.inkSecondary,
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
        ),
      ],
    );
  }

  Widget _buildMobileSlotTile(int idx, IosGlassTokens t) {
    final active = _selectedSlot == idx;
    return IosSpringTap(
      pressedScale: 0.93,
      onTap: () {
        setState(() {
          _selectedSlot = idx;
          _previewingMaster = false;
        });
        widget.state.setPoseOverlayIndex(idx);
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.fromLTRB(4, 3, 4, 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: active ? t.accentBg : t.glassFillSunken,
          border: Border.all(
            color: active ? t.accent : t.borderBottom,
            width: active ? 1.6 : 1.0,
          ),
        ),
        child: Column(
          children: [
            Align(
              alignment: Alignment.topLeft,
              child: Text(
                (idx + 1).toString().padLeft(2, '0'),
                style: TextStyle(
                  fontSize: 8.5,
                  fontWeight: FontWeight.w700,
                  color: active ? t.accent : t.inkMuted,
                ),
              ),
            ),
            Expanded(
              child: CustomPaint(
                size: Size.infinite,
                painter: PoseOverlayPainter(
                  _slotSegs[idx],
                  strokeWidth: 1.0,
                  color: active ? t.accent : t.inkSecondary,
                ),
              ),
            ),
            Text(
              _slotNames[idx],
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 9, color: active ? t.accent : t.inkSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

typedef _PosePainter = PoseOverlayPainter;
