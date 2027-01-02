import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../core/studio_platform.dart';
import '../core/theme.dart';

/// Integrated hairline top bar with drag area, breadcrumb, and crisp Windows controls.
/// On macOS, native traffic-light buttons sit in the sidebar top-left, so Windows
/// right-hand chrome buttons are omitted.
class FramelessTitleStrip extends StatelessWidget {
  const FramelessTitleStrip({
    super.key,
    this.leading,
    this.trailing,
  });

  final Widget? leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final showWinControls = !StudioPlatform.isMacOS;
    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: HaloColors.canvas,
        border: Border(
          bottom: BorderSide(color: HaloColors.hairline, width: 1),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: DragToMoveArea(
              child: Container(
                color: Colors.transparent,
                alignment: Alignment.centerLeft,
                padding: EdgeInsets.only(left: 24, right: showWinControls ? 12 : 20),
                child: Row(
                  children: [
                    if (leading != null) leading!,
                    const Spacer(),
                    if (trailing != null) trailing!,
                  ],
                ),
              ),
            ),
          ),
          if (showWinControls) ...[
            _WinCtrlBtn(
              tooltip: '最小化',
              icon: Icons.remove_rounded,
              onTap: () => windowManager.minimize(),
            ),
            _WinCtrlBtn(
              tooltip: '最大化 / 还原',
              icon: Icons.crop_square_rounded,
              iconSize: 13,
              onTap: () async {
                if (await windowManager.isMaximized()) {
                  await windowManager.unmaximize();
                } else {
                  await windowManager.maximize();
                }
              },
            ),
            _WinCtrlBtn(
              tooltip: '关闭',
              icon: Icons.close_rounded,
              isClose: true,
              onTap: () => windowManager.close(),
            ),
            const SizedBox(width: 6),
          ],
        ],
      ),
    );
  }
}

class _WinCtrlBtn extends StatefulWidget {
  const _WinCtrlBtn({
    required this.tooltip,
    required this.icon,
    required this.onTap,
    this.isClose = false,
    this.iconSize = 15.5,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;
  final bool isClose;
  final double iconSize;

  @override
  State<_WinCtrlBtn> createState() => _WinCtrlBtnState();
}

class _WinCtrlBtnState extends State<_WinCtrlBtn> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final fg = _hovered
        ? (widget.isClose ? Colors.white : HaloColors.ink)
        : HaloColors.inkMuted;
    final bg = _hovered
        ? (widget.isClose ? HaloColors.danger : HaloColors.surfaceHover)
        : Colors.transparent;

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 36,
            height: 28,
            margin: const EdgeInsets.only(left: 2),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Icon(widget.icon, size: widget.iconSize, color: fg),
          ),
        ),
      ),
    );
  }
}
