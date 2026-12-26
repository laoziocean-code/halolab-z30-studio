import 'dart:typed_data';

/// Dart codec for `0x5047` ('GP') `POSE.BIN` tables (mirrors `rust/crates/z30_pose`).
class PoseSegment {
  const PoseSegment(this.x0, this.y0, this.x1, this.y1);
  final int x0;
  final int y0;
  final int x1;
  final int y1;
}

class PoseTableData {
  PoseTableData(this.poses);
  final List<List<PoseSegment>> poses;

  static const int magic = 0x5047;
  static const int coordMax = 1000;
  static const int maxBytes = 65536;
  static const int maxCount = 60;

  static const List<String> defaultCatLabels = [
    '怼脸甜妹 (CUTE)',
    '氛围侧颜 (MOOD)',
    '显腿站姿 (TALL)',
    '探店坐姿 (CAFE)',
    '街拍动态 (WALK)',
    '海边旅拍 (SEA)',
  ];

  static const List<String> defaultPoseNames = [
    '单手托腮', '歪头比耶', '双手捧脸', '脸颊比心', '捂嘴偷笑',
    '侧颜回眸', '伸手遮阳', '耳后撩发', '墨镜拉低', '捧花半身',
    '叉腰S弯', '交叉步显高', '俏皮翘脚', '靠墙单腿', '俏皮前倾',
    '趴桌托腮', '捧杯吹气', '窗边侧望', '椅子斜伸腿', '台阶托腮坐',
    '过街回眸', '提裙转圈', '漫步抓拍', '街头蹲拍', '轻盈跳起',
    '扶帽回眸', '提裙踩浪', '背影张臂', '沙滩抱膝', '逆光伸懒腰',
  ];

  static PoseTableData parse(Uint8List bytes) {
    if (bytes.length < 8 || bytes.length > maxBytes) {
      throw FormatException('POSE.BIN 长度超出范围: ${bytes.length}');
    }
    final bd = ByteData.sublistView(bytes);
    final m = bd.getUint16(0, Endian.little);
    if (m != magic) {
      throw FormatException('无效 Magic: 0x${m.toRadixString(16)}（期望 0x5047）');
    }
    final count = bd.getUint16(2, Endian.little);
    if (count == 0 || count > maxCount) {
      throw FormatException('无效姿势数量: $count');
    }
    final headerEnd = 4 + count * 2;
    if (headerEnd > bytes.length) {
      throw const FormatException('头部截断');
    }
    final poses = <List<PoseSegment>>[];
    for (var i = 0; i < count; i++) {
      final off = bd.getUint16(4 + i * 2, Endian.little);
      if (off % 2 != 0 || off < headerEnd || off + 4 > bytes.length) {
        throw FormatException('姿势 #$i 偏移非法: $off');
      }
      final segCount = bd.getUint16(off, Endian.little);
      if (off + 4 + segCount * 8 > bytes.length) {
        throw FormatException('姿势 #$i 线段截断');
      }
      final segs = <PoseSegment>[];
      for (var s = 0; s < segCount; s++) {
        final base = off + 4 + s * 8;
        final x0 = bd.getUint16(base, Endian.little);
        final y0 = bd.getUint16(base + 2, Endian.little);
        final x1 = bd.getUint16(base + 4, Endian.little);
        final y1 = bd.getUint16(base + 6, Endian.little);
        if (x0 > coordMax || y0 > coordMax || x1 > coordMax || y1 > coordMax) {
          throw FormatException('姿势 #$i 坐标越界 (>1000)');
        }
        segs.add(PoseSegment(x0, y0, x1, y1));
      }
      poses.add(segs);
    }
    return PoseTableData(poses);
  }

  Uint8List encode() {
    final count = poses.length;
    if (count == 0 || count > maxCount) {
      throw const FormatException('姿势数量需在 1..$maxCount 之间');
    }
    final headerLen = 4 + count * 2;
    final body = BytesBuilder();
    final offsets = <int>[];
    for (final segs in poses) {
      final absOff = headerLen + body.length;
      if (absOff > 0xFFFF) throw const FormatException('表偏移超出 u16');
      offsets.add(absOff);
      final rh = ByteData(4)
        ..setUint16(0, segs.length, Endian.little)
        ..setUint16(2, 0, Endian.little);
      body.add(rh.buffer.asUint8List());
      for (final seg in segs) {
        final sb = ByteData(8)
          ..setUint16(0, seg.x0.clamp(0, coordMax), Endian.little)
          ..setUint16(2, seg.y0.clamp(0, coordMax), Endian.little)
          ..setUint16(4, seg.x1.clamp(0, coordMax), Endian.little)
          ..setUint16(6, seg.y1.clamp(0, coordMax), Endian.little);
        body.add(sb.buffer.asUint8List());
      }
    }
    final total = headerLen + body.length;
    if (total > maxBytes) {
      throw FormatException('生成的 POSE.BIN 超过 64 KiB: $total B');
    }
    final out = BytesBuilder();
    final hdr = ByteData(headerLen)
      ..setUint16(0, magic, Endian.little)
      ..setUint16(2, count, Endian.little);
    for (var i = 0; i < count; i++) {
      hdr.setUint16(4 + i * 2, offsets[i], Endian.little);
    }
    out.add(hdr.buffer.asUint8List());
    out.add(body.toBytes());
    return out.toBytes();
  }
}
