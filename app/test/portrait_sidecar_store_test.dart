import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/features/portrait/portrait_models.dart';
import 'package:halolab_z30_studio/features/portrait/portrait_sidecar_store.dart';

void main() {
  test('50 concurrent saves serialize atomically, keep latest revision and leave no tmp', () async {
    final tmp = await Directory.systemTemp.createTemp('portrait_sidecar_conc_');
    try {
      final store = PortraitSidecarStore(baseDir: tmp);
      const src = r'D:\Photos\concurrent.nef';
      final futures = <Future<File>>[];
      // Intentionally non-monotonic submission order; highest revision must win.
      for (var i = 1; i <= 50; i++) {
        final rev = i == 25 ? 999 : i;
        futures.add(store.save(
          src,
          PortraitEditState(
            revision: rev,
            tone: PortraitToneParams(exposureEv: rev / 1000),
          ),
          sourceSha256: 'sha-$rev',
        ));
      }
      await Future.wait(futures);

      final loaded = await store.load(src);
      expect(loaded, isNotNull);
      expect(loaded!.revision, 999);
      expect(loaded.tone.exposureEv, closeTo(0.999, 1e-9));

      final files = tmp.listSync().whereType<File>().map((f) => f.path).toList();
      expect(files.where((p) => p.endsWith('.tmp')), isEmpty);
      expect(files.length, 1);

      // Also test stale trailing call after latest one.
      await store.save(src, const PortraitEditState(revision: 12));
      expect((await store.load(src))!.revision, 999);
    } finally {
      await tmp.delete(recursive: true);
    }
  });

  test('saves sourceSha256 into sidecar json', () async {
    final tmp = await Directory.systemTemp.createTemp('portrait_sidecar_sha_');
    try {
      final store = PortraitSidecarStore(baseDir: tmp);
      final f = await store.save('a.jpg', const PortraitEditState(revision: 3), sourceSha256: 'deadbeef');
      expect(await f.readAsString(), contains('deadbeef'));
      expect(await f.readAsString(), contains('sourceSha256'));
    } finally {
      await tmp.delete(recursive: true);
    }
  });
}
