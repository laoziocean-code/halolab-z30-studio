import 'dart:typed_data';

/// Lightweight pure-Dart EXIF reader for Nikon Z30 JPEG / Live Photo bytes.
/// Parses Model, FocalLength, FNumber, ExposureTime, ISO, and DateTimeOriginal
/// directly from the APP1 Exif TIFF block without external dependencies.
class PhotoExifSummary {
  const PhotoExifSummary({
    this.model,
    this.focalMm,
    this.aperture,
    this.shutter,
    this.iso,
    this.dateTime,
  });

  final String? model;
  final String? focalMm;
  final String? aperture;
  final String? shutter;
  final int? iso;
  final String? dateTime;

  bool get isEmpty =>
      focalMm == null && aperture == null && shutter == null && iso == null && dateTime == null;

  String get compactLine {
    final parts = <String>[
      if (focalMm != null) focalMm!,
      if (aperture != null) aperture!,
      if (shutter != null) shutter!,
      if (iso != null) 'ISO $iso',
    ];
    return parts.join(' · ');
  }
}

class JpegExifReader {
  static PhotoExifSummary? parse(Uint8List bytes) {
    if (bytes.length < 32 || bytes[0] != 0xFF || bytes[1] != 0xD8) return null;
    var pos = 2;
    while (pos + 4 <= bytes.length) {
      if (bytes[pos] != 0xFF) break;
      final marker = bytes[pos + 1];
      if (marker == 0xDA || marker == 0xD9) break;
      final segLen = (bytes[pos + 2] << 8) | bytes[pos + 3];
      if (segLen < 2 || pos + 2 + segLen > bytes.length) break;
      if (marker == 0xE1 &&
          segLen >= 14 &&
          bytes[pos + 4] == 0x45 && // E
          bytes[pos + 5] == 0x78 && // x
          bytes[pos + 6] == 0x69 && // i
          bytes[pos + 7] == 0x66 && // f
          bytes[pos + 8] == 0x00 &&
          bytes[pos + 9] == 0x00) {
        return _parseTiff(bytes, pos + 10, segLen - 8);
      }
      pos += 2 + segLen;
    }
    return null;
  }

  static PhotoExifSummary? _parseTiff(Uint8List bytes, int tiffStart, int maxLen) {
    if (maxLen < 16 || tiffStart + maxLen > bytes.length) return null;
    final endian = (bytes[tiffStart] == 0x49 && bytes[tiffStart + 1] == 0x49)
        ? Endian.little
        : (bytes[tiffStart] == 0x4D && bytes[tiffStart + 1] == 0x4D)
            ? Endian.big
            : null;
    if (endian == null) return null;
    final bd = ByteData.sublistView(bytes, tiffStart, tiffStart + maxLen);
    if (bd.getUint16(2, endian) != 42) return null;
    final ifd0Off = bd.getUint32(4, endian);

    String? model;
    String? focalMm;
    String? aperture;
    String? shutter;
    int? iso;
    String? dateTime;
    int? exifIfdOff;

    String? readAscii(int count, int valOff) {
      final start = count <= 4 ? valOff : bd.getUint32(valOff, endian);
      if (start < 0 || start + count > maxLen) return null;
      final codes = <int>[];
      for (var i = 0; i < count; i++) {
        final b = bd.getUint8(start + i);
        if (b == 0) break;
        if (b >= 32 && b <= 126) codes.add(b);
      }
      final s = String.fromCharCodes(codes).trim();
      return s.isEmpty ? null : s;
    }

    (int num, int den)? readRational(int valOff) {
      final off = bd.getUint32(valOff, endian);
      if (off < 0 || off + 8 > maxLen) return null;
      final n = bd.getUint32(off, endian);
      final d = bd.getUint32(off + 4, endian);
      if (d == 0) return null;
      return (n, d);
    }

    void walkIfd(int ifdOff, bool isExifSub) {
      if (ifdOff <= 0 || ifdOff + 2 > maxLen) return;
      final count = bd.getUint16(ifdOff, endian);
      var off = ifdOff + 2;
      for (var i = 0; i < count && off + 12 <= maxLen; i++, off += 12) {
        final tag = bd.getUint16(off, endian);
        final type = bd.getUint16(off + 2, endian);
        final cnt = bd.getUint32(off + 4, endian);
        final valOff = off + 8;

        if (!isExifSub) {
          if (tag == 0x0110 && type == 2) {
            model = readAscii(cnt, valOff);
          } else if (tag == 0x8769) {
            exifIfdOff = bd.getUint32(valOff, endian);
          }
        } else {
          switch (tag) {
            case 0x829A: // ExposureTime
              final r = readRational(valOff);
              if (r != null) {
                final sec = r.$1 / r.$2;
                if (sec >= 1.0) {
                  shutter = '${sec.toStringAsFixed(sec % 1 == 0 ? 0 : 1)}s';
                } else if (sec > 0) {
                  final inv = (1.0 / sec).round();
                  shutter = '1/${inv}s';
                }
              }
              break;
            case 0x829D: // FNumber
              final r = readRational(valOff);
              if (r != null) {
                final f = r.$1 / r.$2;
                aperture = 'f/${f.toStringAsFixed(f % 1 == 0 ? 0 : 1)}';
              }
              break;
            case 0x8827: // ISOSpeedRatings
              if (type == 3) {
                iso = bd.getUint16(valOff, endian);
              } else if (type == 4) {
                iso = bd.getUint32(valOff, endian);
              }
              break;
            case 0x920A: // FocalLength
              final r = readRational(valOff);
              if (r != null) {
                final mm = r.$1 / r.$2;
                focalMm = '${mm.round()}mm';
              }
              break;
            case 0x9003: // DateTimeOriginal
              if (type == 2) {
                dateTime = readAscii(cnt, valOff);
              }
              break;
          }
        }
      }
    }

    walkIfd(ifd0Off, false);
    if (exifIfdOff != null) {
      walkIfd(exifIfdOff!, true);
    }
    final summary = PhotoExifSummary(
      model: model,
      focalMm: focalMm,
      aperture: aperture,
      shutter: shutter,
      iso: iso,
      dateTime: dateTime,
    );
    return summary.isEmpty ? null : summary;
  }
}
