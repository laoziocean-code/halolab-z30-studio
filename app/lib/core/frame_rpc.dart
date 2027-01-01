import 'dart:convert';
import 'dart:typed_data';

/// 通用二进制帧 RPC 解码结果。
///
/// 帧格式：`[u32 LE headerLen][u32 LE payloadLen][UTF-8 JSON header][raw payload]`。
class FrameRpcDecoded {
  const FrameRpcDecoded(this.header, this.payload);

  final Map<String, dynamic> header;
  final Uint8List payload;
}

/// 将 header 与可选二进制 payload 编码为标准二进制 RPC 帧。
Uint8List encodeFrameRpc(
  Map<String, dynamic> header, [
  Uint8List? payload,
]) {
  final jsonBytes = utf8.encode(jsonEncode(header));
  final payloadBytes = payload ?? const <int>[];
  final payloadLen = payloadBytes.length;
  final out = Uint8List(8 + jsonBytes.length + payloadLen);
  final bd = ByteData.sublistView(out);
  bd.setUint32(0, jsonBytes.length, Endian.little);
  bd.setUint32(4, payloadLen, Endian.little);
  out.setRange(8, 8 + jsonBytes.length, jsonBytes);
  if (payloadLen > 0) {
    out.setRange(8 + jsonBytes.length, out.length, payloadBytes);
  }
  return out;
}

/// 增量二进制帧解码器，正确处理粘包、跨边界半包以及超大帧防护。
class FrameRpcDecoder {
  FrameRpcDecoder({
    this.maxHeaderBytes = defaultMaxHeaderBytes,
    this.maxPayloadBytes = defaultMaxPayloadBytes,
    this.label = 'RPC 宿主',
  });

  static const int defaultMaxHeaderBytes = 16 * 1024 * 1024;
  static const int defaultMaxPayloadBytes = 128 * 1024 * 1024;

  final int maxHeaderBytes;
  final int maxPayloadBytes;
  final String label;

  final BytesBuilder _buffer = BytesBuilder(copy: false);

  List<FrameRpcDecoded> add(List<int> chunk) {
    _buffer.add(chunk);
    final data = _buffer.takeBytes();
    final frames = <FrameRpcDecoded>[];
    var offset = 0;

    while (data.length - offset >= 8) {
      final bd = ByteData.sublistView(data, offset, offset + 8);
      final headerLen = bd.getUint32(0, Endian.little);
      final payloadLen = bd.getUint32(4, Endian.little);
      if (headerLen > maxHeaderBytes || payloadLen > maxPayloadBytes) {
        throw FormatException('$label返回了超出上限的数据帧');
      }
      final totalLen = 8 + headerLen + payloadLen;
      if (data.length - offset < totalLen) break;

      final headerBytes = data.sublist(offset + 8, offset + 8 + headerLen);
      final payloadBytes = payloadLen > 0
          ? Uint8List.fromList(
              data.sublist(offset + 8 + headerLen, offset + totalLen),
            )
          : Uint8List(0);
      final dynamic decoded;
      try {
        decoded = jsonDecode(utf8.decode(headerBytes));
      } on FormatException catch (e) {
        throw FormatException('$label响应头不是合法 UTF-8 JSON：${e.message}');
      }
      if (decoded is! Map<String, dynamic>) {
        throw FormatException('$label响应头不是 JSON 对象');
      }
      frames.add(FrameRpcDecoded(decoded, payloadBytes));
      offset += totalLen;
    }

    if (offset < data.length) {
      _buffer.add(data.sublist(offset));
    }
    return frames;
  }

  void clear() {
    _buffer.clear();
  }
}
