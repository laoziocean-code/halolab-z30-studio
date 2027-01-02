import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import 'core/android_platform.dart';
import 'core/studio_state.dart';
import 'core/theme.dart';
import 'features/color_studio_page.dart';
import 'features/connect_page.dart';
import 'features/cull_page.dart';
import 'features/film_develop_page.dart';
import 'features/firmware_page.dart';
import 'features/more_page.dart';
import 'features/portrait_darkroom_page.dart';
import 'features/pose_studio_page.dart';
import 'features/shutter_studio_page.dart';
import 'features/transfer_page.dart';
import 'widgets/frameless_chrome.dart';
import 'widgets/imenu_editor_sheet.dart';
import 'widgets/ios_liquid_glass.dart';
import 'widgets/liquid_glass.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AndroidPlatformBridge.warmUp();
  await LiquidGlassShaderCache.warmUp();

  if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
    await windowManager.ensureInitialized();
    const opts = WindowOptions(
      size: Size(1280, 800),
      minimumSize: Size(980, 640),
      center: true,
      backgroundColor: Color(0xFF0F1012),
      skipTaskbar: false,
      titleBarStyle: TitleBarStyle.hidden,
      title: 'HaloLab Z30 Studio',
    );
    await windowManager.waitUntilReadyToShow(opts, () async {
      await windowManager.show();
      await windowManager.focus();
    });
  }

  runApp(const HaloLabStudioApp());
}

SystemUiOverlayStyle _haloSystemUiStyle({required bool isLight}) => SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isLight ? Brightness.dark : Brightness.light,
      statusBarBrightness: isLight ? Brightness.light : Brightness.dark,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: isLight ? Brightness.dark : Brightness.light,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarContrastEnforced: false,
    );

class HaloLabStudioApp extends StatefulWidget {
  const HaloLabStudioApp({super.key});

  @override
  State<HaloLabStudioApp> createState() => _HaloLabStudioAppState();
}

class _HaloLabStudioAppState extends State<HaloLabStudioApp>
    with WidgetsBindingObserver {
  final StudioState _state = StudioState();
  Brightness _sysBrightness = PlatformDispatcher.instance.platformBrightness;
  Brightness? _lastSysBrightness;
  bool? _lastIsLight;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangePlatformBrightness() {
    final b = PlatformDispatcher.instance.platformBrightness;
    if (b != _sysBrightness) {
      setState(() => _sysBrightness = b);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_state.onAppResumed());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _state.dispose();
    super.dispose();
  }

  void _forceRepaintAll(Element el) {
    el.markNeedsBuild();
    el.visitChildren(_forceRepaintAll);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _state,
      builder: (ctx, _) {
        final isLight = _state.resolvedIsLight(_sysBrightness);
        HaloColors.isLight = isLight;
        final prevIsLight = _lastIsLight;
        final prevSysBrightness = _lastSysBrightness;
        if (prevIsLight != isLight || prevSysBrightness != _sysBrightness) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            SystemChrome.setSystemUIOverlayStyle(_haloSystemUiStyle(isLight: isLight));
            unawaited(
              AndroidPlatformBridge.setSystemBarAppearance(isLight: isLight).then((forcedWhite) {
                if (mounted) _state.setForcedWhiteStatusBar(forcedWhite);
              }),
            );
            if (prevIsLight != null && prevIsLight != isLight) {
              (context as Element).visitChildren(_forceRepaintAll);
            }
          });
        }
        _lastIsLight = isLight;
        _lastSysBrightness = _sysBrightness;
        return MaterialApp(
          title: 'HaloLab Z30 Studio',
          debugShowCheckedModeBanner: false,
          theme: buildHaloAppleTheme(isLight: isLight),
          home: _StudioShellPage(state: _state),
        );
      },
    );
  }
}

