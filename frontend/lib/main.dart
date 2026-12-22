import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

import 'api.dart';
import 'build_config.dart';
import 'design.dart';
import 'navigation.dart';
import 'scene/scene.dart';

part 'resources.dart';

void main() => runApp(const CampusApp());

class CampusApp extends StatefulWidget {
  const CampusApp({super.key});
  @override
  State<CampusApp> createState() => _CampusAppState();
}

class _CampusAppState extends State<CampusApp> {
  late bool darkMode = loadSavedDarkMode();

  void toggleTheme() {
    setState(() => darkMode = !darkMode);
    saveDarkMode(darkMode);
  }

  ThemeData _buildTheme(bool dark) {
    final p = CampusPalette(dark);
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF71717A),
      brightness: dark ? Brightness.dark : Brightness.light,
      primary: p.ink,
      onPrimary: dark ? const Color(0xFF141416) : Colors.white,
      secondary: p.ink,
      surface: dark ? const Color(0xFF1C1C1E) : const Color(0xFFFFFFFF),
      surfaceContainerHighest:
          dark ? const Color(0xFF2C2C2E) : const Color(0xFFE5E5EA),
    );
    return ThemeData(
      useMaterial3: true,
      brightness: dark ? Brightness.dark : Brightness.light,
      fontFamily: 'Campus Sans',
      colorScheme: scheme,
      scaffoldBackgroundColor: p.solidPageBg,
      dividerColor: p.line,
      chipTheme: ChipThemeData(
        backgroundColor: p.inputFill,
        selectedColor: p.accentSoft,
        side: BorderSide(color: p.solidCardBorder),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        labelStyle: TextStyle(fontSize: 14.5, color: p.muted, fontWeight: FontWeight.w500),
        secondaryLabelStyle: TextStyle(fontSize: 14.5, color: p.ink, fontWeight: FontWeight.w700),
        checkmarkColor: p.ink,
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: p.ink,
        thumbColor: p.ink,
        inactiveTrackColor: p.line,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected)
              ? (dark ? const Color(0xFF141416) : Colors.white)
              : p.muted,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? p.ink : p.inputFill,
        ),
      ),
      textTheme: TextTheme(
        bodyMedium: TextStyle(fontSize: 16, color: p.ink),
        bodyLarge: TextStyle(fontSize: 17, color: p.ink),
        labelLarge: TextStyle(fontSize: 16, color: p.ink),
        bodySmall: TextStyle(fontSize: 14, color: p.muted),
        labelSmall: TextStyle(fontSize: 14, color: p.muted),
        labelMedium: TextStyle(fontSize: 15, color: p.ink),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.inputFill,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: p.glassBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: p.glassBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: p.accent, width: 1.5),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: BuildConfig.appName,
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    debugShowCheckedModeBanner: false,
    theme: _buildTheme(false),
    darkTheme: _buildTheme(true),
    themeMode: darkMode ? ThemeMode.dark : ThemeMode.light,
    home: Campus(darkMode: darkMode, onToggleTheme: toggleTheme),
  );
}

class Campus extends StatefulWidget {
  final bool darkMode;
  final VoidCallback onToggleTheme;
  const Campus({
    super.key,
    required this.darkMode,
    required this.onToggleTheme,
  });
  @override
  State<Campus> createState() => _Campus();
}

// 6 full-screen pages (navigation & heatmap are floating frosted-glass popovers over the 3D scene)
const pages = ['建筑目录', '我的课表', '教室资源', '预约管理', '设施报修', '公告'];
const icons = [
  Icons.apartment_rounded,
  Icons.calendar_month_outlined,
  Icons.meeting_room_outlined,
  Icons.event_available_outlined,
  Icons.build_outlined,
  Icons.campaign_outlined,
];

String day(DateTime d) => d.toIso8601String().substring(0, 10);
String clock(int m) =>
    '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';
String roleLabel(String? r) => switch (r) {
  'admin' => '管理员',
  'teacher' => '教师',
  'student' => '学生',
  _ => '访客',
};

class _Campus extends State<Campus> with TickerProviderStateMixin {
  void updateView(VoidCallback update) {
    if (mounted) setState(update);
  }

  CampusPalette get pal => CampusPalette(widget.darkMode);

  final api = CampusApi();
  RowData? data;
  String error = '',
      selected = '',
      query = '',
      category = '全部',
      roomBuilding = '',
      roomQuery = '',
      roomDevice = '',
      routeA = 'main',
      routeB = 'arts';
  int page = 0,
      heatTab = 0,
      hour = DateTime.now().hour,
      start = 540,
      end = 660,
      capacity = 0,
      floor = 0,
      focus = 0,
      navFocus = 0;
  DateTime date = DateTime.now();
  bool heat = false,
      heatExpanded = false,
      navOpen = false,
      navigating = false,
      profileOpen = false,
      settingsOpen = false,
      onlyFree = false,
      sidebarOpen = true,
      uiHovering = false;
  double navButtonY = 230;
  Timer? timer, syncTimer;
  int requestVersion = 0;
  final scaffold = GlobalKey<ScaffoldState>();

