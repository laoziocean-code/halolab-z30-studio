import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'client.dart';
import 'opcodes.dart';
import 'sta_discovery.dart';

class _StaPhotoEntry {
  _StaPhotoEntry({
    required this.handle,
    required this.size,
    required this.kind,
    required this.path,
    this.captureDate,
  });

  final int handle;
  final int size;
  final int kind; // 0=JPG, 1=NEF, 2=MOV/MP4, 3=other
  final String path;
  final DateTime? captureDate;

  String get filename {
    final idx = path.lastIndexOf(r'\');
    return idx >= 0 ? path.substring(idx + 1) : path;
  }

  int get objectFormat => switch (kind) {
        0 => 0x3801,
        1 => 0xB101,
        2 => 0x300D,
        _ => 0x3000,
      };
}

class _StaResp {
  _StaResp(this.status, this.flags, this.aux, this.data);
  final int status;
  final int flags;
  final int aux;
  final Uint8List data;
}

/// High-speed TCP client for HaloLab Z30 5 GHz STA firmware service (port 15741).
/// Exposes [toPtpClient] via `PtpIpClient.custom` so all 6 Studio tabs reuse one client API.
class StaTcpClient {
  StaTcpClient({
    required this.host,
    this.port = 15741,
    this.timeout = const Duration(seconds: 12),
    this.sourceAddress,
  }) : _presetSocket = null;

  /// Creates a client wrapping an already-accepted reverse TCP connection from the camera.
  StaTcpClient.fromAcceptedSocket(
    Socket sock, {
    this.timeout = const Duration(seconds: 12),
  })  : host = sock.remoteAddress.address,
        port = sock.remotePort,
        sourceAddress = null,
        _presetSocket = sock;

  static const int reqMagic = 0x31534C48; // "HLS1"
  static const int respMagic = 0x31524C48; // "HLR1"

  static const int cmdPing = 0x01;
  static const int cmdListPhotos = 0x02;
  static const int cmdReadThumb = 0x03;
  static const int cmdReadFile = 0x04;
  static const int cmdBeginWrite = 0x05;
  static const int cmdWriteChunk = 0x06;
  static const int cmdCommitWrite = 0x07;
  static const int cmdAbortWrite = 0x08;
  static const int cmdReloadMask = 0x09;
  static const int cmdStatLiveBatch = 0x0A;
  static const int cmdReadLiveChunk = 0x0B;
  static const int cmdShutdownSta = 0x0C;
  static const int cmdGrabLv = 0x0D;
  static const int cmdLvJpegStart = 0x0E;
  static const int cmdLvJpegStop = 0x0F;
  static const int cmdLvJpegGrab = 0x10;
  static const int cmdAfDrive = 0x11;
  static const int cmdCapture = 0x12;
  static const int cmdParamGet = 0x13;
  static const int cmdParamSet = 0x14;
  static const int cmdImenuGet = 0x15;
  static const int cmdImenuSet = 0x16;
  static const int cmdSlotOp = 0x17;
  static const int cmdModeLookGet = 0x18;
  static const int listFlagMtimeV2 = 0x0001;

  static const int stOk = 0;
  static const int _dcimRootHandle = 0x7FFF0000;
  static final RegExp _dcimFolderRe = RegExp(r'\\(\d{3})NZ_30\\', caseSensitive: false);

  final String host;
  final int port;
  final Duration timeout;
  final InternetAddress? sourceAddress;
  final Socket? _presetSocket;

  Socket? _sock;
  StreamSubscription<Uint8List>? _sub;
  final List<Uint8List> _chunks = [];
  int _headOffset = 0;
  int _buffered = 0;
  final List<Completer<void>> _dataWaiters = [];
  bool _closed = false;
  bool _disconnectNotified = false;
  Object? _ioError;
  final List<({bool highPriority, Future<void> Function() run})> _pendingReqs = [];
  bool _drainingReqs = false;
  int _inFlight = 0;
  DateTime _lastActivityAt = DateTime.now();
  Timer? _keepAliveTimer;
  int _keepAliveMisses = 0;
  void Function()? onDisconnected;

  final Map<int, _StaPhotoEntry> _photos = {};
  final Set<int> _dcimFolders = {};
  Map<String, dynamic>? lastPing;
  /// LCD mirror scale: `3` = ultra-fast 240x160 (default), `2` = smooth 360x240, `1` = HD 720x480.
  int liveViewScale = 3;
  /// Prefer hardware JPEG Live View (640x424, ~20-30 FPS, remote AF/shutter) over LCD mirror.
  bool preferJpegLiveView = true;
  /// Automatically flips to LCD mirror when camera reports video mode (status=6) or repeated busy.
  bool autoFallbackToMirror = false;
  int _consecutiveLvBusy = 0;

  bool get isConnected => _sock != null && !_closed;
  bool get supportsLvMirror => lastPing?['lv_mirror'] == true;
  bool get supportsLvJpeg => lastPing?['lv_jpeg'] == true;
  bool get supportsRemoteCtrl => lastPing?['remote_ctrl'] == true;
  bool get supportsPhotoMtime => lastPing?['photo_mtime'] == true;
  bool get supportsParamCtrl => lastPing?['param_ctrl'] == true;
  bool get supportsPoseCtrl => lastPing?['pose_ctrl'] == true;
  bool get supportsImenuCtrl => lastPing?['imenu_ctrl'] == true;
  bool get isUsingJpegLiveView => preferJpegLiveView && supportsLvJpeg && !autoFallbackToMirror;
  String get liveViewModeHint => autoFallbackToMirror
      ? '录像模式 · LCD 镜像监看'
      : (isUsingJpegLiveView ? '高清 JPEG' : '极速镜像');

