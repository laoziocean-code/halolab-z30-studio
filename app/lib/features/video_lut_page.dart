import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/android_platform.dart';
import '../core/transfer_models.dart';
import '../widgets/ios_liquid_glass.dart';

/// N-Log / HLG Video LUT grading page backed by Android Media3 `VideoLutView` PlatformView.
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
  static const List<({String name, String asset})> _builtinLuts = [
    (name: 'N-Log 标准', asset: 'assets/presets/video_lut/01_nlog_rec709_std.cube'),
    (name: 'N-Log 2383', asset: 'assets/presets/video_lut/02_nlog_kodak_2383.cube'),
    (name: 'N-Log 青橙', asset: 'assets/presets/video_lut/03_nlog_teal_orange.cube'),
    (name: 'N-Log 日系', asset: 'assets/presets/video_lut/04_nlog_jp_clean.cube'),
    (name: 'N-Log 暖复古', asset: 'assets/presets/video_lut/05_nlog_warm_vintage.cube'),
    (name: 'HLG 柔和', asset: 'assets/presets/video_lut/06_hlg_rec709_soft.cube'),
    (name: 'SDR 电影 2383', asset: 'assets/presets/video_lut/07_sdr_kodak_2383.cube'),
    (name: 'SDR 富士胶片', asset: 'assets/presets/video_lut/08_sdr_fuji_classic.cube'),
  ];

  MethodChannel? _viewCh;
  int _selectedIdx = 0;
  String? _activeLutPath;
  String _activeLutName = 'N-Log 标准';

  double _intensity = 1.0;
  double _exposure = 0.0;
  double _contrast = 1.0;
  double _saturation = 1.0;
  double _temp = 0.0;
  bool _bypass = false;

  bool _exporting = false;
  int _exportPct = 0;
  String? _statusMsg;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _applyBuiltinLut(0);
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<String?> _materializeAsset(String assetPath) async {
    try {
      final dir = AndroidPlatformBridge.cachedAppFilesDir ?? await AndroidPlatformBridge.getAppFilesDir();
      if (dir == null || dir.isEmpty) return null;
      final name = assetPath.split('/').last;
      final out = File('$dir/video_luts/v2_$name');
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

  Future<void> _applyBuiltinLut(int idx) async {
    setState(() {
      _selectedIdx = idx;
      _activeLutName = _builtinLuts[idx].name;
      _statusMsg = null;
    });
    final path = await _materializeAsset(_builtinLuts[idx].asset);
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
      _activeLutName = res!.files.single.name;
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
      'bypass': _bypass,
    });
  }

  Future<void> _export() async {
    if (_exporting) return;
    setState(() {
      _exporting = true;
      _exportPct = 0;
      _statusMsg = '正在硬编导出 MP4...';
    });
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 300), (_) async {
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
      );
      _pollTimer?.cancel();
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
      _pollTimer?.cancel();
      if (mounted) {
        setState(() {
          _exporting = false;
          _statusMsg = '导出失败：$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    return Scaffold(
      backgroundColor: const Color(0xFF090C11),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: Text('视频 Log 调色 · $_activeLutName', style: const TextStyle(color: Colors.white, fontSize: 15)),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: Column(
        children: [
          // Real-time GLES preview (hold to bypass and compare original log)
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                GestureDetector(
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
                          },
                        )
                      : const Center(
                          child: Text('仅 Android 支持 Media3 实时 LUT 预览与导出', style: TextStyle(color: Colors.white60)),
                        ),
                ),
                Positioned(
                  left: 12,
                  top: 10,
                  child: IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        _bypass
                            ? '原片对比中（松手恢复调色）'
                            : (_activeLutPath != null ? '$_activeLutName · 长按对比原片' : '正在加载 LUT...'),
                        style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          // 6 built-in LUT cards + import .cube card
          SizedBox(
            height: 46,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              scrollDirection: Axis.horizontal,
              itemCount: _builtinLuts.length + 1,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) {
                if (i == _builtinLuts.length) {
                  return ActionChip(
                    avatar: Icon(Icons.add, size: 16, color: t.accent),
                    label: const Text('导入 .cube', style: TextStyle(fontSize: 12)),
                    onPressed: _importCustomCube,
                  );
                }
                final sel = i == _selectedIdx;
                return ChoiceChip(
                  label: Text(_builtinLuts[i].name, style: const TextStyle(fontSize: 12)),
                  selected: sel,
                  selectedColor: t.accent,
                  onSelected: (_) => _applyBuiltinLut(i),
                );
              },
            ),
          ),
          // 5 uniform sliders
          Container(
            color: const Color(0xFF11161F),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _slider('强度', '${(_intensity * 100).round()}%', _intensity, 0, 1, (v) => _intensity = v, t.accent),
                _slider('曝光', _exposure.toStringAsFixed(1), _exposure, -2, 2, (v) => _exposure = v, t.accent),
                _slider('对比度', _contrast.toStringAsFixed(2), _contrast, 0.5, 1.8, (v) => _contrast = v, t.accent),
                _slider('饱和度', _saturation.toStringAsFixed(2), _saturation, 0, 2, (v) => _saturation = v, t.accent),
                _slider('色温', _temp.toStringAsFixed(2), _temp, -1, 1, (v) => _temp = v, t.accent),
                if (_statusMsg != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(_statusMsg!, style: TextStyle(color: t.accent, fontSize: 11.5)),
                  ),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: t.accent,
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    onPressed: _exporting ? null : _export,
                    icon: const Icon(Icons.movie_creation_outlined, size: 18),
                    label: Text(
                      _exporting ? '硬编导出中 $_exportPct%' : '高速导出到相册',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _slider(
    String label,
    String valText,
    double value,
    double min,
    double max,
    void Function(double) apply,
    Color accent,
  ) {
    return SizedBox(
      height: 30,
      child: Row(
        children: [
          SizedBox(width: 48, child: Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12))),
          Expanded(
            child: Slider(
              value: value,
              min: min,
              max: max,
              activeColor: accent,
              onChanged: (v) {
                setState(() => apply(v));
                _pushParams();
              },
            ),
          ),
          SizedBox(
            width: 50,
            child: Text(valText, textAlign: TextAlign.right, style: const TextStyle(color: Colors.white60, fontSize: 11)),
          ),
        ],
      ),
    );
  }
}
