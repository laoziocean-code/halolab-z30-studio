import 'package:flutter/material.dart';
import 'package:z30_ptpip/z30_ptpip.dart';

import '../core/camera_sim.dart';
import 'ios_liquid_glass.dart';

class _UPresetTemplate {
  const _UPresetTemplate({
    required this.id,
    required this.name,
    required this.tag,
    required this.baseModeHint,
    required this.desc,
    required this.camId,
    required this.recipe,
  });

  final int id;
  final String name;
  final String tag;
  final String baseModeHint;
  final String desc;
  final int camId; // 0=keep/none, 1..64=simulated cam
  final UProfileRecipe recipe;
}

/// Liquid-glass sheet for Z30 Mode-Look Memory & U1/U2/U3 Full Shooting Recipes.
///
/// - U1/U2/U3: full 12-item shooting recipe (focus, AF area, release, silent, metering,
///   auto ISO, D-Lighting, quality, WB, skin, soft focus, grain) + 64 simulated cameras +
///   one-tap recommended presets & "Golden Trio" auto-fill.
/// - P/S/A/M: pure simulated camera memory only (never overrides manual shooting params).
class ModeLookSheet extends StatefulWidget {
  const ModeLookSheet({super.key, required this.staClient});

  final PtpIpClient staClient;

  @override
  State<ModeLookSheet> createState() => _ModeLookSheetState();
}

class _ModeLookSheetState extends State<ModeLookSheet> {
  static final List<CameraSimProfile> _profiles = CameraSimCodec.createFactoryProfiles();

  static const List<({int dialIdx, String label, String desc})> _psamTargets = [
    (dialIdx: 3, label: 'M', desc: '全手动曝光 · 仅记模拟相机'),
    (dialIdx: 2, label: 'A', desc: '光圈优先(快门自动) · 仅记模拟相机'),
    (dialIdx: 1, label: 'S', desc: '快门优先(光圈自动) · 仅记模拟相机'),
    (dialIdx: 0, label: 'P', desc: '程序自动 · 仅记模拟相机'),
  ];

  static const List<String> _focusOpts = ['不改', 'AF-S 单次', 'AF-C 连续', 'AF-A 自动', 'MF 手动'];
  static const List<String> _afAreaOpts = [
    '不改',
    '单点',
    '动态 AF',
    '宽区域 S',
    '宽区域 L',
    '宽区域L·人物',
    '宽区域L·动物',
    '自动区域',
    '自动·人物',
    '自动·动物',
  ];
  static const List<String> _releaseOpts = ['不改', '单拍 S', '低速连拍', '高速连拍', '高速连拍+', '定时自拍'];
  static const List<String> _toggleOpts = ['不改', '关闭', '开启'];
  static const List<String> _meteringOpts = ['不改', '矩阵测光', '中央重点', '点测光', '亮部重点'];
  static const List<String> _adlOpts = ['不改', '关闭', '自动', '低', '标准', '高', '极高'];
  static const List<String> _qualityOpts = ['不改', 'JPG 精细', 'JPG 标准', '仅 RAW', 'RAW+精细', 'RAW+标准'];
  static const List<String> _wbOpts = ['不改', '自动', '自然光自动', '晴天', '阴天', '阴影', '白炽灯', '荧光灯'];
  static const List<String> _skinOpts = ['不改', '关闭', '低', '中', '高'];
  static const List<String> _softOpts = ['不改', '关闭', '白柔·低', '白柔·中', '白柔·强', '黑柔·低', '黑柔·中', '黑柔·强'];
  static const List<String> _grainOpts = ['不改', '关闭', 'FUJI400', 'HP5', 'TRIX400', 'CINE500'];
  static const List<String> _baseHintLabels = ['任意档', 'P 全自动', 'S 光圈自动', 'A 快门自动', 'M 手动'];

