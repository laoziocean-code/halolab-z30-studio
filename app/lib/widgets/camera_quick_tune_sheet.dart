import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:z30_ptpip/z30_ptpip.dart';

import '../core/camera_sim.dart';
import 'imenu_editor_sheet.dart';
import 'ios_liquid_glass.dart';

/// Compact 1-row 4-capsule quick control bar embedded directly below the monitor preview
/// on the Home (Connect) page when connected to Z30 via 5GHz STA.
///
/// Each capsule shows live camera state and opens a dedicated single-purpose sheet
/// (no cluttered all-in-one drawer, no film-burn clutter, no redundant AI toggles).
class HomeQuickCapsulesBar extends StatefulWidget {
  const HomeQuickCapsulesBar({super.key, required this.staClient});

  final PtpIpClient staClient;

  @override
  State<HomeQuickCapsulesBar> createState() => _HomeQuickCapsulesBarState();
}

class _HomeQuickCapsulesBarState extends State<HomeQuickCapsulesBar> {
  static const _toneLabels = ['SDR', 'HLG', 'N-Log'];
  static const _fnBindShort = ['原厂', '模拟条', '实况', '色调', '人像', '斑马', '星空'];
  static final List<CameraSimProfile> _profiles = CameraSimCodec.createFactoryProfiles();

