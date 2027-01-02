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

const _outDir = r'd:\Z30刷机\halolab-cinetic-v6\gate1_assets\ui';
const _materialFontPath =
    r'D:\devtools\flutter\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf';
const _realGinzaPhoto = r'd:\Z30刷机\halolab-promo-marathon\assets\real\photos\wm_1.jpg';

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

Future<void> _settle(WidgetTester tester, {int ms = 900}) async {
  for (var i = 0; i < ms; i += 100) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _waitReal(WidgetTester tester, {int rounds = 4, int waitMs = 500}) async {
  for (var r = 0; r < rounds; r++) {
    await tester.runAsync(() => Future.delayed(Duration(milliseconds: waitMs)));
    await _settle(tester, ms: 350);
  }
}

Future<void> _capture(WidgetTester tester, GlobalKey key, String filename, {double ratio = 2.5}) async {
  await tester.runAsync(() async {
    await Future.delayed(const Duration(milliseconds: 180));
    final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final img = await boundary.toImage(pixelRatio: ratio);
    final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$_outDir\\$filename');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(byteData!.buffer.asUint8List());
    img.dispose();
  });
  debugPrint('CAPTURED V6 $filename');
}

void main() {
  testWidgets('capture latest HaloLab Z30 Mobile real screens (light + darkroom)', (tester) async {
    tester.view.physicalSize = const Size(412 * 2.5, 915 * 2.5);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(() async => _loadRealFonts());

    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key: key, child: const HaloLabStudioApp()));
    await _waitReal(tester, rounds: 3, waitMs: 450);

    // Ensure Light Glass mode for primary mobile tabs
    await tester.tap(find.text('更多'));
    await _settle(tester, ms: 500);
    if (find.text('深色暗房模式').evaluate().isNotEmpty) {
      final sw = find.byType(Switch);
      if (sw.evaluate().isNotEmpty) {
        await tester.tap(sw.first);
        await _settle(tester, ms: 800);
      }
    }

    // 1. Latest Home Monitor (5GHz STA)
    await tester.tap(find.text('监看'));
    await _settle(tester, ms: 800);
    await _capture(tester, key, 'm01_monitor_light.png');

    // 2. Latest Transfer Queue v2
    await tester.tap(find.text('传图'));
    await _settle(tester, ms: 800);
    await _capture(tester, key, 'm02_transfer_light.png');

    // 3. Latest 64 Simulated Cameras + Split Preview
    await tester.tap(find.text('模拟相机').first);
    await _waitReal(tester, rounds: 5, waitMs: 550);
    await _capture(tester, key, 'm03_camera_cloud_light.png');

    final filmBtn = find.textContaining('F01');
    if (filmBtn.evaluate().isNotEmpty) {
      await tester.tap(filmBtn.first);
      await _waitReal(tester, rounds: 5, waitMs: 600);
      final splitBtn = find.text('分屏');
      if (splitBtn.evaluate().isNotEmpty) {
        await tester.tap(splitBtn.first);
        await _settle(tester, ms: 500);
      }
      await _capture(tester, key, 'm04_camera_film_split_light.png');
    }

    // 4. Real MobileFilmDarkroomPage (Darkroom mode + real Ginza night photo!)
    final ginzaBytes = await tester.runAsync(() => File(_realGinzaPhoto).readAsBytes());
    HaloColors.isLight = false;
    final darkKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: darkKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildHaloMobileIosTheme(isLight: false),
          home: IosAmbientCanvas(
            child: MobileFilmDarkroomPage(
              filename: 'DSC_0824.NEF',
              jpgBytes: ginzaBytes,
            ),
          ),
        ),
      ),
    );
    await _waitReal(tester, rounds: 4, waitMs: 500);
    // Tap Portra 400 and 炽红 35mm burn
    final portra = find.text('Portra 400');
    if (portra.evaluate().isNotEmpty) {
      await tester.tap(portra.first);
      await _waitReal(tester, rounds: 3, waitMs: 450);
    }
    final burnBtn = find.text('炽红');
    if (burnBtn.evaluate().isNotEmpty) {
      await tester.tap(burnBtn.first);
      await _waitReal(tester, rounds: 3, waitMs: 450);
    }
    await _capture(tester, darkKey, 'm05_film_darkroom_dark.png');

    // 5. Real VideoLutPage (Darkroom mode + 8 built-in N-Log/HLG/SDR presets)
    final vlutKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: vlutKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildHaloMobileIosTheme(isLight: false),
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

  testWidgets('capture latest Windows Desktop darkroom workbenches', (tester) async {
    tester.view.physicalSize = const Size(1280 * 1.5, 800 * 1.5);
    tester.view.devicePixelRatio = 1.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(() async => _loadRealFonts());

    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key: key, child: const HaloLabStudioApp()));
    await _waitReal(tester, rounds: 3, waitMs: 450);

    // Switch to Dark theme explicitly so desktop darkroom looks cohesive & pro
    final darkBtn = find.text('深色');
    if (darkBtn.evaluate().isNotEmpty) {
      await tester.tap(darkBtn.first);
      await _settle(tester, ms: 700);
    }

    if (find.text('通用摄影师模式').evaluate().isNotEmpty) {
      await tester.tap(find.text('通用摄影师模式'));
      await _settle(tester, ms: 400);
    }
    await tester.tap(find.text('暗房筛图').first);
    await _waitReal(tester, rounds: 3, waitMs: 500);
    // Click "保留" filter so we showcase high-scoring kept photos instead of a 39.9 D-grade frame!
    final keepBtn = find.textContaining('保留 29');
    if (keepBtn.evaluate().isNotEmpty) {
      await tester.tap(keepBtn.first);
      await _waitReal(tester, rounds: 4, waitMs: 500);
    } else {
      final anyKeep = find.textContaining('保留');
      if (anyKeep.evaluate().isNotEmpty) {
        await tester.tap(anyKeep.first);
        await _waitReal(tester, rounds: 4, waitMs: 500);
      }
    }
    await _capture(tester, key, 'd01_cull_dark.png', ratio: 1.5);

    await tester.tap(find.text('模拟相机').first);
    await _waitReal(tester, rounds: 5, waitMs: 600);
    final filmBtn = find.textContaining('F01');
    if (filmBtn.evaluate().isNotEmpty) {
      await tester.tap(filmBtn.first);
      await _waitReal(tester, rounds: 4, waitMs: 500);
    }
    await _capture(tester, key, 'd02_color_dark.png', ratio: 1.5);
  });
}
