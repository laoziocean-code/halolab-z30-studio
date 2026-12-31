import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import '../core/theme.dart';

/// Shared mobile breakpoint check so Windows desktop (>=820px) remains untouched
/// while Android and narrow mobile layouts render the iOS 26 Liquid Glass companion UI.
bool isMobileIosLayout(BuildContext context) =>
    Platform.isAndroid || MediaQuery.sizeOf(context).width < 820;

/// Reserved top/bottom scroll insets for mobile pages floating beneath the frosted
/// iOS top bar and floating Liquid Glass pill tab bar.
EdgeInsets iosPageScrollPadding(BuildContext context, {double extraBottom = 104}) {
  final pad = MediaQuery.paddingOf(context);
  return EdgeInsets.fromLTRB(16, pad.top + 64, 16, pad.bottom + extraBottom);
}

/// True iOS 26 Liquid Glass semantic palette supporting both Dark Darkroom & Light Daylight modes.
class IosGlassTokens {
  const IosGlassTokens({
    required this.isLight,
    required this.canvasBg,
    required this.orbPrimary,
    required this.orbSecondary,
    required this.orbWarm,
    required this.glassFill,
    required this.glassFillStrong,
    required this.glassFillSunken,
    required this.borderTop,
    required this.borderBottom,
    required this.borderAccent,
    required this.specularSheen,
    required this.shadowColor,
    required this.accent,
    required this.accentBright,
    required this.accentBg,
    required this.ink,
    required this.inkSecondary,
    required this.inkMuted,
    required this.ok,
    required this.warn,
    required this.danger,
  });

  final bool isLight;
  final Color canvasBg;
  final Color orbPrimary;
  final Color orbSecondary;
  final Color orbWarm;
  final Color glassFill;
  final Color glassFillStrong;
  final Color glassFillSunken;
  final Color borderTop;
  final Color borderBottom;
  final Color borderAccent;
  final Color specularSheen;
  final Color shadowColor;
  final Color accent;
  final Color accentBright;
  final Color accentBg;
  final Color ink;
  final Color inkSecondary;
  final Color inkMuted;
  final Color ok;
  final Color warn;
  final Color danger;

  static const dark = IosGlassTokens(
    isLight: false,
    canvasBg: Color(0xFF070A10),
    orbPrimary: Color(0xFF0D4E56),
    orbSecondary: Color(0xFF15325C),
    orbWarm: Color(0xFF3E2A1E),
    glassFill: Color(0x9E171D28),
    glassFillStrong: Color(0xCC1B2230),
    glassFillSunken: Color(0x990B0F17),
    borderTop: Color(0x42FFFFFF),
    borderBottom: Color(0x14FFFFFF),
    borderAccent: Color(0x8838E0D4),
    specularSheen: Color(0x1EFFFFFF),
    shadowColor: Color(0x73000000),
    accent: Color(0xFF28D6C8),
    accentBright: Color(0xFF4CF0E3),
    accentBg: Color(0x2E28D6C8),
    ink: Color(0xFFF5F8FC),
    inkSecondary: Color(0xFFA7B3C4),
    inkMuted: Color(0xFF727F92),
    ok: Color(0xFF34D399),
    warn: Color(0xFFF5B74F),
    danger: Color(0xFFFF6B7A),
  );

  static const light = IosGlassTokens(
    isLight: true,
    canvasBg: Color(0xFFEEF3F9),
    orbPrimary: Color(0xFFB3ECE7),
    orbSecondary: Color(0xFFC5DEFF),
    orbWarm: Color(0xFFF6E3CE),
    glassFill: Color(0xB8FFFFFF),
    glassFillStrong: Color(0xDCFFFFFF),
    glassFillSunken: Color(0x80DDE6F2),
    borderTop: Color(0xF0FFFFFF),
    borderBottom: Color(0x280F172A),
    borderAccent: Color(0x990A9E96),
    specularSheen: Color(0x99FFFFFF),
    shadowColor: Color(0x1F0F1C2E),
    accent: Color(0xFF0A9E96),
    accentBright: Color(0xFF06837C),
    accentBg: Color(0x1F0A9E96),
    ink: Color(0xFF0F172A),
    inkSecondary: Color(0xFF475569),
    inkMuted: Color(0xFF7B8798),
    ok: Color(0xFF0E9F6E),
    warn: Color(0xFFD97706),
    danger: Color(0xFFE11D48),
  );

