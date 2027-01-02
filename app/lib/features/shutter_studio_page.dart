import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:z30_ptpip/z30_ptpip.dart';

import '../core/android_platform.dart';
import '../core/half_press_synth.dart';
import '../core/native_core.dart';
import '../core/studio_platform.dart';
import '../core/studio_state.dart';
import '../core/theme.dart';
import '../widgets/ios_liquid_glass.dart';
import '../widgets/liquid_glass.dart';

typedef _PlaySoundWNative = ffi.Int32 Function(ffi.Pointer<ffi.Uint8>, ffi.IntPtr, ffi.Uint32);
typedef _PlaySoundWDart = int Function(ffi.Pointer<ffi.Uint8>, int, int);

/// Zero-dependency Windows native WAV memory preview player via `winmm.dll::PlaySoundW`.
class _WinWavPlayer {
  static _PlaySoundWDart? _playSound;
  static bool _loaded = false;
  static ffi.Pointer<ffi.Uint8>? _activeBuf;

  static void _ensureInit() {
    if (_loaded) return;
    _loaded = true;
    if (!Platform.isWindows) return;
    try {
      final winmm = ffi.DynamicLibrary.open('winmm.dll');
      _playSound = winmm.lookupFunction<_PlaySoundWNative, _PlaySoundWDart>('PlaySoundW');
    } catch (_) {}
  }

  static bool playMemoryWav(Uint8List wavBytes) {
    _ensureInit();
    final fn = _playSound;
    if (fn == null || wavBytes.length < 44) return false;
    // Stop any previous async playback before freeing its buffer.
    fn(ffi.nullptr, 0, 0);
    if (_activeBuf != null) {
      calloc.free(_activeBuf!);
      _activeBuf = null;
    }
    final buf = calloc<ffi.Uint8>(wavBytes.length);
    buf.asTypedList(wavBytes.length).setAll(0, wavBytes);
    _activeBuf = buf;
    // SND_ASYNC (0x0001) | SND_MEMORY (0x0004) | SND_NODEFAULT (0x0002)
    final ok = fn(buf, 0, 0x0007) != 0;
    return ok;
  }

  static void stop() {
    if (_playSound != null) {
      _playSound!(ffi.nullptr, 0, 0);
    }
    if (_activeBuf != null) {
      calloc.free(_activeBuf!);
      _activeBuf = null;
    }
  }
}

/// Zero-dependency macOS native WAV preview player backed by `/usr/bin/afplay`.
class _MacWavPlayer {
  static Process? _proc;
  static File? _tmpFile;

  static bool playMemoryWav(Uint8List wavBytes) {
    if (!Platform.isMacOS || wavBytes.length < 44) return false;
    stop();
    try {
      final f = File(
        '${Directory.systemTemp.path}/halolab_shutter_${DateTime.now().microsecondsSinceEpoch}.wav',
      );
      f.writeAsBytesSync(wavBytes, flush: true);
      _tmpFile = f;
      Process.start('/usr/bin/afplay', [f.path]).then((p) {
        _proc = p;
        p.exitCode.whenComplete(() {
          if (identical(_proc, p)) _proc = null;
          try {
            if (f.existsSync()) f.deleteSync();
          } catch (_) {}
        });
      }).catchError((_) {});
      return true;
    } catch (_) {
      return false;
    }
  }

  static void stop() {
    final p = _proc;
    _proc = null;
    if (p != null) {
      try {
        p.kill();
      } catch (_) {}
    }
    final f = _tmpFile;
    _tmpFile = null;
    if (f != null) {
      try {
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
  }
}

class _ShutterPresetSpec {
  const _ShutterPresetSpec({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.tag,
  });

  final int id;
  final String title;
  final String subtitle;
  final String tag;
}

class ShutterStudioPage extends StatefulWidget {
  const ShutterStudioPage({super.key, required this.state});
  final StudioState state;

  @override
  State<ShutterStudioPage> createState() => _ShutterStudioPageState();
}

class _ShutterStudioPageState extends State<ShutterStudioPage> {
  static const _presets = [
    _ShutterPresetSpec(id: 0, title: '旁轴清脆 M', subtitle: '65ms 金属布帘轻响 · 街拍首选', tag: '经典'),
    _ShutterPresetSpec(id: 1, title: '单反反光板', subtitle: '155ms 饱满双段机械咔嚓', tag: '复古'),
    _ShutterPresetSpec(id: 2, title: '中画幅镜间', subtitle: '85ms 温润低频柔和触发', tag: '安静'),
    _ShutterPresetSpec(id: 3, title: '胶片过片声', subtitle: '370ms 快门 + 机械卷片棘轮', tag: '胶片'),
    _ShutterPresetSpec(id: 4, title: '极简轻触音', subtitle: '45ms 咖啡馆/探店低扰动', tag: '轻音'),
    _ShutterPresetSpec(id: 5, title: '双帘干脆回弹', subtitle: '115ms 利落双响 · 人像节奏', tag: '人像'),
  ];

  int _selectedSlot = 0; // 0 = SHUTTER.WAV, 1..4 = SHUTTER/1..4.WAV, 5 = SHUTTER/HALF.WAV
  int? _activePresetId;
  int? _activeHalfPresetId;
  String _sourceTitle = '旁轴清脆 M（内置原创）';
  Uint8List? _sourceBytes;
  AudioAnalysisResult? _analysis;

  int _startMs = 0;
  int _endMs = 65;
  int _targetSampleRate = 8000;
  bool _normalize = true;
  int _fadeOutMs = 12;

  Uint8List? _renderedWav;
  bool _busy = false;
  double _progress = 0;
  String _status = '选择内置原创机械快门预设，或拖入 WAV / MP3 / FLAC / OGG / M4A 裁剪并推送至 Z30。';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadPreset(0, autoPlay: false));
  }