  static const List<_UPresetTemplate> _scenePresets = [
    _UPresetTemplate(
      id: 1,
      name: '一键人像直出',
      tag: 'AF-C · 自动人物 · 美肤白柔',
      baseModeHint: '建议基模式：A 档（快门自动）',
      desc: '锁定人眼连续追焦 + 低速连拍抓表情 + 自然光白平衡 + 轻美肤与白柔',
      camId: 41, // F09 Portrait LUT
      recipe: UProfileRecipe(
        enabled: true,
        focusMode: 2,   // AF-C
        afArea: 8,      // 自动区域·人物 (601)
        releaseMode: 2, // 低速连拍
        silentPhoto: 1, // 关闭
        metering: 1,    // 矩阵测光
        autoIso: 2,     // 自动 ISO 开
        adl: 2,         // D-Lighting 自动
        quality: 4,     // RAW+精细
        wb: 2,          // 自然光自动
        skin: 2,        // 美肤低
        soft: 2,        // 白柔低
        grain: 1,       // 颗粒关
        hintBaseMode: 3, // A
        presetId: 1,
      ),
    ),
    _UPresetTemplate(
      id: 2,
      name: '一键风光质感',
      tag: 'AF-S · 单点 · 高D-Lighting',
      baseModeHint: '建议基模式：A 档（快门自动）',
      desc: '精准单点对焦 + 关闭自动 ISO 守住低感画质 + 高动态 D-Lighting 保留明暗层次',
      camId: 33, // F01 Classic Chrome/Slide
      recipe: UProfileRecipe(
        enabled: true,
        focusMode: 1,   // AF-S
        afArea: 1,      // 单点
        releaseMode: 1, // 单拍
        silentPhoto: 1, // 关闭
        metering: 1,    // 矩阵测光
        autoIso: 1,     // 自动 ISO 关
        adl: 5,         // D-Lighting 高
        quality: 4,     // RAW+精细
        wb: 3,          // 晴天
        skin: 1,        // 美肤关
        soft: 1,        // 柔焦关
        grain: 1,       // 颗粒关
        hintBaseMode: 3, // A
        presetId: 2,
      ),
    ),
    _UPresetTemplate(
      id: 3,
      name: '一键街头人文',
      tag: '静音 · 亮部测光 · 宽L人物',
      baseModeHint: '建议基模式：A / P 档',
      desc: '静音无打扰抓拍 + 亮部重点保高光氛围 + 宽区域L人物追焦 + 胶片颗粒',
      camId: 5, // C05 Street Cloud
      recipe: UProfileRecipe(
        enabled: true,
        focusMode: 2,   // AF-C
        afArea: 5,      // 宽区域L·人物 (401)
        releaseMode: 2, // 低速连拍
        silentPhoto: 2, // 静音开
        metering: 4,    // 亮部重点
        autoIso: 2,     // 自动 ISO 开
        adl: 4,         // D-Lighting 标准
        quality: 1,     // JPG 精细直出
        wb: 1,          // 自动
        skin: 1,        // 美肤关
        soft: 1,        // 柔焦关
        grain: 2,       // FUJI400
        hintBaseMode: 1, // P
        presetId: 3,
      ),
    ),
    _UPresetTemplate(
      id: 4,
      name: '萌宠/运动抓拍',
      tag: '高速连拍 · 自动动物 · AF-C',
      baseModeHint: '建议基模式：S 档（光圈自动）',
      desc: '高速连拍 + 动物眼部连续追焦 + 自动 ISO 配合 S 档高速快门定格瞬间',
      camId: 0, // 保持原色彩
      recipe: UProfileRecipe(
        enabled: true,
        focusMode: 2,   // AF-C
        afArea: 9,      // 自动区域·动物 (602)
        releaseMode: 3, // 高速连拍
        silentPhoto: 1, // 关闭
        metering: 1,    // 矩阵测光
        autoIso: 2,     // 自动 ISO 开
        adl: 4,         // D-Lighting 标准
        quality: 1,     // JPG 精细保缓存连拍
        wb: 2,          // 自然光自动
        skin: 1,        // 美肤关
        soft: 1,        // 柔焦关
        grain: 1,       // 颗粒关
        hintBaseMode: 2, // S
        presetId: 4,
      ),
    ),
    _UPresetTemplate(
      id: 5,
      name: '暗光电影夜景',
      tag: '静音 · 亮部测光 · 黑柔中',
      baseModeHint: '建议基模式：A 档（快门自动）',
      desc: '亮部重点压住霓虹高光不溢出 + 黑柔滤镜晕染夜景灯光 + RAW+JPG 留后期空间',
      camId: 12, // C12 Night Cine
      recipe: UProfileRecipe(
        enabled: true,
        focusMode: 1,   // AF-S
        afArea: 7,      // 自动区域
        releaseMode: 1, // 单拍
        silentPhoto: 2, // 静音开
        metering: 4,    // 亮部重点
        autoIso: 2,     // 自动 ISO 开
        adl: 5,         // D-Lighting 高
        quality: 4,     // RAW+精细
        wb: 1,          // 自动
        skin: 1,        // 美肤关
        soft: 6,        // 黑柔·中
        grain: 5,       // CINE500
        hintBaseMode: 3, // A
        presetId: 5,
      ),
    ),
  ];

