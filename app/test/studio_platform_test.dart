import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/core/portrait_engine_client.dart';
import 'package:halolab_z30_studio/core/studio_platform.dart';

void main() {
  group('StudioPlatform capability contract', () {
    test('reports coherent desktop/mobile flags and library names', () {
      expect(StudioPlatform.isDesktop || StudioPlatform.isMobile, isTrue);
      expect(StudioPlatform.isDesktop && StudioPlatform.isMobile, isFalse);

      if (Platform.isWindows) {
        expect(StudioPlatform.isWindows, isTrue);
        expect(StudioPlatform.isDesktop, isTrue);
        expect(StudioPlatform.supportsLocalOnnx, isTrue);
        expect(StudioPlatform.supportsPortraitEngine, isTrue);
        expect(StudioPlatform.supportsSdCardVolumeScan, isTrue);
        expect(StudioPlatform.supportsSpektraHost, isTrue);
        expect(StudioPlatform.coreLibraryName, 'z30_core_api.dll');
        expect(StudioPlatform.portraitExecutableName, 'halolab-portrait-engine.exe');
        expect(StudioPlatform.trashLabel, contains('回收站'));
      } else if (Platform.isMacOS) {
        expect(StudioPlatform.isMacOS, isTrue);
        expect(StudioPlatform.isDesktop, isTrue);
        expect(StudioPlatform.supportsLocalOnnx, isTrue);
        expect(StudioPlatform.supportsPortraitEngine, isTrue);
        expect(StudioPlatform.supportsSdCardVolumeScan, isTrue);
        expect(StudioPlatform.supportsSpektraHost, isFalse);
        expect(StudioPlatform.coreLibraryName, 'libz30_core_api.dylib');
        expect(StudioPlatform.portraitExecutableName, 'halolab-portrait-engine');
        expect(StudioPlatform.trashLabel, contains('废纸篓'));
      }
    });

    test('builds non-empty cross-platform diagnostics report', () async {
      final report = await StudioPlatform.buildDiagnosticsReport(
        recentLogs: const ['[test] boot ok', '[test] sta scan ready'],
        connectionMode: 'sta',
        cameraHost: '192.168.1.1',
        staHost: '192.168.43.10',
        isConnected: false,
      );
      expect(report, contains('HaloLab Z30 Studio Diagnostics Report'));
      expect(report, contains('CoreLib'));
      expect(report, contains('OnnxEye'));
      expect(report, contains('[test] boot ok'));
    });

    test('PortraitEngineClient resolves models dir cleanly', () {
      final custom = PortraitEngineClient.resolveModelsDir(configuredDir: '/tmp/custom_models');
      expect(custom, '/tmp/custom_models');
      final fallback = PortraitEngineClient.resolveModelsDir();
      expect(fallback.isNotEmpty, isTrue);
    });
  });
}