  Future<Map<String, int>> getCameraParams({Duration? cmdTimeout}) async {
    final r = await _request(cmdParamGet, cmdTimeout: cmdTimeout ?? const Duration(seconds: 4));
    if (r.status != stOk || r.data.length < 64) {
      return const {};
    }
    final bd = ByteData.sublistView(r.data, 0, 64);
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

  Future<bool> setCameraParam(
    int id,
    int value, {
    Uint8List? extra,
    Duration? cmdTimeout,
  }) async {
    final r = await _request(
      cmdParamSet,
      p0: id,
      p1: value,
      payload: extra,
      cmdTimeout: cmdTimeout ?? const Duration(seconds: 4),
    );
    return r.status == stOk;
  }

  /// Reads camera photo i-menu layout: 12 page-1 stock codes, 12 page-1 extension overrides, 12 page-2 codes.
  Future<({List<int> page1Stock, List<int> page1Overrides, List<int> page2Codes})?> getImenuLayout({
    Duration? cmdTimeout,
  }) async {
    final r = await _request(cmdImenuGet, cmdTimeout: cmdTimeout ?? const Duration(seconds: 4));
    if (r.status != stOk || r.data.length < 36) return null;
    return (
      page1Stock: List<int>.from(r.data.sublist(0, 12)),
      page1Overrides: List<int>.from(r.data.sublist(12, 24)),
      page2Codes: List<int>.from(r.data.sublist(24, 36)),
    );
  }

  /// Writes camera photo i-menu layout (36 bytes) and persists WIM1/WIM2 to Z30/WL.CFG.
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
    final r = await _request(
      cmdImenuSet,
      payload: payload,
      cmdTimeout: cmdTimeout ?? const Duration(seconds: 5),
    );
    return r.status == stOk;
  }

  /// Fast newest-first paged fetch (up to [maxCount] newest entries) without scanning the whole SD card.
  Future<List<({int handle, int size, int kind, String filename, DateTime? captureDate})>>
      listRecentPhotos({int maxCount = 8, Duration? cmdTimeout}) async {
    final useV2 = supportsPhotoMtime;
    final out = <({int handle, int size, int kind, String filename, DateTime? captureDate})>[];
    final seen = <int>{};
    final hdrLen = useV2 ? 16 : 12;
    var cursor = 0;
    final limit = maxCount.clamp(1, 600);
    for (var page = 0; page < 24 && out.length < limit; page++) {
      final want = (limit - out.length).clamp(1, 64);
      final r = await _request(
        cmdListPhotos,
        flags: useV2 ? listFlagMtimeV2 : 0,
        p0: cursor,
        p1: want,
        cmdTimeout: cmdTimeout ?? const Duration(seconds: 6),
      );
      if (r.status != stOk) break;
      final data = r.data;
      if (data.isEmpty || data.length > 65536) break;
      var pos = 0;
      var pageAdded = 0;
      while (pos + hdrLen <= data.length) {
        final bd = ByteData.sublistView(data, pos, pos + hdrLen);
        final pid = bd.getUint32(0, Endian.little);
        final sz = bd.getUint32(4, Endian.little);
        final mtSec = useV2 ? bd.getUint32(8, Endian.little) : 0;
        final kind = bd.getUint8(useV2 ? 12 : 8);
        final plen = bd.getUint8(useV2 ? 13 : 9);
        pos += hdrLen;
        if (plen < 6 || plen > 96 || pos + plen > data.length) break;
        final path = ascii.decode(Uint8List.sublistView(data, pos, pos + plen), allowInvalid: true);
        pos += plen;
        if (!path.contains(':') || !path.contains('.')) continue;
        final dt = _decodeLocalPseudoEpoch(mtSec);
        final entry = _StaPhotoEntry(handle: pid, size: sz, kind: kind, path: path, captureDate: dt);
        _photos[pid] = entry;
        if (seen.add(pid)) {
          out.add((handle: pid, size: sz, kind: kind, filename: entry.filename, captureDate: dt));
          pageAdded++;
        }
      }
      if (r.aux == 0 || r.aux == cursor || pageAdded == 0) break;
      cursor = r.aux;
    }
    return out;
  }

  static DateTime? _decodeLocalPseudoEpoch(int sec) {
    if (sec <= 0) return null;
    final u = DateTime.utc(1970, 1, 1).add(Duration(seconds: sec));
    final maxYr = DateTime.now().year + 2;
    if (u.year < 2018 || u.year > maxYr) return null;
    return DateTime(u.year, u.month, u.day, u.hour, u.minute, u.second);
  }

  Future<void> _attachSocket(Socket s) async {
    try {
      s.setOption(SocketOption.tcpNoDelay, true);
    } catch (_) {}
    _sock = s;
    _sub = s.listen(
      (chunk) {
        if (chunk.isEmpty) return;
        _chunks.add(chunk);
        _buffered += chunk.length;
        _wakeWaiters();
      },
      onError: (Object err) {
        _ioError = err;
        _closed = true;
        _wakeWaiters(err);
        _notifyDisconnectedOnce();
      },
      onDone: () {
        _closed = true;
        _wakeWaiters(PtpException('相机 5GHz STA 连接已断开'));
        _notifyDisconnectedOnce();
      },
      cancelOnError: true,
    );
    final _StaResp pingRes;
    try {
      pingRes = await _request(cmdPing);
    } on PtpException catch (e) {
      await close();
      if (e.message.contains('超时')) {
        throw PtpException('已连上 $host:$port，等待相机响应超时');
      }
      rethrow;
    } catch (_) {
      await close();
      rethrow;
    }
    if (pingRes.status != stOk) {
      await close();
      throw PtpException('STA PING 失败 (status=${pingRes.status})');
    }
    if (pingRes.data.isNotEmpty) {
      final text = utf8.decode(pingRes.data, allowMalformed: true).replaceAll('\x00', '').trim();
      lastPing = jsonDecode(text) as Map<String, dynamic>;
      lastPing!.putIfAbsent('live_reload', () => true);
      lastPing!.putIfAbsent('live_read', () => true);
    }
    _lastActivityAt = DateTime.now();
    _keepAliveMisses = 0;
    _startKeepAlive();
  }

