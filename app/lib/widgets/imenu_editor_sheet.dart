import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:z30_ptpip/z30_ptpip.dart';

import '../core/camera_sim.dart';
import 'ios_liquid_glass.dart';

/// Metadata for a Nikon Z30 photo i-menu item (stock 0x00..0x31 or HaloLab extension 0x50..0x5A).
class ImenuItemMeta {
  const ImenuItemMeta(this.code, this.shortLabel, this.fullLabel, {this.isExt = false});

  final int code;
  final String shortLabel;
  final String fullLabel;
  final bool isExt;
}

class ImenuCatalog {
  static const List<ImenuItemMeta> extensions = [
    ImenuItemMeta(0x59, 'LUT模拟', 'LUT 模拟相机 (32款)', isExt: true),
    ImenuItemMeta(0x57, '云创相机', '云创模拟相机 (32款)', isExt: true),
    ImenuItemMeta(0x5A, '实况照片', '实况照片 (Live Photo)', isExt: true),
    ImenuItemMeta(0x58, '姿势框', '人像姿势框 (30槽)', isExt: true),
    ImenuItemMeta(0x50, '画幅裁切', '拍照画幅裁切 (XPAN等)', isExt: true),
    ImenuItemMeta(0x51, '胶片颗粒', '胶片颗粒 (4档)', isExt: true),
    ImenuItemMeta(0x54, '柔焦黑柔', '柔焦 / 黑柔滤镜', isExt: true),
    ImenuItemMeta(0x55, '人像美肤', '机内人像美肤', isExt: true),
    ImenuItemMeta(0x53, '日期水印', '日期/胶片水印', isExt: true),
    ImenuItemMeta(0x52, 'LUT槽', 'Photo LUT 独立槽', isExt: true),
    ImenuItemMeta(0x56, '云创槽', '云创色彩独立槽', isExt: true),
  ];

  static const List<ImenuItemMeta> stockItems = [
    ImenuItemMeta(0x07, '优化校准', '设定优化校准'),
    ImenuItemMeta(0x15, '图像品质', '图像品质 (RAW/JPG)'),
    ImenuItemMeta(0x16, '图像尺寸', '图像尺寸 (L/M/S)'),
    ImenuItemMeta(0x0B, '白平衡', '白平衡 (WB)'),
    ImenuItemMeta(0x18, '对焦模式', '对焦模式 (AF-S/AF-C)'),
    ImenuItemMeta(0x24, 'AF区域', 'AF 区域模式'),
    ImenuItemMeta(0x1F, '测光模式', '测光模式'),
    ImenuItemMeta(0x06, '镜头减震', '光学减震 (VR)'),
    ImenuItemMeta(0x00, '释放模式', '释放模式 (单拍/连拍)'),
    ImenuItemMeta(0x19, 'ISO设置', 'ISO 感光度设定'),
    ImenuItemMeta(0x13, 'D-Lighting', '动态 D-Lighting'),
    ImenuItemMeta(0x1B, '静音拍摄', '静音摄影'),
    ImenuItemMeta(0x0E, '闪光模式', '闪光模式'),
    ImenuItemMeta(0x0D, '闪光补偿', '闪光补偿'),
    ImenuItemMeta(0x0F, '自动包围', '自动包围曝光'),
    ImenuItemMeta(0x01, 'Wi-Fi', 'Wi-Fi 连接'),
    ImenuItemMeta(0x23, '曝光补偿', '曝光补偿'),
    ImenuItemMeta(0x03, '蓝牙', '蓝牙连接'),
    ImenuItemMeta(0x1D, '定时自拍', '自拍定时'),
    ImenuItemMeta(0x11, '曝光延迟', '曝光延迟模式'),
    ImenuItemMeta(0x21, '快门类型', '电子前帘/机械快门'),
    ImenuItemMeta(0x20, '屏幕亮度', '显示屏亮度'),
    ImenuItemMeta(0x08, '长曝降噪', '长时间曝光降噪'),
    ImenuItemMeta(0x0C, '高ISO降噪', '高 ISO 降噪'),
    ImenuItemMeta(0x09, '防闪烁', '减少闪烁拍摄'),
    ImenuItemMeta(0x1A, '取景效果', '应用设置到即时取景'),
    ImenuItemMeta(0x22, '峰值对焦', '峰值加亮显示'),
    ImenuItemMeta(0x1E, '双曝光', '多重曝光'),
    ImenuItemMeta(0x05, 'HDR合成', 'HDR 叠加'),
    ImenuItemMeta(0x04, '间隔拍摄', '间隔定时拍摄'),
    ImenuItemMeta(0x26, '评级', '照片评级'),
    ImenuItemMeta(0x31, '旋转画面', '竖拍信息'),
  ];

