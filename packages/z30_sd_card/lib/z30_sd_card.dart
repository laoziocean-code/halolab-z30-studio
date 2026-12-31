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

  List<CardSlotInfo> listNp3Slots() => _listSlots(np3SlotPath, 32);
  List<CardSlotInfo> listLutSlots() => _listSlots(lutSlotPath, 32);

  String _slotPathForKind(int kind, int slot) =>
      kind == 1 ? np3SlotPath(slot) : lutSlotPath(slot);

  /// Atomically deletes a Cloud Color (kind=1) or Photo LUT (kind=2) slot (1..32).
  Future<bool> deleteSlot({required int kind, required int slot}) async {
    if ((kind != 1 && kind != 2) || slot < 1 || slot > 32) return false;
    final f = File(_slotPathForKind(kind, slot));
    if (await f.exists()) {
      await f.delete();
      return true;
    }
    return false;
  }

  /// Atomically swaps/moves two Cloud Color (kind=1) or Photo LUT (kind=2) slots (1..32)
  /// using a sibling `_SWP.TMP` file, and keeps `Z30/CAM_NAMES.TXT` and `Z30/WL-CAMS.CFG`
  /// synchronized so camera names and settings stay aligned.
  Future<bool> swapSlots({
    required int kind,
    required int slotA,
    required int slotB,
  }) async {
    if ((kind != 1 && kind != 2) || slotA < 1 || slotA > 32 || slotB < 1 || slotB > 32 || slotA == slotB) {
      return false;
    }
    final pathA = _slotPathForKind(kind, slotA);
    final pathB = _slotPathForKind(kind, slotB);
    final fileA = File(pathA);
    final fileB = File(pathB);
    final hasA = await fileA.exists();
    final hasB = await fileB.exists();
    if (!hasA && !hasB) return false;

    final dir = fileA.parent;
    final tmpPath = '${dir.path}${Platform.pathSeparator}_SWP.TMP';
    final tmpFile = File(tmpPath);
    if (await tmpFile.exists()) {
      await tmpFile.delete();
    }

    if (hasA && hasB) {
      await fileA.rename(tmpPath);
      try {
        await fileB.rename(pathA);
      } catch (_) {
        await tmpFile.rename(pathA);
        rethrow;
      }
      try {
        await tmpFile.rename(pathB);
      } catch (_) {
        await File(pathA).rename(pathB);
        await tmpFile.rename(pathA);
        rethrow;
      }
    } else if (hasA) {
      await fileA.rename(pathB);
    } else {
      await fileB.rename(pathA);
    }

    await _syncCamMetaOnSwap(kind: kind, slotA: slotA, slotB: slotB);
    return true;
  }

  Future<void> _syncCamMetaOnSwap({
    required int kind,
    required int slotA,
    required int slotB,
  }) async {
    final prefix = kind == 1 ? 'C' : 'F';
    final keyA = '$prefix${slotA.toString().padLeft(2, '0')}';
    final keyB = '$prefix${slotB.toString().padLeft(2, '0')}';

    // 1. Sync Z30/CAM_NAMES.TXT if present.
    final namesFile = File(camNamesPath);
    if (await namesFile.exists()) {
      final raw = await namesFile.readAsString();
      final lines = raw.replaceAll('\r\n', '\n').split('\n');
      int? idxA, idxB;
      String? valA, valB;
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trim();
        if (line.startsWith('#') || !line.contains('=')) continue;
        final eq = line.indexOf('=');
        final k = line.substring(0, eq).trim().toUpperCase();
        if (k == keyA) {
          idxA = i;
          valA = line.substring(eq + 1);
        } else if (k == keyB) {
          idxB = i;
          valB = line.substring(eq + 1);
        }
      }
      if (idxA != null && idxB != null && valA != null && valB != null) {
        lines[idxA] = '$keyA=$valB';
        lines[idxB] = '$keyB=$valA';
        await writeAtomic(camNamesPath, Uint8List.fromList(lines.join('\n').codeUnits));
      }
    }

    // 2. Sync Z30/WL-CAMS.CFG v2 (548 B, 137 u32 words, profiles at words[8 + i*2 .. +1]).
    final cfgFile = File(camsCfgPath);
    if (await cfgFile.exists()) {
      final bytes = await cfgFile.readAsBytes();
      if (bytes.length == 548) {
        final bd = ByteData.sublistView(bytes);
        final magic = bd.getUint32(0, Endian.little);
        final ver = bd.getUint32(4, Endian.little);
        if (magic == 0x4D434C57 && ver == 2) {
          final base = kind == 1 ? 0 : 32;
          final offA = (8 + (base + slotA - 1) * 2) * 4;
          final offB = (8 + (base + slotB - 1) * 2) * 4;
          final a0 = bd.getUint32(offA, Endian.little);
          final a1 = bd.getUint32(offA + 4, Endian.little);
          final b0 = bd.getUint32(offB, Endian.little);
          final b1 = bd.getUint32(offB + 4, Endian.little);
          bd.setUint32(offA, b0, Endian.little);
          bd.setUint32(offA + 4, b1, Endian.little);
          bd.setUint32(offB, a0, Endian.little);
          bd.setUint32(offB + 4, a1, Endian.little);
          var xor = 0;
          for (var i = 0; i < 136; i++) {
            xor = (xor ^ bd.getUint32(i * 4, Endian.little)) & 0xFFFFFFFF;
          }
          bd.setUint32(136 * 4, (~xor) & 0xFFFFFFFF, Endian.little);
          await writeAtomic(camsCfgPath, bytes);
        }
      }
    }
  }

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
