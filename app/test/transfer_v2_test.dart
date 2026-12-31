import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/core/theme.dart';
import 'package:halolab_z30_studio/core/transfer_models.dart';
import 'package:halolab_z30_studio/widgets/ios_liquid_glass.dart';

void main() {
  test('CameraAsset merges DSC JPG + NEF into RAW+JPG and keeps LVP Live Photo separate', () {
    final dt = DateTime(2026, 12, 28, 12, 0, 0);
    final merged = CameraAsset.mergeParts([
      CameraFilePart(handle: 1, filename: 'DSC_0001.JPG', sizeBytes: 4000, folderNum: 100, captureDate: dt),
      CameraFilePart(handle: 2, filename: 'DSC_0001.NEF', sizeBytes: 24000, folderNum: 100, captureDate: dt),
      CameraFilePart(handle: 3, filename: 'LVP_0001.JPG', sizeBytes: 9000, folderNum: 100, captureDate: dt),
    ]);
    expect(merged.length, 2);
    final badges = merged.map((a) => a.badgeText).toSet();
    expect(badges, {'RAW+JPG', 'LIVE'});
    final rawJpg = merged.firstWhere((a) => a.badgeText == 'RAW+JPG');
    final live = merged.firstWhere((a) => a.badgeText == 'LIVE');
    expect(rawJpg.totalBytes, 28000);
    expect(live.totalBytes, 9000);
    expect(rawJpg.selected, isFalse);
    expect(live.starred, isFalse);
  });

  test('groupAssetsWithBursts folds >=3 shots within 2s and keeps 2 shots flat', () {
    final base = DateTime(2026, 12, 28, 15, 0, 0);
    CameraAsset mk(int n, int sec) => CameraAsset(
          groupKey: '100_$n',
          number: n,
          jpg: CameraFilePart(
            handle: n,
            filename: 'DSC_${n.toString().padLeft(4, '0')}.JPG',
            sizeBytes: 1000,
            captureDate: base.add(Duration(seconds: sec)),
          ),
        );

    final sortedDesc = [mk(5, 20), mk(4, 19), mk(3, 18), mk(2, 5), mk(1, 4)];
    final folded = groupAssetsWithBursts(sortedDesc, collapseBursts: true);
    expect(folded.length, 3);
    expect(folded[0], isA<BurstGridEntry>());
    expect((folded[0] as BurstGridEntry).assets.length, 3);
    expect(folded[1], isA<SingleGridEntry>());
    expect(folded[2], isA<SingleGridEntry>());

    final expanded = groupAssetsWithBursts(sortedDesc, collapseBursts: false);
    expect(expanded.length, 5);
  });

  test('ScanRange boundaries and clock skew detection work accurately', () {
    final now = DateTime(2026, 12, 28, 14, 0);
    CameraAsset mk(int n, DateTime dt) => CameraAsset(
          groupKey: '100_$n',
          number: n,
          jpg: CameraFilePart(handle: n, filename: 'DSC_000$n.JPG', sizeBytes: 100, captureDate: dt),
        );
    final list = [
      mk(1, DateTime(2026, 12, 28, 9, 0)), // today
      mk(2, DateTime(2026, 12, 26, 8, 0)), // last 3 days
      mk(3, DateTime(2026, 12, 20, 8, 0)), // earlier
    ];
    expect(filterAssetsByRange(list, ScanRange.today, now: now).length, 1);
    expect(filterAssetsByRange(list, ScanRange.last3Days, now: now).length, 2);
    expect(detectClockSkewDays([mk(9, DateTime(2026, 12, 20, 9, 0))], now: now), 8);
  });

  test('TransferLedger roundtrips JSON and groups by period', () {
    final now = DateTime(2026, 12, 28, 18, 0); // Monday
    final ledger = TransferLedger();
    ledger.add(LedgerRecord(filename: 'DSC_0001.JPG', sizeBytes: 1024 * 1024, transferredAt: now, savedPath: 'a'));
    ledger.add(LedgerRecord(filename: 'DSC_0002.JPG', sizeBytes: 2 * 1024 * 1024, transferredAt: now.subtract(const Duration(days: 1)), savedPath: 'b'));
    ledger.add(LedgerRecord(filename: 'DSC_0003.JPG', sizeBytes: 3 * 1024 * 1024, transferredAt: now.subtract(const Duration(days: 10)), savedPath: 'c'));

    final raw = ledger.toJsonString();
    final loaded = TransferLedger()..loadFromJsonString(raw);
    expect(loaded.records.length, 3);
    final groups = loaded.groupedByPeriod(now: now);
    expect(groups.firstWhere((g) => g.label == '今天').count, 1);
    expect(groups.firstWhere((g) => g.label == '昨天').count, 1);
    expect(groups.firstWhere((g) => g.label == '更早').count, 1);
  });

  testWidgets('HaloAccentPref maps all 4 accents in both light and dark modes', (tester) async {
    final expectedDark = {
      HaloAccentPref.teal: const Color(0xFF28D6C8),
      HaloAccentPref.imperialGold: const Color(0xFFF5C428),
      HaloAccentPref.neonRed: const Color(0xFFFF5A67),
      HaloAccentPref.kodakBlue: const Color(0xFF4CA3FF),
    };
    final expectedLight = {
      HaloAccentPref.teal: const Color(0xFF0A9E96),
      HaloAccentPref.imperialGold: const Color(0xFFB78103),
      HaloAccentPref.neonRed: const Color(0xFFD92638),
      HaloAccentPref.kodakBlue: const Color(0xFF005FCC),
    };

    for (final pref in HaloAccentPref.values) {
      HaloColors.accentPref = pref;
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey('dark_${pref.name}'),
          themeAnimationDuration: Duration.zero,
          theme: buildHaloMobileIosTheme(isLight: false, accent: pref),
          home: Builder(
            builder: (ctx) {
              expect(IosGlassTokens.of(ctx).accent, expectedDark[pref]);
              expect(HaloColors.teal, expectedDark[pref]);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey('light_${pref.name}'),
          themeAnimationDuration: Duration.zero,
          theme: buildHaloMobileIosTheme(isLight: true, accent: pref),
          home: Builder(
            builder: (ctx) {
              expect(IosGlassTokens.of(ctx).accent, expectedLight[pref]);
              expect(HaloColors.teal, expectedLight[pref]);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
    }
    HaloColors.accentPref = HaloAccentPref.teal;
  });
}
