import 'package:flutter/material.dart';

/// User-selectable desktop theme mode (persisted in settings.json).
enum HaloThemePref {
  system('系统'),
  light('浅色'),
  dark('深色');

  const HaloThemePref(this.label);
  final String label;

  static HaloThemePref fromKey(String? raw) => switch (raw) {
        'light' => HaloThemePref.light,
        'dark' => HaloThemePref.dark,
        _ => HaloThemePref.system,
      };
}

/// Linear / Raycast inspired precision neutral design tokens supporting BOTH dark graphite
/// and crisp cool-white daylight modes with identical visual discipline.
class HaloColors {
  /// Synchronized by `HaloLabStudioApp` whenever theme preference or OS brightness changes.
  static bool isLight = false;

  static Color get canvas => isLight ? const Color(0xFFF6F7F9) : const Color(0xFF0F1012);
  static Color get sidebar => isLight ? const Color(0xFFEFF1F5) : const Color(0xFF141518);
  static Color get surface => isLight ? const Color(0xFFFFFFFF) : const Color(0xFF17181C);
  static Color get surfaceHover => isLight ? const Color(0xFFEBEEF3) : const Color(0xFF1E2025);
  static Color get surfaceSunken => isLight ? const Color(0xFFF2F4F7) : const Color(0xFF0C0D0F);
  static Color get wellDark => isLight ? const Color(0xFF181A1F) : const Color(0xFF0B0C0E);
  static Color get navActive => isLight ? const Color(0xFFFFFFFF) : const Color(0xFF212329);
  static Color get navHover => isLight ? const Color(0xFFE6E9EF) : const Color(0xFF1B1D22);

  // Kept as aliases for smooth compatibility across existing pages
  static Color get canvasTop => canvas;
  static Color get canvasMid => canvas;
  static Color get canvasBottom => canvas;

  // Sparse optical cyan-teal accent (< 5% surface area)
  static Color get teal => isLight ? const Color(0xFF0D9488) : const Color(0xFF23BFB3);
  static Color get tealBright => isLight ? const Color(0xFF0F766E) : const Color(0xFF3CD8CC);
  static Color get tealDeep => isLight ? const Color(0xFF115E59) : const Color(0xFF15948A);
  static Color get tealSoftBg => isLight ? const Color(0x180D9488) : const Color(0x1E2BD4C5);
  static Color get skyGlow => isLight ? const Color(0xFF2563EB) : const Color(0xFF56A8E8);
  static Color get warmCaustic => isLight ? const Color(0xFFB45309) : const Color(0xFFE5C89E);

  // Crisp neutral typography
  static Color get ink => isLight ? const Color(0xFF111318) : const Color(0xFFF2F4F7);
  static Color get inkSecondary => isLight ? const Color(0xFF4B5262) : const Color(0xFF9EA5B1);
  static Color get inkMuted => isLight ? const Color(0xFF737B8C) : const Color(0xFF727885);

  // Precision 1px borders (non-glowing!)
  static Color get hairline => isLight ? const Color(0xFFE2E5EB) : const Color(0xFF23252B);
  static Color get hairlineStrong => isLight ? const Color(0xFFCBD1DC) : const Color(0xFF31343C);
  static Color get topSpecular => isLight ? const Color(0x180F172A) : const Color(0x14FFFFFF);
  static Color get surfaceWhite => isLight ? const Color(0x140F172A) : const Color(0x14FFFFFF);

  // Semantics calibrated for both light and dark slate
  static Color get ok => isLight ? const Color(0xFF059669) : const Color(0xFF34D399);
  static Color get warn => isLight ? const Color(0xFFB45309) : const Color(0xFFF0B44C);
  static Color get danger => isLight ? const Color(0xFFBE123C) : const Color(0xFFEC6B77);

  static Color get onPrimary => isLight ? const Color(0xFFFFFFFF) : const Color(0xFF061615);
  static Color get popupBg => isLight ? const Color(0xFFFFFFFF) : const Color(0xFF1E2025);
}

class HaloMotion {
  /// Snappy precision ease (Raycast / Linear feel)
  static const Curve silky = Cubic(0.22, 1.0, 0.36, 1.0);

  static const SpringDescription crispSpring = SpringDescription(
    mass: 1.0,
    stiffness: 460.0,
    damping: 32.0,
  );

  static const SpringDescription softSpring = SpringDescription(
    mass: 1.0,
    stiffness: 320.0,
    damping: 29.0,
  );
}

const List<String> haloUiFallback = ['MiSans', 'Noto Sans SC', 'Microsoft YaHei UI'];

