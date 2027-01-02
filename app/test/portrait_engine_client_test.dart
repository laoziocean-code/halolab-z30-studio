import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/core/portrait_engine_client.dart';
import 'package:halolab_z30_studio/features/portrait/portrait_history.dart';
import 'package:halolab_z30_studio/features/portrait/portrait_models.dart';
import 'package:halolab_z30_studio/features/portrait/portrait_sidecar_store.dart';

/// 写入最小 24-bit 4x4 灰色 BMP 测试图（避免外部资源依赖）。
File _writeSampleBmp(Directory dir, String name, {int gray = 100}) {
  const w = 4;
  const h = 4;
  const rowBytes = w * 3; // 12 bytes, 4-byte aligned
  const pixelBytes = rowBytes * h;
  const fileSize = 54 + pixelBytes;
  final bytes = <int>[
    // BITMAPFILEHEADER
    0x42, 0x4D,
    fileSize & 0xFF, (fileSize >> 8) & 0xFF, (fileSize >> 16) & 0xFF, (fileSize >> 24) & 0xFF,
    0, 0, 0, 0,
    54, 0, 0, 0,
    // BITMAPINFOHEADER
    40, 0, 0, 0,
    w, 0, 0, 0,
    h, 0, 0, 0,
    1, 0, // planes
    24, 0, // bpp
    0, 0, 0, 0, // compression
    pixelBytes, 0, 0, 0,
    0, 0, 0, 0,
    0, 0, 0, 0,
    0, 0, 0, 0,
    0, 0, 0, 0,
  ];
  for (var i = 0; i < w * h; i++) {
    bytes.addAll([gray, gray, gray]);
  }
  final f = File('${dir.path}${Platform.pathSeparator}$name');
  f.writeAsBytesSync(bytes);
  return f;
}

