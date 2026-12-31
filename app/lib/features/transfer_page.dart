import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../core/android_platform.dart';
import '../core/studio_state.dart';
import '../core/transfer_models.dart';
import '../core/transfer_queue.dart';
import '../widgets/ios_liquid_glass.dart';
import '../widgets/media_preview_sheet.dart';
import '../widgets/transfer_history_drawer.dart';
import 'mobile_film_darkroom_page.dart';
import 'video_lut_page.dart';

class TransferPage extends StatefulWidget {
  const TransferPage({super.key, required this.state});
  final StudioState state;

  @override
  State<TransferPage> createState() => _TransferPageState();
}

enum _MediaFilter {
  all('全部'),
  starred('♥ 精选'),
  untransferred('仅未传'),
  live('实况'),
  jpg('JPG'),
  raw('RAW'),
  video('视频');

  const _MediaFilter(this.label);
  final String label;
}

enum _GalleryViewMode {
  all('全部'),
  byMonth('按月'),
  calendar('日历');

  const _GalleryViewMode(this.label);
  final String label;
}

class _TransferPageState extends State<TransferPage> {
  final List<CameraAsset> _assets = [];
  final Map<int, Uint8List> _thumbs = {};
  final Set<int> _thumbLoading = {};
  final List<CameraAsset> _thumbQueue = [];
  int _activeThumbJobs = 0;
  final List<int> _rawCacheOrder = [];
  final Map<int, String> _rawDiskCache = {};
  final Map<int, Future<Uint8List?>> _rawInFlight = {};
  final List<int> _jpgCacheOrder = [];
  final Map<int, String> _jpgDiskCache = {};

  ScanRange _scanRange = ScanRange.recent100;
  _MediaFilter _filter = _MediaFilter.all;
  _GalleryViewMode _viewMode = _GalleryViewMode.all;
  int _gridColumns = 3; // 2=大图, 3=标准, 4=紧凑
  String? _focusedMonthKey; // e.g. '2026-12'
  String? _focusedDayKey; // e.g. '2026-12-28'
  DateTime _calendarMonth = DateTime(DateTime.now().year, DateTime.now().month);
  ExportFormatPref _exportPref = ExportFormatPref.jpgOrLive;
  bool _sortNewestFirst = true;
  bool _selectionMode = false;
  bool _skewBannerDismissed = false;
  bool _scanning = false;
  String? _statusMsg;
  bool _dragSelectTarget = true;
  final Set<String> _dragTouchedKeys = {};

  TransferQueue get _queue => widget.state.transferQueue;

