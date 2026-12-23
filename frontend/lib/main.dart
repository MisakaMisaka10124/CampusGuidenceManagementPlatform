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
        labelStyle: TextStyle(
          fontSize: 14.5,
          color: p.muted,
          fontWeight: FontWeight.w500,
        ),
        secondaryLabelStyle: TextStyle(
          fontSize: 14.5,
          color: p.ink,
          fontWeight: FontWeight.w700,
        ),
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
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 12,
        ),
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

const pages = ['建筑目录', '我的课表', '教室资源', '预约管理', '设施报修', '公告'];
const icons = [
  Icons.apartment_rounded,
  Icons.calendar_month_outlined,
  Icons.meeting_room_outlined,
  Icons.event_available_outlined,
  Icons.build_outlined,
  Icons.campaign_outlined,
];

String safeStr(dynamic v) => v?.toString() ?? '';
int safeInt(dynamic v, [int fallback = 0]) => v is int
    ? v
    : (v is num ? v.round() : (int.tryParse(v?.toString() ?? '') ?? fallback));
double safeDouble(dynamic v, [double fallback = 0]) =>
    v is num ? v.toDouble() : (double.tryParse(v?.toString() ?? '') ?? fallback);

String day(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String clock(int m) =>
    '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';

String formatTimestamp(dynamic raw) {
  final s = safeStr(raw).trim();
  if (s.isEmpty) return '';
  final dt = DateTime.tryParse(s);
  if (dt != null) {
    final local = dt.toUtc().add(const Duration(hours: 8));
    return '${day(local)} ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }
  final cleaned = s.replaceFirst('T', ' ');
  return cleaned.length > 16 ? cleaned.substring(0, 16) : cleaned;
}

String roleLabel(String? r) => switch (r) {
  'admin' => '管理员',
  'teacher' => '教师',
  'student' => '学生',
  'disabled' => '已停用',
  _ => '访客',
};

int _initialSlotStart() {
  final now = DateTime.now();
  final m = ((now.hour * 60 + now.minute + 29) ~/ 30) * 30;
  return m.clamp(480, 1350);
}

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
      _targetPage = 0,
      heatTab = 0,
      hour = DateTime.now().hour,
      start = _initialSlotStart(),
      end = (_initialSlotStart() + 90).clamp(30, 1440),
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
      uiHovering = false,
      syncStale = false,
      _returnToPortraitSettings = false,
      _wasNarrow = false,
      _promptedForcePassword = false;
  double navButtonY = 230;
  Timer? timer, syncTimer;
  int requestVersion = 0;
  final scaffold = GlobalKey<ScaffoldState>();

  late final AnimationController reveal = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 560),
    reverseDuration: const Duration(milliseconds: 380),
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

  List<RowData> rows(String k) {
    final raw = data?[k];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
  }

  bool get signed => data?['user'] != null;
  bool get admin => data?['admin'] == true;
  bool get teacher => data?['teacher'] == true;
  bool get mustChangePassword => signed && data?['mustChangePassword'] == true;
  String get currentRole => safeStr(data?['role']);

  DateTime get campusNow {
    final raw = safeStr(data?['serverTime']);
    final parsed = DateTime.tryParse(raw);
    if (parsed != null) {
      return parsed.toUtc().add(const Duration(hours: 8));
    }
    return DateTime.now();
  }

  DateTime get campusToday {
    final n = campusNow;
    return DateTime(n.year, n.month, n.day);
  }

  List<int> get visiblePageIndices {
    if (!signed || currentRole.isEmpty) {
      return const [0, 2, 5];
    }
    if (admin) {
      return const [0, 2, 3, 4, 5];
    }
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
    return safeStr(c['name']).isNotEmpty ? safeStr(c['name']) : id;
  }

  String get userRealOrAccount {
    final user = data?['user'] as String?;
    if (user == null) return '访客';
    final real = safeStr(data?['realName']);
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
  String buildingName(String id) {
    final n = safeStr(building(id)['name']);
    return n.isNotEmpty ? n : id;
  }

  String roomName(String id) {
    final r = rooms.firstWhere((r) => r['id'] == id, orElse: () => {});
    return r.isEmpty
        ? '整栋建筑'
        : '${buildingName(safeStr(r['building']))} · ${safeStr(r['name'])}';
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
    for (final ctrl in [reveal, navCtrl, heatCtrl, settingsCtrl]) {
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
        final needsForcedPwd =
            fresh['user'] != null && fresh['mustChangePassword'] == true;
        setState(() {
          data = fresh;
          error = '';
          syncStale = false;
          if (!needsForcedPwd) _promptedForcePassword = false;
          if (page != 0 && !visiblePageIndices.contains(page - 1)) {
            page = 0;
            _targetPage = 0;
            reveal.value = 0;
          }
        });
        if (needsForcedPwd && !_promptedForcePassword) {
          _promptedForcePassword = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && mustChangePassword) {
              changePassword(forced: true);
            }
          });
        }
      }
    } catch (_) {
      if (mounted && version == requestVersion) {
        setState(() {
          if (data == null) {
            error = '校园服务连接失败';
          } else {
            syncStale = true;
          }
        });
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

  // --- Strictly Mutually Exclusive Floating Popovers (N4) ---
  void toggleSettingsPopover() {
    if (settingsOpen) {
      closeSettingsPopover();
    } else {
      closeNavPopover();
      closeHeatPopover();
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

  /// Race-safe page navigation (M1) + Portrait Settings return chain (N9).
  void go(int p, {Offset? from, bool fromPortraitSettings = false}) {
    if (from != null) revealCenter = from;
    if (p != 0) {
      _returnToPortraitSettings = fromPortraitSettings;
      closeNavPopover();
      closeHeatPopover();
      closeProfilePopover();
      closeSettingsPopover();
    }
    if (p == _targetPage && (p != 0 || !reveal.isAnimating)) return;
    _targetPage = p;
    if (p == 0) {
      final shouldRestoreSettings = _returnToPortraitSettings;
      _returnToPortraitSettings = false;
      reveal.reverse().whenComplete(() {
        if (mounted &&
            _targetPage == 0 &&
            reveal.status == AnimationStatus.dismissed) {
          setState(() => page = 0);
          if (shouldRestoreSettings && _wasNarrow) {
            toggleSettingsPopover();
          }
        }
      });
    } else if (page == 0) {
      setState(() => page = p);
      reveal.forward(from: 0);
    } else {
      setState(() => page = p);
      if (reveal.status != AnimationStatus.completed) {
        reveal.forward();
      }
    }
  }

  void toggleNavPopover({double? anchorY}) {
    if (anchorY != null) navButtonY = anchorY;
    if (navOpen) {
      closeNavPopover();
    } else {
      closeHeatPopover();
      closeProfilePopover();
      closeSettingsPopover();
      if (page != 0) go(0);
      setState(() => navOpen = true);
      navCtrl.forward(from: 0);
    }
  }

  void closeNavPopover() {
    if (!navOpen) return;
    if (navCtrl.value > 0) {
      navCtrl.reverse().whenComplete(() {
        if (mounted && navCtrl.status == AnimationStatus.dismissed) {
          setState(() => navOpen = false);
        }
      });
    } else {
      setState(() => navOpen = false);
    }
  }

  void startNavigation() {
    if (routeA == routeB) {
      message('起点与终点不能相同');
      return;
    }
    final pts = currentRoutePoints();
    if (pts.isEmpty) {
      message('未找到可行校内步行路线');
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

  void closeHeatPopover() {
    if (!heat) return;
    timer?.cancel();
    timer = null;
    if (heatCtrl.value > 0) {
      heatCtrl.reverse().whenComplete(() {
        if (mounted && heatCtrl.status == AnimationStatus.dismissed) {
          setState(() => heat = false);
        }
      });
    } else {
      setState(() => heat = false);
    }
  }

  void toggleHeat() {
    if (heat) {
      closeHeatPopover();
    } else {
      closeNavPopover();
      closeProfilePopover();
      closeSettingsPopover();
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
      closeHeatPopover();
      closeSettingsPopover();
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
    final kind = safeStr(b['kind']);
    final bx = safeDouble(b['x']);
    final peak =
        {
          '教学': 10,
          '生活': 21,
          '餐饮': 12,
          '运动': 17,
          '文体': 16,
          '交通': 8,
        }[kind] ??
        14;
    return (50 +
            (bx + 430) * .14 +
            520 * math.exp(-math.pow((h - peak) / 3.1, 2)))
        .round();
  }

  String status(RowData r, DateTime d, int a, int e) {
    final slotDt = DateTime(d.year, d.month, d.day).add(Duration(minutes: a));
    if (rows('maintenance').any((x) {
      final match =
          x['building'] == r['building'] &&
          (safeStr(x['room']).isEmpty || x['room'] == r['id']);
      if (!match) return false;
      final rawExp = safeStr(x['expectedEnd']).trim();
      if (rawExp.isEmpty) return true;
      final parsed = DateTime.tryParse(rawExp);
      if (parsed == null) return true;
      final expCampus = parsed.toUtc().add(const Duration(hours: 8));
      final expWall = DateTime(
        expCampus.year,
        expCampus.month,
        expCampus.day,
        expCampus.hour,
        expCampus.minute,
      );
      return slotDt.isBefore(expWall);
    })) {
      return '维护中';
    }
    bool overlap(RowData x) =>
        x['room'] == r['id'] && safeInt(x['start']) < e && safeInt(x['end']) > a;
    if (rows('courses').any((x) => safeInt(x['day']) == d.weekday && overlap(x))) {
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

  /// Computes building-level real-time occupancy from the exact same `status()` source of truth as the classroom list (P1.3).
  Map<String, dynamic> buildingSceneData(RowData b) {
    final bid = safeStr(b['id']);
    final bRooms = rooms.where((r) => r['building'] == bid).toList();
    final evalDate = heat ? campusToday : date;
    final evalStart = heat ? hour * 60 : start;
    final evalEnd = heat ? math.min(1440, hour * 60 + 60) : end;

    int inClass = 0, booked = 0, maint = 0, free = 0;
    for (final r in bRooms) {
      switch (status(r, evalDate, evalStart, evalEnd)) {
        case '维护中':
          maint++;
        case '上课':
          inClass++;
        case '已预约':
          booked++;
        default:
          free++;
      }
    }
    final total = bRooms.length;
    final String occState;
    if (maint > 0 && (maint == total || rows('maintenance').any((m) => m['building'] == bid && safeStr(m['room']).isEmpty))) {
      occState = '维护中';
    } else if (inClass > 0) {
      occState = '上课';
    } else if (booked > 0) {
      occState = '已预约';
    } else if (maint > 0) {
      occState = '维护中';
    } else if (total > 0) {
      occState = '空闲';
    } else {
      occState = '';
    }
    return {
      ...b,
      'people': people(b, hour),
      'occState': occState,
      'totalRooms': total,
      'busyRooms': inClass + booked,
      'maintRooms': maint,
      'freeRooms': free,
    };
  }

  List<List<double>> currentRoutePoints() => CampusNavigator.findRoute(
    routeA,
    routeB,
    building(routeA),
    building(routeB),
  );

  bool get _canSystemPop =>
      page == 0 && !settingsOpen && !profileOpen && !navOpen && !heat;

  void _handleSystemBack() {
    if (settingsOpen) {
      closeSettingsPopover();
    } else if (profileOpen) {
      closeProfilePopover();
    } else if (navOpen) {
      closeNavPopover();
    } else if (heat) {
      closeHeatPopover();
    } else if (page != 0) {
      go(0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final narrow = size.width < 820 || size.height > size.width * 1.05;

    // Clean up portrait-only secondary menu state when rotating to landscape (N9)
    if (_wasNarrow && !narrow && settingsOpen) {
      settingsOpen = false;
      settingsCtrl.value = 0;
    }
    _wasNarrow = narrow;

    final maxR = math.sqrt(
      size.width * size.width + size.height * size.height,
    );
    return PopScope(
      canPop: _canSystemPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleSystemBack();
      },
      child: Scaffold(
        key: scaffold,
        body: Stack(
          children: [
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
                    // Translucent Liquid Glass page backdrop (~0.90) letting 3D scene breathe beneath (N1)
                    final pageAlpha = lerpDouble(
                      0.24,
                      0.90,
                      Curves.easeInOutCubic.transform(raw),
                    )!;
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        // Absorb ALL pointer hits across the full screen throughout forward & reverse animations (M2)
                        if (reveal.isAnimating)
                          Positioned.fill(
                            child: PointerInterceptor(
                              child: const AbsorbPointer(
                                absorbing: true,
                                child: SizedBox.expand(),
                              ),
                            ),
                          ),
                        IgnorePointer(
                          ignoring: reveal.isAnimating,
                          child: Opacity(
                            opacity: opacityT,
                            child: ClipPath(
                              clipper: _CircleClipper(
                                revealCenter,
                                radiusT * maxR,
                              ),
                              child: PointerInterceptor(
                                child: contentPage(narrow, pageAlpha),
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget scene() => CampusScene(
    config: {
      'buildings': [for (final b in buildings) buildingSceneData(b)],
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
        final id = safeStr(e['id']);
        choose(id);
        if (page == 0) buildingDetails(building(id));
      }
      if (e['kind'] == 'layer') setState(() => heat = e['heat'] == true);
    },
  );

  Widget modelOverlay(bool narrow, Size screenSize) {
    final navW = sidebarOpen ? 256.0 : 66.0;
    final bottomSafe = MediaQuery.paddingOf(context).bottom;
    final splitPortraitMapTools = narrow && portraitPageIndices.length > 2;
    // Account for iOS/Android bottom SafeArea inset so popovers never overlap the dock (N8)
    final portraitPopupBottom =
        (splitPortraitMapTools ? 148.0 : 96.0) + bottomSafe;
    final maxPopoverHeight = math.max(
      220.0,
      screenSize.height - (narrow ? portraitPopupBottom + 24 : 48),
    );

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
                  child: wrapUiPauseRegion(
                    ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: maxPopoverHeight),
                      child: SingleChildScrollView(
                        child: heatOverlayPanel(narrow),
                      ),
                    ),
                  ),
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
            width: narrow ? null : 362,
            top: narrow
                ? null
                : (navButtonY - 36).clamp(
                    16.0,
                    math.max(16.0, screenSize.height - 380),
                  ),
            bottom: narrow ? portraitPopupBottom : null,
            child: FadeTransition(
              opacity: CurvedAnimation(
                parent: navCtrl,
                curve: Curves.easeOutCubic,
              ),
              child: ScaleTransition(
                alignment: narrow ? Alignment.bottomCenter : Alignment.topLeft,
                scale: CurvedAnimation(
                  parent: navCtrl,
                  curve: Curves.easeOutBack,
                  reverseCurve: Curves.easeInCubic,
                ),
                child: PointerInterceptor(
                  child: wrapUiPauseRegion(
                    ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: maxPopoverHeight),
                      child: SingleChildScrollView(
                        child: navigationMiniWindow(),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),

        // 3a. Portrait Settings Secondary Menu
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
                  child: wrapUiPauseRegion(
                    portraitSettingsSheet(maxPopoverHeight),
                  ),
                ),
              ),
            ),
          ),

        // 3b. Desktop Collapsed-Sidebar Profile Popover
        if (profileOpen && !narrow && !sidebarOpen && signed)
          Positioned(
            key: const ValueKey('overlay-profile-popover'),
            left: navW + 26,
            width: 318,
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
            top: MediaQuery.paddingOf(context).top + 14,
            right: 16,
            child: PointerInterceptor(
              child: wrapUiPauseRegion(
                Glass(
                  radius: 20,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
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

        // 5. Navigation Dock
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
                    Divider(
                      height: 12,
                      indent: 12,
                      endIndent: 12,
                      color: pal.line,
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            for (final i in indices)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 2,
                                ),
                                child: Builder(
                                  builder: (btnCtx) => IconButton(
                                    tooltip: pageTitle(i),
                                    onPressed: () {
                                      final box =
                                          btnCtx.findRenderObject()
                                              as RenderBox?;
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
                    Divider(
                      height: 12,
                      indent: 12,
                      endIndent: 12,
                      color: pal.line,
                    ),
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
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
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
                          signed ? Icons.person_rounded : Icons.login_rounded,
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
                          size: 15.5,
                          weight: FontWeight.w700,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (mustChangePassword)
                        Icon(
                          Icons.warning_amber_rounded,
                          size: 18,
                          color: pal.warnColor,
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
    final realName = safeStr(data?['realName']);
    final user = safeStr(data?['user']);
    final code = safeStr(data?['code']);
    final cid = safeStr(data?['classId']);
    final phone = safeStr(data?['phone']);

    Widget infoRow(String k, String v) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(width: 60, child: label(k, size: 15, color: pal.muted)),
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
        if (mustChangePassword)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: pal.warnColor.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: pal.warnColor.withValues(alpha: 0.4)),
            ),
            child: label(
              '当前使用初始密码，请先修改密码',
              size: 13.5,
              color: pal.warnColor,
              weight: FontWeight.w700,
            ),
          ),
        infoRow('姓名', realName.isNotEmpty ? realName : user),
        if (currentRole == 'student') ...[
          infoRow('学号', code),
          infoRow('班级', className(cid)),
          infoRow('手机号', phone),
        ] else if (currentRole == 'teacher') ...[
          infoRow('账号', user),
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
              primary: mustChangePassword,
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
                text: '用户管理',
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
                closeSettingsPopover();
                // Check actual logout result before notifying (N7)
                if (await submit('logout', {})) {
                  _promptedForcePassword = false;
                  message('已退出登录');
                }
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

  Widget portraitSettingsSheet(double maxHeight) {
    final annList = rows('announcements');
    final annCount = annList.length;
    final latestTitle = annCount > 0
        ? (safeStr(annList.first['title']).isNotEmpty
              ? safeStr(annList.first['title'])
              : '查看校园公告')
        : '暂无公告';
    return Glass(
      radius: 26,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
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
              Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(18),
                  onTapDown: (d) => revealCenter = d.globalPosition,
                  onTap: () => go(6, fromPortraitSettings: true),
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
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 9,
                                  ),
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

  Widget navigationMiniWindow() {
    final choices = {
      for (final b in buildings) safeStr(b['id']): safeStr(b['name']),
    };
    final samePoint = routeA == routeB;
    final pts = samePoint ? const <List<double>>[] : currentRoutePoints();
    final unreachable = !samePoint && pts.isEmpty;
    final meters = CampusNavigator.routeDistanceMeters(pts).round();
    final minutes = math.max(1, (meters / 75).round());

    return Glass(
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
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: pal.accentSoft,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: label(
                    '导航中',
                    size: 14,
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
                        if (navigating &&
                            routeA != routeB &&
                            currentRoutePoints().isNotEmpty) {
                          navFocus++;
                        }
                      });
                    }, expanded: true),
                    const SizedBox(height: 8),
                    drop('终点', routeB, choices, (s) {
                      setState(() {
                        routeB = s;
                        if (navigating &&
                            routeA != routeB &&
                            currentRoutePoints().isNotEmpty) {
                          navFocus++;
                        }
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
                  if (navigating &&
                      routeA != routeB &&
                      currentRoutePoints().isNotEmpty) {
                    navFocus++;
                  }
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
                Icon(
                  unreachable
                      ? Icons.warning_amber_rounded
                      : Icons.directions_walk_rounded,
                  size: 19,
                  color: (samePoint || unreachable)
                      ? pal.warnColor
                      : pal.accent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: label(
                    samePoint
                        ? '请选择不同的起点与终点'
                        : unreachable
                        ? '当前起终点之间暂无可达校内步行道路'
                        : '沿校内道路/桥梁 · 约 $meters 米（步行约 $minutes 分钟）',
                    size: 14.5,
                    color: (samePoint || unreachable) ? pal.warnColor : pal.ink,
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
                onPressed: (samePoint || unreachable) ? null : startNavigation,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget heatOverlayPanel(bool narrow) => Glass(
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
                        (0, '概览'),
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
            const SizedBox(height: 10),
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
                        label(
                          clock(h * 60),
                          size: 14,
                          color: pal.muted,
                          tabularFigures: true,
                        ),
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
                        bar(safeStr(b['name']), people(b, hour), 700, '人'),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 8),
          ],
          // Explicit heatmap simulation legend (P1.3)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Wrap(
              spacing: 12,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _legendDot(pal.freeColor, '低密 <240人'),
                _legendDot(pal.warnColor, '中密 240–490人'),
                _legendDot(pal.busyColor, '高密 >490人'),
                label('注：人流为按区域时段模拟估算数据，建筑圆点与边框色为真实课表/占用状态', size: 12.5, color: pal.muted),
              ],
            ),
          ),
          Row(
            children: [
              Expanded(child: timeline()),
              GlassButton(
                compact: true,
                icon: heatExpanded
                    ? Icons.expand_more_rounded
                    : Icons.insights_rounded,
                text: heatExpanded ? '收起数据' : '模拟详情',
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

  Widget _legendDot(Color color, String text) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 5),
      label(text, size: 12.5, color: pal.muted),
    ],
  );

  Widget metricChips() {
    final evalDate = campusToday;
    final evalMin = hour * 60;
    final free = rooms
        .where((r) => status(r, evalDate, evalMin, math.min(1440, evalMin + 60)) == '空闲')
        .length;
    final items = [
      (buildings.length, '校园建筑', Icons.apartment_rounded),
      (rooms.length, '教学与活动室', Icons.meeting_room_outlined),
      (free, '${clock(evalMin)} 空闲', Icons.door_sliding_outlined),
      (
        buildings.fold<int>(0, (v, b) => v + people(b, hour)),
        '模拟估算人数',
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
                label(
                  '${it.$1}',
                  size: 17,
                  weight: FontWeight.w700,
                  tabularFigures: true,
                ),
                const SizedBox(width: 5),
                label(it.$2, size: 14.5, color: pal.muted),
              ],
            ),
          ),
      ],
    );
  }

  /// Displays authoritative data version & last sync timestamp, warning when sync fails (P1.4).
  Widget dataVersionBar() {
    final ver = safeInt(data?['version'], 1);
    final updated = formatTimestamp(data?['updatedAt']);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: syncStale
            ? pal.warnColor.withValues(alpha: 0.15)
            : pal.cardFill,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: syncStale
              ? pal.warnColor.withValues(alpha: 0.45)
              : pal.glassBorder,
        ),
      ),
      child: Row(
        children: [
          Icon(
            syncStale ? Icons.cloud_off_rounded : Icons.verified_outlined,
            size: 17,
            color: syncStale ? pal.warnColor : pal.muted,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: label(
              syncStale
                  ? '网络连接异常，当前展示可能不是最新数据（本地版本 v$ver · $updated）'
                  : '单一数据源已同步 · 版本 v$ver${updated.isNotEmpty ? ' · 更新于 $updated' : ''}',
              size: 13.5,
              color: syncStale ? pal.warnColor : pal.muted,
              tabularFigures: true,
            ),
          ),
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: refresh,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: label('刷新', size: 13.5, weight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }

  Widget contentPage(bool narrow, double pageAlpha) {
    final backText = _returnToPortraitSettings ? '返回设置' : '返回场景';
    return ColoredBox(
      color: pal.solidPageBg.withValues(alpha: pageAlpha),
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
                    text: backText,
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
              child: data == null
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
                      duration: const Duration(milliseconds: 240),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      child: page == 3
                          ? resourceScrollView(narrow)
                          : ListView(
                              key: ValueKey(page),
                              padding: EdgeInsets.fromLTRB(
                                narrow ? 12 : 28,
                                8,
                                narrow ? 12 : 28,
                                24,
                              ),
                              children: [
                                if (page == 2 || syncStale) dataVersionBar(),
                                switch (page) {
                                  1 => buildingPanel(),
                                  2 => timetablePage(),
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
        tooltip: timer == null ? '播放全天变化' : '暂停',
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
      label(
        clock(hour * 60),
        size: 15,
        weight: FontWeight.w700,
        tabularFigures: true,
      ),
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
    final matches = buildings.where((b) {
      final n = safeStr(b['name']);
      final k = safeStr(b['kind']);
      return n.contains(query) && (category == '全部' || k == category);
    }).toList();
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
            Column(
              children: [
                for (int i = 0; i < matches.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: pal.line),
                  Builder(
                    builder: (_) {
                      final b = matches[i];
                      final occ = buildingSceneData(b);
                      final st = safeStr(occ['occState']);
                      return ListTile(
                        contentPadding: const EdgeInsets.symmetric(vertical: 2),
                        leading: Container(
                          padding: const EdgeInsets.all(9),
                          decoration: BoxDecoration(
                            color: pal.accentSoft,
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: Icon(
                            switch (safeStr(b['kind'])) {
                              '餐饮' => Icons.restaurant_outlined,
                              '生活' => Icons.bed_outlined,
                              '运动' => Icons.sports_soccer,
                              _ => Icons.apartment_rounded,
                            },
                            color: pal.accent,
                          ),
                        ),
                        title: label(safeStr(b['name']), weight: FontWeight.w600),
                        subtitle: label(
                          '${safeStr(b['kind'])} · ${safeInt(b['floors'])} 层'
                          '${st.isNotEmpty ? ' · 当前$st（空闲 ${occ['freeRooms']}/${occ['totalRooms']} 间）' : ''}',
                          size: 14.5,
                          color: pal.muted,
                        ),
                        trailing: Icon(
                          Icons.chevron_right_rounded,
                          color: pal.muted,
                        ),
                        onTap: () {
                          choose(safeStr(b['id']), locate: true);
                          buildingDetails(b);
                        },
                      );
                    },
                  ),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Future<T?> showGlassModal<T>({
    required Widget Function(BuildContext dialogContext) builder,
    bool barrierDismissible = true,
  }) => showGeneralDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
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
              onTap: barrierDismissible
                  ? () => Navigator.of(c).maybePop()
                  : null,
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
    final occ = buildingSceneData(b);
    final st = safeStr(occ['occState']);
    showGlassModal(
      builder: (c) => GlassDialog(
        title: safeStr(b['name']),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            label('用途：${safeStr(b['kind'])} · 共 ${safeInt(b['floors'])} 层'),
            if (st.isNotEmpty) ...[
              const SizedBox(height: 6),
              label(
                '当前房间占用：$st（使用中 ${occ['busyRooms']} 间 · 空闲 ${occ['freeRooms']} 间'
                '${safeInt(occ['maintRooms']) > 0 ? ' · 维护 ${occ['maintRooms']} 间' : ''}）',
                size: 14.5,
                color: statusColor(st),
                weight: FontWeight.w600,
              ),
            ],
            if (heat) ...[
              const SizedBox(height: 6),
              label(
                '${clock(hour * 60)} 模拟估算人数：${people(b, hour)} 人',
                size: 14.5,
                color: pal.muted,
              ),
            ],
          ],
        ),
        actions: [
          GlassButton(
            text: '设为导航终点',
            icon: Icons.alt_route_rounded,
            onPressed: () {
              Navigator.pop(c);
              final bid = safeStr(b['id']);
              setState(() {
                if (routeA == bid) {
                  routeA = bid == 'main' ? 'home' : 'main';
                }
                routeB = bid;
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
              roomBuilding = safeStr(b['id']);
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
          width: 58,
          child: label(
            '$value $unit',
            size: 14.5,
            color: pal.muted,
            tabularFigures: true,
          ),
        ),
      ],
    ),
  );

  /// Uses PointerInterceptor-backed Liquid Glass picker instead of native DropdownButton (fixes F1 residual & cold-blue background).
  Widget drop(
    String title,
    String value,
    Map<String, String> choices,
    ValueChanged<String> change, {
    bool expanded = false,
  }) => GlassSelectField(
    title: title,
    value: value,
    choices: choices,
    onChanged: change,
    expanded: expanded,
  );
}

class _CircleClipper extends CustomClipper<Path> {
  final Offset center;
  final double radius;
  const _CircleClipper(this.center, this.radius);
  @override
  Path getClip(Size size) =>
      Path()..addOval(Rect.fromCircle(center: center, radius: radius));
  @override
  bool shouldReclip(_CircleClipper old) =>
      old.center != center || old.radius != radius;
}

class _Trend extends CustomPainter {
  final List<int> values;
  final int active;
  final Color color;
  const _Trend(this.values, this.active, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    final top = values.reduce(math.max).clamp(1, 999999);
    Offset pt(int i) => Offset(
      values.length <= 1 ? 0 : i * size.width / (values.length - 1),
      size.height - (values[i] / top) * (size.height - 14) - 6,
    );
    final line = Path()..moveTo(pt(0).dx, pt(0).dy);
    for (int i = 1; i < values.length; i++) {
      line.lineTo(pt(i).dx, pt(i).dy);
    }
    final fill = Path.from(line)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withValues(alpha: 0.28), color.withValues(alpha: 0.0)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4,
    );
    if (active >= 0 && active < values.length) {
      final p = pt(active);
      canvas.drawCircle(p, 5, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_Trend old) =>
      old.active != active || old.color != color || old.values.length != values.length;
}
