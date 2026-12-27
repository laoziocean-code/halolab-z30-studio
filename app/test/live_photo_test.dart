import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/core/live_photo.dart';

Uint8List _buildLegacyLvp() {
  final mp4 = Uint8List.fromList([
    0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, // ftyp (24B)
    0x69, 0x73, 0x6F, 0x6D, 0x00, 0x00, 0x02, 0x00,
    0x69, 0x73, 0x6F, 0x6D, 0x6D, 0x70, 0x34, 0x31,
    0x00, 0x00, 0x00, 0x10, 0x6D, 0x64, 0x61, 0x74, // mdat (16B)
    0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
  ]);
  final mp4Len = mp4.length;
  final xml = "<x:xmpmeta xmlns:x='adobe:ns:meta/'>"
      "<rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'><rdf:Description rdf:about=''"
      " xmlns:GCamera='http://ns.google.com/photos/1.0/camera/'"
      " xmlns:OpCamera='http://ns.oplus.com/photos/1.0/camera/'"
      " xmlns:Container='http://ns.google.com/photos/1.0/container/'"
      " xmlns:Item='http://ns.google.com/photos/1.0/container/item/'"
      " GCamera:MotionPhoto='1' GCamera:MotionPhotoVersion='1' GCamera:MotionPhotoPresentationTimestampUs='123456'"
      " OpCamera:MotionPhotoPrimaryPresentationTimestampUs='123456'"
      " OpCamera:MotionPhotoOwner='oplus' OpCamera:OLivePhotoVersion='2' OpCamera:VideoLength='$mp4Len'>"
      "<Container:Directory><rdf:Seq><rdf:li rdf:parseType='Resource'><Container:Item Item:Semantic='Primary'"
      " Item:Mime='image/jpeg' Item:Padding='24'/></rdf:li><rdf:li rdf:parseType='Resource'><Container:Item"
      " Item:Semantic='MotionPhoto' Item:Mime='video/mp4' Item:Length='${mp4Len + 32}' Item:Padding='0'/></rdf:li>"
      "</rdf:Seq></Container:Directory></rdf:Description></rdf:RDF></x:xmpmeta>";
  final xmpPayload = [...latin1.encode('http://ns.adobe.com/xap/1.0/\x00'), ...utf8.encode(xml)];
  final xmpSeg = [0xFF, 0xE1, ((xmpPayload.length + 2) >> 8) & 0xFF, (xmpPayload.length + 2) & 0xFF, ...xmpPayload];

  final exifPayload = [...latin1.encode('Exif\x00\x00ASCII\x00\x00\x00oplus_8388608')];
  final exifSeg = [0xFF, 0xE1, ((exifPayload.length + 2) >> 8) & 0xFF, (exifPayload.length + 2) & 0xFF, ...exifPayload];

  // Minimal SOS..EOI body padded past 1024 bytes so extract() accepts it.
  final sos = [0xFF, 0xDA, 0x00, 0x04, 0x00, 0x00, ...List<int>.filled(240, 0x11), 0xFF, 0xD9];
  final prefix24 = [0x00, 0x00, 0x30, 0x0A, 0x10, 0x00, 0x00, 0x00, ...latin1.encode('MotionPhoto_Data')];
  final seft32 = [...latin1.encode('SEFH'), ...List<int>.filled(24, 0), ...latin1.encode('SEFT')];

  return Uint8List.fromList([0xFF, 0xD8, ...xmpSeg, ...exifSeg, ...sos, ...prefix24, ...mp4, ...seft32]);
}

void main() {
  test('extract handles single-quoted legacy LVP and strips SEFT', () {
    final legacy = _buildLegacyLvp();
    final extracted = LivePhotoParser.extract(legacy);
    expect(extracted, isNotNull);
    expect(extracted!.mp4Bytes.length, 40);
    expect(latin1.decode(extracted.mp4Bytes.sublist(4, 8)), 'ftyp');
  });

  test('normalizeForGallery converts legacy LVP cleanly and is idempotent', () {
    final legacy = _buildLegacyLvp();
    final fixed = LivePhotoParser.normalizeForGallery(legacy);
    expect(fixed, isNot(same(legacy)));

    final text = latin1.decode(fixed, allowInvalid: true);
    final exifIdx = text.indexOf('Exif\x00\x00');
    final xmpIdx = text.indexOf('http://ns.adobe.com/xap/1.0/\x00');
    expect(exifIdx, greaterThan(0));
    expect(xmpIdx, greaterThan(exifIdx));
    expect(text, contains('oplus_8388608'));
    expect(text, contains('OpCamera:VideoLength="40"'));
    expect(text, contains('Item:Length="40"'));
    expect(text, contains('Item:Length="0" Item:Padding="0"'));
    expect(text, contains('GCamera:MotionPhotoPresentationTimestampUs="123456"'));
    expect(text, isNot(contains('MotionPhoto_Data')));
    expect(text, isNot(contains('SEFT')));
    expect(fixed[fixed.length - 42], 0xFF);
    expect(fixed[fixed.length - 41], 0xD9);
    expect(latin1.decode(fixed.sublist(fixed.length - 36, fixed.length - 32)), 'ftyp');

    // Second pass is a zero-copy no-op.
    expect(LivePhotoParser.normalizeForGallery(fixed), same(fixed));
  });

  test('normalizeForGallery leaves plain JPEGs untouched', () {
    final plain = Uint8List.fromList([0xFF, 0xD8, ...List<int>.filled(1200, 0xAA), 0xFF, 0xD9]);
    expect(LivePhotoParser.normalizeForGallery(plain), same(plain));
  });
}
