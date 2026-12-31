import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/android_platform.dart';
import '../core/transfer_models.dart';
import '../widgets/ios_liquid_glass.dart';

class _VideoPreset {
  const _VideoPreset({
    required this.name,
    required this.tag,
    required this.category,
    required this.asset,
    required this.colors,
    this.exposure = 0.0,
    this.highlights = 0.0,
    this.shadows = 0.0,
    this.temp = 0.0,
    this.saturation = 1.0,
    this.contrast = 1.0,
    this.vignette = 0.0,
  });

  final String name;
  final String tag;
  final String category; // N-Log | HLG | SDR
  final String asset;
  final List<Color> colors;
  final double exposure;
  final double highlights;
  final double shadows;
  final double temp;
  final double saturation;
  final double contrast;
  final double vignette;
}

enum _AdjustTool {
  exposure('曝光', Icons.exposure_outlined, -2.0, 2.0, 0.0),
  highlights('高光', Icons.wb_sunny_outlined, -1.0, 1.0, 0.0),
  shadows('暗部', Icons.contrast_outlined, -1.0, 1.0, 0.0),
  temp('色温', Icons.thermostat_outlined, -1.0, 1.0, 0.0),
  saturation('饱和度', Icons.palette_outlined, 0.0, 2.0, 1.0),
  vignette('暗角', Icons.vignette_outlined, 0.0, 1.0, 0.0);

  const _AdjustTool(this.label, this.icon, this.min, this.max, this.def);
  final String label;
  final IconData icon;
  final double min;
  final double max;
  final double def;
}

/// Luxury darkroom N-Log / HLG / SDR video LUT grading page backed by Android Media3.
class VideoLutPage extends StatefulWidget {
  const VideoLutPage({
    super.key,
    required this.videoPath,
    required this.filename,
    this.onSaved,
  });

  final String videoPath;
  final String filename;
  final void Function(LedgerRecord rec)? onSaved;

  @override
  State<VideoLutPage> createState() => _VideoLutPageState();
}

class _VideoLutPageState extends State<VideoLutPage> {
  static const List<_VideoPreset> _presets = [
    _VideoPreset(
      name: '官方还原',
      tag: '真实自然',
      category: 'N-Log',
      asset: 'assets/presets/video_lut/01_nlog_rec709_std.cube',
      colors: [Color(0xFF475569), Color(0xFF94A3B8)],
      highlights: -0.1,
    ),
    _VideoPreset(
      name: '电影 2383',
      tag: '胶片质感',
      category: 'N-Log',
      asset: 'assets/presets/video_lut/02_nlog_kodak_2383.cube',
      colors: [Color(0xFF283C4F), Color(0xFFD99559)],
      highlights: -0.2,
      shadows: -0.05,
      vignette: 0.25,
    ),
    _VideoPreset(
      name: '青橙大片',
      tag: '夜景氛围',
      category: 'N-Log',
      asset: 'assets/presets/video_lut/03_nlog_teal_orange.cube',
      colors: [Color(0xFF0F4C5C), Color(0xFFE36414)],
      highlights: -0.25,
      saturation: 1.08,
      vignette: 0.30,
    ),
    _VideoPreset(
      name: '日系清透',
      tag: '人像街拍',
      category: 'N-Log',
      asset: 'assets/presets/video_lut/04_nlog_jp_clean.cube',
      colors: [Color(0xFF6BA6A8), Color(0xFFEEDCC6)],
      exposure: 0.15,
      shadows: 0.15,
      saturation: 0.94,
    ),
    _VideoPreset(
      name: '暖调港风',
      tag: '复古情绪',
      category: 'N-Log',
      asset: 'assets/presets/video_lut/09_nlog_warm_hk.cube',
      colors: [Color(0xFF244A42), Color(0xFFDFA046)],
      temp: 0.15,
      highlights: -0.18,
      vignette: 0.28,
    ),
    _VideoPreset(
      name: '暖调复古',
      tag: '夕阳氛围',
      category: 'N-Log',
      asset: 'assets/presets/video_lut/05_nlog_warm_vintage.cube',
      colors: [Color(0xFF5A3E2B), Color(0xFFE6B17E)],
      temp: 0.12,
      shadows: 0.1,
    ),
    _VideoPreset(
      name: '质感黑白',
      tag: '人文纪实',
      category: 'N-Log',
      asset: 'assets/presets/video_lut/10_nlog_film_bw.cube',
      colors: [Color(0xFF1F2429), Color(0xFFBFC4C9)],
      contrast: 1.06,
      highlights: -0.15,
      vignette: 0.32,
    ),
    _VideoPreset(
      name: 'HLG 柔和',
      tag: '自然过渡',
      category: 'HLG',
      asset: 'assets/presets/video_lut/06_hlg_rec709_soft.cube',
      colors: [Color(0xFF426778), Color(0xFFC2D7E0)],
      highlights: -0.15,
    ),
    _VideoPreset(
      name: 'SDR 2383',
      tag: '直出电影',
      category: 'SDR',
      asset: 'assets/presets/video_lut/07_sdr_kodak_2383.cube',
      colors: [Color(0xFF334155), Color(0xFFC78B56)],
      vignette: 0.22,
    ),
    _VideoPreset(
      name: 'SDR 富士',
      tag: '日常胶片',
      category: 'SDR',
      asset: 'assets/presets/video_lut/08_sdr_fuji_classic.cube',
      colors: [Color(0xFF2D5F5D), Color(0xFFE2C6A2)],
      shadows: 0.08,
    ),
  ];

