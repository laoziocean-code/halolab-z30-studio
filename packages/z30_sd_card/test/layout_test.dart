import 'dart:io';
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
}