  @override
  void dispose() {
    _WinWavPlayer.stop();
    _MacWavPlayer.stop();
    AndroidPlatformBridge.stopWav();
    super.dispose();
  }

  String _slotDisplayName(int slot) => slot == 0
      ? 'SHUTTER.WAV（主槽）'
      : (slot == 5 ? 'SHUTTER/HALF.WAV（半按对焦音）' : 'SHUTTER/$slot.WAV');

  Future<void> _loadHalfPreset(int presetId, {bool autoPlay = true}) async {
    final spec = HalfPressSynth.presets[presetId];
    final wav = HalfPressSynth.synthesizeWav(presetId, sampleRate: 48000);
    setState(() {
      _selectedSlot = 5;
      _targetSampleRate = 48000;
      _activePresetId = null;
      _activeHalfPresetId = presetId;
      _sourceBytes = wav;
      _sourceTitle = '${spec.title}（半按对焦音）';
      _renderedWav = wav;
      _analysis = null;
      _status = '已合成 48 kHz 半按对焦音「${spec.title}」（${wav.length} B），点击下方即可一键推送并开启！';
    });
    if (autoPlay) _playWavBytes(wav);
  }

  Future<void> _loadPreset(int presetId, {bool autoPlay = true}) async {
    final core = widget.state.nativeCore;
    if (core == null) {
      setState(() => _status = '缺少 ${StudioPlatform.coreLibraryName}，无法合成预设音频。');
      return;
    }
    final spec = _presets[presetId];
    // Synthesize 48 kHz master WAV so waveform & trimming operate at full fidelity.
    final master = core.synthShutterPresetWav(presetId, targetSampleRate: 48000);
    if (master == null) {
      setState(() => _status = '合成预设「${spec.title}」失败。');
      return;
    }
    _applyLoadedSource(
      bytes: master,
      title: '${spec.title}（内置原创）',
      presetId: presetId,
      autoPlay: autoPlay,
    );
  }

  Future<void> _importAudioFile() async {
    final res = await FilePicker.platform.pickFiles(
      dialogTitle: '选择音频文件（WAV / MP3 / FLAC / OGG / M4A）',
      type: FileType.custom,
      allowedExtensions: ['wav', 'mp3', 'flac', 'ogg', 'm4a', 'aac'],
    );
    if (res == null || res.files.single.path == null) return;
    final path = res.files.single.path!;
    final name = path.split(Platform.pathSeparator).last;
    try {
      final bytes = await File(path).readAsBytes();
      _applyLoadedSource(bytes: bytes, title: name, presetId: null, autoPlay: true);
    } catch (e) {
      setState(() => _status = '读取音频失败：$e');
    }
  }

  void _applyLoadedSource({
    required Uint8List bytes,
    required String title,
    required int? presetId,
    required bool autoPlay,
  }) {
    final core = widget.state.nativeCore;
    if (core == null) return;
    final info = core.analyzeAudio(bytes, peakBins: 160);
    if (info == null) {
      setState(() => _status = '无法解码「$title」，请确认文件为标准 WAV / MP3 / FLAC / OGG / M4A。');
      return;
    }
    setState(() {
      _sourceBytes = bytes;
      _sourceTitle = title;
      _activePresetId = presetId;
      _activeHalfPresetId = null;
      _analysis = info;
      _startMs = info.autoStartMs;
      _endMs = info.autoEndMs.clamp(info.autoStartMs + 20, info.durationMs.clamp(20, 30000));
    });
    _rerenderWav(playAfter: autoPlay);
  }