  static const List<String> _filters = ['全部', 'N-Log', 'HLG', 'SDR'];

  MethodChannel? _viewCh;
  int _selectedIdx = 1; // Default to Movie 2383
  int _bottomTab = 0; // 0 = 风格预设, 1 = 画面微调
  String _filter = 'N-Log';
  _AdjustTool _activeTool = _AdjustTool.exposure;

  String? _activeLutPath;
  String _activeLutName = '电影 2383';

  double _intensity = 1.0;
  double _exposure = 0.0;
  double _contrast = 1.0;
  double _saturation = 1.0;
  double _temp = 0.0;
  double _highlights = -0.2;
  double _shadows = -0.05;
  double _vignette = 0.25;
  bool _bypass = false;

  bool _playing = true;
  bool _muted = true;
  bool _showPlayIcon = false;
  int _posMs = 0;
  int _durMs = 0;
  bool _draggingSeek = false;

  bool _exporting = false;
  int _exportPct = 0;
  String? _statusMsg;

  Timer? _exportPollTimer;
  Timer? _posPollTimer;
  Timer? _iconFadeTimer;

  @override
  void initState() {
    super.initState();
    _applyPreset(_selectedIdx);
  }

  @override
  void dispose() {
    _exportPollTimer?.cancel();
    _posPollTimer?.cancel();
    _iconFadeTimer?.cancel();
    super.dispose();
  }

  void _startPosPolling() {
    _posPollTimer?.cancel();
    if (!Platform.isAndroid) return;
    _posPollTimer = Timer.periodic(const Duration(milliseconds: 250), (_) async {
      if (!mounted || _draggingSeek || _viewCh == null) return;
      try {
        final raw = await _viewCh!.invokeMethod<Map<dynamic, dynamic>>('getPosition');
        if (raw == null || !mounted) return;
        setState(() {
          _posMs = (raw['positionMs'] as num?)?.toInt() ?? _posMs;
          _durMs = (raw['durationMs'] as num?)?.toInt() ?? _durMs;
          _playing = (raw['playing'] as bool?) ?? _playing;
          _muted = (raw['muted'] as bool?) ?? _muted;
        });
      } catch (_) {}
    });
  }

  Future<String?> _materializeAsset(String assetPath) async {
    try {
      final dir = AndroidPlatformBridge.cachedAppFilesDir ?? await AndroidPlatformBridge.getAppFilesDir();
      if (dir == null || dir.isEmpty) return null;
      final name = assetPath.split('/').last;
      final out = File('$dir/video_luts/v3_$name');
      if (!await out.exists()) {
        await out.parent.create(recursive: true);
        final text = await rootBundle.loadString(assetPath);
        await out.writeAsString(text);
      }
      return out.path;
    } catch (_) {
      return null;
    }
  }

