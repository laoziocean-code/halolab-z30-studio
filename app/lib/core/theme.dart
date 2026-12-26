import 'package:flutter/material.dart';

/// Linear / Raycast inspired precision neutral-dark design tokens.
/// Zero neon glow spam, zero milky haze — restrained charcoal layers,
/// razor-crisp 1px hairlines, and sparse cyan-teal optical accents.
class HaloColors {
  // Neutral graphite hierarchy (matches logo_concepts_board.png)
  static const Color canvas = Color(0xFF0F1012);
  static const Color sidebar = Color(0xFF141518);
  static const Color surface = Color(0xFF17181C);
  static const Color surfaceHover = Color(0xFF1E2025);
  static const Color surfaceSunken = Color(0xFF0C0D0F);
  static const Color wellDark = Color(0xFF0B0C0E);

  // Kept as aliases for smooth compatibility across existing pages
  static const Color canvasTop = canvas;
  static const Color canvasMid = canvas;
  static const Color canvasBottom = canvas;

  // Sparse optical cyan-teal accent (< 5% surface area)
  static const Color teal = Color(0xFF23BFB3);
  static const Color tealBright = Color(0xFF3CD8CC);
  static const Color tealDeep = Color(0xFF15948A);
  static const Color tealSoftBg = Color(0x1E2BD4C5);
  static const Color skyGlow = Color(0xFF56A8E8);
  static const Color warmCaustic = Color(0xFFE5C89E);

  // Crisp neutral typography
  static const Color ink = Color(0xFFF2F4F7);
  static const Color inkSecondary = Color(0xFF9EA5B1);
  static const Color inkMuted = Color(0xFF727885);

  // Precision 1px borders (non-glowing!)
  static const Color hairline = Color(0xFF23252B);
  static const Color hairlineStrong = Color(0xFF31343C);
  static const Color topSpecular = Color(0x14FFFFFF);
  static const Color surfaceWhite = Color(0x14FFFFFF);

  // Semantics calibrated for neutral dark slate
  static const Color ok = Color(0xFF34D399);
  static const Color warn = Color(0xFFF0B44C);
  static const Color danger = Color(0xFFEC6B77);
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

ThemeData buildHaloAppleTheme() {
  final base = ThemeData.dark(useMaterial3: true);
  const scheme = ColorScheme.dark(
    primary: HaloColors.teal,
    onPrimary: Color(0xFF071918),
    secondary: HaloColors.tealBright,
    onSecondary: Color(0xFF071918),
    surface: HaloColors.surface,
    onSurface: HaloColors.ink,
    onSurfaceVariant: HaloColors.inkSecondary,
    error: HaloColors.danger,
    onError: Color(0xFFFFFFFF),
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
        bodyMedium: const TextStyle(
          fontFamily: 'Inter',
          fontFamilyFallback: haloUiFallback,
          fontSize: 13,
          height: 1.45,
          color: HaloColors.ink,
        ),
        bodySmall: const TextStyle(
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
      labelStyle: const TextStyle(
        color: HaloColors.inkSecondary,
        fontSize: 12,
        fontFamily: 'Inter',
        fontFamilyFallback: haloUiFallback,
      ),
      hintStyle: const TextStyle(color: HaloColors.inkMuted, fontSize: 12.5),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: HaloColors.hairline, width: 1),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: HaloColors.teal, width: 1.2),
      ),
    ),
    sliderTheme: base.sliderTheme.copyWith(
      activeTrackColor: HaloColors.tealBright,
      inactiveTrackColor: HaloColors.hairlineStrong,
      thumbColor: HaloColors.ink,
      overlayColor: const Color(0x1E2BD4C5),
      trackHeight: 3.0,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6.5, elevation: 2),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: HaloColors.tealBright,
      linearTrackColor: HaloColors.hairline,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: const Color(0xFF1E2025),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: HaloColors.hairlineStrong),
      ),
      textStyle: const TextStyle(
        color: HaloColors.ink,
        fontSize: 11.5,
        fontFamily: 'Inter',
        fontFamilyFallback: haloUiFallback,
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: const Color(0xFF17181C),
      elevation: 24,
      shadowColor: const Color(0x99000000),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: HaloColors.hairlineStrong, width: 1),
      ),
    ),
  );
}
