import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/core/camera_sim.dart';
import 'package:halolab_z30_studio/main.dart';

void main() {
  test('CameraSimCodec packs and unpacks exact 364B WL-CAMS.CFG and ASCII names', () {
    final profiles = CameraSimCodec.createFactoryProfiles();
    expect(profiles.length, 32);
    profiles[0]
      ..name = 'My Street 400中文'
      ..halation = 2
      ..grainStyle = 3 // TRIX400 (uses w2 bit 21)
      ..frameMode = 2
      ..setWatermarkSplit(badge: 0, exifOn: true, dateOn: false);
    profiles[0].name = CameraSimConstants.sanitizeAsciiName(profiles[0].name);
    expect(profiles[0].name, 'My Street 400');

    final cfg = CameraSimCodec.packCamsCfg(profiles, activeId: 0);
    expect(cfg.length, 364);

    final restored = CameraSimCodec.createFactoryProfiles();
    expect(CameraSimCodec.unpackCamsCfgInto(cfg, restored), isTrue);
    expect(restored[0].halation, 2);
    expect(restored[0].grainStyle, 3);
    expect(restored[0].wmStyle, 0);
    expect(restored[0].wmSplitSet, isTrue);
    expect(restored[0].effectiveExifOn, isTrue);
    expect(restored[0].effectiveDateOn, isFalse);
    expect(restored[0].hasAnyWatermark, isTrue);
    expect(restored[0].frameMode, 2);

    final txt = String.fromCharCodes(CameraSimCodec.buildCamNamesTxt(profiles));
    expect(txt, contains('C01=My Street 400'));
    expect(txt, contains('F01=Portra 400'));
  });

  testWidgets('renders desktop sidebar and all seven destinations', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const HaloLabStudioApp());
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('设备连接'), findsAtLeastNWidgets(1));
    expect(find.text('传图归档'), findsOneWidget);
    expect(find.text('暗房筛图'), findsOneWidget);
    expect(find.text('固件更新'), findsOneWidget);
    expect(find.text('模拟相机'), findsOneWidget);
    expect(find.text('姿势框'), findsOneWidget);
    expect(find.text('快门音效'), findsOneWidget);
  });

  testWidgets('switches to iOS Liquid Glass mobile shell, firmware back-toggle, and Simulated Camera Studio', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const HaloLabStudioApp());
    await tester.pump(const Duration(milliseconds: 600));

    // Bottom floating Liquid Glass pill tab bar
    expect(find.text('监看'), findsOneWidget);
    expect(find.text('传图'), findsOneWidget);
    expect(find.text('模拟相机'), findsOneWidget);
    expect(find.text('姿势'), findsOneWidget);
    expect(find.text('更多'), findsOneWidget);

    // Live View hero monitor card visible on first tab
    expect(find.text('Z30 无线取景器'), findsOneWidget);
    expect(find.text('开启实时取景'), findsOneWidget);

    // Transfer tab: scan count cap chips + Live filter
    await tester.tap(find.text('传图'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('扫描相机照片'), findsOneWidget);
    expect(find.text('前 100'), findsOneWidget);
    expect(find.text('实况'), findsOneWidget);

    // Simulated Camera Studio tab: preview & halation/watermark/AI controls visible
    await tester.tap(find.text('模拟相机'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('换样张'), findsOneWidget);
    expect(find.text('原图'), findsOneWidget);
    expect(find.text('分屏'), findsOneWidget);
    expect(find.text('效果'), findsOneWidget);
    expect(find.text('光晕'), findsOneWidget);
    expect(find.text('水印'), findsOneWidget);
    expect(find.text('AI仿色'), findsOneWidget);

    // Switch to Halation & Texture tab (now includes TRIX400 & CINE500)
    await tester.tap(find.text('光晕'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('胶片光晕（Halation）'), findsOneWidget);
    expect(find.text('TRIX400'), findsOneWidget);
    expect(find.text('CINE500'), findsOneWidget);

    // Switch to Watermark & Frame tab (independent brand / EXIF / date switches + 5 frames)
    await tester.tap(find.text('水印'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('左下角品牌水印（独立开关）'), findsOneWidget);
    expect(find.text('黑底栏'), findsOneWidget);
    expect(find.text('模拟胶片框'), findsOneWidget);

    // Pose tab: verify simplified 2-step flow & smooth vertical scroll
    await tester.tap(find.text('姿势'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('线稿提取'), findsOneWidget);

    // More hub tab -> Shutter Sound & Firmware sub-pages with back arrow
    await tester.tap(find.text('更多'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('快门音效'), findsOneWidget);
    expect(find.text('固件更新'), findsOneWidget);

    // Open Firmware page from More hub and return via back arrow
    await tester.tap(find.text('固件更新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('WL.PATCH 无线热更'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('快门音效'), findsOneWidget);

    // Open Shutter Sound from More hub
    await tester.tap(find.text('快门音效'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('内置原创机械快门（点击即试听）'), findsOneWidget);
  });
}
