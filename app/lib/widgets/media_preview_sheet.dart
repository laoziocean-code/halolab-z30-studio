import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../core/android_platform.dart';
import '../core/jpeg_exif_reader.dart';
import '../core/native_core.dart';
import '../core/transfer_models.dart';
import 'ios_liquid_glass.dart';

/// Fullscreen preview modal with:
/// - Default JPG / embedded preview display
/// - True decoded 14-bit NEF RAW display & long-press / split-screen comparison + RGB/Luma histogram
/// - Video first-frame extraction & native fullscreen playback + Log grading shortcut
/// - Bottom quick actions (`保存到本地`, `存 RAW`, `播放视频`, `胶片显影`, `送 Spektra` / `Log 调色`)
class MediaPreviewSheet extends StatefulWidget {
  const MediaPreviewSheet({
    super.key,
    required this.asset,
    required this.loadJpgBytes,
    this.pageIndex,
    this.pageTotal,
    this.loadRawBytes,
    this.loadVideoPath,
    this.loadLiveMp4Path,
    this.onToggleStar,
    this.onSaveJpg,
    this.onSaveRaw,
    this.onSaveVideo,
    this.onOpenDarkroom,
    this.onOpenSpektra,
    this.onOpenVideoLut,
  });

  final CameraAsset asset;
  final Future<Uint8List?> Function() loadJpgBytes;
  final int? pageIndex;
  final int? pageTotal;
  final Future<Uint8List?> Function()? loadRawBytes;
  final Future<String?> Function()? loadVideoPath;
  final Future<String?> Function()? loadLiveMp4Path;
  final ValueChanged<bool>? onToggleStar;
  final VoidCallback? onSaveJpg;
  final VoidCallback? onSaveRaw;
  final VoidCallback? onSaveVideo;
  final void Function(Uint8List? jpgBytes, Uint8List? rawBytes)? onOpenDarkroom;
  final VoidCallback? onOpenSpektra;
  final VoidCallback? onOpenVideoLut;

  @override
  State<MediaPreviewSheet> createState() => _MediaPreviewSheetState();
}

class _MediaPreviewSheetState extends State<MediaPreviewSheet> {
  Uint8List? _jpgBytes;
  Uint8List? _rawBytes;
  ui.Image? _rawImage;
  HistogramData? _hist;
  bool _loadingJpg = true;
  bool _loadingRaw = false;
  bool _rawPrewarming = false;
  String _rawStageText = '正在解码 14-bit NEF...';
  Timer? _rawPrewarmTimer;
  Future<void>? _rawDecodeFuture;
  bool _holdingRaw = false;
  bool _splitMode = false;
  double _splitPos = 0.5;
  String? _rawError;
  String? _videoPath;
  bool _loadingVideo = false;
  String? _videoError;
  String? _liveMp4Path;
  bool _loadingLiveMp4 = false;
  late bool _starred;
  PhotoExifSummary? _exif;

  @override
  void initState() {
    super.initState();
    _starred = widget.asset.starred;
    if (widget.asset.isVideo) {
      _initVideoPreview();
    } else {
      _initJpg();
    }
  }

  @override
  void dispose() {
    _rawPrewarmTimer?.cancel();
    _rawImage?.dispose();
    super.dispose();
  }

