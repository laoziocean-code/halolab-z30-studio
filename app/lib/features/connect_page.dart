import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:z30_ptpip/z30_ptpip.dart';

import '../core/android_platform.dart';
import '../core/studio_state.dart';
import '../core/theme.dart';
import '../widgets/camera_quick_tune_sheet.dart';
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
  late final TextEditingController _staIpCtrl;
  String? _error;

  // 5 GHz STA discovery & config editor state
  bool _showManualIp = false;
  bool _showStaConfigCard = false;
  bool _showQsPhoneCard = false;
  bool _writingStaConf = false;
  bool _writingQsPhones = false;
  late List<({TextEditingController ssid, TextEditingController psk, TextEditingController name})> _staRows;
  late List<({TextEditingController mac, TextEditingController name})> _qsRows;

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
    _staIpCtrl = TextEditingController(text: widget.state.staHost);
    _staRows = widget.state.staWifiConfigs
        .take(4)
        .map((e) => (
              ssid: TextEditingController(text: e['ssid'] ?? ''),
              psk: TextEditingController(text: e['psk'] ?? ''),
              name: TextEditingController(text: e['name'] ?? ''),
            ))
        .toList();
    if (_staRows.isEmpty) {
      _staRows.add((
        ssid: TextEditingController(),
        psk: TextEditingController(),
        name: TextEditingController(text: 'Phone5G'),
      ));
    }
    _qsRows = widget.state.qsPhones
        .take(7)
        .map((e) => (
              mac: TextEditingController(text: e['mac'] ?? ''),
              name: TextEditingController(text: e['name'] ?? ''),
            ))
        .toList();
    if (_qsRows.isEmpty) {
      _qsRows.add((
        mac: TextEditingController(),
        name: TextEditingController(text: 'Meizu21'),
      ));
    }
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
    _staIpCtrl.dispose();
    for (final r in _staRows) {
      r.ssid.dispose();
      r.psk.dispose();
      r.name.dispose();
    }
    for (final r in _qsRows) {
      r.mac.dispose();
      r.name.dispose();
    }
    super.dispose();
  }

  Future<void> _connectManual() async {
    await _stopLiveView(silent: true);
    final ip = _staIpCtrl.text.trim();
    if (ip.isEmpty) {
      setState(() => _error = '请输入相机 IP 地址');
      return;
    }
    setState(() {
      _error = null;
      _liveError = null;
    });
    try {
      if (ip == '192.168.1.1') {
        await widget.state.connectWifi(ip);
      } else {
        await widget.state.connectSta(ip);
      }
      if (mounted && widget.state.isWifiConnected) {
        HapticFeedback.mediumImpact();
        widget.state.showToast('已连接 Z30 ($ip)');
        Future<void>.delayed(const Duration(seconds: 2), () {
          if (mounted) widget.state.clearToast();
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _triggerAutoProbe() async {
    setState(() => _error = null);
    widget.state.resumeAutoConnect();
    await widget.state.probeAutoConnectOnce();
  }

  Future<void> _shutdownSta() async {
    await _stopLiveView(silent: true);
    await widget.state.shutdownAndDisconnectSta();
    if (mounted) {
      widget.state.showToast('已通知 Z30 关闭 5 GHz STA 省电');
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (mounted) widget.state.clearToast();
      });
    }
  }

  List<Map<String, String>> _collectStaRows() => _staRows
      .map((r) => {'ssid': r.ssid.text.trim(), 'psk': r.psk.text.trim(), 'name': r.name.text.trim()})
      .toList();

  List<Map<String, String>> _collectQsRows() =>
      _qsRows.map((r) => {'mac': r.mac.text.trim(), 'name': r.name.text.trim()}).toList();

  Future<void> _pushStaWifiConf() async {
    if (_writingStaConf) return;
    final items = _collectStaRows();
    widget.state.setStaWifiConfigs(items);
    final conf = widget.state.formatStaWifiConf(items);
    if (conf.isEmpty) {
      widget.state.showToast('请至少填写 1 组 Wi-Fi 名称（SSID）', isError: true);
      return;
    }
    setState(() => _writingStaConf = true);
    try {
      final err = await widget.state.checkExtWriteReady();
      if (err != null) {
        widget.state.showToast(err, isError: true);
        return;
      }
      if (!widget.state.supportsExtKind(WlExtKind.staWifiConf)) {
        widget.state.showToast('当前相机固件不支持写入 STA_WIFI.CONF (kind 8)，请先推送 v35 WL.PATCH', isError: true);
        return;
      }
      final bytes = Uint8List.fromList(utf8.encode(conf));
      await widget.state.client!.writeExtFile(WlExtKind.staWifiConf, 0, bytes);
      widget.state.log('已写入 A:\\Z30\\STA_WIFI.CONF (${bytes.length} B)');
      widget.state.showToast('已保存 STA_WIFI.CONF 到相机！请重启相机后切回尝试 5G STA 连接');
    } catch (e) {
      widget.state.showToast('写入 STA_WIFI.CONF 失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _writingStaConf = false);
      Future<void>.delayed(const Duration(seconds: 3), () {
        if (mounted) widget.state.clearToast();
      });
    }
  }

  Future<void> _pushQsPhonesTxt() async {
    if (_writingQsPhones) return;
    final items = _collectQsRows();
    widget.state.setQsPhones(items);
    String txt;
    try {
      txt = widget.state.formatQsPhonesTxt(items);
    } on FormatException catch (e) {
      widget.state.showToast(e.message, isError: true);
      return;
    }
    if (txt.isEmpty) {
      widget.state.showToast('请至少填写 1 台手机的蓝牙 MAC 地址', isError: true);
      return;
    }
    setState(() => _writingQsPhones = true);
    try {
      final err = await widget.state.checkExtWriteReady();
      if (err != null) {
        widget.state.showToast(err, isError: true);
        return;
      }
      if (!widget.state.supportsExtKind(WlExtKind.qsPhonesTxt)) {
        widget.state.showToast('当前相机固件不支持写入 PHONE.TXT (kind 9)，请先推送 v35 WL.PATCH', isError: true);
        return;
      }
      final bytes = Uint8List.fromList(utf8.encode(txt));
      await widget.state.client!.writeExtFile(WlExtKind.qsPhonesTxt, 0, bytes);
      widget.state.log('已写入 A:\\Z30\\PHONE.TXT (${bytes.length} B)');
      widget.state.showToast('已写入 PHONE.TXT 到相机 SD 卡');
    } catch (e) {
      widget.state.showToast('写入 PHONE.TXT 失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _writingQsPhones = false);
      Future<void>.delayed(const Duration(seconds: 3), () {
        if (mounted) widget.state.clearToast();
      });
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
    if (widget.state.isStaConnected) {
      final sc = widget.state.staClient;
      if (sc == null || (!sc.supportsLvJpeg && !sc.supportsLvMirror)) {
        setState(() => _liveError = '当前相机固件版本不支持 5GHz 实时取景，请先升级至 v43 WL.PATCH 后重启相机');
        widget.state.showToast('请先升级至 v43 WL.PATCH 以开启 5GHz 实时取景', isError: true);
        return;
      }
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
                Padding(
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
                Divider(height: 1, color: HaloColors.hairline),
                _InspectorRow(
                  icon: Icons.memory_rounded,
                  label: '核心计算引擎',
                  desc: 'CRC-32 · .cube 直编 YF4 · NEF 预览提取 · 姿势轮廓提取',
                  value: s.nativeCore != null
                      ? (Platform.isAndroid ? 'libz30_core_api.so' : 'z30_core_api.dll')
                      : 'Pure Dart',
                  color: s.nativeCore != null ? HaloColors.ok : HaloColors.warn,
                ),
                Divider(height: 1, indent: 18, endIndent: 18, color: HaloColors.hairline),
                _InspectorRow(
                  icon: Icons.verified_user_outlined,
                  label: 'Loader 兼容版本',
                  desc: '仅更新 WL.PATCH，无需重刷常驻引导区',
                  value: s.cameraCaps?['resident_id']?.toString() ?? '0x6926a9df',
                  color: HaloColors.ink,
                ),
                Divider(height: 1, indent: 18, endIndent: 18, color: HaloColors.hairline),
                _InspectorRow(
                  icon: Icons.wifi_rounded,
                  label: 'Wi-Fi 协议通道',
                  desc: '免驱直连 Socket，支持传图与扩展指令',
                  value: s.isWifiConnected ? '${s.cameraHost}:15740' : 'PTP/IP · 15740',
                  color: s.isWifiConnected ? HaloColors.ok : HaloColors.inkSecondary,
                ),
                Divider(height: 1, indent: 18, endIndent: 18, color: HaloColors.hairline),
                _InspectorRow(
                  icon: Icons.extension_outlined,
                  label: '自定义指令集',
                  desc: '能力查询、扩展写入（云创/LUT/POSE.BIN）与状态校验',
                  value: '0x9F80 – 0x9F84',
                  color: HaloColors.tealBright,
                ),
                Divider(height: 1, indent: 18, endIndent: 18, color: HaloColors.hairline),
                _InspectorRow(
                  icon: Icons.router_outlined,
                  label: '系统代理状态',
                  desc: '连接相机热点若超时，请确认代理未拦截私网段',
                  value: s.systemProxyActive ? '已开启（直连豁免）' : '未开启',
                  color: s.systemProxyActive ? HaloColors.warn : HaloColors.ok,
                ),
                Divider(height: 1, indent: 18, endIndent: 18, color: HaloColors.hairline),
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
              Expanded(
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
          Text(
            '相机热点 IPv4 地址',
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: HaloColors.inkSecondary),
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _ipCtrl,
            style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, color: HaloColors.ink),
            decoration: InputDecoration(
              hintText: '192.168.1.1 或 172.16.0.1',
              prefixIcon: Icon(Icons.link_rounded, size: 16, color: HaloColors.inkMuted),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(color: HaloColors.danger, fontSize: 11.5)),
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
                style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11, color: HaloColors.inkSecondary),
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

  void _showConnectionGuideSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final t = IosGlassTokens.of(ctx);
        Widget methodCard({
          required IconData icon,
          required String title,
          required String badge,
          required Color badgeColor,
          required List<String> steps,
        }) {
          return Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: t.glassFillSunken,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: t.borderBottom),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 16, color: badgeColor),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(title, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink)),
                    ),
                    IosStatusPill(label: badge, color: badgeColor, dot: false),
                  ],
                ),
                const SizedBox(height: 6),
                for (final line in steps)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Text(line, style: TextStyle(fontSize: 11.5, color: t.inkSecondary, height: 1.4)),
                  ),
              ],
            ),
          );
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: IosGlassSurface(
              radius: 26,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: t.inkMuted.withValues(alpha: 0.4),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Icon(Icons.error_outline_rounded, size: 18, color: t.accent),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Z30 连接方式与防断连教程',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: t.ink),
                          ),
                        ),
                        IosGlassIconButton(
                          icon: Icons.close_rounded,
                          size: 30,
                          onTap: () => Navigator.of(ctx).pop(),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '三种连接方式现已全部支持实时取景、传图、立即生效、姿势框与 i 键编辑：',
                      style: TextStyle(fontSize: 11.5, color: t.inkSecondary),
                    ),
                    const SizedBox(height: 12),
                    methodCard(
                      icon: Icons.bolt_rounded,
                      title: '1. 5GHz 个人热点直连（STA · 首次 5 步配网）',
                      badge: '推荐 · 极速',
                      badgeColor: t.accent,
                      steps: const [
                        '① 先打开手机个人热点（选 5 GHz 频段、WPA2-PSK），记好 Wi-Fi 名与密码。',
                        '② 先用 USB-C 有线直连，或连上相机自带 Nikon_Z30 热点（AP）接入 App。',
                        '③ 打开「5 GHz STA 热点配置」，填入热点名和密码并点「一键写入相机」保存。',
                        '④ 关闭相机电源再重新开机，让新的 Wi-Fi 配置生效。',
                        '⑤ 保持手机 5G 热点开启，开机约 3 秒返回本页点「立即连接 Z30」（或在相机回放按 i 键秒连），以后每次开机自动 5G 极速直连。',
                      ],
                    ),
                    const SizedBox(height: 8),
                    methodCard(
                      icon: Icons.usb_rounded,
                      title: '2. USB-C 有线直连',
                      badge: '最稳 · 零配网',
                      badgeColor: t.ok,
                      steps: const [
                        '• 用双头 Type-C 数据线直连手机与 Z30，打开相机电源。',
                        '• 系统弹出 USB 权限提示时点「允许」，App 自动感应秒连。',
                        '• 适合户外无热点、批量导 RAW / 大视频或给相机热更补丁。',
                      ],
                    ),
                    const SizedBox(height: 8),
                    methodCard(
                      icon: Icons.wifi_rounded,
                      title: '3. 相机自带 Wi-Fi 热点（AP）',
                      badge: '备用 · 无需热点',
                      badgeColor: t.warn,
                      steps: const [
                        '• 在 Z30 菜单开启「连接至智能设备 → Wi-Fi 连接」。',
                        '• 手机 Wi-Fi 连上 Nikon_Z30 开头热点，返回 App 自动直连。',
                      ],
                    ),
                    const SizedBox(height: 8),
                    methodCard(
                      icon: Icons.shield_outlined,
                      title: '切其他应用不断连小贴士',
                      badge: '强烈建议',
                      badgeColor: t.accent,
                      steps: const [
                        '• App 已开启常驻保活通知 + Wi-Fi 锁，切微信/相册默认不断连。',
                        '• 魅族/安卓系统若仍杀后台，请点下方按钮把本应用设为「电池无限制」，同时把相机「c3 待机定时器」调长。',
                      ],
                    ),
                    if (Platform.isAndroid) ...[
                      const SizedBox(height: 12),
                      IosGlassButton(
                        label: '一键开启「后台电池无限制」防断连',
                        icon: Icons.battery_saver_rounded,
                        primary: true,
                        expanded: true,
                        onPressed: () async {
                          Navigator.of(ctx).pop();
                          final status = await AndroidPlatformBridge.openBatteryOptimizationSettings();
                          if (!mounted) return;
                          final msg = switch (status) {
                            'already_ignored_opened_details' =>
                              '系统电池白名单已开启！已为你打开应用详情页，魅族手机请在「耗电管理」确认勾选允许后台高耗电',
                            'requested' => '已弹出电池无限制授权窗口，请选择「允许」',
                            'opened_details' => '已打开应用详情页，请在「电池 / 耗电管理」中设为无限制 / 允许后台运行',
                            _ => '无法自动跳转系统设置，请手动在手机「设置 → 应用管理 → HaloLab Z30 → 耗电管理」中允许后台运行',
                          };
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(msg), duration: const Duration(seconds: 4)),
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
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
                            s.isStaConnected
                                ? ((s.staClient?.isUsingJpegLiveView ?? false)
                                    ? '5 GHz 高速高清取景就绪 (硬件 JPEG)\n开启后机身屏熄灭，支持手机遥控 AF 与快门'
                                    : ((s.staClient?.supportsLvMirror ?? false)
                                        ? '5 GHz 同屏镜像就绪，点下方开启监看\n（机身屏幕常亮，可照常拍照与录实况）'
                                        : '当前为 5 GHz STA 模式\n更新至 v43 WL.PATCH 即可开启 5GHz 双模式取景'))
                                : (connected
                                    ? '相机已连接，点击下方「开启实时取景」即可监看与遥控拍照'
                                    : '连上 5 GHz STA 热点、Nikon_Z30 或插 USB-C 数据线后连接'),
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
            if (_liveRunning && (!s.isStaConnected || ((s.staClient?.isUsingJpegLiveView ?? false) && (s.staClient?.supportsRemoteCtrl ?? false))))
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
                    if (s.isStaConnected && s.staClient != null) ...[
                      IosGlassChip(
                        label: s.staClient!.liveViewModeHint,
                        selected: s.staClient!.autoFallbackToMirror,
                        onTap: () => setState(() {
                          s.staClient!.autoFallbackToMirror = false;
                        }),
                      ),
                      const SizedBox(width: 6),
                    ],
                    if (s.isStaConnected && s.staClient != null && !s.staClient!.isUsingJpegLiveView) ...[
                      IosGlassChip(
                        label: switch (s.staClient!.liveViewScale) {
                          3 => '极速',
                          1 => '高清',
                          _ => '流畅',
                        },
                        selected: s.staClient!.liveViewScale == 1,
                        onTap: () => setState(() {
                          final cur = s.staClient!.liveViewScale;
                          s.staClient!.liveViewScale = cur == 3 ? 2 : (cur == 2 ? 1 : 3);
                        }),
                      ),
                      const SizedBox(width: 6),
                    ],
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
        // 1. Live View Monitor Card: compact 1-row banner while disconnected so STA config & tutorial stay visible above the fold!
        if (!connected)
          IosGlassSurface(
            radius: 20,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: t.accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(Icons.videocam_outlined, size: 18, color: t.accent),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Z30 无线取景器', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink)),
                      const SizedBox(height: 1),
                      Text(
                        '连上相机后自动展开取景画面、快捷调参与遥控快门',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: t.inkSecondary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                IosStatusPill(label: '待连接', color: t.inkMuted, dot: false),
              ],
            ),
          )
        else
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
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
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
                  ],
                ),
                if (_liveRunning) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      if (s.isStaConnected && s.staClient != null) ...[
                        IosGlassChip(
                          label: s.staClient!.liveViewModeHint,
                          selected: s.staClient!.autoFallbackToMirror,
                          onTap: () => setState(() {
                            s.staClient!.autoFallbackToMirror = false;
                          }),
                        ),
                        const SizedBox(width: 6),
                      ],
                      if (s.isStaConnected && s.staClient != null && !s.staClient!.isUsingJpegLiveView) ...[
                        IosGlassChip(
                          label: switch (s.staClient!.liveViewScale) {
                            3 => '极速',
                            1 => '高清',
                            _ => '流畅',
                          },
                          selected: s.staClient!.liveViewScale == 1,
                          onTap: () => setState(() {
                            final cur = s.staClient!.liveViewScale;
                            s.staClient!.liveViewScale = cur == 3 ? 2 : (cur == 2 ? 1 : 3);
                          }),
                        ),
                      ],
                      const Spacer(),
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
                  ),
                ],
                const SizedBox(height: 10),
                Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: _isLvPortrait ? 340 : 250),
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
                if (s.isStaConnected && s.staClient != null && s.staClient!.supportsLvJpeg) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: IosGlassChip(
                          label: '高速高清 (JPEG)',
                          selected: s.staClient!.preferJpegLiveView,
                          onTap: () async {
                            if (s.staClient!.preferJpegLiveView) return;
                            final was = _liveRunning;
                            if (was) await _stopLiveView(silent: true);
                            if (!mounted) return;
                            setState(() => s.staClient!.preferJpegLiveView = true);
                            if (was) await _startLiveView();
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: IosGlassChip(
                          label: '同屏镜像 (亮屏)',
                          selected: !s.staClient!.preferJpegLiveView,
                          onTap: () async {
                            if (!s.staClient!.preferJpegLiveView) return;
                            final was = _liveRunning;
                            if (was) await _stopLiveView(silent: true);
                            if (!mounted) return;
                            setState(() => s.staClient!.preferJpegLiveView = false);
                            if (was) await _startLiveView();
                          },
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: IosGlassButton(
                        label: s.isStaConnected
                            ? ((s.staClient?.isUsingJpegLiveView ?? false)
                                ? (_liveRunning ? '停止高速取景' : '开启高速取景')
                                : (_liveRunning ? '停止同屏镜像' : '开启同屏镜像'))
                            : (_liveRunning ? '停止实时取景' : '开启实时取景'),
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
                    if (connected && (!s.isStaConnected || ((s.staClient?.isUsingJpegLiveView ?? false) && (s.staClient?.supportsRemoteCtrl ?? false)))) ...[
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
                if (connected && s.client != null && (s.staClient?.supportsParamCtrl == true || s.cameraCaps?['param_ctrl'] == true)) ...[
                  const SizedBox(height: 10),
                  HomeQuickCapsulesBar(staClient: s.client!),
                ],
              ],
            ),
          ),
        const SizedBox(height: 10),
        // 2. Minimalist Connection Bar (connected -> ultra-compact 1-row bar; disconnected -> clean 2-button card)
        if (connected)
          IosGlassSurface(
            radius: 20,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            highlight: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      s.isStaConnected
                          ? Icons.bolt_rounded
                          : (s.isUsbConnected ? Icons.usb_rounded : Icons.wifi_rounded),
                      size: 16,
                      color: t.ok,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        s.isStaConnected
                            ? '5GHz STA · ${s.staHost}'
                            : (s.isUsbConnected ? 'USB-C 已直连' : 'AP · ${s.cameraHost}'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: t.ink),
                      ),
                    ),
                    if (!hasExt) ...[
                      IosGlassButton(
                        label: '热更补丁',
                        compact: true,
                        onPressed: () => s.requestTabJump(3),
                      ),
                      const SizedBox(width: 6),
                    ],
                    if (s.isStaConnected) ...[
                      IosGlassIconButton(
                        icon: Icons.power_settings_new_rounded,
                        size: 32,
                        tooltip: '关闭相机 STA 省电并断开',
                        onTap: _shutdownSta,
                      ),
                      const SizedBox(width: 6),
                    ],
                    IosGlassIconButton(
                      icon: Icons.error_outline_rounded,
                      size: 32,
                      tooltip: '连接方式与防断连教程',
                      onTap: _showConnectionGuideSheet,
                    ),
                    const SizedBox(width: 6),
                    IosGlassButton(
                      label: '断开',
                      danger: true,
                      compact: true,
                      onPressed: _disconnect,
                    ),
                  ],
                ),
              ],
            ),
          )
        else
          IosGlassSurface(
            radius: 22,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.sensors_rounded, size: 17, color: t.accent),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        s.autoConnectStatus,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink),
                      ),
                    ),
                    IosStatusPill(
                      label: s.autoConnectPaused ? '已暂停' : '自动感应',
                      color: s.autoConnectPaused ? t.inkMuted : t.accent,
                    ),
                    const SizedBox(width: 6),
                    IosGlassIconButton(
                      icon: Icons.error_outline_rounded,
                      size: 30,
                      tooltip: '连接方式与防断连教程',
                      onTap: _showConnectionGuideSheet,
                    ),
                  ],
                ),
                if (_error != null) ...[
                  const SizedBox(height: 6),
                  Text(_error!, style: TextStyle(fontSize: 11.5, color: t.danger, height: 1.35)),
                ],
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: IosGlassButton(
                        label: s.autoConnectPaused ? '恢复直连' : '立即连接 Z30',
                        icon: Icons.radar_rounded,
                        primary: true,
                        loading: s.wifiConnecting,
                        expanded: true,
                        onPressed: _triggerAutoProbe,
                      ),
                    ),
                    if (Platform.isAndroid) ...[
                      const SizedBox(width: 8),
                      IosGlassButton(
                        label: '5G 热点',
                        icon: Icons.settings_input_antenna_rounded,
                        compact: true,
                        onPressed: AndroidPlatformBridge.openHotspotSettings,
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => _showManualIp = !_showManualIp),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('手动 IP / 首次配网', style: TextStyle(fontSize: 11.5, color: t.inkMuted)),
                      Icon(
                        _showManualIp ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                        size: 16,
                        color: t.inkMuted,
                      ),
                    ],
                  ),
                ),
                AnimatedCrossFade(
                  duration: const Duration(milliseconds: 200),
                  crossFadeState: _showManualIp ? CrossFadeState.showSecond : CrossFadeState.showFirst,
                  firstChild: const SizedBox.shrink(),
                  secondChild: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _staIpCtrl,
                            keyboardType: TextInputType.url,
                            style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13.5, color: t.ink),
                            decoration: const InputDecoration(
                              isDense: true,
                              hintText: '10.99.238.226 或 192.168.1.1',
                              prefixIcon: Icon(Icons.lan_rounded, size: 16),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IosGlassButton(
                          label: '连接',
                          compact: true,
                          loading: s.wifiConnecting,
                          onPressed: _connectManual,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 14),
        // 2b. STA_WIFI.CONF visual editor card (up to 4 networks)
        IosGlassSurface(
          radius: 22,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _showStaConfigCard = !_showStaConfigCard),
                child: Row(
                  children: [
                    Icon(Icons.wifi_password_rounded, size: 17, color: t.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '5 GHz STA 热点配置（STA_WIFI.CONF）',
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: t.ink),
                      ),
                    ),
                    Text('${_staRows.length}/4', style: TextStyle(fontSize: 11.5, color: t.inkMuted)),
                    const SizedBox(width: 4),
                    Icon(
                      _showStaConfigCard ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                      size: 20,
                      color: t.inkMuted,
                    ),
                  ],
                ),
              ),
              AnimatedCrossFade(
                duration: const Duration(milliseconds: 220),
                crossFadeState: _showStaConfigCard ? CrossFadeState.showSecond : CrossFadeState.showFirst,
                firstChild: const SizedBox.shrink(),
                secondChild: Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '受 Android 隐私限制，App 无法直接读取系统个人热点密码；点「热点设置」看一眼后在此填一次即可永久记住（最多 4 组），频段请选 5 GHz、安全模式选 WPA2-PSK。',
                        style: TextStyle(fontSize: 11.5, color: t.inkSecondary, height: 1.4),
                      ),
                      const SizedBox(height: 8),
                      for (var i = 0; i < _staRows.length; i++) ...[
                        Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            color: t.glassFillSunken,
                            border: Border.all(color: t.borderBottom),
                          ),
                          child: Column(
                            children: [
                              Row(
                                children: [
                                  Text('网络 ${i + 1}',
                                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: t.accent)),
                                  const Spacer(),
                                  if (_staRows.length > 1)
                                    GestureDetector(
                                      onTap: () {
                                        final removed = _staRows.removeAt(i);
                                        removed.ssid.dispose();
                                        removed.psk.dispose();
                                        removed.name.dispose();
                                        setState(() {});
                                      },
                                      child: Icon(Icons.delete_outline_rounded, size: 17, color: t.danger),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              TextField(
                                controller: _staRows[i].ssid,
                                style: TextStyle(fontSize: 13, color: t.ink),
                                decoration: const InputDecoration(isDense: true, hintText: 'Wi-Fi 名称 (SSID)'),
                              ),
                              const SizedBox(height: 6),
                              Row(
                                children: [
                                  Expanded(
                                    flex: 3,
                                    child: TextField(
                                      controller: _staRows[i].psk,
                                      style: TextStyle(fontSize: 13, color: t.ink),
                                      decoration: const InputDecoration(isDense: true, hintText: '密码 (PSK)'),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    flex: 2,
                                    child: TextField(
                                      controller: _staRows[i].name,
                                      style: TextStyle(fontSize: 13, color: t.ink),
                                      decoration: const InputDecoration(isDense: true, hintText: '备注'),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (_staRows.length < 4)
                            IosGlassButton(
                              label: '添加一组',
                              icon: Icons.add_rounded,
                              compact: true,
                              onPressed: () => setState(() => _staRows.add((
                                    ssid: TextEditingController(),
                                    psk: TextEditingController(),
                                    name: TextEditingController(),
                                  ))),
                            ),
                          if (Platform.isAndroid)
                            IosGlassButton(
                              label: '热点设置',
                              icon: Icons.settings_input_antenna_rounded,
                              compact: true,
                              onPressed: AndroidPlatformBridge.openHotspotSettings,
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      IosGlassButton(
                        label: '一键写入相机',
                        icon: Icons.upload_rounded,
                        primary: true,
                        expanded: true,
                        loading: _writingStaConf,
                        onPressed: _pushStaWifiConf,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        // 3. Detailed 5-step 5 GHz STA Wi-Fi tutorial card (compact above-the-fold preview + expandable full steps)
        IosGlassSurface(
          radius: 20,
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _showHotspotGuide = !_showHotspotGuide),
                child: Row(
                  children: [
                    Icon(Icons.menu_book_rounded, size: 17, color: t.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '5 GHz STA 配网与连接使用教程',
                            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink),
                          ),
                          if (!_showHotspotGuide)
                            Text(
                              '开5G热点 → 有线/相机Wi-Fi先连 → 一键推送 → 重启相机 → 5G直连',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 10.5, color: t.inkSecondary),
                            ),
                        ],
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
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final step in const [
                        ('1. 打开手机 5 GHz 热点', '先在手机系统打开「个人热点」，频段选 5 GHz、加密选 WPA2-PSK，记住 Wi-Fi 名称与密码。'),
                        ('2. 先用有线或相机 Wi-Fi 连上相机', '首次配网需先建立一次连接：用双头 USB-C 数据线直连手机，或在相机菜单打开「连接至智能设备 → Wi-Fi 连接」让手机连上 Nikon_Z30_xxxx 后点上方「立即连接 Z30」。'),
                        ('3. 填好名密并一键推送保存', '展开上方「5 GHz STA 热点配置」，填入第 1 步的手机热点 Wi-Fi 名称与密码，点击「一键写入相机」保存到 SD 卡。'),
                        ('4. 重启相机让配置生效', '关闭 Z30 电源再重新开机，新写入的 STA_WIFI.CONF 才会加载生效。'),
                        ('5. 保持 5G 热点并尝试连接', '保持手机 5 GHz 个人热点开启，相机开机约 3 秒自动连入，回到本页点「立即连接 Z30」（或在相机回放按 i 键秒连），以后每次开机即可 5G 极速直连且不影响手机 5G 上网！'),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(bottom: 7),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(step.$1, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: t.accent)),
                              const SizedBox(height: 1),
                              Text(step.$2, style: TextStyle(fontSize: 11.5, height: 1.45, color: t.inkSecondary)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        // 2c. Quick Share PHONE.TXT binding card (up to 7 phones)
        IosGlassSurface(
          radius: 20,
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _showQsPhoneCard = !_showQsPhoneCard),
                child: Row(
                  children: [
                    Icon(Icons.quick_contacts_dialer_rounded, size: 17, color: t.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Quick Share 手机绑定（PHONE.TXT）',
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: t.ink),
                      ),
                    ),
                    Text('${_qsRows.length}/7', style: TextStyle(fontSize: 11.5, color: t.inkMuted)),
                    const SizedBox(width: 4),
                    Icon(
                      _showQsPhoneCard ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                      size: 20,
                      color: t.inkMuted,
                    ),
                  ],
                ),
              ),
              AnimatedCrossFade(
                duration: const Duration(milliseconds: 220),
                crossFadeState: _showQsPhoneCard ? CrossFadeState.showSecond : CrossFadeState.showFirst,
                firstChild: const SizedBox.shrink(),
                secondChild: Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '填入手机蓝牙 MAC（格式 AA:BB:CC:DD:EE:FF）和英文/数字备注名，机内回放按 i 即可直接 Quick Share 发原图。',
                        style: TextStyle(fontSize: 11.5, color: t.inkSecondary, height: 1.4),
                      ),
                      const SizedBox(height: 8),
                      for (var i = 0; i < _qsRows.length; i++) ...[
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            children: [
                              Expanded(
                                flex: 3,
                                child: TextField(
                                  controller: _qsRows[i].mac,
                                  style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5, color: t.ink),
                                  decoration: InputDecoration(isDense: true, hintText: 'AA:BB:CC:DD:EE:FF'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                flex: 2,
                                child: TextField(
                                  controller: _qsRows[i].name,
                                  style: TextStyle(fontSize: 13, color: t.ink),
                                  decoration: const InputDecoration(isDense: true, hintText: '名称如 Meizu21'),
                                ),
                              ),
                              if (_qsRows.length > 1) ...[
                                const SizedBox(width: 4),
                                GestureDetector(
                                  onTap: () {
                                    final removed = _qsRows.removeAt(i);
                                    removed.mac.dispose();
                                    removed.name.dispose();
                                    setState(() {});
                                  },
                                  child: Icon(Icons.delete_outline_rounded, size: 17, color: t.danger),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (_qsRows.length < 7)
                            IosGlassButton(
                              label: '添加手机',
                              icon: Icons.add_rounded,
                              compact: true,
                              onPressed: () => setState(() => _qsRows.add((
                                    mac: TextEditingController(),
                                    name: TextEditingController(),
                                  ))),
                            ),
                          if (Platform.isAndroid)
                            IosGlassButton(
                              label: '蓝牙设置',
                              icon: Icons.bluetooth_rounded,
                              compact: true,
                              onPressed: AndroidPlatformBridge.openBluetoothInfoSettings,
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      IosGlassButton(
                        label: '一键写入相机',
                        icon: Icons.upload_rounded,
                        primary: true,
                        expanded: true,
                        loading: _writingQsPhones,
                        onPressed: _pushQsPhonesTxt,
                      ),
                    ],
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
              Expanded(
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
              GlassBadge(label: 'Android', color: HaloColors.tealBright, dot: true),
            ],
          ),
          const SizedBox(height: 14),
          Text(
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
              Expanded(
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
              child: Row(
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
              style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, color: HaloColors.tealBright),
            ),
          ] else ...[
            const SizedBox(height: 10),
            Text(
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
        color: active ? HaloColors.tealSoftBg : HaloColors.surfaceSunken,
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
            child: Text(label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: HaloColors.ink)),
          ),
          Expanded(
            child: Text(
              desc,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: HaloColors.inkMuted),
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
