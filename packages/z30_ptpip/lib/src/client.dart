import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'crc32.dart';
import 'opcodes.dart';
import 'packet.dart';
import 'wl_targets.dart';

class PtpException implements Exception {
  PtpException(this.message, [this.responseCode]);
  final String message;
  final int? responseCode;

  @override
  String toString() => responseCode == null
      ? 'PtpException: $message'
      : 'PtpException(0x${responseCode!.toRadixString(16).toUpperCase()}): $message';
}

class PtpCommandResult {
  PtpCommandResult(this.responseCode, this.params, this.data);
  final int responseCode;
  final List<int> params;
  final Uint8List data;
}

class PtpObjectInfo {
  PtpObjectInfo({
    required this.handle,
    required this.filename,
    required this.compressedSize,
    required this.objectFormat,
    this.captureDate,
  });

  final int handle;
  final String filename;
  final int compressedSize;
  final int objectFormat;
  final DateTime? captureDate;

  bool get isAssociation => objectFormat == 0x3001;
  bool get isJpeg =>
      objectFormat == 0x3801 ||
      filename.toLowerCase().endsWith('.jpg') ||
      filename.toLowerCase().endsWith('.jpeg');
  bool get isRaw =>
      objectFormat == 0x3000 ||
      objectFormat == 0xB101 ||
      filename.toLowerCase().endsWith('.nef');
  bool get isVideo =>
      objectFormat == 0x300D ||
      objectFormat == 0xB982 ||
      filename.toLowerCase().endsWith('.mov') ||
      filename.toLowerCase().endsWith('.mp4');
}

class _FrameReader {
  _FrameReader(this._socket) {
    _sub = _socket.listen(
      _onData,
      onError: _onError,
      onDone: _onDone,
      cancelOnError: true,
    );
  }

  final Socket _socket;
  late final StreamSubscription<Uint8List> _sub;
  final List<Uint8List> _chunks = [];
  int _headOffset = 0;
  int _bufferedBytes = 0;
  final List<Completer<PtpIpPacket>> _waiters = [];
  bool _closed = false;
  Object? _error;

  void _onData(Uint8List chunk) {
    if (chunk.isEmpty) return;
    _chunks.add(chunk);
    _bufferedBytes += chunk.length;
    _pump();
  }

  void _onError(Object err) {
    _error = err;
    _closed = true;
    _failAll(PtpException('Socket error: $err'));
  }

  void _onDone() {
    _closed = true;
    _failAll(PtpException('Camera disconnected'));
  }

  void _failAll(Object err) {
    while (_waiters.isNotEmpty) {
      final w = _waiters.removeAt(0);
      if (!w.isCompleted) w.completeError(err);
    }
  }

  int _peekUint32Le() {
    var b0 = 0, b1 = 0, b2 = 0, b3 = 0;
    var need = 0;
    for (var i = 0; i < _chunks.length && need < 4; i++) {
      final c = _chunks[i];
      var off = i == 0 ? _headOffset : 0;
      while (off < c.length && need < 4) {
        final v = c[off++];
        if (need == 0) {
          b0 = v;
        } else if (need == 1) {
          b1 = v;
        } else if (need == 2) {
          b2 = v;
        } else {
          b3 = v;
        }
        need++;
      }
    }
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
  }

  Uint8List _takeBytes(int len) {
    final out = Uint8List(len);
    var written = 0;
    while (written < len) {
      final head = _chunks.first;
      final avail = head.length - _headOffset;
      final take = (len - written) < avail ? (len - written) : avail;
      out.setRange(written, written + take, head, _headOffset);
      written += take;
      _headOffset += take;
      _bufferedBytes -= take;
      if (_headOffset >= head.length) {
        _chunks.removeAt(0);
        _headOffset = 0;
      }
    }
    return out;
  }

  void _pump() {
    while (_waiters.isNotEmpty) {
      if (_bufferedBytes < 8) return;
      final len = _peekUint32Le();
      if (len < 8 || len > 16 * 1024 * 1024) {
        _failAll(PtpException('Invalid PTP/IP packet length: $len'));
        return;
      }
      if (_bufferedBytes < len) return;
      final frame = _takeBytes(len);
      final waiter = _waiters.removeAt(0);
      try {
        waiter.complete(PtpIpPacket.decode(frame));
      } catch (e) {
        waiter.completeError(e);
      }
    }
  }

  Future<PtpIpPacket> nextPacket(Duration timeout) {
    if (_closed && _bufferedBytes < 8) {
      return Future.error(PtpException(_error?.toString() ?? 'Connection closed'));
    }
    final c = Completer<PtpIpPacket>();
    _waiters.add(c);
    _pump();
    return c.future.timeout(timeout, onTimeout: () {
      _waiters.remove(c);
      throw PtpException('Timed out waiting for PTP/IP packet');
    });
  }

  Future<void> close() async {
    _closed = true;
    _chunks.clear();
    _headOffset = 0;
    _bufferedBytes = 0;
    await _sub.cancel();
  }
}

typedef PtpCommandHandler = Future<PtpCommandResult> Function(
  int opcode,
  List<int> params,
  Uint8List? sendData,
  Duration timeout,
);

/// Pure Dart PTP/IP client (TCP 15740) with pluggable custom transport (e.g. USB-C OTG Bulk).
class PtpIpClient {
  PtpIpClient({
    required this.host,
    this.port = PtpIpPacket.defaultPort,
    this.timeout = const Duration(seconds: 12),
    this.friendlyName = 'HaloLabStudio',
  })  : _customHandler = null,
        _customClose = null,
        _customIsConnected = null,
        transportLabel = 'Wi-Fi PTP/IP',
        isUsb = false;

