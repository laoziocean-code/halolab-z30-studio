import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/main.dart';

const _outDir = r'd:\Z30刷机\xhs_promo_v5\assets\desktop';
const _materialFontPath =
    r'D:\devtools\flutter\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf';

Future<void> _loadFonts() async {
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

Future<void> _waitReal(WidgetTester tester, {int rounds = 4, int waitMs = 600}) async {
  for (var r = 0; r < rounds; r++) {
    await tester.runAsync(() => Future.delayed(Duration(milliseconds: waitMs)));
    await _settle(tester, ms: 350);
  }
}

Future<void> _capture(WidgetTester tester, GlobalKey key, String filename) async {
  await tester.runAsync(() async {
    await Future.delayed(const Duration(milliseconds: 200));
    final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final img = await boundary.toImage(pixelRatio: 1.5);
    final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$_outDir\\$filename');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(byteData!.buffer.asUint8List());
    img.dispose();
  });
  debugPrint('CAPTURED DESKTOP $filename');
}

void main() {
  testWidgets('capture real Windows desktop workbenches', (tester) async {
    tester.view.physicalSize = const Size(1280 * 1.5, 800 * 1.5);
    tester.view.devicePixelRatio = 1.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(() async => _loadFonts());

    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key: key, child: const HaloLabStudioApp()));
    await _waitReal(tester, rounds: 3, waitMs: 450);

    // Ensure Z30 exclusive mode is enabled for desktop Z30 workbench captures
    if (find.text('通用摄影师模式').evaluate().isNotEmpty) {
      await tester.tap(find.text('通用摄影师模式'));
      await _settle(tester, ms: 400);
    }
    if (find.text('设备连接').evaluate().isNotEmpty) {
      await tester.tap(find.text('设备连接').first);
      await _settle(tester, ms: 400);
    }
    // 1. Device Connect
    await _capture(tester, key, 'd01_connect.png');

    // 2. Darkroom Cull (AI dedup / eye-close detection / XMP)
    await tester.tap(find.text('暗房筛图').first);
    await _settle(tester, ms: 800);
    await _capture(tester, key, 'd02_cull.png');

    // 3. Simulated Camera Studio (Desktop full split & 316 LUT library)
    await tester.tap(find.text('模拟相机'));
    await _waitReal(tester, rounds: 7, waitMs: 700);
    final filmBtn = find.textContaining('F01');
    if (filmBtn.evaluate().isNotEmpty) {
      await tester.tap(filmBtn.first);
      await _waitReal(tester, rounds: 4, waitMs: 600);
    }
    await _capture(tester, key, 'd03_color.png');

    // 4. Pose Studio (6x5 board + 150 master library side-by-side)
    await tester.tap(find.text('姿势框'));
    await _waitReal(tester, rounds: 3, waitMs: 450);
    await _capture(tester, key, 'd04_pose.png');

    // 5. Shutter Sound Studio (waveform + 6 presets)
    await tester.tap(find.text('快门音效'));
    await _waitReal(tester, rounds: 2, waitMs: 450);
    await _capture(tester, key, 'd05_shutter.png');

    // 6. Firmware Update
    await tester.tap(find.text('固件更新'));
    await _settle(tester, ms: 700);
    await _capture(tester, key, 'd06_firmware.png');
  });
}
