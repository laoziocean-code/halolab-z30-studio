import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/core/theme.dart';
import 'package:halolab_z30_studio/features/mobile_film_darkroom_page.dart';
import 'package:halolab_z30_studio/features/video_lut_page.dart';
import 'package:halolab_z30_studio/main.dart';
import 'package:halolab_z30_studio/widgets/ios_liquid_glass.dart';

const _outDir = r'd:\Z30刷机\halolab-cinetic-film\public\ui';
const _materialFontPath =
    r'D:\devtools\flutter\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf';
const _realGinzaPhoto = r'd:\Z30刷机\halolab-cinetic-film\public\photos\wm_1.jpg';

Future<void> _loadRealFonts() async {
  Future<void> loadFamily(String family, List<String> paths) async {
    final loader = FontLoader(family);
    for (final p in paths) {
      final data = await rootBundle.load(p);
      loader.addFont(Future.value(data));
    }
    await loader.load();
  }

  await loadFamily('Inter', ['assets/fonts/Inter-Variable.ttf']);
  await loadFamily('MiSans', [
    'assets/fonts/MiSans-Regular.ttf',
    'assets/fonts/MiSans-Medium.ttf',
    'assets/fonts/MiSans-Semibold.ttf',
    'assets/fonts/MiSans-Bold.ttf',
  ]);
  await loadFamily('JetBrainsMono', ['assets/fonts/JetBrainsMono.ttf']);
  final miBytes = await File(_materialFontPath).readAsBytes();
  final miLoader = FontLoader('MaterialIcons');
  miLoader.addFont(Future.value(ByteData.view(miBytes.buffer)));
  await miLoader.load();
}

Future<void> _settle(WidgetTester tester, {int ms = 700}) async {
  for (var i = 0; i < ms; i += 100) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _waitReal(WidgetTester tester, {int rounds = 4, int waitMs = 450}) async {
  for (var r = 0; r < rounds; r++) {
    await tester.runAsync(() => Future.delayed(Duration(milliseconds: waitMs)));
    await _settle(tester, ms: 300);
  }
}

Future<void> _capture(WidgetTester tester, GlobalKey key, String filename, {double ratio = 2.5}) async {
  await tester.runAsync(() async {
    await Future.delayed(const Duration(milliseconds: 160));
    final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final img = await boundary.toImage(pixelRatio: ratio);
    final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$_outDir\\$filename');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(byteData!.buffer.asUint8List());
    img.dispose();
  });
  debugPrint('CAPTURED QUAD $filename');
}

Future<void> _tapAccentSwatch(WidgetTester tester, Color swatch, String expectedLabel) async {
  await tester.tap(find.text('更多').last);
  await _settle(tester, ms: 600);
  final finder = find.byWidgetPredicate((w) {
    if (w is AnimatedContainer && w.decoration is BoxDecoration) {
      final d = w.decoration as BoxDecoration;
      return d.shape == BoxShape.circle && d.color == swatch;
    }
    return false;
  });
  expect(finder, findsWidgets, reason: 'Could not find accent swatch for $expectedLabel');
  await tester.ensureVisible(finder.first);
  await _settle(tester, ms: 200);
  await tester.tap(finder.first);
  await _settle(tester, ms: 700);
  debugPrint('SWITCHED ACCENT TO $expectedLabel (visible=${find.textContaining(expectedLabel).evaluate().isNotEmpty})');
}

void main() {
  testWidgets('capture quad-color optical theme HaloLab Mobile real screens', (tester) async {
    tester.view.physicalSize = const Size(412 * 2.5, 915 * 2.5);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(() async => _loadRealFonts());

    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key: key, child: const HaloLabStudioApp()));
    await _waitReal(tester, rounds: 3, waitMs: 400);

    // Ensure Light Glass mode for primary mobile tabs
    await tester.tap(find.text('更多'));
    await _settle(tester, ms: 500);
    if (find.text('深色暗房模式').evaluate().isNotEmpty) {
      final sw = find.byType(Switch);
      if (sw.evaluate().isNotEmpty) {
        await tester.tap(sw.first);
        await _settle(tester, ms: 700);
      }
    }

    // 1. KODAK BLUE (柯达蓝) -> Transfer Queue v2
    await _tapAccentSwatch(tester, const Color(0xFF4CA3FF), '柯达蓝');
    await tester.tap(find.text('传图'));
    await _settle(tester, ms: 700);
    await _capture(tester, key, 'm02_transfer_light.png');

    // 2. IMPERIAL GOLD (帝王黄) -> 64 Simulated Cameras + Film Split Preview
    await _tapAccentSwatch(tester, const Color(0xFFF5C428), '帝王黄');
    await tester.tap(find.text('模拟相机'));
    await _waitReal(tester, rounds: 5, waitMs: 500);
    await _capture(tester, key, 'm03_camera_cloud_light.png');

    final filmBtn = find.textContaining('F01');
    if (filmBtn.evaluate().isNotEmpty) {
      await tester.tap(filmBtn.first);
      await _waitReal(tester, rounds: 5, waitMs: 550);
      final splitBtn = find.text('分屏');
      if (splitBtn.evaluate().isNotEmpty) {
        await tester.tap(splitBtn.first);
        await _settle(tester, ms: 500);
      }
      await _capture(tester, key, 'm04_camera_film_split_light.png');
    }

    // 3. NEON RED (霓光红) -> Real MobileFilmDarkroomPage (Darkroom + Ginza night + Portra 400 + 炽红 35mm burn!)
    final ginzaBytes = await tester.runAsync(() => File(_realGinzaPhoto).readAsBytes());
    HaloColors.isLight = false;
    HaloColors.accentPref = HaloAccentPref.neonRed;
    final darkKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: darkKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildHaloMobileIosTheme(isLight: false, accent: HaloAccentPref.neonRed),
          home: IosAmbientCanvas(
            child: MobileFilmDarkroomPage(
              filename: 'DSC_0824.NEF',
              jpgBytes: ginzaBytes,
            ),
          ),
        ),
      ),
    );
    await _waitReal(tester, rounds: 4, waitMs: 450);
    final portra = find.text('Portra 400');
    if (portra.evaluate().isNotEmpty) {
      await tester.tap(portra.first);
      await _waitReal(tester, rounds: 3, waitMs: 400);
    }
    final burnBtn = find.text('炽红');
    if (burnBtn.evaluate().isNotEmpty) {
      await tester.tap(burnBtn.first);
      await _waitReal(tester, rounds: 3, waitMs: 400);
    }
    await _capture(tester, darkKey, 'm05_film_darkroom_dark.png');

    // 4. OPTICAL TEAL (光学青绿) -> Real VideoLutPage (Darkroom + N-Log 2383)
    HaloColors.isLight = false;
    HaloColors.accentPref = HaloAccentPref.teal;
    final vlutKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: vlutKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildHaloMobileIosTheme(isLight: false, accent: HaloAccentPref.teal),
          home: const IosAmbientCanvas(
            child: VideoLutPage(
              videoPath: 'demo_nlog.mp4',
              filename: 'DSC_4K_NLOG.MOV',
            ),
          ),
        ),
      ),
    );
    await _waitReal(tester, rounds: 3, waitMs: 400);
    final lut2383 = find.text('N-Log 2383');
    if (lut2383.evaluate().isNotEmpty) {
      await tester.tap(lut2383.first);
      await _settle(tester, ms: 500);
    }
    await _capture(tester, vlutKey, 'm06_video_lut_dark.png');
  });
}