  static IosGlassTokens of(BuildContext context) {
    final isLight = Theme.of(context).brightness == Brightness.light;
    final pref = HaloColors.accentPref;
    final base = isLight ? light : dark;
    final (accent, bright, orb) = switch ((isLight, pref)) {
      (false, HaloAccentPref.teal) => (const Color(0xFF28D6C8), const Color(0xFF4CF0E3), const Color(0xFF0D4E56)),
      (true, HaloAccentPref.teal) => (const Color(0xFF0A9E96), const Color(0xFF06837C), const Color(0xFFB3ECE7)),
      (false, HaloAccentPref.imperialGold) => (const Color(0xFFF5C428), const Color(0xFFFFD95E), const Color(0xFF4F3D0E)),
      (true, HaloAccentPref.imperialGold) => (const Color(0xFFB78103), const Color(0xFF8F6300), const Color(0xFFF7E4A6)),
      (false, HaloAccentPref.neonRed) => (const Color(0xFFFF5A67), const Color(0xFFFF858F), const Color(0xFF521820)),
      (true, HaloAccentPref.neonRed) => (const Color(0xFFD92638), const Color(0xFFB31929), const Color(0xFFFAC5CB)),
      (false, HaloAccentPref.kodakBlue) => (const Color(0xFF4CA3FF), const Color(0xFF7CC0FF), const Color(0xFF13345C)),
      (true, HaloAccentPref.kodakBlue) => (const Color(0xFF005FCC), const Color(0xFF00499E), const Color(0xFFBDD9FC)),
    };
    return IosGlassTokens(
      isLight: base.isLight,
      canvasBg: base.canvasBg,
      orbPrimary: orb,
      orbSecondary: base.orbSecondary,
      orbWarm: base.orbWarm,
      glassFill: base.glassFill,
      glassFillStrong: base.glassFillStrong,
      glassFillSunken: base.glassFillSunken,
      borderTop: base.borderTop,
      borderBottom: base.borderBottom,
      borderAccent: accent.withValues(alpha: isLight ? 0.6 : 0.55),
      specularSheen: base.specularSheen,
      shadowColor: base.shadowColor,
      accent: accent,
      accentBright: bright,
      accentBg: accent.withValues(alpha: isLight ? 0.12 : 0.18),
      ink: base.ink,
      inkSecondary: base.inkSecondary,
      inkMuted: base.inkMuted,
      ok: base.ok,
      warn: base.warn,
      danger: base.danger,
    );
  }
}

/// Physics constants tuned to iOS 26 nonlinear spring feel (snappy with organic overshoot).
class IosSpringPhysics {
  static const press = SpringDescription(mass: 1.0, stiffness: 520.0, damping: 27.0);
  static const tabBubble = SpringDescription(mass: 1.0, stiffness: 360.0, damping: 24.0);
  static const segment = SpringDescription(mass: 1.0, stiffness: 420.0, damping: 26.0);
  static const Curve smoothOut = Cubic(0.22, 1.0, 0.36, 1.0);
}

/// Soft ambient optical canvas behind frosted Liquid Glass cards.
class IosAmbientCanvas extends StatelessWidget {
  const IosAmbientCanvas({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 360),
      curve: IosSpringPhysics.smoothOut,
      color: t.canvasBg,
      child: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: Stack(
                children: [
                  Positioned(
                    top: -110,
                    right: -80,
                    child: _SoftGlowOrb(
                      size: 320,
                      color: t.orbPrimary.withValues(alpha: t.isLight ? 0.65 : 0.42),
                    ),
                  ),
                  Positioned(
                    top: 220,
                    left: -120,
                    child: _SoftGlowOrb(
                      size: 300,
                      color: t.orbSecondary.withValues(alpha: t.isLight ? 0.58 : 0.38),
                    ),
                  ),
                  Positioned(
                    bottom: -90,
                    right: -60,
                    child: _SoftGlowOrb(
                      size: 280,
                      color: t.orbWarm.withValues(alpha: t.isLight ? 0.55 : 0.30),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Positioned.fill(child: child),
        ],
      ),
    );
  }
}

class _SoftGlowOrb extends StatelessWidget {
  const _SoftGlowOrb({required this.size, required this.color});
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [color, color.withValues(alpha: 0.0)],
        ),
      ),
    );
  }
}

