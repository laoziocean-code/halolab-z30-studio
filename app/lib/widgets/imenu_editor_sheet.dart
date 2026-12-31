import 'package:flutter/material.dart';
import 'package:z30_ptpip/z30_ptpip.dart';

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

  /// 3 curated one-tap presets for Nikon Z30 + HaloLab 2-page i-menu.
  static const List<({String name, String desc, List<int> p1Overrides, List<int> p2Codes})> presets = [
    (
      name: '全能日常推荐',
      desc: '第1页保留原厂高频，第2页集齐全部 HaloLab 热门功能',
      p1Overrides: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
      p2Codes: [0x59, 0x57, 0x5A, 0x58, 0x50, 0x51, 0x54, 0x55, 0x53, 0x52, 0x56, 0x1B],
    ),
    (
      name: '扫街人像直出',
      desc: 'LUT/云创/实况/姿势框直接放第1页底排，按 i 键秒调不翻页',
      p1Overrides: [0, 0, 0, 0, 0, 0, 0x59, 0x57, 0x5A, 0x58, 0x50, 0x55],
      p2Codes: [0x51, 0x54, 0x53, 0x52, 0x56, 0x1B, 0x15, 0x0B, 0x18, 0x24, 0x1F, 0x22],
    ),
    (
      name: '视频创作推荐',
      desc: '第1页放 LUT/柔焦/美肤快速切，第2页配峰值对焦与降噪',
      p1Overrides: [0, 0, 0, 0, 0, 0, 0x59, 0x57, 0x54, 0x55, 0x58, 0],
      p2Codes: [0x5A, 0x50, 0x51, 0x53, 0x52, 0x56, 0x22, 0x1A, 0x1B, 0x06, 0x0B, 0x18],
    ),
  ];
}

/// Visual 2-page x 12-cell (6x2) Nikon Z30 photo i-menu customizer sheet.
class ImenuEditorSheet extends StatefulWidget {
  const ImenuEditorSheet({super.key, required this.staClient});

  final PtpIpClient staClient;

  @override
  State<ImenuEditorSheet> createState() => _ImenuEditorSheetState();
}

class _ImenuEditorSheetState extends State<ImenuEditorSheet> {
  bool _loading = true;
  bool _saving = false;
  int _page = 1; // 0 = Page 1, 1 = Page 2 (default to Page 2 where HaloLab lives)
  String? _error;
  List<int> _p1Stock = [0x07, 0x15, 0x16, 0x0B, 0x18, 0x24, 0x1F, 0x06, 0x00, 0x19, 0x13, 0x1B];
  List<int> _p1Ov = List.filled(12, 0);
  List<int> _p2 = [0x59, 0x57, 0x5A, 0x58, 0x50, 0x51, 0x54, 0x55, 0x53, 0x52, 0x56, 0x1B];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.staClient.getImenuLayout();
      if (!mounted) return;
      if (res == null) {
        setState(() {
          _loading = false;
          _error = '当前固件尚未同步 v19 补丁，暂无法读取机内 i 键（请先更新卡内 WL.PATCH）';
        });
        return;
      }
      setState(() {
        _p1Stock = List<int>.from(res.page1Stock);
        _p1Ov = List<int>.from(res.page1Overrides);
        _p2 = List<int>.from(res.page2Codes);
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '读取机内 i 键失败：$e';
        });
      }
    }
  }

  Future<void> _saveToCamera() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final ok = await widget.staClient.setImenuLayout(
        page1Stock: _p1Stock,
        page1Overrides: _p1Ov,
        page2Codes: _p2,
      );
      if (!mounted) return;
      setState(() => _saving = false);
      if (ok) {
        Navigator.of(context).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已同步 i 键两页布局到相机，按机身 i 键立即生效！')),
        );
      } else {
        setState(() => _error = '相机返回保存失败，请确认固件为最新 v19 补丁');
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '同步失败：$e';
        });
      }
    }
  }

  Future<void> _pickCellItem(int cellIndex) async {
    final t = IosGlassTokens.of(context);
    final isPage1 = _page == 0;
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
                      TextButton(
                        onPressed: () => Navigator.of(ctx).pop(-1),
                        child: Text('恢复原厂项', style: TextStyle(color: t.accent, fontSize: 12.5)),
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

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    return SafeArea(
      child: Container(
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
              Center(child: Container(width: 38, height: 4, decoration: BoxDecoration(color: t.inkMuted, borderRadius: BorderRadius.circular(2)))),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('机内 i 键两页自定义', style: TextStyle(color: t.ink, fontSize: 16.5, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        Text('模拟机身 6×2 网格，点击任意格子更换功能，改完立即生效', style: TextStyle(color: t.inkSecondary, fontSize: 11.5)),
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
              // One-tap recommended presets
              Text('一键推荐方案', style: TextStyle(color: t.inkSecondary, fontSize: 12, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final pr in ImenuCatalog.presets) ...[
                      GestureDetector(
                        onTap: () {
                          setState(() {
                            _p1Ov = List<int>.from(pr.p1Overrides);
                            _p2 = List<int>.from(pr.p2Codes);
                          });
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(duration: const Duration(seconds: 2), content: Text('已预览「${pr.name}」：${pr.desc}，点底部按钮同步生效')),
                          );
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                          decoration: BoxDecoration(
                            color: t.accent.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: t.accent.withValues(alpha: 0.35)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.auto_awesome_rounded, size: 13, color: t.accent),
                              const SizedBox(width: 5),
                              Text(pr.name, style: TextStyle(color: t.ink, fontSize: 12, fontWeight: FontWeight.w600)),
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
              // Page 1 / Page 2 switch
              IosGlassSegmentedControl<int>(
                value: _page,
                items: const [
                  (value: 0, label: '第 1 页 (原厂+覆写)', icon: Icons.grid_view_rounded),
                  (value: 1, label: '第 2 页 (扩展专属)', icon: Icons.layers_rounded),
                ],
                onChanged: (v) => setState(() => _page = v),
              ),
              const SizedBox(height: 12),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Center(child: CircularProgressIndicator()),
                )
              else ...[
                if (_error != null) ...[
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: t.warn.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(_error!, style: TextStyle(color: t.warn, fontSize: 11.5)),
                  ),
                ],
                // Simulated Z30 6x2 i-menu grid (2 rows x 6 cols, matching camera LCD)
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.32),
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
                      final code = _page == 0
                          ? (_p1Ov[idx] != 0 ? _p1Ov[idx] : _p1Stock[idx])
                          : _p2[idx];
                      final meta = ImenuCatalog.describe(code);
                      final isOv = _page == 0 && _p1Ov[idx] != 0;
                      return GestureDetector(
                        onTap: () => _pickCellItem(idx),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                          decoration: BoxDecoration(
                            color: meta.isExt
                                ? t.accent.withValues(alpha: 0.18)
                                : t.glassFillSunken,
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
                                style: TextStyle(
                                  color: t.inkMuted,
                                  fontSize: 9.5,
                                ),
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
                    loading: _saving,
                    expanded: true,
                    onPressed: _saving ? null : _saveToCamera,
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