  void _rerenderWav({bool playAfter = false}) {
    final core = widget.state.nativeCore;
    final src = _sourceBytes;
    if (core == null || src == null) return;
    final wav = core.renderShutterWav(
      src,
      startMs: _startMs,
      endMs: _endMs,
      targetSampleRate: _targetSampleRate,
      normalize: _normalize,
      fadeOutMs: _fadeOutMs,
    );
    if (wav == null) {
      setState(() => _status = '音频裁剪范围无效，请拉大起止区间。');
      return;
    }
    final frames = (wav.length - 44) ~/ 2;
    final ms = (frames * 1000 / _targetSampleRate).round();
    setState(() {
      _renderedWav = wav;
      _status = '已生成标准 44B 头 $_targetSampleRate Hz 单声道 WAV：${ms}ms · ${wav.length} B（目标：${_slotDisplayName(_selectedSlot)}）。';
    });
    if (playAfter) {
      _playWavBytes(wav);
    }
  }

  void _playWavBytes(Uint8List wav) {
    if (StudioPlatform.isMobile) {
      MobilePlatformBridge.playWavMemory(wav);
    } else if (Platform.isMacOS) {
      if (!_MacWavPlayer.playMemoryWav(wav) && mounted) {
        setState(() => _status = 'macOS 试听启动失败，请确认系统自带 afplay 可用。');
      }
    } else if (!_WinWavPlayer.playMemoryWav(wav)) {
      if (mounted) setState(() => _status = '当前平台不支持原生内存 WAV 试听。');
    }
  }

  void _previewRendered() {
    final wav = _renderedWav;
    if (wav == null) return;
    _playWavBytes(wav);
  }

  Future<void> _previewSlotFromCard(int slot) async {
    final card = widget.state.activeCard;
    if (card == null) return;
    final f = File(card.shutterWavPath(slot));
    if (!f.existsSync()) return;
    final bytes = await f.readAsBytes();
    _playWavBytes(bytes);
    setState(() => _status = '正在试听 SD 卡现役音效：${_slotDisplayName(slot)}（${bytes.length} B）。');
  }

