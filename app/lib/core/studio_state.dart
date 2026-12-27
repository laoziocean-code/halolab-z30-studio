import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:z30_ptpip/z30_ptpip.dart';
import 'package:z30_sd_card/z30_sd_card.dart';

import 'ai_color_recipe.dart';
import 'ai_color_service.dart';
import 'android_platform.dart';
import 'native_core.dart';
import 'onnx_eye.dart';
import 'pose_codec.dart';
import 'theme.dart';

/// Shared persistent application state for HaloLab Z30 Studio.
class StudioState extends ChangeNotifier {
  StudioState() {
    _loadSettingsSync();
    nativeCore = Z30NativeCore.tryLoad();
    onnxEye = Z30OnnxEyeBridge.tryLoadAndInit();
    refreshCards();
    loadDefaultCatalog();
    if (onnxEye != null) {
      log('本地 AI 引擎已加载：${Z30OnnxEyeBridge.statusText}');
    }
  }

  Z30NativeCore? nativeCore;
  Z30OnnxEyeBridge? onnxEye;
  PtpIpClient? client;
  Map<String, dynamic>? cameraCaps;
  String cameraHost = '192.168.1.1';
  bool wifiConnecting = false;
  bool preferUsbMode = false;
  String? usbDeviceLabel;
  Timer? _keepAliveTimer;
  bool liveViewActive = false;
  bool transferBusy = false;

  void _startKeepAliveTimer() {
    _keepAliveTimer?.cancel();
    _keepAliveTimer = Timer.periodic(const Duration(seconds: 8), (_) async {
      final c = client;
      if (c == null || !c.isConnected || liveViewActive || transferBusy || c.isUsb) return;
      try {
        await c.command(PtpNikonOp.deviceReady, cmdTimeout: const Duration(seconds: 2));
      } catch (_) {}
    });
  }

  void _stopKeepAliveTimer() {
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
  }

  List<DetectedCard> detectedCards = [];
  String? selectedCardRoot;

  // Persisted directories & user preferences across restarts and tab switches
  String? lastTransferDestDir;
  String? lastCullDir;
  String? lastPreviewImagePath;
  bool keepSdOriginals = true;
  bool mobileLightMode = false;
  HaloThemePref themePref = HaloThemePref.system;

  bool resolvedIsLight(Brightness systemBrightness) => switch (themePref) {
        HaloThemePref.light => true,
        HaloThemePref.dark => false,
        HaloThemePref.system => systemBrightness == Brightness.light,
      };

  void setThemePref(HaloThemePref pref) {
    if (themePref == pref) return;
    themePref = pref;
    if (pref == HaloThemePref.light) mobileLightMode = true;
    if (pref == HaloThemePref.dark) mobileLightMode = false;
    _saveSettings();
    notifyListeners();
  }
  /// Max items to inspect during Wi-Fi transfer scan (50 / 100 / 200 / 0=all).
  int transferScanLimit = 100;
  /// When true, mobile shell hides top header and bottom floating pill bar for true full-screen Live View.
  bool monitorFullScreen = false;

  void setMonitorFullScreen(bool v) {
    if (monitorFullScreen == v) return;
    monitorFullScreen = v;
    notifyListeners();
  }

  bool get supportsLiveRead => cameraCaps?['live_read'] == true;

  // Shared 30-slot pose library synced between PoseStudioPage and LiveView overlay.
  List<List<PoseSegment>> poseOverlaySlots = const [];
  List<String> poseOverlayNames = const [];
  int poseOverlayIndex = 0;

  void updatePoseOverlayData({
    required List<List<PoseSegment>> slots,
    required List<String> names,
    int? selectedIndex,
    bool notify = true,
  }) {
    poseOverlaySlots = slots;
    poseOverlayNames = names;
    if (selectedIndex != null && slots.isNotEmpty) {
      poseOverlayIndex = selectedIndex.clamp(0, slots.length - 1);
    }
    if (notify) notifyListeners();
  }

  void setPoseOverlayIndex(int idx) {
    if (poseOverlaySlots.isEmpty) return;
    final next = idx.clamp(0, poseOverlaySlots.length - 1);
    if (next == poseOverlayIndex) return;
    poseOverlayIndex = next;
    notifyListeners();
  }