  void _startKeepAlive() {
    _keepAliveTimer?.cancel();
    _keepAliveTimer = Timer.periodic(const Duration(seconds: 10), (_) async {
      if (!isConnected || _inFlight > 0) return;
      if (DateTime.now().difference(_lastActivityAt) < const Duration(seconds: 9)) return;
      try {
        final r = await _request(cmdPing, cmdTimeout: const Duration(seconds: 4));
        if (r.status == stOk) {
          _keepAliveMisses = 0;
        } else {
          _keepAliveMisses++;
        }
      } catch (_) {
        _keepAliveMisses++;
      }
      if (_keepAliveMisses >= 2 && isConnected) {
        await close();
      }
    });
  }

  /// Attaches an already-accepted reverse TCP socket and performs the `PING` handshake.
  Future<void> attachAccepted() async {
    final preset = _presetSocket;
    if (preset == null) {
      throw StateError('No preset socket attached');
    }
    _closed = false;
    _ioError = null;
    await _attachSocket(preset);
  }

  Future<void> connect() async {
    if (_presetSocket != null) {
      await attachAccepted();
      return;
    }
    await close();
    _closed = false;
    _ioError = null;
    final localAddr = sourceAddress ?? await StaDiscovery.findMatchingLocalAddress(host);
    Socket s;
    if (localAddr != null) {
      try {
        s = await Socket.connect(host, port, sourceAddress: localAddr, timeout: timeout);
      } on SocketException catch (e) {
        final m = e.message.toLowerCase();
        if (m.contains('bind') || m.contains('assign') || m.contains('route') || m.contains('113')) {
          s = await Socket.connect(host, port, timeout: timeout);
        } else {
          rethrow;
        }
      }
    } else {
      s = await Socket.connect(host, port, timeout: timeout);
    }
    await _attachSocket(s);
  }

  Future<void> shutdownCameraSta() async {
    if (!isConnected) return;
    try {
      await _request(cmdShutdownSta, cmdTimeout: const Duration(seconds: 3));
    } catch (_) {}
    await close();
  }

  void _notifyDisconnectedOnce() {
    if (_disconnectNotified) return;
    _disconnectNotified = true;
    onDisconnected?.call();
  }

  Future<void> close() async {
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
    final wasOpen = _sock != null && !_closed;
    _closed = true;
    final sub = _sub;
    _sub = null;
    final sock = _sock;
    _sock = null;
    _chunks.clear();
    _headOffset = 0;
    _buffered = 0;
    _wakeWaiters(PtpException('STA 连接已关闭'));
    try {
      await sub?.cancel();
    } catch (_) {}
    try {
      sock?.destroy();
    } catch (_) {}
    if (wasOpen) {
      _notifyDisconnectedOnce();
    }
  }

  void _wakeWaiters([Object? err]) {
    while (_dataWaiters.isNotEmpty) {
      final w = _dataWaiters.removeAt(0);
      if (!w.isCompleted) {
        if (err != null && _buffered == 0) {
          w.completeError(err);
        } else {
          w.complete();
        }
      }
    }
  }

  Future<Uint8List> _readExact(int n, Duration idleTimeout) async {
    while (_buffered < n) {
      if (_closed && _buffered < n) {
        throw _ioError ?? PtpException('相机 5GHz STA 连接已断开');
      }
      final c = Completer<void>();
      _dataWaiters.add(c);
      await c.future.timeout(idleTimeout, onTimeout: () {
        _dataWaiters.remove(c);
        throw PtpException('等待 STA 响应超时');
      });
    }
    final out = Uint8List(n);
    var written = 0;
    while (written < n) {
      final head = _chunks.first;
      final avail = head.length - _headOffset;
      final take = (n - written) < avail ? (n - written) : avail;
      out.setRange(written, written + take, head, _headOffset);
      written += take;
      _headOffset += take;
      _buffered -= take;
      if (_headOffset >= head.length) {
        _chunks.removeAt(0);
        _headOffset = 0;
      }
    }
    return out;
  }

  static bool _isHighPriorityCmd(int cmd) => switch (cmd) {
        cmdPing ||
        cmdParamGet ||
        cmdParamSet ||
        cmdImenuGet ||
        cmdImenuSet ||
        cmdSlotOp ||
        cmdModeLookGet ||
        cmdAfDrive ||
        cmdCapture ||
        cmdGrabLv ||
        cmdLvJpegStart ||
        cmdLvJpegStop ||
        cmdLvJpegGrab ||
        cmdShutdownSta =>
          true,
        _ => false,
      };

  void _pumpReqQueue() {
    if (_drainingReqs || _pendingReqs.isEmpty) return;
    _drainingReqs = true;
    Future<void>(() async {
      while (_pendingReqs.isNotEmpty) {
        final next = _pendingReqs.removeAt(0);
        await next.run();
      }
      _drainingReqs = false;
    });
  }