  Future<void> _writeToCard() async {
    final card = widget.state.activeCard;
    final wav = _renderedWav;
    if (card == null || wav == null) {
      setState(() => _status = '请先在「设备连接」挂载 SD 卡并准备好音频。');
      return;
    }
    setState(() => _busy = true);
    try {
      final path = card.shutterWavPath(_selectedSlot);
      await card.writeAtomic(path, wav);
      setState(() => _status = '已原子写入 $path（${wav.length} B），插卡后在相机「快门声音」菜单选用即可生效。');
      widget.state.log('写入快门音效：$path（${wav.length} B）');
      widget.state.refreshCards();
    } catch (e) {
      setState(() => _status = '写入 SD 卡失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pushWifi() async {
    final wav = _renderedWav;
    if (wav == null) {
      setState(() => _status = '请先选择或导入一段音频。');
      return;
    }
    setState(() {
      _busy = true;
      _progress = 0;
    });
    widget.state.showToast('正在检测相机无线扩展状态…', progress: 0);
    try {
      final err = await widget.state.checkExtWriteReady();
      if (err != null) {
        widget.state.clearToast();
        setState(() => _status = err);
        if (mounted && isMobileIosLayout(context)) {
          final goFw = await showIosGlassDialog(
            context,
            title: '无法无线推送快门音效',
            message: err,
            confirmLabel: widget.state.isWifiConnected ? '去固件热更' : '去连接相机',
            cancelLabel: '稍后',
          );
          if (goFw == true) {
            widget.state.requestTabJump(widget.state.isWifiConnected ? 3 : 0);
          }
        }
        return;
      }
      final client = widget.state.client!;
      await client.writeExtFile(
        WlExtKind.shutterWav,
        _selectedSlot,
        wav,
        onProgress: (sent, total) {
          final p = total > 0 ? sent / total : 0.0;
          if (mounted) setState(() => _progress = p);
          widget.state.showToast('正在推送快门音 (${(p * 100).round()}%)…', progress: p);
        },
      );
      final reloaded = await client.reloadHaloLab(WlReloadMask.sound);
      var halfEnabledMsg = '';
      if (_selectedSlot == 5) {
        try {
          final ok = await client.setCameraParam(18, 1);
          if (ok) halfEnabledMsg = '，并已自动开启机内半按对焦提示音';
        } catch (_) {}
      }
      setState(() => _status = reloaded
          ? '已保存至 ${_slotDisplayName(_selectedSlot)}（${wav.length} B）并即时生效$halfEnabledMsg（无需重启）。'
          : '已推送至 ${_slotDisplayName(_selectedSlot)}（${wav.length} B）$halfEnabledMsg。');
      widget.state.log('推送快门音效：slot $_selectedSlot（${wav.length} B，热重载=${reloaded ? "已生效" : "待重启"}）');
      widget.state.showToast(reloaded
          ? '音效已即时生效$halfEnabledMsg'
          : '音效已推送至 ${_slotDisplayName(_selectedSlot)}');
      Future<void>.delayed(const Duration(seconds: 3), () {
        if (mounted) widget.state.clearToast();
      });
    } catch (e) {
      setState(() => _status = 'Wi-Fi 推送失败：$e');
      widget.state.showToast('推送失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportLocalWav() async {
    final wav = _renderedWav;
    if (wav == null) return;
    final defaultName = _selectedSlot == 0 ? 'SHUTTER.WAV' : '$_selectedSlot.WAV';
    final outPath = await FilePicker.platform.saveFile(
      dialogTitle: '导出标准 Z30 快门 WAV',
      fileName: defaultName,
      type: FileType.custom,
      allowedExtensions: ['wav'],
    );
    if (outPath == null) return;
    await File(outPath).writeAsBytes(wav);
    setState(() => _status = '已导出至 $outPath（${wav.length} B）。');
    widget.state.log('导出快门音效：$outPath');
  }

  @override
  Widget build(BuildContext context) {
    final card = widget.state.activeCard;
    final info = _analysis;
    final totalMs = (info?.durationMs ?? 100).clamp(20, 30000);
    final selDurMs = (_endMs - _startMs).clamp(0, totalMs);
    final maxAllowedMs = _targetSampleRate <= 8000 ? 1080 : 1500;
    final willTruncate = selDurMs > maxAllowedMs;
    final outFrames = _renderedWav != null ? (_renderedWav!.length - 44) ~/ 2 : 0;
    final outMs = _targetSampleRate > 0 ? (outFrames * 1000 / _targetSampleRate).round() : 0;

    if (isMobileIosLayout(context)) {
      return _buildMobileView(
        context,
        info: info,
        totalMs: totalMs,
        selDurMs: selDurMs,
        maxAllowedMs: maxAllowedMs,
        willTruncate: willTruncate,
        outMs: outMs,
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 20, 12, 28),
      children: [
        StaggerReveal(
          index: 0,
          child: HaloPageHeader(
            eyebrow: 'SHUTTER SOUND STUDIO · 8000 HZ MONO PCM · 5 SLOTS',
            title: '快门音效工坊',
            subtitle: _status,
            trailing: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                GlassButton(
                  label: '导入音频',
                  icon: Icons.audio_file_outlined,
                  primary: true,
                  compact: true,
                  onPressed: _busy ? null : _importAudioFile,
                ),
                GlassButton(
                  label: '试听',
                  icon: Icons.play_arrow_rounded,
                  compact: true,
                  onPressed: _renderedWav == null ? null : _previewRendered,
                ),
                if (!Platform.isAndroid)
                  GlassButton(
                    label: '写 SD 卡',
                    icon: Icons.sd_card_rounded,
                    compact: true,
                    onPressed: _busy || _renderedWav == null ? null : _writeToCard,
                  ),
                GlassButton(
                  label: 'Wi-Fi 推送',
                  icon: Icons.wifi_rounded,
                  primary: Platform.isAndroid,
                  compact: true,
                  onPressed: _busy || _renderedWav == null ? null : _pushWifi,
                ),
                if (!Platform.isAndroid)
                  GlassButton(
                    label: '导出 WAV',
                    icon: Icons.save_alt_rounded,
                    compact: true,
                    onPressed: _renderedWav == null ? null : _exportLocalWav,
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
        const SizedBox(height: 14),
        StaggerReveal(
          index: 1,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final narrow = constraints.maxWidth < 760;
              final leftCol = Column(
                children: [
                  LiquidGlassPanel(
                    radius: 12,
                    padding: const EdgeInsets.all(14),
                    interactive: false,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text('内置原创机械快门（MIT）', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: HaloColors.ink)),
                            Spacer(),
                            GlassBadge(label: '6 套免版权', color: HaloColors.tealBright),
                          ],
                        ),
                        const SizedBox(height: 10),
                        GridView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: _presets.length,
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 2,
                            mainAxisSpacing: 8,
                            crossAxisSpacing: 8,
                            childAspectRatio: narrow ? 2.0 : 2.35,
                          ),
                          itemBuilder: (_, i) {
                            final p = _presets[i];
                            final sel = _activePresetId == p.id;
                            return SpringPress(
                              pressedScale: 0.97,
                              onTap: () => _loadPreset(p.id, autoPlay: true),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(8),
                                  color: sel ? HaloColors.tealSoftBg : HaloColors.surfaceSunken,
                                  border: Border.all(
                                    color: sel ? HaloColors.tealBright : HaloColors.hairline,
                                    width: sel ? 1.25 : 1.0,
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Row(
                                      children: [
                                        Icon(
                                          Icons.volume_up_rounded,
                                          size: 13,
                                          color: sel ? HaloColors.tealBright : HaloColors.inkMuted,
                                        ),
                                        const SizedBox(width: 5),
                                        Expanded(
                                          child: Text(
                                            p.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                              color: sel ? HaloColors.tealBright : HaloColors.ink,
                                            ),
                                          ),
                                        ),
                                        GlassBadge(label: p.tag, color: sel ? HaloColors.tealBright : HaloColors.inkMuted),
                                      ],
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      p.subtitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 10.5, color: HaloColors.inkMuted),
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
                  const SizedBox(height: 12),
                  LiquidGlassPanel(
                    radius: 12,
                    padding: const EdgeInsets.all(14),
                    interactive: false,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text('相机 5 槽位目标', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: HaloColors.ink)),
                            const Spacer(),
                            Text(
                              Platform.isAndroid
                                  ? (widget.state.isWifiConnected ? 'Wi-Fi 已就绪' : '点击选目标槽')
                                  : (card == null ? '未挂载 SD 卡' : 'SD 卡已就绪'),
                              style: TextStyle(
                                fontSize: 11,
                                color: (Platform.isAndroid ? widget.state.isWifiConnected : card != null)
                                    ? HaloColors.ok
                                    : HaloColors.inkMuted,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        for (var slot = 0; slot <= 4; slot++) _buildSlotRow(slot, card),
                      ],
                    ),
                  ),
                ],
              );

              final rightCol = LiquidGlassPanel(
                radius: 12,
                highlight: _renderedWav != null,
                padding: const EdgeInsets.all(16),
                interactive: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _sourceTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: HaloColors.ink),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                info == null
                                    ? '尚未载入音频'
                                    : '原音频 ${info.sampleRate} Hz · 总长 ${info.durationMs} ms · 已选 $_startMs ~ $_endMs ms（${selDurMs}ms）',
                                style: TextStyle(fontSize: 11.5, fontFamily: 'JetBrainsMono', color: HaloColors.inkMuted),
                              ),
                            ],
                          ),
                        ),
                        if (info != null) ...[
                          GlassButton(
                            label: '去静音',
                            icon: Icons.auto_fix_high_rounded,
                            compact: true,
                            onPressed: () {
                              setState(() {
                                _startMs = info.autoStartMs;
                                _endMs = info.autoEndMs.clamp(info.autoStartMs + 20, totalMs);
                              });
                              _rerenderWav(playAfter: true);
                            },
                          ),
                          const SizedBox(width: 6),
                          GlassButton(
                            label: '全长',
                            compact: true,
                            onPressed: () {
                              setState(() {
                                _startMs = 0;
                                _endMs = totalMs;
                              });
                              _rerenderWav(playAfter: false);
                            },
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 14),
                    Container(
                      height: narrow ? 130 : 170,
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: HaloColors.wellDark,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: HaloColors.hairlineStrong),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: CustomPaint(
                        size: Size.infinite,
                        painter: _WaveformPainter(
                          peaks: info?.peaks ?? const [],
                          startFrac: totalMs > 0 ? (_startMs / totalMs).clamp(0.0, 1.0) : 0.0,
                          endFrac: totalMs > 0 ? (_endMs / totalMs).clamp(0.0, 1.0) : 1.0,
                          limitFrac: totalMs > 0 ? ((_startMs + maxAllowedMs) / totalMs).clamp(0.0, 1.0) : 1.0,
                          showLimit: willTruncate,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (info != null && totalMs > 20)
                      RangeSlider(
                        values: RangeValues(
                          _startMs.toDouble().clamp(0, (totalMs - 10).toDouble()),
                          _endMs.toDouble().clamp(10, totalMs.toDouble()),
                        ),
                        min: 0,
                        max: totalMs.toDouble(),
                        activeColor: HaloColors.tealBright,
                        inactiveColor: HaloColors.hairlineStrong,
                        onChanged: (r) {
                          if (r.end - r.start < 15) return;
                          setState(() {
                            _startMs = r.start.round();
                            _endMs = r.end.round();
                          });
                        },
                        onChangeEnd: (_) => _rerenderWav(playAfter: true),
                      ),
                    if (willTruncate)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          '提示：所选区间 ${selDurMs}ms 超过固件上限 ${maxAllowedMs}ms，导出时将自动截断至 ${maxAllowedMs}ms 并柔和淡出。',
                          style: TextStyle(fontSize: 11.5, color: HaloColors.warn),
                        ),
                      ),
                    Divider(height: 20, color: HaloColors.hairline),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text('输出采样率', style: TextStyle(fontSize: 12, color: HaloColors.inkSecondary)),
                        GlassCapsule(
                          label: '8000 Hz（推荐）',
                          selected: _targetSampleRate == 8000,
                          onTap: () {
                            setState(() => _targetSampleRate = 8000);
                            _rerenderWav(playAfter: true);
                          },
                        ),
                        GlassCapsule(
                          label: '48000 Hz（旧版 v4）',
                          selected: _targetSampleRate == 48000,
                          onTap: () {
                            setState(() => _targetSampleRate = 48000);
                            _rerenderWav(playAfter: true);
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 18,
                              height: 18,
                              child: Checkbox(
                                value: _normalize,
                                activeColor: HaloColors.teal,
                                checkColor: const Color(0xFF061615),
                                side: BorderSide(color: HaloColors.hairlineStrong, width: 1.2),
                                onChanged: (v) {
                                  setState(() => _normalize = v ?? true);
                                  _rerenderWav(playAfter: true);
                                },
                              ),
                            ),
                            const SizedBox(width: 8),
                            GestureDetector(
                              onTap: () {
                                setState(() => _normalize = !_normalize);
                                _rerenderWav(playAfter: true);
                              },
                              child: Text('峰值归一化 (-1 dBFS)', style: TextStyle(fontSize: 12, color: HaloColors.inkSecondary)),
                            ),
                          ],
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('淡出', style: TextStyle(fontSize: 12, color: HaloColors.inkSecondary)),
                            SizedBox(
                              width: 110,
                              child: Slider(
                                value: _fadeOutMs.toDouble(),
                                min: 0,
                                max: 80,
                                divisions: 16,
                                onChanged: (v) => setState(() => _fadeOutMs = v.round()),
                                onChangeEnd: (_) => _rerenderWav(playAfter: true),
                              ),
                            ),
                            Text(
                              '${_fadeOutMs}ms',
                              style: TextStyle(fontSize: 11.5, fontFamily: 'JetBrainsMono', color: HaloColors.ink),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: HaloColors.surfaceSunken,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: HaloColors.hairline),
                      ),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          GlassBadge(
                            label: '目标：${_slotDisplayName(_selectedSlot)}',
                            color: HaloColors.tealBright,
                            dot: true,
                          ),
                          GlassBadge(label: '$_targetSampleRate Hz · 16-bit Mono', color: HaloColors.inkSecondary),
                          GlassBadge(label: '${outMs}ms · ${_renderedWav?.length ?? 0} B', color: HaloColors.ok),
                          GlassBadge(label: '44B 标准头合规', color: HaloColors.ok),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '机内启用提示：在 Z30 开启原厂「静音拍摄」，并在「自定义菜单 → 快门声音」选择对应槽位即可在按快门时播放（支持 25%~200% 机内音量调节）。',
                      style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted, height: 1.5),
                    ),
                  ],
                ),
              );

