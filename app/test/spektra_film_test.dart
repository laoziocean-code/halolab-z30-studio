import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/core/spektra_host_client.dart';
import 'package:halolab_z30_studio/core/spektra_models.dart';

void main() {
  group('Spektra binary frame codec', () {
    test('encodes and decodes split and coalesced frames with binary payload', () {
      final f1 = encodeSpektraFrame({'id': 1, 'method': 'hello', 'params': {}});
      final json2 = utf8.encode(jsonEncode({'id': 2, 'ok': true, 'result': {'w': 1}}));
      final payload2 = Uint8List.fromList([1, 2, 3, 4, 255]);
      final f2 = Uint8List(8 + json2.length + payload2.length);
      final bd2 = ByteData.sublistView(f2);
      bd2.setUint32(0, json2.length, Endian.little);
      bd2.setUint32(4, payload2.length, Endian.little);
      f2.setRange(8, 8 + json2.length, json2);
      f2.setRange(8 + json2.length, f2.length, payload2);

      final combined = Uint8List.fromList([...f1, ...f2]);
      final decoder = SpektraFrameDecoder();

      // Feed byte chunks across header/body boundaries.
      final decoded = <SpektraDecodedFrame>[];
      decoded.addAll(decoder.add(combined.sublist(0, 5)));
      expect(decoded, isEmpty);
      decoded.addAll(decoder.add(combined.sublist(5, 25)));
      decoded.addAll(decoder.add(combined.sublist(25)));

      expect(decoded.length, 2);
      expect(decoded[0].header['method'], 'hello');
      expect(decoded[0].payload, isEmpty);
      expect(decoded[1].header['id'], 2);
      expect(decoded[1].payload, payload2);
    });

    test('rejects oversized frame headers', () {
      final bad = Uint8List(8);
      ByteData.sublistView(bad).setUint32(0, 64 * 1024 * 1024, Endian.little);
      final decoder = SpektraFrameDecoder();
      expect(() => decoder.add(bad), throwsFormatException);
    });
  });

  group('Spektra presets and export paths', () {
    test('ships 10 unique default presets matching local StockCatalog when available', () {
      expect(kDefaultSpektraPresets.length, 10);
      final ids = kDefaultSpektraPresets.map((p) => p.id).toSet();
      expect(ids.length, 10);

      final installDir = SpektraHostClient.detectInstallDir();
      if (installDir != null) {
        final catalog = SpektraHostClient.loadStockCatalog(installDir);
        expect(catalog.length, greaterThan(50));
        final stockIds = catalog.map((s) => s.id).toSet();
        for (final preset in kDefaultSpektraPresets) {
          expect(stockIds.contains(preset.filmStock), isTrue,
              reason: 'Missing film stock: ${preset.filmStock}');
          if (!preset.isPositive && preset.printStock.isNotEmpty) {
            expect(stockIds.contains(preset.printStock), isTrue,
                reason: 'Missing print stock: ${preset.printStock}');
          }
        }
      }
    });

    test('resolves output paths cleanly across all layouts without overwriting source', () {
      const src = r'D:\Photos\DSC_0001.NEF';
      const flatCfg = SpektraExportConfig(
        preset: SpektraExportPreset.jpegOriginal,
        layout: SpektraOutputLayout.flat,
      );
      expect(
        flatCfg.resolveOutputPath(src, 'Portra 400'),
        r'D:\Photos\胶片冲印\DSC_0001_Portra 400.jpg',
      );

      const byPresetCfg = SpektraExportConfig(
        preset: SpektraExportPreset.tiff16,
        layout: SpektraOutputLayout.byPreset,
      );
      expect(
        byPresetCfg.resolveOutputPath(src, 'HP5:400*'),
        r'D:\Photos\胶片冲印\HP5_400_\DSC_0001_HP5_400_.tif',
      );

      const byPhotoCfg = SpektraExportConfig(
        preset: SpektraExportPreset.jpegShare,
        layout: SpektraOutputLayout.byPhoto,
      );
      expect(
        byPhotoCfg.resolveOutputPath(src, 'Velvia 50'),
        r'D:\Photos\胶片冲印\DSC_0001\DSC_0001_Velvia 50.jpg',
      );
    });

    test('builds wire params honoring exposure, grain multiplier, warmth, and positive flag', () {
      final hp5 = kDefaultSpektraPresets.firstWhere((p) => p.filmStock == 'ilford_hp5_plus_400');
      const adj = SpektraSimpleAdjust(
        exposureEv: 0.7,
        warmth: 18,
        grainLevel: SpektraGrainLevel.heavy,
        halationEnabled: false,
      );
      final wire = hp5.toWireParams(adj);
      expect(wire['exposure_compensation_ev'], closeTo(0.7, 1e-6));
      expect(wire['grain_active'], isTrue);
      expect(wire['grain_amount'], closeTo(1.6 * 1.49, 1e-6));
      expect(wire['halation_active'], isFalse);
      expect(adj.toHostAdjustments()['temperature'], closeTo(18.0, 1e-6));

      final provia = kDefaultSpektraPresets.firstWhere((p) => p.filmStock == 'fujifilm_provia_100f');
      final pWire = provia.toWireParams(const SpektraSimpleAdjust());
      expect(pWire['scan_film'], isTrue);
      expect(pWire.containsKey('print_stock'), isFalse);
    });

    test('end-to-end host preview and export works when local Spektra Studio exists', () async {
      final installDir = SpektraHostClient.detectInstallDir();
      final sample = File(
        r'D:\Z30刷机\halolab-z30-studio\docs\assets\alipay.jpg',
      );
      if (installDir == null || !sample.existsSync()) return;

      final client = SpektraHostClient();
      try {
        final status = await client.start(installDir: installDir);
        expect(status.available, isTrue, reason: status.error);

        final preset = kDefaultSpektraPresets.first;
        final preview = await client.renderPreview(
          path: sample.path,
          preset: preset,
          adjust: const SpektraSimpleAdjust(),
          longEdge: 256,
        );
        expect(preview.width, greaterThan(0));
        expect(preview.height, greaterThan(0));
        expect(preview.rgba.length, preview.width * preview.height * 4);

        final tempDir = await Directory.systemTemp.createTemp('halolab_spk_test_');
        try {
          final tempCopy = File('${tempDir.path}${Platform.pathSeparator}sample.jpg');
          await sample.copy(tempCopy.path);
          final outcome = await client.exportCombo(
            sourcePath: tempCopy.path,
            preset: preset,
            adjust: const SpektraSimpleAdjust(),
            config: const SpektraExportConfig(preset: SpektraExportPreset.jpegShare),
          );
          expect(File(outcome.path).existsSync(), isTrue);
          expect(File(outcome.path).lengthSync(), greaterThan(1024));
        } finally {
          await tempDir.delete(recursive: true);
        }
      } finally {
        await client.stop();
      }
    });
  });
}
