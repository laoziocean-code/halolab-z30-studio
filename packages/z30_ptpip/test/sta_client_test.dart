import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:z30_ptpip/z30_ptpip.dart';

Future<({
  int port,
  Map<String, Uint8List> written,
  List<int> reloads,
  List<int> lvScales,
  List<String> lvJpegOps,
  int Function() listCalls,
  int Function() readFileCalls,
  int Function() readLiveCalls,
  bool Function() shutdownSeen,
  Future<void> Function() close,
})> _startMockStaServer({bool lvBusy = false}) async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final written = <String, Uint8List>{};
  final reloads = <int>[];
  final lvScales = <int>[];
  final lvJpegOps = <String>[];
  var listCalls = 0;
  var readFileCalls = 0;
  var readLiveCalls = 0;
  var shutdownSeen = false;

  final jpg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, ...List<int>.filled(64, 0x4A), 0xFF, 0xD9]);
  final nef = Uint8List.fromList([0x4D, 0x4D, 0x00, 0x2A, ...List<int>.filled(70000, 0x4E)]);
  final lvp = Uint8List.fromList([0xFF, 0xD8, ...utf8.encode('LVP_FRAME'), 0xFF, 0xD9]);

  final curBuf = BytesBuilder();
  String? curKey;
  int? curCrc;

  void sendResp(Socket sock, int status, int aux, Uint8List data) {
    final hdr = ByteData(16)
      ..setUint32(0, StaTcpClient.respMagic, Endian.little)
      ..setUint16(4, status, Endian.little)
      ..setUint16(6, 0, Endian.little)
      ..setUint32(8, aux, Endian.little)
      ..setUint32(12, data.length, Endian.little);
    sock.add(hdr.buffer.asUint8List());
    if (data.isNotEmpty) sock.add(data);
  }

  server.listen((sock) {
    final rx = BytesBuilder(copy: false);
    sock.listen((chunk) {
      rx.add(chunk);
      while (true) {
        final all = rx.toBytes();
        if (all.length < 20) break;
        final bd = ByteData.sublistView(all);
        expect(bd.getUint32(0, Endian.little), StaTcpClient.reqMagic);
        final cmd = bd.getUint16(4, Endian.little);
        final p0 = bd.getUint32(8, Endian.little);
        final p1 = bd.getUint32(12, Endian.little);
        final plen = bd.getUint32(16, Endian.little);
        if (all.length < 20 + plen) break;
        final payload = Uint8List.fromList(all.sublist(20, 20 + plen));
        final rest = all.sublist(20 + plen);
        rx.clear();
        if (rest.isNotEmpty) rx.add(rest);

        switch (cmd) {
          case StaTcpClient.cmdPing:
            final json = jsonEncode({
              'proto': 1,
              'tag': 'halolab-m2-v35',
              'resident_id': '0x6926a9df',
              'ip': '127.0.0.1',
              'ssid': 'Meizu5G',
              'live_reload': true,
              'live_read': true,
              'lv_mirror': true,
              'lv_jpeg': true,
              'remote_ctrl': true,
              'sta_wifi': true,
              'qs_phones': true,
              'kinds': [1, 2, 3, 4, 5, 6, 7, 8, 9],
            });
            sendResp(sock, 0, 0x6926A9DF, Uint8List.fromList(utf8.encode(json)));
            break;
          case StaTcpClient.cmdListPhotos:
            listCalls++;
            final out = BytesBuilder();
            void addItem(int id, int sz, int kind, String path) {
              final pb = ascii.encode(path);
              final b = ByteData(12)
                ..setUint32(0, id, Endian.little)
                ..setUint32(4, sz, Endian.little)
                ..setUint8(8, kind)
                ..setUint8(9, pb.length);
              out.add(b.buffer.asUint8List());
              out.add(pb);
            }
            addItem(0x200001, jpg.length, 0, r'A:\DCIM\100NZ_30\DSC_0001.JPG');
            addItem(0x200002, nef.length, 1, r'A:\DCIM\104NZ_30\DSC_0002.NEF');
            sendResp(sock, 0, 0, out.toBytes());
            break;
          case StaTcpClient.cmdReadThumb:
            sendResp(sock, 0, jpg.length, jpg);
            break;
          case StaTcpClient.cmdReadFile:
            readFileCalls++;
            final pbd = ByteData.sublistView(payload);
            final off = pbd.getUint64(0, Endian.little);
            final maxLen = pbd.getUint32(8, Endian.little);
            final end = maxLen == 0 ? nef.length : (off + maxLen).clamp(0, nef.length);
            sendResp(sock, 0, nef.length, Uint8List.sublistView(nef, off, end));
            break;
          case StaTcpClient.cmdBeginWrite:
            final pbd = ByteData.sublistView(payload);
            final kind = pbd.getUint32(0, Endian.little);
            final slot = pbd.getUint32(4, Endian.little);
            curCrc = pbd.getUint32(12, Endian.little);
            curKey = 'kind${kind}_slot$slot';
            curBuf.clear();
            sendResp(sock, 0, 0, Uint8List(0));
            break;
          case StaTcpClient.cmdWriteChunk:
            curBuf.add(payload);
            sendResp(sock, 0, curBuf.length, Uint8List(0));
            break;
          case StaTcpClient.cmdCommitWrite:
            final data = curBuf.toBytes();
            if (curKey != null && Crc32.compute(data) == curCrc) {
              written[curKey!] = data;
              sendResp(sock, 0, curCrc!, Uint8List(0));
            } else {
              sendResp(sock, 3, 0, Uint8List(0));
            }
            break;
          case StaTcpClient.cmdReloadMask:
            reloads.add(p0);
            sendResp(sock, 0, p0, Uint8List(0));
            break;
          case StaTcpClient.cmdStatLiveBatch:
            final count = p1 & 0xFFFF;
            final b = ByteData(count * 4);
            b.setUint32(0, lvp.length, Endian.little);
            sendResp(sock, 0, count, b.buffer.asUint8List());
            break;
          case StaTcpClient.cmdReadLiveChunk:
            readLiveCalls++;
            final reqLen = ByteData.sublistView(payload).getUint32(0, Endian.little);
            final end = reqLen == 0 ? lvp.length : (p1 + reqLen).clamp(0, lvp.length);
            sendResp(sock, 0, lvp.length, Uint8List.sublistView(lvp, p1, end));
            break;
          case StaTcpClient.cmdLvJpegStart:
            lvJpegOps.add('start');
            sendResp(sock, lvBusy ? 4 : 0, 0, Uint8List(0));
            break;
          case StaTcpClient.cmdLvJpegStop:
            lvJpegOps.add('stop');
            sendResp(sock, 0, 0, Uint8List(0));
            break;
          case StaTcpClient.cmdLvJpegGrab:
            lvJpegOps.add('grab');
            if (lvBusy) {
              sendResp(sock, 4, 0, Uint8List(0));
            } else {
              sendResp(sock, 0, jpg.length, jpg);
            }
            break;
          case StaTcpClient.cmdAfDrive:
            lvJpegOps.add('af');
            sendResp(sock, 0, 0, Uint8List(0));
            break;
          case StaTcpClient.cmdCapture:
            lvJpegOps.add('cap:$p0');
            sendResp(sock, 0, 0, Uint8List(0));
            break;
          case StaTcpClient.cmdGrabLv:
            lvScales.add(p0);
            if (lvBusy) {
              sendResp(sock, 4, 0, Uint8List(0));
              break;
            }
            final ow = p0 == 1 ? 720 : (p0 == 3 ? 240 : 360);
            final oh = p0 == 1 ? 480 : (p0 == 3 ? 160 : 240);
            final frame = Uint8List(8 + (ow * oh * 3) ~/ 2);
            final fbd = ByteData.sublistView(frame, 0, 8)
              ..setUint16(0, ow, Endian.little)
              ..setUint16(2, oh, Endian.little)
              ..setUint8(4, 1)
              ..setUint8(5, p0);
            // Left half: BT.601 white (Y=235, Cb=128, Cr=128); right half: black (Y=16, Cb=128, Cr=128).
            final yBase = 8;
            for (var r = 0; r < oh; r++) {
              for (var x = 0; x < ow; x++) {
                frame[yBase + r * ow + x] = x < ow ~/ 2 ? 235 : 16;
              }
            }
            final uvBase = 8 + ow * oh;
            for (var i = 0; i < (ow * oh) ~/ 2; i++) {
              frame[uvBase + i] = 128;
            }
            final aux = (oh << 16) | ow;
            expect(fbd.getUint16(0, Endian.little), ow);
            sendResp(sock, 0, aux, frame);
            break;
          case StaTcpClient.cmdShutdownSta:
            shutdownSeen = true;
            sendResp(sock, 0, 0, Uint8List(0));
            break;
        }
      }
    });
  });

  return (
    port: server.port,
    written: written,
    reloads: reloads,
    lvScales: lvScales,
    lvJpegOps: lvJpegOps,
    listCalls: () => listCalls,
    readFileCalls: () => readFileCalls,
    readLiveCalls: () => readLiveCalls,
    shutdownSeen: () => shutdownSeen,
    close: server.close,
  );
}

