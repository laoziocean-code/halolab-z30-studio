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
import 'studio_platform.dart';
import 'theme.dart';
import 'transfer_models.dart';
import 'transfer_queue.dart';

/// Shared persistent application state for HaloLab Z30 Studio.
class StudioState extends ChangeNotifier {
  StudioState() {
    _loadSettingsSync();
    nativeCore = Z30NativeCore.tryLoad();
    onnxEye = Z30OnnxEyeBridge.tryLoadAndInit();
    final appDir = AndroidPlatformBridge.cachedAppFilesDir;
    if (appDir != null && appDir.isNotEmpty) {
      unawaited(transferQueue.bindLedgerFile(File('$appDir/transfer_history.json')));
    }
    refreshCards();
    loadDefaultCatalog();
    if (onnxEye != null) {
      log('本地 AI 引擎已加载：${Z30OnnxEyeBridge.statusText}');
    }
    if (Platform.isAndroid) {
      unawaited(startAutoConnect());
    }
  }

  Z30NativeCore? nativeCore;
  Z30OnnxEyeBridge? onnxEye;
  PtpIpClient? client;
  StaTcpClient? staClient;
  Map<String, dynamic>? cameraCaps;
  String cameraHost = '192.168.1.1';
  String staHost = '';
  bool wifiConnecting = false;
  bool preferUsbMode = false;
  String connectionMode = 'sta'; // 'sta' | 'usb' | 'ap'
  String? usbDeviceLabel;
  List<Map<String, String>> staWifiConfigs = [];
  List<Map<String, String>> qsPhones = [];
  bool autoConnectPaused = false;
  String autoConnectStatus = '正在自动感应 Z30（USB / 5GHz 热点 / AP）...';
  RawDatagramSocket? _beaconSock;
  Timer? _autoScanTimer;
  bool _autoProbeBusy = false;
  int _autoScanTick = 0;
  String? _lastPromptedUsbDev;
  Timer? _keepAliveTimer;

  @override
  void dispose() {
    _stopAutoConnect();
    _stopKeepAliveTimer();
    transferQueue.dispose();
    super.dispose();
  }
  bool liveViewActive = false;
  bool transferBusy = false;

