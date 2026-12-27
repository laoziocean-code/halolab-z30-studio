import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../core/theme.dart';

/// Kept for compatibility with `main.dart` startup warm-up.
class LiquidGlassShaderCache {
  static FragmentProgram? _program;
  static FragmentProgram? get program => _program;
  static Future<void> warmUp() async {}
}

/// Ultra-clean neutral dark canvas (Linear / Raycast aesthetic) with barely perceptible
/// ambient depth — keeps focus 100% on typography, photos, and precision controls.
class HaloAmbientBackdrop extends StatelessWidget {
  const HaloAmbientBackdrop({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: HaloColors.canvas,
      child: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0.65, -0.85),
                    radius: 1.35,
                    colors: [
                      (HaloColors.isLight ? Color(0xFFD6F0EE) : Color(0xFF1A2226))
                          .withValues(alpha: HaloColors.isLight ? 0.35 : 0.42),
                      HaloColors.canvas.withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned.fill(child: child),
        ],
      ),
    );
  }
}

/// Precision matte dark panel (default) OR subtle frosted overlay bar (`frosted: true`
/// for floating toolbars & pills hovering over imagery/canvas).
class LiquidGlassPanel extends StatefulWidget {
  const LiquidGlassPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.radius = 12,
    this.blur = 20,
    this.highlight = false,
    this.interactive = true,
    this.frosted = false,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final double blur;
  final bool highlight;
  final bool interactive;
  final bool frosted;

  @override
  State<LiquidGlassPanel> createState() => _LiquidGlassPanelState();
}

class _LiquidGlassPanelState extends State<LiquidGlassPanel> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final br = BorderRadius.circular(widget.radius);
    final borderColor = widget.highlight
        ? HaloColors.teal.withValues(alpha: _hovered ? 0.58 : 0.42)
        : (_hovered && widget.interactive ? HaloColors.hairlineStrong : HaloColors.hairline);

    final inner = Container(
      padding: widget.padding,
      decoration: BoxDecoration(
        borderRadius: br,
        color: widget.frosted
            ? (HaloColors.isLight ? Color(0xDDF8F9FB) : Color(0xCC181A1F))
            : HaloColors.surface,
        border: Border.all(color: borderColor, width: 1.0),
        boxShadow: widget.frosted
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: HaloColors.isLight ? 0.10 : 0.45),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                ),
              ]
            : (HaloColors.isLight
                ? [
                    BoxShadow(
                      color: const Color(0xFF0F172A).withValues(alpha: 0.03),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : const []),
      ),
      child: widget.child,
    );

    final content = widget.frosted
        ? ClipRRect(
            borderRadius: br,
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: widget.blur, sigmaY: widget.blur),
              child: inner,
            ),
          )
        : inner;

    if (!widget.interactive) return content;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: HaloMotion.silky,
        decoration: BoxDecoration(borderRadius: br),
        child: content,
      ),
    );
  }
}

/// Real SpringSimulation tactile press wrapper.
class SpringPress extends StatefulWidget {
  const SpringPress({
    super.key,
    required this.child,
    this.onTap,
    this.pressedScale = 0.968,
  });

  final Widget child;
  final VoidCallback? onTap;
  final double pressedScale;

  @override
  State<SpringPress> createState() => _SpringPressState();
}

class _SpringPressState extends State<SpringPress>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController.unbounded(vsync: this, value: 1.0);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _springTo(double target) {
    final sim = SpringSimulation(HaloMotion.crispSpring, _ctrl.value, target, 0.0);
    _ctrl.animateWith(sim);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => _springTo(widget.pressedScale) : null,
        onTapCancel: enabled ? () => _springTo(1.0) : null,
        onTapUp: enabled ? (_) => _springTo(1.0) : null,
        onTap: enabled ? widget.onTap : null,
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (_, child) => Transform.scale(scale: _ctrl.value, child: child),
          child: widget.child,
        ),
      ),
    );
  }
}

/// Crisp subtle staggered entrance animation.
class StaggerReveal extends StatefulWidget {
  const StaggerReveal({
    super.key,
    required this.child,
    this.index = 0,
    this.delayMs = 40,
  });

  final Widget child;
  final int index;
  final int delayMs;

  @override
  State<StaggerReveal> createState() => _StaggerRevealState();
}

class _StaggerRevealState extends State<StaggerReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;
  Timer? _delayTimer;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 360),
    );
    final curved = CurvedAnimation(parent: _ctrl, curve: HaloMotion.silky);
    _opacity = curved;
    _slide = Tween<Offset>(begin: const Offset(0, 0.022), end: Offset.zero).animate(curved);
    _delayTimer = Timer(Duration(milliseconds: widget.index * widget.delayMs), () {
      if (mounted) _ctrl.forward();
    });
  }

  @override
  void dispose() {
    _delayTimer?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _opacity,
      child: SlideTransition(position: _slide, child: widget.child),
    );
  }
}

/// Linear / Raycast precision button — crisp 8px radius, subtle top highlight, zero glow.
class GlassButton extends StatefulWidget {
  const GlassButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.primary = false,
    this.danger = false,
    this.loading = false,
    this.compact = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool primary;
  final bool danger;
  final bool loading;
  final bool compact;

