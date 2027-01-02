import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/features/portrait/portrait_models.dart';
import 'package:halolab_z30_studio/features/portrait/portrait_workflow.dart';

void main() {
  test('M3b repairLayers sidecar roundtrip and workflow helpers', () {
    const stroke = PortraitMaskStroke(
      points: [PortraitStrokePoint(x: 0.4, y: 0.5)],
      radius: 0.03,
      hardness: 0.85,
    );
    const l1 = PortraitRepairLayer(tool: 'remove', strokes: [stroke]);
    const l2 = PortraitRepairLayer(tool: 'patch', strokes: [stroke], dx: -80, dy: 15);
    final base = const PortraitEditState(repairLayers: [l1, l2]).copyWith(revision: 9);
    final json = base.toJson(sourcePath: r'E:\a.jpg');
    final restored = PortraitEditState.fromJson(json);
    expect(restored.repairLayers.length, 2);
    expect(restored.repairLayers[1].tool, 'patch');
    expect(restored.repairLayers[1].dx, -80);
    expect(restored.repairLayers[1].dy, 15);
    expect(restored.repairLayers[0].strokes.first.radius, 0.03);
    // Patch params copy must not leak repairLayers into params.
    expect(base.toParamsJson().containsKey('repairLayers'), isFalse);
    // Paste params onto another photo preserves destination repair layers.
    final pasted = pastePortraitParams(const PortraitEditState(), base.toParamsJson());
    expect(pasted.repairLayers, isEmpty);
    final pastedOntoBase = pastePortraitParams(base, const {'tone': {'exposureEv': 0.2}});
    expect(pastedOntoBase.repairLayers.length, 2);
    expect(pastedOntoBase.tone.exposureEv, closeTo(0.2, 1e-6));

    final appended = appendPortraitRepairLayer(restored.repairLayers, l1);
    expect(appended.length, 3);
    final undoneTool = undoPortraitRepairLayer(appended, tool: 'remove');
    expect(undoneTool.length, 2);
    expect(undoneTool.last.tool, 'patch');
    final undoneAny = undoPortraitRepairLayer(appended);
    expect(undoneAny.length, 2);
    expect(clearPortraitRepairLayers(appended, tool: 'patch').every((l) => l.tool == 'remove'), isTrue);
    expect(clearPortraitRepairLayers(appended), isEmpty);

    final ready = lamaModelReadiness([
      {'id': 'lama_inpaint', 'status': 'ready', 'path': r'E:\HaloLabModels\portrait\lama_fp32.onnx', 'loaded': false}
    ]);
    expect(ready['ready'], isTrue);
    expect(lamaModelReadiness(const [])['ready'], isFalse);
  });

  test('M3a shape/hair/relight/clothes params roundtrip and backdrop extras', () {
    const state = PortraitEditState(
      shape: PortraitShapeParams(slimFace: 30, eyeEnlarge: -12, mouthSmile: 40),
      hair: PortraitHairParams(exposure: 0.2, highlight: -0.3, smooth: 0.4),
      relight: PortraitRelightParams(exposureEv: 0.5, warmth: 0.2, offsetX: 0.1, radius: 1.2),
      clothes: PortraitClothesParams(smooth: 0.45, brightness: -0.1),
      backdrop: PortraitBackdropParams(amount: 0.3, uniformity: 0.6, spotSuppress: 0.5),
    );
    final restored = PortraitEditState.fromJson(state.toJson());
    expect(restored.shape.slimFace, 30);
    expect(restored.shape.eyeEnlarge, -12);
    expect(restored.hair.highlight, -0.3);
    expect(restored.relight.exposureEv, 0.5);
    expect(restored.relight.offsetX, 0.1);
    expect(restored.clothes.smooth, 0.45);
    expect(restored.backdrop.uniformity, 0.6);
    expect(restored.backdrop.spotSuppress, 0.5);
    expect(PortraitModuleIds.all, containsAll(['shape', 'hair', 'relight', 'clothes']));
  });

  test('built-in presets are 4 non-fake-white looks and apply cleanly', () {
    final presets = builtInPortraitPresets();
    expect(presets.map((p) => p.name), ['自然清透', '商业精修', '柔润通透', '淡颜通勤']);
    for (final p in presets) {
      final applied = pastePortraitParams(const PortraitEditState(), p.params);
      expect(applied.skin.texturePreserve, greaterThanOrEqualTo(0.7));
      expect(applied.tone.exposureEv.abs(), lessThan(0.2));
    }
  });

  test('custom preset store atomic save/load/delete with schemaVersion', () async {
    final dir = await Directory.systemTemp.createTemp('portrait_presets_test_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final store = PortraitPresetStore(baseDir: dir);
    final saved = await store.upsertCustom(PortraitPreset(
      id: 'u1',
      name: '测试预设',
      params: const {'skin': {'smooth': 0.3}},
    ));
    expect(saved, hasLength(1));
    final loaded = await store.loadCustom();
    expect(loaded.single.name, '测试预设');
    final raw = await store.file.readAsString();
    expect(raw, contains('"schemaVersion":1'));
    final afterDel = await store.deleteCustom('u1');
    expect(afterDel, isEmpty);
  });

  test('copy/paste supports excluding faceParams and relight face re-anchoring', () {
    const src = PortraitEditState(
      selectedFaceId: 'face_1',
      faceParams: {
        'face_1': {
          'shape': {'slimFace': 50},
        },
      },
      relight: PortraitRelightParams(exposureEv: 0.6, offsetX: 0.15, offsetY: -0.1),
    );
    final withFaces = pastePortraitParams(const PortraitEditState(), copyPortraitParams(src));
    expect(withFaces.faceParams['face_1'], isNotNull);
    final withoutFaces = pastePortraitParams(const PortraitEditState(), copyPortraitParams(src, includeFaceParams: false), includeFaceParams: false);
    expect(withoutFaces.faceParams, isEmpty);
    expect(withoutFaces.selectedFaceId, isNull);
    // Relight offset and EV transfer intact; engine anchors to new photo's face center.
    expect(withoutFaces.relight.exposureEv, 0.6);
    expect(withoutFaces.relight.offsetX, 0.15);
  });

  test('batch queue runs serially, releases sessions and supports cancel', () async {
    final items = [
      for (var i = 0; i < 4; i++) PortraitBatchItem(sourcePath: 'D:\\p$i.jpg'),
    ];
    var active = 0;
    var maxActive = 0;
    final closed = <String>[];
    final exported = <String>[];
    final queue = PortraitBatchQueue();
    await queue.run(
      items: items,
      format: 'tiff16',
      quality: 95,
      prepareSession: (src, state) async {
        active++;
        if (active > maxActive) maxActive = active;
        return 'sid-$src';
      },
      paramsFor: (_) => null,
      exportOne: (sid, out, fmt, q, jobId) async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        if (exported.length == 1) queue.cancel();
        exported.add(out);
        active--;
      },
      closeSession: (sid) async {
        closed.add(sid);
      },
      cancelJob: (_) async {},
    );
    expect(maxActive, 1);
    expect(closed, hasLength(2), reason: 'items cancelled before start never open sessions');
    expect(items.last.status, PortraitBatchStatus.cancelled);
    expect(defaultPortraitBatchOutputPath(r'D:\a\p.jpg', 'tiff16'), r'D:\a\p_portrait_m3a.tiff');
  });
}