  PtpIpClient.custom({
    required PtpCommandHandler commandHandler,
    Future<void> Function()? onClose,
    bool Function()? isConnectedCheck,
    this.transportLabel = 'USB-C OTG',
    this.isUsb = true,
    this.timeout = const Duration(seconds: 12),
  })  : host = 'usb',
        port = 0,
        friendlyName = 'HaloLabStudio',
        _customHandler = commandHandler,
        _customClose = onClose,
        _customIsConnected = isConnectedCheck;

  final String host;
  final int port;
  final Duration timeout;
  final String friendlyName;
  final String transportLabel;
  final bool isUsb;
  final PtpCommandHandler? _customHandler;
  final Future<void> Function()? _customClose;
  final bool Function()? _customIsConnected;
  bool _customConnected = true;

  Socket? _cmdSock;
  Socket? _evtSock;
  _FrameReader? _cmdReader;
  _FrameReader? _evtReader;
  bool _evtPumpActive = false;
  int _sessionConnId = 0;
  int _txId = 0;
  bool _sessionOpen = false;
  Future<void> _cmdChain = Future.value();
  Future<void> _cmdWriteChain = Future.value();
  Future<void> _evtWriteChain = Future.value();

  Future<void> _sendSerialized(
    Socket sock,
    Uint8List frame, {
    required bool isEvent,
    Duration? timeout,
  }) {
    final prev = isEvent ? _evtWriteChain : _cmdWriteChain;
    final done = Completer<void>();
    if (isEvent) {
      _evtWriteChain = done.future;
    } else {
      _cmdWriteChain = done.future;
    }
    return prev.then((_) async {
      var flushed = false;
      try {
        sock.add(frame);
        await sock.flush().timeout(
          timeout ?? const Duration(seconds: 10),
          onTimeout: () {
            // Destroy stuck socket so no future caller writes into a bound StreamSink.
            try {
              sock.destroy();
            } catch (_) {}
            throw PtpException('发送指令超时，相机连接已重置');
          },
        );
        flushed = true;
      } catch (e) {
        if (!flushed) {
          try {
            sock.destroy();
          } catch (_) {}
        }
        rethrow;
      } finally {
        if (!done.isCompleted) done.complete();
      }
    });
  }

  Future<void> _sendRawAndFlush(
    Socket sock,
    List<Uint8List> frames, {
    required bool isEvent,
    Duration? timeout,
  }) {
    final prev = isEvent ? _evtWriteChain : _cmdWriteChain;
    final done = Completer<void>();
    if (isEvent) {
      _evtWriteChain = done.future;
    } else {
      _cmdWriteChain = done.future;
    }
    return prev.then((_) async {
      var flushed = false;
      try {
        for (final f in frames) {
          sock.add(f);
        }
        await sock.flush().timeout(
          timeout ?? const Duration(seconds: 10),
          onTimeout: () {
            try {
              sock.destroy();
            } catch (_) {}
            throw PtpException('发送指令超时，相机连接已重置');
          },
        );
        flushed = true;
      } catch (e) {
        if (!flushed) {
          try {
            sock.destroy();
          } catch (_) {}
        }
        rethrow;
      } finally {
        if (!done.isCompleted) done.complete();
      }
    });
  }

  bool get isConnected => _customHandler != null
      ? (_customConnected && (_customIsConnected?.call() ?? true))
      : (_cmdSock != null && _evtSock != null);
  bool get isSessionOpen => _sessionOpen;

  Future<void> connect() async {
    if (_customHandler != null) {
      _customConnected = true;
      return;
    }
    if (!PtpIpPacket.isPrivateCameraIp(host)) {
      throw PtpException('仅允许连接局域网/热点私网 IPv4 地址: $host');
    }
    await disconnect();
    _cmdSock = await Socket.connect(host, port, timeout: timeout);
    try {
      _cmdSock!.setOption(SocketOption.tcpNoDelay, true);
    } catch (_) {}
    _cmdReader = _FrameReader(_cmdSock!);

    // InitCommandRequest:
    // Hardware-verified on Nikon Z30 C1.20 (`tools/z30_ptp_xfer.py`):
    // camera rejects non-zero GUIDs with InitFail(reason=1) and expects 16 zero bytes.
    final initPayload = BytesBuilder();
    final guid = Uint8List(16);
    initPayload.add(guid);
    for (final unit in friendlyName.codeUnits) {
      initPayload.add([unit & 0xFF, (unit >> 8) & 0xFF]);
    }
    initPayload.add([0, 0]);
    final ver = ByteData(4)..setUint32(0, 0x00010000, Endian.little);
    initPayload.add(ver.buffer.asUint8List());

    _cmdSock!.add(PtpIpPacket(PtpIpPacketType.initCommandRequest, initPayload.toBytes()).encode());
    await _cmdSock!.flush();

    final ack = await _cmdReader!.nextPacket(timeout);
    if (ack.type != PtpIpPacketType.initCommandAck || ack.payload.length < 4) {
      await disconnect();
      throw PtpException('相机拒绝 Command 握手 (type=0x${ack.type.toRadixString(16)})');
    }
    _sessionConnId = ByteData.sublistView(ack.payload).getUint32(0, Endian.little);

    // Event channel: keep alive and automatically answer ProbeRequest (0x0D -> 0x0E)
    // so Nikon Z30 never drops the session during idle periods.
    _evtSock = await Socket.connect(host, port, timeout: timeout);
    try {
      _evtSock!.setOption(SocketOption.tcpNoDelay, true);
    } catch (_) {}
    _evtReader = _FrameReader(_evtSock!);
    final evtId = ByteData(4)..setUint32(0, _sessionConnId, Endian.little);
    _evtSock!.add(PtpIpPacket(PtpIpPacketType.initEventRequest, evtId.buffer.asUint8List()).encode());
    await _evtSock!.flush();
    final evtAck = await _evtReader!.nextPacket(timeout);
    if (evtAck.type != PtpIpPacketType.initEventAck) {
      await disconnect();
      throw PtpException('相机拒绝 Event 握手 (type=0x${evtAck.type.toRadixString(16)})');
    }
    _startEventKeepAlive();
  }