  late final AnimationController reveal = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 620),
    reverseDuration: const Duration(milliseconds: 420),
    value: 0,
  );
  late final AnimationController navCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
    reverseDuration: const Duration(milliseconds: 220),
  );
  late final AnimationController heatCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
    reverseDuration: const Duration(milliseconds: 220),
  );
  late final AnimationController profileCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
    reverseDuration: const Duration(milliseconds: 200),
  );
  late final AnimationController settingsCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
    reverseDuration: const Duration(milliseconds: 200),
  );

  Offset revealCenter = Offset.zero;

  List<RowData> rows(String k) => List<RowData>.from(data?[k] ?? []);
  bool get signed => data?['user'] != null;
  bool get admin => data?['admin'] == true;
  bool get teacher => data?['teacher'] == true;
  String get currentRole => (data?['role'] as String?) ?? '';

  List<int> get visiblePageIndices {
    if (!signed || currentRole.isEmpty) {
      // 访客：建筑目录(0)、教室资源(2)、公告(5)（看不见设施报修、课表、预约；可见校园导航与人流热力）
      return const [0, 2, 5];
    }
    if (admin) {
      // 管理员：建筑目录(0)、教室管理(2)、预约审核(3)、报修工单(4)、公告管理(5)
      return const [0, 2, 3, 4, 5];
    }
    // 学生与教师：建筑目录(0)、课表(1)、教室资源(2)、我的预约(3)、设施报修(4)、公告(5)
    return const [0, 1, 2, 3, 4, 5];
  }

  String pageTitle(int i) => switch ((currentRole, i)) {
    ('admin', 2) => '教室管理',
    ('admin', 3) => '预约审核',
    ('admin', 4) => '报修工单',
    ('admin', 5) => '公告管理',
    ('teacher', 1) => '授课课表',
    ('teacher', 3) => '我的预约',
    ('teacher', 5) => '公告管理',
    ('student', 3) => '我的预约',
    ('student', 5) => '校园公告',
    _ => pages[i],
  };

  List<RowData> get classes => rows('classes');
  String className(String id) {
    if (id.isEmpty) return '未分配班级';
    final c = classes.firstWhere((c) => c['id'] == id, orElse: () => {});
    return c['name'] ?? id;
  }

  String get userRealOrAccount {
    final user = data?['user'] as String?;
    if (user == null) return '访客';
    final real = (data?['realName'] as String?) ?? '';
    return real.isNotEmpty ? real : user;
  }

  String get displayName {
    if (!signed) return '访客 · 点击登录';
    return '${roleLabel(currentRole)} · $userRealOrAccount';
  }

  List<RowData> get buildings => rows('buildings');
  List<RowData> get rooms => rows('rooms');
  RowData building(String id) =>
      buildings.firstWhere((b) => b['id'] == id, orElse: () => {});
  String buildingName(String id) => building(id)['name'] ?? id;
  String roomName(String id) {
    final r = rooms.firstWhere((r) => r['id'] == id, orElse: () => {});
    return r.isEmpty ? '整栋建筑' : '${buildingName(r['building'])} · ${r['name']}';
  }

  bool get isScenePaused =>
      (page != 0 && reveal.status == AnimationStatus.completed) ||
      reveal.isAnimating ||
      navCtrl.isAnimating ||
      heatCtrl.isAnimating ||
      settingsCtrl.isAnimating ||
      uiHovering;

  Widget wrapUiPauseRegion(Widget child) => MouseRegion(
    onEnter: (_) {
      if (!uiHovering) setState(() => uiHovering = true);
    },
    onExit: (_) {
      if (uiHovering) setState(() => uiHovering = false);
    },
    child: child,
  );

  @override
  void initState() {
    super.initState();
    for (final ctrl in [reveal, navCtrl, heatCtrl]) {
      ctrl.addStatusListener((_) {
        if (mounted) setState(() {});
      });
    }
    refresh();
    syncTimer = Timer.periodic(const Duration(seconds: 30), (_) => refresh());
  }

  @override
  void dispose() {
    timer?.cancel();
    syncTimer?.cancel();
    reveal.dispose();
    navCtrl.dispose();
    heatCtrl.dispose();
    profileCtrl.dispose();
    settingsCtrl.dispose();
    api.client.close();
    super.dispose();
  }

  Future<void> refresh() async {
    final version = ++requestVersion;
    try {
      final fresh = await api.state();
      if (mounted && version == requestVersion) {
        setState(() {
          data = fresh;
          error = '';
          if (page != 0 && !visiblePageIndices.contains(page - 1)) {
            page = 0;
            reveal.value = 0;
          }
        });
      }
    } catch (e) {
      if (mounted && version == requestVersion) {
        setState(() => error = '校园服务连接失败');
      }
    }
  }

  void message(String s) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s), behavior: SnackBarBehavior.floating),
      );
    }
  }

  Future<bool> submit(String path, RowData body) async {
    try {
      await api.send(path, body);
      await refresh();
      return true;
    } catch (e) {
      message(e.toString().replaceFirst('Exception: ', ''));
      return false;
    }
  }

  /// Portrait mode visible main pages (Announcement index 5 is merged into Settings secondary menu!)
  List<int> get portraitPageIndices =>
      visiblePageIndices.where((i) => i != 5).toList();

  String shortPageTitle(int i) => switch ((currentRole, i)) {
    (_, 0) => '建筑',
    ('teacher', 1) => '授课',
    (_, 1) => '课表',
    (_, 2) => '教室',
    (_, 3) => '预约',
    ('admin', 4) => '工单',
    (_, 4) => '报修',
    (_, 5) => '公告',
    _ => pageTitle(i),
  };

  void toggleSettingsPopover() {
    if (settingsOpen) {
      closeSettingsPopover();
    } else {
      closeNavPopover();
      closeProfilePopover();
      setState(() => settingsOpen = true);
      settingsCtrl.forward(from: 0);
    }
  }

  void closeSettingsPopover() {
    if (!settingsOpen) return;
    if (settingsCtrl.value > 0) {
      settingsCtrl.reverse().whenComplete(() {
        if (mounted && settingsCtrl.status == AnimationStatus.dismissed) {
          setState(() => settingsOpen = false);
        }
      });
    } else {
      setState(() => settingsOpen = false);
    }
  }

  void go(int p, {Offset? from}) {
    if (from != null) revealCenter = from;
    if (p != 0) {
      closeNavPopover();
      closeProfilePopover();
      closeSettingsPopover();
    }
    if (p == page) return;
    if (p == 0) {
      reveal.reverse().whenComplete(() {
        if (mounted) setState(() => page = 0);
      });
    } else if (page == 0) {
      setState(() => page = p);
      reveal.forward(from: 0);
    } else {
      setState(() => page = p);
    }
  }

  void toggleNavPopover({double? anchorY}) {
    if (anchorY != null) navButtonY = anchorY;
    if (navOpen) {
      closeNavPopover();
    } else {
      closeProfilePopover();
      closeSettingsPopover();
      if (page != 0) go(0);
      setState(() => navOpen = true);
      navCtrl.forward(from: 0);
    }
  }

  void closeNavPopover() {
    if (!navOpen) return;
    navCtrl.reverse().whenComplete(() {
      if (mounted && navCtrl.status == AnimationStatus.dismissed) {
        setState(() => navOpen = false);
      }
    });
  }

  void startNavigation() {
    if (routeA == routeB) {
      message('起点与终点不能相同');
      return;
    }
    setState(() {
      navigating = true;
      navFocus++;
    });
  }

  void stopNavigation() {
    setState(() => navigating = false);
  }

  void toggleHeat() {
    closeProfilePopover();
    closeSettingsPopover();
    if (heat) {
      timer?.cancel();
      timer = null;
      heatCtrl.reverse().whenComplete(() {
        if (mounted && heatCtrl.status == AnimationStatus.dismissed) {
          setState(() => heat = false);
        }
      });
    } else {
      if (page != 0) go(0);
      setState(() => heat = true);
      heatCtrl.forward(from: 0);
    }
  }

  void toggleProfile({required bool narrow}) {
    if (!signed) {
      account();
      return;
    }
    if (!narrow && sidebarOpen) {
      setState(() => profileOpen = !profileOpen);
      return;
    }
    if (profileOpen) {
      closeProfilePopover();
    } else {
      closeNavPopover();
      setState(() => profileOpen = true);
      profileCtrl.forward(from: 0);
    }
  }

  void closeProfilePopover() {
    if (!profileOpen) return;
    if (profileCtrl.value > 0) {
      profileCtrl.reverse().whenComplete(() {
        if (mounted && profileCtrl.status == AnimationStatus.dismissed) {
          setState(() => profileOpen = false);
        }
      });
    } else {
      setState(() => profileOpen = false);
    }
  }

  void choose(String id, {bool locate = false}) {
    setState(() {
      selected = id;
      if (locate) focus++;
    });
  }

  int people(RowData b, int h) {
    final peak =
        {
          '教学': 10,
          '生活': 21,
          '餐饮': 12,
          '运动': 17,
          '文体': 16,
          '交通': 8,
        }[b['kind']] ??
        14;
    return (50 +
            (b['x'] + 430) * .14 +
            520 * math.exp(-math.pow((h - peak) / 3.1, 2)))
        .round();
  }

  String status(RowData r, DateTime d, int a, int e) {
    if (rows('maintenance').any(
      (x) =>
          x['building'] == r['building'] &&
          (x['room'] == '' || x['room'] == r['id']),
    )) {
      return '维护中';
    }
    bool overlap(RowData x) =>
        x['room'] == r['id'] && x['start'] < e && x['end'] > a;
    if (rows('courses').any((x) => x['day'] == d.weekday && overlap(x))) {
      return '上课';
    }
    if (rows('busy').any((x) => x['date'] == day(d) && overlap(x))) {
      return '已预约';
    }
    return '空闲';
  }

  Color statusColor(String s) => switch (s) {
    '空闲' => pal.freeColor,
    '维护中' => pal.warnColor,
    _ => pal.busyColor,
  };

  List<List<double>> currentRoutePoints() => CampusNavigator.findRoute(
    routeA,
    routeB,
    building(routeA),
    building(routeB),
  );

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final narrow = size.width < 820 || size.height > size.width * 1.05;
    final maxR = math.sqrt(
      size.width * size.width + size.height * size.height,
    );
    return Scaffold(
      key: scaffold,
      body: Stack(
        children: [
          // Keep CampusScene outside reveal AnimatedBuilder so page animations never rebuild or choke WebGL
          Positioned.fill(
            key: const ValueKey('campus-3d-scene'),
            child: RepaintBoundary(child: scene()),
          ),
          Positioned.fill(
            key: const ValueKey('campus-hud-overlay'),
            child: modelOverlay(narrow, size),
          ),
          if (page != 0)
            Positioned.fill(
              key: const ValueKey('campus-content-reveal'),
              child: AnimatedBuilder(
                animation: reveal,
                builder: (context, _) {
                  final raw = reveal.value;
                  final radiusT = Curves.easeOutCubic.transform(raw);
                  final opacityT =
                      Curves.easeOut.transform((raw * 1.3).clamp(0.0, 1.0));
                  // Smoothly transitions from translucent (0.20) to 100% solid opaque (1.0)
                  final solidAlpha =
                      lerpDouble(0.20, 1.0, Curves.easeInOutCubic.transform(raw))!;
                  return IgnorePointer(
                    ignoring: reveal.status == AnimationStatus.reverse,
                    child: Opacity(
                      opacity: opacityT,
                      child: ClipPath(
                        clipper: _CircleClipper(revealCenter, radiusT * maxR),
                        child: PointerInterceptor(
                          child: contentPage(narrow, solidAlpha),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget scene() => CampusScene(
    config: {
      'buildings': [
        for (final b in buildings) {...b, 'people': people(b, hour)},
      ],
      'selected': selected,
      'hour': hour,
      'heat': heat,
      'dark': widget.darkMode,
      'paused': isScenePaused,
      'focus': focus,
      'navFocus': navFocus,
      'route': navigating ? currentRoutePoints() : const [],
    },
    onEvent: (e) {
      if (e['kind'] == 'select') {
        choose(e['id']);
        if (page == 0) buildingDetails(building(e['id']));
      }
      if (e['kind'] == 'layer') setState(() => heat = e['heat']);
    },
  );

  Widget modelOverlay(bool narrow, Size screenSize) {
    final navW = sidebarOpen ? 256.0 : 66.0;
    // In portrait mode, if logged-in role has >2 main tabs, split Navigation & Heatmap into a compact top-of-dock layer pill so every button always fits 100% on any screen width!
    final splitPortraitMapTools = narrow && portraitPageIndices.length > 2;
    final portraitPopupBottom = splitPortraitMapTools ? 148.0 : 96.0;
    return Stack(
      children: [
        // 1. Floating Heat Analysis + Timeline Panel
        if (heat)
          Positioned(
            key: const ValueKey('overlay-heat-panel'),
            bottom: narrow ? portraitPopupBottom : 16,
            left: narrow ? 12 : navW + 28,
            right: narrow ? 12 : 16,
            child: FadeTransition(
              opacity: CurvedAnimation(
                parent: heatCtrl,
                curve: Curves.easeOutCubic,
              ),
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0, 0.16),
                  end: Offset.zero,
                ).animate(
                  CurvedAnimation(parent: heatCtrl, curve: Curves.easeOutCubic),
                ),
                child: PointerInterceptor(
                  child: wrapUiPauseRegion(heatOverlayPanel(narrow)),
                ),
              ),
            ),
          ),

        // 2. Extended Campus Navigation Frosted Mini-Window
        if (navOpen)
          Positioned(
            key: const ValueKey('overlay-nav-popover'),
            left: narrow ? 12 : navW + 26,
            right: narrow ? 12 : null,
            width: narrow ? null : 356,
            top: narrow
                ? null
                : (navButtonY - 36).clamp(
                    16.0,
                    math.max(16.0, screenSize.height - 370),
                  ),
            bottom: narrow ? portraitPopupBottom : null,
            child: FadeTransition(
              opacity: CurvedAnimation(
                parent: navCtrl,
                curve: Curves.easeOutCubic,
              ),
              child: ScaleTransition(
                alignment:
                    narrow ? Alignment.bottomCenter : Alignment.topLeft,
                scale: CurvedAnimation(
                  parent: navCtrl,
                  curve: Curves.easeOutBack,
                  reverseCurve: Curves.easeInCubic,
                ),
                child: PointerInterceptor(
                  child: wrapUiPauseRegion(navigationMiniWindow()),
                ),
              ),
            ),
          ),

        // 3a. Portrait Settings Secondary Menu (integrates 登录/个人信息 + 校园公告 + 明暗调整)
        if (settingsOpen && narrow)
          Positioned(
            key: const ValueKey('overlay-portrait-settings'),
            left: 12,
            right: 12,
            bottom: portraitPopupBottom,
            child: FadeTransition(
              opacity: CurvedAnimation(
                parent: settingsCtrl,
                curve: Curves.easeOutCubic,
              ),
              child: ScaleTransition(
                alignment: Alignment.bottomRight,
                scale: CurvedAnimation(
                  parent: settingsCtrl,
                  curve: Curves.easeOutBack,
                  reverseCurve: Curves.easeInCubic,
                ),
                child: PointerInterceptor(
                  child: wrapUiPauseRegion(portraitSettingsSheet()),
                ),
              ),
            ),
          ),

        // 3b. Desktop Collapsed-Sidebar Profile Popover
        if (profileOpen && !narrow && !sidebarOpen && signed)
          Positioned(
            key: const ValueKey('overlay-profile-popover'),
            left: navW + 26,
            width: 310,
            bottom: 16,
            child: FadeTransition(
              opacity: CurvedAnimation(
                parent: profileCtrl,
                curve: Curves.easeOutCubic,
              ),
              child: ScaleTransition(
                alignment: Alignment.bottomLeft,
                scale: CurvedAnimation(
                  parent: profileCtrl,
                  curve: Curves.easeOutBack,
                  reverseCurve: Curves.easeInCubic,
                ),
                child: PointerInterceptor(
                  child: wrapUiPauseRegion(
                    Glass(
                      radius: 24,
                      padding: const EdgeInsets.all(16),
                      profileDetailsContent(inPopover: true),
                    ),
                  ),
                ),
              ),
            ),
          ),

        // 4. Active navigation compact pill when mini-window is collapsed
        if (navigating && !navOpen)
          Positioned(
            key: const ValueKey('overlay-nav-pill'),
            top: 16,
            right: 16,
            child: PointerInterceptor(
              child: wrapUiPauseRegion(
                Glass(
                  radius: 20,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.navigation_rounded, size: 18, color: pal.ink),
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: () => toggleNavPopover(),
                        child: label(
                          '${buildingName(routeA)} → ${buildingName(routeB)}',
                          size: 15,
                          weight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 10),
                      GlassButton(
                        compact: true,
                        text: '结束',
                        onPressed: stopNavigation,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

        // 5. Navigation Dock (Portrait: Guaranteed 100% Fit Non-Scrolling Liquid Glass Capsule + Settings Secondary Menu)
        if (narrow)
          Align(
            key: const ValueKey('overlay-bottom-dock'),
            alignment: Alignment.bottomCenter,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (splitPortraitMapTools)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: PointerInterceptor(
                          child: wrapUiPauseRegion(
                            Glass(
                              radius: 24,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 4,
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _compactToolPill(
                                    icon: Icons.alt_route_rounded,
                                    title: navigating ? '导航中' : '导航',
                                    active: navOpen || navigating,
                                    onTap: () => toggleNavPopover(),
                                  ),
                                  const SizedBox(width: 4),
                                  _compactToolPill(
                                    icon: heat
                                        ? Icons.thermostat_rounded
                                        : Icons.layers_outlined,
                                    title: '热力',
                                    active: heat,
                                    onTap: toggleHeat,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    PointerInterceptor(
                      child: wrapUiPauseRegion(
                        Glass(
                          radius: 36,
                          bottomNav(includeMapTools: !splitPortraitMapTools),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          )
        else
          AnimatedPositioned(
            key: const ValueKey('overlay-left-sidebar'),
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
            top: 16,
            left: 16,
            bottom: 16,
            width: navW,
            child: PointerInterceptor(
              child: wrapUiPauseRegion(navDock()),
            ),
          ),
      ],
    );
  }

  Widget navDock() {
    final indices = visiblePageIndices;
    return Glass(
      blurScene: true,
      radius: 24,
      AnimatedSwitcher(
        duration: const Duration(milliseconds: 240),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        child: !sidebarOpen
            ? SizedBox(
                key: const ValueKey('collapsed'),
                width: 66,
                child: Column(
                  children: [
                    const SizedBox(height: 8),
                    IconButton(
                      tooltip: '展开导航栏',
                      onPressed: () => setState(() => sidebarOpen = true),
                      icon: Icon(Icons.menu_rounded, color: pal.ink),
                    ),
                    IconButton(
                      tooltip: widget.darkMode ? '切换亮色主题' : '切换暗色主题',
                      onPressed: widget.onToggleTheme,
                      icon: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 240),
                        child: Icon(
                          widget.darkMode
                              ? Icons.light_mode_rounded
                              : Icons.dark_mode_outlined,
                          key: ValueKey(widget.darkMode),
                          size: 20,
                          color: pal.muted,
                        ),
                      ),
                    ),
                    Divider(height: 12, indent: 12, endIndent: 12, color: pal.line),
                    Expanded(
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            for (final i in indices)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 2),
                                child: Builder(
                                  builder: (btnCtx) => IconButton(
                                    tooltip: pageTitle(i),
                                    onPressed: () {
                                      final box =
                                          btnCtx.findRenderObject() as RenderBox?;
                                      final pos = box?.localToGlobal(
                                        box.size.center(Offset.zero),
                                      );
                                      go(i + 1, from: pos);
                                    },
                                    icon: Icon(
                                      icons[i],
                                      color: page == i + 1
                                          ? pal.accent
                                          : pal.muted,
                                    ),
                                  ),
                                ),
                              ),
                            Builder(
                              builder: (btnCtx) => IconButton(
                                tooltip: '校园导航',
                                onPressed: () {
                                  final box =
                                      btnCtx.findRenderObject() as RenderBox?;
                                  final pos =
                                      box?.localToGlobal(Offset.zero).dy ?? 220;
                                  toggleNavPopover(anchorY: pos);
                                },
                                icon: Icon(
                                  Icons.alt_route_rounded,
                                  color: (navOpen || navigating)
                                      ? pal.accent
                                      : pal.muted,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: heat ? '关闭人流热力' : '人流热力',
                              onPressed: toggleHeat,
                              icon: Icon(
                                heat
                                    ? Icons.thermostat_rounded
                                    : Icons.layers_outlined,
                                color: heat ? pal.accent : pal.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Divider(height: 12, indent: 12, endIndent: 12, color: pal.line),
                    IconButton(
                      tooltip: displayName,
                      onPressed: () => toggleProfile(narrow: false),
                      icon: Icon(
                        signed
                            ? Icons.account_circle_rounded
                            : Icons.login_rounded,
                        color: signed ? pal.accent : pal.muted,
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                ),
              )
            : SizedBox(
                key: const ValueKey('expanded'),
                width: 256,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                      child: Row(
                        children: [
                          Icon(
                            Icons.layers_rounded,
                            color: pal.accent,
                            size: 22,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: label(
                              '校园图景',
                              size: 17,
                              weight: FontWeight.w700,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: widget.darkMode ? '切换亮色主题' : '切换暗色主题',
                            onPressed: widget.onToggleTheme,
                            icon: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 240),
                              transitionBuilder: (c, a) => RotationTransition(
                                turns: Tween(begin: 0.75, end: 1.0).animate(a),
                                child: FadeTransition(opacity: a, child: c),
                              ),
                              child: Icon(
                                widget.darkMode
                                    ? Icons.light_mode_rounded
                                    : Icons.dark_mode_outlined,
                                key: ValueKey(widget.darkMode),
                                size: 20,
                                color: pal.muted,
                              ),
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: '收起导航栏',
                            onPressed: () => setState(() {
                              sidebarOpen = false;
                              profileOpen = false;
                            }),
                            icon: Icon(
                              Icons.menu_open_rounded,
                              color: pal.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(child: navList()),
                  ],
                ),
              ),
      ),
    );
  }

  Widget navList() => Column(
    children: [
      Expanded(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          children: [
            for (final i in visiblePageIndices) navItem(i),
            Divider(height: 18, color: pal.line),
            // 校园导航（点击从按钮延伸出半透明磨砂小窗口）
            Builder(
              builder: (btnCtx) => _sidebarEntry(
                icon: Icons.alt_route_rounded,
                title: navigating ? '校园导航 · 导航中' : '校园导航',
                active: navOpen || navigating,
                trailing: Icon(
                  navOpen
                      ? Icons.keyboard_arrow_left_rounded
                      : Icons.chevron_right_rounded,
                  size: 19,
                  color: (navOpen || navigating) ? pal.accent : pal.muted,
                ),
                onTapDown: (_) {
                  final box = btnCtx.findRenderObject() as RenderBox?;
                  if (box != null) {
                    navButtonY = box.localToGlobal(Offset.zero).dy;
                  }
                },
                onTap: () => toggleNavPopover(),
              ),
            ),
            // 人流热力（合并原人流热力与人流分析）
            _sidebarEntry(
              icon: heat ? Icons.thermostat_rounded : Icons.layers_outlined,
              title: heat ? '人流热力 · 已开启' : '人流热力',
              active: heat,
              onTap: toggleHeat,
            ),
          ],
        ),
      ),
      Divider(height: 1, color: pal.line),
      sidebarAccountSection(),
    ],
  );

  Widget _sidebarEntry({
    required IconData icon,
    required String title,
    required bool active,
    required VoidCallback onTap,
    GestureTapDownCallback? onTapDown,
    Widget? trailing,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 5),
    child: Material(
      color: Colors.transparent,
      child: InkWell(
        onTapDown: onTapDown,
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: active ? pal.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Row(
            children: [
              Icon(icon, size: 21, color: active ? pal.ink : pal.muted),
              const SizedBox(width: 12),
              Expanded(
                child: label(
                  title,
                  size: 15.5,
                  color: active ? pal.ink : pal.muted,
                  weight: active ? FontWeight.w700 : FontWeight.w500,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (trailing != null) trailing,
            ],
          ),
        ),
      ),
    ),
  );

  Widget navItem(int i) {
    final p = i + 1;
    return _sidebarEntry(
      icon: icons[i],
      title: pageTitle(i),
      active: page == p,
      onTapDown: (d) => revealCenter = d.globalPosition,
      onTap: () => go(p),
    );
  }

  /// Merged Login & Expandable Personal Profile Card inside the left sidebar.
  Widget sidebarAccountSection() {
    return AnimatedSize(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => toggleProfile(narrow: false),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: pal.cardFill,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: pal.glassBorder),
                  ),
                  child: Row(
                    children: [
                      CircleAvatar(
                        radius: 17,
                        backgroundColor: pal.accentSoft,
                        child: Icon(
                          signed
                              ? Icons.person_rounded
                              : Icons.login_rounded,
                          size: 19,
                          color: pal.accent,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: label(
                          signed
                              ? '$userRealOrAccount · ${roleLabel(currentRole)}'
                              : '登录 / 注册',
                          size: 16,
                          weight: FontWeight.w700,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (signed)
                        AnimatedRotation(
                          turns: profileOpen ? 0.5 : 0.0,
                          duration: const Duration(milliseconds: 220),
                          child: Icon(
                            Icons.expand_less_rounded,
                            size: 20,
                            color: pal.muted,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (signed && profileOpen) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: pal.cardFill,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: pal.glassBorder),
                ),
                child: profileDetailsContent(inPopover: false),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget profileDetailsContent({required bool inPopover}) {
    final realName = (data?['realName'] as String?) ?? '';
    final user = (data?['user'] as String?) ?? '';
    final code = (data?['code'] as String?) ?? '';
    final cid = (data?['classId'] as String?) ?? '';
    final phone = (data?['phone'] as String?) ?? '';

    Widget infoRow(String k, String v) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 60,
            child: label(k, size: 15, color: pal.muted),
          ),
          Expanded(
            child: label(
              v.isEmpty ? '未填写' : v,
              size: 15,
              weight: FontWeight.w600,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (inPopover) ...[
          Row(
            children: [
              Expanded(
                child: label(
                  '个人信息 · ${roleLabel(currentRole)}',
                  size: 15,
                  weight: FontWeight.w700,
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: widget.darkMode ? '亮色主题' : '暗色主题',
                onPressed: widget.onToggleTheme,
                icon: Icon(
                  widget.darkMode
                      ? Icons.light_mode_rounded
                      : Icons.dark_mode_outlined,
                  size: 18,
                  color: pal.muted,
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: closeProfilePopover,
                icon: Icon(Icons.close_rounded, size: 18, color: pal.muted),
              ),
            ],
          ),
          Divider(height: 12, color: pal.line),
        ],
        infoRow('姓名', realName.isNotEmpty ? realName : user),
        if (currentRole == 'student') ...[
          infoRow('学号', code),
          infoRow('班级', className(cid)),
          infoRow('手机号', phone),
        ] else if (currentRole == 'teacher') ...[
          infoRow('工号', code),
          infoRow('手机号', phone),
        ] else ...[
          infoRow('账号', user),
          infoRow('手机号', phone),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            GlassButton(
              compact: true,
              icon: Icons.edit_outlined,
              text: '编辑资料',
              onPressed: () {
                if (inPopover) closeProfilePopover();
                editProfile();
              },
            ),
            GlassButton(
              compact: true,
              icon: Icons.lock_outline_rounded,
              text: '修改密码',
              onPressed: () {
                if (inPopover) closeProfilePopover();
                changePassword();
              },
            ),
            if (admin) ...[
              GlassButton(
                compact: true,
                text: '用户权限',
                onPressed: () {
                  if (inPopover) closeProfilePopover();
                  manageRoles();
                },
              ),
              GlassButton(
                compact: true,
                text: '班级管理',
                onPressed: () {
                  if (inPopover) closeProfilePopover();
                  manageClasses();
                },
              ),
            ],
            GlassButton(
              compact: true,
              icon: Icons.logout_rounded,
              text: '退出登录',
              onPressed: () async {
                closeProfilePopover();
                await submit('logout', {});
                message('已退出登录');
              },
            ),
          ],
        ),
      ],
    );
  }

  Widget _compactToolPill({
    required IconData icon,
    required String title,
    required bool active,
    required VoidCallback onTap,
  }) => InkWell(
    borderRadius: BorderRadius.circular(18),
    onTap: onTap,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: active ? pal.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: active ? pal.ink : pal.muted),
          const SizedBox(width: 5),
          Text(
            title,
            style: TextStyle(
              fontSize: 14,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: active ? pal.ink : pal.muted,
            ),
          ),
        ],
      ),
    ),
  );

  /// Portrait Bottom Dock: Uses Expanded + FittedBox so 100% of items ALWAYS fit simultaneously on any screen width without horizontal scrolling or clipping.
  Widget bottomNav({required bool includeMapTools}) => SizedBox(
    height: 68,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(
        children: [
          for (final i in portraitPageIndices)
            Expanded(
              child: _bottomNavItem(
                icon: icons[i],
                title: shortPageTitle(i),
                active: page == i + 1,
                onTapDown: (d) => revealCenter = d.globalPosition,
                onTap: () => go(i + 1),
              ),
            ),
          if (includeMapTools) ...[
            Expanded(
              child: _bottomNavItem(
                icon: Icons.alt_route_rounded,
                title: navigating ? '导航中' : '导航',
                active: navOpen || navigating,
                onTap: () => toggleNavPopover(),
              ),
            ),
            Expanded(
              child: _bottomNavItem(
                icon: heat ? Icons.thermostat_rounded : Icons.layers_outlined,
                title: '热力',
                active: heat,
                onTap: toggleHeat,
              ),
            ),
          ],
          Expanded(
            child: _bottomNavItem(
              icon: Icons.tune_rounded,
              title: '设置',
              active: settingsOpen || page == 6,
              onTap: toggleSettingsPopover,
            ),
          ),
        ],
      ),
    ),
  );

  Widget _bottomNavItem({
    required IconData icon,
    required String title,
    required bool active,
    required VoidCallback onTap,
    GestureTapDownCallback? onTapDown,
  }) => InkWell(
    borderRadius: BorderRadius.circular(28),
    onTapDown: onTapDown,
    onTap: onTap,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      decoration: BoxDecoration(
        color: active ? pal.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(28),
      ),
      alignment: Alignment.center,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 22, color: active ? pal.ink : pal.muted),
            const SizedBox(height: 2),
            Text(
              title,
              maxLines: 1,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                color: active ? pal.ink : pal.muted,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  /// Portrait Settings Secondary Menu integrating 登录/账户 + 校园公告 + 明暗调整.
  Widget portraitSettingsSheet() {
    final annCount = rows('announcements').length;
    final latestTitle = annCount > 0
        ? (rows('announcements').first['title'] as String? ?? '查看校园公告')
        : '暂无公告';
    return Glass(
      radius: 26,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.68,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.tune_rounded, size: 20, color: pal.ink),
                  const SizedBox(width: 8),
                  Expanded(
                    child: label('设置与服务', size: 18, weight: FontWeight.w700),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: closeSettingsPopover,
                    icon: Icon(Icons.close_rounded, size: 20, color: pal.muted),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // 1. Account / Login Section
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: pal.cardFill,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: pal.solidCardBorder),
                ),
                child: signed
                    ? profileDetailsContent(inPopover: false)
                    : InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () {
                          closeSettingsPopover();
                          account();
                        },
                        child: Row(
                          children: [
                            CircleAvatar(
                              radius: 18,
                              backgroundColor: pal.accentSoft,
                              child: Icon(
                                Icons.login_rounded,
                                size: 19,
                                color: pal.ink,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: label(
                                '登录 / 注册校园账户',
                                size: 16,
                                weight: FontWeight.w700,
                              ),
                            ),
                            Icon(
                              Icons.chevron_right_rounded,
                              color: pal.muted,
                            ),
                          ],
                        ),
                      ),
              ),
              const SizedBox(height: 10),

              // 2. Announcements Entry
              Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(18),
                  onTapDown: (d) => revealCenter = d.globalPosition,
                  onTap: () {
                    closeSettingsPopover();
                    go(6);
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 13,
                    ),
                    decoration: BoxDecoration(
                      color: pal.cardFill,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: pal.solidCardBorder),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.campaign_outlined,
                          size: 22,
                          color: pal.ink,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              label(
                                '${pageTitle(5)}（$annCount）',
                                size: 15.5,
                                weight: FontWeight.w700,
                              ),
                              label(
                                latestTitle,
                                size: 14,
                                color: pal.muted,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.chevron_right_rounded, color: pal.muted),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),

              // 3. Appearance Light / Dark Segmented Switch
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: pal.cardFill,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: pal.solidCardBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    label('外观模式', size: 15, weight: FontWeight.w700),
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: pal.inputFill,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(
                        children: [
                          for (final (isDarkOpt, title, icon) in [
                            (false, '浅色', Icons.light_mode_rounded),
                            (true, '深色', Icons.dark_mode_outlined),
                          ])
                            Expanded(
                              child: GestureDetector(
                                onTap: () {
                                  if (widget.darkMode != isDarkOpt) {
                                    widget.onToggleTheme();
                                  }
                                },
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 180),
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 9),
                                  decoration: BoxDecoration(
                                    color: widget.darkMode == isDarkOpt
                                        ? pal.solidCardBg
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(13),
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                        icon,
                                        size: 18,
                                        color: widget.darkMode == isDarkOpt
                                            ? pal.ink
                                            : pal.muted,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        title,
                                        style: TextStyle(
                                          fontSize: 15,
                                          fontWeight:
                                              widget.darkMode == isDarkOpt
                                                  ? FontWeight.w700
                                                  : FontWeight.w500,
                                          color: widget.darkMode == isDarkOpt
                                              ? pal.ink
                                              : pal.muted,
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
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Extended frosted-glass mini-window for Campus Navigation.
  Widget navigationMiniWindow() {
    final choices = {
      for (final b in buildings) b['id'] as String: b['name'] as String,
    };
    final pts = currentRoutePoints();
    final meters = CampusNavigator.routeDistanceMeters(pts).round();
    final minutes = math.max(1, (meters / 75).round());

    return Glass(
      blurScene: true,
      radius: 24,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.alt_route_rounded, color: pal.accent, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: label('校园导航', size: 18, weight: FontWeight.w700),
              ),
              if (navigating)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: pal.accentSoft,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: label(
                    '导航中',
                    size: 15,
                    color: pal.accent,
                    weight: FontWeight.w700,
                  ),
                ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: '收起窗口',
                onPressed: closeNavPopover,
                icon: Icon(Icons.close_rounded, size: 20, color: pal.muted),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Column(
                  children: [
                    drop('起点', routeA, choices, (s) {
                      setState(() {
                        routeA = s;
                        if (navigating && routeA != routeB) navFocus++;
                      });
                    }, expanded: true),
                    const SizedBox(height: 8),
                    drop('终点', routeB, choices, (s) {
                      setState(() {
                        routeB = s;
                        if (navigating && routeA != routeB) navFocus++;
                      });
                    }, expanded: true),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: '互换起点与终点',
                onPressed: () => setState(() {
                  final tmp = routeA;
                  routeA = routeB;
                  routeB = tmp;
                  if (navigating && routeA != routeB) navFocus++;
                }),
                icon: Icon(Icons.swap_vert_rounded, color: pal.accent),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: pal.cardFill,
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: pal.glassBorder),
            ),
            child: Row(
              children: [
                Icon(Icons.directions_walk_rounded, size: 19, color: pal.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: label(
                    routeA == routeB
                        ? '请选择不同的起点与终点'
                        : '沿校内道路/桥梁 · 约 $meters 米（步行约 $minutes 分钟）',
                    size: 15,
                    color: routeA == routeB ? pal.warnColor : pal.ink,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (navigating) ...[
                GlassButton(
                  icon: Icons.stop_circle_outlined,
                  text: '结束导航',
                  onPressed: stopNavigation,
                ),
                const SizedBox(width: 8),
              ],
              GlassButton(
                primary: true,
                icon: Icons.navigation_rounded,
                text: navigating ? '重新定位路线' : '开始导航',
                onPressed: routeA == routeB ? null : startNavigation,
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Merged Frosted-Glass Heatmap + Crowd Analytics Floating Panel.
  Widget heatOverlayPanel(bool narrow) => Glass(
    blurScene: true,
    radius: 22,
    padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
    AnimatedSize(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (heatExpanded) ...[
            Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final (idx, title) in [
                        (0, '实时概览'),
                        (1, '24h 趋势'),
                        (2, '区域排行'),
                      ])
                        GlassButton(
                          compact: true,
                          primary: heatTab == idx,
                          text: title,
                          onPressed: () => setState(() => heatTab = idx),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: '收起详情',
                  onPressed: () => setState(() => heatExpanded = false),
                  icon: Icon(
                    Icons.keyboard_arrow_down_rounded,
                    color: pal.muted,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (heatTab == 0)
              metricChips()
            else if (heatTab == 1)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 96,
                    child: CustomPaint(
                      painter: _Trend(
                        [
                          for (int h = 0; h < 24; h++)
                            buildings.fold<int>(0, (n, b) => n + people(b, h)),
                        ],
                        hour,
                        pal.accent,
                      ),
                    ),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      for (final h in [0, 6, 12, 18, 23])
                        label(clock(h * 60), size: 15, color: pal.muted),
                    ],
                  ),
                ],
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 190),
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      for (final b in ([...buildings]..sort(
                        (a, c) => people(c, hour).compareTo(people(a, hour)),
                      )))
                        bar(b['name'], people(b, hour), 700, '人'),
                    ],
                  ),
                ),
              ),
            Divider(height: 16, color: pal.line),
          ],
          Row(
            children: [
              Expanded(child: timeline()),
              GlassButton(
                compact: true,
                icon: heatExpanded
                    ? Icons.expand_more_rounded
                    : Icons.insights_rounded,
                text: heatExpanded ? '收起数据' : '人流数据',
                onPressed: () => setState(() => heatExpanded = !heatExpanded),
              ),
              const SizedBox(width: 6),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: '关闭人流热力',
                onPressed: toggleHeat,
                icon: Icon(Icons.close_rounded, size: 20, color: pal.muted),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  Widget metricChips() {
    final now = DateTime.now(), m = now.hour * 60 + now.minute;
    final free = rooms.where((r) => status(r, now, m, m + 1) == '空闲').length;
    final items = [
      (buildings.length, '校园建筑', Icons.apartment_rounded),
      (rooms.length, '教学教室', Icons.meeting_room_outlined),
      (free, '当前空闲', Icons.door_sliding_outlined),
      (
        buildings.fold<int>(0, (v, b) => v + people(b, hour)),
        '实时人数',
        Icons.groups_outlined,
      ),
    ];
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final it in items)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: pal.cardFill,
              borderRadius: BorderRadius.circular(15),
              border: Border.all(color: pal.glassBorder),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(it.$3, size: 18, color: pal.accent),
                const SizedBox(width: 8),
                label('${it.$1}', size: 17, weight: FontWeight.w700),
                const SizedBox(width: 5),
                label(it.$2, size: 15, color: pal.muted),
              ],
            ),
          ),
      ],
    );
  }

  Widget contentPage(bool narrow, double solidAlpha) {
    return ColoredBox(
      color: pal.solidPageBg.withValues(alpha: solidAlpha),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                narrow ? 12 : 28,
                12,
                narrow ? 12 : 28,
                8,
              ),
              child: Row(
                children: [
                  GlassButton(
                    compact: true,
                    icon: Icons.arrow_back_rounded,
                    text: '返回场景',
                    onPressed: () => go(0),
                  ),
                  const SizedBox(width: 14),
                  Icon(icons[page - 1], color: pal.accent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: label(
                      pageTitle(page - 1),
                      size: 22,
                      weight: FontWeight.w700,
                    ),
                  ),
                  IconButton(
                    tooltip: widget.darkMode ? '亮色主题' : '暗色主题',
                    onPressed: widget.onToggleTheme,
                    icon: Icon(
                      widget.darkMode
                          ? Icons.light_mode_rounded
                          : Icons.dark_mode_outlined,
                      color: pal.muted,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: data == null || error.isNotEmpty
                  ? Center(
                      child: error.isEmpty
                          ? const CircularProgressIndicator()
                          : GlassButton(
                              icon: Icons.refresh_rounded,
                              text: '$error · 点击重试',
                              onPressed: refresh,
                            ),
                    )
                  : AnimatedSwitcher(
                      duration: const Duration(milliseconds: 260),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      transitionBuilder: (child, anim) => FadeTransition(
                        opacity: anim,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0, 0.03),
                            end: Offset.zero,
                          ).animate(anim),
                          child: child,
                        ),
                      ),
                      child: ListView(
                        key: ValueKey(page),
                        padding: EdgeInsets.fromLTRB(
                          narrow ? 12 : 28,
                          8,
                          narrow ? 12 : 28,
                          24,
                        ),
                        children: [
                          switch (page) {
                            1 => buildingPanel(),
                            2 => timetablePage(),
                            3 => resourcePage(),
                            4 => bookingsPage(),
                            5 => repairsPage(),
                            _ => announcementsPage(),
                          },
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget section(String title, Widget child, {Widget? action}) => Container(
    decoration: panel(context),
    padding: const EdgeInsets.all(20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: label(title, size: 20, weight: FontWeight.w700)),
            ?action,
          ],
        ),
        const SizedBox(height: 14),
        child,
      ],
    ),
  );

  Widget timeline() => Row(
    children: [
      IconButton(
        visualDensity: VisualDensity.compact,
        tooltip: timer == null ? '播放全天人流' : '暂停',
        onPressed: () {
          if (timer != null) {
            timer!.cancel();
            setState(() => timer = null);
          } else {
            setState(
              () => timer = Timer.periodic(
                const Duration(milliseconds: 1200),
                (_) => setState(() => hour = (hour + 1) % 24),
              ),
            );
          }
        },
        icon: Icon(
          timer == null ? Icons.play_arrow_rounded : Icons.pause_rounded,
          color: pal.accent,
        ),
      ),
      label(clock(hour * 60), size: 15, weight: FontWeight.w700),
      Expanded(
        child: Slider(
          value: hour.toDouble(),
          min: 0,
          max: 23,
          divisions: 23,
          semanticFormatterCallback: (v) => '${v.round()}时',
          onChanged: (v) => setState(() => hour = v.round()),
        ),
      ),
    ],
  );

  Widget buildingPanel() {
    final matches = buildings
        .where(
          (b) =>
              b['name'].contains(query) &&
              (category == '全部' || b['kind'] == category),
        )
        .toList();
    return section(
      '建筑目录',
      Column(
        children: [
          TextField(
            onChanged: (v) => setState(() => query = v),
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: '搜索建筑名称',
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final v in ['全部', '教学', '生活', '餐饮', '文体', '运动', '交通'])
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(v),
                      selected: category == v,
                      showCheckmark: false,
                      onSelected: (_) => setState(() => category = v),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          if (matches.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 32),
              child: Center(child: label('没有匹配的建筑', color: pal.muted)),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: matches.length,
              separatorBuilder: (_, __) => Divider(height: 1, color: pal.line),
              itemBuilder: (c, i) {
                final b = matches[i];
                return ListTile(
                  contentPadding: const EdgeInsets.symmetric(vertical: 2),
                  leading: Container(
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: pal.accentSoft,
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: Icon(switch (b['kind']) {
                      '餐饮' => Icons.restaurant_outlined,
                      '生活' => Icons.bed_outlined,
                      '运动' => Icons.sports_soccer,
                      _ => Icons.apartment_rounded,
                    }, color: pal.accent),
                  ),
                  title: label(b['name'], weight: FontWeight.w600),
                  subtitle: label(
                    '${b['kind']} · ${b['floors']} 层',
                    size: 15,
                    color: pal.muted,
                  ),
                  trailing: Icon(Icons.chevron_right_rounded, color: pal.muted),
                  onTap: () {
                    choose(b['id'], locate: true);
                    buildingDetails(b);
                  },
                );
              },
            ),
        ],
      ),
    );
  }

  /// Animated Frosted-Glass Modal Dialog launcher used across the entire app.
  Future<T?> showGlassModal<T>({
    required Widget Function(BuildContext dialogContext) builder,
  }) => showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭弹窗',
    barrierColor: Colors.black.withValues(alpha: widget.darkMode ? 0.48 : 0.24),
    transitionDuration: const Duration(milliseconds: 280),
    pageBuilder: (c, _, __) => Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: PointerInterceptor(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () => Navigator.of(c).maybePop(),
              child: const SizedBox.expand(),
            ),
          ),
        ),
        PointerInterceptor(child: builder(c)),
      ],
    ),
    transitionBuilder: (c, anim, _, child) {
      final curved = CurvedAnimation(
        parent: anim,
        curve: Curves.easeOutBack,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: CurvedAnimation(parent: anim, curve: Curves.easeOut),
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.90, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );

  void buildingDetails(RowData b) {
    if (b.isEmpty) return;
    showGlassModal(
      builder: (c) => GlassDialog(
        title: b['name'],
        content: label(
          '用途：${b['kind']} · 共 ${b['floors']} 层'
          '${heat ? '\n${clock(hour * 60)} 实时估算人数：${people(b, hour)} 人' : ''}',
        ),
        actions: [
          GlassButton(
            text: '设为导航终点',
            icon: Icons.alt_route_rounded,
            onPressed: () {
              Navigator.pop(c);
              setState(() {
                if (routeA == b['id']) {
                  routeA = b['id'] == 'main' ? 'home' : 'main';
                }
                routeB = b['id'];
              });
              if (!navOpen) toggleNavPopover();
            },
          ),
          if (admin)
            GlassButton(
              text: '编辑建筑',
              onPressed: () {
                Navigator.pop(c);
                editBuilding(b);
              },
            ),
          GlassButton(
            primary: true,
            text: '查看教室',
            onPressed: () {
              Navigator.pop(c);
              roomBuilding = b['id'];
              floor = 0;
              roomQuery = '';
              onlyFree = false;
              go(3);
            },
          ),
        ],
      ),
    );
  }

  Widget bar(String name, int value, int max, String unit) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      children: [
        SizedBox(
          width: 102,
          child: label(
            name,
            size: 14,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        Expanded(
          child: LinearProgressIndicator(
            value: (value / math.max(1, max)).clamp(0, 1),
            minHeight: 9,
            borderRadius: BorderRadius.circular(8),
            color: pal.accent,
            backgroundColor: pal.accentSoft,
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 56,
          child: label('$value $unit', size: 15, color: pal.muted),
        ),
      ],
    ),
  );

  Widget drop(
    String title,
    String value,
    Map<String, String> choices,
    ValueChanged<String> change, {
    bool expanded = false,
  }) => Semantics(
    label: title,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      decoration: BoxDecoration(
        color: pal.inputFill,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: pal.glassBorder),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: choices.containsKey(value) ? value : null,
          hint: Text(title),
          isExpanded: expanded,
          isDense: false,
          dropdownColor:
              widget.darkMode ? const Color(0xf0182433) : const Color(0xf5f5f9fd),
          borderRadius: BorderRadius.circular(14),
          items: choices.entries
              .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
              .toList(),
          onChanged: (s) {
            if (s != null) change(s);
          },
        ),
      ),
    ),
  );
}

class _Trend extends CustomPainter {
  final List<int> values;
  final int hour;
  final Color accent;
  _Trend(this.values, this.hour, this.accent);
  @override
  void paint(Canvas canvas, Size size) {
    final max = math.max(1, values.reduce(math.max));
    final points = [
      for (int i = 0; i < values.length; i++)
        Offset(
          i * size.width / (values.length - 1),
          size.height - 10 - (size.height - 20) * values[i] / max,
        ),
    ];
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final p in points.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
      Path.from(path)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close(),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            accent.withValues(alpha: 0.36),
            accent.withValues(alpha: 0.03),
          ],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.8
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawCircle(points[hour], 5.5, Paint()..color = accent);
  }

  @override
  bool shouldRepaint(_Trend old) =>
      old.hour != hour || old.accent != accent || old.values != values;
}

class _CircleClipper extends CustomClipper<Path> {
  final Offset center;
  final double radius;
  _CircleClipper(this.center, this.radius);
  @override
  Path getClip(Size size) =>
      Path()..addOval(Rect.fromCircle(center: center, radius: radius));
  @override
  bool shouldReclip(_CircleClipper old) =>
      old.center != center || old.radius != radius;
}
