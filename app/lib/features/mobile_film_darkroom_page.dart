import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/android_platform.dart';
import '../core/native_core.dart';
import '../core/transfer_models.dart';
import '../widgets/ios_liquid_glass.dart';

/// Mobile fast film darkroom:
/// - Supports raw `.NEF` (via `z30_decode_nef_rgba`) or `.JPG`
/// - Presets from built-in SpektraFilm CC BY-SA 4.0 `.cube` assets (or neutral fallback)
/// - 5 crisp sliders: 浓度 / 曝光 / 色温 / 颗粒 / 35mm 烧边 (关/暖晕/炽红/双角/随机)
/// - Export invokes `z30_develop_film_rgba` + saves to gallery + optional Spektra handoff
class MobileFilmDarkroomPage extends StatefulWidget {
  const MobileFilmDarkroomPage({
    super.key,
    required this.filename,
    this.jpgBytes,
    this.rawBytes,
    this.sourceFilePath,
    this.onSaved,
  });

  final String filename;
  final Uint8List? jpgBytes;
  final Uint8List? rawBytes;
  final String? sourceFilePath;
  final void Function(LedgerRecord rec)? onSaved;

  @override
  State<MobileFilmDarkroomPage> createState() => _MobileFilmDarkroomPageState();
}

class _MobileFilmDarkroomPageState extends State<MobileFilmDarkroomPage> {
  static const List<({String name, String? asset})> _presets = [
    (name: '原片', asset: null),
    (name: 'Portra 400', asset: 'assets/presets/video_lut/02_nlog_kodak_2383.cube'),
    (name: '青橙电影', asset: 'assets/presets/video_lut/03_nlog_teal_orange.cube'),
    (name: '日系清透', asset: 'assets/presets/video_lut/04_nlog_jp_clean.cube'),
    (name: '暖调复古', asset: 'assets/presets/video_lut/05_nlog_warm_vintage.cube'),
  ];
  static const List<String> _burnLabels = ['关', '暖晕', '炽红', '双角', '随机'];

  Uint8List? _baseRgba;
  int _w = 0;
  int _h = 0;
  ui.Image? _previewImage;
  bool _loading = true;
  bool _rendering = false;
  bool _saving = false;
  String? _statusMsg;

  int _selectedPreset = 0;
  String? _cubeText;
  double _strength = 0.85;
  double _ev = 0.0;
  double _temp = 0.0;
  double _grain = 0.15;
  int _burnMode = 0;

  @override
  void initState() {
    super.initState();
    _loadBaseImage();
  }

  @override
  void dispose() {
    _previewImage?.dispose();
    super.dispose();
  }

