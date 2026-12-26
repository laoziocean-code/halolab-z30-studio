import 'package:flutter/material.dart';

import '../core/studio_state.dart';
import '../widgets/ios_liquid_glass.dart';

/// Mobile "更多" hub consolidating shutter sound, firmware update, appearance mode, and logs.
class MorePage extends StatelessWidget {
  const MorePage({
    super.key,
    required this.state,
    required this.onOpenShutter,
    required this.onOpenFirmware,
    required this.onOpenLogs,
  });

  final StudioState state;
  final VoidCallback onOpenShutter;
  final VoidCallback onOpenFirmware;
  final VoidCallback onOpenLogs;

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final caps = state.cameraCaps;
    final tag = caps?['tag']?.toString();
    final kinds = (caps?['kinds'] as List?)?.join(',') ?? '';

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
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(11),
                        color: (state.mobileLightMode ? const Color(0xFFF5A623) : const Color(0xFF7B8FF7))
                            .withValues(alpha: 0.16),
                      ),
                      child: Icon(
                        state.mobileLightMode ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
                        size: 19,
                        color: state.mobileLightMode ? const Color(0xFFF5A623) : const Color(0xFF7B8FF7),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            state.mobileLightMode ? '浅色玻璃模式' : '深色暗房模式',
                            style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: t.ink),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '点击切换白天 / 夜间界面外观',
                            style: TextStyle(fontSize: 11.5, color: t.inkSecondary),
                          ),
                        ],
                      ),
                    ),
                    Switch.adaptive(
                      value: state.mobileLightMode,
                      activeColor: t.accent,
                      onChanged: (_) => state.toggleMobileLightMode(),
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
      ],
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
