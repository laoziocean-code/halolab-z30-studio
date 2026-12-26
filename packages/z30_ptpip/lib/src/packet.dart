import 'dart:typed_data';

/// Little-endian PTP/IP packet framing helper (`[u32 length][u32 type][payload]`).
class PtpIpPacket {
  PtpIpPacket(this.type, this.payload);

  final int type;
  final Uint8List payload;

  static const int defaultPort = 15740;
  static const int maxPacketBytes = 64 * 1024 + 20;

  Uint8List encode() {
    final total = 8 + payload.length;
    final out = Uint8List(total);
    final bd = ByteData.sublistView(out);
    bd.setUint32(0, total, Endian.little);
    bd.setUint32(4, type, Endian.little);
    out.setRange(8, total, payload);
    return out;
  }

  static PtpIpPacket decode(Uint8List frame) {
    if (frame.length < 8) {
      throw FormatException('PTP/IP frame shorter than 8 bytes: ${frame.length}');
    }
    final bd = ByteData.sublistView(frame);
    final length = bd.getUint32(0, Endian.little);
    final type = bd.getUint32(4, Endian.little);
    if (length != frame.length) {
      throw FormatException('PTP/IP length mismatch: header=$length actual=${frame.length}');
    }
    return PtpIpPacket(type, Uint8List.sublistView(frame, 8));
  }

  /// Checks whether an IPv4 address belongs to RFC1918/link-local/loopback.
  /// Mirrors the local-network guard in `tools/camera_wireless_ptpip.py`.
  static bool isPrivateCameraIp(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return false;
    final octets = parts.map(int.tryParse).toList();
    if (octets.any((v) => v == null || v < 0 || v > 255)) return false;
    final a = octets[0]!, b = octets[1]!;
    return a == 10 ||
        a == 127 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168) ||
        (a == 169 && b == 254);
  }
}
