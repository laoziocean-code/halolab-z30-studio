import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:z30_ptpip/z30_ptpip.dart';

import 'android_platform.dart';
import 'transfer_models.dart';

class TransferTaskItem {
  TransferTaskItem({
    required this.asset,
    required this.part,
    this.gps,
    this.status = TransferTaskStatus.pending,
    this.error,
  });

  final CameraAsset asset;
  final CameraFilePart part;
  final GpsCoord? gps;
  TransferTaskStatus status;
  String? error;
}

enum TransferTaskStatus { pending, downloading, done, failed }

/// Singleton non-blocking transfer queue + 1.8s instant auto-scan + foreground keepalive.
class TransferQueue extends ChangeNotifier {
  TransferQueue({required this.ledger});

  final TransferLedger ledger;
  final List<TransferTaskItem> queue = [];
  final List<TransferTaskItem> failedTasks = [];

  bool autoScanEnabled = true;
  bool autoSaveEnabled = false;
  bool autoSaveIncludeRaw = false;
  bool attachGpsEnabled = false;
  GpsCoord? lastKnownGps;
  String? lastGpsHint;

  bool isProcessing = false;
  int completedCount = 0;
  int totalEnqueued = 0;
  String? currentFilename;
  TransferTaskItem? currentTask;
  int currentBytesDone = 0;
  int currentBytesTotal = 0;
  double currentSpeedBps = 0;
  bool _cancelCurrentFlag = false;

  double get currentProgress =>
      currentBytesTotal > 0 ? (currentBytesDone / currentBytesTotal).clamp(0.0, 1.0) : 0.0;

  String get speedLabel {
    if (currentSpeedBps <= 0) return '';
    final mbps = currentSpeedBps / (1024 * 1024);
    if (mbps >= 1.0) return '${mbps.toStringAsFixed(1)} MB/s';
    return '${(currentSpeedBps / 1024).toStringAsFixed(0)} KB/s';
  }

  void cancelCurrent() {
    _cancelCurrentFlag = true;
    notifyListeners();
  }

  void cancelQueuedItem(TransferTaskItem item) {
    queue.remove(item);
    notifyListeners();
  }

  void cancelAll() {
    _cancelCurrentFlag = true;
    queue.clear();
    notifyListeners();
  }

  Timer? _pollTimer;
  bool _polling = false;
  final Set<int> _knownHandles = {};
  void Function(List<CameraAsset> newAssets)? onNewAssets;

  File? _ledgerFile;

  Future<void> bindLedgerFile(File file) async {
    _ledgerFile = file;
    await ledger.loadFromFile(file);
    notifyListeners();
  }

  Future<void> persistLedger() async {
    final f = _ledgerFile;
    if (f != null) {
      await ledger.saveToFile(f);
    }
  }

  void seedKnownHandles(Iterable<int> handles) {
    _knownHandles.addAll(handles);
  }

