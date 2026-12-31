import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Discovered HaloLab Z30 running the 5 GHz STA TCP/UDP service.
class StaDiscoveredCamera {
  StaDiscoveredCamera({
    required this.ip,
    required this.port,
    required this.residentId,
    required this.ssid,
    required this.tag,
    required this.busy,
    required this.via,
    DateTime? seenAt,
  }) : seenAt = seenAt ?? DateTime.now();

  final String ip;
  final int port;
  final int residentId;
  final String ssid;
  final String tag;
  final bool busy;
  final String via; // 'beacon' | 'scan'
  final DateTime seenAt;

  String get displayName => ssid.isNotEmpty ? 'Z30 · $ssid ($ip)' : 'Z30 ($ip)';
}

/// Discovers HaloLab Z30 cameras running `halolab_sta` on the local Wi-Fi / phone hotspot
/// via UDP 15742 "HLZ3" beacons and fallback parallel TCP 15741 subnet scan.
class StaDiscovery {
  static const int tcpPort = 15741;
  static const int udpPort = 15742;
  static const int beaconMagic = 0x335A4C48; // "HLZ3"
  static const int callMagic = 0x4C434C48; // "HLCL"
  static const int _reqMagic = 0x31534C48; // "HLS1"
  static const int _respMagic = 0x31524C48; // "HLR1"

  /// Builds a 16-byte "HLCL" UDP call packet telling Z30 to reverse-connect to `localIp:listenPort`.
  static Uint8List buildCallPacket(String localIp, int listenPort) {
    final parts = localIp.split('.').map(int.tryParse).toList();
    if (parts.length != 4 || parts.any((e) => e == null || e < 0 || e > 255)) {
      throw ArgumentError('Invalid IPv4 address: $localIp');
    }
    final buf = Uint8List(16);
    final bd = ByteData.sublistView(buf);
    bd.setUint32(0, callMagic, Endian.little);
    buf[4] = parts[0]!;
    buf[5] = parts[1]!;
    buf[6] = parts[2]!;
    buf[7] = parts[3]!;
    bd.setUint16(8, listenPort & 0xFFFF, Endian.little);
    return buf;
  }

  /// Sends a UDP "HLCL" call packet bound explicitly to `localIp` so Android routes it
  /// through the hotspot / LAN interface instead of cellular 5G.
  static Future<bool> sendCallPacket({
    required String localIp,
    required String targetIp,
    required int listenPort,
    int udpPort = udpPort,
  }) async {
    RawDatagramSocket? sock;
    try {
      final pkt = buildCallPacket(localIp, listenPort);
      sock = await RawDatagramSocket.bind(InternetAddress(localIp), 0);
      sock.broadcastEnabled = true;
      final sent = sock.send(pkt, InternetAddress(targetIp), udpPort);
      return sent == pkt.length;
    } catch (_) {
      return false;
    } finally {
      sock?.close();
    }
  }

