import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:z30_ptpip/z30_ptpip.dart';

/// Lightweight loopback mock PTP/IP server to verify handshake, CRC32, and chunked writes.
Future<({
  int port,
  Map<String, Uint8List> written,
  Uint8List? Function() seenGuid,
  int? Function() lastAssoc,
  int Function() probeResponses,
  Future<void> Function() close,
})> _startMockServer() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final written = <String, Uint8List>{};
  final cur = BytesBuilder();
  String? curTarget;
  int? curCrc;
  int connSeq = 0;
  Uint8List? seenGuid;
  int? lastAssocParam;
  int probeResponses = 0;

  server.listen((sock) {
    final buf = BytesBuilder(copy: false);
    int lastTx = 1;
    sock.listen((chunk) {
      buf.add(chunk);
      while (true) {
        final bytes = buf.toBytes();
        if (bytes.length < 8) break;
        final bd = ByteData.sublistView(bytes);
        final len = bd.getUint32(0, Endian.little);
        if (bytes.length < len) break;
        final frame = Uint8List.fromList(bytes.sublist(0, len));
        final rest = bytes.sublist(len);
        buf.clear();
        if (rest.isNotEmpty) buf.add(rest);

        final pkt = PtpIpPacket.decode(frame);
        if (pkt.type == PtpIpPacketType.initCommandRequest) {
          seenGuid = Uint8List.fromList(pkt.payload.sublist(0, 16));
          final ack = ByteData(4)..setUint32(0, ++connSeq, Endian.little);
          sock.add(PtpIpPacket(PtpIpPacketType.initCommandAck, ack.buffer.asUint8List()).encode());
        } else if (pkt.type == PtpIpPacketType.initEventRequest) {
          sock.add(PtpIpPacket(PtpIpPacketType.initEventAck, Uint8List(0)).encode());
          // Immediately send a ProbeRequest to verify client replies ProbeResponse.
          sock.add(PtpIpPacket(PtpIpPacketType.probeRequest, Uint8List(0)).encode());
        } else if (pkt.type == PtpIpPacketType.probeResponse) {
          probeResponses++;
        } else if (pkt.type == PtpIpPacketType.cmdRequest) {
          final rbd = ByteData.sublistView(pkt.payload);
          final op = rbd.getUint16(4, Endian.little);
          lastTx = rbd.getUint32(6, Endian.little);
          final params = <int>[];
          for (var i = 10; i + 4 <= pkt.payload.length; i += 4) {
            params.add(rbd.getUint32(i, Endian.little));
          }
          void reply(int code, [Uint8List? data]) {
            if (data != null) {
              final start = ByteData(12)
                ..setUint32(0, lastTx, Endian.little)
                ..setUint64(4, data.length, Endian.little);
              sock.add(PtpIpPacket(PtpIpPacketType.startData, start.buffer.asUint8List()).encode());
              final d = BytesBuilder()
                ..add((ByteData(4)..setUint32(0, lastTx, Endian.little)).buffer.asUint8List())
                ..add(data);
              sock.add(PtpIpPacket(PtpIpPacketType.endData, d.toBytes()).encode());
            }
            final r = ByteData(6)
              ..setUint16(0, code, Endian.little)
              ..setUint32(2, lastTx, Endian.little);
            sock.add(PtpIpPacket(PtpIpPacketType.cmdResponse, r.buffer.asUint8List()).encode());
          }

          if (op == PtpStandardOp.openSession) {
            reply(PtpResponseCode.ok);
          } else if (op == PtpStandardOp.getObjectHandles) {
            lastAssocParam = params.length >= 3 ? params[2] : -1;
            final out = ByteData(12)
              ..setUint32(0, 2, Endian.little)
              ..setUint32(4, 0x1001, Endian.little)
              ..setUint32(8, 0x1002, Endian.little);
            reply(PtpResponseCode.ok, out.buffer.asUint8List());
          } else if (op == PtpNikonOp.getLiveViewImage) {
            // 384-byte Nikon header + minimal valid JPEG frame.
            final lv = Uint8List(384 + 70);
            lv[384] = 0xFF;
            lv[385] = 0xD8;
            lv[386] = 0xFF;
            lv[387] = 0xE0;
            lv[lv.length - 2] = 0xFF;
            lv[lv.length - 1] = 0xD9;
            reply(PtpResponseCode.ok, lv);
          } else if (op == WlExtOp.getCaps) {
            reply(
              PtpResponseCode.ok,
              Uint8List.fromList(utf8.encode('{"protocol":1,"resident_id":"0x6926a9df","pose_override":true}')),
            );
          } else if (op == WlExtOp.beginWrite) {
            cur.clear();
            curTarget = 'kind${params[0]}_slot${params[1]}';
            curCrc = params[3];
            reply(PtpResponseCode.ok);
          } else if (op == WlExtOp.writeChunk) {
            // Response is sent after endData arrives.
          } else if (op == WlExtOp.commitWrite) {
            final all = cur.toBytes();
            final ok = Crc32.compute(all) == curCrc;
            if (ok && curTarget != null) {
              written[curTarget!] = all;
              reply(PtpResponseCode.ok);
            } else {
              reply(PtpResponseCode.generalError);
            }
          } else {
            reply(PtpResponseCode.ok);
          }
        } else if (pkt.type == PtpIpPacketType.data || pkt.type == PtpIpPacketType.endData) {
          cur.add(Uint8List.sublistView(pkt.payload, 4));
          if (pkt.type == PtpIpPacketType.endData) {
            final r = ByteData(6)
              ..setUint16(0, PtpResponseCode.ok, Endian.little)
              ..setUint32(2, lastTx, Endian.little);
            sock.add(PtpIpPacket(PtpIpPacketType.cmdResponse, r.buffer.asUint8List()).encode());
          }
        }
      }
    });
  });

  return (
    port: server.port,
    written: written,
    seenGuid: () => seenGuid,
    lastAssoc: () => lastAssocParam,
    probeResponses: () => probeResponses,
    close: server.close,
  );
}

