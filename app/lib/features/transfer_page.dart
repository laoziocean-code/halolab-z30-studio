import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/android_platform.dart';
import '../core/live_photo.dart';
import '../core/studio_state.dart';
import '../core/theme.dart';
import '../widgets/ios_liquid_glass.dart';
import '../widgets/liquid_glass.dart';

class _PhotoItem {
  _PhotoItem({
    required this.name,
    required this.path,
    required this.bytes,
    required this.handle,
    this.captureDate,
    this.liveFolder,
    this.liveNum,
  });
  final String name;
  final String? path;
  final int bytes;
  final int? handle;
  final DateTime? captureDate;
  final int? liveFolder;
  final int? liveNum;
  bool selected = true;
  Uint8List? thumb;
  bool thumbLoaded = false;

  String get ext => name.contains('.') ? name.split('.').last.toUpperCase() : '';
  bool get isRaw => ext == 'NEF';
  bool get isVideo => ext == 'MOV' || ext == 'MP4';
  bool get isLivePhoto =>
      LivePhotoParser.looksLikeLivePhotoName(name) || (liveFolder != null && liveNum != null);
  bool get isImage => !isVideo;
}

class TransferPage extends StatefulWidget {
  const TransferPage({super.key, required this.state});
  final StudioState state;

  @override
  State<TransferPage> createState() => _TransferPageState();
}

class _TransferPageState extends State<TransferPage> {
  final List<_PhotoItem> _items = [];
  String _filter = 'ALL';
  String _timeFilter = 'ALL'; // ALL / TODAY / WEEK
  bool _gridMode = true;
  bool _busy = false;
  double _progress = 0;
  String _status = '选择 SD 卡扫描或从 Wi-Fi 相机枚举。';
  int _activeThumbJobs = 0;
  final List<_PhotoItem> _wifiThumbQueue = [];
  bool _wifiThumbPumping = false;
  int _thumbEpoch = 0;

  @override
  void dispose() {
    _thumbEpoch++;
    _wifiThumbQueue.clear();
    super.dispose();
  }

  List<_PhotoItem> get _filtered {
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final weekStart = todayStart.subtract(const Duration(days: 6));
    final res = _items.where((it) {
      if (_filter == 'JPG' && it.ext != 'JPG' && it.ext != 'JPEG') return false;
      if (_filter == 'LIVE' && !it.isLivePhoto) return false;
      if (_filter == 'NEF' && !it.isRaw) return false;
      if (_filter == 'VIDEO' && !it.isVideo) return false;
      if (_timeFilter != 'ALL') {
        final d = it.captureDate;
        if (d == null) return false;
        if (_timeFilter == 'TODAY' && d.isBefore(todayStart)) return false;
        if (_timeFilter == 'WEEK' && d.isBefore(weekStart)) return false;
      }
      return true;
    }).toList();
    // Keep Live Photos surfaced first when viewing ALL so newly shot LVP_*.JPG never hides.
    if (_filter == 'ALL') {
      res.sort((a, b) {
        if (a.isLivePhoto != b.isLivePhoto) return a.isLivePhoto ? -1 : 1;
        return 0;
      });
    }
    return res;
  }