  void startAutoScan({
    required StaTcpClient? Function() getStaClient,
    required PtpIpClient? Function() getPtpClient,
  }) {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 1800), (_) async {
      if (!autoScanEnabled || _polling || isProcessing) return;
      final sta = getStaClient();
      final ptp = getPtpClient();
      if ((sta == null || !sta.isConnected) && (ptp == null || !ptp.isConnected)) return;
      _polling = true;
      try {
        final freshParts = <CameraFilePart>[];
        if (sta != null && sta.isConnected) {
          final recent = await sta.listRecentPhotos(maxCount: 16);
          if (recent.isEmpty) return;
          if (_knownHandles.isEmpty) {
            // Seed initial baseline on first poll without flooding old shots as "new"
            _knownHandles.addAll(recent.map((r) => r.handle));
            return;
          }
          for (final r in recent) {
            if (_knownHandles.add(r.handle)) {
              freshParts.add(
                CameraFilePart(
                  handle: r.handle,
                  filename: r.filename,
                  sizeBytes: r.size,
                  captureDate: r.captureDate,
                ),
              );
            }
          }
        } else if (ptp != null && ptp.isConnected) {
          // USB-C / Camera AP incremental newest-handle probe (reverse order from newest)
          final handles = await ptp.getObjectHandles(0xFFFFFFFF);
          if (handles.isEmpty) return;
          if (_knownHandles.isEmpty) {
            _knownHandles.addAll(handles);
            return;
          }
          final newHandles = <int>[];
          for (final h in handles.reversed) {
            if (_knownHandles.add(h)) {
              newHandles.add(h);
              if (newHandles.length >= 12) break;
            }
          }
          for (final h in newHandles) {
            try {
              final info = await ptp.getObjectInfo(h);
              if (info.objectFormat == 0x3001) continue;
              freshParts.add(
                CameraFilePart(
                  handle: h,
                  filename: info.filename,
                  sizeBytes: info.compressedSize,
                  captureDate: info.captureDate,
                ),
              );
            } catch (_) {}
          }
        }
        if (freshParts.isEmpty) return;
        final freshAssets = CameraAsset.mergeParts(freshParts);
        if (attachGpsEnabled) {
          final loc = await AndroidPlatformBridge.getCurrentLocation();
          if (loc != null) {
            final g = GpsCoord(
              lat: loc.lat,
              lng: loc.lng,
              alt: loc.alt,
              accuracy: loc.accuracy,
              capturedAtMs: loc.timestampMs,
            );
            for (final a in freshAssets) {
              a.capturedGps = g;
            }
          }
        }
        onNewAssets?.call(freshAssets);
        if (autoSaveEnabled) {
          final pref = autoSaveIncludeRaw ? ExportFormatPref.both : ExportFormatPref.jpgOrLive;
          final client = getPtpClient();
          if (client != null) {
            enqueueAssets(freshAssets, pref: pref, attachGps: attachGpsEnabled, client: client, staClient: sta);
          }
        }
        notifyListeners();
      } catch (_) {
      } finally {
        _polling = false;
      }
    });
  }

  void stopAutoScan() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void toggleAutoSave(bool enabled, {bool? includeRaw}) {
    autoSaveEnabled = enabled;
    if (includeRaw != null) autoSaveIncludeRaw = includeRaw;
    if (enabled) {
      AndroidPlatformBridge.startTransferForeground(
        title: 'HaloLab 即拍即存已开启',
        text: '已存 ${ledger.todayCount()} 张 · 保持后台连接',
      );
    } else if (!isProcessing) {
      AndroidPlatformBridge.stopTransferForeground();
    }
    notifyListeners();
  }

  void enqueueAssets(
    List<CameraAsset> assets, {
    required ExportFormatPref pref,
    required bool attachGps,
    required PtpIpClient client,
    StaTcpClient? staClient,
  }) {
    for (final a in assets) {
      for (final part in a.filesForExport(pref)) {
        queue.add(
          TransferTaskItem(
            asset: a,
            part: part,
            gps: attachGps ? a.capturedGps : null,
          ),
        );
        totalEnqueued++;
      }
    }
    notifyListeners();
    if (!isProcessing && queue.isNotEmpty) {
      unawaited(_drain(client, staClient: staClient));
    }
  }

  void retryFailed(PtpIpClient client, {StaTcpClient? staClient}) {
    if (failedTasks.isEmpty) return;
    for (final t in failedTasks) {
      t.status = TransferTaskStatus.pending;
      t.error = null;
      queue.add(t);
    }
    failedTasks.clear();
    notifyListeners();
    if (!isProcessing) {
      unawaited(_drain(client, staClient: staClient));
    }
  }

  Future<void> _drain(PtpIpClient client, {StaTcpClient? staClient}) async {
    isProcessing = true;
    await AndroidPlatformBridge.startTransferForeground(
      title: 'HaloLab 正在传输照片',
      text: '已完成 $completedCount / $totalEnqueued',
    );
    notifyListeners();

    while (queue.isNotEmpty) {
      final task = queue.removeAt(0);
      task.status = TransferTaskStatus.downloading;
      currentTask = task;
      currentFilename = task.part.filename;
      currentBytesDone = 0;
      currentBytesTotal = task.part.sizeBytes;
      currentSpeedBps = 0;
      _cancelCurrentFlag = false;
      final startedAt = DateTime.now();
      var lastUiPush = DateTime.fromMillisecondsSinceEpoch(0);
      notifyListeners();
      try {
        Uint8List bytes;
        if (staClient != null && staClient.isConnected) {
          bytes = await staClient.readFileChunked(
            task.part.handle,
            chunkBytes: 1024 * 1024,
            isCancelled: () => _cancelCurrentFlag,
            onProgress: (done, total) {
              currentBytesDone = done;
              currentBytesTotal = total;
              final elapsedMs = DateTime.now().difference(startedAt).inMilliseconds;
              if (elapsedMs > 50) {
                currentSpeedBps = done * 1000.0 / elapsedMs;
              }
              final now = DateTime.now();
              if (now.difference(lastUiPush).inMilliseconds >= 120 || done >= total) {
                lastUiPush = now;
                notifyListeners();
              }
            },
          );
        } else {
          bytes = await client.getObjectChunked(
            task.part.handle,
            task.part.sizeBytes,
            chunkBytes: 1024 * 1024,
            isCancelled: () => _cancelCurrentFlag,
            onProgress: (done, total) {
              currentBytesDone = done;
              currentBytesTotal = total;
              final elapsedMs = DateTime.now().difference(startedAt).inMilliseconds;
              if (elapsedMs > 50) {
                currentSpeedBps = done * 1000.0 / elapsedMs;
              }
              final now = DateTime.now();
              if (now.difference(lastUiPush).inMilliseconds >= 120 || done >= total) {
                lastUiPush = now;
                notifyListeners();
              }
            },
          );
        }
        if (_cancelCurrentFlag) {
          throw Exception('已取消');
        }
        final allowGps = task.gps != null && !task.part.isRaw && !task.part.isVideo;
        final saved = await AndroidPlatformBridge.saveMediaToGalleryV2(
          task.part.filename,
          bytes,
          gpsLat: allowGps ? task.gps!.lat : null,
          gpsLng: allowGps ? task.gps!.lng : null,
          gpsAlt: allowGps ? task.gps!.alt : null,
        );
        String localCachePath = '';
        final appDir = AndroidPlatformBridge.cachedAppFilesDir;
        if (appDir != null && appDir.isNotEmpty) {
          try {
            final cacheFile = File('$appDir/transfer_cache/${task.part.filename}');
            await cacheFile.parent.create(recursive: true);
            await cacheFile.writeAsBytes(bytes, flush: false);
            localCachePath = cacheFile.path;
          } catch (_) {}
        }
        task.status = TransferTaskStatus.done;
        completedCount++;
        ledger.add(
          LedgerRecord(
            filename: task.part.filename,
            sizeBytes: task.part.sizeBytes > 0 ? task.part.sizeBytes : bytes.length,
            transferredAt: DateTime.now(),
            savedPath: saved?.savedPath ?? task.part.filename,
            contentUri: saved?.contentUri ?? '',
            localCachePath: localCachePath,
            format: task.part.isLive
                ? 'LIVE'
                : (task.part.isRaw ? 'NEF' : (task.part.isVideo ? 'MOV' : 'JPG')),
            gpsLat: allowGps ? task.gps!.lat : null,
            gpsLng: allowGps ? task.gps!.lng : null,
          ),
        );
        await persistLedger();
        await AndroidPlatformBridge.updateTransferForeground(
          title: 'HaloLab 正在传输照片',
          text: '已存 ${ledger.todayCount()} 张 · 队列剩余 ${queue.length} 项',
        );
      } catch (e) {
        if (_cancelCurrentFlag || e.toString().contains('取消')) {
          task.status = TransferTaskStatus.pending;
        } else {
          task.status = TransferTaskStatus.failed;
          task.error = e.toString();
          failedTasks.add(task);
        }
      }
      currentTask = null;
      currentBytesDone = 0;
      currentBytesTotal = 0;
      currentSpeedBps = 0;
      notifyListeners();
    }

    currentTask = null;
    currentFilename = null;
    isProcessing = false;
    if (autoSaveEnabled) {
      await AndroidPlatformBridge.updateTransferForeground(
        title: 'HaloLab 即拍即存已开启',
        text: '今日已存 ${ledger.todayCount()} 张 · 等待新照片',
      );
    } else if (client.isConnected) {
      await AndroidPlatformBridge.updateTransferForeground(
        title: '已连接 Nikon Z30',
        text: '后台保活中 · 今日已存 ${ledger.todayCount()} 张',
      );
    } else {
      await AndroidPlatformBridge.stopTransferForeground();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    stopAutoScan();
    super.dispose();
  }
}
