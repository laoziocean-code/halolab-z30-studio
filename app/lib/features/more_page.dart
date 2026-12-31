import 'package:flutter/material.dart';

import '../core/android_platform.dart';
import '../core/studio_state.dart';
import '../core/theme.dart';
import '../widgets/ios_liquid_glass.dart';

/// Mobile "更多" hub consolidating shutter sound, firmware update, appearance mode, and logs.
class MorePage extends StatelessWidget {
  const MorePage({
    super.key,
    required this.state,
    required this.onOpenShutter,
    required this.onOpenFirmware,
    required this.onOpenLogs,
    this.onOpenControlsWorkshop,
  });

  final StudioState state;
  final VoidCallback onOpenShutter;
  final VoidCallback onOpenFirmware;
  final VoidCallback onOpenLogs;
  final VoidCallback? onOpenControlsWorkshop;

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final caps = state.cameraCaps;
    final tag = caps?['tag']?.toString();
    final kinds = (caps?['kinds'] as List?)?.join(',') ?? '';
    final isResolvedLight = state.resolvedIsLight(MediaQuery.platformBrightnessOf(context));
    final themeSubtitle = switch (state.themePref) {
      HaloThemePref.system => '跟随系统（当前${isResolvedLight ? '浅色' : '深色'}）',
      HaloThemePref.light => '浅色玻璃模式',
      HaloThemePref.dark => '深色暗房模式',
    };
    final themeIcon = switch (state.themePref) {
      HaloThemePref.system => Icons.brightness_auto_rounded,
      HaloThemePref.light => Icons.light_mode_rounded,
      HaloThemePref.dark => Icons.dark_mode_rounded,
    };
    final themeAccent = switch (state.themePref) {
      HaloThemePref.system => t.accent,
      HaloThemePref.light => const Color(0xFFF5A623),
      HaloThemePref.dark => const Color(0xFF7B8FF7),
    };

