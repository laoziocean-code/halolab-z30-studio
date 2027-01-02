import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/main.dart';

const _outDir = r'd:\Z30刷机\xhs_promo_v5\assets\mobile';
const _materialFontPath =
    r'D:\devtools\flutter\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf';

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

  // Load real MaterialIcons font from Flutter SDK cache so zero tofu squares appear.
  final miBytes = await File(_materialFontPath).readAsBytes();
  final miLoader = FontLoader('MaterialIcons');
  miLoader.addFont(Future.value(ByteData.view(miBytes.buffer)));
  await miLoader.load();
}

Future<void> _settle(WidgetTester tester, {int ms = 1200}) async {
  const step = 100;
  for (var i = 0; i < ms; i += step) {
    await tester.pump(const Duration(milliseconds: step));
  }
}

Future<void> _waitReal(WidgetTester tester, {int rounds = 4, int waitMs = 600}) async {
  for (var r = 0; r < rounds; r++) {
    await tester.runAsync(() => Future.delayed(Duration(milliseconds: waitMs)));
    await _settle(tester, ms: 400);
  }
}

Future<void> _capture(WidgetTester tester, GlobalKey key, String filename) async {
  await tester.runAsync(() async {
    await Future.delayed(const Duration(milliseconds: 220));
    final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final img = await boundary.toImage(pixelRatio: 2.5);
    final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$_outDir\\$filename');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(byteData!.buffer.asUint8List());
    img.dispose();
  });
  debugPrint('CAPTURED $filename');
}

void main() {
  testWidgets('capture real HaloLab Z30 Mobile light-mode screenshots with MaterialIcons', (tester) async {
    tester.view.physicalSize = const Size(412 * 2.5, 915 * 2.5);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(() async {
      await _loadRealFonts();
    });

    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: const HaloLabStudioApp(),
      ),
    );
    await _waitReal(tester, rounds: 3, waitMs: 500);

    // Ensure light glass mode (only toggle Switch if currently in dark mode)
    await tester.tap(find.text('更多'));
    await _settle(tester, ms: 600);
    final isDarkNow = find.text('深色暗房模式').evaluate().isNotEmpty;
    if (isDarkNow) {
      final sw = find.byType(Switch);
      if (sw.evaluate().isNotEmpty) {
        await tester.tap(sw.first);
        await _settle(tester, ms: 900);
      }
    }

    // 1. More (light)
    await _capture(tester, boundaryKey, '05_more.png');

    // 2. Shutter sound subpage
    await tester.tap(find.text('快门音效'));
    await _waitReal(tester, rounds: 2, waitMs: 500);
    await _capture(tester, boundaryKey, '05_shutter.png');
    final b1 = find.byIcon(Icons.arrow_back_ios_new_rounded);
    await tester.tap(b1.evaluate().isNotEmpty ? b1.first : find.byIcon(Icons.chevron_left_rounded).first);
    await _settle(tester, ms: 600);

    // 3. Firmware subpage
    await tester.tap(find.text('固件更新'));
    await _settle(tester, ms: 800);
    await _capture(tester, boundaryKey, '05_firmware.png');
    final b2 = find.byIcon(Icons.arrow_back_ios_new_rounded);
    await tester.tap(b2.evaluate().isNotEmpty ? b2.first : find.byIcon(Icons.chevron_left_rounded).first);
    await _settle(tester, ms: 600);

    // 4. Monitor tab
    await tester.tap(find.text('监看'));
    await _settle(tester, ms: 900);
    await _capture(tester, boundaryKey, '01_monitor.png');

    // 5. Transfer tab
    await tester.tap(find.text('传图'));
    await _settle(tester, ms: 900);
    await _capture(tester, boundaryKey, '02_transfer.png');

    // 6. Simulated Camera Studio tab (let library & thumbnails load!)
    await tester.tap(find.text('模拟相机'));
    await _waitReal(tester, rounds: 6, waitMs: 650);
    await _capture(tester, boundaryKey, '03_camera_top.png');

    // Scroll to Cloud preset library (should show 198 / real thumbnails)
    await tester.drag(find.byType(ListView).first, const Offset(0, -490));
    await _waitReal(tester, rounds: 6, waitMs: 700);
    await _capture(tester, boundaryKey, '03_camera_cloud_lib.png');

    // Scroll back up, switch to Film F01~16 to show 316 film LUTs!
    await tester.drag(find.byType(ListView).first, const Offset(0, 490));
    await _settle(tester, ms: 700);
    final filmBtn = find.text('胶片 F01~16');
    if (filmBtn.evaluate().isNotEmpty) {
      await tester.tap(filmBtn.first);
      await _waitReal(tester, rounds: 8, waitMs: 800);
      await _capture(tester, boundaryKey, '03_camera_film_top.png');
      final splitBtn = find.text('分屏');
      if (splitBtn.evaluate().isNotEmpty) {
        await tester.tap(splitBtn.first);
        await _settle(tester, ms: 500);
        await _capture(tester, boundaryKey, '03_camera_split.png');
      }
      await tester.drag(find.byType(ListView).first, const Offset(0, -490));
      await _waitReal(tester, rounds: 10, waitMs: 850);
      await _capture(tester, boundaryKey, '03_camera_film_lib.png');
      await tester.drag(find.byType(ListView).first, const Offset(0, 490));
      await _settle(tester, ms: 700);
    }

    // Halation subtab
    await tester.ensureVisible(find.text('光晕'));
    await tester.tap(find.text('光晕'), warnIfMissed: false);
    await _settle(tester, ms: 800);
    await _capture(tester, boundaryKey, '03_camera_halation.png');

    // Watermark subtab
    await tester.ensureVisible(find.text('水印'));
    await tester.tap(find.text('水印'), warnIfMissed: false);
    await _settle(tester, ms: 800);
    await _capture(tester, boundaryKey, '03_camera_watermark.png');

    // AI subtab
    await tester.scrollUntilVisible(find.text('AI仿色'), -220, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('AI仿色'), warnIfMissed: false);
    await _settle(tester, ms: 800);
    await _capture(tester, boundaryKey, '03_camera_ai.png');

    // 7. Pose Studio tab
    await tester.tap(find.text('姿势'));
    await _waitReal(tester, rounds: 3, waitMs: 450);
    await _capture(tester, boundaryKey, '04_pose_top.png');

    // Vertical 2:3 + switch pose preview
    final vBtn = find.text('2:3');
    if (vBtn.evaluate().isNotEmpty) {
      await tester.tap(vBtn.first);
      await _settle(tester, ms: 600);
    }
    await _capture(tester, boundaryKey, '04_pose_vertical.png');

    // Scroll down to show 150-pose master library
    await tester.drag(find.byType(ListView).first, const Offset(0, -430));
    await _settle(tester, ms: 900);
    await _capture(tester, boundaryKey, '04_pose_library.png');

    // Switch to 情侣闺蜜 pack to showcase variety of the 150 master library
    final coupleChip = find.text('情侣闺蜜');
    if (coupleChip.evaluate().isNotEmpty) {
      await tester.tap(coupleChip.first);
      await _settle(tester, ms: 900);
      await _capture(tester, boundaryKey, '04_pose_couple.png');
    }
  });
}