/// Real frosted Liquid Glass surface with backdrop blur, top specular sheen, and Fresnel rim.
class IosGlassSurface extends StatelessWidget {
  const IosGlassSurface({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.radius = 22,
    this.blur = 22,
    this.highlight = false,
    this.strong = false,
    this.tint,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final double blur;
  final bool highlight;
  final bool strong;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final br = BorderRadius.circular(radius);
    final fill = tint ?? (strong ? t.glassFillStrong : t.glassFill);

    return Container(
      decoration: BoxDecoration(
        borderRadius: br,
        boxShadow: [
          BoxShadow(
            color: t.shadowColor,
            blurRadius: t.isLight ? 22 : 28,
            spreadRadius: -4,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: br,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: CustomPaint(
            foregroundPainter: _LiquidRimPainter(
              radius: radius,
              topColor: highlight ? t.borderAccent : t.borderTop,
              bottomColor: highlight ? t.accent.withValues(alpha: 0.25) : t.borderBottom,
              strokeWidth: highlight ? 1.25 : 1.0,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: br,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color.alphaBlend(t.specularSheen, fill),
                    fill,
                  ],
                  stops: const [0.0, 0.42],
                ),
              ),
              child: Padding(padding: padding, child: child),
            ),
          ),
        ),
      ),
    );
  }
}

class _LiquidRimPainter extends CustomPainter {
  const _LiquidRimPainter({
    required this.radius,
    required this.topColor,
    required this.bottomColor,
    required this.strokeWidth,
  });

  final double radius;
  final Color topColor;
  final Color bottomColor;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect.deflate(strokeWidth * 0.5), Radius.circular(radius));
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [topColor, bottomColor, topColor.withValues(alpha: topColor.a * 0.55)],
        stops: const [0.0, 0.55, 1.0],
      ).createShader(rect);
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(covariant _LiquidRimPainter old) =>
      old.radius != radius ||
      old.topColor != topColor ||
      old.bottomColor != bottomColor ||
      old.strokeWidth != strokeWidth;
}

/// Nonlinear spring tap wrapper with subtle organic overshoot and iOS haptic feedback.
class IosSpringTap extends StatefulWidget {
  const IosSpringTap({
    super.key,
    required this.child,
    this.onTap,
    this.pressedScale = 0.945,
    this.haptic = true,
  });

  final Widget child;
  final VoidCallback? onTap;
  final double pressedScale;
  final bool haptic;

  @override
  State<IosSpringTap> createState() => _IosSpringTapState();
}

class _IosSpringTapState extends State<IosSpringTap> with SingleTickerProviderStateMixin {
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

  void _animateTo(double target, {double velocity = 0.0}) {
    final sim = SpringSimulation(IosSpringPhysics.press, _ctrl.value, target, velocity);
    _ctrl.animateWith(sim);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: enabled ? (_) => _animateTo(widget.pressedScale) : null,
      onTapCancel: enabled ? () => _animateTo(1.0) : null,
      onTapUp: enabled
          ? (_) {
              _animateTo(1.0, velocity: 1.8);
              if (widget.haptic) HapticFeedback.lightImpact();
              widget.onTap?.call();
            }
          : null,
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (_, child) => Transform.scale(scale: _ctrl.value, child: child),
        child: widget.child,
      ),
    );
  }
}

/// iOS pill button with Liquid Glass styling & spring press.
class IosGlassButton extends StatelessWidget {
  const IosGlassButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.primary = false,
    this.danger = false,
    this.loading = false,
    this.compact = false,
    this.expanded = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool primary;
  final bool danger;
  final bool loading;
  final bool compact;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final enabled = onPressed != null && !loading;

    final Color bg;
    final Color border;
    final Color fg;
    if (!enabled) {
      bg = t.glassFillSunken;
      border = t.borderBottom;
      fg = t.inkMuted;
    } else if (primary) {
      bg = t.accent;
      border = t.accentBright;
      fg = t.isLight ? Colors.white : const Color(0xFF041716);
    } else if (danger) {
      bg = t.danger.withValues(alpha: t.isLight ? 0.14 : 0.18);
      border = t.danger.withValues(alpha: 0.45);
      fg = t.danger;
    } else {
      bg = t.glassFillStrong;
      border = t.borderTop;
      fg = t.ink;
    }