  void setTransferScanLimit(int limit) {
    if (transferScanLimit == limit) return;
    transferScanLimit = limit;
    _saveSettings();
    notifyListeners();
  }

  bool supportsExtKind(WlExtKind kind) {
    final caps = cameraCaps;
    if (caps == null) return false;
    final kinds = caps['kinds'];
    if (kinds is List) {
      return kinds.any((e) => e == kind.id || e.toString() == kind.id.toString());
    }
    // Older M1 caps JSON didn't include `kinds`: assume 1..5 supported only.
    return kind.id >= 1 && kind.id <= 5;
  }

  /// Transient tab navigation request (used by mobile dialogs e.g. jump to Firmware page).
  int? _pendingTabJump;
  int? consumePendingTabJump() {
    final v = _pendingTabJump;
    _pendingTabJump = null;
    return v;
  }

  void requestTabJump(int tabIndex) {
    _pendingTabJump = tabIndex;
    notifyListeners();
  }

  /// Transient AI color recipe passed from Darkroom Culling to Color Studio.
  AiColorRecipe? _pendingCullRecipe;
  AiColorRecipe? consumePendingCullRecipe() {
    final r = _pendingCullRecipe;
    _pendingCullRecipe = null;
    return r;
  }

  void sendRecipeToColorStudio(AiColorRecipe recipe) {
    try {
      final existing = AiColorService.loadMyRecipes()
          .where((r) => r.source != '未生成' && r.id != recipe.id)
          .toList();
      existing.insert(0, recipe);
      AiColorService.saveMyRecipes(existing);
    } catch (_) {}
    _pendingCullRecipe = recipe;
    log('已将暗房 AI 修图建议「${recipe.name}」发送至模拟相机');
    requestTabJump(4);
  }

  /// Transient floating toast banner for mobile feedback.
  String? toastMessage;
  bool toastIsError = false;
  double? toastProgress;

  void showToast(String msg, {bool isError = false, double? progress}) {
    toastMessage = msg;
    toastIsError = isError;
    toastProgress = progress;
    notifyListeners();
  }

  void clearToast() {
    if (toastMessage == null) return;
    toastMessage = null;
    toastProgress = null;
    notifyListeners();
  }

  void toggleMobileLightMode() {
    mobileLightMode = !mobileLightMode;
    _saveSettings();
    notifyListeners();
  }

  bool get supportsLiveReload => cameraCaps?['live_reload'] == true;
  bool get isUsbConnected => client?.isUsb == true && (client?.isConnected ?? false);
  String get connectionBadgeLabel => isUsbConnected ? 'USB 已连' : (isWifiConnected ? '已连 Z30' : '未连接');

  void setPreferUsbMode(bool useUsb) {
    if (preferUsbMode == useUsb) return;
    preferUsbMode = useUsb;
    notifyListeners();
  }

  /// Probes whether the connected camera supports HaloLab 0x9F80..0x9F85 wireless/USB write extension.
  /// Automatically attempts one Wi-Fi reconnect if the socket silently dropped.
  Future<String?> checkExtWriteReady() async {
    if ((client == null || !client!.isConnected) && !preferUsbMode && Platform.isAndroid) {
      try {
        await connectWifi(cameraHost);
      } catch (_) {}
    }
    final c = client;
    if (c == null || !c.isConnected) {
      return preferUsbMode
          ? '请先在「监看」页用 Type-C 数据线连接 Z30 USB 相机。'
          : '请先在「监看」页连接 Z30 相机 Wi-Fi（或切换到 USB 有线模式）。';
    }
    if (cameraCaps != null && supportsLiveReload) return null;
    try {
      cameraCaps = await c.getHaloLabCaps(cmdTimeout: const Duration(seconds: 4));
      log('扩展能力探测成功（${c.transportLabel}）：${jsonEncode(cameraCaps)}');
      notifyListeners();
      return null;
    } catch (e) {
      log('扩展能力探测未就绪：$e');
      return '已连上 Z30（${c.transportLabel}），但未检测到 HaloLab 写入扩展 (0x9F80~0x9F85)。\n\n'
          '• 传图与实时取景可正常使用；\n'
          '• 请在「更多 → 固件更新」推送新版 WL.PATCH 并重启一次相机。';
    }
  }

  Map<String, dynamic>? catalog;
  final List<String> logs = [];

  Z30CardLayout? get activeCard =>
      selectedCardRoot == null ? null : Z30CardLayout(selectedCardRoot!);