ThemeData buildHaloMobileIosTheme({required bool isLight}) {
  final base = isLight ? ThemeData.light(useMaterial3: true) : ThemeData.dark(useMaterial3: true);
  final scheme = isLight
      ? const ColorScheme.light(
          primary: Color(0xFF0A9E96),
          onPrimary: Colors.white,
          secondary: Color(0xFF007AFF),
          surface: Color(0xFFF6F9FD),
          onSurface: Color(0xFF0F172A),
          onSurfaceVariant: Color(0xFF475569),
          error: Color(0xFFE11D48),
          outline: Color(0x330F172A),
        )
      : const ColorScheme.dark(
          primary: Color(0xFF28D6C8),
          onPrimary: Color(0xFF041716),
          secondary: Color(0xFF5AC8FA),
          surface: Color(0xFF131924),
          onSurface: Color(0xFFF5F8FC),
          onSurfaceVariant: Color(0xFFA7B3C4),
          error: Color(0xFFFF6B7A),
          outline: Color(0x33FFFFFF),
        );

  final textTheme = base.textTheme.apply(
    bodyColor: scheme.onSurface,
    displayColor: scheme.onSurface,
    fontFamily: 'Inter',
    fontFamilyFallback: haloUiFallback,
  );

  return base.copyWith(
    colorScheme: scheme,
    scaffoldBackgroundColor: Colors.transparent,
    canvasColor: Colors.transparent,
    textTheme: textTheme,
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: isLight ? const Color(0x88FFFFFF) : const Color(0x880B0F17),
      isDense: true,
      hintStyle: TextStyle(color: scheme.onSurfaceVariant.withValues(alpha: 0.7), fontSize: 13),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: isLight ? const Color(0x300F172A) : const Color(0x28FFFFFF)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: scheme.primary, width: 1.4),
      ),
    ),
    sliderTheme: base.sliderTheme.copyWith(
      activeTrackColor: scheme.primary,
      inactiveTrackColor: scheme.outline,
      thumbColor: Colors.white,
      trackHeight: 4.0,
    ),
  );
}

ThemeData buildHaloAppleTheme({bool isLight = false}) {
  HaloColors.isLight = isLight;
  final base = isLight ? ThemeData.light(useMaterial3: true) : ThemeData.dark(useMaterial3: true);
  final scheme = isLight
      ? ColorScheme.light(
          primary: HaloColors.teal,
          onPrimary: HaloColors.onPrimary,
          secondary: HaloColors.tealBright,
          onSecondary: HaloColors.onPrimary,
          surface: HaloColors.surface,
          onSurface: HaloColors.ink,
          onSurfaceVariant: HaloColors.inkSecondary,
          error: HaloColors.danger,
          onError: Colors.white,
          outline: HaloColors.hairlineStrong,
        )
      : ColorScheme.dark(
          primary: HaloColors.teal,
          onPrimary: HaloColors.onPrimary,
          secondary: HaloColors.tealBright,
          onSecondary: HaloColors.onPrimary,
          surface: HaloColors.surface,
          onSurface: HaloColors.ink,
          onSurfaceVariant: HaloColors.inkSecondary,
          error: HaloColors.danger,
          onError: Colors.white,
          outline: HaloColors.hairlineStrong,
        );

  final textTheme = base.textTheme
      .apply(
        bodyColor: HaloColors.ink,
        displayColor: HaloColors.ink,
        fontFamily: 'Inter',
        fontFamilyFallback: haloUiFallback,
      )
      .copyWith(
        bodyMedium: TextStyle(
          fontFamily: 'Inter',
          fontFamilyFallback: haloUiFallback,
          fontSize: 13,
          height: 1.45,
          color: HaloColors.ink,
        ),
        bodySmall: TextStyle(
          fontFamily: 'Inter',
          fontFamilyFallback: haloUiFallback,
          fontSize: 12,
          height: 1.4,
          color: HaloColors.inkSecondary,
        ),
      );

  return base.copyWith(
    colorScheme: scheme,
    scaffoldBackgroundColor: HaloColors.canvas,
    canvasColor: HaloColors.canvas,
    dividerColor: HaloColors.hairline,
    textTheme: textTheme,
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: HaloColors.surfaceSunken,
      isDense: true,
      labelStyle: TextStyle(
        color: HaloColors.inkSecondary,
        fontSize: 12,
        fontFamily: 'Inter',
        fontFamilyFallback: haloUiFallback,
      ),
      hintStyle: TextStyle(color: HaloColors.inkMuted, fontSize: 12.5),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: HaloColors.hairline, width: 1),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: HaloColors.teal, width: 1.2),
      ),
    ),
    sliderTheme: base.sliderTheme.copyWith(
      activeTrackColor: HaloColors.tealBright,
      inactiveTrackColor: HaloColors.hairlineStrong,
      thumbColor: isLight ? HaloColors.teal : HaloColors.ink,
      overlayColor: HaloColors.tealSoftBg,
      trackHeight: 3.0,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6.5, elevation: 2),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: HaloColors.tealBright,
      linearTrackColor: HaloColors.hairline,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: HaloColors.popupBg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: HaloColors.hairlineStrong),
      ),
      textStyle: TextStyle(
        color: HaloColors.ink,
        fontSize: 11.5,
        fontFamily: 'Inter',
        fontFamilyFallback: haloUiFallback,
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: HaloColors.surface,
      elevation: 24,
      shadowColor: isLight ? const Color(0x330F172A) : const Color(0x99000000),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: HaloColors.hairlineStrong, width: 1),
      ),
    ),
  );
}