    final pad = compact
        ? const EdgeInsets.symmetric(horizontal: 12, vertical: 7)
        : const EdgeInsets.symmetric(horizontal: 16, vertical: 11);

    final inner = AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: IosSpringPhysics.smoothOut,
      padding: pad,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: bg,
        border: Border.all(color: border, width: 1.0),
        boxShadow: primary && enabled
            ? [
                BoxShadow(
                  color: t.accent.withValues(alpha: t.isLight ? 0.28 : 0.34),
                  blurRadius: 16,
                  offset: const Offset(0, 5),
                ),
              ]
            : const [],
      ),
      child: Row(
        mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (loading) ...[
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2.0, color: fg),
            ),
            const SizedBox(width: 8),
          ] else if (icon != null) ...[
            Icon(icon, size: compact ? 15 : 17, color: fg),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 12.5 : 14,
                fontWeight: primary ? FontWeight.w600 : FontWeight.w500,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );

    return IosSpringTap(
      onTap: enabled ? onPressed : null,
      child: inner,
    );
  }
}

/// Compact circular glass icon button for iOS nav bars & floating overlays.
class IosGlassIconButton extends StatelessWidget {
  const IosGlassIconButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.active = false,
    this.size = 38,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final bool active;
  final double size;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final btn = IosSpringTap(
      onTap: onTap,
      pressedScale: 0.90,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: active ? t.accentBg : t.glassFillStrong,
          border: Border.all(color: active ? t.borderAccent : t.borderTop, width: 1.0),
        ),
        child: Icon(icon, size: size * 0.48, color: active ? t.accent : t.ink),
      ),
    );
    return tooltip == null ? btn : Tooltip(message: tooltip!, child: btn);
  }
}

/// Compact status pill badge (e.g. "已连 Z30" / "未连接").
class IosStatusPill extends StatelessWidget {
  const IosStatusPill({
    super.key,
    required this.label,
    required this.color,
    this.dot = true,
    this.onTap,
  });

  final String label;
  final Color color;
  final bool dot;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final body = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: color.withValues(alpha: t.isLight ? 0.13 : 0.16),
        border: Border.all(color: color.withValues(alpha: 0.38), width: 1.0),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dot) ...[
            Container(
              width: 6.5,
              height: 6.5,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color,
                boxShadow: [BoxShadow(color: color.withValues(alpha: 0.55), blurRadius: 6)],
              ),
            ),
            const SizedBox(width: 6),
          ],
          Text(
            label,
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );
    return onTap == null ? body : IosSpringTap(onTap: onTap, child: body);
  }
}

