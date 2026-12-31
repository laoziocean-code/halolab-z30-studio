import 'dart:io';
import 'dart:typed_data';

class CardSlotInfo {
  CardSlotInfo({required this.slot, required this.path, required this.exists, required this.bytes});
  final int slot;
  final String path;
  final bool exists;
  final int bytes;
}

class DetectedCard {
  DetectedCard({
    required this.rootPath,
    required this.hasDcim,
    required this.hasWlPatch,
    required this.hasPendingLoaderBin,
    required this.hasPoseOverride,
    required this.hasCamNames,
  });

  final String rootPath;
  final bool hasDcim;
  final bool hasWlPatch;
  final bool hasPendingLoaderBin;
  final bool hasPoseOverride;
  final bool hasCamNames;
}

/// SD card layout detection, atomic write, and HaloLab asset helpers.
class Z30CardLayout {
  Z30CardLayout(this.rootPath);

  final String rootPath;

  String get dcimDir => _join('DCIM');
  String get z30Dir => _join('Z30');
  String get np3Dir => _join('Z30', 'NP3');
  String get lutDir => _join('Z30', 'LUT');
  String get shutterDir => _join('SHUTTER');
  String get loaderBinPath => _join('EG209020.BIN');
  String get wlPatchPath => _join('Z30', 'WL.PATCH');
  String get loaderJsonPath => _join('Z30', 'WL-LOADER.JSON');
  String get camNamesPath => _join('Z30', 'CAM_NAMES.TXT');
  String get camsCfgPath => _join('Z30', 'WL-CAMS.CFG');
  String get poseBinPath => _join('Z30', 'POSE.BIN');
  String get poseNamesPath => _join('Z30', 'POSE_NAMES.TXT');
  String shutterWavPath(int slot) => slot == 0
      ? _join('SHUTTER.WAV')
      : (slot == 5 ? _join('SHUTTER', 'HALF.WAV') : _join('SHUTTER', '$slot.WAV'));
  String np3SlotPath(int slot) =>
      _join('Z30', 'NP3${Platform.pathSeparator}B${slot.toString().padLeft(2, '0')}.YF4');
  String lutSlotPath(int slot) =>
      _join('Z30', 'LUT${Platform.pathSeparator}LUT${slot.toString().padLeft(2, '0')}.YF4');

  bool get looksLikeNikonCard => Directory(dcimDir).existsSync();
  bool get hasPendingLoaderBin => File(loaderBinPath).existsSync();
  bool get hasWlPatch => File(wlPatchPath).existsSync();
  bool get hasPoseOverride => File(poseBinPath).existsSync();
  bool get hasPoseNames => File(poseNamesPath).existsSync();
  bool get hasCamNames => File(camNamesPath).existsSync();

  DetectedCard inspect() => DetectedCard(
        rootPath: rootPath,
        hasDcim: looksLikeNikonCard,
        hasWlPatch: hasWlPatch,
        hasPendingLoaderBin: hasPendingLoaderBin,
        hasPoseOverride: hasPoseOverride,
        hasCamNames: hasCamNames,
      );

  List<CardSlotInfo> listNp3Slots() => _listSlots(np3SlotPath, 16);
  List<CardSlotInfo> listLutSlots() => _listSlots(lutSlotPath, 16);

  List<CardSlotInfo> _listSlots(String Function(int) pathOf, int count) {
    final out = <CardSlotInfo>[];
    for (var i = 1; i <= count; i++) {
      final p = pathOf(i);
      final f = File(p);
      final exists = f.existsSync();
      out.add(CardSlotInfo(slot: i, path: p, exists: exists, bytes: exists ? f.lengthSync() : 0));
    }
    return out;
  }

  /// Atomic write: write to `.tmp` sibling, flush, then replace target.
  Future<void> writeAtomic(String targetPath, Uint8List bytes) async {
    final target = File(targetPath);
    await target.parent.create(recursive: true);
    final tmp = File('$targetPath.tmp');
    final raf = await tmp.open(mode: FileMode.writeOnly);
    try {
      await raf.writeFrom(bytes);
      await raf.flush();
    } finally {
      await raf.close();
    }
    if (await target.exists()) {
      await target.delete();
    }
    await tmp.rename(targetPath);
  }

  Future<bool> deletePendingLoaderBin() async {
    final f = File(loaderBinPath);
    if (!await f.exists()) return false;
    await f.delete();
    return true;
  }

  /// Scans drive roots on Windows (`D:\`..`Z:\`) or `/Volumes/*` on macOS.
  static List<DetectedCard> detectRemovableCards() {
    final found = <DetectedCard>[];
    if (Platform.isWindows) {
      for (var code = 'D'.codeUnitAt(0); code <= 'Z'.codeUnitAt(0); code++) {
        final root = '${String.fromCharCode(code)}:\\';
        try {
          if (!Directory(root).existsSync()) continue;
          final layout = Z30CardLayout(root);
          if (layout.looksLikeNikonCard || layout.hasWlPatch || layout.hasPendingLoaderBin) {
            found.add(layout.inspect());
          }
        } catch (_) {}
      }
    } else if (Platform.isMacOS) {
      final vols = Directory('/Volumes');
      if (vols.existsSync()) {
        for (final entry in vols.listSync()) {
          if (entry is! Directory) continue;
          try {
            final layout = Z30CardLayout(entry.path);
            if (layout.looksLikeNikonCard || layout.hasWlPatch || layout.hasPendingLoaderBin) {
              found.add(layout.inspect());
            }
          } catch (_) {}
        }
      }
    }
    return found;
  }

  String _join(String a, [String? b]) {
    final sep = Platform.pathSeparator;
    final cleanRoot = rootPath.endsWith(sep)
        ? rootPath.substring(0, rootPath.length - 1)
        : rootPath;
    return b == null ? '$cleanRoot$sep$a' : '$cleanRoot$sep$a$sep$b';
  }
}