  Future<_StaResp> _request(
    int cmd, {
    int flags = 0,
    int p0 = 0,
    int p1 = 0,
    Uint8List? payload,
    Duration? cmdTimeout,
  }) {
    final completer = Completer<_StaResp>();
    final hi = _isHighPriorityCmd(cmd);
    Future<void> execute() async {
      _inFlight++;
      try {
        final s = _sock;
        if (s == null || _closed) throw PtpException('STA 尚未连接');
        final eff = cmdTimeout ?? timeout;
        final plen = payload?.length ?? 0;
        final hdr = ByteData(20)
          ..setUint32(0, reqMagic, Endian.little)
          ..setUint16(4, cmd, Endian.little)
          ..setUint16(6, flags & 0xFFFF, Endian.little)
          ..setUint32(8, p0 & 0xFFFFFFFF, Endian.little)
          ..setUint32(12, p1 & 0xFFFFFFFF, Endian.little)
          ..setUint32(16, plen, Endian.little);
        s.add(hdr.buffer.asUint8List());
        if (payload != null && payload.isNotEmpty) {
          s.add(payload);
        }
        await s.flush().timeout(eff);

        final rhdr = await _readExact(16, eff);
        final bd = ByteData.sublistView(rhdr);
        if (bd.getUint32(0, Endian.little) != respMagic) {
          throw PtpException('STA 响应魔数异常');
        }
        final status = bd.getUint16(4, Endian.little);
        final rflags = bd.getUint16(6, Endian.little);
        final aux = bd.getUint32(8, Endian.little);
        final rlen = bd.getUint32(12, Endian.little);
        final body = rlen > 0 ? await _readExact(rlen, eff) : Uint8List(0);
        _lastActivityAt = DateTime.now();
        completer.complete(_StaResp(status, rflags, aux, body));
      } catch (e, st) {
        if (isConnected) {
          unawaited(close());
        }
        if (!completer.isCompleted) {
          completer.completeError(e, st);
        }
      } finally {
        _inFlight = (_inFlight - 1).clamp(0, 1 << 20);
      }
    }

    final item = (highPriority: hi, run: execute);
    if (hi) {
      // Insert right after existing high-priority commands, jumping ahead of bulk file chunks.
      var insertAt = 0;
      while (insertAt < _pendingReqs.length && _pendingReqs[insertAt].highPriority) {
        insertAt++;
      }
      _pendingReqs.insert(insertAt, item);
    } else {
      _pendingReqs.add(item);
    }
    _pumpReqQueue();
    return completer.future;
  }