  Future<void> _initVideoPreview() async {
    setState(() {
      _loadingJpg = false;
      _loadingVideo = true;
      _videoError = null;
    });
    if (widget.loadVideoPath == null) {
      if (mounted) {
        setState(() {
          _loadingVideo = false;
          _videoError = '未连接相机，无法拉取视频预览';
        });
      }
      return;
    }
    try {
      final path = await widget.loadVideoPath!();
      if (!mounted) return;
      if (path == null || path.isEmpty) {
        setState(() {
          _loadingVideo = false;
          _videoError = '拉取视频缓存失败，请确认相机在线';
        });
        return;
      }
      _videoPath = path;
      final thumb = await AndroidPlatformBridge.extractVideoThumbnail(path);
      if (!mounted) return;
      setState(() {
        _jpgBytes = thumb;
        _loadingVideo = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadingVideo = false;
          _videoError = '视频加载失败：$e';
        });
      }
    }
  }

  Future<void> _playVideo() async {
    var path = _videoPath;
    if (path == null && widget.loadVideoPath != null) {
      await _initVideoPreview();
      path = _videoPath;
    }
    if (path == null || path.isEmpty) return;
    await AndroidPlatformBridge.openVideoPlayer(path);
  }

  Future<void> _playLivePhoto() async {
    if (_loadingLiveMp4) return;
    var path = _liveMp4Path;
    if (path == null && widget.loadLiveMp4Path != null) {
      setState(() {
        _loadingLiveMp4 = true;
        _videoError = null;
      });
      try {
        path = await widget.loadLiveMp4Path!();
        _liveMp4Path = path;
      } catch (e) {
        if (mounted) {
          setState(() => _videoError = '提取实况动态失败：$e');
        }
      } finally {
        if (mounted) setState(() => _loadingLiveMp4 = false);
      }
    }
    if (path == null || path.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未在此实况文件中检测到内嵌动态视频')),
        );
      }
      return;
    }
    await AndroidPlatformBridge.openVideoPlayer(path);
  }

  Future<void> _initJpg() async {
    final bytes = await widget.loadJpgBytes();
    if (!mounted) return;
    final parsedExif = bytes != null ? JpegExifReader.parse(bytes) : null;
    setState(() {
      _jpgBytes = bytes;
      _exif = parsedExif;
      _loadingJpg = false;
    });
    // Pure RAW without companion JPG: auto-decode true 14-bit NEF immediately.
    if (widget.asset.hasRaw && widget.loadRawBytes != null) {
      if (!widget.asset.hasJpg && !widget.asset.hasLive) {
        await _ensureRawDecoded();
      } else {
        // Stayed on this RAW+JPG photo >= 800ms: silently pre-fetch & fast-decode NEF in background
        // so long-press / split comparison opens instantaneously without hurting fast swiping.
        _rawPrewarmTimer?.cancel();
        _rawPrewarmTimer = Timer(const Duration(milliseconds: 800), () {
          if (mounted && _rawImage == null && _rawDecodeFuture == null) {
            unawaited(_ensureRawDecoded(silent: true));
          }
        });
      }
    }
  }

  Future<void> _ensureRawDecoded({bool silent = false}) {
    if (_rawImage != null || widget.loadRawBytes == null) {
      return Future.value();
    }
    if (_rawDecodeFuture != null) {
      // Promote an in-flight background prewarm to foreground status indicator when user interacts.
      if (!silent && _rawPrewarming && mounted) {
        setState(() {
          _rawPrewarming = false;
          _loadingRaw = true;
        });
      }
      return _rawDecodeFuture!;
    }
    final fut = _runRawDecode(silent: silent);
    _rawDecodeFuture = fut;
    fut.whenComplete(() {
      if (identical(_rawDecodeFuture, fut)) _rawDecodeFuture = null;
    });
    return fut;
  }

  Future<void> _runRawDecode({required bool silent}) async {
    _rawPrewarmTimer?.cancel();
    if (mounted) {
      setState(() {
        _rawPrewarming = silent;
        _loadingRaw = !silent;
        _rawError = null;
        _rawStageText = '正在拉取 NEF 原片...';
      });
    }
    try {
      final raw = _rawBytes ?? await widget.loadRawBytes!();
      if (!mounted) return;
      if (raw == null || raw.isEmpty) {
        setState(() {
          _loadingRaw = false;
          _rawPrewarming = false;
          if (!silent) _rawError = '未能读取 NEF 文件';
        });
        return;
      }
      _rawBytes = raw;
      if (mounted && _loadingRaw) {
        setState(() => _rawStageText = '2×2 极速解码 14-bit NEF...');
      }
      final decoded = await Z30NativeCore.decodeNefRgbaAsync(raw, maxDim: 1280);
      if (!mounted) return;
      if (decoded == null) {
        setState(() {
          _loadingRaw = false;
          _rawPrewarming = false;
          if (!silent) _rawError = '此 NEF 暂不支持直解，已保留内嵌预览';
        });
        return;
      }
      final hist = await Z30NativeCore.computeHistogramRgbaAsync(
        decoded.rgba,
        decoded.width,
        decoded.height,
      );
      final c = Completer<ui.Image>();
      ui.decodeImageFromPixels(
        decoded.rgba,
        decoded.width,
        decoded.height,
        ui.PixelFormat.rgba8888,
        c.complete,
      );
      final img = await c.future;
      if (!mounted) {
        img.dispose();
        return;
      }
      setState(() {
        _rawImage = img;
        _hist = hist;
        _loadingRaw = false;
        _rawPrewarming = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadingRaw = false;
          _rawPrewarming = false;
          if (!silent) _rawError = 'RAW 解码失败';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final hasRaw = widget.asset.hasRaw && widget.loadRawBytes != null;
    final isLive = widget.asset.hasLive && widget.loadLiveMp4Path != null;
    final rawMb = (widget.asset.raw?.sizeBytes ?? 0) / (1024 * 1024);
    final gps = widget.asset.capturedGps;
    final subtitleParts = <String>[
      widget.asset.badgeText,
      if (_exif != null && _exif!.compactLine.isNotEmpty) _exif!.compactLine,
      if (isLive) '实况动态(无声)',
      if (gps != null)
        '📍 ${gps.lat.abs().toStringAsFixed(4)}°${gps.lat >= 0 ? "N" : "S"}, ${gps.lng.abs().toStringAsFixed(4)}°${gps.lng >= 0 ? "E" : "W"}',
    ];

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            // Top bar (clean single-line filename + integrated page badge, zero overlap)
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 8, 6),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                widget.asset.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
                              ),
                            ),
                            if (widget.pageIndex != null && (widget.pageTotal ?? 0) > 1) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                decoration: BoxDecoration(
                                  color: Colors.white12,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  '${widget.pageIndex}/${widget.pageTotal}',
                                  style: const TextStyle(color: Colors.white70, fontSize: 10, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 1),
                        Text(
                          subtitleParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.white.withValues(alpha: 0.65), fontSize: 10.5),
                        ),
                      ],
                    ),
                  ),
                  if (widget.onToggleStar != null)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                      icon: Icon(
                        _starred ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                        size: 20,
                        color: _starred ? const Color(0xFFFF5C7C) : Colors.white70,
                      ),
                      tooltip: _starred ? '取消精选' : '标记精选',
                      onPressed: () {
                        final next = !_starred;
                        setState(() => _starred = next);
                        widget.asset.starred = next;
                        widget.onToggleStar?.call(next);
                      },
                    ),
                  if (isLive)
                    GestureDetector(
                      onTap: _playLivePhoto,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: t.accent.withValues(alpha: 0.22),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: t.accent.withValues(alpha: 0.7)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.motion_photos_on_rounded, size: 13, color: t.accent),
                            const SizedBox(width: 3),
                            Text(
                              _loadingLiveMp4 ? '加载中' : '实况',
                              style: TextStyle(color: t.accent, fontSize: 10.5, fontWeight: FontWeight.w700),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (hasRaw) ...[
                    GestureDetector(
                      onTap: () async {
                        if (_rawImage == null) {
                          await _ensureRawDecoded();
                        }
                        if (!mounted) return;
                        setState(() => _holdingRaw = !_holdingRaw);
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: _holdingRaw ? t.accent.withValues(alpha: 0.28) : Colors.white12,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: _holdingRaw
                                ? t.accent
                                : (_rawImage != null ? t.ok.withValues(alpha: 0.55) : Colors.white24),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_rawPrewarming || _loadingRaw)
                              SizedBox(
                                width: 9,
                                height: 9,
                                child: CircularProgressIndicator(strokeWidth: 1.5, color: t.accent),
                              )
                            else
                              Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: _rawImage != null ? t.ok : Colors.white38,
                                ),
                              ),
                            const SizedBox(width: 4),
                            Text(
                              _holdingRaw ? '真 RAW' : '对比 RAW',
                              style: TextStyle(
                                color: _holdingRaw ? t.accent : Colors.white,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                      icon: Icon(
                        Icons.compare,
                        size: 20,
                        color: _splitMode ? t.accent : Colors.white70,
                      ),
                      tooltip: '分屏对比',
                      onPressed: () async {
                        final next = !_splitMode;
                        setState(() => _splitMode = next);
                        if (next) await _ensureRawDecoded();
                      },
                    ),
                  ],
                ],
              ),
            ),
            // Main preview viewport
            Expanded(
              child: GestureDetector(
                onLongPressStart: hasRaw
                    ? (_) async {
                        setState(() => _holdingRaw = true);
                        await _ensureRawDecoded();
                      }
                    : (isLive ? (_) => unawaited(_playLivePhoto()) : null),
                onLongPressEnd: hasRaw ? (_) => setState(() => _holdingRaw = false) : null,
                onHorizontalDragUpdate: _splitMode
                    ? (d) {
                        final w = MediaQuery.sizeOf(context).width;
                        if (w > 0) {
                          setState(() => _splitPos = (_splitPos + d.delta.dx / w).clamp(0.05, 0.95));
                        }
                      }
                    : null,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (_loadingJpg || _loadingVideo)
                      Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const CircularProgressIndicator(color: Colors.white70),
                            if (_loadingVideo) ...[
                              const SizedBox(height: 12),
                              Text(
                                '正在从 Z30 拉取视频预览 (${((widget.asset.video?.sizeBytes ?? 0) / (1024 * 1024)).toStringAsFixed(1)} MB)...',
                                style: const TextStyle(color: Colors.white70, fontSize: 12),
                              ),
                            ],
                          ],
                        ),
                      )
                    else if (_jpgBytes != null)
                      InteractiveViewer(
                        maxScale: 4.0,
                        child: Image.memory(_jpgBytes!, fit: BoxFit.contain),
                      )
                    else if (_rawImage != null)
                      InteractiveViewer(
                        maxScale: 4.0,
                        child: RawImage(image: _rawImage, fit: BoxFit.contain),
                      )
                    else
                      Center(
                        child: Text(
                          _videoError ?? _rawError ?? '无法加载预览图',
                          style: const TextStyle(color: Colors.white60, fontSize: 13),
                        ),
                      ),
                    if (isLive && !_loadingJpg)
                      Positioned(
                        right: 14,
                        bottom: 14,
                        child: GestureDetector(
                          onTap: _playLivePhoto,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            decoration: BoxDecoration(
                              color: Colors.black54,
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(color: t.accent.withValues(alpha: 0.8)),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_loadingLiveMp4)
                                  SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: t.accent),
                                  )
                                else
                                  Icon(Icons.play_arrow_rounded, color: t.accent, size: 18),
                                const SizedBox(width: 5),
                                Text(
                                  _loadingLiveMp4 ? '提取实况中...' : '长按或点此播放动态实况',
                                  style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w600),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    if (widget.asset.isVideo && !_loadingVideo && _videoPath != null)
                      Center(
                        child: GestureDetector(
                          onTap: _playVideo,
                          child: Container(
                            width: 68,
                            height: 68,
                            decoration: BoxDecoration(
                              color: Colors.black54,
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white70, width: 2),
                            ),
                            child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 42),
                          ),
                        ),
                      ),
                    if ((_holdingRaw || _splitMode) && _rawImage != null)
                      _splitMode
                          ? ClipRect(
                              clipper: _RightSplitClipper(_splitPos),
                              child: RawImage(image: _rawImage, fit: BoxFit.contain),
                            )
                          : Container(
                              color: Colors.black,
                              child: RawImage(image: _rawImage, fit: BoxFit.contain),
                            ),
                    if (_splitMode && _rawImage != null)
                      Positioned(
                        left: MediaQuery.sizeOf(context).width * _splitPos - 1,
                        top: 0,
                        bottom: 0,
                        child: Container(width: 2, color: t.accent),
                      ),
                    if (_loadingRaw)
                      Center(
                        child: DecoratedBox(
                          decoration: const BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.all(Radius.circular(12))),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                ),
                                const SizedBox(width: 8),
                                Text(_rawStageText, style: const TextStyle(color: Colors.white, fontSize: 12)),
                              ],
                            ),
                          ),
                        ),
                      ),
                    if ((_holdingRaw || _splitMode) && hasRaw)
                      Positioned(
                        left: 12,
                        top: 12,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: t.accent.withValues(alpha: 0.7)),
                          ),
                          child: Text(
                            _rawError ?? 'RAW 14-bit · ${rawMb.toStringAsFixed(1)} MB',
                            style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                    if ((_holdingRaw || _splitMode) && _hist != null)
                      Positioned(
                        left: 12,
                        right: 12,
                        bottom: 12,
                        height: 64,
                        child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: CustomPaint(painter: _HistogramPainter(_hist!)),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            // Bottom action bar
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              color: const Color(0xFF101319),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  if (isLive)
                    _ActionBtn(icon: Icons.motion_photos_on_rounded, label: '播实况', color: t.accent, onTap: _playLivePhoto),
                  if (widget.asset.isVideo && _videoPath != null)
                    _ActionBtn(icon: Icons.play_circle_fill_rounded, label: '播放视频', color: Colors.white, onTap: _playVideo),
                  if (widget.asset.isVideo && widget.onSaveVideo != null)
                    _ActionBtn(icon: Icons.download_rounded, label: '存到本地', color: Colors.white, onTap: widget.onSaveVideo!),
                  if (widget.asset.isVideo && widget.onOpenVideoLut != null)
                    _ActionBtn(icon: Icons.movie_filter, label: 'Log 调色', color: t.accent, onTap: widget.onOpenVideoLut!),
                  if (!widget.asset.isVideo && widget.onSaveJpg != null)
                    _ActionBtn(
                      icon: Icons.download_rounded,
                      label: isLive ? '存实况' : '存 JPG',
                      color: Colors.white,
                      onTap: widget.onSaveJpg!,
                    ),
                  if (hasRaw && widget.onSaveRaw != null)
                    _ActionBtn(icon: Icons.raw_on, label: '存 RAW', color: Colors.white, onTap: widget.onSaveRaw!),
                  if (!widget.asset.isVideo && widget.onOpenDarkroom != null)
                    _ActionBtn(
                      icon: Icons.auto_fix_high,
                      label: '胶片显影',
                      color: t.accent,
                      onTap: () => widget.onOpenDarkroom!(_jpgBytes, _rawBytes),
                    ),
                  if (!widget.asset.isVideo && widget.onOpenSpektra != null)
                    _ActionBtn(icon: Icons.open_in_new, label: '送 Spektra', color: Colors.white70, onTap: widget.onOpenSpektra!),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ActionBtn extends StatelessWidget {
  const _ActionBtn({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(height: 3),
            Text(label, style: TextStyle(color: color, fontSize: 11)),
          ],
        ),
      ),
    );
  }
}