  bool get isWifiConnected => client?.isConnected ?? false;

  bool get systemProxyActive {
    final p = Platform.environment['HTTP_PROXY'] ??
        Platform.environment['HTTPS_PROXY'] ??
        Platform.environment['http_proxy'] ??
        '';
    return p.trim().isNotEmpty;
  }

  File get _settingsFile {
    if (Platform.isAndroid) {
      final base = AndroidPlatformBridge.cachedAppFilesDir ?? Directory.systemTemp.path;
      return File('$base${Platform.pathSeparator}settings.json');
    }
    final appData = Platform.environment['APPDATA'] ?? Platform.environment['HOME'] ?? '.';
    return File('$appData${Platform.pathSeparator}HaloLabZ30Studio${Platform.pathSeparator}settings.json');
  }

  void _loadSettingsSync() {
    try {
      final f = _settingsFile;
      if (!f.existsSync()) return;
      final m = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      cameraHost = (m['cameraHost'] as String?)?.trim().isNotEmpty == true
          ? (m['cameraHost'] as String).trim()
          : cameraHost;
      final savedCard = m['selectedCardRoot'] as String?;
      if (savedCard != null && Directory(savedCard).existsSync()) {
        selectedCardRoot = savedCard;
      }
      final savedDest = m['lastTransferDestDir'] as String?;
      if (savedDest != null && Directory(savedDest).existsSync()) {
        lastTransferDestDir = savedDest;
      }
      final savedCull = m['lastCullDir'] as String?;
      if (savedCull != null && Directory(savedCull).existsSync()) {
        lastCullDir = savedCull;
      }
      final savedPreview = m['lastPreviewImagePath'] as String?;
      if (savedPreview != null && File(savedPreview).existsSync()) {
        lastPreviewImagePath = savedPreview;
      }
      if (m['keepSdOriginals'] is bool) {
        keepSdOriginals = m['keepSdOriginals'] as bool;
      }
      if (m['mobileLightMode'] is bool) {
        mobileLightMode = m['mobileLightMode'] as bool;
      }
      if (m['themePref'] is String) {
        themePref = HaloThemePref.fromKey(m['themePref'] as String);
      }
      if (m['transferScanLimit'] is int) {
        const valid = {0, 50, 100, 200};
        final v = m['transferScanLimit'] as int;
        if (valid.contains(v)) transferScanLimit = v;
      }
    } catch (_) {}
  }