  /// Streams a file in 1 MiB slices so:
  /// 1) UI gets real-time byte progress & MB/s speed;
  /// 2) High-priority controls (tone, live photo, sim cam, i-menu) jump in between slices (<100ms);
  /// 3) User can cancel large MOV/RAW transfers cleanly at any time without breaking TCP framing.
  Future<Uint8List> readFileChunked(
    int handle, {
    int chunkBytes = 1024 * 1024,
    void Function(int received, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final entry = _photos[handle];
    if (entry == null) {
      throw PtpException('文件句柄不存在，请先刷新列表');
    }
    final pathBytes = ascii.encode(entry.path);
    final total = entry.size;
    // Small files (<= 1 MiB): single round-trip is fastest.
    if (total > 0 && total <= chunkBytes) {
      if (isCancelled?.call() == true) throw PtpException('传输已取消');
      final hdr = ByteData(12 + pathBytes.length)
        ..setUint64(0, 0, Endian.little)
        ..setUint32(8, 0, Endian.little);
      for (var i = 0; i < pathBytes.length; i++) {
        hdr.setUint8(12 + i, pathBytes[i]);
      }
      final r = await _request(
        cmdReadFile,
        payload: hdr.buffer.asUint8List(),
        cmdTimeout: const Duration(seconds: 25),
      );
      if (r.status != stOk) throw PtpException('读取文件失败 (status=${r.status})');
      onProgress?.call(r.data.length, total > 0 ? total : r.data.length);
      return r.data;
    }

    final builder = BytesBuilder(copy: false);
    var offset = 0;
    while (true) {
      if (isCancelled?.call() == true) {
        throw PtpException('传输已取消');
      }
      final hdr = ByteData(12 + pathBytes.length)
        ..setUint64(0, offset, Endian.little)
        ..setUint32(8, chunkBytes, Endian.little);
      for (var i = 0; i < pathBytes.length; i++) {
        hdr.setUint8(12 + i, pathBytes[i]);
      }
      final r = await _request(
        cmdReadFile,
        payload: hdr.buffer.asUint8List(),
        cmdTimeout: const Duration(seconds: 20),
      );
      if (r.status != stOk) {
        throw PtpException('分片读取失败 (status=${r.status}, offset=$offset)');
      }
      if (r.data.isEmpty) break;
      builder.add(r.data);
      offset += r.data.length;
      final estTotal = total > offset ? total : offset;
      onProgress?.call(offset, estTotal);
      if (r.data.length < chunkBytes || (total > 0 && offset >= total)) {
        break;
      }
    }
    return builder.takeBytes();
  }

  /// Wraps this STA connection as a drop-in [PtpIpClient].
  PtpIpClient toPtpClient() {
    return PtpIpClient.custom(
      transportLabel: '5GHz STA ($host)',
      isUsb: false,
      timeout: timeout,
      commandHandler: _handlePtpCommand,
      onClose: close,
      isConnectedCheck: () => isConnected,
    );
  }

  static int _mapStatus(int staStatus) => switch (staStatus) {
        0 => PtpResponseCode.ok,
        1 => PtpResponseCode.invalidParameter,
        4 => PtpResponseCode.deviceBusy,
        5 => PtpResponseCode.invalidObjectHandle,
        _ => PtpResponseCode.generalError,
      };

  static Uint8List _encodePtpString(String s) {
    final units = s.codeUnits;
    final out = ByteData(1 + (units.length + 1) * 2);
    out.setUint8(0, units.length + 1);
    for (var i = 0; i < units.length; i++) {
      out.setUint16(1 + i * 2, units[i], Endian.little);
    }
    return out.buffer.asUint8List();
  }

  Future<PtpCommandResult> _handlePtpCommand(
    int opcode,
    List<int> params,
    Uint8List? sendData,
    Duration effTimeout,
  ) async {
    switch (opcode) {
      case PtpStandardOp.openSession:
      case PtpStandardOp.closeSession:
      case PtpNikonOp.deviceReady:
        return PtpCommandResult(PtpResponseCode.ok, const [], Uint8List(0));

      case PtpStandardOp.getStorageIds:
        final b = ByteData(8)
          ..setUint32(0, 1, Endian.little)
          ..setUint32(4, 0x00010001, Endian.little);
        return PtpCommandResult(PtpResponseCode.ok, const [], b.buffer.asUint8List());

      case PtpStandardOp.getObjectHandles:
        final association = params.length >= 3 ? (params[2] & 0xFFFFFFFF) : 0;
        if (association == 0x00000000) {
          return _ptpListHandles(effTimeout);
        }
        if (association == 0xFFFFFFFF) {
          return _encodeHandles(const [_dcimRootHandle]);
        }
        if (association == _dcimRootHandle) {
          final folders = _dcimFolders.toList()..sort((a, b) => b.compareTo(a));
          return _encodeHandles([for (final f in folders) _dcimRootHandle + f]);
        }
        return _encodeHandles(const []);

      case PtpStandardOp.getObjectInfo:
        return _ptpObjectInfo(params.isNotEmpty ? params[0] : 0);

      case PtpStandardOp.getThumb:
        return _ptpReadThumb(params.isNotEmpty ? params[0] : 0, effTimeout);

      case PtpStandardOp.getObject:
        return _ptpReadFile(params.isNotEmpty ? params[0] : 0, effTimeout);

      case WlExtOp.getCaps:
        final r = await _request(cmdPing, cmdTimeout: effTimeout);
        return PtpCommandResult(_mapStatus(r.status), const [], r.data);

      case WlExtOp.beginWrite:
        if (params.length < 4) {
          return PtpCommandResult(PtpResponseCode.invalidParameter, const [], Uint8List(0));
        }
        final b = ByteData(16)
          ..setUint32(0, params[0], Endian.little)
          ..setUint32(4, params[1], Endian.little)
          ..setUint32(8, params[2], Endian.little)
          ..setUint32(12, params[3], Endian.little);
        final r = await _request(cmdBeginWrite, payload: b.buffer.asUint8List(), cmdTimeout: effTimeout);
        return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));

      case WlResidentOp.beginWrite:
        if (params.length < 3) {
          return PtpCommandResult(PtpResponseCode.invalidParameter, const [], Uint8List(0));
        }
        final targetId = params[0];
        if (targetId != 0) {
          // Only WL.PATCH (target 0 -> kind 0x100) is exposed over STA.
          return PtpCommandResult(PtpResponseCode.invalidParameter, const [], Uint8List(0));
        }
        final b = ByteData(16)
          ..setUint32(0, 0x100, Endian.little)
          ..setUint32(4, 0, Endian.little)
          ..setUint32(8, params[1], Endian.little)
          ..setUint32(12, params[2], Endian.little);
        final r = await _request(cmdBeginWrite, payload: b.buffer.asUint8List(), cmdTimeout: effTimeout);
        return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));

