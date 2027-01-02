import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/core/portrait_engine_client.dart';
import 'package:halolab_z30_studio/core/studio_state.dart';
import 'package:halolab_z30_studio/features/portrait/portrait_models.dart';
import 'package:halolab_z30_studio/features/portrait/portrait_sidecar_store.dart';
import 'package:halolab_z30_studio/features/portrait_darkroom_page.dart';

class _FakePortraitClient extends PortraitEngineClient {
  bool maskOverlaySeen = false;
  bool fullResSeen = false;
  bool throwExportError = false;
  Map<String, dynamic>? lastParams;
  final List<Map<String, dynamic>> maskCalls = [];

  @override
  String nextJobId([String prefix = 'job']) => '$prefix-fake-1';

  @override
  Future<PortraitInitResult> initialize({
    String? executablePath,
    String modelsDir = '',
    String cacheDir = '',
    String preferredDevice = 'auto',
    int ramBudgetMb = 4096,
    int vramLimitMb = 4096,
    String engineMode = 'real',
    String? mockFault,
  }) async {
    return const PortraitInitResult(
      engineVersion: 'test-real',
      protocol: '1.0.0',
      protocolCompatible: true,
      activeDevice: 'cpu',
      degraded: false,
      isMock: false,
    );
  }

  @override
  Future<PortraitCapabilities> getCapabilities({String? mockFault}) async =>
      const PortraitCapabilities(
        engineVersion: 'test-real',
        activeDevice: 'cpu',
        birefnetMaxEdge: 1024,
        maxPreviewEdge: 2048,
        supportedFormats: ['jpeg'],
        supportedModules: ['tone', 'skin'],
        models: [],
        isMock: false,
      );

  @override
  Future<Map<String, dynamic>> verifyModels({String modelsDir = ''}) async => {
        'verifiedCount': 4,
        'models': [
          for (var i = 0; i < 4; i++) {'id': 'm$i', 'status': 'ok'}
        ],
      };

  @override
  Future<PortraitImportedImage> importImage(String path,
          {bool generateThumbnail = false}) async =>
      PortraitImportedImage(
        path: path,
        fileSize: 100,
        sha256: 'a' * 64,
        width: 64,
        height: 64,
        exifOrientation: 1,
        colorSpace: 'srgb',
        isRaw: false,
      );

  @override
  Future<Map<String, dynamic>> createEditSession({
    required String sessionId,
    required String sourcePath,
    Map<String, dynamic>? initialState,
  }) async =>
      {'sessionId': sessionId};

  @override
  Future<Map<String, dynamic>> updateMask({
    required String sessionId,
    required String target,
    required String op,
    Map<String, dynamic>? stroke,
    List<Map<String, dynamic>>? strokes,
  }) async {
    maskCalls.add({'target': target, 'op': op, 'strokes': strokes});
    return {'strokeCount': strokes?.length ?? 1};
  }

  @override
  Future<Map<String, dynamic>> applyAdjustment({
    required String sessionId,
    required int revision,
    required Map<String, dynamic> params,
  }) async {
    lastParams = params;
    return {'revision': revision};
  }

  Uint8List get _rgba {
    final b = Uint8List(4 * 4 * 4);
    for (var i = 0; i < b.length; i += 4) {
      b[i] = 120;
      b[i + 1] = 130;
      b[i + 2] = 140;
      b[i + 3] = 255;
    }
    return b;
  }

  List<Map<String, dynamic>> fakeRepairLayers = [];
  final List<Map<String, dynamic>> repairCalls = [];

  @override
  Future<Map<String, dynamic>> applyRepair({
    required String sessionId,
    String tool = 'remove',
    String op = 'apply',
    List<Map<String, dynamic>>? strokes,
    int dx = 0,
    int dy = 0,
    List<Map<String, dynamic>>? layers,
    bool includeRgba = false,
  }) async {
    repairCalls.add({'tool': tool, 'op': op, 'dx': dx, 'dy': dy, 'strokes': strokes});
    if (op == 'apply') {
      fakeRepairLayers = [
        ...fakeRepairLayers,
        {'tool': tool, 'strokes': strokes ?? const [], 'dx': dx, 'dy': dy},
      ];
    } else if (op == 'undo' && fakeRepairLayers.isNotEmpty) {
      fakeRepairLayers = fakeRepairLayers.sublist(0, fakeRepairLayers.length - 1);
    } else if (op == 'clear') {
      fakeRepairLayers = [
        for (final l in fakeRepairLayers)
          if (l['tool'] != tool) l
      ];
    }
    return {
      'revision': 20 + fakeRepairLayers.length,
      'repairLayers': fakeRepairLayers,
      'outsideMaskMaxAbsDiff': 0,
      'usedDevice': 'cpu',
      'layerCount': fakeRepairLayers.length,
    };
  }