  /// Finds the local non-loopback IPv4 address sharing the same `/24` prefix as `targetIp`.
  static Future<InternetAddress?> findMatchingLocalAddress(String targetIp) async {
    final parts = targetIp.trim().split('.');
    if (parts.length != 4) return null;
    final prefix = '${parts[0]}.${parts[1]}.${parts[2]}.';
    try {
      for (final iface in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback && addr.address.startsWith(prefix)) {
            return addr;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  /// Listens for UDP 15742 beacons and optionally scans candidate `/24` prefixes concurrently.
  static Future<List<StaDiscoveredCamera>> discover({
    Duration timeout = const Duration(seconds: 4),
    List<String> subnetPrefixes = const [],
    bool enableSubnetScan = true,
  }) async {
    final found = <String, StaDiscoveredCamera>{};
    final done = Completer<void>();
    RawDatagramSocket? udp;
    Timer? timer;

    try {
      udp = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        udpPort,
        reuseAddress: true,
      );
      udp.broadcastEnabled = true;
      udp.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = udp?.receive();
        if (dg == null) return;
        final cam = parseBeacon(dg.data, fallbackIp: dg.address.address);
        if (cam != null) {
          found[cam.ip] = cam;
        }
      });
    } catch (_) {
      // Port busy or permission denied; fall back to TCP subnet scan.
    }

    timer = Timer(timeout, () {
      if (!done.isCompleted) done.complete();
    });

    Future<void>? scanTask;
    if (enableSubnetScan) {
      final prefixes = <String>{
        ...subnetPrefixes.where((p) => RegExp(r'^\d+\.\d+\.\d+$').hasMatch(p)),
        // Common Android / iOS / HarmonyOS hotspot subnets.
        '192.168.43',
        '192.168.137',
        '172.20.10',
      };
      // Also include local non-loopback IPv4 interfaces reported by Dart.
      try {
        for (final iface in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
          for (final addr in iface.addresses) {
            final parts = addr.address.split('.');
            if (parts.length == 4 && parts[0] != '127') {
              prefixes.add('${parts[0]}.${parts[1]}.${parts[2]}');
            }
          }
        }
      } catch (_) {}

      scanTask = _scanPrefixes(prefixes.toList(), found);
    }

    await Future.any([
      done.future,
      if (scanTask != null)
        scanTask.then((_) async {
          if (found.isNotEmpty) {
            if (!done.isCompleted) done.complete();
          }
        }),
    ]);

    timer.cancel();
    udp?.close();
    final list = found.values.toList()..sort((a, b) => a.ip.compareTo(b.ip));
    return list;
  }

  /// Parses a 64-byte "HLZ3" UDP beacon payload.
  static StaDiscoveredCamera? parseBeacon(Uint8List data, {String fallbackIp = ''}) {
    if (data.length < 64) return null;
    final bd = ByteData.sublistView(data);
    if (bd.getUint32(0, Endian.little) != beaconMagic) return null;
    final busy = data[5] != 0;
    final port = bd.getUint16(6, Endian.little);
    final ip = (data[8] != 0)
        ? '${data[8]}.${data[9]}.${data[10]}.${data[11]}'
        : fallbackIp;
    if (ip.isEmpty) return null;
    final residentId = bd.getUint32(12, Endian.little);
    final ssid = _readNullCstr(data, 16, 24);
    final tag = _readNullCstr(data, 40, 24);
    return StaDiscoveredCamera(
      ip: ip,
      port: port == 0 ? tcpPort : port,
      residentId: residentId,
      ssid: ssid,
      tag: tag,
      busy: busy,
      via: 'beacon',
    );
  }