  static final Map<int, ImenuItemMeta> _byCode = {
    for (final m in extensions) m.code: m,
    for (final m in stockItems) m.code: m,
  };

  static ImenuItemMeta describe(int code) {
    return _byCode[code] ??
        ImenuItemMeta(
          code,
          code >= 0x50 ? '扩展 ${code.toRadixString(16)}' : '原厂 ${code.toRadixString(16)}',
          '功能码 0x${code.toRadixString(16).toUpperCase().padLeft(2, '0')}',
          isExt: code >= 0x50,
        );
  }

  /// 3 curated one-tap control styles combining Fn1/Fn2 + 2-page i-menu.
  static const List<
      ({
        String name,
        String tag,
        String desc,
        int fn1,
        int fn2,
        List<int> p1Overrides,
        List<int> p2Codes,
      })> controlStyles = [
    (
      name: '街头快手',
      tag: 'Fn1双排 · Fn2实况',
      desc: 'Fn1 秒呼模拟相机双排条，Fn2 开关实况，第 1 页底排直出扫街常用项',
      fn1: 1,
      fn2: 2,
      p1Overrides: [0, 0, 0, 0, 0, 0, 0x59, 0x57, 0x5A, 0x50, 0x51, 0x55],
      p2Codes: [0x58, 0x54, 0x53, 0x52, 0x56, 0x1B, 0x15, 0x0B, 0x18, 0x24, 0x1F, 0x22],
    ),
    (
      name: '人像直出',
      tag: 'Fn1人像 · Fn2模拟',
      desc: 'Fn1 一键人像配方 + 人物 AF，Fn2 切模拟条，美肤/姿势框/柔焦置前',
      fn1: 4,
      fn2: 1,
      p1Overrides: [0, 0, 0, 0, 0, 0, 0x58, 0x55, 0x54, 0x59, 0x57, 0x5A],
      p2Codes: [0x50, 0x51, 0x53, 0x52, 0x56, 0x1B, 0x15, 0x0B, 0x18, 0x24, 0x1F, 0x22],
    ),
    (
      name: '视频创作',
      tag: 'Fn1色调 · Fn2斑马',
      desc: 'Fn1 循环 SDR/HLG/N-Log，Fn2 开关斑马线，i 键配峰值对焦与柔焦',
      fn1: 3,
      fn2: 5,
      p1Overrides: [0, 0, 0, 0, 0, 0, 0x59, 0x57, 0x54, 0x55, 0x22, 0],
      p2Codes: [0x5A, 0x58, 0x50, 0x51, 0x53, 0x52, 0x56, 0x1A, 0x1B, 0x06, 0x0B, 0x18],
    ),
  ];
}

/// Full liquid-glass "机身操控工坊" sheet combining Fn1/Fn2 bindings & 2-page i-menu layout.
class CameraControlsWorkshopSheet extends StatefulWidget {
  const CameraControlsWorkshopSheet({
    super.key,
    required this.staClient,
    this.initialTab = 0, // 0 = 实体键 Fn1/Fn2, 1 = i 菜单两页
    this.initialFn1 = 0,
    this.initialFn2 = 0,
    this.initialSceneW0 = 0,
    this.initialSceneW1 = 0,
    this.onFnChanged,
  });