  Future<void> _applyPreset(int idx) async {
    final p = _presets[idx];
    setState(() {
      _selectedIdx = idx;
      _activeLutName = p.name;
      _intensity = 1.0;
      _exposure = p.exposure;
      _contrast = p.contrast;
      _saturation = p.saturation;
      _temp = p.temp;
      _highlights = p.highlights;
      _shadows = p.shadows;
      _vignette = p.vignette;
      _statusMsg = null;
    });
    final path = await _materializeAsset(p.asset);
    if (!mounted) return;
    if (path != null) {
      setState(() => _activeLutPath = path);
      _pushParams();
    } else {
      setState(() => _statusMsg = 'LUT 载入失败：应用存储目录未就绪');
    }
  }

  Future<void> _importCustomCube() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.any);
    final path = res?.files.single.path;
    if (path == null || !path.toLowerCase().endsWith('.cube')) return;
    setState(() {
      _selectedIdx = -1;
      _activeLutPath = path;
      _activeLutName = res!.files.single.name.replaceAll('.cube', '');
      _intensity = 1.0;
    });
    _pushParams();
  }

  void _resetAdjustments() {
    setState(() {
      _exposure = 0.0;
      _highlights = 0.0;
      _shadows = 0.0;
      _temp = 0.0;
      _saturation = 1.0;
      _contrast = 1.0;
      _vignette = 0.0;
    });
    _pushParams();
  }

  void _pushParams() {
    _viewCh?.invokeMethod('updateParams', {
      if (_activeLutPath != null) 'lutPath': _activeLutPath,
      'intensity': _intensity,
      'exposure': _exposure,
      'contrast': _contrast,
      'saturation': _saturation,
      'temp': _temp,
      'highlights': _highlights,
      'shadows': _shadows,
      'vignette': _vignette,
      'bypass': _bypass,
    });
  }

  Future<void> _togglePlay() async {
    if (_viewCh == null) return;
    try {
      final playing = await _viewCh!.invokeMethod<bool>('togglePlay');
      if (!mounted) return;
      setState(() {
        _playing = playing ?? !_playing;
        _showPlayIcon = true;
      });
      _iconFadeTimer?.cancel();
      _iconFadeTimer = Timer(const Duration(milliseconds: 650), () {
        if (mounted) setState(() => _showPlayIcon = false);
      });
    } catch (_) {}
  }

  Future<void> _toggleMute() async {
    if (_viewCh == null) return;
    try {
      final muted = await _viewCh!.invokeMethod<bool>('setMuted', {'muted': !_muted});
      if (mounted) setState(() => _muted = muted ?? !_muted);
    } catch (_) {}
  }

  Future<void> _seekTo(int ms) async {
    if (_viewCh == null) return;
    try {
      await _viewCh!.invokeMethod('seekTo', {'ms': ms});
    } catch (_) {}
  }

  double _toolValue(_AdjustTool tool) => switch (tool) {
        _AdjustTool.exposure => _exposure,
        _AdjustTool.highlights => _highlights,
        _AdjustTool.shadows => _shadows,
        _AdjustTool.temp => _temp,
        _AdjustTool.saturation => _saturation,
        _AdjustTool.vignette => _vignette,
      };

  void _setToolValue(_AdjustTool tool, double v) {
    switch (tool) {
      case _AdjustTool.exposure:
        _exposure = v;
      case _AdjustTool.highlights:
        _highlights = v;
      case _AdjustTool.shadows:
        _shadows = v;
      case _AdjustTool.temp:
        _temp = v;
      case _AdjustTool.saturation:
        _saturation = v;
      case _AdjustTool.vignette:
        _vignette = v;
    }
  }

  String _formatToolValue(_AdjustTool tool) {
    final v = _toolValue(tool);
    return switch (tool) {
      _AdjustTool.exposure => '${v >= 0 ? '+' : ''}${v.toStringAsFixed(1)} EV',
      _AdjustTool.saturation => '${(v * 100).round()}%',
      _AdjustTool.vignette => '${(v * 100).round()}%',
      _ => '${v >= 0 ? '+' : ''}${(v * 100).round()}',
    };
  }

  String _fmtMs(int ms) {
    final s = (ms / 1000).floor().clamp(0, 35999);
    final m = (s ~/ 60).toString().padLeft(2, '0');
    final rem = (s % 60).toString().padLeft(2, '0');
    return '$m:$rem';
  }

  Future<void> _export() async {
    if (_exporting) return;
    setState(() {
      _exporting = true;
      _exportPct = 0;
      _statusMsg = '正在硬编导出 MP4...';
    });
    _exportPollTimer?.cancel();
    _exportPollTimer = Timer.periodic(const Duration(milliseconds: 280), (_) async {
      final p = await AndroidPlatformBridge.getVideoExportProgress();
      if (mounted) setState(() => _exportPct = p.progress);
    });
    try {
      final base = widget.filename.replaceAll(RegExp(r'\.\w+$'), '');
      final outName = '${base}_GRADED.mp4';
      final res = await AndroidPlatformBridge.exportGradedVideo(
        inputPath: widget.videoPath,
        lutPath: _activeLutPath,
        outFilename: outName,
        intensity: _intensity,
        exposure: _exposure,
        contrast: _contrast,
        saturation: _saturation,
        temp: _temp,
        highlights: _highlights,
        shadows: _shadows,
        vignette: _vignette,
      );
      _exportPollTimer?.cancel();
      if (res != null) {
        widget.onSaved?.call(
          LedgerRecord(
            filename: outName,
            sizeBytes: 0,
            transferredAt: DateTime.now(),
            savedPath: res.savedPath,
            contentUri: res.contentUri,
            format: 'MOV',
          ),
        );
      }
      if (mounted) {
        setState(() {
          _exporting = false;
          _exportPct = 100;
          _statusMsg = res != null ? '已导出到 ${res.savedPath}' : '导出失败';
        });
      }
    } catch (e) {
      _exportPollTimer?.cancel();
      if (mounted) {
        setState(() {
          _exporting = false;
          _statusMsg = '导出失败：$e';
        });
      }
    }
  }

  List<int> get _filteredIndices {
    final out = <int>[];
    for (var i = 0; i < _presets.length; i++) {
      if (_filter == '全部' || _presets[i].category == _filter) out.add(i);
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    final accent = t.accent;
    final indices = _filteredIndices;

    return Scaffold(
      backgroundColor: const Color(0xFF07090D),
      body: SafeArea(
        child: Column(
          children: [
            // Top bar with clean title and prominent Export pill
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 12, 6),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, color: Colors.white, size: 19),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _activeLutName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
                        ),
                        Text(
                          widget.filename,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white54, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  GestureDetector(
                    onTap: _exporting ? null : _export,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(
                        color: _exporting ? Colors.white12 : accent,
                        borderRadius: BorderRadius.circular(20),
                        border: _exporting ? Border.all(color: accent.withValues(alpha: 0.6)) : null,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_exporting) ...[
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                value: _exportPct > 0 ? _exportPct / 100.0 : null,
                                strokeWidth: 2,
                                color: accent,
                              ),
                            ),
                            const SizedBox(width: 7),
                            Text(
                              '$_exportPct%',
                              style: TextStyle(color: accent, fontSize: 12.5, fontWeight: FontWeight.w700),
                            ),
                          ] else ...[
                            const Icon(Icons.ios_share_rounded, size: 15, color: Colors.black),
                            const SizedBox(width: 5),
                            const Text(
                              '导出',
                              style: TextStyle(color: Colors.black, fontSize: 13, fontWeight: FontWeight.w700),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Immersive video preview viewport
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  GestureDetector(
                    onTap: _togglePlay,
                    onLongPressStart: (_) {
                      setState(() => _bypass = true);
                      _pushParams();
                    },
                    onLongPressEnd: (_) {
                      setState(() => _bypass = false);
                      _pushParams();
                    },
                    child: Platform.isAndroid
                        ? AndroidView(
                            viewType: 'com.halolab.z30/video_lut_view',
                            creationParams: {
                              'videoPath': widget.videoPath,
                              if (_activeLutPath != null) 'lutPath': _activeLutPath,
                            },
                            creationParamsCodec: const StandardMessageCodec(),
                            onPlatformViewCreated: (id) {
                              _viewCh = MethodChannel('com.halolab.z30/video_lut_view_$id');
                              _pushParams();
                              _startPosPolling();
                            },
                          )
                        : const Center(
                            child: Text(
                              '仅 Android 支持 Media3 实时 LUT 预览与导出',
                              style: TextStyle(color: Colors.white60),
                            ),
                          ),
                  ),
                  // Floating film badge (original compare indicator)
                  Positioned(
                    top: 12,
                    left: 12,
                    child: IgnorePointer(
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: _bypass ? accent.withValues(alpha: 0.9) : Colors.black54,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: Colors.white24),
                        ),
                        child: Text(
                          _bypass ? '原片对比中' : '$_activeLutName · 长按看原片',
                          style: TextStyle(
                            color: _bypass ? Colors.black : Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                  // Center frosted play/pause fade indicator
                  Center(
                    child: IgnorePointer(
                      child: AnimatedOpacity(
                        opacity: (_showPlayIcon || !_playing) ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 220),
                        child: Container(
                          width: 58,
                          height: 58,
                          decoration: BoxDecoration(
                            color: Colors.black45,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white30),
                          ),
                          child: Icon(
                            _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                            color: Colors.white,
                            size: 32,
                          ),
                        ),
                      ),
                    ),
                  ),
                  // Slim seek bar + mute button pinned to bottom edge
                  Positioned(
                    left: 10,
                    right: 8,
                    bottom: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.black45,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(
                        children: [
                          Text(
                            _fmtMs(_posMs),
                            style: const TextStyle(color: Colors.white70, fontSize: 10.5),
                          ),
                          Expanded(
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 2.2,
                                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
                                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                              ),
                              child: Slider(
                                value: _durMs > 0 ? (_posMs / _durMs).clamp(0.0, 1.0) : 0.0,
                                activeColor: accent,
                                inactiveColor: Colors.white24,
                                onChangeStart: (_) => _draggingSeek = true,
                                onChanged: (v) {
                                  if (_durMs > 0) setState(() => _posMs = (v * _durMs).round());
                                },
                                onChangeEnd: (v) {
                                  _draggingSeek = false;
                                  if (_durMs > 0) _seekTo((v * _durMs).round());
                                },
                              ),
                            ),
                          ),
                          Text(
                            _fmtMs(_durMs),
                            style: const TextStyle(color: Colors.white54, fontSize: 10.5),
                          ),
                          IconButton(
                            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                            padding: EdgeInsets.zero,
                            icon: Icon(
                              _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                              color: Colors.white70,
                              size: 18,
                            ),
                            onPressed: _toggleMute,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Bottom darkroom control sheet (Presets OR Adjustments)
            Container(
              decoration: const BoxDecoration(
                color: Color(0xFF0E1219),
                border: Border(top: BorderSide(color: Colors.white12)),
              ),
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Segmented tab row + right filter pills
                  Row(
                    children: [
                      _modeTab('风格预设', 0, accent),
                      const SizedBox(width: 6),
                      _modeTab('画面微调', 1, accent),
                      const Spacer(),
                      if (_bottomTab == 0)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: _filters.map((f) {
                            final on = f == _filter;
                            return Padding(
                              padding: const EdgeInsets.only(left: 4),
                              child: GestureDetector(
                                onTap: () => setState(() => _filter = f),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: on ? accent.withValues(alpha: 0.22) : Colors.white10,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: on ? accent.withValues(alpha: 0.7) : Colors.transparent,
                                    ),
                                  ),
                                  child: Text(
                                    f,
                                    style: TextStyle(
                                      color: on ? accent : Colors.white60,
                                      fontSize: 10.5,
                                      fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        )
                      else
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white70,
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: _resetAdjustments,
                          icon: const Icon(Icons.refresh_rounded, size: 15),
                          label: const Text('一键重置', style: TextStyle(fontSize: 11.5)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  if (_bottomTab == 0) ...[
                    // Horizontal rounded glass swatch cards
                    SizedBox(
                      height: 86,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: indices.length + 1,
                        separatorBuilder: (_, __) => const SizedBox(width: 9),
                        itemBuilder: (_, pos) {
                          if (pos == indices.length) {
                            return GestureDetector(
                              onTap: _importCustomCube,
                              child: Container(
                                width: 82,
                                decoration: BoxDecoration(
                                  color: Colors.white10,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(color: Colors.white24),
                                ),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(Icons.add_rounded, color: accent, size: 22),
                                    const SizedBox(height: 4),
                                    const Text(
                                      '导入 .cube',
                                      style: TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w600),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }
                          final idx = indices[pos];
                          final p = _presets[idx];
                          final sel = idx == _selectedIdx;
                          return GestureDetector(
                            onTap: () => _applyPreset(idx),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 180),
                              width: 88,
                              padding: const EdgeInsets.all(5),
                              decoration: BoxDecoration(
                                color: sel ? accent.withValues(alpha: 0.16) : Colors.white.withValues(alpha: 0.05),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: sel ? accent : Colors.white12,
                                  width: sel ? 1.5 : 1.0,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Expanded(
                                    child: Container(
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(10),
                                        gradient: LinearGradient(
                                          begin: Alignment.topLeft,
                                          end: Alignment.bottomRight,
                                          colors: p.colors,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  Text(
                                    p.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: sel ? accent : Colors.white,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    p.tag,
                                    maxLines: 1,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(color: Colors.white54, fontSize: 9.5),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 10),
                    // Single crisp intensity slider
                    Row(
                      children: [
                        const SizedBox(
                          width: 56,
                          child: Text('风格浓度', style: TextStyle(color: Colors.white70, fontSize: 12)),
                        ),
                        Expanded(
                          child: Slider(
                            value: _intensity,
                            min: 0.0,
                            max: 1.0,
                            activeColor: accent,
                            inactiveColor: Colors.white12,
                            onChanged: (v) {
                              setState(() => _intensity = v);
                              _pushParams();
                            },
                          ),
                        ),
                        SizedBox(
                          width: 44,
                          child: Text(
                            '${(_intensity * 100).round()}%',
                            textAlign: TextAlign.right,
                            style: TextStyle(color: accent, fontSize: 12, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ] else ...[
                    // Icon tool strip (iOS Photos / VSCO style) + 1 shared precision slider
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: _AdjustTool.values.map((tool) {
                        final sel = tool == _activeTool;
                        final changed = (_toolValue(tool) - tool.def).abs() > 0.005;
                        return Expanded(
                          child: GestureDetector(
                            onTap: () => setState(() => _activeTool = tool),
                            child: Container(
                              margin: const EdgeInsets.symmetric(horizontal: 2),
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              decoration: BoxDecoration(
                                color: sel ? accent.withValues(alpha: 0.18) : Colors.white.withValues(alpha: 0.04),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: sel ? accent.withValues(alpha: 0.8) : Colors.transparent,
                                ),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Stack(
                                    clipBehavior: Clip.none,
                                    children: [
                                      Icon(tool.icon, size: 19, color: sel ? accent : Colors.white70),
                                      if (changed)
                                        Positioned(
                                          right: -4,
                                          top: -3,
                                          child: Container(
                                            width: 5,
                                            height: 5,
                                            decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    tool.label,
                                    style: TextStyle(
                                      color: sel ? accent : Colors.white60,
                                      fontSize: 10.5,
                                      fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        SizedBox(
                          width: 44,
                          child: Text(
                            _activeTool.label,
                            style: const TextStyle(color: Colors.white70, fontSize: 12),
                          ),
                        ),
                        Expanded(
                          child: Slider(
                            value: _toolValue(_activeTool).clamp(_activeTool.min, _activeTool.max),
                            min: _activeTool.min,
                            max: _activeTool.max,
                            activeColor: accent,
                            inactiveColor: Colors.white12,
                            onChanged: (v) {
                              setState(() => _setToolValue(_activeTool, v));
                              _pushParams();
                            },
                          ),
                        ),
                        SizedBox(
                          width: 56,
                          child: Text(
                            _formatToolValue(_activeTool),
                            textAlign: TextAlign.right,
                            style: TextStyle(color: accent, fontSize: 12, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ],

                  if (_statusMsg != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        _statusMsg!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: accent, fontSize: 11.5),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _modeTab(String label, int index, Color accent) {
    final sel = _bottomTab == index;
    return GestureDetector(
      onTap: () => setState(() => _bottomTab = index),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: sel ? Colors.white.withValues(alpha: 0.14) : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: sel ? Colors.white : Colors.white54,
            fontSize: 12.5,
            fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