  /// Directly probes one host on TCP 15741 with `PING (0x01)`.
  /// Binds [sourceAddress] (or the local IPv4 sharing the same `/24`) so Android
  /// routes the probe through the hotspot / LAN interface instead of cellular 5G.
  static Future<StaDiscoveredCamera?> probeHost(
    String ip, {
    int port = tcpPort,
    Duration timeout = const Duration(milliseconds: 550),
    InternetAddress? sourceAddress,
  }) async {
    Socket? sock;
    try {
      final localAddr = sourceAddress ?? await findMatchingLocalAddress(ip);
      if (localAddr != null) {
        try {
          sock = await Socket.connect(ip, port, sourceAddress: localAddr, timeout: timeout);
        } on SocketException catch (e) {
          final m = e.message.toLowerCase();
          if (m.contains('bind') || m.contains('assign')) {
            sock = await Socket.connect(ip, port, timeout: timeout);
          } else {
            rethrow;
          }
        }
      } else {
        sock = await Socket.connect(ip, port, timeout: timeout);
      }
      sock.setOption(SocketOption.tcpNoDelay, true);
      final req = ByteData(20)
        ..setUint32(0, _reqMagic, Endian.little)
        ..setUint16(4, 0x01, Endian.little)
        ..setUint16(6, 0, Endian.little)
        ..setUint32(8, 0, Endian.little)
        ..setUint32(12, 0, Endian.little)
        ..setUint32(16, 0, Endian.little);
      sock.add(req.buffer.asUint8List());
      await sock.flush();

      final buf = BytesBuilder(copy: false);
      final completer = Completer<Uint8List>();
      late final StreamSubscription<Uint8List> sub;
      sub = sock.listen(
        (chunk) {
          buf.add(chunk);
          final cur = buf.toBytes();
          if (cur.length >= 16) {
            final bd = ByteData.sublistView(cur);
            final plen = bd.getUint32(12, Endian.little);
            if (cur.length >= 16 + plen && !completer.isCompleted) {
              completer.complete(cur);
              sub.cancel();
            }
          }
        },
        onError: (Object e) {
          if (!completer.isCompleted) completer.completeError(e);
        },
        onDone: () {
          if (!completer.isCompleted) completer.completeError(StateError('EOF'));
        },
      );
      final raw = await completer.future.timeout(timeout);
      final bd = ByteData.sublistView(raw);
      if (bd.getUint32(0, Endian.little) != _respMagic || bd.getUint16(4, Endian.little) != 0) {
        return null;
      }
      final residentId = bd.getUint32(8, Endian.little);
      final plen = bd.getUint32(12, Endian.little);
      String ssid = '';
      String tag = '';
      if (plen > 0) {
        final jsonText = utf8.decode(Uint8List.sublistView(raw, 16, 16 + plen), allowMalformed: true);
        final map = jsonDecode(jsonText) as Map<String, dynamic>;
        ssid = map['ssid'] as String? ?? '';
        tag = map['tag'] as String? ?? '';
      }
      return StaDiscoveredCamera(
        ip: ip,
        port: port,
        residentId: residentId,
        ssid: ssid,
        tag: tag,
        busy: false,
        via: 'scan',
      );
    } catch (_) {
      return null;
    } finally {
      sock?.destroy();
    }
  }

  static Future<void> _scanPrefixes(
    List<String> prefixes,
    Map<String, StaDiscoveredCamera> found,
  ) async {
    final localByPrefix = <String, InternetAddress>{};
    try {
      for (final iface in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        final lower = iface.name.toLowerCase();
        if (lower.startsWith('rmnet') || lower.startsWith('ccmni') || lower.startsWith('dummy')) {
          continue;
        }
        for (final addr in iface.addresses) {
          if (addr.isLoopback) continue;
          final parts = addr.address.split('.');
          if (parts.length == 4) {
            localByPrefix.putIfAbsent('${parts[0]}.${parts[1]}.${parts[2]}', () => addr);
          }
        }
      }
    } catch (_) {}

    const batchSize = 32;
    for (final prefix in prefixes) {
      if (found.isNotEmpty) return;
      final src = localByPrefix[prefix];
      final candidates = [for (var i = 1; i <= 254; i++) '$prefix.$i'];
      for (var off = 0; off < candidates.length; off += batchSize) {
        if (found.isNotEmpty) return;
        final end = (off + batchSize).clamp(0, candidates.length);
        await Future.wait(
          candidates.sublist(off, end).map((ip) async {
            if (found.containsKey(ip) || (src != null && src.address == ip)) return;
            final cam = await probeHost(
              ip,
              timeout: const Duration(milliseconds: 350),
              sourceAddress: src,
            );
            if (cam != null) found[cam.ip] = cam;
          }),
        );
      }
    }
  }

  static String _readNullCstr(Uint8List data, int offset, int maxLen) {
    final end = (offset + maxLen).clamp(0, data.length);
    var stop = offset;
    while (stop < end && data[stop] != 0) {
      stop++;
    }
    return utf8.decode(Uint8List.sublistView(data, offset, stop), allowMalformed: true);
  }
}