class _RightSplitClipper extends CustomClipper<Rect> {
  _RightSplitClipper(this.fraction);
  final double fraction;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(size.width * fraction, 0, size.width, size.height);

  @override
  bool shouldReclip(covariant _RightSplitClipper oldClipper) => oldClipper.fraction != fraction;
}

class _HistogramPainter extends CustomPainter {
  _HistogramPainter(this.hist);
  final HistogramData hist;

  @override
  void paint(Canvas canvas, Size size) {
    int maxVal = 1;
    for (var i = 0; i < 256; i++) {
      if (hist.r[i] > maxVal) maxVal = hist.r[i];
      if (hist.g[i] > maxVal) maxVal = hist.g[i];
      if (hist.b[i] > maxVal) maxVal = hist.b[i];
      if (hist.luma[i] > maxVal) maxVal = hist.luma[i];
    }

    void drawChannel(List<int> bins, Color color) {
      final path = Path()..moveTo(0, size.height);
      for (var i = 0; i < 256; i++) {
        final x = (i / 255.0) * size.width;
        final h = (bins[i] / maxVal) * size.height;
        path.lineTo(x, size.height - h);
      }
      path.lineTo(size.width, size.height);
      path.close();
      canvas.drawPath(path, Paint()..color = color);
    }

    drawChannel(hist.luma, Colors.white24);
    drawChannel(hist.r, const Color(0x55FF5252));
    drawChannel(hist.g, const Color(0x5569F0AE));
    drawChannel(hist.b, const Color(0x55448AFF));
  }

  @override
  bool shouldRepaint(covariant _HistogramPainter oldDelegate) => oldDelegate.hist != hist;
}

/// RollPort-style swipeable fullscreen gallery pager wrapping [MediaPreviewSheet].
class GalleryPreviewModal extends StatefulWidget {
  const GalleryPreviewModal({
    super.key,
    required this.assets,
    required this.initialIndex,
    required this.pageBuilder,
  });

  final List<CameraAsset> assets;
  final int initialIndex;
  final Widget Function(BuildContext context, CameraAsset asset, int pageIndex, int pageTotal) pageBuilder;

  @override
  State<GalleryPreviewModal> createState() => _GalleryPreviewModalState();
}

class _GalleryPreviewModalState extends State<GalleryPreviewModal> {
  late final PageController _ctrl;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialIndex.clamp(0, widget.assets.length - 1);
    _ctrl = PageController(initialPage: initial);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PageView.builder(
      controller: _ctrl,
      itemCount: widget.assets.length,
      itemBuilder: (ctx, idx) => widget.pageBuilder(ctx, widget.assets[idx], idx + 1, widget.assets.length),
    );
  }
}