void main() {
  group('PortraitHistory', () {
    test('coalesces continuous slider drags within 800ms and caps at 100 steps', () {
      var now = DateTime(2027, 1, 1, 12, 0, 0);
      final history = PortraitHistory(
        initial: const PortraitEditState(revision: 1),
        maxSteps: 100,
        mergeWindow: const Duration(milliseconds: 800),
        clock: () => now,
      );

      history.push(
        const PortraitEditState(
          revision: 2,
          tone: PortraitToneParams(exposureEv: 0.2),
        ),
        coalesceKey: 'tone.exposureEv',
      );
      now = now.add(const Duration(milliseconds: 300));
      history.push(
        const PortraitEditState(
          revision: 3,
          tone: PortraitToneParams(exposureEv: 0.8),
        ),
        coalesceKey: 'tone.exposureEv',
      );
      // 同一拖拽窗口内应合并为一个 Undo 步骤
      expect(history.length, 2);
      expect(history.current.tone.exposureEv, closeTo(0.8, 1e-6));

      // 超过 800ms 后应新增独立快照
      now = now.add(const Duration(milliseconds: 900));
      history.push(
        const PortraitEditState(
          revision: 4,
          tone: PortraitToneParams(exposureEv: 1.2),
        ),
        coalesceKey: 'tone.exposureEv',
      );
      expect(history.length, 3);
      expect(history.undo()?.tone.exposureEv, closeTo(0.8, 1e-6));
      expect(history.undo()?.tone.exposureEv, closeTo(0.0, 1e-6));
      expect(history.canUndo, isFalse);
      expect(history.redo()?.tone.exposureEv, closeTo(0.8, 1e-6));

      // 超过 100 步上限自动裁剪早期记录
      for (var i = 0; i < 120; i++) {
        now = now.add(const Duration(seconds: 2));
        history.push(PortraitEditState(revision: 10 + i));
      }
      expect(history.length, 100);
    });
  });

  group('PortraitSidecarStore', () {
    test('saves and loads schemaVersion=1 .portrait.json atomically', () async {
      final tmp = await Directory.systemTemp.createTemp('portrait_sidecar_');
      try {
        final store = PortraitSidecarStore(baseDir: tmp);
        const src = r'D:\Photos\portrait_01.nef';
        final state = PortraitEditState(
          revision: 7,
          tone: const PortraitToneParams(exposureEv: 0.5, warmth: 0.2),
          disabled: const {'clothes'},
          opacity: 0.85,
          masks: const {
            'face': [
              PortraitMaskStroke(
                points: [PortraitStrokePoint(x: 0.25, y: 0.5)],
                radius: 0.04,
              ),
            ],
          },
        );
        final saved = await store.save(src, state, sourceSha256: 'abc123');
        expect(saved.existsSync(), isTrue);
        expect(File('${saved.path}.tmp').existsSync(), isFalse);

        final loaded = await store.load(src);
        expect(loaded, isNotNull);
        expect(loaded!.schemaVersion, 1);
        expect(loaded.revision, 7);
        expect(loaded.tone.exposureEv, closeTo(0.5, 1e-6));
        expect(loaded.disabled, contains('clothes'));
        expect(loaded.masks['face']?.single.points.single.x, closeTo(0.25, 1e-6));
      } finally {
        await tmp.delete(recursive: true);
      }
    });
  });

  group('PortraitEngineClient end-to-end with Mock Engine', () {
    test('runs full lifecycle: init, preview, preempt, cancel, OOM, crash/restart, export guard', () async {
      final exe = PortraitEngineClient.detectExecutable();
      expect(exe, isNotNull, reason: 'Mock engine executable must be built before running integration test');

      final tmp = await Directory.systemTemp.createTemp('portrait_e2e_');
      final src = _writeSampleBmp(tmp, 'model.bmp', gray: 100);
      final outJpg = File('${tmp.path}${Platform.pathSeparator}exported.jpg');
      final store = PortraitSidecarStore(baseDir: Directory('${tmp.path}${Platform.pathSeparator}cache'));

      final events = <PortraitEngineEvent>[];
      final degradedCodes = <String>[];
      final crashCompleter = Completer<int>();

      final client = PortraitEngineClient(preferredExecutablePath: exe);
      client.onEvent = events.add;
      client.onDegraded = (_, code) => degradedCodes.add(code);
      client.onCrash = (code, _) {
        if (!crashCompleter.isCompleted) crashCompleter.complete(code);
      };

      try {
        final init = await client.initialize(
          cacheDir: store.cacheDir.path,
          engineMode: 'mock',
        );
        expect(init.protocolCompatible, isTrue);
        expect(init.isMock, isTrue);

        final caps = await client.getCapabilities();
        expect(caps.supportedModules, contains('tone'));
        expect(caps.birefnetMaxEdge, 1024);

        // verifyModels: an empty models dir without manifest.json reports MODEL_MISSING
        final emptyModels = Directory('${tmp.path}${Platform.pathSeparator}models_empty')
          ..createSync();
        await expectLater(
          client.verifyModels(modelsDir: emptyModels.path),
          throwsA(
            isA<PortraitEngineException>().having((e) => e.code, 'code', 'MODEL_MISSING'),
          ),
        );

        final imported = await client.importImage(src.path);
        expect(imported.width, 4);
        expect(imported.height, 4);
        expect(imported.sha256.length, 64);

        await client.createEditSession(sessionId: 's1', sourcePath: src.path);

        // Baseline preview
        final baseFrame = await client.generatePreview(sessionId: 's1', revision: 1, maxEdge: 64);
        expect(baseFrame.width, 4);
        expect(baseFrame.height, 4);
        expect(baseFrame.rgba[0], 100);

        // Apply +1 EV adjustment and verify brighter RGBA8 payload
        final editState = const PortraitEditState(
          revision: 2,
          tone: PortraitToneParams(exposureEv: 1.0),
        );
        await store.save(src.path, editState, sourceSha256: imported.sha256);
        await client.applyAdjustment(
          sessionId: 's1',
          revision: 2,
          params: editState.toParamsJson(),
        );
        final maskRes = await client.updateMask(
          sessionId: 's1',
          target: 'face',
          op: 'addStroke',
          stroke: const PortraitMaskStroke(
            points: [PortraitStrokePoint(x: 0.5, y: 0.5)],
          ).toJson(),
        );
        expect(maskRes['strokeCount'], 1);

        final brightFrame = await client.generatePreview(sessionId: 's1', revision: 2, maxEdge: 64);
        expect(brightFrame.rgba[0], greaterThan(180));

        // Revision preemption returns SUPERSEDED
        final slowFuture = client.generatePreview(
          sessionId: 's1',
          revision: 3,
          mockDelayMs: 600,
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final fastFrame = await client.generatePreview(sessionId: 's1', revision: 4);
        expect(fastFrame.revision, 4);
        await expectLater(
          slowFuture,
          throwsA(
            isA<PortraitEngineException>().having((e) => e.code, 'code', 'SUPERSEDED'),
          ),
        );

        // Explicit cancelJob interrupts running task with CANCELLED
        final cancelJobId = 'job-cancel-test';
        final cancelledFuture = client.generatePreview(
          sessionId: 's1',
          revision: 5,
          jobId: cancelJobId,
          mockDelayMs: 800,
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final didCancel = await client.cancelJob(jobId: cancelJobId);
        expect(didCancel, isTrue);
        await expectLater(
          cancelledFuture,
          throwsA(
            isA<PortraitEngineException>().having((e) => e.code, 'code', 'CANCELLED'),
          ),
        );

        // Full resolution tile check
        final full = await client.renderFullResolution(sessionId: 's1');
        expect(full.rgba, isNotNull);
        expect(full.rgba!.length, full.width * full.height * 4);

        // Hard guard against overwriting source image
        await expectLater(
          client.exportImage(sessionId: 's1', outputPath: src.path),
          throwsA(
            isA<PortraitEngineException>()
                .having((e) => e.code, 'code', 'OUTPUT_OVERWRITES_SOURCE'),
          ),
        );

        // Atomic export produces valid JPEG and emits progress + jobFinished events
        final exp = await client.exportImage(
          sessionId: 's1',
          outputPath: outJpg.path,
          format: 'jpeg',
          quality: 90,
        );
        expect(exp.atomic, isTrue);
        expect(outJpg.existsSync(), isTrue);
        expect(File('${outJpg.path}.tmp').existsSync(), isFalse);
        expect(events.any((e) => e.event == 'progress'), isTrue);
        expect(events.any((e) => e.event == 'jobFinished'), isTrue);

        // OOM fallback emits warning & switches to cpu
        final oomFrame = await client.generatePreview(
          sessionId: 's1',
          revision: 6,
          mockFault: 'oom',
        );
        expect(oomFrame.degraded, isTrue);
        expect(oomFrame.activeDevice, 'cpu');
        expect(degradedCodes, contains('GPU_OOM_FALLBACK'));

        // Crash injection triggers onCrash callback without crashing host process
        await expectLater(
          client.getCapabilities(mockFault: 'crash'),
          throwsA(isA<PortraitEngineException>()),
        );
        final exitCode = await crashCompleter.future.timeout(const Duration(seconds: 5));
        expect(exitCode, 42);

        // Restart and recover saved .portrait.json sidecar cleanly
        final restarted = await client.restart(
          cacheDir: store.cacheDir.path,
          engineMode: 'mock',
        );
        expect(restarted.protocolCompatible, isTrue);
        final recovered = await store.load(src.path);
        expect(recovered, isNotNull);
        expect(recovered!.tone.exposureEv, closeTo(1.0, 1e-6));
        await client.createEditSession(
          sessionId: 's2',
          sourcePath: src.path,
          initialState: recovered.toJson(sourcePath: src.path),
        );
        final afterRecover = await client.generatePreview(sessionId: 's2', revision: 2);
        expect(afterRecover.rgba[0], greaterThan(180));

        await client.shutdown();
        expect(client.isRunning, isFalse);
      } finally {
        await client.shutdown();
        await tmp.delete(recursive: true);
      }
    });
  });

  group('PortraitEngineClient real engine integration', () {
    test('real backend reports isMock=false, uppercase error codes and OUTPUT_OVERWRITES_SOURCE', () async {
      const realExe = r'D:\devtools\target_portrait\release\halolab-portrait-engine.exe';
      final client = PortraitEngineClient(preferredExecutablePath: realExe);
      final tmp = await Directory.systemTemp.createTemp('portrait_real_');
      final src = _writeSampleBmp(tmp, 'real_model.bmp', gray: 80);
      try {
        final init = await client.initialize(
          executablePath: realExe,
          engineMode: 'real',
        );
        expect(init.isMock, isFalse);

        // Uppercase protocol error code for missing models manifest.
        final emptyModels = Directory('${tmp.path}${Platform.pathSeparator}no_models')
          ..createSync();
        await expectLater(
          client.verifyModels(modelsDir: emptyModels.path),
          throwsA(
            isA<PortraitEngineException>().having(
              (e) => e.code,
              'code',
              matches(RegExp(r'^[A-Z][A-Z0-9_]*$')),
            ),
          ),
        );

        await client.createEditSession(sessionId: 'real-s1', sourcePath: src.path);
        await expectLater(
          client.exportImage(
            sessionId: 'real-s1',
            outputPath: src.path,
            format: 'jpeg',
          ),
          throwsA(
            isA<PortraitEngineException>()
                .having((e) => e.code, 'code', 'OUTPUT_OVERWRITES_SOURCE'),
          ),
        );
      } finally {
        await client.shutdown();
        await tmp.delete(recursive: true);
      }
    }, skip: !File(r'D:\devtools\target_portrait\release\halolab-portrait-engine.exe').existsSync());
  });
}