  @override
  State<GlassButton> createState() => _GlassButtonState();
}

class _GlassButtonState extends State<GlassButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null && !widget.loading;
    final fg = !enabled
        ? HaloColors.inkMuted
        : widget.primary
            ? HaloColors.onPrimary
            : widget.danger
                ? HaloColors.danger
                : HaloColors.ink;

    final pad = widget.compact
        ? const EdgeInsets.symmetric(horizontal: 11, vertical: 6)
        : const EdgeInsets.symmetric(horizontal: 14, vertical: 8);

    final Color bg;
    final Color border;
    if (!enabled) {
      bg = HaloColors.surfaceSunken;
      border = HaloColors.hairline;
    } else if (widget.primary) {
      bg = HaloColors.isLight
          ? (_hovered ? const Color(0xFF0F766E) : const Color(0xFF0D9488))
          : (_hovered ? Color(0xFF43E2D6) : HaloColors.tealBright);
      border = HaloColors.isLight
          ? (_hovered ? const Color(0xFF115E59) : const Color(0xFF0F766E))
          : (_hovered ? const Color(0xFF6CF0E6) : const Color(0xFF33CBC0));
    } else if (widget.danger) {
      bg = HaloColors.danger.withValues(alpha: _hovered ? 0.16 : 0.08);
      border = HaloColors.danger.withValues(alpha: 0.34);
    } else {
      bg = _hovered ? HaloColors.surfaceHover : HaloColors.surface;
      border = HaloColors.hairlineStrong;
    }

    return SpringPress(
      onTap: enabled ? widget.onPressed : null,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          curve: HaloMotion.silky,
          padding: pad,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: bg,
            border: Border.all(color: border, width: 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.loading) ...[
                SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(strokeWidth: 1.8, color: fg),
                ),
                const SizedBox(width: 7),
              ] else if (widget.icon != null) ...[
                Icon(widget.icon, size: widget.compact ? 14 : 15, color: fg),
                const SizedBox(width: 6),
              ],
              Text(
                widget.label,
                style: TextStyle(
                  fontSize: widget.compact ? 12 : 12.5,
                  fontWeight: widget.primary ? FontWeight.w600 : FontWeight.w500,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Precision segmented toggle pill.
class GlassCapsule extends StatelessWidget {
  const GlassCapsule({
    super.key,
    required this.label,
    this.icon,
    this.selected = false,
    this.accent,
    this.onTap,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
  });

  final String label;
  final IconData? icon;
  final bool selected;
  final Color? accent;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final c = accent ?? HaloColors.tealBright;
    return SpringPress(
      onTap: onTap,
      pressedScale: 0.96,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        curve: HaloMotion.silky,
        padding: padding,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(7),
          color: selected ? c.withValues(alpha: 0.14) : HaloColors.surfaceSunken,
          border: Border.all(
            color: selected ? c.withValues(alpha: 0.48) : HaloColors.hairline,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 13, color: selected ? c : HaloColors.inkSecondary),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: selected ? c : HaloColors.inkSecondary,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Minimal inline status pill (Linear style).
class GlassBadge extends StatelessWidget {
  const GlassBadge({
    super.key,
    required this.label,
    this.color,
    this.dot = false,
  });

  final String label;
  final Color? color;
  final bool dot;

  @override
  Widget build(BuildContext context) {
    final baseColor = color ?? HaloColors.inkSecondary;
    final c = baseColor == HaloColors.inkMuted ? HaloColors.inkSecondary : baseColor;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        color: c.withValues(alpha: 0.10),
        border: Border.all(color: c.withValues(alpha: 0.24)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dot) ...[
            Container(
              width: 5.5,
              height: 5.5,
              decoration: BoxDecoration(shape: BoxShape.circle, color: c),
            ),
            const SizedBox(width: 5.5),
          ],
          Text(
            label,
            style: TextStyle(color: c, fontSize: 11, fontWeight: FontWeight.w500),
          ),
        ],
      ),
    );
  }
}

/// Tight, architectural page header (Linear / Raycast hierarchy).
class HaloPageHeader extends StatelessWidget {
  const HaloPageHeader({
    super.key,
    required this.eyebrow,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  final String eyebrow;
  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final titleCol = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          eyebrow,
          style: TextStyle(
            fontSize: 10.5,
            fontFamily: 'JetBrainsMono',
            fontWeight: FontWeight.w500,
            letterSpacing: 1.0,
            color: HaloColors.inkMuted,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          title,
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.3,
            height: 1.2,
            color: HaloColors.ink,
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 4),
          Text(
            subtitle!,
            style: TextStyle(fontSize: 12.5, color: HaloColors.inkSecondary),
          ),
        ],
      ],
    );

    if (trailing == null) return titleCol;
    return LayoutBuilder(
      builder: (_, box) {
        // Stack vertically on narrow viewports so trailing buttons never crush the title into 1-char columns.
        if (box.maxWidth < 680) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              titleCol,
              const SizedBox(height: 12),
              trailing!,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(child: titleCol),
            const SizedBox(width: 16),
            trailing!,
          ],
        );
      },
    );
  }
}