  @override
  void initState() {
    super.initState();
    _queue.addListener(_onQueueChanged);
    widget.state.addListener(_onStudioChanged);
    _queue.onNewAssets = _prependNewAssets;
    if (widget.state.isWifiConnected) {
      _queue.startAutoScan(
        getStaClient: () => widget.state.staClient,
        getPtpClient: () => widget.state.client,
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _assets.isEmpty && widget.state.isWifiConnected && !_scanning) {
        unawaited(_scanCamera());
      }
    });
  }

  @override
  void dispose() {
    // Keep global auto-scan running across tab switches; only detach UI callback.
    _queue.removeListener(_onQueueChanged);
    widget.state.removeListener(_onStudioChanged);
    _queue.onNewAssets = null;
    super.dispose();
  }

  void _onStudioChanged() {
    if (!mounted) return;
    if (_assets.isEmpty && widget.state.isWifiConnected && !_scanning) {
      unawaited(_scanCamera());
    }
  }

  void _onQueueChanged() {
    if (mounted) setState(() {});
  }

  void _prependNewAssets(List<CameraAsset> fresh) {
    if (!mounted || fresh.isEmpty) return;
    final byKey = {for (final a in _assets) a.groupKey: a};
    final added = <CameraAsset>[];
    var updated = false;
    for (final f in fresh) {
      final cur = byKey[f.groupKey];
      if (cur != null) {
        if (f.jpg != null && cur.jpg == null) { cur.jpg = f.jpg; updated = true; }
        if (f.raw != null && cur.raw == null) { cur.raw = f.raw; updated = true; }
        if (f.live != null && cur.live == null) { cur.live = f.live; updated = true; }
        if (f.video != null && cur.video == null) { cur.video = f.video; updated = true; }
      } else {
        byKey[f.groupKey] = f;
        added.add(f);
      }
    }
    if (added.isNotEmpty || updated) {
      setState(() {
        if (added.isNotEmpty) {
          _assets.insertAll(0, added);
          _statusMsg = '即拍即扫：发现 ${added.length} 组新作品';
        }
      });
    }
  }

  Future<void> _scanCamera() async {
    var client = await widget.state.ensureConnectedClient();
    if (client == null || !client.isConnected) {
      setState(() => _statusMsg = '请先在「监看」页连接相机');
      return;
    }
    setState(() {
      _scanning = true;
      _statusMsg = '正在按「${_scanRange.label}」扫描...';
    });
    try {
      final parts = <CameraFilePart>[];
      final seenHandles = <int>{};
      final sta = widget.state.staClient;
      final useFastStaRecent =
          sta != null && sta.isConnected && _scanRange != ScanRange.all;

      if (useFastStaRecent) {
        // Fast newest-first STA paged fetch: avoids reading all 700+ files when scanning Recent 100 / Today / 3d / Week!
        final cap = _scanRange == ScanRange.today
            ? 150
            : (_scanRange == ScanRange.recent100 ? 180 : 320);
        final recent = await sta.listRecentPhotos(maxCount: cap);
        for (final r in recent) {
          seenHandles.add(r.handle);
          parts.add(
            CameraFilePart(
              handle: r.handle,
              filename: r.filename,
              sizeBytes: r.size,
              captureDate: r.captureDate,
            ),
          );
        }
      } else {
        List<int> handles;
        try {
          handles = await client.getObjectHandles(0xFFFFFFFF);
        } catch (e) {
          if (e.toString().contains('STA') || e.toString().contains('断开')) {
            final reconnected = await widget.state.ensureConnectedClient();
            if (reconnected != null && reconnected.isConnected) {
              client = reconnected;
              handles = await client.getObjectHandles(0xFFFFFFFF);
            } else {
              rethrow;
            }
          } else {
            rethrow;
          }
        }
        // USB-C & Camera AP return handles oldest->newest; iterate newest-first so recent shots are NEVER truncated!
        final orderedHandles =
            (sta != null && sta.isConnected) ? handles : handles.reversed;
        final maxInspect = _scanRange == ScanRange.recent100
            ? 180
            : (_scanRange == ScanRange.all ? handles.length : 320);
        var inspected = 0;

        for (final h in orderedHandles) {
          if (inspected >= maxInspect) break;
          inspected++;
          seenHandles.add(h);
          try {
            final info = await client.getObjectInfo(h);
            if (info.objectFormat == 0x3001) continue; // skip folder
            parts.add(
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

      _queue.seedKnownHandles(seenHandles);
      final merged = CameraAsset.mergeParts(parts);
      if (!mounted) return;
      setState(() {
        _assets
          ..clear()
          ..addAll(merged);
        _scanning = false;
        _skewBannerDismissed = false;
        _statusMsg = merged.isEmpty
            ? '当前范围暂无照片'
            : '已按最新排序载入 ${merged.length} 组作品（${_scanRange.label}）';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _scanning = false;
        _statusMsg = '扫描失败：$e';
      });
    }
  }

  String _thumbCacheName(CameraAsset asset) {
    final p = asset.primaryPart;
    final clean = p.filename.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
    return '${clean}_${p.sizeBytes}.jpg';
  }

  Future<void> _loadThumb(CameraAsset asset) async {
    final handle = asset.primaryPart.handle;
    if (_thumbs.containsKey(handle) || _thumbLoading.contains(handle)) return;
    _thumbLoading.add(handle);

    // 1. RollPort-style instant local disk cache lookup (0ms on reconnect).
    final appDir = AndroidPlatformBridge.cachedAppFilesDir;
    if (appDir != null && appDir.isNotEmpty) {
      final cacheFile = File('$appDir/thumb_cache/${_thumbCacheName(asset)}');
      try {
        if (await cacheFile.exists()) {
          final bytes = await cacheFile.readAsBytes();
          if (bytes.isNotEmpty && mounted) {
            setState(() => _thumbs[handle] = bytes);
            _thumbLoading.remove(handle);
            return;
          }
        }
      } catch (_) {}
    }

    // 2. Viewport-priority bounded queue (max 2 concurrent camera thumb fetches).
    _thumbQueue.insert(0, asset);
    if (_thumbQueue.length > 48) {
      final dropped = _thumbQueue.removeLast();
      _thumbLoading.remove(dropped.primaryPart.handle);
    }
    _pumpThumbQueue();
  }

  void _pumpThumbQueue() {
    while (_activeThumbJobs < 2 && _thumbQueue.isNotEmpty) {
      final asset = _thumbQueue.removeAt(0);
      final handle = asset.primaryPart.handle;
      final client = widget.state.client;
      if (client == null || !client.isConnected) {
        _thumbLoading.remove(handle);
        continue;
      }
      _activeThumbJobs++;
      Future<void>(() async {
        try {
          final bytes = await client.getThumb(handle);
          if (bytes.isNotEmpty) {
            final appDir = AndroidPlatformBridge.cachedAppFilesDir;
            if (appDir != null && appDir.isNotEmpty) {
              try {
                final cacheFile = File('$appDir/thumb_cache/${_thumbCacheName(asset)}');
                await cacheFile.parent.create(recursive: true);
                await cacheFile.writeAsBytes(bytes, flush: false);
              } catch (_) {}
            }
            if (mounted) {
              setState(() => _thumbs[handle] = bytes);
            }
          }
        } catch (_) {
        } finally {
          _thumbLoading.remove(handle);
          _activeThumbJobs--;
          if (mounted) _pumpThumbQueue();
        }
      });
    }
  }

  List<CameraAsset> get _filteredAssets {
    final ranged = filterAssetsByRange(_assets, _scanRange);
    final list = ranged.where((a) {
      if (_focusedDayKey != null) {
        final dt = a.captureDate;
        if (dt == null) return false;
        final k = '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
        if (k != _focusedDayKey) return false;
      } else if (_focusedMonthKey != null) {
        final dt = a.captureDate;
        if (dt == null) return false;
        final k = '${dt.year}-${dt.month.toString().padLeft(2, '0')}';
        if (k != _focusedMonthKey) return false;
      }
      return switch (_filter) {
        _MediaFilter.all => true,
        _MediaFilter.starred => a.starred,
        _MediaFilter.untransferred => !_queue.ledger.isTransferred(a),
        _MediaFilter.live => a.hasLive,
        _MediaFilter.jpg => a.hasJpg,
        _MediaFilter.raw => a.hasRaw,
        _MediaFilter.video => a.isVideo,
      };
    }).toList();
    list.sort((a, b) {
      final ta = a.captureDate;
      final tb = b.captureDate;
      int cmp;
      if (ta != null && tb != null) {
        cmp = tb.compareTo(ta);
        if (cmp == 0) cmp = b.number.compareTo(a.number);
      } else {
        cmp = b.number.compareTo(a.number);
      }
      return _sortNewestFirst ? cmp : -cmp;
    });
    return list;
  }

  List<({String label, List<CameraAsset> assets})> _groupByDate(List<CameraAsset> list) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final order = <String>[];
    final map = <String, List<CameraAsset>>{};
    for (final a in list) {
      final dt = a.captureDate;
      String key;
      if (dt == null) {
        key = '未记录时间';
      } else {
        final d = DateTime(dt.year, dt.month, dt.day);
        final ymd = '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
        if (d == today) {
          key = '今天 · $ymd';
        } else if (d == yesterday) {
          key = '昨天 · $ymd';
        } else {
          key = ymd;
        }
      }
      if (!map.containsKey(key)) {
        order.add(key);
        map[key] = [];
      }
      map[key]!.add(a);
    }
    return [for (final k in order) (label: k, assets: map[k]!)];
  }

  List<CameraAsset> get _selectedAssets => _assets.where((a) => a.selected).toList();

  Future<void> _exportSelected() async {
    final picked = _selectedAssets;
    if (picked.isEmpty) return;
    final client = await widget.state.ensureConnectedClient();
    if (client == null || !client.isConnected) {
      if (mounted) setState(() => _statusMsg = '连接已断开，请确认相机 5GHz 开启后重试');
      return;
    }

    if (_queue.attachGpsEnabled) {
      final now = DateTime.now();
      final stale = picked.where((a) {
        if (a.capturedGps != null) return false;
        final t = a.captureDate;
        return t != null && now.difference(t) > const Duration(hours: 2);
      }).toList();
      if (stale.isNotEmpty && mounted) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('定位写入确认'),
            content: Text('选中包含 ${stale.length} 张 2 小时前拍摄的照片，是否仍写入当前手机位置？'),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
              TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('继续写入')),
            ],
          ),
        );
        if (ok != true) return;
      }
      final loc = await AndroidPlatformBridge.getCurrentLocation();
      if (loc != null) {
        final g = GpsCoord(
          lat: loc.lat,
          lng: loc.lng,
          alt: loc.alt,
          accuracy: loc.accuracy,
          capturedAtMs: loc.timestampMs,
        );
        for (final a in picked) {
          a.capturedGps ??= g;
        }
      }
    }

    _queue.enqueueAssets(
      picked,
      pref: _exportPref,
      attachGps: _queue.attachGpsEnabled,
      client: client,
      staClient: widget.state.staClient,
    );
    if (mounted) {
      setState(() {
        for (final a in picked) {
          a.selected = false;
        }
        _selectionMode = false;
      });
    }
  }

  Future<GpsCoord?> _refreshGpsStatus({bool showFeedback = false}) async {
    final res = await AndroidPlatformBridge.getCurrentLocationDetailed();
    if (res.lat != null && res.lng != null) {
      final g = GpsCoord(
        lat: res.lat!,
        lng: res.lng!,
        alt: res.alt,
        accuracy: res.accuracy,
        capturedAtMs: res.timestampMs,
      );
      _queue.lastKnownGps = g;
      final ns = g.lat >= 0 ? 'N' : 'S';
      final ew = g.lng >= 0 ? 'E' : 'W';
      final coordText = '${g.lat.abs().toStringAsFixed(4)}°$ns, ${g.lng.abs().toStringAsFixed(4)}°$ew';
      _queue.lastGpsHint = '📍 定位就绪：$coordText (精度 ${(g.accuracy ?? 0).toStringAsFixed(0)}m)';
      if (mounted) {
        setState(() => _statusMsg = _queue.lastGpsHint);
        if (showFeedback) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已开启 GPS 写入（$coordText，写入 JPG/实况 EXIF）')),
          );
        }
      }
      return g;
    }
    final errMsg = switch (res.error) {
      'permission_requested' => '请在弹窗中允许定位权限，授权后再点一次「GPS」刷新坐标',
      'location_disabled' => '手机系统定位服务未开启，请下拉状态栏打开「位置信息」',
      'timeout' => '定位获取超时，请到窗边或打开网络定位后重试',
      _ => '暂未获取到手机位置，请确认定位权限与系统定位已开启',
    };
    _queue.lastGpsHint = '⚠ GPS 未就绪：$errMsg';
    if (mounted) {
      setState(() => _statusMsg = _queue.lastGpsHint);
      if (showFeedback) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(errMsg)));
      }
    }
    return _queue.lastKnownGps;
  }

  Future<void> _toggleGps() async {
    final next = !_queue.attachGpsEnabled;
    setState(() => _queue.attachGpsEnabled = next);
    if (!next) {
      setState(() => _statusMsg = '已关闭 GPS 写入');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已关闭 GPS 写入')));
      }
      return;
    }
    setState(() => _statusMsg = '正在获取手机实时 GPS 定位...');
    await _refreshGpsStatus(showFeedback: true);
  }

  Future<void> _attachGpsToAssets(List<CameraAsset> targets) async {
    if (!_queue.attachGpsEnabled || targets.isEmpty) return;
    final g = await _refreshGpsStatus(showFeedback: false);
    if (g != null) {
      for (final a in targets) {
        a.capturedGps ??= g;
      }
    }
  }

  Future<void> _enqueueAllUntransferred() async {
    final client = await widget.state.ensureConnectedClient();
    if (client == null || !client.isConnected) {
      if (mounted) setState(() => _statusMsg = '连接已断开，请先重连相机');
      return;
    }
    final starredTodo = _filter == _MediaFilter.starred
        ? _filteredAssets.toList()
        : _filteredAssets.where((a) => !_queue.ledger.isTransferred(a)).toList();
    if (starredTodo.isEmpty) {
      setState(() => _statusMsg = _filter == _MediaFilter.starred ? '还没有标记 ♥ 精选的照片' : '当前列表已全部传输完毕');
      return;
    }
    await _attachGpsToAssets(starredTodo);
    _queue.enqueueAssets(
      starredTodo,
      pref: _exportPref,
      attachGps: _queue.attachGpsEnabled,
      client: client,
      staClient: widget.state.staClient,
    );
  }

  Future<String?> _extractLiveMp4Path(CameraFilePart livePart) async {
    final appDir = AndroidPlatformBridge.cachedAppFilesDir ?? await AndroidPlatformBridge.getAppFilesDir();
    if (appDir == null || appDir.isEmpty) return null;
    final mp4File = File('$appDir/transfer_cache/${livePart.filename}.mp4');
    if (await mp4File.exists() && await mp4File.length() > 1024) {
      return mp4File.path;
    }
    final jpgPath = await _ensureCachedFile(livePart);
    if (jpgPath == null) return null;
    final bytes = await File(jpgPath).readAsBytes();
    // Locate embedded MP4 start: search for `ftyp` box after JPEG header (offset >= 256).
    int mp4Start = -1;
    for (var i = bytes.length - 12; i >= 256; i--) {
      if (bytes[i] == 0x66 && bytes[i + 1] == 0x74 && bytes[i + 2] == 0x79 && bytes[i + 3] == 0x70) {
        if (i >= 4) {
          final boxLen = (bytes[i - 4] << 24) | (bytes[i - 3] << 16) | (bytes[i - 2] << 8) | bytes[i - 1];
          if (boxLen >= 16 && boxLen <= 64) {
            mp4Start = i - 4;
            break;
          }
        }
      }
    }
    if (mp4Start < 0 || bytes.length - mp4Start < 1024) return null;
    int mp4End = bytes.length;
    if (mp4End - mp4Start > 32 &&
        bytes[mp4End - 4] == 0x53 &&
        bytes[mp4End - 3] == 0x45 &&
        bytes[mp4End - 2] == 0x46 &&
        bytes[mp4End - 1] == 0x54) {
      mp4End -= 32;
    }
    await mp4File.parent.create(recursive: true);
    await mp4File.writeAsBytes(Uint8List.sublistView(bytes, mp4Start, mp4End), flush: true);
    return mp4File.path;
  }

  Future<String?> _ensureCachedFile(CameraFilePart part) async {
    final appDir = AndroidPlatformBridge.cachedAppFilesDir ?? await AndroidPlatformBridge.getAppFilesDir();
    if (appDir == null || appDir.isEmpty) return null;
    final f = File('$appDir/transfer_cache/${part.filename}');
    if (await f.exists()) return f.path;
    final client = await widget.state.ensureConnectedClient();
    if (client == null || !client.isConnected) return null;
    final bytes = await client.getObject(part.handle);
    await f.parent.create(recursive: true);
    await f.writeAsBytes(bytes);
    return f.path;
  }

  Future<Uint8List?> _loadJpgBytesCached(CameraAsset asset) async {
    final p = asset.live ?? asset.jpg;
    if (p == null) return _thumbs[asset.primaryPart.handle];
    final cachedPath = _jpgDiskCache[p.handle];
    if (cachedPath != null) {
      final f = File(cachedPath);
      if (await f.exists() && (p.sizeBytes <= 0 || await f.length() == p.sizeBytes)) {
        return f.readAsBytes();
      }
    }
    final client = await widget.state.ensureConnectedClient();
    if (client == null || !client.isConnected) return _thumbs[asset.primaryPart.handle];
    final bytes = await client.getObject(p.handle);
    try {
      final dir = Directory('${Directory.systemTemp.path}/halolab_preview_cache');
      await dir.create(recursive: true);
      final f = File('${dir.path}/jpg_${p.handle}_${p.filename}');
      await f.writeAsBytes(bytes);
      _jpgDiskCache[p.handle] = f.path;
      _jpgCacheOrder.remove(p.handle);
      _jpgCacheOrder.add(p.handle);
      while (_jpgCacheOrder.length > 16) {
        final evict = _jpgCacheOrder.removeAt(0);
        final oldPath = _jpgDiskCache.remove(evict);
        if (oldPath != null) unawaited(File(oldPath).delete().catchError((_) => File(oldPath)));
      }
    } catch (_) {}
    return bytes;
  }

  Future<Uint8List?> _loadRawBytesCached(CameraAsset asset) {
    final raw = asset.raw;
    if (raw == null) return Future.value(null);
    final inflight = _rawInFlight[raw.handle];
    if (inflight != null) return inflight;
    final fut = () async {
      final cachedPath = _rawDiskCache[raw.handle];
      if (cachedPath != null) {
        final f = File(cachedPath);
        if (await f.exists() && (raw.sizeBytes <= 0 || await f.length() == raw.sizeBytes)) {
          _rawCacheOrder.remove(raw.handle);
          _rawCacheOrder.add(raw.handle);
          return f.readAsBytes();
        }
      }
      final client = await widget.state.ensureConnectedClient();
      if (client == null || !client.isConnected) return null;
      final bytes = await client.getObject(raw.handle);
      try {
        final dir = Directory('${Directory.systemTemp.path}/halolab_raw_cache');
        await dir.create(recursive: true);
        final f = File('${dir.path}/raw_${raw.handle}_${raw.filename}');
        await f.writeAsBytes(bytes);
        _rawDiskCache[raw.handle] = f.path;
        _rawCacheOrder.remove(raw.handle);
        _rawCacheOrder.add(raw.handle);
        while (_rawCacheOrder.length > 8) {
          final evict = _rawCacheOrder.removeAt(0);
          final oldPath = _rawDiskCache.remove(evict);
          if (oldPath != null) unawaited(File(oldPath).delete().catchError((_) => File(oldPath)));
        }
      } catch (_) {}
      return bytes;
    }();
    _rawInFlight[raw.handle] = fut;
    fut.whenComplete(() {
      if (identical(_rawInFlight[raw.handle], fut)) _rawInFlight.remove(raw.handle);
    });
    return fut;
  }

  Widget _buildPreviewForAsset(CameraAsset asset, {int? pageIndex, int? pageTotal}) {
    return MediaPreviewSheet(
      asset: asset,
      pageIndex: pageIndex,
      pageTotal: pageTotal,
      loadJpgBytes: () => _loadJpgBytesCached(asset),
      loadRawBytes: asset.hasRaw ? () => _loadRawBytesCached(asset) : null,
      loadVideoPath: asset.isVideo && asset.video != null
          ? () => _ensureCachedFile(asset.video!)
          : null,
      loadLiveMp4Path: asset.hasLive && asset.live != null
          ? () => _extractLiveMp4Path(asset.live!)
          : null,
      onToggleStar: (starred) {
        if (mounted) setState(() => asset.starred = starred);
      },
      onSaveJpg: (asset.live != null || asset.jpg != null)
          ? () async {
              final client = await widget.state.ensureConnectedClient();
              if (client != null) {
                await _attachGpsToAssets([asset]);
                _queue.enqueueAssets(
                  [asset],
                  pref: ExportFormatPref.jpgOrLive,
                  attachGps: _queue.attachGpsEnabled,
                  client: client,
                  staClient: widget.state.staClient,
                );
              }
            }
          : null,
      onSaveRaw: asset.hasRaw
          ? () async {
              final client = await widget.state.ensureConnectedClient();
              if (client != null) {
                _queue.enqueueAssets(
                  [asset],
                  pref: ExportFormatPref.rawOnly,
                  attachGps: false,
                  client: client,
                  staClient: widget.state.staClient,
                );
              }
            }
          : null,
      onSaveVideo: asset.isVideo
          ? () async {
              final client = await widget.state.ensureConnectedClient();
              if (client != null) {
                _queue.enqueueAssets(
                  [asset],
                  pref: ExportFormatPref.both,
                  attachGps: false,
                  client: client,
                  staClient: widget.state.staClient,
                );
              }
            }
          : null,
      onOpenDarkroom: (jpg, raw) {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => MobileFilmDarkroomPage(
              filename: asset.displayName,
              jpgBytes: jpg,
              rawBytes: raw,
              onSaved: (rec) {
                _queue.ledger.add(rec);
                unawaited(_queue.persistLedger());
              },
            ),
          ),
        );
      },
      onOpenSpektra: () async {
        final path = await _ensureCachedFile(asset.raw ?? asset.primaryPart);
        if (path != null) await AndroidPlatformBridge.openInExternalRawEditor(path);
      },
      onOpenVideoLut: asset.isVideo
          ? () async {
              final path = await _ensureCachedFile(asset.video!);
              if (path == null || !mounted) return;
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => VideoLutPage(
                    videoPath: path,
                    filename: asset.video!.filename,
                    onSaved: (rec) {
                      _queue.ledger.add(rec);
                      unawaited(_queue.persistLedger());
                    },
                  ),
                ),
              );
            }
          : null,
    );
  }

  void _openPreview(CameraAsset asset, List<CameraAsset> scope) {
    final idx = scope.indexWhere((a) => a.groupKey == asset.groupKey);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => GalleryPreviewModal(
          assets: scope.isEmpty ? [asset] : scope,
          initialIndex: idx >= 0 ? idx : 0,
          pageBuilder: (_, item, pageIdx, pageTot) =>
              _buildPreviewForAsset(item, pageIndex: pageIdx, pageTotal: pageTot),
        ),
      ),
    );
  }

  void _openTransferQueueSheet() {
    final t = IosGlassTokens.of(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => AnimatedBuilder(
        animation: _queue,
        builder: (_, __) {
          final pct = (_queue.currentProgress * 100).round();
          final doneMb = (_queue.currentBytesDone / (1024 * 1024)).toStringAsFixed(1);
          final totMb = (_queue.currentBytesTotal / (1024 * 1024)).toStringAsFixed(1);
          return SafeArea(
            child: Container(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.72),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
              decoration: BoxDecoration(
                color: t.glassFillStrong,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(child: Container(width: 38, height: 4, decoration: BoxDecoration(color: t.inkMuted, borderRadius: BorderRadius.circular(2)))),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Text('传输队列详情', style: TextStyle(color: t.ink, fontSize: 16, fontWeight: FontWeight.w700)),
                      const Spacer(),
                      if (_queue.isProcessing || _queue.queue.isNotEmpty)
                        TextButton(
                          onPressed: _queue.cancelAll,
                          child: Text('全部取消', style: TextStyle(color: t.danger, fontSize: 12.5, fontWeight: FontWeight.w600)),
                        ),
                      if (_queue.failedTasks.isNotEmpty && widget.state.client != null)
                        TextButton(
                          onPressed: () => _queue.retryFailed(widget.state.client!, staClient: widget.state.staClient),
                          child: Text('重试失败', style: TextStyle(color: t.accent, fontSize: 12.5, fontWeight: FontWeight.w600)),
                        ),
                    ],
                  ),
                  if (_queue.isProcessing && _queue.currentFilename != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: t.accent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: t.accent.withValues(alpha: 0.35)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '正在传输：${_queue.currentFilename}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: t.ink, fontSize: 13, fontWeight: FontWeight.w700),
                                ),
                              ),
                              TextButton(
                                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                                onPressed: _queue.cancelCurrent,
                                child: Text('取消', style: TextStyle(color: t.danger, fontSize: 12)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: _queue.currentBytesTotal > 0 ? _queue.currentProgress : null,
                              minHeight: 6,
                              backgroundColor: Colors.white12,
                              color: t.accent,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Text('$pct%  ·  $doneMb / $totMb MB', style: TextStyle(color: t.inkSecondary, fontSize: 11.5)),
                              const Spacer(),
                              if (_queue.speedLabel.isNotEmpty)
                                Text(_queue.speedLabel, style: TextStyle(color: t.accent, fontSize: 11.5, fontWeight: FontWeight.w700)),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  if (_queue.queue.isEmpty && _queue.failedTasks.isEmpty && !_queue.isProcessing)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 20),
                      child: Center(child: Text('当前没有等待中的传输任务', style: TextStyle(color: t.inkMuted, fontSize: 12.5))),
                    )
                  else
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        children: [
                          for (final item in _queue.queue)
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: Text(item.part.filename, style: TextStyle(color: t.ink, fontSize: 12.5)),
                              subtitle: Text(
                                '排队中 · ${(item.part.sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB',
                                style: TextStyle(color: t.inkMuted, fontSize: 11),
                              ),
                              trailing: IconButton(
                                icon: Icon(Icons.close_rounded, size: 18, color: t.inkSecondary),
                                onPressed: () => _queue.cancelQueuedItem(item),
                              ),
                            ),
                          for (final item in _queue.failedTasks)
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: Text(item.part.filename, style: TextStyle(color: t.danger, fontSize: 12.5)),
                              subtitle: Text(item.error ?? '传输失败', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: t.inkMuted, fontSize: 11)),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _openHistoryDrawer() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TransferHistoryDrawer(
          ledger: _queue.ledger,
          onPersist: _queue.persistLedger,
          onOpenDarkroom: (rec) async {
            if (rec.localCachePath.isEmpty || !File(rec.localCachePath).existsSync()) return;
            final bytes = await File(rec.localCachePath).readAsBytes();
            if (!mounted) return;
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => MobileFilmDarkroomPage(
                  filename: rec.filename,
                  jpgBytes: rec.format == 'NEF' ? null : bytes,
                  rawBytes: rec.format == 'NEF' ? bytes : null,
                  sourceFilePath: rec.localCachePath,
                  onSaved: (saved) {
                    _queue.ledger.add(saved);
                    unawaited(_queue.persistLedger());
                  },
                ),
              ),
            );
          },
          onOpenVideoLut: (rec) {
            if (rec.localCachePath.isEmpty || !File(rec.localCachePath).existsSync()) return;
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => VideoLutPage(
                  videoPath: rec.localCachePath,
                  filename: rec.filename,
                  onSaved: (saved) {
                    _queue.ledger.add(saved);
                    unawaited(_queue.persistLedger());
                  },
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final filtered = _filteredAssets;
    final dateGroups = _groupByDate(filtered);
    final selectedCount = _selectedAssets.length;
    final skewDays = _skewBannerDismissed ? 0 : detectClockSkewDays(_assets);
    final topPad = MediaQuery.paddingOf(context).top;

    return Stack(
      children: [
        Column(
          children: [
            SizedBox(height: topPad + 54),
            // 3-layer clean top control card
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: IosGlassSurface(
                radius: 22,
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Row 1: Refresh + Auto-Scan + Auto-Save + GPS + History + Select
                    Row(
                      children: [
                        IosGlassButton(
                          label: '刷新',
                          icon: Icons.refresh_rounded,
                          primary: true,
                          compact: true,
                          loading: _scanning,
                          onPressed: _scanCamera,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                IosGlassChip(
                                  label: _queue.autoScanEnabled ? '即拍即扫开' : '即拍即扫',
                                  selected: _queue.autoScanEnabled,
                                  onTap: () => setState(() => _queue.autoScanEnabled = !_queue.autoScanEnabled),
                                ),
                                const SizedBox(width: 5),
                                GestureDetector(
                                  onLongPress: () {
                                    _queue.toggleAutoSave(_queue.autoSaveEnabled, includeRaw: !_queue.autoSaveIncludeRaw);
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text(_queue.autoSaveIncludeRaw ? '即拍即存：含 RAW' : '即拍即存：仅 JPG/实况')),
                                    );
                                  },
                                  child: IosGlassChip(
                                    label: _queue.autoSaveEnabled
                                        ? (_queue.autoSaveIncludeRaw ? '即拍即存+RAW' : '即拍即存开')
                                        : '即拍即存',
                                    selected: _queue.autoSaveEnabled,
                                    onTap: () => _queue.toggleAutoSave(!_queue.autoSaveEnabled),
                                  ),
                                ),
                                const SizedBox(width: 5),
                                IosGlassChip(
                                  label: _queue.attachGpsEnabled ? 'GPS开' : 'GPS',
                                  selected: _queue.attachGpsEnabled,
                                  onTap: _toggleGps,
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            IosGlassIconButton(
                              icon: Icons.history_rounded,
                              size: 32,
                              tooltip: '传输记录',
                              onTap: _openHistoryDrawer,
                            ),
                            if (_queue.ledger.todayCount() > 0)
                              Positioned(
                                right: -2,
                                top: -2,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                  decoration: BoxDecoration(color: t.ok, borderRadius: BorderRadius.circular(10)),
                                  child: Text(
                                    '${_queue.ledger.todayCount()}',
                                    style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.w700),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(width: 2),
                        TextButton(
                          style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8)),
                          onPressed: () => setState(() {
                            _selectionMode = !_selectionMode;
                            if (!_selectionMode) {
                              for (final a in _assets) {
                                a.selected = false;
                              }
                            }
                          }),
                          child: Text(_selectionMode ? '完成' : '选择', style: TextStyle(color: t.accent, fontWeight: FontWeight.w600)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    // Row 2: RollPort View Mode (全部/按月/日历) + Range chips + Grid Density + Sort
                    Row(
                      children: [
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (final vm in _GalleryViewMode.values) ...[
                                  IosGlassChip(
                                    label: vm.label,
                                    selected: _viewMode == vm && _focusedDayKey == null && _focusedMonthKey == null,
                                    onTap: () => setState(() {
                                      _viewMode = vm;
                                      _focusedDayKey = null;
                                      _focusedMonthKey = null;
                                      if (vm == _GalleryViewMode.calendar && _assets.isNotEmpty) {
                                        final latest = _assets.firstWhere((a) => a.captureDate != null, orElse: () => _assets.first).captureDate;
                                        if (latest != null) _calendarMonth = DateTime(latest.year, latest.month);
                                      }
                                    }),
                                  ),
                                  const SizedBox(width: 5),
                                ],
                                const SizedBox(width: 4),
                                for (final r in [ScanRange.today, ScanRange.last3Days, ScanRange.thisWeek, ScanRange.recent100]) ...[
                                  IosGlassChip(
                                    label: r.label,
                                    selected: _scanRange == r && _viewMode == _GalleryViewMode.all,
                                    onTap: () {
                                      final next = _scanRange == r ? ScanRange.all : r;
                                      setState(() {
                                        _viewMode = _GalleryViewMode.all;
                                        _focusedDayKey = null;
                                        _focusedMonthKey = null;
                                        _scanRange = next;
                                      });
                                      if (widget.state.isWifiConnected && !_scanning) {
                                        unawaited(_scanCamera());
                                      }
                                    },
                                  ),
                                  const SizedBox(width: 5),
                                ],
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 5),
                        IosGlassChip(
                          label: '$_gridColumns列',
                          selected: false,
                          onTap: () => setState(() => _gridColumns = _gridColumns == 3 ? 4 : (_gridColumns == 4 ? 2 : 3)),
                        ),
                        const SizedBox(width: 5),
                        IosGlassChip(
                          label: _sortNewestFirst ? '最新↓' : '最早↑',
                          selected: false,
                          onTap: () => setState(() => _sortNewestFirst = !_sortNewestFirst),
                        ),
                      ],
                    ),
                    if (_focusedDayKey != null || _focusedMonthKey != null) ...[
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Icon(Icons.calendar_today_rounded, size: 13, color: t.accent),
                          const SizedBox(width: 5),
                          Text(
                            _focusedDayKey != null ? '仅看 $_focusedDayKey' : '仅看 $_focusedMonthKey 月',
                            style: TextStyle(color: t.accent, fontSize: 12, fontWeight: FontWeight.w700),
                          ),
                          const Spacer(),
                          GestureDetector(
                            onTap: () => setState(() {
                              _focusedDayKey = null;
                              _focusedMonthKey = null;
                            }),
                            child: Text('返回全部', style: TextStyle(color: t.inkSecondary, fontSize: 11.5)),
                          ),
                        ],
                      ),
                    ],
                    if (skewDays > 1) ...[
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: t.warn.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                '相机日期与手机相差 $skewDays 天，「今天」已自动按相机最近拍摄日对齐',
                                style: TextStyle(color: t.warn, fontSize: 11),
                              ),
                            ),
                            GestureDetector(
                              onTap: () => setState(() => _skewBannerDismissed = true),
                              child: Icon(Icons.close, size: 14, color: t.warn),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    // Row 3: Media filter chips + explicit Save-Untransferred button
                    Row(
                      children: [
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (final f in _MediaFilter.values) ...[
                                  IosGlassChip(
                                    label: f.label,
                                    selected: _filter == f,
                                    onTap: () => setState(() => _filter = f),
                                  ),
                                  const SizedBox(width: 5),
                                ],
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        IosGlassButton(
                          label: _filter == _MediaFilter.starred ? '保存精选' : '保存未传',
                          icon: Icons.download_rounded,
                          compact: true,
                          onPressed: _enqueueAllUntransferred,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (_statusMsg != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(_statusMsg!, style: TextStyle(color: t.inkMuted, fontSize: 11)),
                ),
              ),
            // RollPort-inspired multi-view gallery (All Date-Grouped / By Month Covers / Shooting Calendar)
            Expanded(
              child: filtered.isEmpty && _viewMode == _GalleryViewMode.all
                  ? Center(
                      child: Text(
                        _assets.isEmpty ? '连上 Z30 后自动拉取最新作品，或点击「刷新」' : '当前筛选下无匹配作品',
                        style: TextStyle(color: t.inkMuted, fontSize: 13),
                      ),
                    )
                  : _viewMode == _GalleryViewMode.byMonth
                      ? _buildMonthCoverGrid(t, filtered)
                      : _viewMode == _GalleryViewMode.calendar
                          ? _buildCalendarView(t, _assets)
                          : CustomScrollView(
                              slivers: [
                                for (final grp in dateGroups) ...[
                                  SliverToBoxAdapter(
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(14, 12, 12, 6),
                                      child: Row(
                                        children: [
                                          Text(
                                            grp.label,
                                            style: TextStyle(color: t.ink, fontSize: 13.5, fontWeight: FontWeight.w700),
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            '${grp.assets.length} 组',
                                            style: TextStyle(color: t.inkMuted, fontSize: 11.5),
                                          ),
                                          if (_selectionMode) ...[
                                            const SizedBox(width: 6),
                                            Text('· 可滑动框选', style: TextStyle(color: t.accent.withValues(alpha: 0.8), fontSize: 10.5)),
                                          ],
                                          const Spacer(),
                                          GestureDetector(
                                            onTap: () {
                                              setState(() {
                                                final allSel = grp.assets.every((a) => a.selected);
                                                for (final a in grp.assets) {
                                                  a.selected = !allSel;
                                                }
                                                if (!allSel) _selectionMode = true;
                                              });
                                            },
                                            child: Text(
                                              grp.assets.every((a) => a.selected) ? '取消当天' : '全选当天',
                                              style: TextStyle(color: t.accent, fontSize: 12, fontWeight: FontWeight.w600),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  SliverToBoxAdapter(
                                    child: _buildSelectableDayGrid(t, grp.assets, filtered),
                                  ),
                                ],
                                const SliverToBoxAdapter(child: SizedBox(height: 150)),
                              ],
                            ),
            ),
          ],
        ),
        // Bottom floating smart bar
        if (selectedCount > 0)
          Positioned(
            left: 12,
            right: 12,
            bottom: 92,
            child: IosGlassSurface(
              radius: 22,
              strong: true,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      for (final p in ExportFormatPref.values) ...[
                        IosGlassChip(
                          label: p.label,
                          selected: _exportPref == p,
                          onTap: () => setState(() => _exportPref = p),
                        ),
                        const SizedBox(width: 6),
                      ],
                      const Spacer(),
                      IosGlassChip(
                        label: _queue.attachGpsEnabled ? '定位开' : '定位',
                        selected: _queue.attachGpsEnabled,
                        onTap: _toggleGps,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: IosGlassButton(
                      label: '保存到本地 ($selectedCount)',
                      icon: Icons.download_done_rounded,
                      primary: true,
                      onPressed: _exportSelected,
                    ),
                  ),
                ],
              ),
            ),
          )
        else if (_queue.isProcessing || _queue.failedTasks.isNotEmpty)
          Positioned(
            left: 16,
            right: 16,
            bottom: 94,
            child: GestureDetector(
              onTap: _openTransferQueueSheet,
              child: IosGlassSurface(
                radius: 20,
                strong: true,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (_queue.isProcessing)
                          SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: t.accent))
                        else
                          Icon(Icons.error_outline, size: 16, color: t.danger),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _queue.isProcessing
                                ? '正在传 ${_queue.currentFilename ?? ""} · ${(_queue.currentProgress * 100).round()}%${_queue.speedLabel.isNotEmpty ? ' · ${_queue.speedLabel}' : ''}'
                                : '${_queue.failedTasks.length} 项失败，点击查看队列',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: t.ink, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _queue.isProcessing ? '详情 ▸' : '重试 ▸',
                          style: TextStyle(color: t.accent, fontSize: 11.5, fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                    if (_queue.isProcessing) ...[
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: _queue.currentBytesTotal > 0 ? _queue.currentProgress : null,
                          minHeight: 4,
                          backgroundColor: Colors.white12,
                          color: t.accent,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildSelectableDayGrid(IosGlassTokens t, List<CameraAsset> dayAssets, List<CameraAsset> previewScope) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: LayoutBuilder(
        builder: (_, constraints) {
          const spacing = 6.0;
          final cols = _gridColumns;
          final tileSize = (constraints.maxWidth - spacing * (cols - 1)) / cols;
          int? hitIndex(Offset local) {
            if (local.dx < 0 || local.dy < 0 || tileSize <= 0) return null;
            final col = (local.dx / (tileSize + spacing)).floor();
            final row = (local.dy / (tileSize + spacing)).floor();
            if (col < 0 || col >= cols || row < 0) return null;
            final idx = row * cols + col;
            return (idx >= 0 && idx < dayAssets.length) ? idx : null;
          }

          return GestureDetector(
            onHorizontalDragStart: _selectionMode
                ? (d) {
                    _dragTouchedKeys.clear();
                    final idx = hitIndex(d.localPosition);
                    if (idx != null) {
                      final a = dayAssets[idx];
                      _dragSelectTarget = !a.selected;
                      _dragTouchedKeys.add(a.groupKey);
                      setState(() => a.selected = _dragSelectTarget);
                    }
                  }
                : null,
            onHorizontalDragUpdate: _selectionMode
                ? (d) {
                    final idx = hitIndex(d.localPosition);
                    if (idx != null) {
                      final a = dayAssets[idx];
                      if (_dragTouchedKeys.add(a.groupKey) && a.selected != _dragSelectTarget) {
                        setState(() => a.selected = _dragSelectTarget);
                      }
                    }
                  }
                : null,
            onHorizontalDragEnd: _selectionMode ? (_) => _dragTouchedKeys.clear() : null,
            child: GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: dayAssets.length,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cols,
                mainAxisSpacing: spacing,
                crossAxisSpacing: spacing,
              ),
              itemBuilder: (_, idx) {
                final asset = dayAssets[idx];
                return _buildAssetCard(
                  t,
                  asset,
                  onTap: _selectionMode
                      ? () => setState(() => asset.selected = !asset.selected)
                      : () => _openPreview(asset, previewScope),
                );
              },
            ),
          );
        },
      ),
    );
  }

  Widget _buildMonthCoverGrid(IosGlassTokens t, List<CameraAsset> list) {
    final map = <String, List<CameraAsset>>{};
    for (final a in list) {
      final dt = a.captureDate;
      final k = dt == null ? '未记录时间' : '${dt.year}-${dt.month.toString().padLeft(2, '0')}';
      map.putIfAbsent(k, () => []).add(a);
    }
    final keys = map.keys.toList();
    if (keys.isEmpty) {
      return Center(child: Text('暂无月份封面', style: TextStyle(color: t.inkMuted)));
    }
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 140),
      itemCount: keys.length,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 1.08,
      ),
      itemBuilder: (_, idx) {
        final k = keys[idx];
        final items = map[k]!;
        final cover = items.first;
        final thumb = _thumbs[cover.primaryPart.handle];
        if (thumb == null) unawaited(_loadThumb(cover));
        return GestureDetector(
          onTap: () => setState(() {
            _focusedMonthKey = k == '未记录时间' ? null : k;
            _focusedDayKey = null;
            _viewMode = _GalleryViewMode.all;
          }),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Container(
                  color: t.glassFillSunken,
                  child: thumb != null ? Image.memory(thumb, fit: BoxFit.cover) : Icon(Icons.photo_library_outlined, color: t.inkMuted, size: 32),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black.withValues(alpha: 0.78)],
                    ),
                  ),
                ),
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 10,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(k, style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w800)),
                      Text('${items.length} 组作品', style: const TextStyle(color: Colors.white70, fontSize: 11.5)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildCalendarView(IosGlassTokens t, List<CameraAsset> all) {
    final dayMap = <String, List<CameraAsset>>{};
    for (final a in all) {
      final dt = a.captureDate;
      if (dt == null) continue;
      final k = '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
      dayMap.putIfAbsent(k, () => []).add(a);
    }
    final y = _calendarMonth.year;
    final m = _calendarMonth.month;
    final firstDay = DateTime(y, m, 1);
    final daysInMonth = DateTime(y, m + 1, 0).day;
    final leadBlanks = firstDay.weekday - 1;

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 140),
      children: [
        IosGlassSurface(
          radius: 20,
          padding: const EdgeInsets.all(14),
          child: Column(
            children: [
              Row(
                children: [
                  IosGlassIconButton(
                    icon: Icons.chevron_left_rounded,
                    size: 32,
                    onTap: () => setState(() => _calendarMonth = DateTime(y, m - 1)),
                  ),
                  Expanded(
                    child: Center(
                      child: Text(
                        '$y 年 ${m.toString().padLeft(2, '0')} 月 拍摄日历',
                        style: TextStyle(color: t.ink, fontSize: 15, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  IosGlassIconButton(
                    icon: Icons.chevron_right_rounded,
                    size: 32,
                    onTap: () => setState(() => _calendarMonth = DateTime(y, m + 1)),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  for (final w in const ['一', '二', '三', '四', '五', '六', '日'])
                    Expanded(
                      child: Center(
                        child: Text(w, style: TextStyle(color: t.inkMuted, fontSize: 11, fontWeight: FontWeight.w600)),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: leadBlanks + daysInMonth,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 7,
                  mainAxisSpacing: 6,
                  crossAxisSpacing: 6,
                  childAspectRatio: 0.9,
                ),
                itemBuilder: (_, idx) {
                  if (idx < leadBlanks) return const SizedBox.shrink();
                  final day = idx - leadBlanks + 1;
                  final key = '$y-${m.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';
                  final hits = dayMap[key];
                  final hasPhotos = hits != null && hits.isNotEmpty;
                  return GestureDetector(
                    onTap: hasPhotos
                        ? () => setState(() {
                              _focusedDayKey = key;
                              _focusedMonthKey = null;
                              _viewMode = _GalleryViewMode.all;
                            })
                        : null,
                    child: Container(
                      decoration: BoxDecoration(
                        color: hasPhotos ? t.accent.withValues(alpha: 0.22) : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                        border: hasPhotos ? Border.all(color: t.accent.withValues(alpha: 0.7)) : null,
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            '$day',
                            style: TextStyle(
                              color: hasPhotos ? Colors.white : t.inkMuted.withValues(alpha: 0.6),
                              fontSize: 12.5,
                              fontWeight: hasPhotos ? FontWeight.w700 : FontWeight.w400,
                            ),
                          ),
                          if (hasPhotos)
                            Text(
                              '${hits.length}',
                              style: TextStyle(color: t.accent, fontSize: 9.5, fontWeight: FontWeight.w700),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAssetCard(
    IosGlassTokens t,
    CameraAsset asset, {
    int? burstCount,
    required VoidCallback onTap,
  }) {
    final handle = asset.primaryPart.handle;
    final thumb = _thumbs[handle];
    if (thumb == null) {
      unawaited(_loadThumb(asset));
    }
    final transferred = _queue.ledger.isTransferred(asset);

    return GestureDetector(
      onTap: onTap,
      onLongPress: () {
        if (!_selectionMode) {
          setState(() {
            _selectionMode = true;
            asset.selected = true;
          });
        }
      },
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Container(
              color: t.glassFillSunken,
              child: thumb != null
                  ? Image.memory(thumb, fit: BoxFit.cover)
                  : asset.isVideo
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.play_circle_outline_rounded, size: 28, color: t.accent),
                              const SizedBox(height: 3),
                              Text(
                                '${(asset.totalBytes / (1024 * 1024)).toStringAsFixed(0)} MB',
                                style: TextStyle(color: t.inkMuted, fontSize: 10, fontWeight: FontWeight.w600),
                              ),
                            ],
                          ),
                        )
                      : Center(
                          child: Text(
                            asset.badgeText,
                            style: TextStyle(color: t.inkMuted, fontSize: 10, fontWeight: FontWeight.w600),
                          ),
                        ),
            ),
            // Top-left format badge
            Positioned(
              left: 5,
              top: 5,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  burstCount != null ? '连拍 ×$burstCount' : asset.badgeText,
                  style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.w700),
                ),
              ),
            ),
            // Top-right selection circle (hidden when not in selection mode for a clean gallery)
            if (_selectionMode || asset.selected)
              Positioned(
                right: 5,
                top: 5,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() {
                    asset.selected = !asset.selected;
                    if (asset.selected) _selectionMode = true;
                  }),
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: asset.selected ? t.accent : Colors.black38,
                      border: Border.all(color: Colors.white, width: 1.5),
                    ),
                    child: asset.selected ? const Icon(Icons.check, size: 13, color: Colors.black) : null,
                  ),
                ),
              ),
            // Bottom-left starred heart indicator
            if (asset.starred)
              Positioned(
                left: 5,
                bottom: 5,
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                  child: const Icon(Icons.favorite_rounded, size: 11, color: Color(0xFFFF5C7C)),
                ),
              ),
            // Bottom-right transferred check
            if (transferred)
              Positioned(
                right: 5,
                bottom: 5,
                child: Container(
                  padding: const EdgeInsets.all(2),
                  decoration: const BoxDecoration(color: Color(0xCC059669), shape: BoxShape.circle),
                  child: const Icon(Icons.check, size: 11, color: Colors.white),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