      case WlExtOp.writeChunk:
      case WlResidentOp.writeChunk:
        final off = params.isNotEmpty ? params[0] : 0;
        final data = sendData ?? Uint8List(0);
        if (data.isEmpty) {
          final r = await _request(cmdWriteChunk, p0: off, payload: data, cmdTimeout: effTimeout);
          return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));
        }
        const maxChunk = 32768;
        for (var sub = 0; sub < data.length; sub += maxChunk) {
          final end = (sub + maxChunk).clamp(0, data.length);
          final slice = Uint8List.sublistView(data, sub, end);
          final r = await _request(
            cmdWriteChunk,
            p0: off + sub,
            payload: slice,
            cmdTimeout: effTimeout,
          );
          if (r.status != stOk) {
            return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));
          }
        }
        return PtpCommandResult(PtpResponseCode.ok, const [], Uint8List(0));

      case WlExtOp.commitWrite:
      case WlResidentOp.commitWrite:
        final r = await _request(cmdCommitWrite, cmdTimeout: effTimeout);
        return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));

      case WlExtOp.abortWrite:
      case WlResidentOp.abortWrite:
        final r = await _request(cmdAbortWrite, cmdTimeout: effTimeout);
        return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));

      case WlExtOp.reload:
        final mask = params.isNotEmpty ? params[0] : 0;
        final r = await _request(cmdReloadMask, p0: mask, cmdTimeout: effTimeout);
        return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));

      case WlExtOp.statLive:
        if (params.length < 3) {
          return PtpCommandResult(PtpResponseCode.invalidParameter, const [], Uint8List(0));
        }
        final r = await _request(
          cmdStatLiveBatch,
          p0: params[0],
          p1: ((params[1] & 0xFFFF) << 16) | (params[2] & 0xFFFF),
          cmdTimeout: effTimeout,
        );
        return PtpCommandResult(_mapStatus(r.status), const [], r.data);

      case WlExtOp.readLive:
        if (params.length < 4) {
          return PtpCommandResult(PtpResponseCode.invalidParameter, const [], Uint8List(0));
        }
        final folder = params[0];
        final num = params[1];
        final offset = params[2];
        final reqLen = params[3];
        final lb = ByteData(4)..setUint32(0, reqLen, Endian.little);
        final r = await _request(
          cmdReadLiveChunk,
          p0: ((folder & 0xFFFF) << 16) | (num & 0xFFFF),
          p1: offset,
          payload: lb.buffer.asUint8List(),
          cmdTimeout: const Duration(seconds: 15),
        );
        if (r.status != stOk) {
          return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));
        }
        return PtpCommandResult(PtpResponseCode.ok, const [], r.data);

      case WlExtOp.paramGet:
        final r = await _request(cmdParamGet, cmdTimeout: effTimeout);
        return PtpCommandResult(_mapStatus(r.status), const [], r.data);

      case WlExtOp.paramSet:
        if (params.length < 2) {
          return PtpCommandResult(PtpResponseCode.invalidParameter, const [], Uint8List(0));
        }
        Uint8List? extra;
        if (params.length >= 4) {
          final eb = ByteData(8)
            ..setUint32(0, params[2], Endian.little)
            ..setUint32(4, params[3], Endian.little);
          extra = eb.buffer.asUint8List();
        }
        final r = await _request(
          cmdParamSet,
          p0: params[0],
          p1: params[1],
          payload: extra,
          cmdTimeout: effTimeout,
        );
        return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));

      case WlExtOp.imenuGet:
        final r = await _request(cmdImenuGet, cmdTimeout: effTimeout);
        return PtpCommandResult(_mapStatus(r.status), const [], r.data);

      case WlExtOp.imenuSet:
        final r = await _request(
          cmdImenuSet,
          payload: sendData ?? Uint8List(0),
          cmdTimeout: effTimeout,
        );
        return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));

      case WlExtOp.slotOp:
        if (params.length < 3) {
          return PtpCommandResult(PtpResponseCode.invalidParameter, const [], Uint8List(0));
        }
        final op = params[0] & 0xFF;
        final kind = params[1] & 0xFF;
        final slotA = params[2] & 0xFF;
        final slotB = (params.length >= 4 ? params[3] : 0) & 0xFF;
        final packed = op | (kind << 8) | (slotA << 16) | (slotB << 24);
        final r = await _request(cmdSlotOp, p0: packed, cmdTimeout: effTimeout);
        return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));

      case WlExtOp.modeLookGet:
        final r = await _request(cmdModeLookGet, cmdTimeout: effTimeout);
        return PtpCommandResult(_mapStatus(r.status), const [], r.data);

      case PtpStandardOp.getPartialObject:
        if (params.length < 3) {
          return PtpCommandResult(PtpResponseCode.invalidParameter, const [], Uint8List(0));
        }
        final entry = _photos[params[0]];
        if (entry == null) {
          return PtpCommandResult(PtpResponseCode.invalidObjectHandle, const [], Uint8List(0));
        }
        final pathBytes = ascii.encode(entry.path);
        final hdr = ByteData(12 + pathBytes.length)
          ..setUint64(0, params[1], Endian.little)
          ..setUint32(8, params[2], Endian.little);
        for (var i = 0; i < pathBytes.length; i++) {
          hdr.setUint8(12 + i, pathBytes[i]);
        }
        final r = await _request(
          cmdReadFile,
          payload: hdr.buffer.asUint8List(),
          cmdTimeout: const Duration(seconds: 25),
        );
        return PtpCommandResult(_mapStatus(r.status), const [], r.data);

      case PtpNikonOp.startLiveView:
        autoFallbackToMirror = false;
        _consecutiveLvBusy = 0;
        if (isUsingJpegLiveView) {
          final r = await _request(cmdLvJpegStart, cmdTimeout: const Duration(seconds: 6));
          if (r.status == 6) {
            autoFallbackToMirror = true;
            return supportsLvMirror
                ? PtpCommandResult(PtpResponseCode.ok, const [], Uint8List(0))
                : PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));
          }
          if (r.status == 4) {
            return PtpCommandResult(PtpResponseCode.deviceBusy, const [], Uint8List(0));
          }
          return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));
        }
        if (!supportsLvMirror) {
          return PtpCommandResult(PtpResponseCode.operationNotSupported, const [], Uint8List(0));
        }
        return PtpCommandResult(PtpResponseCode.ok, const [], Uint8List(0));

      case PtpNikonOp.endLiveView:
        autoFallbackToMirror = false;
        _consecutiveLvBusy = 0;
        if (supportsLvJpeg) {
          try {
            await _request(cmdLvJpegStop, cmdTimeout: const Duration(seconds: 2));
          } catch (_) {}
        }
        return PtpCommandResult(PtpResponseCode.ok, const [], Uint8List(0));

      case PtpNikonOp.getLiveViewImage:
        if (isUsingJpegLiveView) {
          final r = await _request(cmdLvJpegGrab, cmdTimeout: const Duration(seconds: 3));
          if (r.status == 6) {
            autoFallbackToMirror = true;
            _consecutiveLvBusy = 0;
            return _ptpGrabLiveView(effTimeout);
          }
          if (r.status == 4) {
            _consecutiveLvBusy++;
            if (_consecutiveLvBusy >= 3 && supportsLvMirror) {
              autoFallbackToMirror = true;
              _consecutiveLvBusy = 0;
              return _ptpGrabLiveView(effTimeout);
            }
            return PtpCommandResult(PtpResponseCode.deviceBusy, const [], Uint8List(0));
          }
          _consecutiveLvBusy = 0;
          if (r.status != stOk) {
            return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));
          }
          return PtpCommandResult(PtpResponseCode.ok, const [], r.data);
        }
        return _ptpGrabLiveView(effTimeout);

      case PtpNikonOp.afDrive:
        if (!supportsRemoteCtrl) {
          return PtpCommandResult(PtpResponseCode.operationNotSupported, const [], Uint8List(0));
        }
        final r = await _request(cmdAfDrive, cmdTimeout: const Duration(seconds: 6));
        return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));

      case PtpNikonOp.initiateCaptureRecInMedia:
      case PtpStandardOp.initiateCapture:
        if (!supportsRemoteCtrl) {
          return PtpCommandResult(PtpResponseCode.operationNotSupported, const [], Uint8List(0));
        }
        final af = (opcode == PtpNikonOp.initiateCaptureRecInMedia &&
                params.isNotEmpty &&
                params[0] == 0xFFFFFFFE)
            ? 1
            : 0;
        final r = await _request(cmdCapture, p0: af, cmdTimeout: const Duration(seconds: 10));
        return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));

      default:
        return PtpCommandResult(PtpResponseCode.operationNotSupported, const [], Uint8List(0));
    }
  }

  static PtpCommandResult _encodeHandles(List<int> handles) {
    final out = ByteData(4 + handles.length * 4);
    out.setUint32(0, handles.length, Endian.little);
    for (var i = 0; i < handles.length; i++) {
      out.setUint32(4 + i * 4, handles[i], Endian.little);
    }
    return PtpCommandResult(PtpResponseCode.ok, const [], out.buffer.asUint8List());
  }

  Future<PtpCommandResult> _ptpListHandles(Duration effTimeout) async {
    _photos.clear();
    _dcimFolders.clear();
    final handles = <int>[];
    var cursor = 0;
    final useV2 = supportsPhotoMtime;
    final hdrLen = useV2 ? 16 : 12;
    for (var page = 0; page < 40; page++) {
      final r = await _request(
        cmdListPhotos,
        flags: useV2 ? listFlagMtimeV2 : 0,
        p0: cursor,
        p1: 64,
        cmdTimeout: effTimeout,
      );
      if (r.status != stOk) {
        return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));
      }
      final data = r.data;
      var pos = 0;
      while (pos + hdrLen <= data.length) {
        final bd = ByteData.sublistView(data, pos, pos + hdrLen);
        final pid = bd.getUint32(0, Endian.little);
        final sz = bd.getUint32(4, Endian.little);
        final mtSec = useV2 ? bd.getUint32(8, Endian.little) : 0;
        final kind = bd.getUint8(useV2 ? 12 : 8);
        final plen = bd.getUint8(useV2 ? 13 : 9);
        pos += hdrLen;
        if (plen < 6 || plen > 96 || pos + plen > data.length) break;
        final path = ascii.decode(Uint8List.sublistView(data, pos, pos + plen), allowInvalid: true);
        pos += plen;
        if (!path.contains(':') || !path.contains('.')) continue;
        final fm = _dcimFolderRe.firstMatch(path);
        if (fm != null) {
          final fn = int.tryParse(fm.group(1)!);
          if (fn != null && fn >= 100 && fn <= 999) {
            _dcimFolders.add(fn);
          }
        }
        _photos[pid] = _StaPhotoEntry(
          handle: pid,
          size: sz,
          kind: kind,
          path: path,
          captureDate: _decodeLocalPseudoEpoch(mtSec),
        );
        handles.add(pid);
      }
      if (r.aux == 0 || r.aux == cursor) break;
      cursor = r.aux;
    }
    return _encodeHandles(handles);
  }

  PtpCommandResult _ptpObjectInfo(int handle) {
    if (handle == _dcimRootHandle) {
      final out = BytesBuilder(copy: false);
      final fixed = ByteData(52)
        ..setUint32(0, 0x00010001, Endian.little)
        ..setUint16(4, 0x3001, Endian.little)
        ..setUint32(8, 0, Endian.little);
      out.add(fixed.buffer.asUint8List());
      out.add(_encodePtpString('DCIM'));
      out.add(const [0, 0, 0]);
      return PtpCommandResult(PtpResponseCode.ok, const [], out.toBytes());
    }
    if (handle > _dcimRootHandle && handle <= _dcimRootHandle + 999) {
      final folderNum = (handle - _dcimRootHandle).toString().padLeft(3, '0');
      final out = BytesBuilder(copy: false);
      final fixed = ByteData(52)
        ..setUint32(0, 0x00010001, Endian.little)
        ..setUint16(4, 0x3001, Endian.little)
        ..setUint32(8, 0, Endian.little);
      out.add(fixed.buffer.asUint8List());
      out.add(_encodePtpString('${folderNum}NZ_30'));
      out.add(const [0, 0, 0]);
      return PtpCommandResult(PtpResponseCode.ok, const [], out.toBytes());
    }
    final entry = _photos[handle];
    if (entry == null) {
      return PtpCommandResult(PtpResponseCode.invalidObjectHandle, const [], Uint8List(0));
    }
    final fnBytes = _encodePtpString(entry.filename);
    final out = BytesBuilder(copy: false);
    final fixed = ByteData(52)
      ..setUint32(0, 0x00010001, Endian.little)
      ..setUint16(4, entry.objectFormat, Endian.little)
      ..setUint32(8, entry.size, Endian.little);
    out.add(fixed.buffer.asUint8List());
    out.add(fnBytes);
    final dt = entry.captureDate;
    if (dt != null) {
      final p = (int v, [int w = 2]) => v.toString().padLeft(w, '0');
      out.add(_encodePtpString('${p(dt.year, 4)}${p(dt.month)}${p(dt.day)}T${p(dt.hour)}${p(dt.minute)}${p(dt.second)}'));
      out.add(const [0, 0]);
    } else {
      out.add(const [0, 0, 0]); // captureDate / modDate / keywords empty
    }
    return PtpCommandResult(PtpResponseCode.ok, const [], out.toBytes());
  }

  /// Converts a tightly-packed NV12 (BT.601 studio-swing) buffer into a 24-bit top-down BMP.
  static Uint8List nv12ToBmp24(Uint8List nv12, int offset, int w, int h) {
    final rowStride = (w * 3 + 3) & ~3;
    final imgBytes = rowStride * h;
    final fileSize = 54 + imgBytes;
    final out = Uint8List(fileSize);
    final hdr = ByteData.sublistView(out, 0, 54);
    hdr.setUint8(0, 0x42); // 'B'
    hdr.setUint8(1, 0x4D); // 'M'
    hdr.setUint32(2, fileSize, Endian.little);
    hdr.setUint32(10, 54, Endian.little); // pixel data offset
    hdr.setUint32(14, 40, Endian.little); // BITMAPINFOHEADER size
    hdr.setInt32(18, w, Endian.little);
    hdr.setInt32(22, -h, Endian.little); // top-down
    hdr.setUint16(26, 1, Endian.little); // planes
    hdr.setUint16(28, 24, Endian.little); // bpp
    hdr.setUint32(34, imgBytes, Endian.little);

    final yBase = offset;
    final uvBase = offset + w * h;
    for (var y = 0; y < h; y++) {
      final yRow = yBase + y * w;
      final uvRow = uvBase + (y >> 1) * w;
      var dst = 54 + y * rowStride;
      for (var x = 0; x < w; x++) {
        final yv = nv12[yRow + x];
        final uvOff = uvRow + (x & ~1);
        final cb = nv12[uvOff] - 128;
        final cr = nv12[uvOff + 1] - 128;
        final c = yv <= 16 ? 0 : (yv - 16) * 298;
        var r = (c + 409 * cr + 128) >> 8;
        var g = (c - 100 * cb - 208 * cr + 128) >> 8;
        var b = (c + 516 * cb + 128) >> 8;
        if (r < 0) {
          r = 0;
        } else if (r > 255) {
          r = 255;
        }
        if (g < 0) {
          g = 0;
        } else if (g > 255) {
          g = 255;
        }
        if (b < 0) {
          b = 0;
        } else if (b > 255) {
          b = 255;
        }
        out[dst] = b;
        out[dst + 1] = g;
        out[dst + 2] = r;
        dst += 3;
      }
    }
    return out;
  }

  Future<PtpCommandResult> _ptpGrabLiveView(Duration effTimeout) async {
    final scale = (liveViewScale == 1 || liveViewScale == 3) ? liveViewScale : 2;
    final t = effTimeout.inSeconds > 4 ? const Duration(seconds: 4) : effTimeout;
    final r = await _request(cmdGrabLv, p0: scale, cmdTimeout: t);
    if (r.status == 4) {
      return PtpCommandResult(PtpResponseCode.deviceBusy, const [], Uint8List(0));
    }
    if (r.status != stOk || r.data.length < 8) {
      return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));
    }
    final bd = ByteData.sublistView(r.data, 0, 8);
    final w = bd.getUint16(0, Endian.little);
    final h = bd.getUint16(2, Endian.little);
    final pixfmt = r.data[4];
    final need = 8 + (w * h * 3) ~/ 2;
    if (pixfmt != 1 || w < 64 || h < 64 || r.data.length < need) {
      return PtpCommandResult(PtpResponseCode.generalError, const [], Uint8List(0));
    }
    final bmp = nv12ToBmp24(r.data, 8, w, h);
    return PtpCommandResult(PtpResponseCode.ok, const [], bmp);
  }

  Future<PtpCommandResult> _ptpReadThumb(int handle, Duration effTimeout) async {
    final entry = _photos[handle];
    if (entry == null) {
      return PtpCommandResult(PtpResponseCode.invalidObjectHandle, const [], Uint8List(0));
    }
    final pathBytes = Uint8List.fromList(ascii.encode(entry.path));
    final r = await _request(cmdReadThumb, payload: pathBytes, cmdTimeout: effTimeout);
    return PtpCommandResult(_mapStatus(r.status), const [], r.data);
  }

  Future<PtpCommandResult> _ptpReadFile(int handle, Duration effTimeout) async {
    final entry = _photos[handle];
    if (entry == null) {
      return PtpCommandResult(PtpResponseCode.invalidObjectHandle, const [], Uint8List(0));
    }
    final pathBytes = ascii.encode(entry.path);
    final hdr = ByteData(12 + pathBytes.length)
      ..setUint64(0, 0, Endian.little)
      ..setUint32(8, 0, Endian.little); // 0 = stream entire file in one round-trip
    for (var i = 0; i < pathBytes.length; i++) {
      hdr.setUint8(12 + i, pathBytes[i]);
    }
    final r = await _request(
      cmdReadFile,
      payload: hdr.buffer.asUint8List(),
      cmdTimeout: const Duration(seconds: 45),
    );
    if (r.status != stOk) {
      return PtpCommandResult(_mapStatus(r.status), const [], Uint8List(0));
    }
    return PtpCommandResult(PtpResponseCode.ok, const [], r.data);
  }
}
