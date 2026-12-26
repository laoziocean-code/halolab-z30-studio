import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Pure-Dart extractor for Wonder Lantern Z30 Motion Photos (`LVP_nnnn.JPG`).
///
/// Format: standard JPEG followed by an appended H.264 MP4 container, with
/// Google Motion Photo XMP (`Item:Length`) and Samsung SEFT tail trailer.
class LivePhotoExtract {
  const LivePhotoExtract({
    required this.stillJpegBytes,
    required this.mp4Bytes,
  });

  final Uint8List stillJpegBytes;
  final Uint8List mp4Bytes;
}

class LivePhotoParser {
  /// Quick filename heuristic before downloading full object bytes over Wi-Fi.
  static bool looksLikeLivePhotoName(String filename) {
    final upper = filename.toUpperCase();
    return upper.startsWith('LVP_') && (upper.endsWith('.JPG') || upper.endsWith('.JPEG'));
  }

  /// Extracts embedded MP4 from a Motion Photo JPEG. Returns `null` for plain JPEGs.
  static LivePhotoExtract? extract(Uint8List data) {
    if (data.length < 1024 || data[0] != 0xFF || data[1] != 0xD8) return null;

    // 1. Try XMP `Item:Length` (Google Motion Photo V2) or `MicroVideoOffset` (V1).
    final headLen = data.length < 131072 ? data.length : 131072;
    final headText = latin1.decode(Uint8List.sublistView(data, 0, headLen), allowInvalid: true);
    int? mp4Start;

    final itemLenRe = RegExp(r'Item:Mime="video/mp4"[^>]*Item:Length="(\d+)"');
    final itemLenRe2 = RegExp(r'Item:Length="(\d+)"[^>]*Item:Mime="video/mp4"');
    final microRe = RegExp(r'MicroVideoOffset="(\d+)"');

    final m = itemLenRe.firstMatch(headText) ?? itemLenRe2.firstMatch(headText) ?? microRe.firstMatch(headText);
    if (m != null) {
      final offset = int.tryParse(m.group(1)!);
      if (offset != null && offset > 32 && offset < data.length) {
        final cand = data.length - offset;
        if (_isFtypAt(data, cand)) {
          mp4Start = cand;
        }
      }
    }

    // 2. Fallback: scan for MP4 `ftyp` box after JPEG bytes (covers Samsung SEFT trailers too).
    if (mp4Start == null) {
      for (var i = 16; i + 12 <= data.length; i++) {
        if (data[i] == 0x66 && data[i + 1] == 0x74 && data[i + 2] == 0x79 && data[i + 3] == 0x70) {
          final boxStart = i - 4;
          if (boxStart >= 128 && _isValidFtypBox(data, boxStart)) {
            mp4Start = boxStart;
            break;
          }
        }
      }
    }

    if (mp4Start == null || mp4Start <= 0 || mp4Start >= data.length - 64) {
      return null;
    }

    // Determine MP4 end (if Samsung SEFT trailer is appended, strip after mdat/moov isn't strictly required
    // because Android MediaPlayer stops at moov/mdat end, though stripping trailing SEFT bytes helps cleanly).
    final mp4End = _findMp4End(data, mp4Start);
    final mp4 = Uint8List.sublistView(data, mp4Start, mp4End);
    final still = Uint8List.sublistView(data, 0, mp4Start);
    return LivePhotoExtract(stillJpegBytes: still, mp4Bytes: mp4);
  }

  static bool _isFtypAt(Uint8List data, int pos) {
    if (pos < 0 || pos + 12 > data.length) return false;
    return data[pos + 4] == 0x66 &&
        data[pos + 5] == 0x74 &&
        data[pos + 6] == 0x79 &&
        data[pos + 7] == 0x70;
  }

  static bool _isValidFtypBox(Uint8List data, int pos) {
    if (!_isFtypAt(data, pos)) return false;
    final bd = ByteData.sublistView(data);
    final sz = bd.getUint32(pos, Endian.big);
    return sz >= 16 && sz <= 128 && pos + sz <= data.length;
  }

  static int _findMp4End(Uint8List data, int start) {
    final bd = ByteData.sublistView(data);
    var pos = start;
    var lastValid = start;
    while (pos + 8 <= data.length) {
      final sz = bd.getUint32(pos, Endian.big);
      final t0 = data[pos + 4];
      final t1 = data[pos + 5];
      final t2 = data[pos + 6];
      final t3 = data[pos + 7];
      final isAscii = _isBoxChar(t0) && _isBoxChar(t1) && _isBoxChar(t2) && _isBoxChar(t3);
      if (!isAscii || sz < 8) break;
      final end = sz == 1 && pos + 16 <= data.length
          ? pos + bd.getUint64(pos + 8, Endian.big)
          : pos + sz;
      if (end <= pos || end > data.length) break;
      lastValid = end;
      pos = end;
    }
    return lastValid > start ? lastValid : data.length;
  }

  static bool _isBoxChar(int c) => (c >= 0x20 && c <= 0x7E);

  /// Writes extracted MP4 bytes to a temp cache file and returns its path.
  static Future<String> writeTempMp4(
    String baseName,
    Uint8List mp4Bytes, {
    String? cacheRoot,
  }) async {
    final root = (cacheRoot != null && cacheRoot.isNotEmpty) ? cacheRoot : Directory.systemTemp.path;
    final dir = Directory('$root${Platform.pathSeparator}halolab_live_cache');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final safe = baseName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final file = File('${dir.path}${Platform.pathSeparator}$safe.mp4');
    await file.writeAsBytes(mp4Bytes, flush: true);
    return file.path;
  }
}