void main() {
  test('CRC32 matches IEEE test vector', () {
    expect(Crc32.compute(Uint8List.fromList(utf8.encode('123456789'))), 0xCBF43926);
  });

  test('PtpIpClient zero GUID, probe keepalive, handles=0x0, LiveView JPEG & write', () async {
    final mock = await _startMockServer();
    addTearDown(mock.close);

    final client = PtpIpClient(host: '127.0.0.1', port: mock.port);
    addTearDown(client.disconnect);

    await client.connect();
    await client.openSession();
    // Verify all-zero 16-byte GUID required by Z30 hardware.
    expect(mock.seenGuid(), Uint8List(16));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(mock.probeResponses(), greaterThanOrEqualTo(1));

    // Verify GetObjectHandles defaults to association=0x00000000 (all card photos).
    final handles = await client.listAllObjectHandles(0x00010001);
    expect(handles, [0x1001, 0x1002]);
    expect(mock.lastAssoc(), 0x00000000);

    // Verify Nikon Live View JPEG extraction strips 384-byte header cleanly.
    await client.startLiveView();
    final frame = await client.getLiveViewImage();
    expect(frame, isNotNull);
    expect(frame!.length, 70);
    expect(frame[0], 0xFF);
    expect(frame[1], 0xD8);
    expect(frame[frame.length - 2], 0xFF);
    expect(frame[frame.length - 1], 0xD9);
    await client.endLiveView();

    final caps = await client.getHaloLabCaps();
    expect(caps['resident_id'], '0x6926a9df');
    expect(caps['pose_override'], isTrue);

    final payload = Uint8List.fromList(List.generate(40000, (i) => i & 0xFF));
    await client.writeExtFile(WlExtKind.poseBin, 0, payload);
    expect(mock.written['kind4_slot0'], payload);
  });
}