  final PtpIpClient staClient;
  final int initialTab;
  final int initialFn1;
  final int initialFn2;
  final int initialSceneW0;
  final int initialSceneW1;
  final void Function(int fn1, int fn2, int w0, int w1)? onFnChanged;

  @override
  State<CameraControlsWorkshopSheet> createState() => _CameraControlsWorkshopSheetState();
}

class _CameraControlsWorkshopSheetState extends State<CameraControlsWorkshopSheet> {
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

  late int _tab; // 0 = Fn keys, 1 = i-Menu 2 pages
  int _imenuPage = 1; // 0 = Page 1, 1 = Page 2
  bool _loadingParams = true;
  bool _loadingImenu = true;
  bool _savingImenu = false;
  bool _savingRecipe = false;
  String? _imenuError;

  // Fn state
  late int _fn1;
  late int _fn2;
  late int _fnLutSlot;
  late int _fnStrIdx;
  late bool _fnAfEnable;
  late int _fnAfCode;
  late int _sceneW0;
  late int _sceneW1;

  // i-Menu state
  List<int> _p1Stock = [0x07, 0x15, 0x16, 0x0B, 0x18, 0x24, 0x1F, 0x06, 0x00, 0x19, 0x13, 0x1B];
  List<int> _p1Ov = List.filled(12, 0);
  List<int> _p2 = [0x59, 0x57, 0x5A, 0x58, 0x50, 0x51, 0x54, 0x55, 0x53, 0x52, 0x56, 0x1B];

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab.clamp(0, 1);
    _fn1 = widget.initialFn1;
    _fn2 = widget.initialFn2;
    _sceneW0 = widget.initialSceneW0;
    _sceneW1 = widget.initialSceneW1;
    _decodePortraitRecipe(_sceneW0, _sceneW1);
    _loadAll();
  }

  void _decodePortraitRecipe(int w0, int w1) {
    _fnLutSlot = w0 != 0 ? (w0 & 0xFF).clamp(1, 32) : 1;
    _fnStrIdx = w0 != 0 ? ((w0 >> 8) & 0xFF).clamp(0, 9) : 2;
    _fnAfEnable = w0 != 0 ? (((w0 >> 16) & 0xFF) != 0) : true;
    final rawBase = w1 & 0xFF;
    final rawSub = (w1 >> 8) & 0xFF;
    final validAf = (rawBase == 6 || rawBase == 4) && rawSub <= 2;
    _fnAfCode = (w1 != 0 && validAf) ? (rawBase * 100 + rawSub) : 601;
  }

  Future<void> _loadAll() async {
    await Future.wait([_loadParams(), _loadImenu()]);
  }

  Future<void> _loadParams() async {
    setState(() => _loadingParams = true);
    try {
      final p = await widget.staClient.getCameraParams();
      if (!mounted) return;
      if (p.isNotEmpty) {
        setState(() {
          _fn1 = (p['fn1_bind'] ?? _fn1).clamp(0, 6);
          _fn2 = (p['fn2_bind'] ?? _fn2).clamp(0, 6);
          _sceneW0 = p['fn_scene_word0'] ?? _sceneW0;
          _sceneW1 = p['fn_scene_word1'] ?? _sceneW1;
          _decodePortraitRecipe(_sceneW0, _sceneW1);
        });
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingParams = false);
    }
  }

  Future<void> _loadImenu() async {
    setState(() {
      _loadingImenu = true;
      _imenuError = null;
    });
    try {
      final res = await widget.staClient.getImenuLayout();
      if (!mounted) return;
      if (res == null) {
        setState(() {
          _loadingImenu = false;
          _imenuError = '当前固件暂未支持机内 i 键读取（请升级至最新 WL.PATCH）';
        });
        return;
      }
      setState(() {
        _p1Stock = List<int>.from(res.page1Stock);
        _p1Ov = List<int>.from(res.page1Overrides);
        _p2 = List<int>.from(res.page2Codes);
        _loadingImenu = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadingImenu = false;
          _imenuError = '读取机内 i 键失败：$e';
        });
      }
    }
  }

  Future<void> _applyStylePreset(
    ({
      String name,
      String tag,
      String desc,
      int fn1,
      int fn2,
      List<int> p1Overrides,
      List<int> p2Codes,
    }) style,
  ) async {
    setState(() {
      _fn1 = style.fn1;
      _fn2 = style.fn2;
      _p1Ov = List<int>.from(style.p1Overrides);
      _p2 = List<int>.from(style.p2Codes);
    });
    final ok1 = await widget.staClient.setCameraParam(16, style.fn1);
    final ok2 = await widget.staClient.setCameraParam(17, style.fn2);
    if (!mounted) return;
    widget.onFnChanged?.call(_fn1, _fn2, _sceneW0, _sceneW1);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 3),
        content: Text(
          ok1 && ok2
              ? '已套用「${style.name}」：Fn1/Fn2 已实时生效；切至「i 菜单两页」点底部按钮同步网格'
              : '已预览「${style.name}」：请检查相机连接后重试写入',
        ),
      ),
    );
  }

  Future<void> _bindFn(int btn, int mode) async {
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
      widget.onFnChanged?.call(_fn1, _fn2, _sceneW0, _sceneW1);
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

  Future<void> _pickPortraitLut() async {
    final t = IosGlassTokens.of(context);
    final picked = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SafeArea(
        child: Container(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.72),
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
              Text('选择一键人像 LUT 预设', style: TextStyle(color: t.ink, fontSize: 15.5, fontWeight: FontWeight.w700)),
              const SizedBox(height: 10),
              Flexible(
                child: GridView.builder(
                  shrinkWrap: true,
                  itemCount: _lutProfiles.length,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 2.35,
                  ),
                  itemBuilder: (_, idx) {
                    final p = _lutProfiles[idx];
                    final selected = _fnLutSlot == p.lutSlot;
                    return GestureDetector(
                      onTap: () => Navigator.of(ctx).pop(p.lutSlot),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: selected ? t.accent.withValues(alpha: 0.22) : t.glassFillSunken,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: selected ? t.accent : t.borderTop, width: selected ? 1.3 : 1.0),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              p.codeLabel,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: selected ? t.accent : t.inkMuted,
                              ),
                            ),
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
            ],
          ),
        ),
      ),
    );
    if (picked != null && mounted) {
      setState(() => _fnLutSlot = picked);
    }
  }

  Future<void> _savePortraitRecipe() async {
    if (_savingRecipe) return;
    setState(() => _savingRecipe = true);
    final w0 = (_fnLutSlot & 0xFF) |
        ((_fnStrIdx & 0xFF) << 8) |
        ((_fnAfEnable ? 1 : 0) << 16) |
        (1 << 24);
    final rawBase = _fnAfCode ~/ 100;
    final rawSub = _fnAfCode % 100;
    final safeAfCode = ((rawBase == 6 || rawBase == 4) && rawSub <= 2) ? _fnAfCode : 601;
    _fnAfCode = safeAfCode;
    final base = safeAfCode ~/ 100;
    final sub = safeAfCode % 100;
    final w1 = (base & 0xFF) | ((sub & 0xFF) << 8) | (1 << 16) | (1 << 24);
    final bd = ByteData(8)
      ..setUint32(0, w0, Endian.little)
      ..setUint32(4, w1, Endian.little);
    final ok = await widget.staClient.setCameraParam(14, w0, extra: bd.buffer.asUint8List());
    if (!mounted) return;
    setState(() => _savingRecipe = false);
    if (ok) {
      _sceneW0 = w0;
      _sceneW1 = w1;
      widget.onFnChanged?.call(_fn1, _fn2, w0, w1);
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? '已保存一键人像配方到相机' : '保存失败')),
    );
  }

  Future<void> _saveImenuToCamera() async {
    if (_savingImenu) return;
    setState(() {
      _savingImenu = true;
      _imenuError = null;
    });
    try {
      final ok = await widget.staClient.setImenuLayout(
        page1Stock: _p1Stock,
        page1Overrides: _p1Ov,
        page2Codes: _p2,
      );
      if (!mounted) return;
      setState(() => _savingImenu = false);
      if (ok) {
        Navigator.of(context).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已同步 i 键两页布局到相机，按机身 i 键立即生效！')),
        );
      } else {
        setState(() => _imenuError = '相机返回保存失败，请确认固件为最新补丁');
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _savingImenu = false;
          _imenuError = '同步失败：$e';
        });
      }
    }
  }

  Future<void> _pickCellItem(int cellIndex) async {
    final t = IosGlassTokens.of(context);
    final isPage1 = _imenuPage == 0;
    final currentCode = isPage1
        ? (_p1Ov[cellIndex] != 0 ? _p1Ov[cellIndex] : _p1Stock[cellIndex])
        : _p2[cellIndex];

    final chosen = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.72,
        minChildSize: 0.45,
        maxChildSize: 0.90,
        expand: false,
        builder: (_, sc) => Container(
          decoration: BoxDecoration(
            color: t.glassFillStrong,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(width: 38, height: 4, decoration: BoxDecoration(color: t.inkMuted, borderRadius: BorderRadius.circular(2))),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: Row(
                  children: [
                    Text(
                      '第 ${isPage1 ? 1 : 2} 页 · 第 ${cellIndex + 1} 格',
                      style: TextStyle(color: t.ink, fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                    const Spacer(),
                    if (isPage1 && _p1Ov[cellIndex] != 0)
                      IosGlassChip(
                        label: '恢复原厂项',
                        selected: false,
                        onTap: () => Navigator.of(ctx).pop(-1),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  controller: sc,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                  children: [
                    Text('HaloLab 专属扩展功能', style: TextStyle(color: t.accent, fontSize: 12, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final m in ImenuCatalog.extensions)
                          IosGlassChip(
                            label: m.fullLabel,
                            selected: currentCode == m.code,
                            onTap: () => Navigator.of(ctx).pop(m.code),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text('尼康原厂快捷功能', style: TextStyle(color: t.inkSecondary, fontSize: 12, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final m in ImenuCatalog.stockItems)
                          IosGlassChip(
                            label: m.fullLabel,
                            selected: currentCode == m.code,
                            onTap: () => Navigator.of(ctx).pop(m.code),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    setState(() {
      if (isPage1) {
        if (chosen == -1) {
          _p1Ov[cellIndex] = 0;
        } else if (chosen >= 0x50) {
          _p1Ov[cellIndex] = chosen;
        } else {
          _p1Ov[cellIndex] = 0;
          _p1Stock[cellIndex] = chosen;
        }
      } else {
        _p2[cellIndex] = chosen;
      }
    });
  }

  Widget _buildFnTab(IosGlassTokens t) {
    final showPortraitRecipe = _fn1 == 4 || _fn2 == 4;
    final activeLut = _lutProfiles.firstWhere(
      (p) => p.lutSlot == _fnLutSlot.clamp(1, 32),
      orElse: () => _lutProfiles.first,
    );

    if (_loadingParams) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 32),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IosGlassSurface(
          radius: 18,
          padding: const EdgeInsets.all(13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.looks_one_rounded, size: 17, color: t.accent),
                  const SizedBox(width: 6),
                  Text('机身 Fn1 键', style: TextStyle(color: t.ink, fontSize: 13.5, fontWeight: FontWeight.w700)),
                  const Spacer(),
                  Text(_fnBindOptions[_fn1], style: TextStyle(color: t.accent, fontSize: 11.5, fontWeight: FontWeight.w600)),
                ],
              ),
              const SizedBox(height: 9),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < _fnBindOptions.length; i++)
                    IosGlassChip(
                      label: _fnBindOptions[i],
                      selected: _fn1 == i,
                      onTap: () => _bindFn(1, i),
                    ),
                ],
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
                  Icon(Icons.looks_two_rounded, size: 17, color: t.accent),
                  const SizedBox(width: 6),
                  Text('机身 Fn2 键', style: TextStyle(color: t.ink, fontSize: 13.5, fontWeight: FontWeight.w700)),
                  const Spacer(),
                  Text(_fnBindOptions[_fn2], style: TextStyle(color: t.accent, fontSize: 11.5, fontWeight: FontWeight.w600)),
                ],
              ),
              const SizedBox(height: 9),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < _fnBindOptions.length; i++)
                    IosGlassChip(
                      label: _fnBindOptions[i],
                      selected: _fn2 == i,
                      onTap: () => _bindFn(2, i),
                    ),
                ],
              ),
            ],
          ),
        ),
        if (showPortraitRecipe) ...[
          const SizedBox(height: 12),
          IosGlassSurface(
            radius: 18,
            highlight: true,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('一键人像配方设置', style: TextStyle(color: t.ink, fontSize: 13.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 10),
                GestureDetector(
                  onTap: _pickPortraitLut,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                    decoration: BoxDecoration(
                      color: t.glassFillSunken,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: t.borderTop),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.camera_roll_outlined, size: 17, color: t.accent),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('人像 LUT 预设', style: TextStyle(color: t.inkSecondary, fontSize: 10.5)),
                              Text(
                                '${activeLut.codeLabel} ${activeLut.zhTitle} (${activeLut.name})',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: t.ink, fontSize: 12.5, fontWeight: FontWeight.w600),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.expand_more_rounded, size: 20, color: t.inkMuted),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Text(
                      '人像 LUT 浓度',
                      style: TextStyle(color: t.inkSecondary, fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                    const Spacer(),
                    Text(
                      '${(10 - _fnStrIdx) * 10}%',
                      style: TextStyle(color: t.accent, fontSize: 12.5, fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                IosGlassSlider(
                  value: (10 - _fnStrIdx).toDouble(),
                  min: 1,
                  max: 10,
                  divisions: 9,
                  activeColor: t.accent,
                  onChanged: (v) => setState(() => _fnStrIdx = (10 - v.round()).clamp(0, 9)),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('同步切换至人物自动区域 AF', style: TextStyle(color: t.ink, fontSize: 12.5, fontWeight: FontWeight.w600)),
                          Text('触发一键人像时自动锁人眼对焦', style: TextStyle(color: t.inkMuted, fontSize: 10.5)),
                        ],
                      ),
                    ),
                    IosGlassToggle(
                      value: _fnAfEnable,
                      onChanged: (v) => setState(() => _fnAfEnable = v),
                    ),
                  ],
                ),
                if (_fnAfEnable) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      IosGlassChip(
                        label: '自动区域 · 人物 (601)',
                        selected: _fnAfCode == 601,
                        onTap: () => setState(() => _fnAfCode = 601),
                      ),
                      IosGlassChip(
                        label: '宽区域 L · 人物 (401)',
                        selected: _fnAfCode == 401,
                        onTap: () => setState(() => _fnAfCode = 401),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: IosGlassButton(
                    label: '保存一键人像配方到相机',
                    icon: Icons.check_circle_outline_rounded,
                    primary: true,
                    loading: _savingRecipe,
                    expanded: true,
                    onPressed: _savingRecipe ? null : _savePortraitRecipe,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildImenuTab(IosGlassTokens t) {
    if (_loadingImenu) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 32),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IosGlassSegmentedControl<int>(
          value: _imenuPage,
          items: const [
            (value: 0, label: '第 1 页 (原厂+覆写)', icon: Icons.grid_view_rounded),
            (value: 1, label: '第 2 页 (扩展专属)', icon: Icons.layers_rounded),
          ],
          onChanged: (v) => setState(() => _imenuPage = v),
        ),
        const SizedBox(height: 12),
        if (_imenuError != null)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: t.warn.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(_imenuError!, style: TextStyle(color: t.warn, fontSize: 11.5)),
          ),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.30),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: t.borderTop),
          ),
          child: GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: 12,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 4,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 1.45,
            ),
            itemBuilder: (_, idx) {
              final code = _imenuPage == 0
                  ? (_p1Ov[idx] != 0 ? _p1Ov[idx] : _p1Stock[idx])
                  : _p2[idx];
              final meta = ImenuCatalog.describe(code);
              final isOv = _imenuPage == 0 && _p1Ov[idx] != 0;
              return GestureDetector(
                onTap: () => _pickCellItem(idx),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                  decoration: BoxDecoration(
                    color: meta.isExt ? t.accent.withValues(alpha: 0.18) : t.glassFillSunken,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: meta.isExt ? t.accent.withValues(alpha: 0.65) : t.borderTop,
                    ),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        meta.shortLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: meta.isExt ? t.accent : t.ink,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        isOv ? '覆写#${idx + 1}' : '#${idx + 1}',
                        style: TextStyle(color: t.inkMuted, fontSize: 9.5),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          child: IosGlassButton(
            label: '同步两页到相机并生效',
            icon: Icons.check_circle_outline_rounded,
            primary: true,
            loading: _savingImenu,
            expanded: true,
            onPressed: _savingImenu ? null : _saveImenuToCamera,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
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
                        Text('机身操控工坊', style: TextStyle(color: t.ink, fontSize: 17, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        Text('全液态玻璃定制实体 Fn 键与机内 i 菜单两页', style: TextStyle(color: t.inkSecondary, fontSize: 11.5)),
                      ],
                    ),
                  ),
                  IosGlassIconButton(
                    icon: Icons.refresh_rounded,
                    size: 32,
                    tooltip: '重新读取相机',
                    onTap: _loadAll,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text('一键推荐键位流派', style: TextStyle(color: t.inkSecondary, fontSize: 11.5, fontWeight: FontWeight.w600)),
              const SizedBox(height: 7),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final style in ImenuCatalog.controlStyles) ...[
                      GestureDetector(
                        onTap: () => _applyStylePreset(style),
                        child: Container(
                          width: 158,
                          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                          decoration: BoxDecoration(
                            color: t.accent.withValues(alpha: 0.11),
                            borderRadius: BorderRadius.circular(15),
                            border: Border.all(color: t.accent.withValues(alpha: 0.34)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(Icons.auto_awesome_rounded, size: 13, color: t.accent),
                                  const SizedBox(width: 4),
                                  Text(
                                    style.name,
                                    style: TextStyle(color: t.ink, fontSize: 12.5, fontWeight: FontWeight.w700),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 3),
                              Text(
                                style.tag,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: t.accent, fontSize: 10.5, fontWeight: FontWeight.w600),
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
              const SizedBox(height: 13),
              IosGlassSegmentedControl<int>(
                value: _tab,
                items: const [
                  (value: 0, label: '实体键 Fn1/Fn2', icon: Icons.touch_app_rounded),
                  (value: 1, label: 'i 菜单两页', icon: Icons.grid_view_rounded),
                ],
                onChanged: (v) => setState(() => _tab = v),
              ),
              const SizedBox(height: 13),
              if (_tab == 0) _buildFnTab(t) else _buildImenuTab(t),
            ],
          ),
        ),
      ),
    );
  }
}

/// Backward-compatible wrapper opening the Workshop straight on the i-menu tab.
class ImenuEditorSheet extends StatelessWidget {
  const ImenuEditorSheet({super.key, required this.staClient});

  final PtpIpClient staClient;

  @override
  Widget build(BuildContext context) => CameraControlsWorkshopSheet(
        staClient: staClient,
        initialTab: 1,
      );
}