    return ListView(
      padding: iosPageScrollPadding(context),
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      children: [
        // Camera connection & capability summary
        IosGlassSurface(
          radius: 24,
          padding: const EdgeInsets.all(16),
          highlight: state.isWifiConnected,
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  color: (state.isWifiConnected ? t.ok : t.inkMuted).withValues(alpha: 0.16),
                ),
                child: Icon(
                  state.isWifiConnected ? Icons.wifi_tethering_rounded : Icons.wifi_off_rounded,
                  color: state.isWifiConnected ? t.ok : t.inkMuted,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      state.isWifiConnected ? '已连接 Nikon Z30' : '未连接相机',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      state.isWifiConnected
                          ? (caps != null
                              ? '固件 ${tag ?? '已就绪'}${kinds.isNotEmpty ? ' · 通道 [$kinds]' : ''}'
                              : '已连 Wi-Fi（未检测到 0x9F80 无线扩展）')
                          : '点击前往「监看」页连接 Z30 热点',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: t.inkSecondary, height: 1.35),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Tools group: Shutter sound & Firmware update
        IosGlassSurface(
          radius: 24,
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: [
              if (onOpenControlsWorkshop != null) ...[
                _MoreMenuRow(
                  icon: Icons.tune_rounded,
                  iconColor: const Color(0xFFF5A623),
                  title: '机身操控工坊',
                  subtitle: 'Fn1/Fn2 实体键绑定与机内 i 菜单两页可视化定制',
                  onTap: onOpenControlsWorkshop!,
                ),
                Divider(height: 1, indent: 64, endIndent: 16, color: t.borderBottom),
              ],
              _MoreMenuRow(
                icon: Icons.graphic_eq_rounded,
                iconColor: t.accent,
                title: '快门音效',
                subtitle: '内置机械快门预设、自定义音频裁剪与 Wi-Fi 推送',
                onTap: onOpenShutter,
              ),
              Divider(height: 1, indent: 64, endIndent: 16, color: t.borderBottom),
              _MoreMenuRow(
                icon: Icons.system_update_alt_rounded,
                iconColor: const Color(0xFF4F9CF9),
                title: '固件更新',
                subtitle: '校验并无线热更 WL.PATCH 或写入 EG209020.BIN',
                onTap: onOpenFirmware,
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Preferences & diagnostics group
        IosGlassSurface(
          radius: 24,
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(11),
                            color: themeAccent.withValues(alpha: 0.16),
                          ),
                          child: Icon(themeIcon, size: 19, color: themeAccent),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '界面外观',
                                style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: t.ink),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                themeSubtitle,
                                style: TextStyle(fontSize: 11.5, color: t.inkSecondary),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        color: t.isLight
                            ? const Color(0x140F172A)
                            : const Color(0x1AFFFFFF),
                        border: Border.all(color: t.borderBottom, width: 0.8),
                      ),
                      child: Row(
                        children: [
                          for (final (pref, label, icon) in const [
                            (HaloThemePref.system, '跟随系统', Icons.brightness_auto_rounded),
                            (HaloThemePref.light, '浅色', Icons.light_mode_rounded),
                            (HaloThemePref.dark, '深色', Icons.dark_mode_rounded),
                          ])
                            Expanded(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => state.setThemePref(pref),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 180),
                                  padding: const EdgeInsets.symmetric(vertical: 8),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(11),
                                    color: state.themePref == pref
                                        ? (t.isLight ? Colors.white : const Color(0xFF283244))
                                        : Colors.transparent,
                                    boxShadow: state.themePref == pref
                                        ? [
                                            BoxShadow(
                                              color: Colors.black.withValues(alpha: t.isLight ? 0.08 : 0.28),
                                              blurRadius: 8,
                                              offset: const Offset(0, 2),
                                            ),
                                          ]
                                        : null,
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                        icon,
                                        size: 14,
                                        color: state.themePref == pref ? t.accent : t.inkSecondary,
                                      ),
                                      const SizedBox(width: 4),
                                      Flexible(
                                        child: Text(
                                          label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: state.themePref == pref
                                                ? FontWeight.w600
                                                : FontWeight.w500,
                                            color: state.themePref == pref ? t.ink : t.inkSecondary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '强调色 · ${state.accentPref.label}',
                          style: TextStyle(fontSize: 12, color: t.inkSecondary, fontWeight: FontWeight.w500),
                        ),
                        Row(
                          children: [
                            for (final (pref, swatch) in const [
                              (HaloAccentPref.teal, Color(0xFF28D6C8)),
                              (HaloAccentPref.imperialGold, Color(0xFFF5C428)),
                              (HaloAccentPref.neonRed, Color(0xFFFF5A67)),
                              (HaloAccentPref.kodakBlue, Color(0xFF4CA3FF)),
                            ])
                              Padding(
                                padding: const EdgeInsets.only(left: 8),
                                child: GestureDetector(
                                  onTap: () => state.setAccentPref(pref),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 180),
                                    width: 24,
                                    height: 24,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: swatch,
                                      border: Border.all(
                                        color: state.accentPref == pref ? Colors.white : Colors.transparent,
                                        width: 2.2,
                                      ),
                                      boxShadow: state.accentPref == pref
                                          ? [BoxShadow(color: swatch.withValues(alpha: 0.5), blurRadius: 8)]
                                          : null,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Divider(height: 1, indent: 64, endIndent: 16, color: t.borderBottom),
              _MoreMenuRow(
                icon: Icons.terminal_rounded,
                iconColor: t.inkSecondary,
                title: '运行日志',
                subtitle: state.logs.isEmpty ? '暂无记录' : '共 ${state.logs.length} 条 · 点击查看详情',
                onTap: onOpenLogs,
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        IosGlassSurface(
          radius: 24,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('HaloLab Z30 开源生态', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: t.ink)),
              const SizedBox(height: 3),
              Text(
                '如果 HaloLab 让你的 Z30 更好用，欢迎去 GitHub 点一颗 Star ⭐',
                style: TextStyle(fontSize: 11.5, color: t.inkSecondary),
              ),
              const SizedBox(height: 10),
              _MoreMenuRow(
                icon: Icons.code_rounded,
                iconColor: t.accent,
                title: 'Studio App 仓库',
                subtitle: 'github.com/laoziocean-code/halolab-z30-studio',
                onTap: () => AndroidPlatformBridge.openUrl('https://github.com/laoziocean-code/halolab-z30-studio'),
              ),
              Divider(height: 1, indent: 64, endIndent: 16, color: t.borderBottom),
              _MoreMenuRow(
                icon: Icons.memory_rounded,
                iconColor: t.accent,
                title: 'HaloLab 固件仓库（非官方衍生）',
                subtitle: 'github.com/laoziocean-code/HaloLab-Z30',
                onTap: () => AndroidPlatformBridge.openUrl('https://github.com/laoziocean-code/HaloLab-Z30'),
              ),
              Divider(height: 1, indent: 64, endIndent: 16, color: t.borderBottom),
              _MoreMenuRow(
                icon: Icons.hub_outlined,
                iconColor: t.accent,
                title: '上游底座 Wonder Lantern Z30',
                subtitle: 'github.com/WonderLantern/wonder-lantern-z30',
                onTap: () => AndroidPlatformBridge.openUrl('https://github.com/WonderLantern/wonder-lantern-z30'),
              ),
              Divider(height: 1, indent: 64, endIndent: 16, color: t.borderBottom),
              _MoreMenuRow(
                icon: Icons.coffee_rounded,
                iconColor: const Color(0xFFF5B74F),
                title: '请作者喝杯咖啡（自愿赞赏）',
                subtitle: '感谢支持持续维护与实机测试',
                onTap: () => _showSponsorDialog(context, t),
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _showSponsorDialog(BuildContext context, IosGlassTokens t) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: t.glassFillStrong,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('感谢支持 HaloLab Z30', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink)),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image.asset('assets/sponsor/wechat_pay.png', fit: BoxFit.contain),
                        ),
                        const SizedBox(height: 6),
                        Text('微信赞赏', style: TextStyle(fontSize: 11.5, color: t.inkSecondary)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image.asset('assets/sponsor/alipay.jpg', fit: BoxFit.contain),
                        ),
                        const SizedBox(height: 6),
                        Text('支付宝', style: TextStyle(fontSize: 11.5, color: t.inkSecondary)),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text('关闭', style: TextStyle(color: t.accent)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MoreMenuRow extends StatelessWidget {
  const _MoreMenuRow({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(11),
                color: iconColor.withValues(alpha: 0.15),
              ),
              child: Icon(icon, size: 19, color: iconColor),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: t.ink),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: t.inkSecondary),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, size: 20, color: t.inkMuted),
          ],
        ),
      ),
    );
  }
}