  Future<void> _loadBaseImage() async {
    try {
      if (widget.rawBytes != null && widget.rawBytes!.isNotEmpty) {
        final decoded = await Z30NativeCore.decodeNefRgbaAsync(widget.rawBytes!, maxDim: 1400);
        if (decoded != null) {
          _baseRgba = decoded.rgba;
          _w = decoded.width;
          _h = decoded.height;
        }
      }
      if (_baseRgba == null && widget.jpgBytes != null && widget.jpgBytes!.isNotEmpty) {
        final codec = await ui.instantiateImageCodec(widget.jpgBytes!, targetWidth: 1400);
        final frame = await codec.getNextFrame();
        final bd = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (bd != null) {
          _baseRgba = bd.buffer.asUint8List();
          _w = frame.image.width;
          _h = frame.image.height;
        }
        frame.image.dispose();
      }
      if (mounted) {
        setState(() => _loading = false);
        await _renderPreview();
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _statusMsg = '图像载入失败';
        });
      }
    }
  }

  Future<void> _selectPreset(int idx) async {
    setState(() => _selectedPreset = idx);
    final asset = _presets[idx].asset;
    if (asset == null) {
      _cubeText = null;
    } else {
      try {
        _cubeText = await rootBundle.loadString(asset);
      } catch (_) {
        _cubeText = null;
      }
    }
    await _renderPreview();
  }

  Future<void> _renderPreview() async {
    final base = _baseRgba;
    if (base == null || _w <= 0 || _h <= 0 || _rendering) return;
    _rendering = true;
    try {
      final out = await Z30NativeCore.developFilmRgbaAsync(
            base,
            _w,
            _h,
            cubeText: _cubeText,
            strength: _strength,
            exposureEv: _ev,
            tempShift: _temp,
            grainLevel: _grain,
            burnMode: _burnMode,
            seed: DateTime.now().millisecondsSinceEpoch & 0xFFFF,
          ) ??
          base;
      final c = Completer<ui.Image>();
      ui.decodeImageFromPixels(out, _w, _h, ui.PixelFormat.rgba8888, c.complete);
      final img = await c.future;
      if (!mounted) {
        img.dispose();
        return;
      }
      final prev = _previewImage;
      setState(() => _previewImage = img);
      prev?.dispose();
    } finally {
      _rendering = false;
    }
  }

  Future<void> _export() async {
    final img = _previewImage;
    if (img == null || _saving) return;
    setState(() {
      _saving = true;
      _statusMsg = '正在显影导出...';
    });
    try {
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      if (png == null) throw StateError('encode failed');
      final bytes = png.buffer.asUint8List();
      final baseName = widget.filename.replaceAll(RegExp(r'\.\w+$'), '');
      final outName = '${baseName}_FILM.PNG';
      final saved = await AndroidPlatformBridge.saveMediaToGalleryV2(outName, bytes);
      if (saved != null) {
        widget.onSaved?.call(
          LedgerRecord(
            filename: outName,
            sizeBytes: bytes.length,
            transferredAt: DateTime.now(),
            savedPath: saved.savedPath,
            contentUri: saved.contentUri,
            format: 'PNG',
          ),
        );
      }
      if (mounted) {
        setState(() {
          _saving = false;
          _statusMsg = saved != null ? '已保存至 ${saved.savedPath}' : '已渲染完成';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _statusMsg = '导出失败：$e';
        });
      }
    }
  }

  Future<void> _openSpektra() async {
    final path = widget.sourceFilePath;
    if (path == null || !File(path).existsSync()) {
      setState(() => _statusMsg = '请先保存到本地缓存后再送往 Spektra');
      return;
    }
    final res = await AndroidPlatformBridge.openInExternalRawEditor(path);
    if (!mounted) return;
    setState(() => _statusMsg = res.matchedSpektra ? '已调起安卓 Spektra 精修' : (res.launched ? '已打开系统编辑选择器' : '未找到可用的 RAW 精修应用'));
  }

  @override
  Widget build(BuildContext context) {
    final t = IosGlassTokens.of(context);
    return Scaffold(
      backgroundColor: const Color(0xFF0A0D12),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Text('极速胶片暗房', style: TextStyle(color: Colors.white, fontSize: 16)),
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          TextButton.icon(
            onPressed: _openSpektra,
            icon: const Icon(Icons.open_in_new, size: 16, color: Colors.white70),
            label: const Text('送 Spektra', style: TextStyle(color: Colors.white70, fontSize: 12)),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator(color: Colors.white70))
                : (_previewImage != null
                    ? InteractiveViewer(
                        maxScale: 3.0,
                        child: Center(child: RawImage(image: _previewImage, fit: BoxFit.contain)),
                      )
                    : Center(child: Text(_statusMsg ?? '无可用图像', style: const TextStyle(color: Colors.white60)))),
          ),
          // Preset strip
          SizedBox(
            height: 44,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              scrollDirection: Axis.horizontal,
              itemCount: _presets.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) {
                final sel = i == _selectedPreset;
                return ChoiceChip(
                  label: Text(_presets[i].name, style: const TextStyle(fontSize: 12)),
                  selected: sel,
                  selectedColor: t.accent,
                  onSelected: (_) => _selectPreset(i),
                );
              },
            ),
          ),
          // 5 clean sliders
          Container(
            color: const Color(0xFF11161F),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _slider('浓度', '${(_strength * 100).round()}%', _strength, 0, 1, (v) => _strength = v, t.accent),
                _slider('曝光', '${_ev >= 0 ? "+" : ""}${_ev.toStringAsFixed(1)} EV', _ev, -2, 2, (v) => _ev = v, t.accent),
                _slider('色温', _temp.toStringAsFixed(2), _temp, -1, 1, (v) => _temp = v, t.accent),
                _slider('颗粒', '${(_grain * 100).round()}%', _grain, 0, 1, (v) => _grain = v, t.accent),
                Row(
                  children: [
                    const SizedBox(width: 48, child: Text('烧边', style: TextStyle(color: Colors.white70, fontSize: 12))),
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        children: [
                          for (var i = 0; i < _burnLabels.length; i++)
                            ChoiceChip(
                              label: Text(_burnLabels[i], style: const TextStyle(fontSize: 11)),
                              selected: _burnMode == i,
                              visualDensity: VisualDensity.compact,
                              selectedColor: t.accent,
                              onSelected: (_) {
                                setState(() => _burnMode = i);
                                _renderPreview();
                              },
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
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
                    onPressed: _saving ? null : _export,
                    icon: const Icon(Icons.save_alt, size: 18),
                    label: Text(_saving ? '导出中...' : '显影并保存到相册', style: const TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Presets derived from spektrafilm by Andrea Volpato (CC BY-SA 4.0)',
                  style: TextStyle(color: Colors.white30, fontSize: 9.5),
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
              onChanged: (v) => setState(() => apply(v)),
              onChangeEnd: (_) => _renderPreview(),
            ),
          ),
          SizedBox(
            width: 56,
            child: Text(valText, textAlign: TextAlign.right, style: const TextStyle(color: Colors.white60, fontSize: 11)),
          ),
        ],
      ),
    );
  }
}