  void _startEventKeepAlive() {
    final sock = _evtSock;
    final reader = _evtReader;
    if (sock == null || reader == null) return;
    _evtPumpActive = true;
    unawaited(() async {
      while (_evtPumpActive && _evtSock == sock && _evtReader == reader) {
        try {
          final pkt = await reader.nextPacket(const Duration(seconds: 30));
          if (pkt.type == PtpIpPacketType.probeRequest) {
            try {
              await _sendSerialized(
                sock,
                PtpIpPacket(PtpIpPacketType.probeResponse, Uint8List(0)).encode(),
                isEvent: true,
              );
            } catch (_) {
              break;
            }
          }
        } on PtpException catch (e) {
          if (e.message.contains('Timed out')) continue;
          break;
        } catch (_) {
          break;
        }
      }
    }());
  }

  Future<void> disconnect() async {
    if (_customHandler != null) {
      if (_sessionOpen && _customConnected) {
        try {
          await command(PtpStandardOp.closeSession, cmdTimeout: const Duration(seconds: 2));
        } catch (_) {}
        _sessionOpen = false;
      }
      _customConnected = false;
      await _customClose?.call();
      return;
    }
    _evtPumpActive = false;
    if (_sessionOpen && _cmdSock != null) {
      try {
        await command(PtpStandardOp.closeSession, cmdTimeout: const Duration(seconds: 2));
      } catch (_) {}
      _sessionOpen = false;
    }
    try {
      await _evtReader?.close();
    } catch (_) {}
    _evtReader = null;
    try {
      await _cmdReader?.close();
    } catch (_) {}
    _cmdReader = null;
    try {
      await _evtSock?.close();
    } catch (_) {}
    try {
      await _cmdSock?.close();
    } catch (_) {}
    _evtSock = null;
    _cmdSock = null;
  }

  Future<void> openSession([int sessionId = 1]) async {
    final res = await command(PtpStandardOp.openSession, params: [sessionId]);
    if (res.responseCode != PtpResponseCode.ok &&
        res.responseCode != PtpResponseCode.sessionAlreadyOpen) {
      throw PtpException('OpenSession 失败', res.responseCode);
    }
    _sessionOpen = true;
  }

  Future<PtpCommandResult> command(
    int opcode, {
    List<int> params = const [],
    Uint8List? sendData,
    Duration? cmdTimeout,
  }) {
    final prev = _cmdChain;
    final done = Completer<void>();
    _cmdChain = done.future;
    return prev.then((_) async {
      try {
        return await _commandUnlocked(
          opcode,
          params: params,
          sendData: sendData,
          cmdTimeout: cmdTimeout,
        );
      } finally {
        if (!done.isCompleted) done.complete();
      }
    });
  }