  bool _loaded = false;
  int _toneMode = 0; // 0=SDR, 1=HLG, 2=N-Log
  int _livePhoto = 0; // 0=OFF, 1=ON
  int _activeCamId = 0; // 0=OFF, 1..32=Cloud, 33..64=LUT
  int _lutSlot = 0; // 0..32
  int _lutStrengthIdx = 0; // 0=100%..9=10%
  int _fn1Bind = 0; // 0..6
  int _fn2Bind = 0; // 0..6
  int _fnSceneW0 = 0;
  int _fnSceneW1 = 0;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void didUpdateWidget(covariant HomeQuickCapsulesBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.staClient != widget.staClient) {
      _refresh();
    }
  }

  Future<void> _refresh() async {
    try {
      final p = await widget.staClient.getCameraParams();
      if (!mounted || p.isEmpty) return;
      setState(() {
        _toneMode = (p['tone_mode'] ?? 0).clamp(0, 2);
        _livePhoto = (p['live_photo'] ?? 0).clamp(0, 1);
        _activeCamId = (p['active_cam_id'] ?? 0).clamp(0, 64);
        _lutSlot = (p['lut_slot'] ?? 0).clamp(0, 32);
        _lutStrengthIdx = (p['lut_strength_idx'] ?? 0).clamp(0, 9);
        _fn1Bind = (p['fn1_bind'] ?? 0).clamp(0, 6);
        _fn2Bind = (p['fn2_bind'] ?? 0).clamp(0, 6);
        _fnSceneW0 = p['fn_scene_word0'] ?? 0;
        _fnSceneW1 = p['fn_scene_word1'] ?? 0;
        _loaded = true;
      });
    } catch (_) {}
  }

  String _camBadgeLabel() {
    if (_activeCamId >= 1 && _activeCamId <= 64) {
      final p = _profiles[_activeCamId - 1];
      return p.isCloud ? '云创 ${p.codeLabel}' : 'LUT ${p.codeLabel}';
    }
    if (_lutSlot > 0) {
      return 'LUT F${_lutSlot.toString().padLeft(2, '0')}';
    }
    return '模拟相机';
  }

  Future<void> _toggleLivePhoto() async {
    final next = _livePhoto == 1 ? 0 : 1;
    setState(() => _livePhoto = next);
    final ok = await widget.staClient.setCameraParam(8, next);
    if (!mounted) return;
    if (!ok) {
      setState(() => _livePhoto = next == 1 ? 0 : 1);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 1),
          content: Text(next == 1 ? '已开启机身实况照片' : '已关闭机身实况照片'),
        ),
      );
    }
  }

  Future<void> _openToneSheet() async {
    final t = IosGlassTokens.of(context);
    final picked = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
          decoration: BoxDecoration(
            color: t.glassFillStrong,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(child: Container(width: 38, height: 4, decoration: BoxDecoration(color: t.inkMuted, borderRadius: BorderRadius.circular(2)))),
              const SizedBox(height: 12),
              Text('视频色调模式', style: TextStyle(color: t.ink, fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text('仅录像模式生效，切回拍照模式自动恢复正常色彩不发灰', style: TextStyle(color: t.inkSecondary, fontSize: 12)),
              const SizedBox(height: 14),
              Row(
                children: [
                  for (var i = 0; i < 3; i++) ...[
                    Expanded(
                      child: IosGlassButton(
                        label: _toneLabels[i],
                        primary: _toneMode == i,
                        expanded: true,
                        onPressed: () => Navigator.of(ctx).pop(i),
                      ),
                    ),
                    if (i < 2) const SizedBox(width: 8),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _toneMode = picked);
    final ok = await widget.staClient.setCameraParam(3, picked);
    if (!mounted) return;
    if (ok && picked > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已设为 ${_toneLabels[picked]}：若已在录像界面，轻拨「拍照↔录像」一次即可立刻激活灰片（切回拍照自动恢复 SDR）'),
          duration: const Duration(seconds: 4),
        ),
      );
    } else if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('切换视频色调失败，请确认相机已同步最新 WL.PATCH')),
      );
    }
  }

  Future<void> _openSimCamSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _SimCameraQuickSheet(
        staClient: widget.staClient,
        initialActiveCamId: _activeCamId,
        initialLutStrengthIdx: _lutStrengthIdx,
        onChanged: (camId, strIdx) {
          if (!mounted) return;
          setState(() {
            _activeCamId = camId;
            _lutStrengthIdx = strIdx;
          });
        },
      ),
    );
    await _refresh();
  }

  Future<void> _openFnBindSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _FnKeyBindSheet(
        staClient: widget.staClient,
        initialFn1: _fn1Bind,
        initialFn2: _fn2Bind,
        initialSceneW0: _fnSceneW0,
        initialSceneW1: _fnSceneW1,
        onChanged: (f1, f2, w0, w1) {
          if (!mounted) return;
          setState(() {
            _fn1Bind = f1;
            _fn2Bind = f2;
            _fnSceneW0 = w0;
            _fnSceneW1 = w1;
          });
        },
      ),
    );
    await _refresh();
  }

  Future<void> _openImenuSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ImenuEditorSheet(staClient: widget.staClient),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final fnActive = _fn1Bind > 0 || _fn2Bind > 0;
    final fnLabel = !fnActive
        ? 'Fn 键'
        : (_fn1Bind > 0 && _fn2Bind > 0
            ? 'Fn ${_fnBindShort[_fn1Bind]}·${_fnBindShort[_fn2Bind]}'
            : 'Fn ${_fnBindShort[_fn1Bind > 0 ? _fn1Bind : _fn2Bind]}');
    final toneActive = _toneMode > 0;
    final liveActive = _livePhoto == 1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Row 1: Prominent Hero Dual Tiles — Video Tone & Live Photo
        Row(
          children: [
            Expanded(
              child: _HeroQuickTile(
                icon: Icons.movie_filter_rounded,
                title: '视频色调',
                value: _loaded ? _toneLabels[_toneMode] : 'SDR',
                subtitle: toneActive ? '仅录像生效' : '标准直出',
                active: toneActive,
                accent: _toneMode == 2 ? const Color(0xFFF59E0B) : t.accent,
                onTap: _openToneSheet,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _HeroQuickTile(
                icon: Icons.motion_photos_on_rounded,
                title: '实况照片',
                value: liveActive ? '已开启' : '已关闭',
                subtitle: liveActive ? '半按录3秒动态' : '点击一键开启',
                active: liveActive,
                accent: t.accent,
                onTap: _toggleLivePhoto,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        // Row 2: 3 Clean Secondary Quick Pills — Sim Cam / Fn / i-Menu 2 Pages
        Row(
          children: [
            Expanded(
              child: _CapsulePill(
                icon: Icons.camera_roll_outlined,
                label: _camBadgeLabel(),
                active: _activeCamId > 0 || _lutSlot > 0,
                accent: t.accent,
                onTap: _openSimCamSheet,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _CapsulePill(
                icon: Icons.touch_app_rounded,
                label: fnLabel,
                active: fnActive,
                accent: t.accent,
                onTap: _openFnBindSheet,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _CapsulePill(
                icon: Icons.grid_view_rounded,
                label: 'i 键两页',
                active: false,
                accent: t.accent,
                onTap: _openImenuSheet,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _HeroQuickTile extends StatelessWidget {
  const _HeroQuickTile({
    required this.icon,
    required this.title,
    required this.value,
    required this.subtitle,
    required this.active,
    required this.accent,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String value;
  final String subtitle;
  final bool active;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          gradient: active
              ? LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    accent.withValues(alpha: 0.28),
                    accent.withValues(alpha: 0.12),
                  ],
                )
              : null,
          color: active ? null : t.glassFillSunken,
          border: Border.all(
            color: active ? accent.withValues(alpha: 0.85) : t.borderTop,
            width: active ? 1.4 : 1.0,
          ),
          boxShadow: active
              ? [BoxShadow(color: accent.withValues(alpha: 0.20), blurRadius: 12, offset: const Offset(0, 4))]
              : null,
        ),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: active ? accent.withValues(alpha: 0.24) : Colors.white.withValues(alpha: 0.06),
              ),
              child: Icon(icon, size: 18, color: active ? accent : t.inkSecondary),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: t.inkSecondary, fontSize: 11, fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: active ? accent : t.inkMuted.withValues(alpha: 0.45),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 1),
                  Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: active ? Colors.white : t.ink,
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: active ? accent.withValues(alpha: 0.9) : t.inkMuted,
                      fontSize: 10,
                    ),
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

class _CapsulePill extends StatelessWidget {
  const _CapsulePill({
    required this.icon,
    required this.label,
    required this.active,
    required this.accent,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
        decoration: BoxDecoration(
          color: active ? accent.withValues(alpha: 0.2) : t.glassFillSunken,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: active ? accent : t.borderTop, width: active ? 1.2 : 1),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 14, color: active ? accent : t.inkSecondary),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: active ? accent : t.ink,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Dedicated Sim-Camera picker sheet (Cloud 32 + LUT 32 + 4 scene groups + Chinese names + 10-step strength).
class _SimCameraQuickSheet extends StatefulWidget {
  const _SimCameraQuickSheet({
    required this.staClient,
    required this.initialActiveCamId,
    required this.initialLutStrengthIdx,
    required this.onChanged,
  });

  final PtpIpClient staClient;
  final int initialActiveCamId;
  final int initialLutStrengthIdx;
  final void Function(int camId, int strIdx) onChanged;

  @override
  State<_SimCameraQuickSheet> createState() => _SimCameraQuickSheetState();
}

class _SimCameraQuickSheetState extends State<_SimCameraQuickSheet> {
  static final List<CameraSimProfile> _profiles = CameraSimCodec.createFactoryProfiles();

  late bool _isLutMode; // false = Cloud (1..32), true = LUT (33..64)
  late int _groupIdx; // 0..3
  late int _activeCamId; // 0..64
  late int _lutStrengthIdx; // 0..9
  bool _applying = false;

  @override
  void initState() {
    super.initState();
    _activeCamId = widget.initialActiveCamId;
    _lutStrengthIdx = widget.initialLutStrengthIdx;
    _isLutMode = _activeCamId >= 33 || _activeCamId == 0;
    if (_activeCamId >= 1 && _activeCamId <= 64) {
      final p = _profiles[_activeCamId - 1];
      _isLutMode = !p.isCloud;
      _groupIdx = p.groupIndex;
    } else {
      _groupIdx = 0;
    }
  }

  Future<void> _selectCam(int camId) async {
    if (_applying) return;
    setState(() {
      _applying = true;
      _activeCamId = camId;
    });
    final ok = await widget.staClient.setCameraParam(9, camId);
    if (camId == 0) {
      await widget.staClient.setCameraParam(1, 0);
    }
    if (!mounted) return;
    setState(() => _applying = false);
    if (ok || camId == 0) {
      widget.onChanged(camId, _lutStrengthIdx);
    } else if (camId >= 33 && camId <= 64) {
      // Fallback for older firmware without param 9: switch LUT slot directly.
      await widget.staClient.setCameraParam(1, camId - 32);
      widget.onChanged(camId, _lutStrengthIdx);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final groups = _isLutMode ? CameraSimConstants.filmGroupLabels : CameraSimConstants.cloudGroupLabels;
    final startIdx = (_isLutMode ? 32 : 0) + _groupIdx * 8;
    final groupItems = _profiles.sublist(startIdx, startIdx + 8);

    return SafeArea(
      child: Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.78),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        decoration: BoxDecoration(
          color: t.glassFillStrong,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(child: Container(width: 38, height: 4, decoration: BoxDecoration(color: t.inkMuted, borderRadius: BorderRadius.circular(2)))),
            const SizedBox(height: 12),
            Row(
              children: [
                Text('模拟相机快切（64 款）', style: TextStyle(color: t.ink, fontSize: 16, fontWeight: FontWeight.w700)),
                const Spacer(),
                if (_applying)
                  SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: t.accent))
                else
                  IosGlassChip(
                    label: '恢复原相机',
                    selected: _activeCamId == 0,
                    onTap: () => _selectCam(0),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: IosGlassButton(
                    label: '云创模拟 (32)',
                    primary: !_isLutMode,
                    compact: true,
                    expanded: true,
                    onPressed: () => setState(() {
                      _isLutMode = false;
                      _groupIdx = 0;
                    }),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: IosGlassButton(
                    label: 'LUT 模拟 (32)',
                    primary: _isLutMode,
                    compact: true,
                    expanded: true,
                    onPressed: () => setState(() {
                      _isLutMode = true;
                      _groupIdx = 0;
                    }),
                  ),
                ),
              ],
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
                itemCount: groupItems.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 2.1,
                ),
                itemBuilder: (_, idx) {
                  final p = groupItems[idx];
                  final camId = p.id + 1;
                  final selected = _activeCamId == camId;
                  return GestureDetector(
                    onTap: () => _selectCam(camId),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                      decoration: BoxDecoration(
                        color: selected ? t.accent.withValues(alpha: 0.22) : t.glassFillSunken,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: selected ? t.accent : t.borderTop, width: selected ? 1.4 : 1),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Row(
                            children: [
                              Text(
                                p.codeLabel,
                                style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: selected ? t.accent : t.inkMuted),
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  p.sceneTag,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 9.5, color: selected ? t.accent : t.inkSecondary),
                                ),
                              ),
                              if (p.aspectIdx > 0) ...[
                                const SizedBox(width: 4),
                                Text(
                                  CameraSimConstants.aspectLabels[p.aspectIdx],
                                  style: TextStyle(fontSize: 9, color: t.accent),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            p.zhTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            if (_activeCamId >= 1 && _activeCamId <= 64) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                decoration: BoxDecoration(
                  color: t.accent.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: t.accent.withValues(alpha: 0.25)),
                ),
                child: Text(
                  '${_profiles[_activeCamId - 1].zhTitle}：${_profiles[_activeCamId - 1].sceneDesc}',
                  style: TextStyle(color: t.ink, fontSize: 11.5, height: 1.35),
                ),
              ),
            ],
            if (_isLutMode) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Text('LUT 浓度 ${(10 - _lutStrengthIdx) * 10}%', style: TextStyle(color: t.inkSecondary, fontSize: 12, fontWeight: FontWeight.w600)),
                  Expanded(
                    child: Slider(
                      value: (10 - _lutStrengthIdx).toDouble(),
                      min: 1,
                      max: 10,
                      divisions: 9,
                      activeColor: t.accent,
                      onChanged: (v) => setState(() => _lutStrengthIdx = (10 - v.round()).clamp(0, 9)),
                      onChangeEnd: (_) {
                        widget.staClient.setCameraParam(2, _lutStrengthIdx);
                        widget.onChanged(_activeCamId, _lutStrengthIdx);
                      },
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Dedicated Fn1 / Fn2 physical button binding sheet (7 modes + human-readable portrait recipe).
class _FnKeyBindSheet extends StatefulWidget {
  const _FnKeyBindSheet({
    required this.staClient,
    required this.initialFn1,
    required this.initialFn2,
    required this.initialSceneW0,
    required this.initialSceneW1,
    required this.onChanged,
  });

  final PtpIpClient staClient;
  final int initialFn1;
  final int initialFn2;
  final int initialSceneW0;
  final int initialSceneW1;
  final void Function(int fn1, int fn2, int w0, int w1) onChanged;

  @override
  State<_FnKeyBindSheet> createState() => _FnKeyBindSheetState();
}

class _FnKeyBindSheetState extends State<_FnKeyBindSheet> {
  static const _fnBindOptions = [
    '原厂/无',
    '模拟相机双排条',
    '实况照片开关',
    '视频色调循环',
    '一键人像',
    '高光斑马线',
    '星空夜景提亮',
  ];
  static final List<CameraSimProfile> _lutProfiles =
      CameraSimCodec.createFactoryProfiles().sublist(CameraSimConstants.filmStart);

  late int _fn1;
  late int _fn2;
  late int _fnLutSlot; // 1..32
  late int _fnStrIdx; // 0..9
  late bool _fnAfEnable;
  late int _fnAfCode;

  @override
  void initState() {
    super.initState();
    _fn1 = widget.initialFn1;
    _fn2 = widget.initialFn2;
    final w0 = widget.initialSceneW0;
    final w1 = widget.initialSceneW1;
    _fnLutSlot = w0 != 0 ? (w0 & 0xFF).clamp(1, 32) : 1;
    _fnStrIdx = w0 != 0 ? ((w0 >> 8) & 0xFF).clamp(0, 9) : 2;
    _fnAfEnable = w0 != 0 ? (((w0 >> 16) & 0xFF) != 0) : true;
    _fnAfCode = w1 != 0 ? ((w1 & 0xFF) * 100 + ((w1 >> 8) & 0xFF)) : 601;
  }

  Future<void> _bind(int btn, int mode) async {
    final paramId = btn == 1 ? 16 : 17;
    final ok = await widget.staClient.setCameraParam(paramId, mode);
    if (!mounted) return;
    if (ok) {
      setState(() {
        if (btn == 1) {
          _fn1 = mode;
        } else {
          _fn2 = mode;
        }
      });
      widget.onChanged(_fn1, _fn2, widget.initialSceneW0, widget.initialSceneW1);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text('已将机身 Fn$btn 键绑定为：${_fnBindOptions[mode]}（已写盘生效）'),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('绑定失败：请确认相机已同步最新 WL.PATCH')),
      );
    }
  }

  Future<void> _savePortraitRecipe() async {
    final w0 = (_fnLutSlot & 0xFF) |
        ((_fnStrIdx & 0xFF) << 8) |
        ((_fnAfEnable ? 1 : 0) << 16) |
        (1 << 24);
    final base = _fnAfCode ~/ 100;
    final sub = _fnAfCode % 100;
    final w1 = (base & 0xFF) | ((sub & 0xFF) << 8) | (1 << 16) | (1 << 24);
    final bd = ByteData(8)
      ..setUint32(0, w0, Endian.little)
      ..setUint32(4, w1, Endian.little);
    final ok = await widget.staClient.setCameraParam(14, w0, extra: bd.buffer.asUint8List());
    if (!mounted) return;
    if (ok) widget.onChanged(_fn1, _fn2, w0, w1);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? '已保存一键人像配方到相机' : '保存失败')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final showPortraitRecipe = _fn1 == 4 || _fn2 == 4;

    return SafeArea(
      child: Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        decoration: BoxDecoration(
          color: t.glassFillStrong,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(child: Container(width: 38, height: 4, decoration: BoxDecoration(color: t.inkMuted, borderRadius: BorderRadius.circular(2)))),
              const SizedBox(height: 12),
              Text('机身实体 Fn1 / Fn2 键绑定', style: TextStyle(color: t.ink, fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text('推荐将 Fn 键绑定「模拟相机双排条」：单击直接弹出云创+LUT 64款双滚轮条，选完按 OK 或半按快门退出', style: TextStyle(color: t.inkSecondary, fontSize: 11.5, height: 1.35)),
              const SizedBox(height: 14),
              Text('Fn1 键', style: TextStyle(color: t.ink, fontSize: 13, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < _fnBindOptions.length; i++)
                    IosGlassChip(
                      label: _fnBindOptions[i],
                      selected: _fn1 == i,
                      onTap: () => _bind(1, i),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              Text('Fn2 键', style: TextStyle(color: t.ink, fontSize: 13, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < _fnBindOptions.length; i++)
                    IosGlassChip(
                      label: _fnBindOptions[i],
                      selected: _fn2 == i,
                      onTap: () => _bind(2, i),
                    ),
                ],
              ),
              if (showPortraitRecipe) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: t.glassFillSunken,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: t.borderTop),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('一键人像配方设置', style: TextStyle(color: t.ink, fontSize: 13.5, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<int>(
                        initialValue: _fnLutSlot.clamp(1, 32),
                        decoration: const InputDecoration(
                          labelText: '人像 LUT 预设',
                          isDense: true,
                        ),
                        items: [
                          for (final p in _lutProfiles)
                            DropdownMenuItem(
                              value: p.lutSlot,
                              child: Text('${p.codeLabel} ${p.zhTitle} (${p.name})', style: const TextStyle(fontSize: 13)),
                            ),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _fnLutSlot = v);
                        },
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Text('人像 LUT 浓度 ${(10 - _fnStrIdx) * 10}%', style: TextStyle(color: t.inkSecondary, fontSize: 12)),
                          Expanded(
                            child: Slider(
                              value: (10 - _fnStrIdx).toDouble(),
                              min: 1,
                              max: 10,
                              divisions: 9,
                              activeColor: t.accent,
                              onChanged: (v) => setState(() => _fnStrIdx = (10 - v.round()).clamp(0, 9)),
                            ),
                          ),
                        ],
                      ),
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text('同步切换至人物自动区域 AF', style: TextStyle(color: t.ink, fontSize: 12.5)),
                        value: _fnAfEnable,
                        onChanged: (v) => setState(() => _fnAfEnable = v ?? true),
                      ),
                      const SizedBox(height: 6),
                      SizedBox(
                        width: double.infinity,
                        child: IosGlassButton(
                          label: '保存一键人像配方到相机',
                          primary: true,
                          expanded: true,
                          onPressed: _savePortraitRecipe,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Backward-compatible wrapper alias if any caller opens the sheet directly.
class CameraQuickTuneSheet extends StatelessWidget {
  const CameraQuickTuneSheet({super.key, required this.staClient});
  final PtpIpClient staClient;

  @override
  Widget build(BuildContext context) => _SimCameraQuickSheet(
        staClient: staClient,
        initialActiveCamId: 0,
        initialLutStrengthIdx: 0,
        onChanged: (_, __) {},
      );
}
