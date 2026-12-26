import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/studio_state.dart';
import '../core/theme.dart';
import '../widgets/ios_liquid_glass.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/pose_painter.dart';

class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key, required this.state});
  final StudioState state;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  late final TextEditingController _ipCtrl;
  String? _error;

  // Nikon Z30 Live View real-time monitor state
  bool _liveStarting = false;
  bool _liveRunning = false;
  bool _livePausedForCmd = false;
  bool _shutterBusy = false;
  bool _afBusy = false;
  bool _showGrid = true;
  bool _showPoseOverlay = false;
  bool _showHotspotGuide = false;
  bool _isFullScreen = false;
  int _manualRotOffset = 0; // 0 / 90 / 180 / 270 user-only override (no auto-twitch)
  final ValueNotifier<Uint8List?> _liveFrameNotifier = ValueNotifier<Uint8List?>(null);
  final ValueNotifier<double> _liveFpsNotifier = ValueNotifier<double>(0);
  String? _liveError;
  int _liveEpoch = 0;

  int get _effectiveRotDeg => _manualRotOffset % 360;
  bool get _isLvPortrait => _effectiveRotDeg == 90 || _effectiveRotDeg == 270;

  Future<void> _enterFullScreen() async {
    if (_isFullScreen) return;
    setState(() => _isFullScreen = true);
    widget.state.setMonitorFullScreen(true);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  Future<void> _exitFullScreen() async {
    if (!_isFullScreen) return;
    setState(() => _isFullScreen = false);
    widget.state.setMonitorFullScreen(false);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
    ]);
  }

  @override
  void initState() {
    super.initState();
    _ipCtrl = TextEditingController(text: widget.state.cameraHost);
  }

  @override
  void dispose() {
    _liveEpoch++;
    if (_isFullScreen) {
      widget.state.setMonitorFullScreen(false);
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      unawaited(SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]));
    }
    if (_liveRunning) {
      final c = widget.state.client;
      if (c != null && c.isConnected) {
        unawaited(c.endLiveView().catchError((_) {}));
      }
    }
    _liveFrameNotifier.dispose();
    _liveFpsNotifier.dispose();
    _ipCtrl.dispose();
    super.dispose();
  }

  Future<void> _connectUsb() async {
    await _stopLiveView(silent: true);
    setState(() {
      _error = null;
      _liveError = null;
    });
    try {
      await widget.state.connectUsb();
      if (mounted && widget.state.isWifiConnected) {
        HapticFeedback.mediumImpact();
        widget.state.showToast('USB-C 有线连接已就绪（零断连）');
        Future<void>.delayed(const Duration(seconds: 2), () {
          if (mounted) widget.state.clearToast();
        });
      }
    } catch (e) {
      setState(() => _error = e.toString());
    }
  }

  Future<void> _connect() async {
    await _stopLiveView(silent: true);
    setState(() {
      _error = null;
      _liveError = null;
    });
    try {
      await widget.state.connectWifi(_ipCtrl.text);
      if (mounted && widget.state.isWifiConnected) {
        widget.state.showToast('已连接 Nikon Z30 (${widget.state.cameraHost})');
        Future<void>.delayed(const Duration(seconds: 3), () {
          if (mounted) widget.state.clearToast();
        });
      }
    } catch (e) {
      setState(() => _error = e.toString());
    }
  }

  Future<void> _disconnect() async {
    await _stopLiveView(silent: true);
    await widget.state.disconnectWifi();
  }

  Future<void> _startLiveView() async {
    final client = widget.state.client;
    if (client == null || !client.isConnected) {
      setState(() => _liveError = '请先连接相机 Wi-Fi');
      return;
    }
    if (_liveRunning || _liveStarting) return;
    setState(() {
      _liveStarting = true;
      _liveError = null;
    });
    final epoch = ++_liveEpoch;
    try {
      await client.startLiveView();
      if (!mounted || epoch != _liveEpoch) return;
      setState(() {
        _liveStarting = false;
        _liveRunning = true;
      });
      widget.state.liveViewActive = true;
      widget.state.log('已开启 Z30 实时取景 (0x9201)');
      _pumpLiveViewLoop(epoch);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _liveStarting = false;
        _liveRunning = false;
        _liveError = e.toString();
      });
      widget.state.log('开启实时取景失败：$e');
    }
  }

  Future<void> _pumpLiveViewLoop(int epoch) async {
    var framesInWindow = 0;
    var windowStart = DateTime.now();
    var consecutiveErrors = 0;

    while (mounted && _liveRunning && epoch == _liveEpoch) {
      if (_livePausedForCmd) {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        continue;
      }
      final client = widget.state.client;
      if (client == null || !client.isConnected) {
        if (mounted) {
          setState(() {
            _liveRunning = false;
            _liveError = '相机连接已断开';
          });
        }
        break;
      }
      try {
        final lv = await client.getLiveViewFrame();
        if (!mounted || !_liveRunning || epoch != _liveEpoch) break;
        if (lv != null && lv.jpeg.isNotEmpty) {
          consecutiveErrors = 0;
          framesInWindow++;
          final now = DateTime.now();
          final elapsedMs = now.difference(windowStart).inMilliseconds;
          if (elapsedMs >= 1000) {
            _liveFpsNotifier.value = framesInWindow * 1000.0 / elapsedMs;
            framesInWindow = 0;
            windowStart = now;
          }
          // Update ValueNotifier directly so only the frame widget repaints (no full ListView rebuild).
          _liveFrameNotifier.value = lv.jpeg;
          if (_liveError != null && mounted) {
            setState(() => _liveError = null);
          }
        } else {
          // Only back off briefly when the camera explicitly reports busy.
          await Future<void>.delayed(const Duration(milliseconds: 16));
        }
      } catch (e) {
        consecutiveErrors++;
        if (consecutiveErrors >= 5) {
          widget.state.liveViewActive = false;
          if (mounted) {
            setState(() {
              _liveRunning = false;
              _liveError = '实时取景中断：$e';
            });
          }
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
    }
  }

  Future<void> _stopLiveView({bool silent = false}) async {
    _liveEpoch++;
    widget.state.liveViewActive = false;
    final wasRunning = _liveRunning;
    if (_isFullScreen) {
      await _exitFullScreen();
    }
    _liveFpsNotifier.value = 0;
    if (mounted) {
      setState(() {
        _liveRunning = false;
        _liveStarting = false;
      });
    }
    if (wasRunning) {
      final client = widget.state.client;
      if (client != null && client.isConnected) {
        try {
          await client.endLiveView();
          if (!silent) widget.state.log('已关闭 Z30 实时取景 (0x9202)');
        } catch (_) {}
      }
    }
  }

  Future<void> _triggerAf() async {
    final client = widget.state.client;
    if (client == null || !client.isConnected || _afBusy || _shutterBusy) return;
    HapticFeedback.selectionClick();
    setState(() => _afBusy = true);
    _livePausedForCmd = true;
    try {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      await client.afDrive();
      widget.state.log('已执行 Wi-Fi 自动对焦 (0x90C1)');
      widget.state.showToast('对焦完成');
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (mounted) widget.state.clearToast();
      });
    } catch (e) {
      widget.state.log('自动对焦失败：$e');
      widget.state.showToast('自动对焦失败：$e', isError: true);
    } finally {
      _livePausedForCmd = false;
      if (mounted) setState(() => _afBusy = false);
    }
  }

  Future<void> _triggerShutter() async {
    final client = widget.state.client;
    if (client == null || !client.isConnected || _shutterBusy) return;
    HapticFeedback.mediumImpact();
    setState(() => _shutterBusy = true);
    final wasLive = _liveRunning;
    // Pause Live View polling so GetLiveViewImage never contends with shutter release on PTP command pipe.
    _livePausedForCmd = true;
    try {
      if (wasLive) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final lvStopped = await client.triggerShutter(af: false, liveViewActive: wasLive);
      if (wasLive && lvStopped && mounted && _liveRunning) {
        try {
          await client.startLiveView();
        } catch (_) {}
      }
      widget.state.log('已通过 Wi-Fi 触发 Z30 快门');
      widget.state.showToast('咔嚓！已遥控拍摄并写入相机 SD 卡');
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (mounted) widget.state.clearToast();
      });
    } catch (e) {
      widget.state.log('遥控快门失败：$e');
      widget.state.showToast('快门触发失败：$e', isError: true);
    } finally {
      _livePausedForCmd = false;
      if (mounted) setState(() => _shutterBusy = false);
    }
  }

  Future<void> _pickCardDir() async {
    final path = await FilePicker.platform.getDirectoryPath(dialogTitle: '选择 SD 卡根目录或备份文件夹');
    if (path != null) {
      widget.state.selectCardRoot(path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    if (isMobileIosLayout(context)) {
      return _buildMobileView(context, s);
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 20, 12, 28),
      children: [
        StaggerReveal(
          index: 0,
          child: HaloPageHeader(
            eyebrow: 'NIKON Z30 · C 1.20 · CONNECTION',
            title: '设备连接',
            subtitle: 'Windows 版主推 SD 卡读卡器直插电脑（最高速、最稳）；Wi-Fi 仅作联机监看与快捷微调（USB 有线仅 Android 支持）。',
            trailing: GlassBadge(
              label: s.nativeCore != null
                  ? (Platform.isAndroid ? 'libz30_core_api.so 已加载' : 'z30_core_api.dll 已加载')
                  : 'Pure Dart 兼容模式',
              color: s.nativeCore != null ? HaloColors.ok : HaloColors.warn,
              dot: true,
            ),
          ),
        ),
        const SizedBox(height: 20),
        // Dual compact instrument panels
        StaggerReveal(
          index: 1,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 780;
              final wifiCard = _buildWifiCard(s, stretch: wide);
              final cardPane = Platform.isAndroid ? _buildMobileHotspotGuide() : _buildSdCard(s, stretch: wide);
              if (wide) {
                return IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: wifiCard),
                      const SizedBox(width: 14),
                      Expanded(child: cardPane),
                    ],
                  ),
                );
              }
              return Column(children: [wifiCard, const SizedBox(height: 14), cardPane]);
            },
          ),
        ),
        const SizedBox(height: 20),
        // Linear-style structured environment & capabilities inspector table
        StaggerReveal(
          index: 2,
          child: LiquidGlassPanel(
            radius: 12,
            padding: EdgeInsets.zero,
            interactive: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(18, 13, 18, 11),
                  child: Row(
                    children: [
                      Text(
                        '运行环境与协议能力',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: HaloColors.ink),
                      ),
                      Spacer(),
                      Text(
                        'HALOLAB M1',
                        style: TextStyle(fontSize: 10.5, fontFamily: 'JetBrainsMono', color: HaloColors.inkMuted, letterSpacing: 0.8),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1, color: HaloColors.hairline),
                _InspectorRow(
                  icon: Icons.memory_rounded,
                  label: '核心计算引擎',
                  desc: 'CRC-32 · .cube 直编 YF4 · NEF 预览提取 · 姿势轮廓提取',
                  value: s.nativeCore != null
                      ? (Platform.isAndroid ? 'libz30_core_api.so' : 'z30_core_api.dll')
                      : 'Pure Dart',
                  color: s.nativeCore != null ? HaloColors.ok : HaloColors.warn,
                ),
                const Divider(height: 1, indent: 18, endIndent: 18, color: HaloColors.hairline),
                _InspectorRow(
                  icon: Icons.verified_user_outlined,
                  label: 'Loader 兼容版本',
                  desc: '仅更新 WL.PATCH，无需重刷常驻引导区',
                  value: s.cameraCaps?['resident_id']?.toString() ?? '0x6926a9df',
                  color: HaloColors.ink,
                ),
                const Divider(height: 1, indent: 18, endIndent: 18, color: HaloColors.hairline),
                _InspectorRow(
                  icon: Icons.wifi_rounded,
                  label: 'Wi-Fi 协议通道',
                  desc: '免驱直连 Socket，支持传图与扩展指令',
                  value: s.isWifiConnected ? '${s.cameraHost}:15740' : 'PTP/IP · 15740',
                  color: s.isWifiConnected ? HaloColors.ok : HaloColors.inkSecondary,
                ),
                const Divider(height: 1, indent: 18, endIndent: 18, color: HaloColors.hairline),
                _InspectorRow(
                  icon: Icons.extension_outlined,
                  label: '自定义指令集',
                  desc: '能力查询、扩展写入（云创/LUT/POSE.BIN）与状态校验',
                  value: '0x9F80 – 0x9F84',
                  color: HaloColors.tealBright,
                ),
                const Divider(height: 1, indent: 18, endIndent: 18, color: HaloColors.hairline),
                _InspectorRow(
                  icon: Icons.router_outlined,
                  label: '系统代理状态',
                  desc: '连接相机热点若超时，请确认代理未拦截私网段',
                  value: s.systemProxyActive ? '已开启（直连豁免）' : '未开启',
                  color: s.systemProxyActive ? HaloColors.warn : HaloColors.ok,
                ),
                const Divider(height: 1, indent: 18, endIndent: 18, color: HaloColors.hairline),
                _InspectorRow(
                  icon: Icons.list_alt_rounded,
                  label: '本地清单缓存',
                  desc: '离线工具箱可用，支持随时拉取 GitHub Release',
                  value: s.catalog != null ? 'sample-catalog.json' : '未加载',
                  color: s.catalog != null ? HaloColors.ink : HaloColors.inkMuted,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildWifiCard(StudioState s, {required bool stretch}) {
    return LiquidGlassPanel(
      highlight: s.isWifiConnected,
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: stretch ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _MiniIconBox(
                icon: s.isWifiConnected ? Icons.wifi_rounded : Icons.wifi_tethering_rounded,
                active: s.isWifiConnected,
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Wi-Fi 直连（辅助）', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: HaloColors.ink)),
                    SizedBox(height: 1),
                    Text('联机取景 · 遥控快门 · 免拔卡微调预设（慢于读卡器）',
                        style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted)),
                  ],
                ),
              ),
              GlassBadge(
                label: s.isWifiConnected ? '已连接' : '待连接',
                color: s.isWifiConnected ? HaloColors.ok : HaloColors.inkSecondary,
                dot: true,
              ),
            ],
          ),
          const SizedBox(height: 18),
          const Text(
            '相机热点 IPv4 地址',
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: HaloColors.inkSecondary),
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _ipCtrl,
            style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, color: HaloColors.ink),
            decoration: const InputDecoration(
              hintText: '192.168.1.1 或 172.16.0.1',
              prefixIcon: Icon(Icons.link_rounded, size: 16, color: HaloColors.inkMuted),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: const TextStyle(color: HaloColors.danger, fontSize: 11.5)),
          ],
          if (s.cameraCaps != null) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                color: HaloColors.surfaceSunken,
                border: Border.all(color: HaloColors.hairline),
              ),
              child: Text(
                'Tag: ${s.cameraCaps!['tag'] ?? '-'}  ·  '
                '姿势框覆盖: ${s.cameraCaps!['pose_override']}（生效: ${s.cameraCaps!['pose_active']}）',
                style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11, color: HaloColors.inkSecondary),
              ),
            ),
          ],
          if (stretch) const Spacer(),
          const SizedBox(height: 18),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              GlassButton(
                label: s.isWifiConnected ? '重新连接' : '连接相机',
                icon: Icons.link_rounded,
                primary: true,
                loading: s.wifiConnecting,
                onPressed: _connect,
              ),
              if (s.isWifiConnected)
                GlassButton(
                  label: '断开',
                  icon: Icons.link_off_rounded,
                  danger: true,
                  onPressed: _disconnect,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMobileView(BuildContext context, StudioState s) {
    final t = IosGlassTokens.of(context);
    final connected = s.isWifiConnected;
    final hasExt = s.cameraCaps != null;

    Widget buildLiveViewStack({required bool fullScreen}) => Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xFF06080D),
                borderRadius: fullScreen ? BorderRadius.zero : BorderRadius.circular(16),
              ),
            ),
            ValueListenableBuilder<Uint8List?>(
              valueListenable: _liveFrameNotifier,
              builder: (_, frame, __) {
                if (frame == null) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            connected ? Icons.center_focus_strong_rounded : Icons.wifi_tethering_rounded,
                            size: 38,
                            color: (connected ? t.accent : t.inkMuted).withValues(alpha: 0.85),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            connected
                                ? '相机已连接，点击下方「开启实时取景」即可监看与遥控拍照'
                                : '连上 Nikon_Z30 热点或插 USB-C 数据线后点击连接',
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 12.5, color: Color(0xFFB0BCCB), height: 1.45),
                          ),
                        ],
                      ),
                    ),
                  );
                }
                return RotatedBox(
                  quarterTurns: (_effectiveRotDeg ~/ 90) % 4,
                  child: Image.memory(
                    frame,
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.low,
                    gaplessPlayback: true,
                  ),
                );
              },
            ),
            if (_liveRunning && _showGrid)
              IgnorePointer(
                child: CustomPaint(painter: _LiveViewGridPainter()),
              ),
            if (_liveRunning && _showPoseOverlay && widget.state.poseOverlaySlots.isNotEmpty)
              IgnorePointer(
                child: CustomPaint(
                  painter: PoseOverlayPainter(
                    widget.state.poseOverlaySlots[
                        widget.state.poseOverlayIndex.clamp(0, widget.state.poseOverlaySlots.length - 1)],
                    strokeWidth: 1.7,
                    dashed: true,
                    verticalFraming: _isLvPortrait,
                    color: const Color(0xF0F2FEFC),
                  ),
                ),
              ),
            if (_liveRunning && _showPoseOverlay && widget.state.poseOverlaySlots.isNotEmpty)
              Positioned(
                left: 10,
                bottom: 12,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: Colors.black.withValues(alpha: 0.52),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      GestureDetector(
                        onTap: () {
                          final n = widget.state.poseOverlaySlots.length;
                          widget.state.setPoseOverlayIndex((widget.state.poseOverlayIndex - 1 + n) % n);
                        },
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(Icons.chevron_left_rounded, size: 16, color: Colors.white),
                        ),
                      ),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 112),
                        child: Text(
                          '#${(widget.state.poseOverlayIndex + 1).toString().padLeft(2, '0')} '
                          '${widget.state.poseOverlayIndex < widget.state.poseOverlayNames.length ? widget.state.poseOverlayNames[widget.state.poseOverlayIndex] : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: () {
                          final n = widget.state.poseOverlaySlots.length;
                          widget.state.setPoseOverlayIndex((widget.state.poseOverlayIndex + 1) % n);
                        },
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(Icons.chevron_right_rounded, size: 16, color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (_liveRunning)
              Positioned(
                right: 10,
                bottom: 10,
                child: IosSpringTap(
                  onTap: _shutterBusy ? null : _triggerShutter,
                  pressedScale: 0.88,
                  child: Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withValues(alpha: 0.22),
                      border: Border.all(color: Colors.white, width: 3.0),
                      boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 12)],
                    ),
                    padding: const EdgeInsets.all(5),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _shutterBusy ? t.accent : Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );

    // Manual full-screen landscape monitor mode (no auto-rotation twitch).
    if (_isFullScreen && _liveRunning) {
      return ColoredBox(
        color: Colors.black,
        child: SafeArea(
          child: Stack(
            fit: StackFit.expand,
            children: [
              buildLiveViewStack(fullScreen: true),
              Positioned(
                left: 12,
                top: 10,
                child: ValueListenableBuilder<double>(
                  valueListenable: _liveFpsNotifier,
                  builder: (_, fps, __) => IosStatusPill(
                    label: fps > 0 ? 'LIVE · ${fps.toStringAsFixed(0)} FPS' : 'LIVE',
                    color: t.ok,
                  ),
                ),
              ),
              Positioned(
                right: 12,
                top: 10,
                child: Row(
                  children: [
                    IosGlassIconButton(
                      icon: Icons.rotate_right_rounded,
                      size: 34,
                      active: _manualRotOffset != 0,
                      tooltip: '手动旋转画面',
                      onTap: () => setState(() => _manualRotOffset = (_manualRotOffset + 90) % 360),
                    ),
                    const SizedBox(width: 6),
                    IosGlassIconButton(
                      icon: Icons.accessibility_new_rounded,
                      size: 34,
                      active: _showPoseOverlay,
                      tooltip: '姿势框',
                      onTap: () => setState(() => _showPoseOverlay = !_showPoseOverlay),
                    ),
                    const SizedBox(width: 6),
                    IosGlassIconButton(
                      icon: Icons.fullscreen_exit_rounded,
                      size: 34,
                      tooltip: '退出全屏',
                      onTap: _exitFullScreen,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return ListView(
      padding: iosPageScrollPadding(context),
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      children: [
        // 1. Hero Live View Monitor Card (auto 3:2 / 2:3 with manual rotation fallback)
        IosGlassSurface(
          radius: 24,
          padding: const EdgeInsets.all(12),
          highlight: _liveRunning,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    _liveRunning ? Icons.videocam_rounded : Icons.camera_alt_outlined,
                    size: 16,
                    color: _liveRunning ? t.ok : t.accent,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      _liveRunning ? '实时取景监看' : 'Z30 无线取景器',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink),
                    ),
                  ),
                  if (_liveRunning)
                    ValueListenableBuilder<double>(
                      valueListenable: _liveFpsNotifier,
                      builder: (_, fps, __) => IosStatusPill(
                        label: fps > 0 ? '${fps.toStringAsFixed(0)} FPS' : 'LIVE',
                        color: t.ok,
                      ),
                    ),
                  if (_liveRunning) ...[
                    const SizedBox(width: 5),
                    IosGlassIconButton(
                      icon: Icons.rotate_right_rounded,
                      size: 30,
                      active: _manualRotOffset != 0,
                      tooltip: '手动旋转画面',
                      onTap: () => setState(() => _manualRotOffset = (_manualRotOffset + 90) % 360),
                    ),
                    const SizedBox(width: 5),
                    IosGlassIconButton(
                      icon: Icons.accessibility_new_rounded,
                      size: 30,
                      active: _showPoseOverlay,
                      tooltip: '姿势框参考',
                      onTap: () => setState(() => _showPoseOverlay = !_showPoseOverlay),
                    ),
                    const SizedBox(width: 5),
                    IosGlassIconButton(
                      icon: Icons.grid_3x3_rounded,
                      size: 30,
                      active: _showGrid,
                      tooltip: '三分构图线',
                      onTap: () => setState(() => _showGrid = !_showGrid),
                    ),
                    const SizedBox(width: 5),
                    IosGlassIconButton(
                      icon: Icons.fullscreen_rounded,
                      size: 30,
                      tooltip: '横屏全屏监看',
                      onTap: _enterFullScreen,
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 10),
              Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: _isLvPortrait ? 340 : 260),
                  child: AspectRatio(
                    aspectRatio: _isLvPortrait ? 2 / 3 : 3 / 2,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: buildLiveViewStack(fullScreen: false),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(Icons.lightbulb_outline_rounded, size: 13, color: t.inkMuted),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      '提示：机内「自定义菜单 → c3 待机定时器」调长或设无限制，可避免熄屏断连',
                      style: TextStyle(fontSize: 11, color: t.inkMuted),
                    ),
                  ),
                ],
              ),
              if (_liveError != null) ...[
                const SizedBox(height: 8),
                Text(_liveError!, style: TextStyle(fontSize: 12, color: t.danger)),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: IosGlassButton(
                      label: _liveRunning ? '停止实时取景' : '开启实时取景',
                      icon: _liveRunning ? Icons.stop_rounded : Icons.play_arrow_rounded,
                      primary: connected && !_liveRunning,
                      danger: _liveRunning,
                      loading: _liveStarting,
                      expanded: true,
                      onPressed: connected
                          ? (_liveRunning ? () => _stopLiveView() : _startLiveView)
                          : null,
                    ),
                  ),
                  if (connected) ...[
                    const SizedBox(width: 8),
                    IosGlassButton(
                      label: 'AF',
                      icon: Icons.center_focus_weak_rounded,
                      compact: true,
                      loading: _afBusy,
                      onPressed: _triggerAf,
                    ),
                    const SizedBox(width: 6),
                    IosGlassButton(
                      label: '快门',
                      icon: Icons.camera_rounded,
                      loading: _shutterBusy,
                      onPressed: _triggerShutter,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        // 2. Wi-Fi / USB-C OTG Connection Card
        IosGlassSurface(
          radius: 24,
          padding: const EdgeInsets.all(16),
          highlight: connected,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    s.isUsbConnected
                        ? Icons.usb_rounded
                        : (connected ? Icons.wifi_rounded : Icons.wifi_find_rounded),
                    size: 18,
                    color: connected ? t.ok : t.accent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      s.preferUsbMode ? 'USB-C 有线直连' : '相机 Wi-Fi 直连',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink),
                    ),
                  ),
                  IosStatusPill(
                    label: s.isUsbConnected
                        ? 'USB OTG'
                        : (connected ? '${s.cameraHost}:15740' : '待连接'),
                    color: connected ? t.ok : t.inkMuted,
                  ),
                ],
              ),
              if (Platform.isAndroid) ...[
                const SizedBox(height: 10),
                IosGlassSegmentedControl<bool>(
                  value: s.preferUsbMode,
                  items: const [
                    (value: false, label: 'Wi-Fi 无线', icon: Icons.wifi_rounded),
                    (value: true, label: 'USB 有线 (更稳)', icon: Icons.usb_rounded),
                  ],
                  onChanged: (useUsb) {
                    setState(() => _error = null);
                    s.setPreferUsbMode(useUsb);
                  },
                ),
              ],
              const SizedBox(height: 12),
              if (!s.preferUsbMode)
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _ipCtrl,
                        keyboardType: TextInputType.url,
                        style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 14, color: t.ink),
                        decoration: const InputDecoration(
                          hintText: '192.168.1.1',
                          prefixIcon: Icon(Icons.router_rounded, size: 17),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IosGlassChip(
                      label: '热点默认',
                      selected: _ipCtrl.text.trim() == '192.168.1.1',
                      onTap: () => setState(() => _ipCtrl.text = '192.168.1.1'),
                    ),
                  ],
                )
              else
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(11),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    color: t.glassFillSunken,
                    border: Border.all(color: t.borderBottom),
                  ),
                  child: Text(
                    s.isUsbConnected
                        ? '已通过 Type-C 有线直连：${s.usbDeviceLabel ?? "Nikon Z30"}（低延迟零断连，传图/推送/取景全功能可用）'
                        : '用支持数据传输的 Type-C 线直连手机与 Z30 机身 USB 口并开机，点击下方按钮并允许系统 USB 授权即可连接。',
                    style: TextStyle(fontSize: 12, color: t.inkSecondary, height: 1.4),
                  ),
                ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!, style: TextStyle(fontSize: 12, color: t.danger)),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: IosGlassButton(
                      label: s.preferUsbMode
                          ? (s.isUsbConnected ? '重新连接 USB' : '连接 USB 相机')
                          : (connected ? '重新连接' : '连接 Z30 相机'),
                      icon: s.preferUsbMode ? Icons.usb_rounded : Icons.link_rounded,
                      primary: !connected,
                      loading: s.wifiConnecting,
                      expanded: true,
                      onPressed: s.preferUsbMode ? _connectUsb : _connect,
                    ),
                  ),
                  if (connected) ...[
                    const SizedBox(width: 8),
                    IosGlassButton(
                      label: '断开',
                      icon: Icons.link_off_rounded,
                      danger: true,
                      onPressed: _disconnect,
                    ),
                  ],
                ],
              ),
              if (connected) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    color: (hasExt ? t.ok : t.warn).withValues(alpha: t.isLight ? 0.10 : 0.14),
                    border: Border.all(color: (hasExt ? t.ok : t.warn).withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        hasExt ? Icons.verified_rounded : Icons.info_outline_rounded,
                        size: 18,
                        color: hasExt ? t.ok : t.warn,
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          hasExt
                              ? 'HaloLab 无线写入扩展已就绪 (${s.cameraCaps!['tag'] ?? '0x9F80'})，支持秒推云创 / 姿势 / 快门音'
                              : '未检测到 0x9F80 无线写入扩展：传图与实时取景可用，推送云创需先热更 WL.PATCH',
                          style: TextStyle(fontSize: 12, height: 1.4, color: t.ink),
                        ),
                      ),
                      if (!hasExt) ...[
                        const SizedBox(width: 6),
                        IosGlassButton(
                          label: '热更',
                          compact: true,
                          onPressed: () => s.requestTabJump(3),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        // 3. Collapsible 3-step hotspot guide
        IosGlassSurface(
          radius: 22,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _showHotspotGuide = !_showHotspotGuide),
                child: Row(
                  children: [
                    Icon(Icons.help_outline_rounded, size: 17, color: t.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '户外直连 Z30 三步指南',
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: t.ink),
                      ),
                    ),
                    Icon(
                      _showHotspotGuide ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                      size: 20,
                      color: t.inkMuted,
                    ),
                  ],
                ),
              ),
              AnimatedCrossFade(
                duration: const Duration(milliseconds: 220),
                crossFadeState: _showHotspotGuide ? CrossFadeState.showSecond : CrossFadeState.showFirst,
                firstChild: const SizedBox.shrink(),
                secondChild: Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    '1. Z30 菜单打开「网络菜单 → 连接至智能设备 → Wi-Fi 连接」开启相机热点。\n'
                    '2. 手机系统设置连上 Nikon_Z30_xxxx；弹出“当前 WLAN 无互联网”时务必点「保持连接」。\n'
                    '3. 回到本页点「连接 Z30 相机」，App 会自动绑定 Wi-Fi 网卡绕过 4G/5G。',
                    style: TextStyle(fontSize: 12.5, height: 1.55, color: t.inkSecondary),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMobileHotspotGuide() {
    return LiquidGlassPanel(
      padding: const EdgeInsets.all(20),
      interactive: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const _MiniIconBox(icon: Icons.smartphone_rounded, active: true),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('户外直连 Z30 三步指南', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: HaloColors.ink)),
                    SizedBox(height: 1),
                    Text('无需数据线 · 自动绑定 Wi-Fi 网卡绕过 4G/5G',
                        style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted)),
                  ],
                ),
              ),
              const GlassBadge(label: 'Android', color: HaloColors.tealBright, dot: true),
            ],
          ),
          const SizedBox(height: 14),
          const Text(
            '1. 在 Nikon Z30 菜单打开「网络菜单 → 连接至智能设备 → Wi-Fi 连接」开启相机热点。\n'
            '2. 手机系统设置连上 Nikon_Z30_xxxx 热点；若系统提示“当前 WLAN 无互联网”，务必点「保持连接」。\n'
            '3. 回到本页点击「连接相机」（默认 192.168.1.1），App 会自动绑定 Wi-Fi 通道，随后即可秒传原图到系统相册、秒换云创、姿势框与快门声。',
            style: TextStyle(fontSize: 12.2, height: 1.6, color: HaloColors.inkSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildSdCard(StudioState s, {required bool stretch}) {
    return LiquidGlassPanel(
      highlight: s.activeCard != null,
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: stretch ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _MiniIconBox(
                icon: s.activeCard != null ? Icons.sd_card_rounded : Icons.sd_card_outlined,
                active: s.activeCard != null,
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('SD 卡工作目录（推荐）', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: HaloColors.ink)),
                    SizedBox(height: 1),
                    Text('主力通路：首刷加载器 · 热更补丁 · 大 LUT · 秒拷实况/RAW · AI 筛图',
                        style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted)),
                  ],
                ),
              ),
              GlassBadge(
                label: s.activeCard != null ? '已挂载' : '未挂载',
                color: s.activeCard != null ? HaloColors.tealBright : HaloColors.inkSecondary,
                dot: true,
              ),
            ],
          ),
          const SizedBox(height: 18),
          if (s.detectedCards.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                color: HaloColors.surfaceSunken,
                border: Border.all(color: HaloColors.hairline),
              ),
              child: const Row(
                children: [
                  Icon(Icons.info_outline_rounded, size: 15, color: HaloColors.inkMuted),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '未自动发现含 DCIM / Z30 的盘符，请插卡后刷新或手动选目录。',
                      style: TextStyle(fontSize: 12, color: HaloColors.inkSecondary),
                    ),
                  ),
                ],
              ),
            )
          else
            Column(
              children: [
                for (final card in s.detectedCards)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _CardRowTile(
                      selected: card.rootPath == s.selectedCardRoot,
                      title: card.rootPath,
                      subtitle: 'DCIM:${card.hasDcim ? '有' : '无'} · WL.PATCH:${card.hasWlPatch ? '有' : '无'}'
                          '${card.hasPendingLoaderBin ? ' · 残留 EG209020.BIN' : ''}',
                      warn: card.hasPendingLoaderBin,
                      onTap: () => s.selectCardRoot(card.rootPath),
                    ),
                  ),
              ],
            ),
          if (s.selectedCardRoot != null) ...[
            const SizedBox(height: 8),
            Text(
              s.selectedCardRoot!,
              style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, color: HaloColors.tealBright),
            ),
          ] else ...[
            const SizedBox(height: 10),
            const Text(
              '支持 FAT32 / exFAT · 写入采用临时文件校验并原子替换',
              style: TextStyle(fontSize: 11, color: HaloColors.inkMuted),
            ),
          ],
          if (stretch) const Spacer(),
          const SizedBox(height: 18),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              GlassButton(
                label: '手动选目录',
                icon: Icons.folder_open_rounded,
                primary: true,
                onPressed: _pickCardDir,
              ),
              GlassButton(
                label: '刷新盘符',
                icon: Icons.refresh_rounded,
                onPressed: s.refreshCards,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MiniIconBox extends StatelessWidget {
  const _MiniIconBox({required this.icon, required this.active});
  final IconData icon;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        color: active ? HaloColors.tealSoftBg : const Color(0xFF1F2127),
        border: Border.all(
          color: active ? HaloColors.teal.withValues(alpha: 0.45) : HaloColors.hairlineStrong,
        ),
      ),
      child: Icon(icon, size: 17, color: active ? HaloColors.tealBright : HaloColors.inkSecondary),
    );
  }
}