  Future<PtpCommandResult> _commandUnlocked(
    int opcode, {
    List<int> params = const [],
    Uint8List? sendData,
    Duration? cmdTimeout,
  }) async {
    final effTimeout = cmdTimeout ?? timeout;
    final custom = _customHandler;
    if (custom != null) {
      if (!_customConnected) {
        throw PtpException('USB 相机已断开');
      }
      return custom(opcode, params, sendData, effTimeout);
    }
    final sock = _cmdSock;
    final reader = _cmdReader;
    if (sock == null || reader == null) {
      throw PtpException('尚未连接相机');
    }
    final tx = ++_txId;
    final dataPhaseInfo = sendData != null ? 2 : 1;

    final req = BytesBuilder();
    final hdr = ByteData(10);
    hdr.setUint32(0, dataPhaseInfo, Endian.little);
    hdr.setUint16(4, opcode, Endian.little);
    hdr.setUint32(6, tx, Endian.little);
    req.add(hdr.buffer.asUint8List());
    for (final p in params) {
      final pb = ByteData(4)..setUint32(0, p & 0xFFFFFFFF, Endian.little);
      req.add(pb.buffer.asUint8List());
    }
    final outFrames = <Uint8List>[
      PtpIpPacket(PtpIpPacketType.cmdRequest, req.toBytes()).encode(),
    ];

    if (sendData != null) {
      final start = ByteData(12);
      start.setUint32(0, tx, Endian.little);
      start.setUint64(4, sendData.length, Endian.little);
      outFrames.add(PtpIpPacket(PtpIpPacketType.startData, start.buffer.asUint8List()).encode());

      const maxChunk = 32 * 1024;
      for (var off = 0; off < sendData.length; off += maxChunk) {
        final end = (off + maxChunk).clamp(0, sendData.length);
        final last = end >= sendData.length;
        final chunk = BytesBuilder();
        final chTx = ByteData(4)..setUint32(0, tx, Endian.little);
        chunk.add(chTx.buffer.asUint8List());
        chunk.add(Uint8List.sublistView(sendData, off, end));
        outFrames.add(PtpIpPacket(
          last ? PtpIpPacketType.endData : PtpIpPacketType.data,
          chunk.toBytes(),
        ).encode());
      }
    }
    await _sendRawAndFlush(sock, outFrames, isEvent: false, timeout: effTimeout);

    final received = BytesBuilder();
    final deadline = DateTime.now().add(effTimeout);
    while (true) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw PtpException('等待相机响应超时 (op=0x${opcode.toRadixString(16).toUpperCase()})');
      }
      final pkt = await reader.nextPacket(remaining);
      if (pkt.type == PtpIpPacketType.probeRequest) {
        try {
          await _sendSerialized(
            sock,
            PtpIpPacket(PtpIpPacketType.probeResponse, Uint8List(0)).encode(),
            isEvent: false,
            timeout: remaining,
          );
        } catch (_) {}
        continue;
      } else if (pkt.type == PtpIpPacketType.startData) {
        continue;
      } else if (pkt.type == PtpIpPacketType.data || pkt.type == PtpIpPacketType.endData) {
        if (pkt.payload.length > 4) {
          received.add(Uint8List.sublistView(pkt.payload, 4));
        }
      } else if (pkt.type == PtpIpPacketType.cmdResponse) {
        if (pkt.payload.length < 6) {
          throw PtpException('CmdResponse 长度异常');
        }
        final bd = ByteData.sublistView(pkt.payload);
        final code = bd.getUint16(0, Endian.little);
        final outParams = <int>[];
        for (var off = 6; off + 4 <= pkt.payload.length; off += 4) {
          outParams.add(bd.getUint32(off, Endian.little));
        }
        return PtpCommandResult(code, outParams, received.toBytes());
      } else if (pkt.type == PtpIpPacketType.cancel) {
        throw PtpException('相机取消了当前传输 (Cancel)');
      } else {
        throw PtpException('收到意外的 PTP/IP 数据包 (type=0x${pkt.type.toRadixString(16)})');
      }
    }
  }

  /// Triggers instant in-memory live reload on the camera (`0x9F85 WlExtReload`).
  Future<bool> reloadHaloLab([int mask = WlReloadMask.autoPending]) async {
    try {
      final res = await command(
        WlExtOp.reload,
        params: [mask],
        cmdTimeout: const Duration(seconds: 8),
      );
      return res.responseCode == PtpResponseCode.ok;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>> getHaloLabCaps({Duration? cmdTimeout}) async {
    final res = await command(
      WlExtOp.getCaps,
      cmdTimeout: cmdTimeout ?? const Duration(seconds: 5),
    );
    if (res.responseCode == PtpResponseCode.operationNotSupported) {
      throw PtpException(
        '当前相机固件未启用 HaloLab 无线写入扩展 (0x9F80)，请先在「固件热更」推送新版 WL.PATCH',
        res.responseCode,
      );
    }
    if (res.responseCode != PtpResponseCode.ok) {
      throw PtpException('相机未响应 0x9F80（请确认已刷入含 ptp_ext 的 WL.PATCH）', res.responseCode);
    }
    final text = utf8.decode(res.data, allowMalformed: true).replaceAll('\x00', '').trim();
    return jsonDecode(text) as Map<String, dynamic>;
  }

  Future<List<int>> getStorageIds() async {
    final res = await command(PtpStandardOp.getStorageIds);
    if (res.responseCode != PtpResponseCode.ok || res.data.length < 4) {
      throw PtpException('GetStorageIds 失败', res.responseCode);
    }
    final bd = ByteData.sublistView(res.data);
    final count = bd.getUint32(0, Endian.little);
    final ids = <int>[];
    for (var i = 0; i < count && 4 + (i + 1) * 4 <= res.data.length; i++) {
      ids.add(bd.getUint32(4 + i * 4, Endian.little));
    }
    return ids;
  }

  /// ISO 15740 `GetObjectHandles(StorageID, FormatCode, AssociationHandle)`:
  /// - `association = 0x00000000` (default): all objects recursively across the storage.
  /// - `association = 0xFFFFFFFF`: root-level objects/folders only.
  Future<List<int>> getObjectHandles(
    int storageId, {
    int format = 0,
    int association = 0x00000000,
  }) async {
    final res = await command(
      PtpStandardOp.getObjectHandles,
      params: [storageId, format, association],
      cmdTimeout: const Duration(seconds: 20),
    );
    if (res.responseCode != PtpResponseCode.ok || res.data.length < 4) {
      throw PtpException('GetObjectHandles 失败', res.responseCode);
    }
    final bd = ByteData.sublistView(res.data);
    final count = bd.getUint32(0, Endian.little);
    final handles = <int>[];
    for (var i = 0; i < count && 4 + (i + 1) * 4 <= res.data.length; i++) {
      handles.add(bd.getUint32(4 + i * 4, Endian.little));
    }
    return handles;
  }

  /// Lists all object handles on a storage, falling back to recursive folder walk
  /// if a camera firmware only returns root associations.
  Future<List<int>> listAllObjectHandles(int storageId) async {
    final flat = await getObjectHandles(storageId, association: 0x00000000);
    if (flat.isNotEmpty) return flat;

    // Fallback: BFS from root (0xFFFFFFFF) into subdirectories (e.g. DCIM/100NCZ30).
    final root = await getObjectHandles(storageId, association: 0xFFFFFFFF);
    final out = <int>[];
    final queue = <int>[...root];
    final visited = <int>{...root};
    while (queue.isNotEmpty) {
      final h = queue.removeAt(0);
      try {
        final info = await getObjectInfo(h);
        if (info.isAssociation) {
          final children = await getObjectHandles(storageId, association: h);
          for (final ch in children) {
            if (visited.add(ch)) queue.add(ch);
          }
        } else {
          out.add(h);
        }
      } catch (_) {}
    }
    return out;
  }

  /// Starts Nikon Z Live View stream (`0x9201`).
  Future<void> startLiveView() async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final res = await command(PtpNikonOp.startLiveView, cmdTimeout: const Duration(seconds: 8));
      if (res.responseCode == PtpResponseCode.ok) {
        await waitDeviceReady(maxWait: const Duration(seconds: 2));
        return;
      }
      if (res.responseCode == PtpResponseCode.deviceBusy && attempt == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 350));
        continue;
      }
      throw PtpException(_describeNikonError('开启实时取景失败', res.responseCode), res.responseCode);
    }
  }

  /// Stops Nikon Z Live View stream (`0x9202`).
  Future<void> endLiveView() async {
    final res = await command(PtpNikonOp.endLiveView, cmdTimeout: const Duration(seconds: 5));
    if (res.responseCode != PtpResponseCode.ok &&
        res.responseCode != PtpResponseCode.liveViewNotStarted) {
      throw PtpException('关闭实时取景失败', res.responseCode);
    }
  }

  /// Polls `DeviceReady (0x90C8)` until camera finishes internal state transition.
  Future<void> waitDeviceReady({Duration maxWait = const Duration(seconds: 3)}) async {
    final deadline = DateTime.now().add(maxWait);
    while (DateTime.now().isBefore(deadline)) {
      final res = await command(PtpNikonOp.deviceReady, cmdTimeout: const Duration(seconds: 3));
      if (res.responseCode == PtpResponseCode.ok) return;
      if (res.responseCode != PtpResponseCode.deviceBusy) return;
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
  }

  /// Extracts embedded JPEG bytes (`FF D8 ... FF D9`) or direct 24-bit BMP bytes from Live View payload.
  static ({Uint8List jpeg, int rotationDeg})? extractLiveViewFrame(Uint8List raw) {
    if (raw.length >= 54 && raw[0] == 0x42 && raw[1] == 0x4D) {
      final bd = ByteData.sublistView(raw, 0, 6);
      final fileSize = bd.getUint32(2, Endian.little);
      if (fileSize >= 54 && fileSize <= raw.length) {
        return (jpeg: raw, rotationDeg: 0);
      }
    }
    if (raw.length < 16) return null;
    int start = -1;
    final scanLimit = raw.length - 3;
    for (var i = 0; i < scanLimit; i++) {
      if (raw[i] == 0xFF && raw[i + 1] == 0xD8 && raw[i + 2] == 0xFF) {
        start = i;
        break;
      }
    }
    if (start < 0) return null;
    int end = raw.length;
    for (var i = raw.length - 2; i > start + 2; i--) {
      if (raw[i] == 0xFF && raw[i + 1] == 0xD9) {
        end = i + 2;
        break;
      }
    }
    if (end - start < 64) return null;
    // Nikon Z-series 384-byte LV header: byte 0x39/0x3A roll/orientation flag when present (0=landscape, 1=90CW, 2=90CCW).
    int rot = 0;
    if (start >= 0x40 && raw[0x39] == 1) {
      rot = 90;
    } else if (start >= 0x40 && raw[0x39] == 2) {
      rot = 270;
    }
    return (jpeg: Uint8List.sublistView(raw, start, end), rotationDeg: rot);
  }

  /// Extracts embedded JPEG bytes (`FF D8 ... FF D9`) from Nikon's Live View payload.
  static Uint8List? extractLiveViewJpeg(Uint8List raw) => extractLiveViewFrame(raw)?.jpeg;

  /// Fetches one Live View frame (`0x9203`) with orientation hint.
  Future<({Uint8List jpeg, int rotationDeg})?> getLiveViewFrame() async {
    final res = await command(
      PtpNikonOp.getLiveViewImage,
      cmdTimeout: const Duration(seconds: 5),
    );
    if (res.responseCode == PtpResponseCode.deviceBusy) {
      return null;
    }
    if (res.responseCode != PtpResponseCode.ok) {
      throw PtpException(_describeNikonError('拉取实时画面失败', res.responseCode), res.responseCode);
    }
    return extractLiveViewFrame(res.data);
  }

  /// Fetches one Live View JPEG frame (`0x9203`). Returns `null` if frame is momentarily busy.
  Future<Uint8List?> getLiveViewImage() async => (await getLiveViewFrame())?.jpeg;

  /// Triggers single autofocus drive (`0x90C1`) while in Live View.
  Future<void> afDrive() async {
    final res = await command(PtpNikonOp.afDrive, cmdTimeout: const Duration(seconds: 6));
    if (res.responseCode == PtpResponseCode.ok) {
      await waitDeviceReady(maxWait: const Duration(seconds: 3));
      return;
    }
    if (res.responseCode == PtpResponseCode.deviceBusy) {
      await waitDeviceReady(maxWait: const Duration(seconds: 2));
      return;
    }
    throw PtpException(_describeNikonError('自动对焦失败', res.responseCode), res.responseCode);
  }

  /// Triggers camera shutter remotely with robust Nikon Z30 Live View handling:
  /// 1. Waits for DeviceReady (`0x90C8`) so previous LV frames clear.
  /// 2. Tries Nikon `0x9207 InitiateCaptureRecInMedia` (retries once on Busy).
  /// 3. If `0x9207` fails/times out or is unsupported while Live View is active,
  ///    cleanly ends Live View -> triggers standard `0x100E InitiateCapture` -> caller resumes LV.
  Future<bool> triggerShutter({bool af = false, bool liveViewActive = false}) async {
    await waitDeviceReady(maxWait: const Duration(seconds: 2));
    // Nikon 0x9207 params: [AF phase: 0xFFFFFFFF = no-AF immediate release, 0xFFFFFFFE = AF; recMedia: 0 = SD card]
    final afParam = af ? 0xFFFFFFFE : 0xFFFFFFFF;
    bool lvWasStopped = false;

    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final res = await command(
          PtpNikonOp.initiateCaptureRecInMedia,
          params: [afParam, 0x00000000],
          cmdTimeout: const Duration(seconds: 12),
        );
        if (res.responseCode == PtpResponseCode.ok) {
          await waitDeviceReady(maxWait: const Duration(seconds: 4));
          return lvWasStopped;
        }
        if (res.responseCode == PtpResponseCode.deviceBusy && attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 280));
          await waitDeviceReady(maxWait: const Duration(seconds: 3));
          continue;
        }
        // Any non-OK (e.g. 0x2005 / 0x2019 / 0xA004): fall through to standard 0x100E path.
        break;
      } on PtpException {
        // If 0x9207 timed out during Live View (common on Z30 when AF-S hunts or mode blocks 0x9207),
        // fall through to standard capture fallback below.
        break;
      }
    }

    if (liveViewActive) {
      try {
        await endLiveView();
        lvWasStopped = true;
        await waitDeviceReady(maxWait: const Duration(seconds: 2));
      } catch (_) {}
    }

    final fallback = await command(
      PtpStandardOp.initiateCapture,
      params: [0, 0],
      cmdTimeout: const Duration(seconds: 12),
    );
    if (fallback.responseCode == PtpResponseCode.ok) {
      await waitDeviceReady(maxWait: const Duration(seconds: 4));
      return lvWasStopped;
    }
    throw PtpException(_describeNikonError('触发快门失败', fallback.responseCode), fallback.responseCode);
  }

  String _describeNikonError(String prefix, int code) {
    if (code == PtpResponseCode.deviceBusy) return '$prefix：相机正忙（请先退出机内菜单或回放界面）';
    if (code == PtpResponseCode.operationNotSupported) return '$prefix：当前模式不支持此操作';
    if (code == PtpResponseCode.liveViewNotStarted) return '$prefix：实时取景未启动或相机已切回待机';
    return '$prefix (0x${code.toRadixString(16).toUpperCase()})';
  }

  Future<PtpObjectInfo> getObjectInfo(int handle) async {
    final res = await command(PtpStandardOp.getObjectInfo, params: [handle]);
    if (res.responseCode != PtpResponseCode.ok || res.data.length < 53) {
      throw PtpException('GetObjectInfo 失败', res.responseCode);
    }
    final bd = ByteData.sublistView(res.data);
    final fmt = bd.getUint16(4, Endian.little);
    final size = bd.getUint32(8, Endian.little);
    final fnRes = _readPtpString(res.data, bd, 52);
    DateTime? capDate;
    if (fnRes.nextOff < res.data.length) {
      final dtRes = _readPtpString(res.data, bd, fnRes.nextOff);
      capDate = _parsePtpCaptureDate(dtRes.value);
      if (capDate == null && dtRes.nextOff < res.data.length) {
        final modRes = _readPtpString(res.data, bd, dtRes.nextOff);
        capDate = _parsePtpCaptureDate(modRes.value);
      }
    }
    return PtpObjectInfo(
      handle: handle,
      filename: fnRes.value,
      compressedSize: size,
      objectFormat: fmt,
      captureDate: capDate,
    );
  }

  static ({String value, int nextOff}) _readPtpString(Uint8List data, ByteData bd, int offset) {
    if (offset >= data.length) return (value: '', nextOff: data.length);
    final lenChars = data[offset];
    final buf = StringBuffer();
    var pos = offset + 1;
    for (var i = 0; i < lenChars && pos + 1 < data.length; i++) {
      final code = bd.getUint16(pos, Endian.little);
      pos += 2;
      if (code != 0) buf.writeCharCode(code);
    }
    return (value: buf.toString(), nextOff: pos);
  }

  static DateTime? _parsePtpCaptureDate(String s) {
    // ISO 15740 format: YYYYMMDDTHHMMSS(.s)(Z|+/-HHMM)
    final m = RegExp(r'^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})').firstMatch(s.trim());
    if (m == null) return null;
    final y = int.tryParse(m.group(1)!);
    final mo = int.tryParse(m.group(2)!);
    final d = int.tryParse(m.group(3)!);
    final h = int.tryParse(m.group(4)!);
    final mi = int.tryParse(m.group(5)!);
    final se = int.tryParse(m.group(6)!);
    if (y == null || mo == null || d == null || y < 2000) return null;
    return DateTime(y, mo, d, h ?? 0, mi ?? 0, se ?? 0);
  }

  /// Probes `A:\DCIM\<folder>NZ_30\LVP_<start+i>.JPG` sizes on SD card (`0x9F86`).
  /// Returns a list of byte sizes (0 = absent) of length `count`.
  Future<List<int>> statLiveBatch(int folderNum, int startNum, int count) async {
    final safeCount = count.clamp(1, 256);
    final res = await command(
      WlExtOp.statLive,
      params: [folderNum, startNum, safeCount],
      cmdTimeout: const Duration(seconds: 15),
    );
    if (res.responseCode != PtpResponseCode.ok) {
      throw PtpException('WlExtStatLive 失败', res.responseCode);
    }
    final bd = ByteData.sublistView(res.data);
    final out = <int>[];
    final n = res.data.length ~/ 4;
    for (var i = 0; i < n && i < safeCount; i++) {
      out.add(bd.getUint32(i * 4, Endian.little));
    }
    return out;
  }

  /// Reads a `LVP_<fileNum>.JPG` straight from SD card via `0x9F87` in safe chunks.
  Future<Uint8List> readLiveFile(
    int folderNum,
    int fileNum,
    int totalSize, {
    int chunkSize = 256 * 1024,
    void Function(int got, int total)? onProgress,
  }) async {
    final out = BytesBuilder(copy: false);
    var offset = 0;
    while (offset < totalSize) {
      final req = (totalSize - offset) < chunkSize ? (totalSize - offset) : chunkSize;
      final res = await command(
        WlExtOp.readLive,
        params: [folderNum, fileNum, offset, req],
        cmdTimeout: const Duration(seconds: 15),
      );
      if (res.responseCode != PtpResponseCode.ok) {
        throw PtpException('WlExtReadLive 失败 @ $offset', res.responseCode);
      }
      if (res.data.isEmpty) break;
      out.add(res.data);
      offset += res.data.length;
      onProgress?.call(offset, totalSize);
    }
    return out.toBytes();
  }

  Future<Uint8List> getThumb(int handle) async {
    final res = await command(PtpStandardOp.getThumb, params: [handle]);
    if (res.responseCode != PtpResponseCode.ok) {
      throw PtpException('GetThumb 失败', res.responseCode);
    }
    return res.data;
  }

  Future<Uint8List> getObject(int handle) async {
    final res = await command(PtpStandardOp.getObject, params: [handle], cmdTimeout: const Duration(seconds: 60));
    if (res.responseCode != PtpResponseCode.ok) {
      throw PtpException('GetObject 失败', res.responseCode);
    }
    return res.data;
  }

  /// Streams a file via standard PTP GetPartialObject (0x101B) in [chunkBytes] slices
  /// so USB-C & Camera AP get real-time progress, MB/s speed, and clean mid-stream cancel.
  Future<Uint8List> getObjectChunked(
    int handle,
    int totalSize, {
    int chunkBytes = 1024 * 1024,
    void Function(int received, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) throw PtpException('传输已取消');
    if (totalSize <= 0 || totalSize <= chunkBytes) {
      final data = await getObject(handle);
      onProgress?.call(data.length, totalSize > 0 ? totalSize : data.length);
      return data;
    }
    final out = BytesBuilder(copy: false);
    var offset = 0;
    while (offset < totalSize) {
      if (isCancelled?.call() == true) throw PtpException('传输已取消');
      final reqLen = (totalSize - offset) < chunkBytes ? (totalSize - offset) : chunkBytes;
      final res = await command(
        PtpStandardOp.getPartialObject,
        params: [handle, offset, reqLen],
        cmdTimeout: const Duration(seconds: 25),
      );
      if (res.responseCode == PtpResponseCode.operationNotSupported && offset == 0) {
        final full = await getObject(handle);
        onProgress?.call(full.length, totalSize);
        return full;
      }
      if (res.responseCode != PtpResponseCode.ok) {
        throw PtpException('GetPartialObject 失败 @ $offset', res.responseCode);
      }
      if (res.data.isEmpty) break;
      out.add(res.data);
      offset += res.data.length;
      onProgress?.call(offset, totalSize);
    }
    return out.toBytes();
  }

  /// Unified camera runtime parameter read across USB-C, Camera AP (0x9F88), and 5GHz STA.
  Future<Map<String, int>> getCameraParams({Duration? cmdTimeout}) async {
    final res = await command(
      WlExtOp.paramGet,
      cmdTimeout: cmdTimeout ?? const Duration(seconds: 4),
    );
    if (res.responseCode != PtpResponseCode.ok || res.data.length < 64) {
      return const {};
    }
    final bd = ByteData.sublistView(res.data, 0, 64);
    final w0 = bd.getUint32(0, Endian.little);
    return {
      'version': w0 & 0xFF,
      'half_press_sound': (w0 >> 8) & 0xFF,
      'lut_slot': bd.getUint32(4, Endian.little),
      'lut_strength_idx': bd.getUint32(8, Endian.little),
      'tone_mode': bd.getUint32(12, Endian.little),
      'face_v2': bd.getUint32(16, Endian.little),
      'bird_v1': bd.getUint32(20, Endian.little),
      'af_area_code': bd.getUint32(24, Endian.little),
      'focus_mode': bd.getUint32(28, Endian.little),
      'live_photo': bd.getUint32(32, Endian.little),
      'active_cam_id': bd.getUint32(36, Endian.little),
      'aspect_profile': bd.getUint32(36, Endian.little),
      'pose_id': bd.getUint32(40, Endian.little),
      'film_grain': bd.getUint32(40, Endian.little),
      'soft_focus': bd.getUint32(44, Endian.little),
      'skin_soften': bd.getUint32(48, Endian.little),
      'fn1_bind': bd.getUint32(44, Endian.little),
      'fn2_bind': bd.getUint32(48, Endian.little),
      'film_leak': bd.getUint32(52, Endian.little),
      'fn_scene_word0': bd.getUint32(56, Endian.little),
      'fn_scene_word1': bd.getUint32(60, Endian.little),
    };
  }

  /// Unified camera runtime parameter write across USB-C, Camera AP (0x9F89), and 5GHz STA.
  Future<bool> setCameraParam(
    int id,
    int value, {
    Uint8List? extra,
    Duration? cmdTimeout,
  }) async {
    final params = <int>[id, value];
    if (extra != null && extra.length == 8) {
      final bd = ByteData.sublistView(extra);
      params.add(bd.getUint32(0, Endian.little));
      params.add(bd.getUint32(4, Endian.little));
    }
    final res = await command(
      WlExtOp.paramSet,
      params: params,
      cmdTimeout: cmdTimeout ?? const Duration(seconds: 4),
    );
    return res.responseCode == PtpResponseCode.ok;
  }

  /// Unified camera photo i-menu layout read across USB-C, Camera AP (0x9F8A), and 5GHz STA.
  Future<({List<int> page1Stock, List<int> page1Overrides, List<int> page2Codes})?> getImenuLayout({
    Duration? cmdTimeout,
  }) async {
    final res = await command(
      WlExtOp.imenuGet,
      cmdTimeout: cmdTimeout ?? const Duration(seconds: 4),
    );
    if (res.responseCode != PtpResponseCode.ok || res.data.length < 36) return null;
    return (
      page1Stock: List<int>.from(res.data.sublist(0, 12)),
      page1Overrides: List<int>.from(res.data.sublist(12, 24)),
      page2Codes: List<int>.from(res.data.sublist(24, 36)),
    );
  }

  /// Unified camera photo i-menu layout write across USB-C, Camera AP (0x9F8B), and 5GHz STA.
  Future<bool> setImenuLayout({
    required List<int> page1Stock,
    required List<int> page1Overrides,
    required List<int> page2Codes,
    Duration? cmdTimeout,
  }) async {
    if (page1Stock.length != 12 || page1Overrides.length != 12 || page2Codes.length != 12) {
      throw ArgumentError('i-menu layout requires 12 cells per list');
    }
    final payload = Uint8List(36);
    for (var i = 0; i < 12; i++) {
      payload[i] = page1Stock[i] & 0xFF;
      payload[12 + i] = page1Overrides[i] & 0xFF;
      payload[24 + i] = page2Codes[i] & 0xFF;
    }
    final res = await command(
      WlExtOp.imenuSet,
      sendData: payload,
      cmdTimeout: cmdTimeout ?? const Duration(seconds: 5),
    );
    return res.responseCode == PtpResponseCode.ok;
  }

  /// Writes `bytes` to the camera SD card via `0x9FF2~0x9FF4` (resident) or `0x9F81~0x9F83` (ext).
  Future<void> writeResidentFile(
    WlResidentTarget target,
    Uint8List bytes, {
    void Function(int sent, int total)? onProgress,
    int chunkSize = 16 * 1024,
  }) async {
    final crc = Crc32.compute(bytes);
    final begin = await command(WlResidentOp.beginWrite, params: [target.id, bytes.length, crc]);
    if (begin.responseCode != PtpResponseCode.ok) {
      throw PtpException(
        'BeginWrite 失败 (target=${target.id}, size=${bytes.length} B)',
        begin.responseCode,
      );
    }
    try {
      for (var off = 0; off < bytes.length; off += chunkSize) {
        final end = (off + chunkSize).clamp(0, bytes.length);
        final chunk = Uint8List.sublistView(bytes, off, end);
        final res = await command(WlResidentOp.writeChunk, params: [off], sendData: chunk);
        if (res.responseCode != PtpResponseCode.ok) {
          throw PtpException('WriteChunk 失败 @ $off', res.responseCode);
        }
        onProgress?.call(end, bytes.length);
      }
      final commit = await command(WlResidentOp.commitWrite);
      if (commit.responseCode != PtpResponseCode.ok) {
        throw PtpException('CommitWrite 校验失败', commit.responseCode);
      }
    } catch (_) {
      try {
        await command(WlResidentOp.abortWrite);
      } catch (_) {}
      rethrow;
    }
  }

  Future<void> writeExtFile(
    WlExtKind kind,
    int slot,
    Uint8List bytes, {
    void Function(int sent, int total)? onProgress,
    int chunkSize = 16 * 1024,
  }) async {
    if (!kind.isValidSlot(slot)) {
      throw PtpException('槽位越界: kind=${kind.name}, slot=$slot');
    }
    if (bytes.isEmpty || bytes.length > WlExtKind.maxExtFileBytes) {
      throw PtpException('文件大小超限: ${bytes.length} B');
    }
    final crc = Crc32.compute(bytes);
    var begin = await command(
      WlExtOp.beginWrite,
      params: [kind.id, slot, bytes.length, crc],
      cmdTimeout: const Duration(seconds: 6),
    );
    if (begin.responseCode == PtpResponseCode.generalError) {
      // Clear any stale previous session once and retry.
      try {
        await command(WlExtOp.abortWrite, cmdTimeout: const Duration(seconds: 2));
      } catch (_) {}
      begin = await command(
        WlExtOp.beginWrite,
        params: [kind.id, slot, bytes.length, crc],
        cmdTimeout: const Duration(seconds: 6),
      );
    }
    if (begin.responseCode == PtpResponseCode.operationNotSupported) {
      throw PtpException(
        '相机当前固件不支持 0x9F81 无线写入扩展，请先在「更多 → 固件更新」推送新版 HaloLab WL.PATCH',
        begin.responseCode,
      );
    }
    if (begin.responseCode == PtpResponseCode.invalidParameter) {
      throw PtpException(
        'WlExtBeginWrite 参数不被当前固件接受 (kind=${kind.id}, slot=$slot, size=${bytes.length} B)，'
        '若刚升级 App，请先在「更多 → 固件更新」推送最新 WL.PATCH 并重启相机',
        begin.responseCode,
      );
    }
    if (begin.responseCode != PtpResponseCode.ok) {
      throw PtpException(
        'WlExtBeginWrite 失败 (kind=${kind.id}, slot=$slot, size=${bytes.length} B)',
        begin.responseCode,
      );
    }
    try {
      for (var off = 0; off < bytes.length; off += chunkSize) {
        final end = (off + chunkSize).clamp(0, bytes.length);
        final chunk = Uint8List.sublistView(bytes, off, end);
        final res = await command(
          WlExtOp.writeChunk,
          params: [off],
          sendData: chunk,
          cmdTimeout: const Duration(seconds: 15),
        );
        if (res.responseCode != PtpResponseCode.ok) {
          throw PtpException('WlExtWriteChunk 失败 @ $off', res.responseCode);
        }
        onProgress?.call(end, bytes.length);
      }
      final commit = await command(WlExtOp.commitWrite, cmdTimeout: const Duration(seconds: 10));
      if (commit.responseCode != PtpResponseCode.ok) {
        throw PtpException('WlExtCommitWrite 校验失败', commit.responseCode);
      }
    } catch (_) {
      try {
        await command(WlExtOp.abortWrite, cmdTimeout: const Duration(seconds: 2));
      } catch (_) {}
      rethrow;
    }
  }
}