  void _startKeepAliveTimer() {
    _keepAliveTimer?.cancel();
    _keepAliveTimer = Timer.periodic(const Duration(seconds: 8), (_) async {
      final c = client;
      if (c == null || !c.isConnected || liveViewActive || transferBusy || c.isUsb || isStaConnected) return;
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
  String? spektraInstallDir;
  String? portraitModelsDir;
  /// Desktop shell mode: false = 通用摄影师模式 (default), true = Nikon Z30 专属模式.
  bool desktopZ30Mode = false;
  AiColorConfig aiConfig = AiColorConfig();
  bool keepSdOriginals = true;
  bool mobileLightMode = false;
  bool forcedWhiteStatusBar = false;
  HaloThemePref themePref = HaloThemePref.system;
  HaloAccentPref accentPref = HaloAccentPref.teal;
  final TransferQueue transferQueue = TransferQueue(ledger: TransferLedger());

  void setAccentPref(HaloAccentPref pref) {
    if (accentPref == pref) return;
    accentPref = pref;
    HaloColors.accentPref = pref;
    _saveSettings();
    notifyListeners();
  }

  void setForcedWhiteStatusBar(bool v) {
    if (forcedWhiteStatusBar == v) return;
    forcedWhiteStatusBar = v;
    notifyListeners();
  }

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

  /// Transient photo queue passed from Transfer / Darkroom Culling to Film Develop (page index 8).
  List<String> _pendingFilmDevelopPaths = const [];
  List<String> consumePendingFilmDevelopPaths() {
    if (_pendingFilmDevelopPaths.isEmpty) return const [];
    final out = _pendingFilmDevelopPaths;
    _pendingFilmDevelopPaths = const [];
    return out;
  }

  void sendPhotosToFilmDevelop(List<String> paths) {
    final clean = paths.where((p) => p.trim().isNotEmpty).toList();
    if (clean.isEmpty) return;
    _pendingFilmDevelopPaths = clean;
    log('已发送 ${clean.length} 张照片至胶片冲印');
    requestTabJump(8);
  }

  /// Transient photo queue passed from Transfer / Darkroom Culling to Portrait Darkroom (page index 9).
  List<String> _pendingPortraitDarkroomPaths = const [];
  List<String> consumePendingPortraitDarkroomPaths() {
    if (_pendingPortraitDarkroomPaths.isEmpty) return const [];
    final out = _pendingPortraitDarkroomPaths;
    _pendingPortraitDarkroomPaths = const [];
    return out;
  }

  void sendPhotosToPortraitDarkroom(List<String> paths) {
    if (!StudioPlatform.supportsPortraitEngine) return;
    final clean = paths.where((p) => p.trim().isNotEmpty).toList();
    if (clean.isEmpty) return;
    _pendingPortraitDarkroomPaths = clean;
    log('已发送 ${clean.length} 张照片至人像暗房');
    requestTabJump(9);
  }

  /// Smart-object-like link table: normalized color source path -> active handoff TIFF path in Portrait Darkroom.
  final Map<String, String> _colorToPortraitLinks = {};

  String _normHandoffKey(String path) => path.toLowerCase().replaceAll('\\', '/');

  String? linkedPortraitPathFor(String colorSourcePath) =>
      _colorToPortraitLinks[_normHandoffKey(colorSourcePath)];

  void registerPortraitLink(String colorSourcePath, String portraitPath) {
    if (colorSourcePath.trim().isEmpty || portraitPath.trim().isEmpty) return;
    _colorToPortraitLinks[_normHandoffKey(colorSourcePath)] = portraitPath;
    notifyListeners();
  }

  /// Pending base-image swaps sent from Color Grading back to Portrait Darkroom while preserving portrait edits.
  List<({String sourcePath, String oldPath, String newPath})> _pendingPortraitBaseUpdates = const [];

  List<({String sourcePath, String oldPath, String newPath})> consumePendingPortraitBaseUpdates() {
    if (_pendingPortraitBaseUpdates.isEmpty) return const [];
    final out = _pendingPortraitBaseUpdates;
    _pendingPortraitBaseUpdates = const [];
    return out;
  }

  void syncUpdatedBaseToPortraitDarkroom({
    required String sourcePath,
    required String oldPath,
    required String newPath,
  }) {
    if (!StudioPlatform.supportsPortraitEngine) return;
    _colorToPortraitLinks[_normHandoffKey(sourcePath)] = newPath;
    _pendingPortraitBaseUpdates = [
      ..._pendingPortraitBaseUpdates,
      (sourcePath: sourcePath, oldPath: oldPath, newPath: newPath),
    ];
    log('已同步更新色彩底图至人像暗房（保留人像精修参数）');
    requestTabJump(9);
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
  bool get isStaConnected => staClient?.isConnected == true && (client?.isConnected ?? false);
  bool get isUsbConnected => client?.isUsb == true && (client?.isConnected ?? false);
  String get connectionBadgeLabel =>
      isStaConnected ? '5GHz STA' : (isUsbConnected ? 'USB 已连' : (isWifiConnected ? '已连 Z30' : '未连接'));

  void setConnectionMode(String mode) {
    if (mode != 'sta' && mode != 'usb' && mode != 'ap') return;
    if (connectionMode == mode) return;
    connectionMode = mode;
    preferUsbMode = mode == 'usb';
    _saveSettings();
    notifyListeners();
  }

  void setPreferUsbMode(bool useUsb) {
    setConnectionMode(useUsb ? 'usb' : 'ap');
  }

  /// Probes whether the connected camera supports HaloLab 0x9F80..0x9F85 wireless/USB write extension.
  /// Automatically attempts one reconnect in the active mode if the socket silently dropped.
  Future<String?> checkExtWriteReady() async {
    if ((client == null || !client!.isConnected) && Platform.isAndroid) {
      if (connectionMode == 'sta' && staHost.trim().isNotEmpty) {
        try {
          await connectSta(staHost);
        } catch (_) {}
      } else if (connectionMode == 'ap' && !preferUsbMode) {
        try {
          await connectWifi(cameraHost);
        } catch (_) {}
      }
    }
    final c = client;
    if (c == null || !c.isConnected) {
      if (connectionMode == 'sta') {
        return '请先在「监看」页搜索并连接 5 GHz STA 相机（或切换 USB-C / AP 模式）。';
      }
      return preferUsbMode
          ? '请先在「监看」页用 Type-C 数据线连接 Z30 USB 相机。'
          : '请先在「监看」页连接 Z30 相机 AP Wi-Fi（或切换到 5 GHz STA / USB 有线模式）。';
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
    final sep = Platform.pathSeparator;
    return File('${StudioPlatform.appSupportDir}${sep}settings.json');
  }

  Future<String> buildDiagnosticsReport() => StudioPlatform.buildDiagnosticsReport(
        recentLogs: logs,
        connectionMode: connectionMode,
        cameraHost: cameraHost,
        staHost: staHost,
        isConnected: isWifiConnected,
        portraitModelsDir: portraitModelsDir,
      );

  void _loadSettingsSync() {
    try {
      final f = _settingsFile;
      if (!f.existsSync()) return;
      final m = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      cameraHost = (m['cameraHost'] as String?)?.trim().isNotEmpty == true
          ? (m['cameraHost'] as String).trim()
          : cameraHost;
      if (m['staHost'] is String) {
        staHost = (m['staHost'] as String).trim();
      }
      if (m['connectionMode'] is String) {
        final cm = m['connectionMode'] as String;
        if (cm == 'sta' || cm == 'usb' || cm == 'ap') {
          connectionMode = cm;
          preferUsbMode = cm == 'usb';
        }
      }
      if (m['staWifiConfigs'] is List) {
        staWifiConfigs = (m['staWifiConfigs'] as List)
            .whereType<Map>()
            .take(4)
            .map((e) => {
                  'ssid': e['ssid']?.toString() ?? '',
                  'psk': e['psk']?.toString() ?? '',
                  'name': e['name']?.toString() ?? '',
                })
            .toList();
      }
      if (m['qsPhones'] is List) {
        qsPhones = (m['qsPhones'] as List)
            .whereType<Map>()
            .take(7)
            .map((e) => {
                  'mac': e['mac']?.toString() ?? '',
                  'name': e['name']?.toString() ?? '',
                })
            .toList();
      }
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
      final savedSpektra = m['spektraInstallDir'] as String?;
      if (savedSpektra != null && Directory(savedSpektra).existsSync()) {
        spektraInstallDir = savedSpektra;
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
      if (m['accentPref'] is String) {
        accentPref = HaloAccentPref.fromKey(m['accentPref'] as String);
        HaloColors.accentPref = accentPref;
      }
      if (m['transferScanLimit'] is int) {
        const valid = {0, 50, 100, 200};
        final v = m['transferScanLimit'] as int;
        if (valid.contains(v)) transferScanLimit = v;
      }
      if (m['desktopZ30Mode'] is bool) {
        desktopZ30Mode = m['desktopZ30Mode'] as bool;
      }
      if (m['portraitModelsDir'] is String && (m['portraitModelsDir'] as String).trim().isNotEmpty) {
        portraitModelsDir = (m['portraitModelsDir'] as String).trim();
      }
    } catch (_) {}
    try {
      aiConfig = AiColorService.loadConfig();
    } catch (_) {}
  }

  Future<void> updateAiConfig(AiColorConfig cfg) async {
    aiConfig = cfg;
    AiColorService.saveConfig(cfg);
    log('已更新全局 AI 配置：${cfg.statusLabel}');
    notifyListeners();
  }

  Future<void> setAiEnabled(bool enabled) async {
    await updateAiConfig(aiConfig.copyWith(enabled: enabled));
  }

  void setDesktopZ30Mode(bool z30Mode) {
    if (desktopZ30Mode == z30Mode) return;
    desktopZ30Mode = z30Mode;
    _saveSettings();
    log(z30Mode ? '已切换至「Nikon Z30 专属模式」' : '已切换至「通用摄影师模式」');
    notifyListeners();
  }

  void setPortraitModelsDir(String? dir) {
    final cleaned = dir?.trim();
    portraitModelsDir = (cleaned == null || cleaned.isEmpty) ? null : cleaned;
    _saveSettings();
    notifyListeners();
  }

  void _saveSettings() {
    try {
      final f = _settingsFile;
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode({
        'cameraHost': cameraHost,
        'staHost': staHost,
        'connectionMode': connectionMode,
        'staWifiConfigs': staWifiConfigs,
        'qsPhones': qsPhones,
        'selectedCardRoot': selectedCardRoot,
        'lastTransferDestDir': lastTransferDestDir,
        'lastCullDir': lastCullDir,
        'lastPreviewImagePath': lastPreviewImagePath,
        'spektraInstallDir': spektraInstallDir,
        'portraitModelsDir': portraitModelsDir,
        'desktopZ30Mode': desktopZ30Mode,
        'keepSdOriginals': keepSdOriginals,
        'mobileLightMode': mobileLightMode,
        'themePref': themePref.name,
        'accentPref': accentPref.name,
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

  void setSpektraInstallDir(String? path) {
    spektraInstallDir = path;
    _saveSettings();
    notifyListeners();
  }

  void setStaWifiConfigs(List<Map<String, String>> items) {
    staWifiConfigs = items
        .take(4)
        .map((e) => {
              'ssid': e['ssid'] ?? '',
              'psk': e['psk'] ?? '',
              'name': e['name'] ?? '',
            })
        .toList();
    _saveSettings();
    notifyListeners();
  }

  void setQsPhones(List<Map<String, String>> items) {
    qsPhones = items
        .take(7)
        .map((e) => {
              'mac': e['mac'] ?? '',
              'name': e['name'] ?? '',
            })
        .toList();
    _saveSettings();
    notifyListeners();
  }

  static String _stripField(String s) => s.replaceAll(RegExp(r'[\r\n\t]'), '').trim();

  /// Serializes up to 4 Wi-Fi profiles into `A:\Z30\STA_WIFI.CONF` format.
  String formatStaWifiConf([List<Map<String, String>>? items]) {
    final src = (items ?? staWifiConfigs).take(4);
    final buf = StringBuffer();
    for (final e in src) {
      final ssid = _stripField(e['ssid'] ?? '');
      if (ssid.isEmpty) continue;
      final psk = _stripField(e['psk'] ?? '');
      final name = _stripField(e['name'] ?? '');
      buf.write('SSID=$ssid\tPSK=$psk');
      if (name.isNotEmpty) buf.write('\tNAME=$name');
      buf.write('\n');
    }
    return buf.toString();
  }

  /// Normalizes a Bluetooth MAC string into `AA:BB:CC:DD:EE:FF`, or returns `null` if invalid.
  static String? normalizeMac(String raw) {
    final hex = raw.replaceAll(RegExp(r'[:\-\s]'), '').toUpperCase();
    if (!RegExp(r'^[0-9A-F]{12}$').hasMatch(hex)) return null;
    final parts = [for (var i = 0; i < 12; i += 2) hex.substring(i, i + 2)];
    return parts.join(':');
  }

  /// Serializes up to 7 phones into `A:\Z30\PHONE.TXT` format (`AA:BB:CC:DD:EE:FF Name\n`).
  /// Matches `modules/tcp_test/tcp_test.c:read_phone`.
  String formatQsPhonesTxt([List<Map<String, String>>? items]) {
    final src = (items ?? qsPhones).take(7);
    final buf = StringBuffer();
    for (final e in src) {
      final macRaw = (e['mac'] ?? '').trim();
      if (macRaw.isEmpty) continue;
      final mac = normalizeMac(macRaw);
      if (mac == null) {
        throw FormatException('蓝牙 MAC 地址格式无效：$macRaw（应为 12 位十六进制，如 AA:BB:CC:DD:EE:FF）');
      }
      final name = _stripField(e['name'] ?? '');
      final asciiName = name.replaceAll(RegExp(r'[^\x20-\x7E]'), '').trim();
      if (asciiName.isNotEmpty) {
        buf.write('$mac $asciiName\n');
      } else {
        buf.write('$mac\n');
      }
    }
    return buf.toString();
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

  Future<List<String>> _localNonCellularIpv4s() async {
    final out = <String>{};
    if (Platform.isAndroid) {
      try {
        final subs = await AndroidPlatformBridge.getLocalIpv4Subnets();
        for (final s in subs) {
          if (s.ip.isNotEmpty && !s.ip.startsWith('127.')) out.add(s.ip);
        }
      } catch (_) {}
    }
    try {
      for (final iface in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        final lower = iface.name.toLowerCase();
        if (lower.startsWith('rmnet') ||
            lower.startsWith('ccmni') ||
            lower.startsWith('dummy') ||
            lower.startsWith('utun') ||
            lower.startsWith('awdl') ||
            lower.startsWith('llw')) {
          continue;
        }
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (!addr.isLoopback && !ip.startsWith('127.') && !ip.startsWith('169.254.')) {
            out.add(ip);
          }
        }
      }
    } catch (_) {}
    return out.toList();
  }

  Future<InternetAddress?> _matchLocalAddressFor(String host) async {
    final parts = host.trim().split('.');
    if (parts.length != 4) return null;
    final prefix = '${parts[0]}.${parts[1]}.${parts[2]}.';
    final ips = await _localNonCellularIpv4s();
    for (final ip in ips) {
      if (ip.startsWith(prefix)) {
        final addr = InternetAddress.tryParse(ip);
        if (addr != null) return addr;
      }
    }
    return null;
  }

  Future<void> startAutoConnect() async {
    if (_beaconSock == null) {
      try {
        final udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, StaDiscovery.udpPort, reuseAddress: true);
        udp.broadcastEnabled = true;
        _beaconSock = udp;
        udp.listen((event) {
          if (event != RawSocketEvent.read) return;
          final dg = udp.receive();
          if (dg == null) return;
          final cam = StaDiscovery.parseBeacon(dg.data, fallbackIp: dg.address.address);
          if (cam == null) return;
          staHost = cam.ip;
          if (!isWifiConnected && !wifiConnecting && !autoConnectPaused) {
            unawaited(connectSta(cam.ip, silent: true));
          }
        }, onError: (_) {});
      } catch (_) {}
    }
    _autoScanTimer?.cancel();
    _autoScanTimer = Timer.periodic(const Duration(milliseconds: 2500), (_) {
      unawaited(probeAutoConnectOnce());
    });
    unawaited(probeAutoConnectOnce());
  }

  void _stopAutoConnect() {
    _autoScanTimer?.cancel();
    _autoScanTimer = null;
    try {
      _beaconSock?.close();
    } catch (_) {}
    _beaconSock = null;
  }

  void resumeAutoConnect() {
    autoConnectPaused = false;
    autoConnectStatus = '正在自动感应 Z30（USB / 5GHz 热点 / AP）...';
    notifyListeners();
    unawaited(probeAutoConnectOnce());
  }

  Future<void> probeAutoConnectOnce() async {
    if (_autoProbeBusy || isWifiConnected || wifiConnecting || autoConnectPaused) return;
    _autoProbeBusy = true;
    try {
      // 1. Check USB-C OTG camera first (lowest latency & rock solid).
      if (Platform.isAndroid) {
        final usbCams = await AndroidPlatformBridge.usbListCameras();
        if (usbCams.isEmpty) {
          _lastPromptedUsbDev = null;
        } else {
          final first = usbCams.first;
          final devName = first['deviceName']?.toString() ?? '';
          final hasPerm = first['hasPermission'] == true;
          if (hasPerm || (devName.isNotEmpty && devName != _lastPromptedUsbDev)) {
            _lastPromptedUsbDev = devName;
            autoConnectStatus = '检测到 USB-C Z30，正在连接...';
            notifyListeners();
            try {
              await connectUsb(devName.isEmpty ? null : devName);
              showToast('已自动连接 Z30 (USB-C)');
              Future<void>.delayed(const Duration(seconds: 2), clearToast);
              return;
            } catch (_) {}
          }
        }
      }

      if (isWifiConnected || wifiConnecting || autoConnectPaused) return;

      // 2. Direct forward probe on 5GHz STA (never sends HLCL reverse-connect packets).
      final remembered = staHost.trim();
      if (remembered.isNotEmpty) {
        final matched = await _matchLocalAddressFor(remembered);
        if (matched != null) {
          final cam = await StaDiscovery.probeHost(
            remembered,
            sourceAddress: matched,
            timeout: const Duration(milliseconds: 600),
          );
          if (cam != null && !isWifiConnected && !wifiConnecting && !autoConnectPaused) {
            await connectSta(cam.ip, silent: true);
            return;
          }
        }
      }

      if (_autoScanTick % 3 == 0 && !isWifiConnected && !wifiConnecting && !autoConnectPaused) {
        final localIps = await _localNonCellularIpv4s();
        final prefixes = <String>{};
        for (final ip in localIps) {
          final parts = ip.split('.');
          if (parts.length == 4) prefixes.add('${parts[0]}.${parts[1]}.${parts[2]}');
        }
        if (prefixes.isNotEmpty) {
          final found = await StaDiscovery.discover(
            timeout: const Duration(milliseconds: 1200),
            subnetPrefixes: prefixes.toList(),
            enableSubnetScan: true,
          );
          if (found.isNotEmpty && !isWifiConnected && !wifiConnecting && !autoConnectPaused) {
            await connectSta(found.first.ip, silent: true);
            return;
          }
        }
      }
      _autoScanTick++;

      // 3. Only try camera AP (192.168.1.1) when phone is actually on an offline Wi-Fi.
      if (Platform.isAndroid && await AndroidPlatformBridge.isOfflineWifiActive()) {
        autoConnectStatus = '检测到离线相机热点，正在直连 AP...';
        notifyListeners();
        try {
          await connectWifi(cameraHost);
          showToast('已自动连接 Z30 (AP 热点)');
          Future<void>.delayed(const Duration(seconds: 2), clearToast);
          return;
        } catch (_) {}
      }

      if (!isWifiConnected && !autoConnectPaused) {
        autoConnectStatus = '正在自动感应 Z30（USB / 5GHz 热点 / AP）...';
        notifyListeners();
      }
    } finally {
      _autoProbeBusy = false;
    }
  }

  Future<void> connectSta(String host, {bool silent = false}) async {
    final cleanHost = host.trim();
    if (cleanHost.isEmpty) {
      throw StateError('请输入相机 IP');
    }
    if (wifiConnecting) return;
    staHost = cleanHost;
    connectionMode = 'sta';
    preferUsbMode = false;
    autoConnectPaused = false;
    _saveSettings();
    wifiConnecting = true;
    autoConnectStatus = '正在连接 Z30 ($cleanHost)...';
    notifyListeners();
    try {
      await disconnectWifi(pauseAuto: false);
      if (Platform.isAndroid) {
        // STA shares the phone hotspot / router LAN; never bind offline Wi-Fi so 5G data keeps working.
        await AndroidPlatformBridge.unbindWifiNetwork();
      }
      final localAddr = await _matchLocalAddressFor(cleanHost);
      log('5 GHz STA 正向直连：$cleanHost:15741 (local=${localAddr?.address ?? 'default'})');
      final sc = StaTcpClient(host: cleanHost, sourceAddress: localAddr);
      await sc.connect();
      log('5 GHz STA 正向直连成功：$cleanHost:15741');

      sc.onDisconnected = () {
        if (staClient != sc) return;
        log('检测到 5 GHz STA 连接已断开，已刷新在线状态并安排静默重连');
        staClient = null;
        client = null;
        cameraCaps = null;
        liveViewActive = false;
        if (!autoConnectPaused) {
          autoConnectStatus = '连接已断开，正在静默重连 Z30...';
          Future<void>.delayed(const Duration(milliseconds: 500), () {
            if (!isWifiConnected && !wifiConnecting && !autoConnectPaused && staHost.trim().isNotEmpty) {
              unawaited(connectSta(staHost, silent: true));
            }
          });
        }
        notifyListeners();
      };
      staClient = sc;
      final c = sc.toPtpClient();
      await c.openSession();
      client = c;
      cameraCaps = sc.lastPing;
      autoConnectStatus = '已自动连接 Z30 (5GHz)';
      _onCameraConnectedKeepAlive('5GHz STA');
      if (cameraCaps != null) {
        log('STA 能力：${jsonEncode(cameraCaps)}');
      }
      if (silent) {
        showToast('已自动连接 Z30 (5GHz)');
        Future<void>.delayed(const Duration(seconds: 2), clearToast);
      }
    } catch (e) {
      staClient = null;
      client = null;
      cameraCaps = null;
      final msg = e.toString();
      final isTimeout = msg.contains('errno = 110') ||
          msg.contains('timed out') ||
          msg.contains('Connection refused') ||
          msg.contains('errno = 111');
      if (isTimeout) {
        // Auto-heal: Z30 DHCP IP may have changed after hotspot restart; run a fast LAN rediscovery once.
        try {
          final localIps = await _localNonCellularIpv4s();
          final prefixes = <String>{};
          for (final ip in localIps) {
            final parts = ip.split('.');
            if (parts.length == 4) prefixes.add('${parts[0]}.${parts[1]}.${parts[2]}');
          }
          if (prefixes.isNotEmpty) {
            final found = await StaDiscovery.discover(
              timeout: const Duration(milliseconds: 1200),
              subnetPrefixes: prefixes.toList(),
              enableSubnetScan: true,
            );
            if (found.isNotEmpty && found.first.ip != cleanHost) {
              final newIp = found.first.ip;
              log('旧 IP $cleanHost 超时，自动发现相机新 IP：$newIp，正在自愈重连…');
              wifiConnecting = false;
              await connectSta(newIp, silent: silent);
              return;
            }
          }
        } catch (_) {}
        final friendly = '连接 $cleanHost 超时（相机可能已熄屏休眠或热点 IP 已变更）。'
            '请按机身回放 i 键唤醒 5GHz STA，或直接插 USB-C / 连相机 Wi-Fi（现已三端全功能支持）。';
        log('5 GHz STA 连接超时：$friendly');
        if (!silent) throw StateError(friendly);
      } else if (msg.contains('errno = 113') || msg.contains('No route to host')) {
        final friendly = '无法直连 $cleanHost：手机路由拦截了到热点的出站连接。请确认个人热点已开启并与 Z30 在同一网段，或临时插 USB-C 连接。';
        log('5 GHz STA 连接失败：$friendly');
        if (!silent) throw StateError(friendly);
      } else {
        log('5 GHz STA 连接失败：$e');
        if (!silent) rethrow;
      }
    } finally {
      wifiConnecting = false;
      if (!isWifiConnected && !autoConnectPaused) {
        autoConnectStatus = '正在自动感应 Z30（USB / 5GHz 热点 / AP）...';
      }
      notifyListeners();
    }
  }

  /// Ensures an active connection before scan/download; transparently reconnects STA once if dropped.
  Future<PtpIpClient?> ensureConnectedClient() async {
    final cur = client;
    if (cur != null && cur.isConnected) return cur;
    if (connectionMode == 'sta' && staHost.trim().isNotEmpty && !wifiConnecting) {
      log('检测到连接已断开，正在自动重连 5 GHz STA ($staHost)...');
      await connectSta(staHost, silent: true);
      final retry = client;
      if (retry != null && retry.isConnected) return retry;
    }
    return null;
  }

  Future<void> shutdownAndDisconnectSta() async {
    final sc = staClient;
    if (sc != null && sc.isConnected) {
      log('正在通知相机退出 5 GHz STA 并断开 Wi-Fi 省电...');
      await sc.shutdownCameraSta();
    }
    await disconnectWifi(pauseAuto: true);
  }

  Future<void> connectWifi(String host) async {
    cameraHost = host.trim();
    autoConnectPaused = false;
    _saveSettings();
    wifiConnecting = true;
    notifyListeners();
    try {
      await disconnectWifi(pauseAuto: false);
      if (Platform.isAndroid) {
        final bound = await AndroidPlatformBridge.bindWifiNetwork();
        log(bound ? '已绑定 Android Wi-Fi 网卡通道（自动绕过蜂窝网络）' : '未检测到活跃 Wi-Fi，将尝试默认路由连接');
      }
      final c = PtpIpClient(host: cameraHost);
      await c.connect();
      await c.openSession();
      client = c;
      _startKeepAliveTimer();
      _onCameraConnectedKeepAlive('相机 Wi-Fi');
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
    connectionMode = 'usb';
    autoConnectPaused = false;
    wifiConnecting = true;
    notifyListeners();
    try {
      await disconnectWifi(pauseAuto: false);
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
      _onCameraConnectedKeepAlive('USB-C 有线');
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

  void _onCameraConnectedKeepAlive(String modeLabel) {
    // Keep foreground service + WifiLock active across app switches so Flyme/Android does not kill TCP sockets.
    if (Platform.isAndroid) {
      unawaited(
        AndroidPlatformBridge.startTransferForeground(
          title: '已连接 Nikon Z30 ($modeLabel)',
          text: '后台保活中 · 切应用不断连',
        ),
      );
    }
    transferQueue.startAutoScan(
      getStaClient: () => staClient,
      getPtpClient: () => client,
    );
  }

  /// Called by WidgetsBindingObserver when the user returns from Gallery/WeChat/other apps.
  /// Performs an instant heartbeat check and transparently reconnects if OS froze the socket.
  Future<void> onAppResumed() async {
    if (autoConnectPaused || wifiConnecting) return;
    final cur = client;
    if (cur != null && cur.isConnected) {
      try {
        await cur.getHaloLabCaps().timeout(const Duration(milliseconds: 1200));
        return; // Socket still warm & alive!
      } catch (_) {
        log('切回前台检测到连接休眠，正在自动无感续连…');
        if (connectionMode == 'sta' && staHost.trim().isNotEmpty) {
          unawaited(connectSta(staHost, silent: true));
          return;
        }
      }
    } else {
      unawaited(probeAutoConnectOnce());
    }
  }

  Future<void> disconnectWifi({bool pauseAuto = true}) async {
    _stopKeepAliveTimer();
    liveViewActive = false;
    if (pauseAuto) {
      autoConnectPaused = true;
      autoConnectStatus = '已手动断开，点击下方即可恢复自动连接';
      transferQueue.stopAutoScan();
      if (Platform.isAndroid) {
        unawaited(AndroidPlatformBridge.stopTransferForeground());
      }
    }
    final sc = staClient;
    staClient = null;
    final c = client;
    client = null;
    usbDeviceLabel = null;
    cameraCaps = null;
    if (c != null) {
      final wasUsb = c.isUsb;
      final wasSta = sc != null;
      await c.disconnect();
      log(wasSta ? '已断开 5 GHz STA 连接' : (wasUsb ? '已断开 USB-C OTG 连接' : '已断开 Wi-Fi PTP/IP 连接'));
    } else if (sc != null) {
      await sc.close();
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
