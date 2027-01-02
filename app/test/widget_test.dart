import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/core/camera_sim.dart';
import 'package:halolab_z30_studio/main.dart';

void main() {
  test('CameraSimCodec packs and unpacks exact 548B WL-CAMS.CFG and 64 ASCII names', () {
    final profiles = CameraSimCodec.createFactoryProfiles();
    expect(profiles.length, 64);
    profiles[0]
      ..name = 'My Street 400中文'
      ..halation = 2
      ..grainStyle = 3 // TRIX400 (uses w2 bit 21)
      ..leakMode = 4 // RandomFilm (uses w2 bit 28)
      ..frameMode = 2
      ..setWatermarkSplit(badge: 0, exifOn: true, dateOn: false);
    profiles[0].name = CameraSimConstants.sanitizeAsciiName(profiles[0].name);
    expect(profiles[0].name, 'My Street 400');

    profiles[63]
      ..lutSlot = 32 // bit 5 in w2[26]
      ..lutStrength = 9; // bits 3:2 in w2[30:29]

    final cfg = CameraSimCodec.packCamsCfg(profiles, activeId: 0);
    expect(cfg.length, 548);

    final restored = CameraSimCodec.createFactoryProfiles();
    expect(CameraSimCodec.unpackCamsCfgInto(cfg, restored), isTrue);
    expect(restored[0].halation, 2);
    expect(restored[0].grainStyle, 3);
    expect(restored[0].leakMode, 4);
    expect(restored[0].wmStyle, 0);
    expect(restored[0].wmSplitSet, isTrue);
    expect(restored[0].effectiveExifOn, isTrue);
    expect(restored[0].effectiveDateOn, isFalse);
    expect(restored[0].hasAnyWatermark, isTrue);
    expect(restored[0].frameMode, 2);
    expect(restored[63].lutSlot, 32);
    expect(restored[63].lutStrength, 9);

    final txt = String.fromCharCodes(CameraSimCodec.buildCamNamesTxt(profiles));
    expect(txt, contains('C01=My Street 400'));
    expect(txt, contains('C32=Warm Autumn'));
    expect(txt, contains('F01=Astia Soft'));
    expect(txt, contains('F32=Acros 100 BW'));
  });

  testWidgets('renders desktop sidebar and all seven destinations', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const HaloLabStudioApp());
    await tester.pump(const Duration(milliseconds: 600));

    // Normalize starting mode regardless of persisted settings on host machine
    if (find.text('Z30 专属模式').evaluate().isNotEmpty) {
      await tester.tap(find.text('Z30 专属模式'));
      await tester.pump(const Duration(milliseconds: 300));
    }

    // Verify 通用摄影师模式 (non-Z30 universal darkroom modules)
    expect(find.text('通用摄影师模式'), findsOneWidget);
    expect(find.text('暗房筛图'), findsAtLeastNWidgets(1));
    expect(find.text('色彩管理'), findsAtLeastNWidgets(1));
    expect(find.text('人像暗房'), findsAtLeastNWidgets(1));
    expect(find.text('设备连接'), findsNothing);

    // Verify desktop 4-color optical accent selector (identical to mobile)
    expect(find.byKey(const ValueKey('desktop_accent_teal')), findsOneWidget);
    expect(find.byKey(const ValueKey('desktop_accent_imperialGold')), findsOneWidget);
    expect(find.byKey(const ValueKey('desktop_accent_neonRed')), findsOneWidget);
    expect(find.byKey(const ValueKey('desktop_accent_kodakBlue')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('desktop_accent_kodakBlue')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('柯达蓝'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('desktop_accent_teal')));
    await tester.pump(const Duration(milliseconds: 200));

    // Toggle bottom-left switch to unlock Nikon Z30 专属模式
    await tester.tap(find.text('通用摄影师模式'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Z30 专属模式'), findsOneWidget);
    expect(find.text('设备连接'), findsAtLeastNWidgets(1));
    expect(find.text('传图归档'), findsOneWidget);
    expect(find.text('固件更新'), findsOneWidget);
    expect(find.text('模拟相机'), findsOneWidget);
    expect(find.text('姿势框'), findsOneWidget);
    expect(find.text('快门音效'), findsOneWidget);

    // Restore default 通用摄影师模式 so host settings stay clean
    await tester.tap(find.text('Z30 专属模式'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('通用摄影师模式'), findsOneWidget);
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

    // Compact live view banner + STA tutorial both visible above the fold when disconnected
    expect(find.text('Z30 无线取景器'), findsOneWidget);
    expect(find.text('5 GHz STA 配网与连接使用教程'), findsOneWidget);

    // Transfer tab: scan count cap chips + Live filter
    await tester.tap(find.text('传图'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('刷新'), findsOneWidget);
    expect(find.text('即拍即扫开'), findsOneWidget);
    expect(find.text('保存未传'), findsOneWidget);
    expect(find.text('按月'), findsOneWidget);
    expect(find.text('日历'), findsOneWidget);
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('近100张'), findsOneWidget);
    expect(find.text('实况'), findsOneWidget);

    // Simulated Camera Studio tab: preview, scene guide, restore-stock & halation/watermark/AI controls visible
    await tester.tap(find.text('模拟相机'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('换样张'), findsOneWidget);
    expect(find.text('原图'), findsOneWidget);
    expect(find.text('分屏'), findsOneWidget);
    expect(find.text('效果'), findsOneWidget);
    expect(find.text('恢复原相机直出'), findsOneWidget);
    // Scroll down to reveal the subtab bar (光晕 / 水印 / AI仿色)
    await tester.drag(find.byType(ListView).first, const Offset(0, -260));
    await tester.pumpAndSettle();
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

    // Pose tab: verify simplified 2-step flow & immediate-apply controls
    await tester.tap(find.text('姿势'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('立即生效'), findsOneWidget);
    expect(find.text('关闭姿势框（立即撤销）'), findsOneWidget);
    expect(find.byTooltip('线稿提取'), findsOneWidget);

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
    expect(find.textContaining('WL.PATCH 无线热更'), findsOneWidget);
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