  Future<void> _openMediaPreview(_PhotoItem it) async {
    if (it.isVideo || it.isRaw) {
      widget.state.showToast('当前仅支持预览 JPG 与实况照片 (LVP_*.JPG)');
      return;
    }
    if (_busy) {
      widget.state.showToast('正在传输中，请稍候再打开预览');
      return;
    }
    _thumbEpoch++;
    _wifiThumbQueue.clear();
    widget.state.transferBusy = true;
    Uint8List? fullBytes;
    try {
      if (it.path != null) {
        try {
          fullBytes = await File(it.path!).readAsBytes();
        } catch (_) {}
      } else if (it.liveFolder != null && it.liveNum != null && widget.state.client != null && widget.state.client!.isConnected) {
        widget.state.showToast('正在直读实况 ${it.name}…', progress: 0.05);
        try {
          if (Platform.isAndroid && widget.state.client!.isUsb) {
            final dl = await AndroidPlatformBridge.usbDownloadLive(
              folderNum: it.liveFolder!,
              fileNum: it.liveNum!,
              totalSize: it.bytes,
              filename: it.name,
            );
            fullBytes = await File(dl.path).readAsBytes();
          } else {
            fullBytes = await widget.state.client!.readLiveFile(
              it.liveFolder!,
              it.liveNum!,
              it.bytes,
              onProgress: (got, total) {
                if (mounted && total > 0) {
                  widget.state.showToast('正在直读实况 ${it.name} (${(got * 100 ~/ total)}%)', progress: got / total);
                }
              },
            );
          }
          widget.state.clearToast();
        } catch (e) {
          widget.state.showToast('直读实况失败：$e', isError: true);
          return;
        }
      } else if (it.handle != null && widget.state.client != null && widget.state.client!.isConnected) {
        widget.state.showToast('正在加载 ${it.name}…', progress: 0.2);
        try {
          fullBytes = await widget.state.client!.getObject(it.handle!);
          widget.state.clearToast();
        } catch (e) {
          widget.state.showToast('加载失败：$e', isError: true);
          return;
        }
      }
    } finally {
      widget.state.transferBusy = false;
    }
    if (fullBytes == null || !mounted) return;

    final live = LivePhotoParser.extract(fullBytes);
    String? tempMp4Path;
    if (live != null && Platform.isAndroid) {
      try {
        tempMp4Path = await LivePhotoParser.writeTempMp4(
          it.name,
          live.mp4Bytes,
          cacheRoot: AndroidPlatformBridge.cachedAppFilesDir,
        );
      } catch (e) {
        widget.state.showToast('写入实况临时视频失败：$e', isError: true);
      }
    }
    if (!mounted) return;

    bool playingLive = live != null && tempMp4Path != null;
    await showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.85),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx2, setLocal) {
          final t = IosGlassTokens.of(ctx2);
          return Dialog(
            backgroundColor: Colors.transparent,
            insetPadding: const EdgeInsets.all(14),
            child: IosGlassSurface(
              radius: 26,
              strong: true,
              padding: const EdgeInsets.all(14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      if (live != null) ...[
                        const IosStatusPill(label: 'LIVE', color: Color(0xFFFFB020)),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Text(
                          it.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink),
                        ),
                      ),
                      IosGlassIconButton(
                        icon: Icons.close_rounded,
                        size: 32,
                        onTap: () => Navigator.of(ctx).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: AspectRatio(
                      aspectRatio: 3 / 2,
                      child: Container(
                        color: Colors.black,
                        child: playingLive && tempMp4Path != null && Platform.isAndroid
                            ? AndroidView(
                                viewType: 'com.halolab.z30/live_video_view',
                                creationParams: {'path': tempMp4Path},
                                creationParamsCodec: const StandardMessageCodec(),
                              )
                            : Image.memory(
                                live?.stillJpegBytes ?? fullBytes!,
                                fit: BoxFit.contain,
                              ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      if (live != null && tempMp4Path != null) ...[
                        Expanded(
                          child: IosGlassButton(
                            label: playingLive ? '看静帧' : '播放实况',
                            icon: playingLive ? Icons.image_outlined : Icons.play_circle_fill_rounded,
                            compact: true,
                            onPressed: () => setLocal(() => playingLive = !playingLive),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ] else if (live != null) ...[
                        Expanded(
                          child: Text(
                            '已识别实况 MP4（${(live.mp4Bytes.length / 1048576).toStringAsFixed(1)} MB），保存原文件后可在相册播放',
                            style: TextStyle(fontSize: 11.5, color: t.inkSecondary),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      IosGlassButton(
                        label: '无损存相册',
                        icon: Icons.download_rounded,
                        primary: true,
                        compact: true,
                        onPressed: () async {
                          final saved = await AndroidPlatformBridge.saveMediaToGallery(it.name, fullBytes!);
                          if (ctx2.mounted) {
                            widget.state.showToast(
                              saved != null ? '已保存完整实况原文件到 $saved' : '保存失败',
                              isError: saved == null,
                            );
                          }
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _ensureThumb(_PhotoItem it) async {
    if (it.thumbLoaded || it.isVideo) return;
    if (it.path == null) {
      if (it.handle == null || _busy) return;
      final client = widget.state.client;
      if (client == null || !client.isConnected) return;
      it.thumbLoaded = true;
      _wifiThumbQueue.add(it);
      _pumpWifiThumbs();
      return;
    }
    if (_activeThumbJobs >= 3) return;
    it.thumbLoaded = true;
    _activeThumbJobs++;
    final epoch = _thumbEpoch;
    try {
      final f = File(it.path!);
      if (!f.existsSync()) return;
      final bytes = await f.readAsBytes();
      Uint8List? preview;
      if (it.isRaw) {
        preview = widget.state.nativeCore?.extractNefJpeg(bytes);
      } else {
        preview = bytes;
      }
      if (mounted && epoch == _thumbEpoch && preview != null) {
        setState(() => it.thumb = preview);
      }
    } catch (_) {
      // Leave graceful icon fallback on unreadable media
    } finally {
      _activeThumbJobs--;
    }
  }

  Future<void> _pumpWifiThumbs() async {
    if (_wifiThumbPumping) return;
    _wifiThumbPumping = true;
    final epoch = _thumbEpoch;
    try {
      while (_wifiThumbQueue.isNotEmpty && mounted && !_busy && epoch == _thumbEpoch) {
        final client = widget.state.client;
        if (client == null || !client.isConnected) {
          _wifiThumbQueue.clear();
          break;
        }
        final it = _wifiThumbQueue.removeAt(0);
        if (it.handle == null || it.thumb != null) continue;
        try {
          final bytes = await client.getThumb(it.handle!);
          if (mounted && epoch == _thumbEpoch && bytes.isNotEmpty) {
            setState(() => it.thumb = bytes);
          }
        } catch (_) {
          // Camera may reject thumb for unsupported formats; keep icon fallback.
        }
      }
    } finally {
      _wifiThumbPumping = false;
    }
  }

  Future<void> _scanLocalCard() async {
    final card = widget.state.activeCard;
    if (card == null) {
      setState(() => _status = '请先在「设备连接」选择 SD 卡或备份目录。');
      return;
    }
    final dcim = Directory(card.dcimDir);
    if (!dcim.existsSync()) {
      setState(() => _status = '未找到 DCIM 目录：${card.dcimDir}');
      return;
    }
    _thumbEpoch++;
    _wifiThumbQueue.clear();
    setState(() {
      _busy = true;
      _items.clear();
      _status = '正在扫描 DCIM…';
    });
    try {
      final exts = {'.jpg', '.jpeg', '.nef', '.mov', '.mp4'};
      for (final entity in dcim.listSync(recursive: true)) {
        if (entity is! File) continue;
        final lower = entity.path.toLowerCase();
        if (!exts.any(lower.endsWith)) continue;
        final name = entity.path.split(Platform.pathSeparator).last;
        _items.add(_PhotoItem(name: name, path: entity.path, bytes: entity.lengthSync(), handle: null));
      }
      _items.sort((a, b) => a.name.compareTo(b.name));
      widget.state.log('SD 卡扫描完成：发现 ${_items.length} 个媒体文件');
      setState(() => _status = '已发现 ${_items.length} 个媒体文件。');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _openLocalLivePhoto() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        dialogTitle: '选择实况照片 (LVP_*.JPG)',
        type: FileType.custom,
        allowedExtensions: ['jpg', 'jpeg', 'JPG', 'JPEG'],
      );
      final p = picked?.files.single.path;
      if (p == null || !mounted) return;
      final f = File(p);
      final it = _PhotoItem(
        name: p.split(Platform.pathSeparator).last,
        path: p,
        bytes: f.lengthSync(),
        handle: null,
      );
      await _openMediaPreview(it);
    } catch (e) {
      if (mounted) widget.state.showToast('打开本地实况失败：$e', isError: true);
    }
  }

  Future<void> _scanWifiCamera({bool forceAll = false}) async {
    final client = widget.state.client;
    if (client == null || !client.isConnected) {
      setState(() => _status = '请先在「监看」页建立相机连接。');
      widget.state.showToast('请先在「监看」页连接 Z30 相机', isError: true);
      return;
    }
    _thumbEpoch++;
    _wifiThumbQueue.clear();
    setState(() {
      _busy = true;
      _progress = 0;
      _items.clear();
      _status = '正在读取相机存储介质…';
    });
    try {
      final storages = await client.getStorageIds();
      if (storages.isEmpty) {
        setState(() => _status = '未检测到相机 SD 卡存储介质。');
        return;
      }
      final allHandles = <int>[];
      for (final sid in storages) {
        final handles = await client.listAllObjectHandles(sid);
        allHandles.addAll(handles);
      }
      if (allHandles.isEmpty) {
        setState(() => _status = '相机 SD 卡中暂未发现可导入媒体文件。');
        widget.state.log('相机枚举完成：0 个对象');
        return;
      }
      // Sort handles descending numerically so newest files are always inspected first
      // regardless of firmware ordering.
      final ordered = [...allHandles]..sort((a, b) => b.compareTo(a));
      final cap = forceAll ? 0 : widget.state.transferScanLimit;
      final totalToInspect = cap <= 0 ? ordered.length : ordered.length.clamp(0, cap);
      var liveCount = 0;
      final dscByNum = <int, _PhotoItem>{};
      final dscNumRe = RegExp(r'^DSC_(\d{4})\.(JPG|JPEG)$', caseSensitive: false);
      for (var i = 0; i < totalToInspect; i++) {
        if (!mounted) return;
        final h = ordered[i];
        try {
          final info = await client.getObjectInfo(h);
          if (!info.isAssociation && (info.isJpeg || info.isRaw || info.isVideo)) {
            final item = _PhotoItem(
              name: info.filename,
              path: null,
              bytes: info.compressedSize,
              handle: h,
              captureDate: info.captureDate,
            );
            if (item.isLivePhoto) liveCount++;
            final dm = dscNumRe.firstMatch(info.filename);
            if (dm != null) {
              final n = int.tryParse(dm.group(1)!);
              if (n != null) dscByNum[n] = item;
            }
            _items.add(item);
          }
        } catch (_) {
          // Skip unreadable handle and continue scanning remaining photos.
        }
        if (i % 8 == 0 || i == totalToInspect - 1) {
          setState(() {
            _progress = (i + 1) / totalToInspect;
            _status = '总句柄 ${ordered.length} · 已扫 ${i + 1}/$totalToInspect · 发现 ${_items.length} 项（实况 $liveCount 张）';
          });
        }
      }

      // Probe hidden LVP_nnnn.JPG files via HaloLab WL.PATCH 0x9F86 (stock Z30 PTP hides them).
      if (widget.state.supportsLiveRead && dscByNum.isNotEmpty) {
        final nums = dscByNum.keys.toList()..sort();
        // Discover active <NNN>NZ_30 folder numbers from DCIM root (fallback 100..105).
        final folders = <int>[];
        final folderRe = RegExp(r'^(\d{3})NZ_30$', caseSensitive: false);
        try {
          for (final sid in storages) {
            final root = await client.getObjectHandles(sid, association: 0xFFFFFFFF);
            for (final rh in root) {
              final ri = await client.getObjectInfo(rh);
              if (ri.isAssociation && ri.filename.toUpperCase() == 'DCIM') {
                final subs = await client.getObjectHandles(sid, association: rh);
                for (final sh in subs) {
                  final si = await client.getObjectInfo(sh);
                  final fm = folderRe.firstMatch(si.filename);
                  if (fm != null) {
                    final fn = int.tryParse(fm.group(1)!);
                    if (fn != null) folders.add(fn);
                  }
                }
              }
            }
          }
        } catch (_) {}
        if (folders.isEmpty) folders.addAll(const [103, 102, 101, 100]);
        final seenLive = <String>{};
        var start = nums.first;
        final maxNum = nums.last;
        while (start <= maxNum && mounted) {
          final batchLen = (maxNum - start + 1).clamp(1, 256);
          for (final fnum in folders) {
            try {
              final sizes = await client.statLiveBatch(fnum, start, batchLen);
              for (var k = 0; k < sizes.length; k++) {
                final sz = sizes[k];
                if (sz <= 0) continue;
                final fileNum = start + k;
                final key = '$fnum:$fileNum';
                if (!seenLive.add(key)) continue;
                final padded = fileNum.toString().padLeft(4, '0');
                final paired = dscByNum[fileNum];
                _items.add(_PhotoItem(
                  name: 'LVP_$padded.JPG',
                  path: null,
                  bytes: sz,
                  handle: paired?.handle,
                  captureDate: paired?.captureDate,
                  liveFolder: fnum,
                  liveNum: fileNum,
                ));
                liveCount++;
              }
            } catch (_) {}
          }
          start += batchLen;
        }
      }

      String msg = '共 ${ordered.length} 个句柄，已扫 $totalToInspect 项，发现 ${_items.length} 个文件（实况 $liveCount 张）。';
      if (liveCount == 0 && !widget.state.supportsLiveRead) {
        msg += ' 当前固件尚未含 0x9F86 实况直读扩展，请刷入 m6-v20 WL.PATCH 后重启相机。';
      } else if (liveCount == 0 && ordered.length > totalToInspect) {
        msg += ' 未在当前范围发现 LVP_*，可切换「全部」重新扫描。';
      }
      widget.state.log('相机枚举完成：$msg');
      setState(() => _status = msg);
    } catch (e) {
      setState(() => _status = '枚举失败：$e');
      widget.state.log('相机枚举失败：$e');
      widget.state.showToast('扫描相机照片失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickDest() async {
    final path = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择本地导入目标目录',
      initialDirectory: widget.state.lastTransferDestDir,
    );
    if (path != null) {
      widget.state.setTransferDestDir(path);
    }
  }

  Future<bool> _verifySameFile(File src, File dst) async {
    if (!dst.existsSync()) return false;
    final sl = await src.length();
    final dl = await dst.length();
    if (sl != dl) return false;
    final core = widget.state.nativeCore;
    if (core == null) return true;
    final sb = await src.readAsBytes();
    final db = await dst.readAsBytes();
    return core.crc32(sb) == core.crc32(db);
  }

  Future<void> _startImport() async {
    final isAndroid = Platform.isAndroid;
    final target = widget.state.lastTransferDestDir;
    if (!isAndroid && target == null) {
      setState(() => _status = '请先选择保存目录。');
      return;
    }
    final chosen = _filtered.where((e) => e.selected).toList();
    if (chosen.isEmpty) {
      setState(() => _status = '请至少勾选 1 个文件。');
      return;
    }

    final keepOriginals = isAndroid ? true : widget.state.keepSdOriginals;
    final hasLocal = chosen.any((e) => e.path != null);
    if (!keepOriginals && hasLocal) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('确认导入后删除 SD 卡原素材'),
          content: Text(
            '你已取消勾选「保留 SD 卡原素材」。\n\n'
            '程序将对 ${chosen.length} 个选中文件先执行拷贝，并逐个校验字节数与 CRC-32 完全一致后，'
            '再删除 SD 卡上的本地原件（Wi-Fi 传输文件不会删除）。确定继续？',
            style: const TextStyle(fontSize: 13, height: 1.5, color: HaloColors.inkSecondary),
          ),
          actions: [
            GlassButton(label: '取消', compact: true, onPressed: () => Navigator.pop(ctx, false)),
            GlassButton(label: '校验并移动', danger: true, compact: true, onPressed: () => Navigator.pop(ctx, true)),
          ],
        ),
      );
      if (confirm != true) return;
    }

    _thumbEpoch++;
    _wifiThumbQueue.clear();
    widget.state.transferBusy = true;
    if (!isAndroid && target != null) {
      await Directory(target).create(recursive: true);
    }
    setState(() {
      _busy = true;
      _progress = 0;
    });
    var copied = 0;
    var skipped = 0;
    var deleted = 0;
    final removedPaths = <String>{};
    try {
      for (var i = 0; i < chosen.length; i++) {
        final it = chosen[i];
        if (isAndroid) {
          if (it.liveFolder != null && it.liveNum != null && widget.state.client != null) {
            if (widget.state.client!.isUsb) {
              setState(() {
                _progress = i / chosen.length;
                _status = 'USB 原生高速保存实况 ${i + 1}/${chosen.length}（${it.name}）…';
              });
              final dl = await AndroidPlatformBridge.usbDownloadLive(
                folderNum: it.liveFolder!,
                fileNum: it.liveNum!,
                totalSize: it.bytes,
                filename: it.name,
                saveToGallery: true,
              );
              if (dl.saved != null) copied++;
            } else {
              final data = await widget.state.client!.readLiveFile(
                it.liveFolder!,
                it.liveNum!,
                it.bytes,
                onProgress: (got, total) {
                  if (!mounted || total <= 0) return;
                  final frac = got / total;
                  setState(() {
                    _progress = (i + frac) / chosen.length;
                    _status = '正在读取实况 ${i + 1}/${chosen.length}（${it.name} ${(frac * 100).toInt()}%）';
                  });
                },
              );
              final saved = await AndroidPlatformBridge.saveMediaToGallery(it.name, data);
              if (saved != null) copied++;
            }
          } else if (it.handle != null && widget.state.client != null) {
            final data = await widget.state.client!.getObject(it.handle!);
            final saved = await AndroidPlatformBridge.saveMediaToGallery(it.name, data);
            if (saved != null) copied++;
          }
        } else {
          final outPath = '$target${Platform.pathSeparator}${it.name}';
          final dstFile = File(outPath);

          if (dstFile.existsSync()) {
            skipped++;
            // Never delete source on name collision unless contents are strictly verified equal
            if (!keepOriginals && it.path != null) {
              final srcFile = File(it.path!);
              if (await _verifySameFile(srcFile, dstFile)) {
                await srcFile.delete();
                deleted++;
                removedPaths.add(it.path!);
              }
            }
          } else if (it.path != null) {
            final srcFile = File(it.path!);
            await srcFile.copy(outPath);
            copied++;
            if (!keepOriginals) {
              if (await _verifySameFile(srcFile, dstFile)) {
                await srcFile.delete();
                deleted++;
                removedPaths.add(it.path!);
              } else {
                widget.state.log('校验未通过，已保留原文件：${it.name}');
              }
            }
          } else if (it.handle != null && widget.state.client != null) {
            final data = await widget.state.client!.getObject(it.handle!);
            await dstFile.writeAsBytes(data);
            copied++;
          }
        }
        setState(() {
          _progress = (i + 1) / chosen.length;
          _status = isAndroid
              ? '正在保存到手机相册：${i + 1}/${chosen.length}（已存 $copied）'
              : '处理中：${i + 1}/${chosen.length}（新增 $copied · 跳过同名 $skipped'
                  '${deleted > 0 ? ' · 已删原件 $deleted' : ''}）';
        });
      }
      if (removedPaths.isNotEmpty) {
        _items.removeWhere((e) => e.path != null && removedPaths.contains(e.path));
      }
      final destLabel = isAndroid ? '系统相册 Pictures/HaloLabZ30' : target!;
      widget.state.log('传图完成：新增 $copied，跳过同名 $skipped，删除原件 $deleted → $destLabel');
    } catch (e) {
      setState(() => _status = '导入中断：$e');
      widget.state.log('导入中断：$e');
    } finally {
      widget.state.transferBusy = false;
      setState(() => _busy = false);
    }
  }

  Widget _buildThumbWidget(_PhotoItem it, {double? width, double? height}) {
    if (it.isVideo) {
      return Container(
        width: width,
        height: height,
        color: HaloColors.wellDark,
        child: const Center(child: Icon(Icons.videocam_outlined, color: HaloColors.warn, size: 22)),
      );
    }
    if (it.thumb == null) {
      _ensureThumb(it);
      return Container(
        width: width,
        height: height,
        color: HaloColors.wellDark,
        child: Center(
          child: Icon(
            it.isRaw ? Icons.raw_on_rounded : Icons.image_outlined,
            color: HaloColors.inkMuted,
            size: 22,
          ),
        ),
      );
    }
    return Image(
      image: ResizeImage(MemoryImage(it.thumb!), width: 280),
      width: width,
      height: height,
      fit: BoxFit.cover,
      gaplessPlayback: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = _filtered;
    final selectedCount = list.where((e) => e.selected).length;
    if (isMobileIosLayout(context)) {
      return _buildMobileView(context, list, selectedCount);
    }
    final destDir = widget.state.lastTransferDestDir;
    final keepOriginals = widget.state.keepSdOriginals;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 20, 12, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          StaggerReveal(
            index: 0,
            child: HaloPageHeader(
              eyebrow: 'TRANSFER · INCREMENTAL ARCHIVE',
              title: '传图归档',
              subtitle: _status,
              trailing: GlassBadge(label: '已选 $selectedCount / ${list.length}', dot: selectedCount > 0),
            ),
          ),
          const SizedBox(height: 16),
          StaggerReveal(
            index: 1,
            child: LiquidGlassPanel(
              radius: 12,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (!Platform.isAndroid)
                        GlassButton(
                          label: '扫描 SD 卡',
                          icon: Icons.sd_card_rounded,
                          primary: true,
                          onPressed: _busy ? null : _scanLocalCard,
                        ),
                      GlassButton(
                        label: Platform.isAndroid ? '扫描相机照片' : '扫描 Wi-Fi',
                        icon: Icons.wifi_rounded,
                        primary: Platform.isAndroid,
                        onPressed: _busy ? null : _scanWifiCamera,
                      ),
                      if (!Platform.isAndroid)
                        GlassButton(
                          label: destDir == null ? '选择保存目录' : destDir.split(Platform.pathSeparator).last,
                          icon: Icons.drive_file_move_outlined,
                          onPressed: _busy ? null : _pickDest,
                        ),
                      for (final pair in const [('ALL', '全部'), ('LIVE', '实况'), ('JPG', 'JPG'), ('NEF', 'NEF'), ('VIDEO', '视频')])
                        GlassCapsule(
                          label: pair.$2,
                          selected: _filter == pair.$1,
                          onTap: () => setState(() => _filter = pair.$1),
                        ),
                      for (final tp in const [('ALL', '全部时间'), ('TODAY', '今天'), ('WEEK', '本周')])
                        GlassCapsule(
                          label: tp.$2,
                          selected: _timeFilter == tp.$1,
                          onTap: () => setState(() => _timeFilter = tp.$1),
                        ),
                      GlassButton(
                        label: Platform.isAndroid ? '存到相册 ($selectedCount)' : '导入选中 ($selectedCount)',
                        icon: Icons.download_rounded,
                        onPressed: _busy || selectedCount == 0 ? null : _startImport,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Divider(height: 1, color: HaloColors.hairline),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      if (!Platform.isAndroid) ...[
                        SizedBox(
                          width: 18,
                          height: 18,
                          child: Checkbox(
                            value: keepOriginals,
                            activeColor: HaloColors.teal,
                            checkColor: const Color(0xFF061615),
                            side: const BorderSide(color: HaloColors.hairlineStrong, width: 1.2),
                            onChanged: (v) => widget.state.setKeepSdOriginals(v ?? true),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: GestureDetector(
                            onTap: () => widget.state.setKeepSdOriginals(!keepOriginals),
                            child: Text(
                              '保留 SD 卡原素材（取消勾选后，将校验字节数与 CRC-32 一致再删除原件）',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: keepOriginals ? HaloColors.inkSecondary : HaloColors.warn,
                              ),
                            ),
                          ),
                        ),
                      ] else
                        const Expanded(
                          child: Text(
                            '保存到：系统相册 Pictures/HaloLabZ30',
                            style: TextStyle(fontSize: 11.5, color: HaloColors.tealBright),
                          ),
                        ),
                      const SizedBox(width: 8),
                      GlassCapsule(
                        label: '缩略图',
                        icon: Icons.grid_view_rounded,
                        selected: _gridMode,
                        onTap: () => setState(() => _gridMode = true),
                      ),
                      const SizedBox(width: 6),
                      GlassCapsule(
                        label: '列表',
                        icon: Icons.view_list_rounded,
                        selected: !_gridMode,
                        onTap: () => setState(() => _gridMode = false),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (_busy) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(value: _progress > 0 ? _progress : null, minHeight: 4),
            ),
          ],
          const SizedBox(height: 12),
          Expanded(
            child: StaggerReveal(
              index: 2,
              child: LiquidGlassPanel(
                radius: 12,
                padding: const EdgeInsets.all(10),
                interactive: false,
                child: list.isEmpty
                    ? const Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.photo_library_outlined, size: 38, color: HaloColors.inkMuted),
                            SizedBox(height: 10),
                            Text('暂无待导入媒体，点击上方「扫描 SD 卡」开始预览', style: TextStyle(color: HaloColors.inkSecondary)),
                          ],
                        ),
                      )
                    : _gridMode
                        ? GridView.builder(
                            itemCount: list.length,
                            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 176,
                              mainAxisSpacing: 10,
                              crossAxisSpacing: 10,
                              childAspectRatio: 0.94,
                            ),
                            itemBuilder: (_, i) {
                              final it = list[i];
                              final mb = (it.bytes / (1024 * 1024)).toStringAsFixed(1);
                              final badgeColor = it.isRaw
                                  ? HaloColors.tealBright
                                  : it.isVideo
                                      ? HaloColors.warn
                                      : HaloColors.ok;
                              return SpringPress(
                                pressedScale: 0.97,
                                onTap: () => setState(() => it.selected = !it.selected),
                                child: Container(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(9),
                                    color: HaloColors.surfaceSunken,
                                    border: Border.all(
                                      color: it.selected ? HaloColors.teal.withValues(alpha: 0.65) : HaloColors.hairline,
                                      width: it.selected ? 1.3 : 1,
                                    ),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      Expanded(
                                        child: Stack(
                                          fit: StackFit.expand,
                                          children: [
                                            _buildThumbWidget(it),
                                            Positioned(
                                              top: 6,
                                              left: 6,
                                              child: Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: const Color(0xCC0D0E10),
                                                  borderRadius: BorderRadius.circular(4),
                                                ),
                                                child: Text(it.ext, style: TextStyle(fontSize: 9.5, fontFamily: 'JetBrainsMono', color: badgeColor, fontWeight: FontWeight.w600)),
                                              ),
                                            ),
                                            Positioned(
                                              top: 6,
                                              right: 6,
                                              child: Icon(
                                                it.selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                                                color: it.selected ? HaloColors.tealBright : Colors.white70,
                                                size: 18,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                it.name,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(fontSize: 11, color: HaloColors.ink),
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                            Text('${mb}M', style: const TextStyle(fontSize: 10, fontFamily: 'JetBrainsMono', color: HaloColors.inkMuted)),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          )
                        : ListView.separated(
                            itemCount: list.length,
                            separatorBuilder: (_, __) => const Divider(height: 1, indent: 12, endIndent: 12, color: HaloColors.hairline),
                            itemBuilder: (_, i) {
                              final it = list[i];
                              final mb = (it.bytes / (1024 * 1024)).toStringAsFixed(2);
                              final badgeColor = it.isRaw
                                  ? HaloColors.tealBright
                                  : it.isVideo
                                      ? HaloColors.warn
                                      : HaloColors.ok;
                              return InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: () => setState(() => it.selected = !it.selected),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                                  child: Row(
                                    children: [
                                      Icon(
                                        it.selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                                        color: it.selected ? HaloColors.tealBright : HaloColors.inkMuted,
                                        size: 17,
                                      ),
                                      const SizedBox(width: 10),
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(5),
                                        child: _buildThumbWidget(it, width: 42, height: 30),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(child: Text(it.name, style: const TextStyle(fontSize: 13))),
                                      GlassBadge(label: it.ext, color: badgeColor),
                                      const SizedBox(width: 12),
                                      SizedBox(
                                        width: 82,
                                        child: Text(
                                          '$mb MiB',
                                          textAlign: TextAlign.right,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            fontFamily: 'JetBrainsMono',
                                            color: HaloColors.inkSecondary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileView(BuildContext context, List<_PhotoItem> list, int selectedCount) {
    final t = IosGlassTokens.of(context);
    final pad = MediaQuery.paddingOf(context);
    final allSelected = list.isNotEmpty && selectedCount == list.length;

    return Stack(
      children: [
        CustomScrollView(
          physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(16, pad.top + 64, 16, 12),
              sliver: SliverToBoxAdapter(
                child: IosGlassSurface(
                  radius: 22,
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: IosGlassButton(
                              label: _busy ? '正在扫描…' : '扫描相机照片',
                              icon: Icons.wifi_find_rounded,
                              primary: true,
                              loading: _busy && _items.isEmpty,
                              expanded: true,
                              onPressed: _busy ? null : () => _scanWifiCamera(),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IosGlassButton(
                            label: '本地实况',
                            icon: Icons.motion_photos_on_rounded,
                            compact: true,
                            onPressed: _openLocalLivePhoto,
                          ),
                          if (list.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            IosGlassButton(
                              label: allSelected ? '全不选' : '全选',
                              compact: true,
                              onPressed: () {
                                setState(() {
                                  for (final it in list) {
                                    it.selected = !allSelected;
                                  }
                                });
                              },
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 10),
                      // Scan count cap selector (50 / 100 / 200 / all)
                      Row(
                        children: [
                          Text('扫描数量', style: TextStyle(fontSize: 11.5, color: t.inkSecondary, fontWeight: FontWeight.w600)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  for (final opt in const [
                                    (50, '前 50'),
                                    (100, '前 100'),
                                    (200, '前 200'),
                                    (0, '全部'),
                                  ])
                                    Padding(
                                      padding: const EdgeInsets.only(right: 6),
                                      child: IosGlassChip(
                                        label: opt.$2,
                                        selected: widget.state.transferScanLimit == opt.$1,
                                        onTap: () => widget.state.setTransferScanLimit(opt.$1),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Text('拍摄时间', style: TextStyle(fontSize: 11.5, color: t.inkSecondary, fontWeight: FontWeight.w600)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  for (final tp in const [
                                    ('ALL', '全部时间'),
                                    ('TODAY', '今天'),
                                    ('WEEK', '本周'),
                                  ])
                                    Padding(
                                      padding: const EdgeInsets.only(right: 6),
                                      child: IosGlassChip(
                                        label: tp.$2,
                                        selected: _timeFilter == tp.$1,
                                        onTap: () => setState(() => _timeFilter = tp.$1),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (final pair in const [
                              ('ALL', '全部'),
                              ('LIVE', '实况'),
                              ('JPG', 'JPG'),
                              ('NEF', 'NEF RAW'),
                              ('VIDEO', '视频'),
                            ])
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: IosGlassChip(
                                  label: pair.$2,
                                  selected: _filter == pair.$1,
                                  onTap: () => setState(() => _filter = pair.$1),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _status,
                        style: TextStyle(fontSize: 12, color: t.inkSecondary),
                      ),
                      if (_busy) ...[
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            value: _progress > 0 ? _progress : null,
                            minHeight: 4,
                            color: t.accent,
                            backgroundColor: t.borderBottom,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            if (list.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Padding(
                  padding: EdgeInsets.only(bottom: pad.bottom + 120),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.photo_library_outlined, size: 46, color: t.inkMuted),
                        const SizedBox(height: 12),
                        Text(
                          '暂无照片，点上方「扫描相机照片」拉取 Z30 相册',
                          style: TextStyle(fontSize: 13, color: t.inkSecondary),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, pad.bottom + 170),
                sliver: SliverGrid(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 0.92,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (_, i) {
                      final it = list[i];
                      final badgeColor = it.isRaw
                          ? t.accent
                          : it.isVideo
                              ? t.warn
                              : t.ok;
                      return IosSpringTap(
                        pressedScale: 0.94,
                        onTap: () => _openMediaPreview(it),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            color: t.glassFillSunken,
                            border: Border.all(
                              color: it.selected ? t.accent : t.borderBottom,
                              width: it.selected ? 1.8 : 1.0,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              _buildThumbWidget(it),
                              Positioned(
                                left: 5,
                                top: 5,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: it.isLivePhoto
                                        ? const Color(0xEEFFB020)
                                        : Colors.black.withValues(alpha: 0.62),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    it.isLivePhoto ? 'LIVE' : it.ext,
                                    style: TextStyle(
                                      fontSize: 9.5,
                                      fontFamily: 'JetBrainsMono',
                                      fontWeight: FontWeight.w700,
                                      color: it.isLivePhoto ? Colors.black : badgeColor,
                                    ),
                                  ),
                                ),
                              ),
                              Positioned(
                                right: 0,
                                top: 0,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => setState(() => it.selected = !it.selected),
                                  child: Padding(
                                    padding: const EdgeInsets.all(6),
                                    child: Icon(
                                      it.selected
                                          ? Icons.check_circle_rounded
                                          : Icons.radio_button_unchecked_rounded,
                                      size: 22,
                                      color: it.selected ? t.accentBright : Colors.white70,
                                    ),
                                  ),
                                ),
                              ),
                              if (it.isLivePhoto)
                                Positioned(
                                  right: 5,
                                  bottom: 24,
                                  child: Container(
                                    padding: const EdgeInsets.all(4),
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: Colors.black.withValues(alpha: 0.65),
                                    ),
                                    child: const Icon(Icons.play_arrow_rounded, size: 15, color: Colors.white),
                                  ),
                                ),
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        Colors.transparent,
                                        Colors.black.withValues(alpha: 0.72),
                                      ],
                                    ),
                                  ),
                                  child: Text(
                                    it.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 10, color: Colors.white),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                    childCount: list.length,
                  ),
                ),
              ),
          ],
        ),
        if (list.isNotEmpty)
          Positioned(
            left: 16,
            right: 16,
            bottom: pad.bottom + 84,
            child: IosGlassSurface(
              radius: 22,
              strong: true,
              highlight: selectedCount > 0,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '已选 $selectedCount / ${list.length}',
                          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink),
                        ),
                        Text(
                          '直存系统相册 Pictures/HaloLabZ30',
                          style: TextStyle(fontSize: 11, color: t.inkSecondary),
                        ),
                      ],
                    ),
                  ),
                  IosGlassButton(
                    label: '存到相册',
                    icon: Icons.download_rounded,
                    primary: true,
                    loading: _busy,
                    onPressed: _busy || selectedCount == 0 ? null : _startImport,
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