  static String dialName(int idx) => switch (idx) {
        0 => 'P',
        1 => 'S',
        2 => 'A',
        3 => 'M',
        4 => 'AUTO',
        5 => 'SCENE',
        6 => 'U1',
        7 => 'U1',
        8 => 'U2',
        9 => 'U3',
        10 => 'U2',
        _ => 'M$idx',
      };

  bool _loading = true;
  bool _saving = false;
  int _tab = 0; // 0 = U1/U2/U3 全能配方, 1 = P/S/A/M 色彩记忆
  int _selectedU = 0; // 0=U1, 1=U2, 2=U3
  ModeLookState? _state;
  late List<UProfileRecipe> _draftU;
  late List<int> _draftUCam;

  @override
  void initState() {
    super.initState();
    _draftU = [const UProfileRecipe(), const UProfileRecipe(), const UProfileRecipe()];
    _draftUCam = [0, 0, 0];
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final st = await widget.staClient.getModeLookState();
      if (!mounted) return;
      setState(() {
        _state = st;
        if (st != null) {
          _draftU = List<UProfileRecipe>.from(st.uProfiles);
          _draftUCam = [
            _effectiveCamId(st, 7),
            _effectiveCamId(st, 8),
            _effectiveCamId(st, 9),
          ];
          if (st.currentDialMode == 6 || st.currentDialMode == 7) {
            _selectedU = 0;
          } else if (st.currentDialMode == 8 || st.currentDialMode == 10) {
            _selectedU = 1;
          } else if (st.currentDialMode == 9) {
            _selectedU = 2;
          }
        }
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _state = null;
        _loading = false;
      });
    }
  }

  int _effectiveCamId(ModeLookState st, int dialIdx) {
    if (dialIdx < 0 || dialIdx >= st.camIds.length) return 0;
    final primary = st.camIds[dialIdx];
    if (primary > 0) return primary;
    if (dialIdx == 7 && st.camIds.length > 6) return st.camIds[6];
    if (dialIdx == 8 && st.camIds.length > 10) return st.camIds[10];
    return 0;
  }

  String _camLabel(int camId) {
    if (camId >= 1 && camId <= _profiles.length) {
      final p = _profiles[camId - 1];
      return '${p.codeLabel} ${p.zhTitle}';
    }
    return '不绑定（保持原色彩）';
  }

  String _bindingLabel(int dialIdx) {
    final st = _state;
    if (st == null || dialIdx < 0 || dialIdx >= st.camIds.length) return '未绑定';
    final camId = _effectiveCamId(st, dialIdx);
    if (camId >= 1 && camId <= _profiles.length) {
      final p = _profiles[camId - 1];
      return '${p.codeLabel} ${p.zhTitle}';
    }
    final word = st.slots[dialIdx];
    if ((word & 1) == 0) return '未记录';
    final lut = (word >> 1) & 0x3F;
    final np3 = (word >> 11) & 0x3F;
    if (lut > 0) return 'LUT F${lut.toString().padLeft(2, '0')}';
    if (np3 > 0) return '云创 C${np3.toString().padLeft(2, '0')}';
    return '独立滤镜';
  }

  Future<void> _toggleEnabled(bool enabled) async {
    final st = _state;
    if (st == null || _saving) return;
    setState(() {
      _saving = true;
      _state = ModeLookState(
        enabled: enabled,
        currentDialMode: st.currentDialMode,
        poseStyleFlags: st.poseStyleFlags,
        slots: st.slots,
        camIds: st.camIds,
        uProfiles: st.uProfiles,
        hasUProfiles: st.hasUProfiles,
      );
    });
    final ok = await widget.staClient.setModeLookEnabled(enabled);
    if (!mounted) return;
    setState(() => _saving = false);
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        content: Text(
          ok
              ? (enabled ? '已开启模式记忆与 U1–U3 参数联动（当前档位已生效）' : '已暂停模式记忆联动')
              : '切换失败，请确认相机连接稳定',
        ),
      ),
    );
  }

  Future<void> _saveCurrentUProfile() async {
    if (_saving || _state == null) return;
    setState(() => _saving = true);
    var enabledNow = _state!.enabled;
    if (!enabledNow && _draftU[_selectedU].enabled) {
      final enOk = await widget.staClient.setModeLookEnabled(true);
      if (enOk) enabledNow = true;
    }
    final ok = await widget.staClient.setUProfile(
      _selectedU,
      _draftU[_selectedU],
      camId: _draftUCam[_selectedU],
      applyNow: true,
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 3),
          content: Text('已将 U${_selectedU + 1} 全量拍摄配方写入相机！拧到 U${_selectedU + 1} 档即可自动生效'),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('写入失败：请确认相机已更新至 halolab-v28 WL.PATCH')),
      );
    }
  }

  Future<void> _applyGoldenTrio() async {
    if (_saving || _state == null) return;
    final trio = [_scenePresets[0], _scenePresets[1], _scenePresets[2]]; // U1人像, U2风光, U3扫街
    setState(() {
      _saving = true;
      for (var i = 0; i < 3; i++) {
        _draftU[i] = trio[i].recipe;
        _draftUCam[i] = trio[i].camId;
      }
    });
    if (!_state!.enabled) {
      await widget.staClient.setModeLookEnabled(true);
    }
    var allOk = true;
    for (var i = 0; i < 3; i++) {
      final ok = await widget.staClient.setUProfile(
        i,
        trio[i].recipe,
        camId: trio[i].camId,
        applyNow: true,
      );
      if (!ok) allOk = false;
    }
    if (!mounted) return;
    setState(() => _saving = false);
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 3),
        content: Text(
          allOk
              ? '已一键配齐黄金三档：U1 人像直出 · U2 风光质感 · U3 街头人文！'
              : '部分档位写入失败，请检查相机固件是否为 halolab-v28',
        ),
      ),
    );
  }

  Future<void> _pickCamForDial(int dialIdx, String label) async {
    final st = _state;
    if (st == null || _saving) return;
    final currentCam = _effectiveCamId(st, dialIdx);
    final chosen = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _ModeCamPickerSheet(
        dialLabel: label,
        currentCamId: currentCam,
      ),
    );
    if (chosen == null || !mounted) return;
    setState(() => _saving = true);
    final ok = await widget.staClient.setModeLookSlot(dialIdx, chosen);
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      await _load();
      if (!mounted) return;
      final desc = chosen == 0
          ? '解除模拟相机绑定'
          : '${_profiles[chosen - 1].codeLabel} ${_profiles[chosen - 1].zhTitle}';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(duration: const Duration(seconds: 2), content: Text('已将 $label 档绑定为：$desc')),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('绑定失败，请确认相机连接稳定')),
      );
    }
  }

  Future<void> _pickCamForSelectedU() async {
    final chosen = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _ModeCamPickerSheet(
        dialLabel: 'U${_selectedU + 1}',
        currentCamId: _draftUCam[_selectedU],
      ),
    );
    if (chosen != null && mounted) {
      setState(() => _draftUCam[_selectedU] = chosen);
    }
  }

  void _applyTemplateToSelectedU(_UPresetTemplate tpl) {
    setState(() {
      _draftU[_selectedU] = tpl.recipe;
      if (tpl.camId > 0) {
        _draftUCam[_selectedU] = tpl.camId;
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        content: Text('已填入「${tpl.name}」到 U${_selectedU + 1}，点底部按钮即可一键写入相机'),
      ),
    );
  }

  Widget _buildOptionSelector({
    required IosGlassTokens t,
    required String label,
    required List<String> options,
    required int value,
    required ValueChanged<int> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(label, style: TextStyle(color: t.inkSecondary, fontSize: 11.5, fontWeight: FontWeight.w600)),
              const Spacer(),
              Text(
                options[value.clamp(0, options.length - 1)],
                style: TextStyle(
                  color: value == 0 ? t.inkMuted : t.accent,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < options.length; i++) ...[
                  IosGlassChip(
                    label: options[i],
                    selected: value == i,
                    onTap: () => onChanged(i),
                  ),
                  if (i < options.length - 1) const SizedBox(width: 6),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUProfilesTab(IosGlassTokens t, ModeLookState st) {
    final u = _draftU[_selectedU];
    final uLabel = 'U${_selectedU + 1}';
    final isCurrentU = (_selectedU == 0 && (st.currentDialMode == 6 || st.currentDialMode == 7)) ||
        (_selectedU == 1 && (st.currentDialMode == 8 || st.currentDialMode == 10)) ||
        (_selectedU == 2 && st.currentDialMode == 9);

    void updateU(UProfileRecipe next) {
      setState(() => _draftU[_selectedU] = next);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!st.hasUProfiles)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: t.warn.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Text(
              '检测到当前固件版本早于 halolab-v28，升级最新 WL.PATCH 后即可保存 U1–U3 全量 12 项拍摄参数。',
              style: TextStyle(color: t.warn, fontSize: 11.5, height: 1.4),
            ),
          ),
        // 1. One-tap recommended presets carousel
        Text('一键推荐场景流派（点选填入或一键配齐三档）', style: TextStyle(color: t.inkSecondary, fontSize: 11.5, fontWeight: FontWeight.w600)),
        const SizedBox(height: 7),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              // Golden Trio card
              GestureDetector(
                onTap: _saving ? null : _applyGoldenTrio,
                child: Container(
                  width: 176,
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                  decoration: BoxDecoration(
                    color: t.accent.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(15),
                    border: Border.all(color: t.accent, width: 1.25),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.stars_rounded, size: 14, color: t.accent),
                          const SizedBox(width: 4),
                          Text('黄金三档一键配齐', style: TextStyle(color: t.ink, fontSize: 12.5, fontWeight: FontWeight.w800)),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'U1人像 · U2风光 · U3扫街',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: t.accent, fontSize: 10.5, fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              for (final tpl in _scenePresets) ...[
                GestureDetector(
                  onTap: () => _applyTemplateToSelectedU(tpl),
                  child: Container(
                    width: 162,
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                    decoration: BoxDecoration(
                      color: u.presetId == tpl.id ? t.accent.withValues(alpha: 0.16) : t.glassFillSunken,
                      borderRadius: BorderRadius.circular(15),
                      border: Border.all(
                        color: u.presetId == tpl.id ? t.accent : t.borderTop,
                        width: u.presetId == tpl.id ? 1.2 : 1.0,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.auto_awesome_rounded, size: 13, color: t.accent),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                tpl.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: t.ink, fontSize: 12.5, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          tpl.tag,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: t.inkSecondary, fontSize: 10.5),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        // 2. U1 / U2 / U3 selector
        IosGlassSegmentedControl<int>(
          value: _selectedU,
          items: [
            (value: 0, label: st.currentDialMode == 6 || st.currentDialMode == 7 ? 'U1 · 当前' : 'U1 档', icon: Icons.looks_one_rounded),
            (value: 1, label: st.currentDialMode == 8 || st.currentDialMode == 10 ? 'U2 · 当前' : 'U2 档', icon: Icons.looks_two_rounded),
            (value: 2, label: st.currentDialMode == 9 ? 'U3 · 当前' : 'U3 档', icon: Icons.looks_3_rounded),
          ],
          onChanged: (v) => setState(() => _selectedU = v),
        ),
        const SizedBox(height: 10),
        // 3. U-slot enable & base-mode hint card
        IosGlassSurface(
          radius: 18,
          highlight: isCurrentU || u.enabled,
          padding: const EdgeInsets.all(13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('启用 $uLabel 拍摄参数自动联动', style: TextStyle(color: t.ink, fontSize: 13.5, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        Text(
                          u.enabled
                              ? '拧到 $uLabel 档自动同步以下非「不改」的全部参数'
                              : '关闭状态：仅切换 $uLabel 绑定的模拟相机',
                          style: TextStyle(color: t.inkSecondary, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  IosGlassToggle(
                    value: u.enabled,
                    onChanged: (v) => updateU(u.copyWith(enabled: v)),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              // Simulated camera selector row
              GestureDetector(
                onTap: _pickCamForSelectedU,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                  decoration: BoxDecoration(
                    color: t.glassFillSunken,
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: t.borderTop),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.camera_roll_outlined, size: 16, color: t.accent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('$uLabel 绑定模拟相机（64 款）', style: TextStyle(color: t.inkSecondary, fontSize: 10.5)),
                            Text(
                              _camLabel(_draftUCam[_selectedU]),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: t.ink, fontSize: 12.5, fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded, size: 18, color: t.inkMuted),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              // Hint for stock P/S/A/M base exposure mode
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline_rounded, size: 13.5, color: t.inkMuted),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      '基曝光模式提示（${_baseHintLabels[u.hintBaseMode.clamp(0, 4)]}）：如需改 $uLabel 底层为 A(快门自动)/S(光圈自动)/P/M，在相机转至对应档位后进「设定菜单 → 保存用户设定 → 保存至 $uLabel」一次即可永久叠加。',
                      style: TextStyle(color: t.inkMuted, fontSize: 10.5, height: 1.4),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        // 4. Grouped 12-item full shooting parameters
        IosGlassSurface(
          radius: 18,
          padding: const EdgeInsets.all(13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.center_focus_strong_rounded, size: 15, color: t.accent),
                  const SizedBox(width: 6),
                  Text('对焦与快门控制', style: TextStyle(color: t.ink, fontSize: 13, fontWeight: FontWeight.w700)),
                ],
              ),
              const SizedBox(height: 10),
              _buildOptionSelector(
                t: t,
                label: '对焦模式',
                options: _focusOpts,
                value: u.focusMode,
                onChanged: (v) => updateU(u.copyWith(focusMode: v, enabled: true)),
              ),
              _buildOptionSelector(
                t: t,
                label: 'AF 区域模式',
                options: _afAreaOpts,
                value: u.afArea,
                onChanged: (v) => updateU(u.copyWith(afArea: v, enabled: true)),
              ),
              _buildOptionSelector(
                t: t,
                label: '释放 / 连拍模式',
                options: _releaseOpts,
                value: u.releaseMode,
                onChanged: (v) => updateU(u.copyWith(releaseMode: v, enabled: true)),
              ),
              _buildOptionSelector(
                t: t,
                label: '静音拍摄',
                options: _toggleOpts,
                value: u.silentPhoto,
                onChanged: (v) => updateU(u.copyWith(silentPhoto: v, enabled: true)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        IosGlassSurface(
          radius: 18,
          padding: const EdgeInsets.all(13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.tune_rounded, size: 15, color: t.accent),
                  const SizedBox(width: 6),
                  Text('测光、曝光辅助与画质', style: TextStyle(color: t.ink, fontSize: 13, fontWeight: FontWeight.w700)),
                ],
              ),
              const SizedBox(height: 10),
              _buildOptionSelector(
                t: t,
                label: '测光模式',
                options: _meteringOpts,
                value: u.metering,
                onChanged: (v) => updateU(u.copyWith(metering: v, enabled: true)),
              ),
              _buildOptionSelector(
                t: t,
                label: '自动 ISO 感光度控制',
                options: _toggleOpts,
                value: u.autoIso,
                onChanged: (v) => updateU(u.copyWith(autoIso: v, enabled: true)),
              ),
              _buildOptionSelector(
                t: t,
                label: '动态 D-Lighting',
                options: _adlOpts,
                value: u.adl,
                onChanged: (v) => updateU(u.copyWith(adl: v, enabled: true)),
              ),
              _buildOptionSelector(
                t: t,
                label: '图像品质 (RAW / JPG)',
                options: _qualityOpts,
                value: u.quality,
                onChanged: (v) => updateU(u.copyWith(quality: v, enabled: true)),
              ),
              _buildOptionSelector(
                t: t,
                label: '白平衡 (WB)',
                options: _wbOpts,
                value: u.wb,
                onChanged: (v) => updateU(u.copyWith(wb: v, enabled: true)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        IosGlassSurface(
          radius: 18,
          padding: const EdgeInsets.all(13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.face_retouching_natural_rounded, size: 15, color: t.accent),
                  const SizedBox(width: 6),
                  Text('人像美肤与光学胶片质感', style: TextStyle(color: t.ink, fontSize: 13, fontWeight: FontWeight.w700)),
                ],
              ),
              const SizedBox(height: 10),
              _buildOptionSelector(
                t: t,
                label: '人像美肤',
                options: _skinOpts,
                value: u.skin,
                onChanged: (v) => updateU(u.copyWith(skin: v, enabled: true)),
              ),
              _buildOptionSelector(
                t: t,
                label: '柔焦 / 黑柔滤镜',
                options: _softOpts,
                value: u.soft,
                onChanged: (v) => updateU(u.copyWith(soft: v, enabled: true)),
              ),
              _buildOptionSelector(
                t: t,
                label: '胶片颗粒',
                options: _grainOpts,
                value: u.grain,
                onChanged: (v) => updateU(u.copyWith(grain: v, enabled: true)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            IosGlassButton(
              label: '清空 $uLabel',
              compact: true,
              onPressed: _saving
                  ? null
                  : () {
                      updateU(const UProfileRecipe());
                      setState(() => _draftUCam[_selectedU] = 0);
                    },
            ),
            const SizedBox(width: 8),
            Expanded(
              child: IosGlassButton(
                label: '一键写入 $uLabel 配方到相机',
                icon: Icons.check_circle_outline_rounded,
                primary: true,
                loading: _saving,
                expanded: true,
                onPressed: _saving ? null : _saveCurrentUProfile,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildPsamTab(IosGlassTokens t, ModeLookState st) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'P / S / A / M 普通档仅记忆模拟相机，绝不覆盖你手动调过的对焦和画质：',
          style: TextStyle(color: t.inkSecondary, fontSize: 11.5, height: 1.4),
        ),
        const SizedBox(height: 10),
        for (final target in _psamTargets) ...[
          Builder(
            builder: (_) {
              final isCurrent = st.currentDialMode == target.dialIdx;
              final camId = _effectiveCamId(st, target.dialIdx);
              final boundText = _bindingLabel(target.dialIdx);
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: GestureDetector(
                  onTap: () => _pickCamForDial(target.dialIdx, target.label),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
                    decoration: BoxDecoration(
                      color: isCurrent ? t.accent.withValues(alpha: 0.14) : t.glassFillSunken,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: isCurrent ? t.accent.withValues(alpha: 0.72) : t.borderTop,
                        width: isCurrent ? 1.3 : 1.0,
                      ),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 38,
                          height: 34,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: isCurrent
                                ? t.accent.withValues(alpha: 0.25)
                                : Colors.white.withValues(alpha: 0.06),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            target.label,
                            style: TextStyle(
                              color: isCurrent ? t.accent : t.ink,
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      target.desc,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(color: t.ink, fontSize: 12.5, fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                  if (isCurrent) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                      decoration: BoxDecoration(
                                        color: t.accent,
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      child: const Text(
                                        '当前',
                                        style: TextStyle(color: Colors.black, fontSize: 9.5, fontWeight: FontWeight.w700),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                boundText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: camId > 0 ? t.accent : t.inkSecondary, fontSize: 11.5),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.chevron_right_rounded, size: 19, color: t.inkMuted),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final st = _state;

    return SafeArea(
      child: Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.88),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
        decoration: BoxDecoration(
          color: t.glassFillStrong,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(color: t.inkMuted, borderRadius: BorderRadius.circular(2)),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('模式记忆 · U1–U3 拍摄工坊', style: TextStyle(color: t.ink, fontSize: 16.5, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        Text('U1–U3 全量 12 项拍摄参数联动 · P/S/A/M 独立记模拟相机', style: TextStyle(color: t.inkSecondary, fontSize: 11)),
                      ],
                    ),
                  ),
                  IosGlassIconButton(
                    icon: Icons.refresh_rounded,
                    size: 32,
                    tooltip: '重新读取相机',
                    onTap: _load,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 40),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (st == null)
                IosGlassSurface(
                  radius: 20,
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.system_update_alt_rounded, color: t.warn, size: 20),
                          const SizedBox(width: 8),
                          Text('需要升级至最新固件 WL.PATCH', style: TextStyle(color: t.ink, fontSize: 14, fontWeight: FontWeight.w700)),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '当前相机固件暂不支持 0x9F8D 模式记忆读写。请前往「更多 → 固件更新」同步最新补丁后再使用。',
                        style: TextStyle(color: t.inkSecondary, fontSize: 12.5, height: 1.5),
                      ),
                    ],
                  ),
                )
              else ...[
                // Master toggle + current dial badge
                IosGlassSurface(
                  radius: 18,
                  highlight: st.enabled,
                  padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: t.accent.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(11),
                          border: Border.all(color: t.accent.withValues(alpha: 0.55)),
                        ),
                        child: Column(
                          children: [
                            Text('当前拨盘', style: TextStyle(color: t.inkSecondary, fontSize: 9)),
                            Text(
                              dialName(st.currentDialMode),
                              style: TextStyle(color: t.accent, fontSize: 14.5, fontWeight: FontWeight.w800),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('拨盘联动总开关', style: TextStyle(color: t.ink, fontSize: 13.5, fontWeight: FontWeight.w700)),
                            const SizedBox(height: 2),
                            Text(
                              st.enabled ? '已启用 · 切拨盘自动同步 U1–U3 参数与滤镜' : '已暂停 · 拨盘切换不改变参数与滤镜',
                              style: TextStyle(color: t.inkSecondary, fontSize: 10.5),
                            ),
                          ],
                        ),
                      ),
                      IosGlassToggle(
                        value: st.enabled,
                        enabled: !_saving,
                        onChanged: _toggleEnabled,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 11),
                IosGlassSegmentedControl<int>(
                  value: _tab,
                  items: const [
                    (value: 0, label: 'U1 / U2 / U3 全能配方', icon: Icons.tune_rounded),
                    (value: 1, label: 'P / S / A / M 色彩记忆', icon: Icons.camera_roll_outlined),
                  ],
                  onChanged: (v) => setState(() => _tab = v),
                ),
                const SizedBox(height: 12),
                if (_tab == 0) _buildUProfilesTab(t, st) else _buildPsamTab(t, st),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ModeCamPickerSheet extends StatefulWidget {
  const _ModeCamPickerSheet({
    required this.dialLabel,
    required this.currentCamId,
  });

  final String dialLabel;
  final int currentCamId;

  @override
  State<_ModeCamPickerSheet> createState() => _ModeCamPickerSheetState();
}

class _ModeCamPickerSheetState extends State<_ModeCamPickerSheet> {
  static final List<CameraSimProfile> _profiles = CameraSimCodec.createFactoryProfiles();

  late bool _isLutMode;
  int _groupIdx = 0;

  @override
  void initState() {
    super.initState();
    _isLutMode = widget.currentCamId >= 33 || widget.currentCamId == 0;
    if (widget.currentCamId >= 1 && widget.currentCamId <= 64) {
      _groupIdx = _profiles[widget.currentCamId - 1].groupIndex;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final groups = _isLutMode ? CameraSimConstants.filmGroupLabels : CameraSimConstants.cloudGroupLabels;
    final startIdx = (_isLutMode ? 32 : 0) + _groupIdx * 8;
    final items = _profiles.sublist(startIdx, startIdx + 8);

    return SafeArea(
      child: Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.78),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
        decoration: BoxDecoration(
          color: t.glassFillStrong,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(color: t.inkMuted, borderRadius: BorderRadius.circular(2)),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Text(
                  '为 ${widget.dialLabel} 档绑定模拟相机',
                  style: TextStyle(color: t.ink, fontSize: 15.5, fontWeight: FontWeight.w700),
                ),
                const Spacer(),
                IosGlassChip(
                  label: '解除绑定',
                  selected: widget.currentCamId == 0,
                  onTap: () => Navigator.of(context).pop(0),
                ),
              ],
            ),
            const SizedBox(height: 10),
            IosGlassSegmentedControl<bool>(
              value: _isLutMode,
              items: const [
                (value: false, label: '云创模拟 (32)', icon: Icons.cloud_outlined),
                (value: true, label: 'LUT 模拟 (32)', icon: Icons.camera_roll_outlined),
              ],
              onChanged: (v) => setState(() {
                _isLutMode = v;
                _groupIdx = 0;
              }),
            ),
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var g = 0; g < 4; g++) ...[
                    IosGlassChip(
                      label: groups[g],
                      selected: _groupIdx == g,
                      onTap: () => setState(() => _groupIdx = g),
                    ),
                    const SizedBox(width: 6),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 10),
            Flexible(
              child: GridView.builder(
                shrinkWrap: true,
                itemCount: items.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 2.1,
                ),
                itemBuilder: (_, idx) {
                  final p = items[idx];
                  final camId = p.id + 1;
                  final selected = widget.currentCamId == camId;
                  return GestureDetector(
                    onTap: () => Navigator.of(context).pop(camId),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                      decoration: BoxDecoration(
                        color: selected ? t.accent.withValues(alpha: 0.22) : t.glassFillSunken,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: selected ? t.accent : t.borderTop,
                          width: selected ? 1.4 : 1.0,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            '${p.codeLabel} · ${p.sceneTag}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: selected ? t.accent : t.inkMuted,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            p.zhTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink),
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
}
