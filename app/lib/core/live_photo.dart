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

    final itemLenRe = RegExp(r'Item:Mime=["\x27]video/mp4["\x27][^>]*Item:Length=["\x27](\d+)["\x27]');
    final itemLenRe2 = RegExp(r'Item:Length=["\x27](\d+)["\x27][^>]*Item:Mime=["\x27]video/mp4["\x27]');
    final microRe = RegExp(r'MicroVideoOffset=["\x27](\d+)["\x27]');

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

  /// Losslessly normalizes legacy Wonder Lantern Motion Photos (Samsung `MotionPhoto_Data`
  /// prefix / `SEFT` trailer / single-quote XMP / XMP-before-EXIF) into clean Google/OPPO
  /// Motion Photo layout so strict apps (e.g. Douyin) recognize and play them.
  ///
  /// Plain JPEGs and already-normalized Motion Photos are returned unchanged (same reference).
  static Uint8List normalizeForGallery(Uint8List data) {
    final extracted = extract(data);
    if (extracted == null) return data;

    final mp4Start = extracted.stillJpegBytes.length;
    final mp4Bytes = extracted.mp4Bytes;
    final mp4Len = mp4Bytes.length;
    if (mp4Start <= 2 || mp4Len <= 32) return data;

    // Locate JPEG header segments up to SOS (0xFFDA).
    var pos = 2;
    Uint8List? exifSeg;
    final otherSegs = <Uint8List>[];
    var exifPos = -1;
    var xmpPos = -1;
    String? oldXmp;
    var sosPos = -1;
    while (pos + 4 <= mp4Start) {
      if (data[pos] != 0xFF) return data;
      final mk = data[pos + 1];
      if (mk == 0xDA) {
        sosPos = pos;
        break;
      }
      final segLen = ((data[pos + 2] << 8) | data[pos + 3]) + 2;
      if (segLen < 4 || pos + segLen > mp4Start) return data;
      final seg = Uint8List.sublistView(data, pos, pos + segLen);
      if (mk == 0xE1 && segLen >= 10 && _startsWithAscii(seg, 4, 'Exif\x00\x00')) {
        if (exifSeg == null) {
          exifSeg = seg;
          exifPos = pos;
        } else {
          otherSegs.add(seg);
        }
      } else if (mk == 0xE1 &&
          segLen >= 33 &&
          _startsWithAscii(seg, 4, 'http://ns.adobe.com/xap/1.0/\x00')) {
        xmpPos = pos;
        oldXmp = utf8.decode(Uint8List.sublistView(seg, 33), allowMalformed: true);
      } else {
        otherSegs.add(seg);
      }
      pos += segLen;
    }
    if (sosPos < 0) return data;

    // Determine exact EOI (0xFFD9) before MP4 (stripping Samsung 24B MotionPhoto_Data prefix if present).
    var eoiEnd = mp4Start;
    if (eoiEnd >= 26 && _isSamsungMotionPrefix(data, eoiEnd - 24)) {
      eoiEnd -= 24;
    }
    if (eoiEnd < sosPos + 2 || data[eoiEnd - 2] != 0xFF || data[eoiEnd - 1] != 0xD9) {
      return data;
    }

    // Fast path: already clean (EXIF before XMP, EOI directly before MP4, no SEFT, double-quote lengths match).
    final mp4End = mp4Start + mp4Len;
    final hasCleanTail = mp4End == data.length && eoiEnd == mp4Start;
    final hasCleanOrder = xmpPos >= 0 && (exifPos < 0 || exifPos < xmpPos);
    final hasCleanXmp = oldXmp != null &&
        !oldXmp.contains("'") &&
        oldXmp.contains('Item:Mime="video/mp4"') &&
        oldXmp.contains('Item:Length="$mp4Len"') &&
        oldXmp.contains('Item:Padding="0"') &&
        (!oldXmp.contains('OpCamera:VideoLength=') || oldXmp.contains('OpCamera:VideoLength="$mp4Len"'));
    if (hasCleanTail && hasCleanOrder && hasCleanXmp) {
      return data;
    }

    final tsMatch = RegExp(r'PresentationTimestampUs=["\x27](\d+)["\x27]').firstMatch(oldXmp ?? '');
    final tsUs = tsMatch != null ? tsMatch.group(1)! : '0';
    final xml = '<x:xmpmeta xmlns:x="adobe:ns:meta/">'
        '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
        '<rdf:Description rdf:about=""'
        ' xmlns:GCamera="http://ns.google.com/photos/1.0/camera/"'
        ' xmlns:OpCamera="http://ns.oplus.com/photos/1.0/camera/"'
        ' xmlns:Container="http://ns.google.com/photos/1.0/container/"'
        ' xmlns:Item="http://ns.google.com/photos/1.0/container/item/"'
        ' GCamera:MotionPhoto="1" GCamera:MotionPhotoVersion="1"'
        ' GCamera:MotionPhotoPresentationTimestampUs="$tsUs"'
        ' OpCamera:MotionPhotoPrimaryPresentationTimestampUs="$tsUs"'
        ' OpCamera:MotionPhotoOwner="oplus" OpCamera:OLivePhotoVersion="2"'
        ' OpCamera:VideoLength="$mp4Len">'
        '<Container:Directory><rdf:Seq>'
        '<rdf:li rdf:parseType="Resource"><Container:Item Item:Semantic="Primary"'
        ' Item:Mime="image/jpeg" Item:Length="0" Item:Padding="0"/></rdf:li>'
        '<rdf:li rdf:parseType="Resource"><Container:Item Item:Semantic="MotionPhoto"'
        ' Item:Mime="video/mp4" Item:Length="$mp4Len" Item:Padding="0"/></rdf:li>'
        '</rdf:Seq></Container:Directory></rdf:Description></rdf:RDF></x:xmpmeta>';
    final xmpPayload = <int>[
      ...latin1.encode('http://ns.adobe.com/xap/1.0/\x00'),
      ...utf8.encode(xml),
    ];
    final xmpSegLen = xmpPayload.length + 2;
    if (xmpSegLen > 0xFFFF) return data;

    final out = BytesBuilder(copy: false);
    out.add(const [0xFF, 0xD8]);
    if (exifSeg != null) out.add(exifSeg);
    out.add([0xFF, 0xE1, (xmpSegLen >> 8) & 0xFF, xmpSegLen & 0xFF]);
    out.add(xmpPayload);
    for (final seg in otherSegs) {
      out.add(seg);
    }
    out.add(Uint8List.sublistView(data, sosPos, eoiEnd));
    out.add(mp4Bytes);
    return out.takeBytes();
  }

  static bool _startsWithAscii(Uint8List data, int offset, String ascii) {
    if (offset + ascii.length > data.length) return false;
    for (var i = 0; i < ascii.length; i++) {
      if (data[offset + i] != ascii.codeUnitAt(i)) return false;
    }
    return true;
  }

  static bool _isSamsungMotionPrefix(Uint8List data, int offset) {
    return offset >= 0 &&
        offset + 24 <= data.length &&
        data[offset] == 0x00 &&
        data[offset + 1] == 0x00 &&
        data[offset + 2] == 0x30 &&
        data[offset + 3] == 0x0A &&
        _startsWithAscii(data, offset + 8, 'MotionPhoto_Data');
  }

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
