import 'dart:io';
import 'dart:typed_data';
import 'package:test/test.dart';
import 'package:z30_sd_card/z30_sd_card.dart';

void main() {
  test('detects Nikon Z30 SD card layout', () {
    final tmp = Directory.systemTemp.createTempSync('halolab_card_');
    addTearDown(() => tmp.deleteSync(recursive: true));

    final layout = Z30CardLayout(tmp.path);
    expect(layout.looksLikeNikonCard, isFalse);

    Directory(layout.dcimDir).createSync(recursive: true);
    File(layout.loaderBinPath).writeAsBytesSync([0, 1, 2]);
    expect(layout.looksLikeNikonCard, isTrue);
    expect(layout.hasPendingLoaderBin, isTrue);
    expect(layout.hasWlPatch, isFalse);
  });

  test('deleteSlot, swapSlots, empty-slot move, and meta sync', () async {
    final tmp = Directory.systemTemp.createTempSync('halolab_slots_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final layout = Z30CardLayout(tmp.path);
    await Directory(layout.lutDir).create(recursive: true);

    await File(layout.lutSlotPath(1)).writeAsBytes([1, 1, 1]);
    await File(layout.lutSlotPath(3)).writeAsBytes([3, 3, 3, 3]);
    await File(layout.camNamesPath).writeAsString('F01=Alpha\nF03=Gamma\n');

    final cfg = Uint8List(548);
    final bd = ByteData.sublistView(cfg);
    bd.setUint32(0, 0x4D434C57, Endian.little);
    bd.setUint32(4, 2, Endian.little);
    bd.setUint32((8 + (32 + 0) * 2) * 4, 0xAAAAAAAA, Endian.little);
    bd.setUint32((8 + (32 + 2) * 2) * 4, 0xCCCCCCCC, Endian.little);
    var xor = 0;
    for (var i = 0; i < 136; i++) {
      xor = (xor ^ bd.getUint32(i * 4, Endian.little)) & 0xFFFFFFFF;
    }
    bd.setUint32(136 * 4, (~xor) & 0xFFFFFFFF, Endian.little);
    await File(layout.camsCfgPath).writeAsBytes(cfg);

    // Swap two occupied slots (1 <-> 3)
    expect(await layout.swapSlots(kind: 2, slotA: 1, slotB: 3), isTrue);
    expect(await File(layout.lutSlotPath(1)).readAsBytes(), [3, 3, 3, 3]);
    expect(await File(layout.lutSlotPath(3)).readAsBytes(), [1, 1, 1]);
    expect(await File(layout.camNamesPath).readAsString(), contains('F01=Gamma'));
    expect(await File(layout.camNamesPath).readAsString(), contains('F03=Alpha'));
    final cfgAfter = ByteData.sublistView(await File(layout.camsCfgPath).readAsBytes());
    expect(cfgAfter.getUint32((8 + 32 * 2) * 4, Endian.little), 0xCCCCCCCC);
    expect(cfgAfter.getUint32((8 + 34 * 2) * 4, Endian.little), 0xAAAAAAAA);

    // Verify checksum integrity
    var xorCheck = 0;
    for (var i = 0; i < 136; i++) {
      xorCheck = (xorCheck ^ cfgAfter.getUint32(i * 4, Endian.little)) & 0xFFFFFFFF;
    }
    expect(cfgAfter.getUint32(136 * 4, Endian.little), (~xorCheck) & 0xFFFFFFFF);

    // Move occupied slot to empty slot (3 -> 20)
    expect(await layout.swapSlots(kind: 2, slotA: 3, slotB: 20), isTrue);
    expect(await File(layout.lutSlotPath(3)).exists(), isFalse);
    expect(await File(layout.lutSlotPath(20)).readAsBytes(), [1, 1, 1]);

    // Delete slot 20
    expect(await layout.deleteSlot(kind: 2, slot: 20), isTrue);
    expect(await File(layout.lutSlotPath(20)).exists(), isFalse);
    expect(await layout.deleteSlot(kind: 2, slot: 20), isFalse);
    expect(layout.listLutSlots().length, 32);
    expect(layout.listNp3Slots().length, 32);
  });
}