class _NavSpec {
  const _NavSpec({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.group,
    required this.pageIndex,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final String group;
  final int pageIndex;
}

class _StudioShellPage extends StatefulWidget {
  const _StudioShellPage({required this.state});
  final StudioState state;

  @override
  State<_StudioShellPage> createState() => _StudioShellPageState();
}

class _StudioShellPageState extends State<_StudioShellPage>
    with SingleTickerProviderStateMixin {
  int _selected = 0;
  int _lastMainTab = 0;
  bool _logDrawerOpen = false;
  late final AnimationController _indicatorCtrl;

  static const _navItems = [
    _NavSpec(icon: Icons.sensors_rounded, activeIcon: Icons.sensors_rounded, label: '设备连接', group: '工作台', pageIndex: 0),
    _NavSpec(icon: Icons.photo_library_outlined, activeIcon: Icons.photo_library_rounded, label: '传图归档', group: '工作台', pageIndex: 1),
    _NavSpec(icon: Icons.grid_view_outlined, activeIcon: Icons.grid_view_rounded, label: '暗房筛图', group: '工作台', pageIndex: 2),
    _NavSpec(icon: Icons.filter_vintage_outlined, activeIcon: Icons.filter_vintage_rounded, label: '胶片冲印', group: '工作台', pageIndex: 8),
    _NavSpec(icon: Icons.face_retouching_natural_outlined, activeIcon: Icons.face_retouching_natural_rounded, label: '人像暗房', group: '工作台', pageIndex: 9),
    _NavSpec(icon: Icons.system_update_alt_rounded, activeIcon: Icons.system_update_alt_rounded, label: '固件更新', group: '工坊', pageIndex: 3),
    _NavSpec(icon: Icons.camera_outlined, activeIcon: Icons.camera_rounded, label: '模拟相机', group: '工坊', pageIndex: 4),
    _NavSpec(icon: Icons.accessibility_new_rounded, activeIcon: Icons.accessibility_new_rounded, label: '姿势框', group: '工坊', pageIndex: 5),
    _NavSpec(icon: Icons.graphic_eq_rounded, activeIcon: Icons.graphic_eq_rounded, label: '快门音效', group: '工坊', pageIndex: 6),
  ];

  // Tight Linear-style sidebar row geometry
  static const double _itemH = 34.0;
  static const double _itemGap = 3.0;
  static const double _groupHeaderH = 26.0;

  static int get _workshopStartIndex {
    final idx = _navItems.indexWhere((e) => e.group == '工坊');
    return idx < 0 ? _navItems.length : idx;
  }

  double _slotTop(int index) {
    const step = _itemH + _itemGap;
    return index < _workshopStartIndex
        ? index * step
        : _groupHeaderH + index * step + 10.0;
  }

  int _navPosForPage(int pageIndex) {
    final pos = _navItems.indexWhere((e) => e.pageIndex == pageIndex);
    return pos < 0 ? 0 : pos;
  }

  @override
  void initState() {
    super.initState();
    _indicatorCtrl = AnimationController.unbounded(vsync: this, value: _slotTop(0));
  }

  @override
  void dispose() {
    _indicatorCtrl.dispose();
    super.dispose();
  }

  void _selectTab(int idx) {
    if (idx == _selected) return;
    if (_mobileTabToPage.contains(_selected)) {
      _lastMainTab = _selected;
    }
    setState(() => _selected = idx);
    final navPos = _navItems.indexWhere((e) => e.pageIndex == idx);
    if (navPos >= 0) {
      final sim = SpringSimulation(
        HaloMotion.softSpring,
        _indicatorCtrl.value,
        _slotTop(navPos),
        0.0,
      );
      _indicatorCtrl.animateWith(sim);
    }
  }

  void _returnFromSubPage() {
    _selectTab(_lastMainTab == 3 || _lastMainTab == 6 ? 7 : _lastMainTab);
  }

  static const List<int> _mobileTabToPage = [0, 1, 4, 5, 7];

  void _openControlsWorkshop(BuildContext context, StudioState s) {
    final client = s.client;
    if (client == null) {
      showIosGlassDialog(
        context,
        title: '尚未连接相机',
        message: '请先前往「监看」页连接 Nikon Z30（USB-C 或 Wi-Fi），连接后即可可视化定制 Fn1/Fn2 实体键与机内 i 菜单两页。',
        confirmLabel: '去连接',
        cancelLabel: '稍后再说',
      ).then((go) {
        if (go == true && mounted) _selectTab(0);
      });
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CameraControlsWorkshopSheet(staClient: client, initialTab: 0),
    );
  }

  void _openMobileLogsSheet(BuildContext context, StudioState s) {
    final t = IosGlassTokens.of(context);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(12, 0, 12, MediaQuery.paddingOf(ctx).bottom + 12),
        child: IosGlassSurface(
          radius: 26,
          blur: 28,
          strong: true,
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4.5,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: t.inkMuted.withValues(alpha: 0.45),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(Icons.terminal_rounded, size: 17, color: t.accent),
                  const SizedBox(width: 8),
                  Text('运行日志', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink)),
                  const SizedBox(width: 8),
                  IosStatusPill(label: '${s.logs.length}', color: t.accent, dot: false),
                  const Spacer(),
                  IosGlassIconButton(
                    icon: Icons.close_rounded,
                    size: 32,
                    onTap: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                height: 260,
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  color: t.glassFillSunken,
                  border: Border.all(color: t.borderBottom),
                ),
                child: s.logs.isEmpty
                    ? Center(child: Text('暂无日志', style: TextStyle(fontSize: 12.5, color: t.inkMuted)))
                    : ListView.builder(
                        itemCount: s.logs.length,
                        itemBuilder: (_, i) => Text(
                          s.logs[i],
                          style: TextStyle(
                            fontFamily: 'JetBrainsMono',
                            fontSize: 11,
                            height: 1.55,
                            color: t.inkSecondary,
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static const _iosTabs = [
    IosTabItemSpec(icon: Icons.sensors_outlined, activeIcon: Icons.sensors_rounded, label: '监看'),
    IosTabItemSpec(icon: Icons.photo_library_outlined, activeIcon: Icons.photo_library_rounded, label: '传图'),
    IosTabItemSpec(icon: Icons.camera_outlined, activeIcon: Icons.camera_rounded, label: '模拟相机'),
    IosTabItemSpec(icon: Icons.accessibility_new_outlined, activeIcon: Icons.accessibility_new_rounded, label: '姿势'),
    IosTabItemSpec(icon: Icons.more_horiz_rounded, activeIcon: Icons.more_horiz_rounded, label: '更多'),
  ];

  Widget _buildMobileShell(BuildContext context, StudioState s, List<Widget> pages) {
    final isLight = s.resolvedIsLight(MediaQuery.platformBrightnessOf(context));
    HaloColors.accentPref = s.accentPref;
    final isSubPage = _selected == 3 || _selected == 6;
    final titleText = switch (_selected) {
      0 => 'Z30 监看',
      7 => '更多',
      _ => _navItems[_navPosForPage(_selected)].label,
    };
    final navIdx = _mobileTabToPage.indexOf(_selected);
    final isWifi = s.isWifiConnected;
    final topPad = MediaQuery.paddingOf(context).top;

    return Theme(
      data: buildHaloMobileIosTheme(isLight: isLight, accent: s.accentPref),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        sized: false,
        value: _haloSystemUiStyle(isLight: isLight),
        child: Builder(
          builder: (themedCtx) {
            final t = IosGlassTokens.of(themedCtx);
            return IosAmbientCanvas(
              child: Scaffold(
                backgroundColor: Colors.transparent,
                extendBody: true,
                extendBodyBehindAppBar: true,
                body: Stack(
                  children: [
                    // Preserve every tab's state (scanned photos, presets, Live View) while
                    // adding subtle iOS nonlinear scale+fade transitions on tab switch.
                    Positioned.fill(
                      child: Stack(
                        children: [
                          for (var i = 0; i < pages.length; i++)
                            Offstage(
                              offstage: i != _selected,
                              child: TickerMode(
                                enabled: i == _selected,
                                child: AnimatedOpacity(
                                  opacity: i == _selected ? 1.0 : 0.0,
                                  duration: const Duration(milliseconds: 220),
                                  curve: IosSpringPhysics.smoothOut,
                                  child: AnimatedScale(
                                    scale: i == _selected ? 1.0 : 0.982,
                                    duration: const Duration(milliseconds: 260),
                                    curve: IosSpringPhysics.smoothOut,
                                    child: pages[i],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    // Top frosted Liquid Glass iOS navigation header (hidden in true full-screen Live View)
                    if (!s.monitorFullScreen)
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: ClipRect(
                          child: BackdropFilter(
                            filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                            child: Container(
                              padding: EdgeInsets.fromLTRB(16, topPad + 8, 12, 10),
                              decoration: BoxDecoration(
                                color: t.glassFill.withValues(alpha: t.isLight ? 0.78 : 0.72),
                                border: Border(
                                  bottom: BorderSide(color: t.borderBottom, width: 0.8),
                                ),
                              ),
                              child: Row(
                                children: [
                                  if (isSubPage) ...[
                                    IosGlassIconButton(
                                      icon: Icons.arrow_back_ios_new_rounded,
                                      size: 32,
                                      tooltip: '返回',
                                      onTap: _returnFromSubPage,
                                    ),
                                    const SizedBox(width: 8),
                                  ] else ...[
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(9),
                                      child: Image.asset(
                                        'assets/brand_icon.png',
                                        width: 26,
                                        height: 26,
                                        filterQuality: FilterQuality.high,
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                  ],
                                  Expanded(
                                    child: Text(
                                      titleText,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: -0.3,
                                        color: t.ink,
                                      ),
                                    ),
                                  ),
                                  IosStatusPill(
                                    label: s.connectionBadgeLabel,
                                    color: isWifi ? t.ok : t.inkMuted,
                                    onTap: () => _selectTab(0),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (!s.monitorFullScreen && isLight && s.forcedWhiteStatusBar && topPad > 0)
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        height: topPad,
                        child: const ColoredBox(color: Color(0xD9121722)),
                      ),
                    // Dynamic-Island-style floating status / progress toast
                    if (s.toastMessage != null)
                      Positioned(
                        top: s.monitorFullScreen ? topPad + 12 : topPad + 60,
                        left: 16,
                        right: 16,
                        child: IosFloatingToast(
                          message: s.toastMessage!,
                          isError: s.toastIsError,
                          progress: s.toastProgress,
                          onDismiss: s.clearToast,
                        ),
                      ),
                    // Floating iOS 26 Liquid Glass pill tab bar (hidden in true full-screen Live View)
                    if (!s.monitorFullScreen)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: IosFloatingTabBar(
                          items: _iosTabs,
                          selectedIndex: navIdx,
                          onSelected: (i) => _selectTab(_mobileTabToPage[i]),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.state,
      builder: (context, _) {
        final s = widget.state;
        final jump = s.consumePendingTabJump();
        if (jump != null && jump != _selected) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _selectTab(jump);
          });
        }
        final activeSpec = _navItems[_navPosForPage(_selected)];
        final pages = [
          ConnectPage(state: s),
          TransferPage(state: s),
          CullPage(state: s),
          FirmwarePage(state: s),
          ColorStudioPage(state: s),
          PoseStudioPage(state: s),
          ShutterStudioPage(state: s),
          MorePage(
            state: s,
            onOpenShutter: () => _selectTab(6),
            onOpenFirmware: () => _selectTab(3),
            onOpenLogs: () => _openMobileLogsSheet(context, s),
            onOpenControlsWorkshop: () => _openControlsWorkshop(context, s),
          ),
          FilmDevelopPage(state: s),
          if (Platform.isWindows)
            PortraitDarkroomPage(state: s)
          else
            const Scaffold(
              body: Center(child: Text('人像暗房仅在 Windows 桌面端可用')),
            ),
        ];

        if (isMobileIosLayout(context)) {
          return _buildMobileShell(context, s, pages);
        }

        return Scaffold(
          backgroundColor: HaloColors.canvas,
          body: Row(
            children: [
              // Seamless full-height 220px Linear/Raycast sidebar
              Container(
                width: 220,
                decoration: BoxDecoration(
                  color: HaloColors.sidebar,
                  border: Border(
                    right: BorderSide(color: HaloColors.hairline, width: 1),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Brand strip aligned precisely with 44px top bar
                    DragToMoveArea(
                      child: Container(
                        height: 54,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        child: Row(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: Image.asset(
                                'assets/brand_icon.png',
                                width: 28,
                                height: 28,
                                filterQuality: FilterQuality.high,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'HaloLab',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: -0.2,
                                      color: HaloColors.ink,
                                      height: 1.15,
                                    ),
                                  ),
                                  Text(
                                    'Z30 Studio',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontFamily: 'JetBrainsMono',
                                      color: HaloColors.inkMuted,
                                      height: 1.2,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: EdgeInsets.only(left: 10, bottom: 6),
                              child: Text(
                                '工作台',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                  color: HaloColors.inkMuted,
                                ),
                              ),
                            ),
                            SizedBox(
                              height: _slotTop(_navItems.length - 1) + _itemH + 2,
                              child: Stack(
                                children: [
                                  // Spring-driven flat charcoal selection pill + slim teal indicator tick
                                  AnimatedBuilder(
                                    animation: _indicatorCtrl,
                                    builder: (_, __) => Positioned(
                                      top: _indicatorCtrl.value,
                                      left: 0,
                                      right: 0,
                                      height: _itemH,
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(8),
                                          color: HaloColors.navActive,
                                          border: Border.all(
                                            color: HaloColors.hairlineStrong,
                                            width: 1,
                                          ),
                                        ),
                                        child: Align(
                                          alignment: Alignment.centerLeft,
                                          child: Container(
                                            width: 2.5,
                                            height: 16,
                                            margin: const EdgeInsets.only(left: 2),
                                            decoration: BoxDecoration(
                                              borderRadius: BorderRadius.circular(2),
                                              color: HaloColors.tealBright,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  for (var i = 0; i < _navItems.length; i++)
                                    Positioned(
                                      top: _slotTop(i),
                                      left: 0,
                                      right: 0,
                                      height: _itemH,
                                      child: _SidebarNavRow(
                                        spec: _navItems[i],
                                        selected: _navItems[i].pageIndex == _selected,
                                        onTap: () => _selectTab(_navItems[i].pageIndex),
                                      ),
                                    ),
                                  Positioned(
                                    top: _slotTop(_workshopStartIndex - 1) + _itemH + 14,
                                    left: 10,
                                    child: Text(
                                      '工坊',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w500,
                                        color: HaloColors.inkMuted,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Divider(height: 1, color: HaloColors.hairline),
                    _SidebarFooter(
                      state: s,
                      logOpen: _logDrawerOpen,
                      onToggleLog: () => setState(() => _logDrawerOpen = !_logDrawerOpen),
                      onJumpConnect: () => _selectTab(0),
                    ),
                  ],
                ),
              ),
              // Main workspace
              Expanded(
                child: Column(
                  children: [
                    FramelessTitleStrip(
                      leading: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            activeSpec.group,
                            style: TextStyle(fontSize: 12, color: HaloColors.inkMuted),
                          ),
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: 6),
                            child: Text('/', style: TextStyle(fontSize: 12, color: HaloColors.hairlineStrong)),
                          ),
                          Text(
                            activeSpec.label,
                            style: TextStyle(fontSize: 12, color: HaloColors.ink, fontWeight: FontWeight.w500),
                          ),
                        ],
                      ),
                      trailing: s.systemProxyActive
                          ? Tooltip(
                              message: '检测到本地代理环境变量，连相机热点超时请确认绕过私网 IP',
                              child: GlassBadge(
                                label: '代理活跃',
                                color: HaloColors.warn,
                                dot: true,
                              ),
                            )
                          : null,
                    ),
                    Expanded(
                      child: IndexedStack(
                        index: _selected,
                        children: [
                          for (final page in pages)
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                              child: page,
                            ),
                        ],
                      ),
                    ),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 220),
                      curve: HaloMotion.silky,
                      child: _logDrawerOpen
                          ? Container(
                              decoration: BoxDecoration(
                                color: HaloColors.sidebar,
                                border: Border(
                                  top: BorderSide(color: HaloColors.hairline, width: 1),
                                ),
                              ),
                              padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(Icons.terminal_rounded, size: 14, color: HaloColors.tealBright),
                                      const SizedBox(width: 6),
                                      Text(
                                        '运行日志',
                                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: HaloColors.ink),
                                      ),
                                      const SizedBox(width: 8),
                                      GlassBadge(label: '${s.logs.length}'),
                                      const Spacer(),
                                      SpringPress(
                                        onTap: () => setState(() => _logDrawerOpen = false),
                                        child: Icon(Icons.keyboard_arrow_down_rounded, size: 18, color: HaloColors.inkMuted),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Container(
                                    height: 110,
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(8),
                                      color: HaloColors.surfaceSunken,
                                      border: Border.all(color: HaloColors.hairline),
                                    ),
                                    child: s.logs.isEmpty
                                        ? Center(
                                            child: Text('暂无日志', style: TextStyle(fontSize: 11.5, color: HaloColors.inkMuted)),
                                          )
                                        : ListView.builder(
                                            itemCount: s.logs.length,
                                            itemBuilder: (_, i) => Text(
                                              s.logs[i],
                                              style: TextStyle(
                                                fontFamily: 'JetBrainsMono',
                                                fontSize: 11.2,
                                                height: 1.5,
                                                color: HaloColors.inkSecondary,
                                              ),
                                            ),
                                          ),
                                  ),
                                ],
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SidebarNavRow extends StatefulWidget {
  const _SidebarNavRow({
    required this.spec,
    required this.selected,
    required this.onTap,
  });

  final _NavSpec spec;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SidebarNavRow> createState() => _SidebarNavRowState();
}

class _SidebarNavRowState extends State<_SidebarNavRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.selected;
    return SpringPress(
      pressedScale: 0.975,
      onTap: widget.onTap,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.only(left: 12, right: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: !active && _hovered ? HaloColors.navHover : Colors.transparent,
          ),
          child: Row(
            children: [
              Icon(
                active ? widget.spec.activeIcon : widget.spec.icon,
                size: 16.5,
                color: active ? HaloColors.tealBright : HaloColors.inkMuted,
              ),
              const SizedBox(width: 9),
              Text(
                widget.spec.label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: active ? FontWeight.w500 : FontWeight.w400,
                  color: active ? HaloColors.ink : HaloColors.inkSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SidebarFooter extends StatelessWidget {
  const _SidebarFooter({
    required this.state,
    required this.logOpen,
    required this.onToggleLog,
    required this.onJumpConnect,
  });

  final StudioState state;
  final bool logOpen;
  final VoidCallback onToggleLog;
  final VoidCallback onJumpConnect;

  @override
  Widget build(BuildContext context) {
    final connected = state.isWifiConnected;
    final hasCard = state.activeCard != null;
    final dotColor = connected
        ? HaloColors.ok
        : hasCard
            ? HaloColors.tealBright
            : HaloColors.inkMuted;
    final title = connected
        ? '相机已连接'
        : hasCard
            ? 'SD 卡已就绪'
            : '未连接相机';
    final sub = connected
        ? '${state.cameraHost}:15740'
        : hasCard
            ? state.selectedCardRoot!
            : '点击配置连接';

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      child: Column(
        children: [
          SpringPress(
            onTap: onJumpConnect,
            pressedScale: 0.98,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: dotColor),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: HaloColors.ink)),
                        Text(
                          sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 10.5, color: HaloColors.inkMuted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(2.5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: HaloColors.surfaceSunken,
              border: Border.all(color: HaloColors.hairline),
            ),
            child: Row(
              children: [
                for (final (pref, icon) in const [
                  (HaloThemePref.light, Icons.light_mode_outlined),
                  (HaloThemePref.dark, Icons.dark_mode_outlined),
                  (HaloThemePref.system, Icons.brightness_auto_outlined),
                ])
                  Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: () => state.setThemePref(pref),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        padding: const EdgeInsets.symmetric(vertical: 4.5),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(6),
                          color: state.themePref == pref ? HaloColors.navActive : Colors.transparent,
                          border: state.themePref == pref
                              ? Border.all(color: HaloColors.hairlineStrong, width: 0.8)
                              : null,
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              icon,
                              size: 12,
                              color: state.themePref == pref ? HaloColors.tealBright : HaloColors.inkMuted,
                            ),
                            const SizedBox(width: 3.5),
                            Text(
                              pref.label,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: state.themePref == pref ? FontWeight.w600 : FontWeight.w400,
                                color: state.themePref == pref ? HaloColors.ink : HaloColors.inkMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          SpringPress(
            onTap: onToggleLog,
            pressedScale: 0.98,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(7),
                color: logOpen ? HaloColors.navActive : Colors.transparent,
                border: Border.all(color: HaloColors.hairline),
              ),
              child: Row(
                children: [
                  Icon(Icons.terminal_rounded, size: 13.5, color: HaloColors.inkMuted),
                  const SizedBox(width: 6),
                  Text(
                    logOpen ? '收起日志' : '运行日志',
                    style: TextStyle(fontSize: 11.5, color: HaloColors.inkSecondary),
                  ),
                  const Spacer(),
                  Text(
                    '${state.logs.length}',
                    style: TextStyle(fontSize: 11, fontFamily: 'JetBrainsMono', color: HaloColors.inkMuted),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    logOpen ? Icons.expand_more_rounded : Icons.expand_less_rounded,
                    size: 14,
                    color: HaloColors.inkMuted,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