void main() {
  test('StaDiscovery parses 64-byte HLZ3 beacon', () {
    final buf = Uint8List(64);
    final bd = ByteData.sublistView(buf);
    bd.setUint32(0, StaDiscovery.beaconMagic, Endian.little);
    buf[4] = 1;
    buf[5] = 0;
    bd.setUint16(6, 15741, Endian.little);
    buf[8] = 192;
    buf[9] = 168;
    buf[10] = 43;
    buf[11] = 88;
    bd.setUint32(12, 0x6926A9DF, Endian.little);
    buf.setRange(16, 16 + 7, utf8.encode('Meizu5G'));
    buf.setRange(40, 40 + 14, utf8.encode('halolab-m2-v35'));

    final cam = StaDiscovery.parseBeacon(buf);
    expect(cam, isNotNull);
    expect(cam!.ip, '192.168.43.88');
    expect(cam.port, 15741);
    expect(cam.residentId, 0x6926A9DF);
    expect(cam.ssid, 'Meizu5G');
    expect(cam.tag, 'halolab-m2-v35');
    expect(cam.busy, isFalse);
  });

  test('StaTcpClient adapts all Studio PTP operations via PtpIpClient.custom', () async {
    final mock = await _startMockStaServer();
    final sta = StaTcpClient(host: '127.0.0.1', port: mock.port);
    try {
      await sta.connect();
      final ptp = sta.toPtpClient();
      await ptp.openSession();

      final caps = await ptp.getHaloLabCaps();
      expect(caps['tag'], 'halolab-m2-v35');
      expect(caps['live_reload'], isTrue);
      expect(caps['live_read'], isTrue);
      expect(caps['kinds'], [1, 2, 3, 4, 5, 6, 7, 8, 9]);

      final storages = await ptp.getStorageIds();
      expect(storages, [0x00010001]);

      final handles = await ptp.listAllObjectHandles(storages.first);
      expect(handles, [0x200001, 0x200002]);

      final infoJpg = await ptp.getObjectInfo(0x200001);
      expect(infoJpg.filename, 'DSC_0001.JPG');
      expect(infoJpg.isJpeg, isTrue);

      final infoNef = await ptp.getObjectInfo(0x200002);
      expect(infoNef.filename, 'DSC_0002.NEF');
      expect(infoNef.isRaw, isTrue);

      final thumb = await ptp.getThumb(0x200001);
      expect(thumb.length, 70);

      final fullNef = await ptp.getObject(0x200002);
      expect(fullNef.length, 70004);
      expect(mock.readFileCalls(), 1); // single streaming request

      final staConf = Uint8List.fromList(utf8.encode('SSID=Meizu5G\tPSK=12345678\tNAME=Meizu21\n'));
      await ptp.writeExtFile(WlExtKind.staWifiConf, 0, staConf);
      expect(mock.written['kind8_slot0'], staConf);

      final phonesTxt = Uint8List.fromList(utf8.encode('AA:BB:CC:DD:EE:FF Meizu21\n'));
      await ptp.writeExtFile(WlExtKind.qsPhonesTxt, 0, phonesTxt);
      expect(mock.written['kind9_slot0'], phonesTxt);

      // Test automatic 32 KiB chunk splitting inside StaTcpClient.writeChunk
      final bigPatch = Uint8List.fromList(List<int>.generate(40000, (i) => i & 0xFF));
      await ptp.writeResidentFile(WlResidentTarget.wlPatch, bigPatch, chunkSize: 40000);
      expect(mock.written['kind256_slot0'], bigPatch);

      expect(await ptp.reloadHaloLab(WlReloadMask.all), isTrue);
      expect(mock.reloads, [WlReloadMask.all]);

      final liveSizes = await ptp.statLiveBatch(100, 1, 2);
      expect(liveSizes, [13, 0]);
      final liveBytes = await ptp.readLiveFile(100, 1, 13, chunkSize: 13);
      expect(utf8.decode(liveBytes.sublist(2, 11)), 'LVP_FRAME');
      expect(mock.readLiveCalls(), 1); // single streaming request

      // Virtual DCIM & NZ_30 folder association walk (no extra cmdListPhotos call).
      expect(mock.listCalls(), 1);
      final rootHandles = await ptp.getObjectHandles(storages.first, association: 0xFFFFFFFF);
      expect(rootHandles.length, 1);
      final dcimInfo = await ptp.getObjectInfo(rootHandles.first);
      expect(dcimInfo.isAssociation, isTrue);
      expect(dcimInfo.filename, 'DCIM');
      final subHandles = await ptp.getObjectHandles(storages.first, association: rootHandles.first);
      final subNames = <String>[];
      for (final sh in subHandles) {
        final si = await ptp.getObjectInfo(sh);
        expect(si.isAssociation, isTrue);
        subNames.add(si.filename);
      }
      expect(subNames, ['104NZ_30', '100NZ_30']);
      expect(mock.listCalls(), 1);

      // Default mode: high-speed hardware JPEG Live View + remote AF/shutter
      expect(sta.supportsLvJpeg, isTrue);
      expect(sta.supportsRemoteCtrl, isTrue);
      expect(sta.isUsingJpegLiveView, isTrue);
      await ptp.startLiveView();
      final lvJpg = await ptp.getLiveViewFrame();
      expect(lvJpg, isNotNull);
      expect(lvJpg!.jpeg[0], 0xFF);
      expect(lvJpg.jpeg[1], 0xD8);
      await ptp.afDrive();
      await ptp.triggerShutter(af: true, liveViewActive: true);
      await ptp.endLiveView();
      expect(mock.lvJpegOps, ['start', 'grab', 'af', 'cap:1', 'stop']);

      // Route B Live View mirror: ultra-fast 240x160, smooth 360x240 & HD 720x480 NV12 -> top-down 24-bit BMP.
      sta.preferJpegLiveView = false;
      expect(sta.supportsLvMirror, isTrue);
      await ptp.startLiveView();
      expect(sta.liveViewScale, 3);
      final lv3 = await ptp.getLiveViewFrame();
      expect(lv3, isNotNull);
      final b3d = ByteData.sublistView(lv3!.jpeg, 0, 54);
      expect(b3d.getInt32(18, Endian.little), 240);
      expect(b3d.getInt32(22, Endian.little), -160);
      expect(lv3.jpeg.length, 54 + 240 * 3 * 160);

      sta.liveViewScale = 2;
      final lv2 = await ptp.getLiveViewFrame();
      expect(lv2, isNotNull);
      final bmp2 = lv2!.jpeg;
      expect(bmp2[0], 0x42); // 'B'
      expect(bmp2[1], 0x4D); // 'M'
      final b2d = ByteData.sublistView(bmp2, 0, 54);
      expect(b2d.getInt32(18, Endian.little), 360);
      expect(b2d.getInt32(22, Endian.little), -240);
      expect(bmp2.length, 54 + 360 * 3 * 240);
      // Left pixel white (~255,255,255), right pixel black (0,0,0) in BGR order.
      expect(bmp2[54], inInclusiveRange(253, 255));
      expect(bmp2[55], inInclusiveRange(253, 255));
      expect(bmp2[56], inInclusiveRange(253, 255));
      final rightOff = 54 + 300 * 3;
      expect(bmp2[rightOff], 0);
      expect(bmp2[rightOff + 1], 0);
      expect(bmp2[rightOff + 2], 0);

      sta.liveViewScale = 1;
      final lv1 = await ptp.getLiveViewFrame();
      expect(lv1, isNotNull);
      final b1d = ByteData.sublistView(lv1!.jpeg, 0, 54);
      expect(b1d.getInt32(18, Endian.little), 720);
      expect(b1d.getInt32(22, Endian.little), -480);
      expect(lv1.jpeg.length, 54 + 720 * 3 * 480);
      expect(mock.lvScales, [3, 2, 1]);
      await ptp.endLiveView();

      await sta.shutdownCameraSta();
      expect(mock.shutdownSeen(), isTrue);
    } finally {
      await sta.close();
      await mock.close();
    }
  });

  test('StaTcpClient returns null LiveView frame when camera reports busy', () async {
    final mock = await _startMockStaServer(lvBusy: true);
    final sta = StaTcpClient(host: '127.0.0.1', port: mock.port);
    try {
      await sta.connect();
      sta.preferJpegLiveView = false;
      final ptp = sta.toPtpClient();
      await ptp.openSession();
      await ptp.startLiveView();
      expect(await ptp.getLiveViewFrame(), isNull);
    } finally {
      await sta.close();
      await mock.close();
    }
  });

  test('StaDiscovery builds 16-byte HLCL reverse call packet', () {
    final pkt = StaDiscovery.buildCallPacket('10.30.169.1', 15741);
    expect(pkt.length, 16);
    final bd = ByteData.sublistView(pkt);
    expect(bd.getUint32(0, Endian.little), StaDiscovery.callMagic);
    expect(pkt.sublist(4, 8), [10, 30, 169, 1]);
    expect(bd.getUint16(8, Endian.little), 15741);
  });

  test('StaTcpClient.fromAcceptedSocket completes reverse PING handshake', () async {
    final phoneServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = Completer<Socket>();
    phoneServer.listen((s) {
      if (!accepted.isCompleted) accepted.complete(s);
    });

    // Simulate camera reverse-connecting to phone listening port.
    final camSock = await Socket.connect(InternetAddress.loopbackIPv4, phoneServer.port);
    final rx = BytesBuilder(copy: false);
    camSock.listen((chunk) {
      rx.add(chunk);
      final all = rx.toBytes();
      if (all.length >= 20) {
        final bd = ByteData.sublistView(all);
        if (bd.getUint32(0, Endian.little) == StaTcpClient.reqMagic &&
            bd.getUint16(4, Endian.little) == StaTcpClient.cmdPing) {
          final body = utf8.encode('{"proto":1,"tag":"halolab-m2-v36","live_reload":true,"live_read":true}');
          final hdr = ByteData(16)
            ..setUint32(0, StaTcpClient.respMagic, Endian.little)
            ..setUint16(4, 0, Endian.little)
            ..setUint16(6, 0, Endian.little)
            ..setUint32(8, 0x6926A9DF, Endian.little)
            ..setUint32(12, body.length, Endian.little);
          camSock.add(hdr.buffer.asUint8List());
          camSock.add(body);
          rx.clear();
        }
      }
    });

    final client = StaTcpClient.fromAcceptedSocket(await accepted.future);
    try {
      await client.attachAccepted();
      expect(client.lastPing?['tag'], 'halolab-m2-v36');
      expect(client.lastPing?['live_reload'], isTrue);
    } finally {
      await client.close();
      camSock.destroy();
      await phoneServer.close();
    }
  });

  test('StaTcpClient.readFileChunked streams chunks, lets high-priority ping preempt, and honors cancel', () async {
    final mock = await _startMockStaServer();
    final sta = StaTcpClient(host: '127.0.0.1', port: mock.port);
    try {
      await sta.connect();
      final ptp = sta.toPtpClient();
      await ptp.openSession();
      final handles = await ptp.getObjectHandles(0x00010001);
      expect(handles, contains(0x200002));

      final progress = <int>[];
      var pingCompletedMidTransfer = false;
      final full = await sta.readFileChunked(
        0x200002,
        chunkBytes: 16384,
        onProgress: (done, total) {
          progress.add(done);
          if (progress.length == 1) {
            // Fire a high-priority control command while bulk chunks are running.
            ptp.getHaloLabCaps().then((_) => pingCompletedMidTransfer = true);
          }
        },
      );
      expect(full.length, 70004);
      expect(progress.length, greaterThanOrEqualTo(5));
      expect(progress.last, 70004);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(pingCompletedMidTransfer, isTrue);

      // Verify cancellation aborts mid-stream cleanly without corrupting TCP framing.
      var chunks = 0;
      await expectLater(
        sta.readFileChunked(
          0x200002,
          chunkBytes: 16384,
          onProgress: (_, __) => chunks++,
          isCancelled: () => chunks >= 2,
        ),
        throwsA(isA<PtpException>().having((e) => e.message, 'message', contains('取消'))),
      );
      expect(chunks, 2);
      // Connection must stay healthy after mid-stream cancel.
      expect(await ptp.getHaloLabCaps(), isNotEmpty);
    } finally {
      await sta.close();
      await mock.close();
    }
  });
}
