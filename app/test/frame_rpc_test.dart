import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/core/frame_rpc.dart';
import 'package:halolab_z30_studio/core/spektra_host_client.dart';

void main() {
  group('FrameRpc codec', () {
    test('encodes and decodes a single frame without payload', () {
      final raw = encodeFrameRpc({
        'protocol': '1.0.0',
        'type': 'request',
        'requestId': 'req-1',
        'method': 'initialize',
        'params': {'preferredDevice': 'auto'},
      });

      final decoder = FrameRpcDecoder();
      final frames = decoder.add(raw);
      expect(frames.length, 1);
      expect(frames[0].header['method'], 'initialize');
      expect(frames[0].header['requestId'], 'req-1');
      expect(frames[0].payload, isEmpty);
    });

    test('encodes and decodes a frame with binary payload', () {
      final payload = Uint8List.fromList([0, 127, 128, 255, 10, 20, 30, 40]);
      final raw = encodeFrameRpc({'ok': true, 'width': 2, 'height': 1}, payload);

      final decoder = FrameRpcDecoder();
      final frames = decoder.add(raw);
      expect(frames.length, 1);
      expect(frames[0].header['ok'], isTrue);
      expect(frames[0].payload, payload);
    });

    test('handles coalesced frames (sticky packets) in one chunk', () {
      final f1 = encodeFrameRpc({'id': 1, 'method': 'a'});
      final f2 = encodeFrameRpc(
        {'id': 2, 'method': 'b'},
        Uint8List.fromList([9, 8, 7, 6]),
      );
      final f3 = encodeFrameRpc({'id': 3, 'ok': true, 'msg': '中文测试'});
      final merged = Uint8List.fromList([...f1, ...f2, ...f3]);

      final decoder = FrameRpcDecoder();
      final frames = decoder.add(merged);
      expect(frames.length, 3);
      expect(frames[0].header['id'], 1);
      expect(frames[0].payload, isEmpty);
      expect(frames[1].header['id'], 2);
      expect(frames[1].payload, Uint8List.fromList([9, 8, 7, 6]));
      expect(frames[2].header['msg'], '中文测试');
    });

    test('handles multi-segment split packets byte by byte', () {
      final payload = Uint8List.fromList(List<int>.generate(16, (i) => i * 11));
      final combined = Uint8List.fromList([
        ...encodeFrameRpc({'seq': 1}, payload),
        ...encodeFrameRpc({'seq': 2, 'note': 'split'}),
      ]);

      final decoder = FrameRpcDecoder();
      final collected = <FrameRpcDecoded>[];
      for (var i = 0; i < combined.length; i++) {
        collected.addAll(decoder.add([combined[i]]));
      }

      expect(collected.length, 2);
      expect(collected[0].header['seq'], 1);
      expect(collected[0].payload, payload);
      expect(collected[1].header['seq'], 2);
      expect(collected[1].header['note'], 'split');
    });

    test('rejects oversized header length', () {
      final bad = Uint8List(8);
      ByteData.sublistView(bad).setUint32(
        0,
        FrameRpcDecoder.defaultMaxHeaderBytes + 1,
        Endian.little,
      );
      final decoder = FrameRpcDecoder();
      expect(() => decoder.add(bad), throwsFormatException);
    });

    test('rejects oversized payload length', () {
      final bad = Uint8List(8);
      final bd = ByteData.sublistView(bad);
      bd.setUint32(0, 2, Endian.little);
      bd.setUint32(4, FrameRpcDecoder.defaultMaxPayloadBytes + 1, Endian.little);
      final decoder = FrameRpcDecoder();
      expect(() => decoder.add(bad), throwsFormatException);
    });

    test('rejects invalid JSON and non-object JSON header', () {
      final badJson = utf8.encode('{not-json');
      final f1 = Uint8List(8 + badJson.length);
      ByteData.sublistView(f1).setUint32(0, badJson.length, Endian.little);
      f1.setRange(8, f1.length, badJson);
      expect(() => FrameRpcDecoder().add(f1), throwsFormatException);

      final listJson = utf8.encode('[1, 2, 3]');
      final f2 = Uint8List(8 + listJson.length);
      ByteData.sublistView(f2).setUint32(0, listJson.length, Endian.little);
      f2.setRange(8, f2.length, listJson);
      expect(() => FrameRpcDecoder().add(f2), throwsFormatException);
    });

    test('clear drops partial buffered bytes cleanly', () {
      final decoder = FrameRpcDecoder();
      final f = encodeFrameRpc({'ok': true});
      expect(decoder.add(f.sublist(0, 6)), isEmpty);
      decoder.clear();
      final decoded = decoder.add(f);
      expect(decoded.length, 1);
      expect(decoded[0].header['ok'], isTrue);
    });

    test('SpektraFrameDecoder stays compatible with 32 MiB header limit', () {
      final d = SpektraFrameDecoder();
      expect(d.maxHeaderBytes, 32 * 1024 * 1024);
      final f = encodeSpektraFrame({'id': 7, 'method': 'hello'});
      final out = d.add(f);
      expect(out.length, 1);
      expect(out[0].header['id'], 7);
    });
  });
}