              if (narrow) {
                return Column(children: [rightCol, const SizedBox(height: 12), leftCol]);
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 5, child: leftCol),
                  const SizedBox(width: 14),
                  Expanded(flex: 6, child: rightCol),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildSlotRow(int slot, dynamic card) {
    final selected = _selectedSlot == slot;
    final path = card?.shutterWavPath(slot) as String?;
    final file = path != null ? File(path) : null;
    final exists = file?.existsSync() ?? false;
    final bytes = exists ? file!.lengthSync() : 0;

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: SpringPress(
        pressedScale: 0.985,
        onTap: () => setState(() => _selectedSlot = slot),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: selected ? HaloColors.tealSoftBg : HaloColors.surfaceSunken,
            border: Border.all(
              color: selected ? HaloColors.tealBright : HaloColors.hairline,
              width: selected ? 1.2 : 1.0,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: exists ? HaloColors.ok : HaloColors.inkMuted,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _slotDisplayName(slot),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: selected ? HaloColors.tealBright : HaloColors.ink,
                      ),
                    ),
                    Text(
                      exists ? '卡内已有 · ${(bytes / 1024).toStringAsFixed(1)} KB' : '槽位空',
                      style: TextStyle(fontSize: 10.5, fontFamily: 'JetBrainsMono', color: HaloColors.inkMuted),
                    ),
                  ],
                ),
              ),
              if (exists)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: '试听 SD 卡现有音效',
                  icon: Icon(Icons.play_circle_outline_rounded, size: 18, color: HaloColors.tealBright),
                  onPressed: () => _previewSlotFromCard(slot),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileView(
    BuildContext context, {
    required AudioAnalysisResult? info,
    required int totalMs,
    required int selDurMs,
    required int maxAllowedMs,
    required bool willTruncate,
    required int outMs,
  }) {
    final t = IosGlassTokens.of(context);
    return ListView(
      padding: iosPageScrollPadding(context),
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      children: [
        // 1. Hero Waveform & Trim Card
        IosGlassSurface(
          radius: 24,
          padding: const EdgeInsets.all(14),
          highlight: _renderedWav != null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _sourceTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${outMs}ms · ${_renderedWav?.length ?? 0} B · $_targetSampleRate Hz',
                          style: TextStyle(fontSize: 11.5, fontFamily: 'JetBrainsMono', color: t.inkSecondary),
                        ),
                      ],
                    ),
                  ),
                  IosGlassIconButton(
                    icon: Icons.play_arrow_rounded,
                    active: true,
                    tooltip: '试听',
                    onTap: _renderedWav == null ? null : _previewRendered,
                  ),
                  const SizedBox(width: 6),
                  IosGlassIconButton(
                    icon: Icons.audio_file_outlined,
                    tooltip: '导入本地音频',
                    onTap: _busy ? null : _importAudioFile,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                height: 120,
                width: double.infinity,
                decoration: BoxDecoration(
                  color: const Color(0xFF070A10),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: t.borderTop),
                ),
                clipBehavior: Clip.antiAlias,
                child: CustomPaint(
                  size: Size.infinite,
                  painter: _WaveformPainter(
                    peaks: info?.peaks ?? const [],
                    startFrac: totalMs > 0 ? (_startMs / totalMs).clamp(0.0, 1.0) : 0.0,
                    endFrac: totalMs > 0 ? (_endMs / totalMs).clamp(0.0, 1.0) : 1.0,
                    limitFrac: totalMs > 0 ? ((_startMs + maxAllowedMs) / totalMs).clamp(0.0, 1.0) : 1.0,
                    showLimit: willTruncate,
                  ),
                ),
              ),
              if (info != null && totalMs > 20) ...[
                const SizedBox(height: 4),
                RangeSlider(
                  values: RangeValues(
                    _startMs.toDouble().clamp(0, (totalMs - 10).toDouble()),
                    _endMs.toDouble().clamp(10, totalMs.toDouble()),
                  ),
                  min: 0,
                  max: totalMs.toDouble(),
                  activeColor: t.accent,
                  inactiveColor: t.borderBottom,
                  onChanged: (r) {
                    if (r.end - r.start < 15) return;
                    setState(() {
                      _startMs = r.start.round();
                      _endMs = r.end.round();
                    });
                  },
                  onChangeEnd: (_) => _rerenderWav(playAfter: true),
                ),
                Row(
                  children: [
                    IosGlassChip(
                      label: '智能去静音',
                      icon: Icons.auto_fix_high_rounded,
                      selected: false,
                      onTap: () {
                        setState(() {
                          _startMs = info.autoStartMs;
                          _endMs = info.autoEndMs.clamp(info.autoStartMs + 20, totalMs);
                        });
                        _rerenderWav(playAfter: true);
                      },
                    ),
                    const SizedBox(width: 6),
                    IosGlassChip(
                      label: '8000Hz',
                      selected: _targetSampleRate == 8000,
                      onTap: () {
                        setState(() => _targetSampleRate = 8000);
                        _rerenderWav(playAfter: true);
                      },
                    ),
                    const SizedBox(width: 6),
                    IosGlassChip(
                      label: '48000Hz',
                      selected: _targetSampleRate == 48000,
                      onTap: () {
                        setState(() => _targetSampleRate = 48000);
                        _rerenderWav(playAfter: true);
                      },
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),

        // 2. Built-in 6 Mechanical Shutter Presets
        IosGlassSurface(
          radius: 24,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('内置原创机械快门（点击即试听）', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink)),
              const SizedBox(height: 10),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: _presets.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 2.1,
                ),
                itemBuilder: (_, i) {
                  final p = _presets[i];
                  final sel = _activePresetId == p.id;
                  return IosSpringTap(
                    pressedScale: 0.95,
                    onTap: () => _loadPreset(p.id, autoPlay: true),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        color: sel ? t.accentBg : t.glassFillSunken,
                        border: Border.all(
                          color: sel ? t.accent : t.borderBottom,
                          width: sel ? 1.5 : 1.0,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.volume_up_rounded, size: 14, color: sel ? t.accent : t.inkMuted),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  p.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: sel ? t.accent : t.ink,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            p.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 10.5, color: t.inkSecondary),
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
        const SizedBox(height: 14),

        // 2b. Classic Camera Half-Press AF Confirmation Sounds (6 presets -> SHUTTER/HALF.WAV)
        IosGlassSurface(
          radius: 24,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '经典相机半按对焦音（6 款 · 点即试听）',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink),
                    ),
                  ),
                  IosStatusPill(label: 'HALF.WAV', color: t.accent, dot: false),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '食用方法：推入 HALF.WAV 并开启后，在拍照模式（AF-S/AF-C）且关闭机内「静音摄影」时，物理半按快门合焦即响。',
                style: TextStyle(fontSize: 11, color: t.inkSecondary, height: 1.35),
              ),
              const SizedBox(height: 10),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: HalfPressSynth.presets.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 2.1,
                ),
                itemBuilder: (_, i) {
                  final p = HalfPressSynth.presets[i];
                  final sel = _activeHalfPresetId == p.id;
                  return IosSpringTap(
                    pressedScale: 0.95,
                    onTap: () => _loadHalfPreset(p.id, autoPlay: true),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        color: sel ? t.accentBg : t.glassFillSunken,
                        border: Border.all(
                          color: sel ? t.accent : t.borderBottom,
                          width: sel ? 1.5 : 1.0,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.center_focus_strong_rounded, size: 14, color: sel ? t.accent : t.inkMuted),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  p.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: sel ? t.accent : t.ink,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            p.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 10.5, color: t.inkSecondary),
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
        const SizedBox(height: 14),

        // 3. Slot Selector & Push Action
        IosGlassSurface(
          radius: 24,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('目标槽位：${_slotDisplayName(_selectedSlot)}', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
              const SizedBox(height: 10),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (var slot = 0; slot <= 5; slot++)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: IosGlassChip(
                          label: slot == 0 ? '主槽 SHUTTER' : (slot == 5 ? '半按 HALF.WAV' : '槽位 $slot'),
                          selected: _selectedSlot == slot,
                          onTap: () => setState(() => _selectedSlot = slot),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              IosGlassButton(
                label: _selectedSlot == 5
                    ? '一键推送到 HALF.WAV 并开启半按音'
                    : '推送到${_selectedSlot == 0 ? '主槽' : '槽位 $_selectedSlot'}（三端通用）',
                icon: Icons.bolt_rounded,
                primary: true,
                loading: _busy,
                expanded: true,
                onPressed: _busy || _renderedWav == null ? null : _pushWifi,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _WaveformPainter extends CustomPainter {
  _WaveformPainter({
    required this.peaks,
    required this.startFrac,
    required this.endFrac,
    required this.limitFrac,
    required this.showLimit,
  });

  final List<double> peaks;
  final double startFrac;
  final double endFrac;
  final double limitFrac;
  final bool showLimit;

  @override
  void paint(Canvas canvas, Size size) {
    final midY = size.height * 0.5;
    // Center axis hairline
    canvas.drawLine(
      Offset(0, midY),
      Offset(size.width, midY),
      Paint()..color = HaloColors.hairline..strokeWidth = 1,
    );

    if (peaks.isEmpty) return;

    final sx = size.width * startFrac;
    final ex = size.width * endFrac;
    // Highlighted active trim window
    canvas.drawRect(
      Rect.fromLTRB(sx, 0, ex, size.height),
      Paint()..color = HaloColors.teal.withValues(alpha: 0.12),
    );

    final barW = size.width / peaks.length;
    final activePaint = Paint()
      ..color = HaloColors.tealBright
      ..strokeWidth = (barW * 0.62).clamp(1.2, 4.0)
      ..strokeCap = StrokeCap.round;
    final mutedPaint = Paint()
      ..color = HaloColors.inkMuted.withValues(alpha: 0.35)
      ..strokeWidth = (barW * 0.62).clamp(1.2, 4.0)
      ..strokeCap = StrokeCap.round;

    for (var i = 0; i < peaks.length; i++) {
      final frac = (i + 0.5) / peaks.length;
      final x = frac * size.width;
      final h = (peaks[i].clamp(0.02, 1.0)) * (size.height * 0.42);
      final inside = frac >= startFrac && frac <= endFrac;
      canvas.drawLine(Offset(x, midY - h), Offset(x, midY + h), inside ? activePaint : mutedPaint);
    }

    // Start & end markers
    final marker = Paint()..color = HaloColors.tealBright..strokeWidth = 1.6;
    canvas.drawLine(Offset(sx, 0), Offset(sx, size.height), marker);
    canvas.drawLine(Offset(ex, 0), Offset(ex, size.height), marker);

    // Firmware duration limit red marker if selection exceeds cap
    if (showLimit && limitFrac < endFrac) {
      final lx = size.width * limitFrac;
      canvas.drawLine(
        Offset(lx, 0),
        Offset(lx, size.height),
        Paint()..color = HaloColors.danger..strokeWidth = 1.6,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _WaveformPainter old) =>
      old.peaks != peaks ||
      old.startFrac != startFrac ||
      old.endFrac != endFrac ||
      old.limitFrac != limitFrac ||
      old.showLimit != showLimit;
}