class _InspectorRow extends StatelessWidget {
  const _InspectorRow({
    required this.icon,
    required this.label,
    required this.desc,
    required this.value,
    required this.color,
  });

  final IconData icon;
  final String label;
  final String desc;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
      child: Row(
        children: [
          Icon(icon, size: 15, color: HaloColors.inkMuted),
          const SizedBox(width: 12),
          SizedBox(
            width: 132,
            child: Text(label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: HaloColors.ink)),
          ),
          Expanded(
            child: Text(
              desc,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: HaloColors.inkMuted),
            ),
          ),
          const SizedBox(width: 16),
          Text(
            value,
            style: TextStyle(fontSize: 12, fontFamily: 'JetBrainsMono', fontWeight: FontWeight.w500, color: color),
          ),
        ],
      ),
    );
  }
}

class _LiveViewGridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.white.withValues(alpha: 0.24)
      ..strokeWidth = 0.8;
    canvas.drawLine(Offset(size.width / 3, 0), Offset(size.width / 3, size.height), p);
    canvas.drawLine(Offset(size.width * 2 / 3, 0), Offset(size.width * 2 / 3, size.height), p);
    canvas.drawLine(Offset(0, size.height / 3), Offset(size.width, size.height / 3), p);
    canvas.drawLine(Offset(0, size.height * 2 / 3), Offset(size.width, size.height * 2 / 3), p);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _CardRowTile extends StatelessWidget {
  const _CardRowTile({
    required this.selected,
    required this.title,
    required this.subtitle,
    required this.warn,
    required this.onTap,
  });

  final bool selected;
  final String title;
  final String subtitle;
  final bool warn;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SpringPress(
      onTap: onTap,
      pressedScale: 0.985,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          color: selected ? HaloColors.tealSoftBg : HaloColors.surfaceSunken,
          border: Border.all(
            color: selected ? HaloColors.teal.withValues(alpha: 0.48) : HaloColors.hairline,
          ),
        ),
        child: Row(
          children: [
            Icon(
              selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
              color: selected ? HaloColors.tealBright : HaloColors.inkMuted,
              size: 16,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500)),
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 11, color: warn ? HaloColors.warn : HaloColors.inkMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