  @override
  Future<PortraitRgbaFrame> generatePreview({
    required String sessionId,
    required int revision,
    int maxEdge = 2048,
    Map<String, dynamic>? region,
    bool includeMaskOverlay = false,
    bool includeRepairs = true,
    bool flipHorizontal = false,
    String? jobId,
    String? mockFault,
    int? mockDelayMs,
  }) async {
    if (includeMaskOverlay) maskOverlaySeen = true;
    return PortraitRgbaFrame(
      rgba: _rgba,
      width: 4,
      height: 4,
      revision: revision,
      colorSpace: 'srgb',
      activeDevice: 'cpu',
    );
  }

  @override
  Future<PortraitFullResResult> renderFullResolution({
    required String sessionId,
    int? revision,
    String? jobId,
    Map<String, dynamic>? region,
    bool flipHorizontal = false,
    String outputFormat = 'rgbaTile',
  }) async {
    fullResSeen = true;
    return PortraitFullResResult(
      sessionId: sessionId,
      revision: 1,
      width: 4,
      height: 4,
      sourceWidth: 64,
      sourceHeight: 64,
      outputFormat: outputFormat,
      rgba: _rgba,
    );
  }

  @override
  Future<List<PortraitFaceBox>> detectFaces(
          {required String sessionId}) async =>
      const [
        PortraitFaceBox(
          faceId: 'face_1',
          x: 0.2,
          y: 0.2,
          w: 0.3,
          h: 0.3,
          score: 0.99,
        ),
      ];

  @override
  Future<PortraitExportResult> exportImage({
    required String sessionId,
    required String outputPath,
    String format = 'jpeg',
    int quality = 92,
    String subsampling = '444',
    String tiffCompression = 'deflate',
    String colorSpace = 'srgb',
    bool preserveExif = true,
    bool preserveIcc = true,
    String? jobId,
    int? mockDelayMs,
  }) async {
    if (throwExportError) {
      throw const PortraitEngineException(
        'Refusing overwrite',
        code: 'OUTPUT_OVERWRITES_SOURCE',
      );
    }
    return PortraitExportResult(
      outputPath: outputPath,
      format: format,
      width: 64,
      height: 64,
      bytes: 123,
      atomic: true,
      bitDepth: format == 'tiff16' ? 16 : 8,
    );
  }

  @override
  Future<Map<String, dynamic>> closeSession({required String sessionId}) async =>
      {'sessionId': sessionId, 'closed': true};

  @override
  Future<bool> cancelJob({String? jobId, String? requestId}) async => true;

  @override
  Future<void> shutdown() async {}
}

Future<void> _pumpReal(WidgetTester tester, [int ms = 300]) async {
  await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
  await tester.pump(Duration(milliseconds: ms));
}