/// iOS filter chip / capsule with spring animation.
class IosGlassChip extends StatelessWidget {
  const IosGlassChip({
    super.key,
    required this.label,
    this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData? icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    return IosSpringTap(
      onTap: onTap,
      pressedScale: 0.94,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: IosSpringPhysics.smoothOut,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6.5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: selected ? t.accentBg : t.glassFillSunken,
          border: Border.all(
            color: selected ? t.borderAccent : t.borderBottom,
            width: selected ? 1.15 : 1.0,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 13.5, color: selected ? t.accent : t.inkSecondary),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? t.accent : t.inkSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// iOS 26 spring-driven sliding segmented control.
class IosGlassSegmentedControl<T> extends StatefulWidget {
  const IosGlassSegmentedControl({
    super.key,
    required this.items,
    required this.value,
    required this.onChanged,
  });

  final List<({T value, String label, IconData? icon})> items;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  State<IosGlassSegmentedControl<T>> createState() => _IosGlassSegmentedControlState<T>();
}

class _IosGlassSegmentedControlState<T> extends State<IosGlassSegmentedControl<T>>
    with SingleTickerProviderStateMixin {
  late final AnimationController _posCtrl;

  int get _activeIndex => math.max(0, widget.items.indexWhere((e) => e.value == widget.value));

  @override
  void initState() {
    super.initState();
    _posCtrl = AnimationController.unbounded(vsync: this, value: _activeIndex.toDouble());
  }

  @override
  void didUpdateWidget(covariant IosGlassSegmentedControl<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = _activeIndex.toDouble();
    if ((_posCtrl.value - next).abs() > 0.001) {
      _posCtrl.animateWith(SpringSimulation(IosSpringPhysics.segment, _posCtrl.value, next, 0.0));
    }
  }

  @override
  void dispose() {
    _posCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final count = widget.items.length;
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Container(
          height: 40,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: t.glassFillSunken,
            border: Border.all(color: t.borderTop.withValues(alpha: t.isLight ? 0.8 : 0.18)),
          ),
          child: LayoutBuilder(
            builder: (_, box) {
              final segW = box.maxWidth / count;
              return Stack(
                children: [
                  AnimatedBuilder(
                    animation: _posCtrl,
                    builder: (_, __) {
                      final left = (_posCtrl.value * segW)
                          .clamp(0.0, math.max(0.0, box.maxWidth - segW))
                          .toDouble();
                      return Positioned(
                        left: left,
                        top: 0,
                        bottom: 0,
                        width: segW,
                        child: Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: t.isLight ? Colors.white : t.glassFillStrong,
                            border: Border.all(color: t.borderAccent.withValues(alpha: 0.55)),
                            boxShadow: [
                              BoxShadow(
                                color: t.shadowColor.withValues(alpha: t.isLight ? 0.14 : 0.35),
                                blurRadius: 10,
                                offset: const Offset(0, 3),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                  Row(
                    children: [
                      for (final item in widget.items)
                        Expanded(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              if (item.value != widget.value) {
                                HapticFeedback.selectionClick();
                                widget.onChanged(item.value);
                              }
                            },
                            child: Center(
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (item.icon != null) ...[
                                    Icon(
                                      item.icon,
                                      size: 14,
                                      color: item.value == widget.value ? t.accent : t.inkSecondary,
                                    ),
                                    const SizedBox(width: 5),
                                  ],
                                  Flexible(
                                    child: Text(
                                      item.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: item.value == widget.value ? FontWeight.w600 : FontWeight.w500,
                                        color: item.value == widget.value ? t.ink : t.inkSecondary,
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
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class IosTabItemSpec {
  const IosTabItemSpec({
    required this.icon,
    required this.activeIcon,
    required this.label,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
}

/// iOS 26 floating Liquid Glass pill tab bar with real spring-physics fluid bubble indicator.
class IosFloatingTabBar extends StatefulWidget {
  const IosFloatingTabBar({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onSelected,
  });

  final List<IosTabItemSpec> items;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  State<IosFloatingTabBar> createState() => _IosFloatingTabBarState();
}

class _IosFloatingTabBarState extends State<IosFloatingTabBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _bubbleCtrl;

  @override
  void initState() {
    super.initState();
    _bubbleCtrl = AnimationController.unbounded(
      vsync: this,
      value: widget.selectedIndex < 0 ? 0.0 : widget.selectedIndex.toDouble(),
    );
  }

  @override
  void didUpdateWidget(covariant IosFloatingTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex && widget.selectedIndex >= 0) {
      final sim = SpringSimulation(
        IosSpringPhysics.tabBubble,
        _bubbleCtrl.value,
        widget.selectedIndex.toDouble(),
        0.0,
      );
      _bubbleCtrl.animateWith(sim);
    }
  }

  @override
  void dispose() {
    _bubbleCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final count = widget.items.length;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, math.max(12, bottomInset + 6)),
      child: IosGlassSurface(
        radius: 32,
        blur: 28,
        strong: true,
        padding: const EdgeInsets.all(5),
        child: SizedBox(
          height: 54,
          child: LayoutBuilder(
            builder: (_, box) {
              final slotW = box.maxWidth / count;
              return Stack(
                children: [
                  // Fluid spring-physics Liquid Glass droplet indicator (hidden when on secondary page like Firmware)
                  if (widget.selectedIndex >= 0)
                    AnimatedBuilder(
                      animation: _bubbleCtrl,
                      builder: (_, __) {
                        final pos = _bubbleCtrl.value.clamp(0.0, (count - 1).toDouble());
                        final frac = (pos - pos.round()).abs();
                        // Slight organic liquid stretch while traveling between tabs
                        final stretch = 1.0 + frac * 0.22;
                        final w = (slotW * stretch).clamp(slotW, box.maxWidth);
                        final center = pos * slotW + slotW * 0.5;
                        final left = (center - w * 0.5).clamp(0.0, box.maxWidth - w);
                        return Positioned(
                          left: left,
                          top: 0,
                          bottom: 0,
                          width: w,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(27),
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  t.accent.withValues(alpha: t.isLight ? 0.22 : 0.30),
                                  t.accent.withValues(alpha: t.isLight ? 0.10 : 0.14),
                                ],
                              ),
                              border: Border.all(
                                color: t.borderAccent.withValues(alpha: 0.65),
                                width: 1.0,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  Row(
                    children: [
                      for (var i = 0; i < count; i++)
                        Expanded(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              if (i != widget.selectedIndex) {
                                HapticFeedback.selectionClick();
                                widget.onSelected(i);
                              }
                            },
                            child: AnimatedScale(
                              scale: i == widget.selectedIndex ? 1.04 : 0.96,
                              duration: const Duration(milliseconds: 220),
                              curve: IosSpringPhysics.smoothOut,
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    i == widget.selectedIndex
                                        ? widget.items[i].activeIcon
                                        : widget.items[i].icon,
                                    size: 21,
                                    color: i == widget.selectedIndex ? t.accent : t.inkSecondary,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    widget.items[i].label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: i == widget.selectedIndex
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: i == widget.selectedIndex ? t.accent : t.inkSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// iOS Liquid Glass alert dialog used for clear, unmistakable prompts (e.g. missing 0x9F80 patch).
Future<bool?> showIosGlassDialog(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = '知道了',
  String? cancelLabel,
  bool danger = false,
}) {
  final t = IosGlassTokens.of(context);
  return showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'dismiss',
    barrierColor: Colors.black.withValues(alpha: t.isLight ? 0.25 : 0.52),
    transitionDuration: const Duration(milliseconds: 260),
    pageBuilder: (ctx, _, __) => Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Material(
          color: Colors.transparent,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: IosGlassSurface(
              radius: 26,
              blur: 28,
              strong: true,
              padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: t.ink),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    message,
                    style: TextStyle(fontSize: 13.5, height: 1.55, color: t.inkSecondary),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (cancelLabel != null) ...[
                        IosGlassButton(
                          label: cancelLabel,
                          compact: true,
                          onPressed: () => Navigator.of(ctx).pop(false),
                        ),
                        const SizedBox(width: 8),
                      ],
                      IosGlassButton(
                        label: confirmLabel,
                        primary: !danger,
                        danger: danger,
                        compact: true,
                        onPressed: () => Navigator.of(ctx).pop(true),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
    transitionBuilder: (_, anim, __, child) {
      final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutBack);
      return FadeTransition(
        opacity: anim,
        child: ScaleTransition(scale: Tween<double>(begin: 0.90, end: 1.0).animate(curved), child: child),
      );
    },
  );
}

/// Top floating Dynamic-Island-style feedback banner so mobile users never miss status/errors.
class IosFloatingToast extends StatelessWidget {
  const IosFloatingToast({
    super.key,
    required this.message,
    this.isError = false,
    this.progress,
    this.onDismiss,
  });

  final String message;
  final bool isError;
  final double? progress;
  final VoidCallback? onDismiss;

  void _showFullError(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isError ? '完整错误信息' : '提示详情'),
        content: SingleChildScrollView(
          child: SelectableText(
            message,
            style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, height: 1.45),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: message));
              Navigator.of(ctx).pop();
            },
            child: const Text('复制'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final accent = isError ? t.danger : t.accent;
    return GestureDetector(
      onTap: isError ? () => _showFullError(context) : null,
      child: IosGlassSurface(
        radius: 20,
        blur: 24,
        strong: true,
        highlight: true,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    isError ? Icons.error_outline_rounded : Icons.auto_awesome_rounded,
                    size: 16,
                    color: accent,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    message,
                    maxLines: isError ? 4 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: t.ink, height: 1.35),
                  ),
                ),
                if (onDismiss != null)
                  GestureDetector(
                    onTap: onDismiss,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Icon(Icons.close_rounded, size: 16, color: t.inkMuted),
                    ),
                  ),
              ],
            ),
            if (isError)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text('点击查看/复制完整报错', style: TextStyle(fontSize: 10, color: t.inkMuted)),
                ),
              ),
            if (progress != null) ...[
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: progress! > 0 ? progress : null,
                  minHeight: 3.5,
                  color: accent,
                  backgroundColor: t.borderBottom,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// iOS 26 Liquid Glass capsule toggle switch (replaces Material Switch/CheckboxListTile).
class IosGlassToggle extends StatelessWidget {
  const IosGlassToggle({
    super.key,
    required this.value,
    required this.onChanged,
    this.activeColor,
    this.enabled = true,
  });

  final bool value;
  final ValueChanged<bool> onChanged;
  final Color? activeColor;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final accent = activeColor ?? t.accent;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: enabled
          ? () {
              HapticFeedback.selectionClick();
              onChanged(!value);
            }
          : null,
      child: AnimatedOpacity(
        opacity: enabled ? 1.0 : 0.45,
        duration: const Duration(milliseconds: 160),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: IosSpringPhysics.smoothOut,
          width: 48,
          height: 28,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            gradient: value
                ? LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [accent, accent.withValues(alpha: 0.78)],
                  )
                : null,
            color: value ? null : t.glassFillSunken,
            border: Border.all(
              color: value ? accent.withValues(alpha: 0.9) : t.borderTop,
              width: 1.0,
            ),
            boxShadow: value
                ? [BoxShadow(color: accent.withValues(alpha: 0.30), blurRadius: 10, offset: const Offset(0, 2))]
                : null,
          ),
          child: AnimatedAlign(
            duration: const Duration(milliseconds: 200),
            curve: IosSpringPhysics.smoothOut,
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.22),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// iOS 26 Liquid Glass horizontal slider (replaces Material Slider in glass sheets).
class IosGlassSlider extends StatelessWidget {
  const IosGlassSlider({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.onChangeEnd,
    this.divisions,
    this.activeColor,
  });

  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;
  final int? divisions;
  final Color? activeColor;

  double _snap(double raw) {
    final clamped = raw.clamp(min, max).toDouble();
    if (divisions == null || divisions! <= 0) return clamped;
    final step = (max - min) / divisions!;
    return (min + ((clamped - min) / step).round() * step).clamp(min, max).toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final accent = activeColor ?? t.accent;
    final ratio = ((value - min) / (max - min == 0 ? 1 : max - min)).clamp(0.0, 1.0);
    return LayoutBuilder(
      builder: (_, box) {
        final w = math.max(40.0, box.maxWidth);
        const thumbSize = 22.0;
        final usable = w - thumbSize;
        final thumbLeft = usable * ratio;

        void handleDx(double dx, {bool done = false}) {
          final r = ((dx - thumbSize * 0.5) / math.max(1.0, usable)).clamp(0.0, 1.0);
          final next = _snap(min + r * (max - min));
          if (done) {
            onChangeEnd?.call(next);
          } else {
            onChanged(next);
          }
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) {
            final next = _snap(
              min + ((d.localPosition.dx - thumbSize * 0.5) / math.max(1.0, usable)).clamp(0.0, 1.0) * (max - min),
            );
            HapticFeedback.selectionClick();
            onChanged(next);
            onChangeEnd?.call(next);
          },
          onHorizontalDragUpdate: (d) => handleDx(d.localPosition.dx),
          onHorizontalDragEnd: (_) => onChangeEnd?.call(value),
          child: SizedBox(
            height: 32,
            width: w,
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                // Track background
                Container(
                  height: 6,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: t.glassFillSunken,
                    border: Border.all(color: t.borderTop.withValues(alpha: 0.45), width: 0.8),
                  ),
                ),
                // Filled active track
                Container(
                  height: 6,
                  width: math.max(6.0, thumbLeft + thumbSize * 0.5),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    gradient: LinearGradient(
                      colors: [accent.withValues(alpha: 0.72), accent],
                    ),
                  ),
                ),
                // Glowing liquid glass thumb
                Positioned(
                  left: thumbLeft,
                  child: Container(
                    width: thumbSize,
                    height: thumbSize,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white,
                      border: Border.all(color: accent.withValues(alpha: 0.55), width: 1.5),
                      boxShadow: [
                        BoxShadow(
                          color: accent.withValues(alpha: 0.30),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
