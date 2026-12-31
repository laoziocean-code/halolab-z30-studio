import 'dart:typed_data';
import 'package:test/test.dart';
import 'package:z30_ptpip/z30_ptpip.dart';

void main() {
  test('packet encode/decode roundtrip', () {
    final pkt = PtpIpPacket(
      PtpIpPacketType.cmdRequest,
      Uint8List.fromList([1, 2, 3, 4]),
    );
    final decoded = PtpIpPacket.decode(pkt.encode());
    expect(decoded.type, PtpIpPacketType.cmdRequest);
    expect(decoded.payload, [1, 2, 3, 4]);
  });

  test('private IPv4 validation', () {
    expect(PtpIpPacket.isPrivateCameraIp('192.168.1.1'), isTrue);
    expect(PtpIpPacket.isPrivateCameraIp('172.16.0.5'), isTrue);
    expect(PtpIpPacket.isPrivateCameraIp('8.8.8.8'), isFalse);
  });

  test('extended slot whitelist bounds', () {
    expect(WlExtKind.np3DirectIsp.isValidSlot(1), isTrue);
    expect(WlExtKind.np3DirectIsp.isValidSlot(16), isTrue);
    expect(WlExtKind.np3DirectIsp.isValidSlot(32), isTrue);
    expect(WlExtKind.np3DirectIsp.isValidSlot(33), isFalse);
    expect(WlExtKind.photoLut.isValidSlot(1), isTrue);
    expect(WlExtKind.photoLut.isValidSlot(32), isTrue);
    expect(WlExtKind.photoLut.isValidSlot(33), isFalse);
    expect(WlExtKind.poseBin.isValidSlot(0), isTrue);
    expect(WlExtKind.poseBin.isValidSlot(1), isFalse);
  });
}