  void _saveSettings() {
    try {
      final f = _settingsFile;
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode({
        'cameraHost': cameraHost,
        'selectedCardRoot': selectedCardRoot,
        'lastTransferDestDir': lastTransferDestDir,
        'lastCullDir': lastCullDir,
        'lastPreviewImagePath': lastPreviewImagePath,
        'keepSdOriginals': keepSdOriginals,
        'mobileLightMode': mobileLightMode,
        'themePref': themePref.name,
        'transferScanLimit': transferScanLimit,
      }));
    } catch (_) {}
  }

  void setTransferDestDir(String path) {
    lastTransferDestDir = path;
    _saveSettings();
    notifyListeners();
  }

  void setCullDir(String path) {
    lastCullDir = path;
    _saveSettings();
    notifyListeners();
  }

  void setPreviewImagePath(String? path) {
    lastPreviewImagePath = path;
    _saveSettings();
    notifyListeners();
  }

  void setKeepSdOriginals(bool keep) {
    keepSdOriginals = keep;
    _saveSettings();
    notifyListeners();
  }

  void log(String msg) {
    final ts = DateTime.now().toIso8601String().substring(11, 19);
    logs.insert(0, '[$ts] $msg');
    if (logs.length > 200) logs.removeLast();
    notifyListeners();
  }

  void refreshCards() {
    detectedCards = Z30CardLayout.detectRemovableCards();
    if (detectedCards.isNotEmpty &&
        (selectedCardRoot == null || !Directory(selectedCardRoot!).existsSync())) {
      selectedCardRoot = detectedCards.first.rootPath;
    }
    notifyListeners();
  }

  void selectCardRoot(String path) {
    selectedCardRoot = path;
    _saveSettings();
    log('已选择 SD 卡/目录：$path');
    notifyListeners();
  }

  Future<void> connectWifi(String host) async {
    cameraHost = host.trim();
    _saveSettings();
    wifiConnecting = true;
    notifyListeners();
    try {
      await disconnectWifi();
      if (Platform.isAndroid) {
        final bound = await AndroidPlatformBridge.bindWifiNetwork();
        log(bound ? '已绑定 Android Wi-Fi 网卡通道（自动绕过蜂窝网络）' : '未检测到活跃 Wi-Fi，将尝试默认路由连接');
      }
      final c = PtpIpClient(host: cameraHost);
      await c.connect();
      await c.openSession();
      client = c;
      _startKeepAliveTimer();
      log('Wi-Fi PTP/IP 已连接：$cameraHost:15740');
      try {
        cameraCaps = await c.getHaloLabCaps();
        log('已读取 HaloLab 扩展能力：${jsonEncode(cameraCaps)}');
      } catch (e) {
        cameraCaps = null;
        log('已连相机，但 0x9F80 未就绪（可能尚未刷入 M1 补丁）：$e');
      }
    } catch (e) {
      client = null;
      cameraCaps = null;
      log('Wi-Fi 连接失败：$e');
      rethrow;
    } finally {
      wifiConnecting = false;
      notifyListeners();
    }
  }

  Future<void> connectUsb([String? deviceName]) async {
    preferUsbMode = true;
    wifiConnecting = true;
    notifyListeners();
    try {
      await disconnectWifi();
      final label = await AndroidPlatformBridge.usbConnect(deviceName);
      final c = PtpIpClient.custom(
        transportLabel: 'USB-C OTG',
        isUsb: true,
        commandHandler: (opcode, params, sendData, timeout) async {
          final r = await AndroidPlatformBridge.usbCommand(
            opcode: opcode,
            params: params,
            sendData: sendData,
            timeout: timeout,
          );
          return PtpCommandResult(r.code, r.params, r.data);
        },
        onClose: AndroidPlatformBridge.usbDisconnect,
      );
      await c.openSession();
      client = c;
      usbDeviceLabel = label;
      log('USB-C OTG PTP 已连接：$label');
      try {
        cameraCaps = await c.getHaloLabCaps();
        log('已读取 HaloLab 扩展能力（USB）：${jsonEncode(cameraCaps)}');
      } catch (e) {
        cameraCaps = null;
        log('USB 已连接，但 0x9F80 未就绪：$e');
      }
    } catch (e) {
      client = null;
      usbDeviceLabel = null;
      cameraCaps = null;
      log('USB-C OTG 连接失败：$e');
      rethrow;
    } finally {
      wifiConnecting = false;
      notifyListeners();
    }
  }

  Future<void> disconnectWifi() async {
    _stopKeepAliveTimer();
    liveViewActive = false;
    final c = client;
    client = null;
    usbDeviceLabel = null;
    cameraCaps = null;
    if (c != null) {
      final wasUsb = c.isUsb;
      await c.disconnect();
      log(wasUsb ? '已断开 USB-C OTG 连接' : '已断开 Wi-Fi PTP/IP 连接');
    }
    if (Platform.isAndroid) {
      await AndroidPlatformBridge.unbindWifiNetwork();
    }
    notifyListeners();
  }

  void loadDefaultCatalog() {
    final candidates = [
      'manifests/sample-catalog.json',
      '../manifests/sample-catalog.json',
      '${File(Platform.resolvedExecutable).parent.path}${Platform.pathSeparator}manifests${Platform.pathSeparator}sample-catalog.json',
    ];
    for (final p in candidates) {
      final f = File(p);
      if (f.existsSync()) {
        try {
          catalog = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
          log('已加载本地清单：$p');
          notifyListeners();
          return;
        } catch (_) {}
      }
    }
  }

  Future<void> fetchRemoteCatalog(String url) async {
    final resp = await AndroidPlatformBridge.smartExternalHttp(
      url: url.trim(),
      method: 'GET',
      connectTimeout: const Duration(seconds: 15),
      readTimeout: const Duration(seconds: 30),
    );
    if (resp.statusCode != 200) {
      throw HttpException('HTTP ${resp.statusCode}');
    }
    catalog = jsonDecode(resp.body) as Map<String, dynamic>;
    final viaTag = resp.via == 'cellular' ? '（通过移动数据）' : '';
    log('已从远程清单更新$viaTag：$url');
    notifyListeners();
  }
}