void main() {
  testWidgets(
      'PortraitDarkroomPage wires status, faces, view modes, 1:1 and export error',
      (tester) async {
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fake = _FakePortraitClient();
    final state = StudioState();
    final dir = await tester
        .runAsync(() => Directory.systemTemp.createTemp('portrait_page_test_'));
    final store = PortraitSidecarStore(baseDir: dir);
    const photoPath = r'D:\Photos\fake_portrait.jpg';
    await tester.runAsync(() => store.save(
          photoPath,
          const PortraitEditState(
            revision: 5,
            masks: {
              'face': [
                PortraitMaskStroke(
                    points: [PortraitStrokePoint(x: 0.5, y: 0.5)]),
              ],
            },
          ),
        ));

    state.sendPhotosToPortraitDarkroom(const [photoPath]);
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PortraitDarkroomPage(
            state: state,
            client: fake,
            sidecarStore: store,
            exportPathPicker: (_, __) async => r'D:\Photos\out.jpg',
          ),
        ),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pump();
    await _pumpReal(tester, 500);
    await tester.pump();

    expect(find.text('REAL'), findsOneWidget);
    expect(find.text('CPU'), findsOneWidget);
    expect(find.text('模型 4/4 通过'), findsOneWidget);
    expect(find.textContaining(r'E:\HaloLabModels\portrait'), findsOneWidget);
    expect(fake.maskCalls.any((m) => m['op'] == 'replace'), isTrue);

    // Evoto vertical icon rail switches cleanly without long scrolling
    await tester.tap(find.byKey(const ValueKey('portrait_tab_repair')));
    await tester.pump();
    expect(find.text('局部修复 Remove / Patch'), findsOneWidget);
    expect(find.text('消除画笔 Remove'), findsOneWidget);
    expect(find.text('修补 Patch'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('portrait_tab_preset')));
    await tester.pump();
    expect(find.text('预设 / 复制粘贴 / 批处理'), findsOneWidget);
    expect(find.text('自然清透'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('portrait_tab_shape')));
    await tester.pump();
    expect(find.text('手动推拉液化画笔'), findsOneWidget);
    expect(find.text('五官变形 (Shape · 液化)'), findsOneWidget);
    expect(find.text('面部左右对称矫正'), findsOneWidget);
    final shapeList = find
        .descendant(
          of: find.byKey(const ValueKey('portrait_controls_list')),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(find.text('瘦腰收腹 waistSlim'), 260,
        scrollable: shapeList);
    expect(find.text('瘦腰收腹 waistSlim'), findsOneWidget);
    expect(find.text('长腿增高 legLength'), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const ValueKey('liquify_brush_toggle')), -260,
        scrollable: shapeList);
    await tester.tap(find.byKey(const ValueKey('liquify_brush_toggle')));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('liquify_brush_toggle')));
    await tester.pump();
    expect(tester.takeException(), isNull);

    // Rotate 90 deg CW and verify rotationQuarter flows to engine
    await tester.tap(find.byKey(const ValueKey('portrait_rotate_cw')));
    await _pumpReal(tester, 200);
    expect(fake.lastParams?['rotationQuarter'], 1);

    // Select single face and write per-face faceParams override via Skin tab.
    await tester.tap(find.text('脸 face_1'), warnIfMissed: false);
    await tester.pump();
    await _pumpReal(tester, 200);
    expect(find.textContaining('faceParams[face_1]'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('portrait_tab_skin')));
    await tester.pump();
    final controlsList = find
        .descendant(
          of: find.byKey(const ValueKey('portrait_controls_list')),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(find.text('面部磨皮 (Face)'), 250,
        scrollable: controlsList);
    await tester.pump();
    final faceSmoothCol = find.ancestor(
        of: find.text('面部磨皮 (Face)'), matching: find.byType(Column));
    final faceSmoothSlider = find.descendant(
        of: faceSmoothCol.first, matching: find.byType(Slider));
    await tester.drag(faceSmoothSlider.first, const Offset(50, 0),
        warnIfMissed: false);
    await _pumpReal(tester, 300);
    expect(fake.lastParams?['faceParams'], isNotNull);
    expect(
        (fake.lastParams!['faceParams'] as Map).containsKey('face_1'), isTrue);

    // Split-line & side-by-side compare toggles
    await tester.tap(find.byKey(const ValueKey('portrait_compare_split')));
    await tester.pump();
    expect(find.text('原图 Before'), findsOneWidget);
    expect(find.text('精修后 After'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('portrait_compare_side')));
    await tester.pump();
    expect(find.text('原图 Before'), findsOneWidget);
    expect(find.text('精修后 After'), findsOneWidget);

    // Mask overlay & 1:1 tile.
    await tester.ensureVisible(find.text('掩码叠加'));
    await tester.pump();
    await tester.tap(find.text('掩码叠加'));
    await _pumpReal(tester, 200);
    expect(fake.maskOverlaySeen, isTrue);

    await tester.ensureVisible(find.text('100% / 1:1'));
    await tester.pump();
    await tester.tap(find.text('100% / 1:1'));
    await _pumpReal(tester, 200);
    expect(fake.fullResSeen, isTrue);

    // Export dialog & persistent structured error.
    fake.throwExportError = true;
    await tester.ensureVisible(find.text('导出成片'));
    await tester.pump();
    await tester.tap(find.text('导出成片'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('导出参数'), findsOneWidget);
    await tester.tap(find.text('开始导出'));
    await _pumpReal(tester, 200);
    expect(find.textContaining('OUTPUT_OVERWRITES_SOURCE: Refusing overwrite'),
        findsOneWidget);
    expect(find.text('导出成片'), findsOneWidget);

    state.dispose();
    await tester.runAsync(() => dir!.delete(recursive: true));
  });

  testWidgets(
      'M2b sliders, subjectMatting selector and module reset write params',
      (tester) async {
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fake = _FakePortraitClient();
    final state = StudioState();
    final dir = await tester
        .runAsync(() => Directory.systemTemp.createTemp('portrait_m2b_test_'));
    final store = PortraitSidecarStore(baseDir: dir);
    const photoPath = r'D:\Photos\fake_m2b.jpg';
    state.sendPhotosToPortraitDarkroom(const [photoPath]);
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PortraitDarkroomPage(
            state: state,
            client: fake,
            sidecarStore: store,
            exportPathPicker: (_, __) async => r'D:\Photos\out.jpg',
          ),
        ),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pump();

    // Switch to Style tab for subjectMatting selector
    await tester.tap(find.byKey(const ValueKey('portrait_tab_style')));
    await tester.pump();
    final selfieChip = find.byKey(const ValueKey('matting_selfie_only'));
    await tester.ensureVisible(selfieChip);
    await tester.pump();
    await tester.tap(selfieChip);
    await _pumpReal(tester, 200);
    expect(fake.lastParams?['subjectMatting'], 'selfie_only');

    final birefChip = find.byKey(const ValueKey('matting_birefnet'));
    await tester.ensureVisible(birefChip);
    await tester.pump();
    tester.widget<ChoiceChip>(birefChip).onSelected!(true);
    await _pumpReal(tester, 200);
    expect(fake.lastParams?['subjectMatting'], 'birefnet');

    // Skin tab: 油光抑制
    await tester.tap(find.byKey(const ValueKey('portrait_tab_skin')));
    await tester.pump();
    expect(find.text('油光抑制'), findsOneWidget);

    // Face tab: Eyes + Mouth sliders & reset
    await tester.tap(find.byKey(const ValueKey('portrait_tab_face')));
    await tester.pump();
    final controlsList = find
        .descendant(
          of: find.byKey(const ValueKey('portrait_controls_list')),
          matching: find.byType(Scrollable),
        )
        .first;
    for (final label in ['黑眼圈', '眼袋', '眼白提亮', '去红血丝', '牙齿美白']) {
      await tester.scrollUntilVisible(find.text(label), 240,
          scrollable: controlsList);
      expect(find.text(label), findsOneWidget);
    }
    await tester.scrollUntilVisible(find.text('黑眼圈'), -240,
        scrollable: controlsList);
    await tester.pump();
    final darkRow =
        find.ancestor(of: find.text('黑眼圈'), matching: find.byType(Column));
    final darkSlider =
        find.descendant(of: darkRow.first, matching: find.byType(Slider));
    if (darkSlider.evaluate().isNotEmpty) {
      await tester.drag(darkSlider.first, const Offset(60, 0),
          warnIfMissed: false);
      await _pumpReal(tester, 200);
      final eyes = fake.lastParams?['eyes'] as Map?;
      expect(eyes, isNotNull);
    }

    final resetEyes = find.byKey(const ValueKey('reset_eyes'));
    await tester.scrollUntilVisible(find.text('眼部 (Eyes)'), -240,
        scrollable: controlsList);
    await tester.ensureVisible(resetEyes);
    await tester.pump();
    await tester.tap(resetEyes, warnIfMissed: false);
    await _pumpReal(tester, 200);

    state.dispose();
    await tester.runAsync(() => dir!.delete(recursive: true));
  });

  testWidgets('M3a presets, shape sliders and copy/paste update params', (tester) async {
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fake = _FakePortraitClient();
    final state = StudioState();
    final dir = await tester.runAsync(() => Directory.systemTemp.createTemp('portrait_m3a_ui_'));
    addTearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      try {
        if (dir != null && await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {}
    });
    state.sendPhotosToPortraitDarkroom(const [r'D:\Photos\m3a.jpg']);
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PortraitDarkroomPage(
            state: state,
            client: fake,
            sidecarStore: PortraitSidecarStore(baseDir: dir),
          ),
        ),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pump();
    final copyBtn = find.text('复制参数');
    await tester.ensureVisible(copyBtn);
    await tester.pump();
    await tester.tap(copyBtn, warnIfMissed: false);
    await _pumpReal(tester, 100);

    await tester.tap(find.byKey(const ValueKey('portrait_tab_preset')));
    await tester.pump();
    await tester.tap(find.text('商业精修'), warnIfMissed: false);
    await _pumpReal(tester, 200);
    expect((fake.lastParams?['skin'] as Map?)?.containsKey('texturePreserve'), isTrue);

    final pasteBtn = find.text('粘贴参数');
    await tester.ensureVisible(pasteBtn);
    await tester.pump();
    await tester.tap(pasteBtn, warnIfMissed: false);
    await _pumpReal(tester, 200);
    expect(fake.lastParams?['shape'], isNotNull);
    state.dispose();
  });

  testWidgets('M3b Remove/Patch panel unlocks and applies, undoes and clears repair layers', (tester) async {
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fake = _FakePortraitClient();
    final state = StudioState();
    final dir = await tester.runAsync(() => Directory.systemTemp.createTemp('portrait_m3b_ui_'));
    addTearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      try {
        if (dir != null && await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {}
    });
    state.sendPhotosToPortraitDarkroom(const [r'D:\Photos\m3b.jpg']);
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PortraitDarkroomPage(
            state: state,
            client: fake,
            sidecarStore: PortraitSidecarStore(baseDir: dir),
          ),
        ),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('portrait_tab_repair')));
    await tester.pump();
    expect(find.text('消除画笔 Remove'), findsOneWidget);
    expect(find.text('修补 Patch'), findsOneWidget);

    // Guard regression: toggling canvas repair brush must not throw GestureDetector pan+scale assertion.
    await tester.tap(find.byKey(const ValueKey('repair_brush_toggle')), warnIfMissed: false);
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('repair_brush_toggle')), warnIfMissed: false);
    await tester.pump();

    // Switch to Patch, add quick dot, apply.
    await tester.tap(find.byKey(const ValueKey('repair_tool_patch')), warnIfMissed: false);
    await tester.pump();
    expect(find.textContaining('经典 Patch：零模型零显存'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('repair_quick_dot')), warnIfMissed: false);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('repair_apply')), warnIfMissed: false);
    await _pumpReal(tester, 250);
    expect(fake.repairCalls.length, 1);
    expect(fake.repairCalls.first['tool'], 'patch');
    expect(fake.repairCalls.first['op'], 'apply');
    expect((fake.repairCalls.first['strokes'] as List).length, 1);

    // Undo the patch layer.
    await tester.ensureVisible(find.byKey(const ValueKey('repair_undo')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('repair_undo')), warnIfMissed: false);
    await _pumpReal(tester, 250);
    expect(fake.repairCalls.last['op'], 'undo');
    expect(fake.fakeRepairLayers, isEmpty);

    // Switch to Remove and apply two strokes then clear.
    await tester.tap(find.byKey(const ValueKey('repair_tool_remove')), warnIfMissed: false);
    await tester.pump();
    expect(find.textContaining('LaMa'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('repair_quick_dot')), warnIfMissed: false);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('repair_apply')), warnIfMissed: false);
    await _pumpReal(tester, 250);
    expect(fake.repairCalls.last['tool'], 'remove');
    expect(fake.fakeRepairLayers.length, 1);
    await tester.tap(find.byKey(const ValueKey('repair_clear')), warnIfMissed: false);
    await _pumpReal(tester, 250);
    expect(fake.repairCalls.last['op'], 'clear');
    expect(fake.fakeRepairLayers, isEmpty);

    state.dispose();
  });
}
