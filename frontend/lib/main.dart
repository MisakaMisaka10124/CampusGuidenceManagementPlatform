import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

import 'api.dart';
import 'build_config.dart';
import 'design.dart';
import 'navigation.dart';
import 'scene/scene.dart';
import 'time_sync.dart';

part 'resources.dart';
part 'workbench.dart';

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
        side: BorderSide(color: p.glassBorder),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(HigTokens.rCard),
        ),
        labelStyle: TextStyle(
          fontSize: HigTokens.subhead,
          color: p.muted,
          fontWeight: FontWeight.w500,
        ),
        secondaryLabelStyle: TextStyle(
          fontSize: HigTokens.subhead,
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
        bodyMedium: TextStyle(fontSize: HigTokens.body, color: p.ink),
        bodyLarge: TextStyle(fontSize: HigTokens.headline, color: p.ink),
        labelLarge: TextStyle(fontSize: HigTokens.body, color: p.ink),
        bodySmall: TextStyle(fontSize: HigTokens.subhead, color: p.muted),
        labelSmall: TextStyle(fontSize: HigTokens.subhead, color: p.muted),
        labelMedium: TextStyle(fontSize: HigTokens.body, color: p.ink),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.inputFill,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 12,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(HigTokens.rControl),
          borderSide: BorderSide(color: p.glassBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(HigTokens.rControl),
          borderSide: BorderSide(color: p.glassBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(HigTokens.rControl),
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

const pages = ['建筑目录', '我的课表', '教室资源', '预约管理', '设施报修', '校园公告', '管理工作台'];
const icons = [
  Icons.apartment_rounded,
  Icons.calendar_month_rounded,
  Icons.meeting_room_rounded,
  Icons.event_available_rounded,
  Icons.handyman_rounded,
  Icons.campaign_rounded,
  Icons.space_dashboard_rounded,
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

class _GlobalSearchHit {
  final String category;
  final IconData icon;
  final String title;
  final String subtitle;
  final String? badge;
  final Color? badgeColor;
  final VoidCallback onSelect;

  const _GlobalSearchHit({
    required this.category,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onSelect,
    this.badge,
    this.badgeColor,
  });
}

class _Campus extends State<Campus> with TickerProviderStateMixin {
  void updateView(VoidCallback update) {
    if (mounted) setState(update);
  }

  CampusPalette get pal => CampusPalette(widget.darkMode);

  final api = CampusApi();
  final timeSync = CampusTimeSync();
  RowData? data;
  String error = '',
      selected = '',
      query = '',
      category = '全部',
      roomBuilding = '',
      roomQuery = '',
      roomDevice = '',
      routeA = 'main',
      routeB = 'arts',
      globalSearchQuery = '',
      adminTimetableMode = 'class',
      adminSelectedClassId = '',
      adminSelectedTeacherId = '',
      adminSelectedRoomId = '',
      finderBuilding = '';
  int page = 0,
      _targetPage = 0,
      heatTab = 0,
      hour = DateTime.now().hour,
      start = _initialSlotStart(),
      end = (_initialSlotStart() + 90).clamp(30, 1440),
      capacity = 0,
      floor = 0,
      focus = 0,
      navFocus = 0,
      introReplay = 0,
      viewingWeek = 0,
      finderDurationMin = 90,
      finderMinSeats = 0;
  DateTime date = DateTime.now();
  DateTime? heatPreviewDate;
  bool heat = false,
      heatExpanded = false,
      navOpen = false,
      navigating = false,
      profileOpen = false,
      settingsOpen = false,
      searchExpanded = false,
      searchFocused = false,
      onlyFree = false,
      sidebarOpen = true,
      uiHovering = false,
      syncStale = false,
      timetableGridMode = true,
      roomFinderMode = true,
      finderNeedProjector = false,
      finderNeedBoard = false,
      _returnToPortraitSettings = false,
      _wasNarrow = false,
      _promptedForcePassword = false;
  List<_BookingTemplate> bookingTemplates = [
    const _BookingTemplate(
      title: '研讨室连排自习',
      roomId: 'main103',
      start: 840,
      end: 960,
      purpose: '课程小组研讨与自习',
    ),
    const _BookingTemplate(
      title: '晚间社团例会',
      roomId: 'arts102',
      start: 1140,
      end: 1260,
      purpose: '学生社团每周例会',
    ),
  ];
  double navButtonY = 230;
  Timer? timer, syncTimer;
  int requestVersion = 0;
  final scaffold = GlobalKey<ScaffoldState>();
  final TextEditingController globalSearchCtrl = TextEditingController();
  final FocusNode globalSearchFocus = FocusNode();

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
  int get unreadNotifications => safeInt(data?['unreadNotifications']);

  DateTime get campusNow => timeSync.campusNow;

  DateTime get campusToday => timeSync.campusToday;

  DateTime get activeHeatDate => heatPreviewDate ?? campusToday;

  RowData get _semesterMap {
    final raw = data?['semester'];
    return raw is Map ? Map<String, dynamic>.from(raw) : const {};
  }

  String get semesterName {
    final n = safeStr(_semesterMap['name']).trim();
    return n.isNotEmpty ? n : '2026-2027学年第一学期';
  }

  DateTime get semesterStartMonday {
    final raw = safeStr(_semesterMap['startDate']).trim();
    final parsed = DateTime.tryParse(raw);
    return CampusTimeSync.alignMonday(parsed ?? DateTime(2026, 9, 7));
  }

  int get totalSemesterWeeks =>
      safeInt(_semesterMap['totalWeeks'], 20).clamp(4, 30);

  int get examStartWeek =>
      safeInt(_semesterMap['examStartWeek'], 19).clamp(1, totalSemesterWeeks);

  int weekOfDate(DateTime d) => timeSync.weekNumberOf(d, semesterStartMonday);

  int get rawAcademicWeek => weekOfDate(campusToday);

  int get currentAcademicWeek => rawAcademicWeek.clamp(1, totalSemesterWeeks);

  RowData? holidayOn(DateTime d) {
    final target = day(d);
    for (final ev in rows('calendarEvents')) {
      if (safeStr(ev['kind']) != 'holiday') continue;
      final s = safeStr(ev['startDate']);
      final e = safeStr(ev['endDate']);
      if (s.isNotEmpty &&
          e.isNotEmpty &&
          target.compareTo(s) >= 0 &&
          target.compareTo(e) <= 0) {
        return ev;
      }
    }
    return null;
  }

  bool courseMatchesWeek(RowData c, int week) {
    final sw = safeInt(c['startWeek'], 1);
    final ew = safeInt(c['endWeek'], totalSemesterWeeks);
    if (week < sw || week > ew) return false;
    final wt = safeInt(c['weekType'], 0);
    if (wt == 1 && week.isEven) return false;
    if (wt == 2 && week.isOdd) return false;
    return true;
  }

  bool isCourseActiveOnDate(RowData c, DateTime d) {
    if (safeInt(c['day']) != d.weekday) return false;
    if (holidayOn(d) != null) return false;
    final w = weekOfDate(d);
    if (w < 1 || w > totalSemesterWeeks) return false;
    return courseMatchesWeek(c, w);
  }

  /// Landscape left sidebar page entries (all roles have consistent access; admin gets Management Workbench at top).
  List<int> get visiblePageIndices {
    if (!signed || currentRole.isEmpty) {
      return const [0, 1, 2, 3, 5];
    }
    if (admin) {
      return const [6, 0, 1, 2, 3, 4, 5];
    }
    return const [0, 1, 2, 3, 4, 5];
  }

  String pageTitle(int i) => switch ((currentRole, i)) {
    (_, 6) => '管理工作台',
    ('admin', 1) => '全校课表',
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

  bool get isFullPageCoveringScene =>
      page != 0 && reveal.status == AnimationStatus.completed;

  bool get isScenePaused =>
      isFullPageCoveringScene ||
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

  void _onTimeTick() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    for (final ctrl in [reveal, navCtrl, heatCtrl, settingsCtrl]) {
      ctrl.addStatusListener((_) {
        if (mounted) setState(() {});
      });
    }
    globalSearchFocus.addListener(() {
      if (mounted) {
        setState(() => searchFocused = globalSearchFocus.hasFocus);
      }
    });
    timeSync.addListener(_onTimeTick);
    timeSync.start(
      timeEndpointBuilder: () => api.endpoint('time'),
      client: api.client,
    );
    date = timeSync.campusToday;
    hour = timeSync.campusNow.hour;
    refresh();
    syncTimer = Timer.periodic(const Duration(seconds: 30), (_) => refresh());
  }

  @override
  void dispose() {
    timer?.cancel();
    syncTimer?.cancel();
    timeSync.removeListener(_onTimeTick);
    timeSync.dispose();
    globalSearchCtrl.dispose();
    globalSearchFocus.dispose();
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
        final cal = fresh['timeCalibration'];
        if (cal is Map) {
          timeSync.absorbBackendFallback(
            cal['epochMs'],
            cal['source'] as String?,
          );
        }
        final needsForcedPwd =
            fresh['user'] != null && fresh['mustChangePassword'] == true;
        setState(() {
          data = fresh;
          error = '';
          syncStale = false;
          if (!needsForcedPwd) _promptedForcePassword = false;
          if (viewingWeek <= 0) {
            viewingWeek = currentAcademicWeek;
          }
          if (DateTime(date.year, date.month, date.day).isBefore(campusToday)) {
            date = campusToday;
          }
          // Allow visitors to view guided sign-in pages for Timetable (2) & Bookings (4); reset Repair (5) or Admin Workbench (7) when unauthorized
          if ((page == 5 && fresh['user'] == null) ||
              (page == 7 && fresh['admin'] != true)) {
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

  // --- Global Search Activation & Indexing (A2 Custom Layout) ---
  void activateGlobalSearch({required bool narrow}) {
    if (page != 0) go(0);
    closeNavPopover();
    closeSettingsPopover();
    closeProfilePopover();
    setState(() {
      if (narrow) {
        searchExpanded = true;
      } else if (!sidebarOpen) {
        sidebarOpen = true;
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) globalSearchFocus.requestFocus();
    });
  }

  void collapseGlobalSearch({bool clearText = true}) {
    globalSearchFocus.unfocus();
    setState(() {
      searchExpanded = false;
      searchFocused = false;
      if (clearText) {
        globalSearchQuery = '';
        globalSearchCtrl.clear();
      }
    });
  }

  List<_GlobalSearchHit> buildGlobalSearchHits(String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty || data == null) return const [];
    final hits = <_GlobalSearchHit>[];

    // 1. Buildings
    for (final b in buildings) {
      final bid = safeStr(b['id']);
      final name = safeStr(b['name']);
      final kind = safeStr(b['kind']);
      if (name.toLowerCase().contains(q) ||
          kind.toLowerCase().contains(q) ||
          bid.toLowerCase().contains(q)) {
        final occ = buildingSceneData(b);
        final st = safeStr(occ['occState']);
        hits.add(
          _GlobalSearchHit(
            category: '建筑',
            icon: Icons.apartment_rounded,
            title: name,
            subtitle: '$kind · ${safeInt(b['floors'])} 层 · 点击在三维场景聚焦定位',
            badge: st.isNotEmpty ? st : null,
            badgeColor: st.isNotEmpty ? statusColor(st) : null,
            onSelect: () {
              collapseGlobalSearch();
              if (page != 0) go(0);
              choose(bid, locate: true);
              buildingDetails(b);
            },
          ),
        );
      }
    }

    // 2. Classrooms (173 rooms)
    for (final r in rooms) {
      if (hits.length >= 22) break;
      final rid = safeStr(r['id']);
      final rName = safeStr(r['name']);
      final bId = safeStr(r['building']);
      final bName = buildingName(bId);
      final equip = safeStr(r['equipment']);
      final kind = safeStr(r['kind']);
      final fullLabel = '$bName $rName';
      if (rName.toLowerCase().contains(q) ||
          rid.toLowerCase().contains(q) ||
          fullLabel.toLowerCase().contains(q) ||
          equip.toLowerCase().contains(q) ||
          kind.toLowerCase().contains(q)) {
        final st = status(r, date, start, end);
        hits.add(
          _GlobalSearchHit(
            category: '教室',
            icon: Icons.meeting_room_rounded,
            title: '$bName · $rName',
            subtitle: '${safeInt(r['floor'])} 层 · ${safeInt(r['capacity'])} 座 · $kind · $equip',
            badge: st,
            badgeColor: statusColor(st),
            onSelect: () {
              collapseGlobalSearch();
              choose(bId, locate: true);
              roomFinderMode = false;
              roomBuilding = bId;
              floor = 0;
              roomQuery = rName;
              onlyFree = false;
              go(3);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) schedule(r);
              });
            },
          ),
        );
      }
    }

    // 3. Teachers
    for (final t in rows('teachers')) {
      if (hits.length >= 28) break;
      final tid = safeStr(t['id']);
      final tName = safeStr(t['name']);
      final tCode = safeStr(t['code']);
      if (tName.toLowerCase().contains(q) ||
          tid.toLowerCase().contains(q) ||
          tCode.toLowerCase().contains(q)) {
        final count = rows('courses')
            .where((c) => safeStr(c['teacherId']).toLowerCase() == tid.toLowerCase())
            .length;
        hits.add(
          _GlobalSearchHit(
            category: '教师',
            icon: Icons.person_rounded,
            title: '$tName（$tCode）',
            subtitle: '账号 $tid · 本周共 $count 节授课安排',
            onSelect: () {
              collapseGlobalSearch();
              if (admin) {
                adminTimetableMode = 'teacher';
                adminSelectedTeacherId = tid;
                go(2);
              } else {
                final firstCourse = rows('courses').firstWhere(
                  (c) => safeStr(c['teacherId']).toLowerCase() == tid.toLowerCase(),
                  orElse: () => {},
                );
                if (firstCourse.isNotEmpty) {
                  final rm = rooms.firstWhere(
                    (r) => r['id'] == firstCourse['room'],
                    orElse: () => {},
                  );
                  if (rm.isNotEmpty) {
                    choose(safeStr(rm['building']), locate: true);
                    schedule(rm);
                    return;
                  }
                }
                go(2);
              }
            },
          ),
        );
      }
    }

    // 4. Courses
    for (final c in rows('courses')) {
      if (hits.length >= 34) break;
      final cName = safeStr(c['name']);
      final tName = safeStr(c['teacher']);
      final clsLabel = className(safeStr(c['classId']));
      if (cName.toLowerCase().contains(q) ||
          tName.toLowerCase().contains(q) ||
          clsLabel.toLowerCase().contains(q)) {
        final dIdx = (safeInt(c['day'], 1) - 1).clamp(0, 6);
        final rmId = safeStr(c['room']);
        hits.add(
          _GlobalSearchHit(
            category: '课程',
            icon: Icons.menu_book_rounded,
            title: '$cName · $tName [${courseWeekBadge(c)}]',
            subtitle:
                '星期${'一二三四五六日'[dIdx]} ${clock(safeInt(c['start']))}-${clock(safeInt(c['end']))} · ${roomName(rmId)} · $clsLabel',
            onSelect: () {
              collapseGlobalSearch();
              final rm = rooms.firstWhere((r) => r['id'] == rmId, orElse: () => {});
              if (rm.isNotEmpty) {
                choose(safeStr(rm['building']), locate: true);
                schedule(rm);
              } else {
                go(2);
              }
            },
          ),
        );
      }
    }

    // 5. Announcements
    for (final a in rows('announcements')) {
      if (hits.length >= 40) break;
      final title = safeStr(a['title']);
      final body = safeStr(a['body']);
      if (title.toLowerCase().contains(q) || body.toLowerCase().contains(q)) {
        hits.add(
          _GlobalSearchHit(
            category: '公告',
            icon: Icons.campaign_rounded,
            title: title,
            subtitle: body,
            onSelect: () {
              collapseGlobalSearch();
              go(6);
            },
          ),
        );
      }
    }

    return hits;
  }

  // --- Strictly Mutually Exclusive Floating Popovers (N4) ---
  void toggleSettingsPopover() {
    if (settingsOpen) {
      closeSettingsPopover();
    } else {
      collapseGlobalSearch(clearText: false);
      closeNavPopover();
      closeHeatPopover();
      closeProfilePopover();
      if (page != 0) go(0);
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

  void go(int p, {Offset? from, bool fromPortraitSettings = false}) {
    if (from != null) revealCenter = from;
    if (p != 0) {
      _returnToPortraitSettings = fromPortraitSettings;
      collapseGlobalSearch(clearText: false);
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
      collapseGlobalSearch(clearText: false);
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

  void replayIntroFlyover() {
    closeSettingsPopover();
    closeNavPopover();
    closeProfilePopover();
    if (page != 0) go(0);
    setState(() {
      selected = '';
      introReplay++;
    });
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
      collapseGlobalSearch(clearText: false);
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
      collapseGlobalSearch(clearText: false);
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

  int people(RowData b, int h, [DateTime? forDate]) {
    final evalD = forDate ?? activeHeatDate;
    final bid = safeStr(b['id']);
    final kind = safeStr(b['kind']);
    final isHol = holidayOn(evalD) != null;
    final slotStart = h * 60;
    final slotEnd = math.min(1440, slotStart + 60);

    // 1. Authoritative course-driven attendance in this building during [slotStart, slotEnd)
    final roomIds = {
      for (final r in rooms)
        if (r['building'] == bid) safeStr(r['id']),
    };
    final classSizesRaw = data?['classSizes'];
    final classSizes = classSizesRaw is Map ? classSizesRaw : const {};
    int scheduledStudents = 0;
    if (roomIds.isNotEmpty) {
      for (final c in rows('courses')) {
        if (!roomIds.contains(safeStr(c['room']))) continue;
        if (!isCourseActiveOnDate(c, evalD)) continue;
        if (safeInt(c['start']) < slotEnd && safeInt(c['end']) > slotStart) {
          final regCnt = safeInt(classSizes[safeStr(c['classId'])], 0);
          scheduledStudents += regCnt >= 10 ? regCnt : (38 + regCnt);
        }
      }
      for (final bk in rows('busy')) {
        if (!roomIds.contains(safeStr(bk['room']))) continue;
        if (bk['date'] == day(evalD) &&
            safeInt(bk['start']) < slotEnd &&
            safeInt(bk['end']) > slotStart) {
          scheduledStudents += 26;
        }
      }
    }

    // 2. Campus daily schedule & regional baseline curve
    double gauss(double center, double width) =>
        math.exp(-math.pow((h - center) / width, 2));

    double baseline = switch (kind) {
      '教学' =>
        14 +
            (h >= 7 && h <= 22 ? 48 * gauss(10.2, 3.2) + 46 * gauss(15.2, 3.4) + 32 * gauss(19.8, 2.2) : 0),
      '餐饮' =>
        24 +
            230 * gauss(7.6, 1.1) +
            510 * gauss(12.1, 1.25) +
            470 * gauss(18.0, 1.35),
      '生活' =>
        85 +
            435 * (h <= 7 ? gauss(3.5, 4.2) : (h >= 21 ? gauss(23.0, 2.4) : 0)) +
            195 * gauss(13.2, 1.3),
      '运动' =>
        20 + 115 * gauss(10.0, 2.4) + 310 * gauss(17.4, 2.1),
      '文体' =>
        28 + 140 * gauss(14.8, 2.8) + 275 * gauss(19.2, 2.2),
      '交通' =>
        22 + 195 * gauss(8.0, 1.2) + 140 * gauss(12.2, 1.3) + 215 * gauss(18.0, 1.5),
      _ => 40 + 180 * gauss(14.0, 3.5),
    };

    if (isHol) {
      baseline *= (kind == '教学' ? 0.42 : 0.68);
    }
    return (scheduledStudents + baseline).round();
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
    if (rows('courses').any((x) => isCourseActiveOnDate(x, d) && overlap(x))) {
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

  Map<String, dynamic> buildingSceneData(RowData b) {
    final bid = safeStr(b['id']);
    final bRooms = rooms.where((r) => r['building'] == bid).toList();
    final evalDate = heat ? activeHeatDate : date;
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
    if (maint > 0 &&
        (maint == total ||
            rows('maintenance').any(
              (m) => m['building'] == bid && safeStr(m['room']).isEmpty,
            ))) {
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
      page == 0 &&
      !searchExpanded &&
      !settingsOpen &&
      !profileOpen &&
      !navOpen &&
      !heat;

  void _handleSystemBack() {
    if (searchExpanded || globalSearchFocus.hasFocus) {
      collapseGlobalSearch();
    } else if (settingsOpen) {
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

    if (_wasNarrow && !narrow) {
      if (settingsOpen) {
        settingsOpen = false;
        settingsCtrl.value = 0;
      }
      if (searchExpanded) {
        searchExpanded = false;
      }
    }
    _wasNarrow = narrow;

    final maxR = math.sqrt(
      size.width * size.width + size.height * size.height,
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true): () =>
            activateGlobalSearch(narrow: narrow),
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
            activateGlobalSearch(narrow: narrow),
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (searchExpanded ||
              globalSearchFocus.hasFocus ||
              globalSearchQuery.isNotEmpty) {
            collapseGlobalSearch();
          }
        },
      },
      child: PopScope(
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
                      final pageAlpha = lerpDouble(
                        0.24,
                        0.90,
                        Curves.easeInOutCubic.transform(raw),
                      )!;
                      return Stack(
                        fit: StackFit.expand,
                        children: [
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
      'fullPageOpen': isFullPageCoveringScene,
      'focus': focus,
      'navFocus': navFocus,
      'introReplay': introReplay,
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
    final navW = sidebarOpen ? 268.0 : 68.0;
    final topSafe = MediaQuery.paddingOf(context).top;
    final bottomSafe = MediaQuery.paddingOf(context).bottom;
    final portraitPopupBottom = 94.0 + bottomSafe;
    final maxPopoverHeight = math.max(
      220.0,
      screenSize.height - (narrow ? portraitPopupBottom + 78 : 56),
    );

    final showSearchResults =
        globalSearchQuery.trim().isNotEmpty &&
        (narrow ? searchExpanded : (sidebarOpen && (searchFocused || globalSearchQuery.isNotEmpty)));
    final searchHits = showSearchResults
        ? buildGlobalSearchHits(globalSearchQuery)
        : const <_GlobalSearchHit>[];

    return Stack(
      children: [
        // Dismiss tap catcher when global search results or portrait search bar is open
        if ((narrow && searchExpanded) || (!narrow && showSearchResults))
          Positioned.fill(
            key: const ValueKey('overlay-search-backdrop'),
            child: PointerInterceptor(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => collapseGlobalSearch(
                  clearText: globalSearchQuery.trim().isEmpty,
                ),
                child: const SizedBox.expand(),
              ),
            ),
          ),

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
            width: narrow ? null : 364,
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

        // 3a. Portrait "More" Secondary Menu Sheet (integrates 建筑/教室/报修/公告/热力/运镜/账户/明暗设置)
        if (settingsOpen && narrow)
          Positioned(
            key: const ValueKey('overlay-portrait-more-menu'),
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
                    portraitMoreMenuSheet(maxPopoverHeight),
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
                      radius: HigTokens.rPanel,
                      padding: const EdgeInsets.all(16),
                      profileDetailsContent(inPopover: true),
                    ),
                  ),
                ),
              ),
            ),
          ),

        // 4. Active navigation compact pill (positioned cleanly to the left of the top-right Notification Bell!)
        if (navigating && !navOpen && !(narrow && searchExpanded))
          Positioned(
            key: const ValueKey('overlay-nav-pill'),
            top: topSafe + 12,
            right: 16 + HigTokens.circleButtonSize + 10,
            child: PointerInterceptor(
              child: wrapUiPauseRegion(
                Glass(
                  radius: 23,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.navigation_rounded, size: 17, color: pal.ink),
                      const SizedBox(width: 7),
                      GestureDetector(
                        onTap: () => toggleNavPopover(),
                        child: label(
                          '${buildingName(routeA)} → ${buildingName(routeB)}',
                          size: 14,
                          weight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 8),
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

        // 5. TOP-RIGHT NOTIFICATION BELL (Always top-right in both Landscape & Portrait; opens GlassModal dialog!)
        Positioned(
          key: const ValueKey('overlay-top-right-notifications'),
          top: topSafe + 12,
          right: 16,
          child: PointerInterceptor(
            child: wrapUiPauseRegion(
              GlassCircleButton(
                icon: unreadNotifications > 0
                    ? Icons.notifications_active_rounded
                    : Icons.notifications_none_rounded,
                tooltip: signed
                    ? (unreadNotifications > 0
                          ? '通知中心（$unreadNotifications 条未读）'
                          : '通知中心')
                    : '校园通知与公告动态',
                badgeCount: unreadNotifications,
                onTap: openNotificationsModal,
              ),
            ),
          ),
        ),

        // 6. PORTRAIT TOP-LEFT MORPHING GLOBAL SEARCH (Circular Frosted Button -> Expands horizontally into Frosted Search Bar!)
        if (narrow)
          Positioned(
            key: const ValueKey('overlay-portrait-top-left-search'),
            top: topSafe + 12,
            left: 14,
            child: PointerInterceptor(
              child: wrapUiPauseRegion(
                portraitMorphingSearchBar(screenSize.width),
              ),
            ),
          ),

        // 7. GLOBAL SEARCH RESULTS FROSTED PANEL (Landscape: right of top-of-sidebar search; Portrait: below expanded search bar)
        if (showSearchResults)
          Positioned(
            key: const ValueKey('overlay-global-search-results'),
            top: narrow ? topSafe + 66 : 64,
            left: narrow ? 14 : navW + 26,
            right: narrow ? 14 : null,
            width: narrow ? null : 390,
            child: PointerInterceptor(
              child: wrapUiPauseRegion(
                globalSearchResultsCard(searchHits, screenSize.height),
              ),
            ),
          ),

        // 8. Navigation Dock:
        //    - Portrait: 4 Core Entries Capsule ("课表", "导航", "预约", "更多")
        //    - Landscape: Left Frosted Sidebar with Global Search pinned at the very top of the expanded list
        if (narrow)
          Align(
            key: const ValueKey('overlay-bottom-dock'),
            alignment: Alignment.bottomCenter,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                child: PointerInterceptor(
                  child: wrapUiPauseRegion(
                    Glass(
                      radius: 34,
                      portraitFourTabDock(),
                    ),
                  ),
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

  /// Portrait Top-Left Global Search: Morphs smoothly from a 46x46 Frosted Glass Circle into an elongated Frosted Search Bar!
  Widget portraitMorphingSearchBar(double screenWidth) {
    final expandedWidth = math.min(
      360.0,
      math.max(210.0, screenWidth - 14 - 16 - HigTokens.circleButtonSize - 12),
    );
    return Glass(
      radius: HigTokens.circleButtonSize / 2,
      nativeIosGlass: false,
      AnimatedContainer(
        duration: Duration(milliseconds: searchExpanded ? 340 : 250),
        curve: searchExpanded ? Curves.easeOutBack : Curves.easeInOutCubic,
        width: searchExpanded ? expandedWidth : HigTokens.circleButtonSize,
        height: HigTokens.circleButtonSize,
        child: searchExpanded
            ? Row(
                children: [
                  const SizedBox(width: 13),
                  Icon(Icons.search_rounded, size: 20, color: pal.ink),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: globalSearchCtrl,
                      focusNode: globalSearchFocus,
                      style: TextStyle(
                        fontSize: HigTokens.subhead,
                        color: pal.ink,
                        fontWeight: FontWeight.w500,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        filled: false,
                        hintText: '搜索建筑、教室、课程、公告…',
                        hintStyle: TextStyle(
                          fontSize: HigTokens.subhead,
                          color: pal.muted,
                        ),
                        contentPadding: EdgeInsets.zero,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                      ),
                      onChanged: (v) => setState(() => globalSearchQuery = v),
                      onSubmitted: (v) {
                        final hits = buildGlobalSearchHits(v);
                        if (hits.isNotEmpty) hits.first.onSelect();
                      },
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: '收起搜索',
                    onPressed: () => collapseGlobalSearch(clearText: true),
                    icon: Icon(Icons.close_rounded, size: 19, color: pal.muted),
                  ),
                  const SizedBox(width: 2),
                ],
              )
            : Material(
                color: Colors.transparent,
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => activateGlobalSearch(narrow: true),
                  child: Center(
                    child: Icon(Icons.search_rounded, size: 21, color: pal.ink),
                  ),
                ),
              ),
      ),
    );
  }

  /// Landscape Pinned Top-of-List Global Search Bar inside the expanded left sidebar.
  Widget sidebarTopSearchBox() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
    child: Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 11),
      decoration: BoxDecoration(
        color: pal.inputFill,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: searchFocused ? pal.accent.withValues(alpha: 0.55) : pal.glassBorder,
          width: searchFocused ? 1.3 : 1.0,
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.search_rounded,
            size: 18,
            color: searchFocused ? pal.ink : pal.muted,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: globalSearchCtrl,
              focusNode: globalSearchFocus,
              style: TextStyle(
                fontSize: HigTokens.subhead,
                color: pal.ink,
                fontWeight: FontWeight.w500,
              ),
              decoration: InputDecoration(
                isDense: true,
                filled: false,
                hintText: '全局搜索 (⌘K)',
                hintStyle: TextStyle(
                  fontSize: 13.5,
                  color: pal.muted,
                ),
                contentPadding: EdgeInsets.zero,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
              ),
              onChanged: (v) => setState(() => globalSearchQuery = v),
              onSubmitted: (v) {
                final hits = buildGlobalSearchHits(v);
                if (hits.isNotEmpty) hits.first.onSelect();
              },
            ),
          ),
          if (globalSearchQuery.isNotEmpty)
            GestureDetector(
              onTap: () {
                globalSearchCtrl.clear();
                setState(() => globalSearchQuery = '');
              },
              child: Icon(Icons.cancel_rounded, size: 17, color: pal.muted),
            ),
        ],
      ),
    ),
  );

  Widget globalSearchResultsCard(List<_GlobalSearchHit> hits, double screenH) {
    return Glass(
      radius: HigTokens.rPanel,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: math.min(420, screenH * 0.56),
        ),
        child: hits.isEmpty
            ? GlassEmptyState(
                icon: Icons.manage_search_rounded,
                title: '未找到「${globalSearchQuery.trim()}」相关结果',
                subtitle: '支持搜索建筑名称、教室编号（如 101）、课程名、任课教师或校园公告关键词',
                actionText: '清空搜索词',
                actionIcon: Icons.refresh_rounded,
                onAction: () {
                  globalSearchCtrl.clear();
                  setState(() => globalSearchQuery = '');
                },
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: label(
                            '全局检索结果（${hits.length}）· 回车直达首项',
                            size: HigTokens.footnote,
                            color: pal.muted,
                            weight: FontWeight.w600,
                          ),
                        ),
                        GestureDetector(
                          onTap: () => collapseGlobalSearch(),
                          child: label(
                            '关闭',
                            size: HigTokens.footnote,
                            weight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: hits.length,
                      separatorBuilder: (_, __) =>
                          Divider(height: 1, color: pal.line),
                      itemBuilder: (_, idx) {
                        final h = hits[idx];
                        return Material(
                          color: Colors.transparent,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(HigTokens.rControl),
                            onTap: h.onSelect,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 9,
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 36,
                                    height: 36,
                                    decoration: BoxDecoration(
                                      color: pal.accentSoft,
                                      borderRadius: BorderRadius.circular(11),
                                    ),
                                    alignment: Alignment.center,
                                    child: Icon(h.icon, size: 19, color: pal.ink),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 6,
                                                vertical: 1.5,
                                              ),
                                              decoration: BoxDecoration(
                                                color: pal.accentSoft,
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                              child: Text(
                                                h.category,
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w700,
                                                  color: pal.muted,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            Expanded(
                                              child: label(
                                                h.title,
                                                size: HigTokens.subhead,
                                                weight: FontWeight.w700,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 2),
                                        label(
                                          h.subtitle,
                                          size: HigTokens.footnote,
                                          color: pal.muted,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (h.badge != null &&
                                      h.badgeColor != null) ...[
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: h.badgeColor!.withValues(
                                          alpha: 0.14,
                                        ),
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                          color: h.badgeColor!.withValues(
                                            alpha: 0.35,
                                          ),
                                        ),
                                      ),
                                      child: Text(
                                        h.badge!,
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: h.badgeColor,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget navDock() {
    final indices = visiblePageIndices;
    return Glass(
      radius: HigTokens.rPanel,
      AnimatedSwitcher(
        duration: const Duration(milliseconds: 240),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        child: !sidebarOpen
            ? SizedBox(
                key: const ValueKey('collapsed'),
                width: 68,
                child: Column(
                  children: [
                    const SizedBox(height: 8),
                    IconButton(
                      tooltip: '展开导航栏',
                      onPressed: () => setState(() => sidebarOpen = true),
                      icon: Icon(Icons.menu_rounded, color: pal.ink),
                    ),
                    IconButton(
                      tooltip: '全局搜索 (⌘K)',
                      onPressed: () => activateGlobalSearch(narrow: false),
                      icon: Icon(Icons.search_rounded, size: 21, color: pal.ink),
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
                            IconButton(
                              tooltip: '重播俯视至大门主楼 FPV 运镜',
                              onPressed: replayIntroFlyover,
                              icon: Icon(
                                Icons.flight_takeoff_rounded,
                                color: pal.muted,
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
                width: 268,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 8, 2),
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
                    // Landscape Global Search pinned directly at the top of the expanded sidebar list!
                    sidebarTopSearchBox(),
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
            _sidebarEntry(
              icon: Icons.flight_takeoff_rounded,
              title: '俯视导览运镜',
              active: false,
              onTap: replayIntroFlyover,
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
    padding: const EdgeInsets.only(bottom: 4),
    child: Material(
      color: Colors.transparent,
      child: InkWell(
        onTapDown: onTapDown,
        onTap: onTap,
        borderRadius: BorderRadius.circular(HigTokens.rCard),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10.5),
          decoration: BoxDecoration(
            color: active ? pal.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(HigTokens.rCard),
          ),
          child: Row(
            children: [
              Icon(icon, size: 20.5, color: active ? pal.ink : pal.muted),
              const SizedBox(width: 12),
              Expanded(
                child: label(
                  title,
                  size: HigTokens.body,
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
                borderRadius: BorderRadius.circular(HigTokens.rControl),
                onTap: () => toggleProfile(narrow: false),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: pal.cardFill,
                    borderRadius: BorderRadius.circular(HigTokens.rControl),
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
                              : '登录 / 学生注册',
                          size: HigTokens.body,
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
                  borderRadius: BorderRadius.circular(HigTokens.rControl),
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
          SizedBox(
            width: 60,
            child: label(k, size: HigTokens.subhead, color: pal.muted),
          ),
          Expanded(
            child: label(
              v.isEmpty ? '未填写' : v,
              size: HigTokens.subhead,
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
                  size: HigTokens.body,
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
              borderRadius: BorderRadius.circular(HigTokens.rBadge),
              border: Border.all(color: pal.warnColor.withValues(alpha: 0.4)),
            ),
            child: label(
              '当前使用初始密码，请先修改密码',
              size: 13,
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
                  closeSettingsPopover();
                  manageRoles();
                },
              ),
              GlassButton(
                compact: true,
                text: '班级管理',
                onPressed: () {
                  if (inPopover) closeProfilePopover();
                  closeSettingsPopover();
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

  /// Portrait Bottom Frosted Capsule with exactly 4 Core Entries: 课表, 导航, 预约, 更多!
  Widget portraitFourTabDock() {
    final inSecondaryPage =
        page == 1 || page == 3 || page == 5 || page == 6 || page == 7;
    return SizedBox(
      height: 66,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          children: [
            Expanded(
              child: _bottomNavItem(
                icon: Icons.calendar_month_rounded,
                title: '课表',
                active: page == 2,
                onTapDown: (d) => revealCenter = d.globalPosition,
                onTap: () => go(2),
              ),
            ),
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
                icon: Icons.event_available_rounded,
                title: '预约',
                active: page == 4,
                onTapDown: (d) => revealCenter = d.globalPosition,
                onTap: () => go(4),
              ),
            ),
            Expanded(
              child: _bottomNavItem(
                icon: Icons.grid_view_rounded,
                title: '更多',
                active: settingsOpen || heat || inSecondaryPage,
                onTap: toggleSettingsPopover,
              ),
            ),
          ],
        ),
      ),
    );
  }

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
      margin: const EdgeInsets.symmetric(horizontal: 3, vertical: 6),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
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

  /// Portrait "More" Frosted Liquid Glass Secondary Menu integrating merged features & settings.
  Widget portraitMoreMenuSheet(double maxHeight) {
    final annList = rows('announcements');
    final annCount = annList.length;
    final freeRoomCount = rooms
        .where((r) => status(r, date, start, end) == '空闲')
        .length;
    final repairCount = rows('repairs')
        .where((r) => safeStr(r['status']) != '已完成')
        .length;

    Widget featureTile({
      required IconData icon,
      required String title,
      required String sub,
      required VoidCallback onTap,
      GestureTapDownCallback? onTapDown,
      bool active = false,
    }) => Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(HigTokens.rCard),
        onTapDown: onTapDown,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
          decoration: BoxDecoration(
            color: active ? pal.accentSoft : pal.cardFill,
            borderRadius: BorderRadius.circular(HigTokens.rCard),
            border: Border.all(color: pal.glassBorder),
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: pal.accentSoft,
                  borderRadius: BorderRadius.circular(11),
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 19, color: pal.ink),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    label(
                      title,
                      size: HigTokens.subhead,
                      weight: FontWeight.w700,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    label(
                      sub,
                      size: 12,
                      color: pal.muted,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return Glass(
      radius: HigTokens.rSheet,
      padding: const EdgeInsets.fromLTRB(16, 15, 16, 16),
      ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.grid_view_rounded, size: 20, color: pal.ink),
                  const SizedBox(width: 8),
                  Expanded(
                    child: label('更多功能与设置', size: 18, weight: FontWeight.w700),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: closeSettingsPopover,
                    icon: Icon(Icons.close_rounded, size: 20, color: pal.muted),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              if (admin) ...[
                featureTile(
                  icon: Icons.space_dashboard_rounded,
                  title: '管理员全权工作台',
                  sub: '全校态势、批量导师生/课表分发与校历周次配置',
                  active: page == 7,
                  onTapDown: (d) => revealCenter = d.globalPosition,
                  onTap: () => go(7, fromPortraitSettings: true),
                ),
                const SizedBox(height: 9),
              ],

              // 1. 2x2 Merged Campus Service Tiles (建筑目录 / 教室资源 / 设施报修 / 校园公告)
              Row(
                children: [
                  Expanded(
                    child: featureTile(
                      icon: Icons.apartment_rounded,
                      title: '建筑目录',
                      sub: '${buildings.length} 栋三维建筑',
                      onTapDown: (d) => revealCenter = d.globalPosition,
                      onTap: () => go(1, fromPortraitSettings: true),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: featureTile(
                      icon: Icons.meeting_room_rounded,
                      title: pageTitle(2),
                      sub: '当前空闲 $freeRoomCount 间',
                      onTapDown: (d) => revealCenter = d.globalPosition,
                      onTap: () => go(3, fromPortraitSettings: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 9),
              Row(
                children: [
                  Expanded(
                    child: featureTile(
                      icon: Icons.handyman_rounded,
                      title: pageTitle(4),
                      sub: signed
                          ? (repairCount > 0 ? '$repairCount 单处理中' : '报修与维护')
                          : '登录后可报修',
                      onTapDown: (d) => revealCenter = d.globalPosition,
                      onTap: () async {
                        if (!signed) {
                          closeSettingsPopover();
                          if (await account() && mounted) {
                            go(5, fromPortraitSettings: true);
                          }
                        } else {
                          go(5, fromPortraitSettings: true);
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: featureTile(
                      icon: Icons.campaign_rounded,
                      title: pageTitle(5),
                      sub: annCount > 0 ? '共 $annCount 条公告' : '暂无公告',
                      onTapDown: (d) => revealCenter = d.globalPosition,
                      onTap: () => go(6, fromPortraitSettings: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 9),

              // 2. 3D Digital Twin Tools Row (人流热力 & 俯视导览 FPV 运镜)
              Row(
                children: [
                  Expanded(
                    child: featureTile(
                      icon: heat
                          ? Icons.thermostat_rounded
                          : Icons.layers_outlined,
                      title: heat ? '热力已开启' : '人流热力',
                      sub: '24h 时间轴与分布',
                      active: heat,
                      onTap: toggleHeat,
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: featureTile(
                      icon: Icons.flight_takeoff_rounded,
                      title: '导览运镜',
                      sub: '俯视转大门主楼',
                      onTap: replayIntroFlyover,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 11),

              // 3. Account & Admin Management Card
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: pal.cardFill,
                  borderRadius: BorderRadius.circular(HigTokens.rCard),
                  border: Border.all(color: pal.glassBorder),
                ),
                child: signed
                    ? profileDetailsContent(inPopover: false)
                    : InkWell(
                        borderRadius: BorderRadius.circular(HigTokens.rControl),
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
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  label(
                                    '登录 / 学生注册',
                                    size: HigTokens.body,
                                    weight: FontWeight.w700,
                                  ),
                                  label(
                                    '同步个人课表、预约审核与通知提醒',
                                    size: HigTokens.footnote,
                                    color: pal.muted,
                                  ),
                                ],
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

              // 4. Unified Apple Segmented Appearance Control
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: pal.cardFill,
                  borderRadius: BorderRadius.circular(HigTokens.rCard),
                  border: Border.all(color: pal.glassBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    label('外观主题', size: HigTokens.subhead, weight: FontWeight.w700),
                    const SizedBox(height: 8),
                    GlassSegmentedControl<bool>(
                      value: widget.darkMode,
                      segments: const [
                        (false, '浅色玻璃', Icons.light_mode_rounded),
                        (true, '深色玻璃', Icons.dark_mode_outlined),
                      ],
                      onChanged: (isDark) {
                        if (widget.darkMode != isDark) {
                          widget.onToggleTheme();
                        }
                      },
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
      radius: HigTokens.rPanel,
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
                    borderRadius: BorderRadius.circular(HigTokens.rBadge),
                  ),
                  child: label(
                    '导航中',
                    size: 13.5,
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
              borderRadius: BorderRadius.circular(HigTokens.rControl),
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
    radius: HigTokens.rPanel,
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
                  child: GlassSegmentedControl<int>(
                    value: heatTab,
                    segments: const [
                      (0, '概览', Icons.dashboard_outlined),
                      (1, '24h 趋势', Icons.show_chart_rounded),
                      (2, '区域排行', Icons.bar_chart_rounded),
                    ],
                    onChanged: (idx) => setState(() => heatTab = idx),
                  ),
                ),
                const SizedBox(width: 6),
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
                          size: 13.5,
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
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                GlassButton(
                  compact: true,
                  icon: Icons.event_rounded,
                  text: () {
                    final d = activeHeatDate;
                    final w = weekOfDate(d);
                    final hol = holidayOn(d);
                    final wTag = hol != null
                        ? '休·${safeStr(hol['title'])}'
                        : (w >= 1 && w <= totalSemesterWeeks
                              ? '第$w周·${w.isOdd ? '单周' : '双周'}'
                              : '非教学周');
                    return '推演日：${day(d)}（$wTag）';
                  }(),
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: activeHeatDate,
                      firstDate: semesterStartMonday.subtract(
                        const Duration(days: 30),
                      ),
                      lastDate: DateTime(campusToday.year + 2, 12, 31),
                      builder: (c, child) => PointerInterceptor(child: child!),
                    );
                    if (picked != null) {
                      setState(() => heatPreviewDate = picked);
                    }
                  },
                ),
                if (heatPreviewDate != null &&
                    !DateTime(
                      heatPreviewDate!.year,
                      heatPreviewDate!.month,
                      heatPreviewDate!.day,
                    ).isAtSameMomentAs(campusToday))
                  GlassButton(
                    compact: true,
                    icon: Icons.today_rounded,
                    text: '回到今日',
                    onPressed: () => setState(() {
                      heatPreviewDate = null;
                      hour = campusNow.hour;
                    }),
                  ),
                _legendDot(pal.freeColor, '低密 <240人'),
                _legendDot(pal.warnColor, '中密 240–490人'),
                _legendDot(pal.busyColor, '高密 >490人'),
                label(
                  '注：建筑着色同步所选日期生效排课/预约（含单双周与假期停课），人流按排课班级规模与作息推演',
                  size: HigTokens.footnote,
                  color: pal.muted,
                ),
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
      label(text, size: HigTokens.footnote, color: pal.muted),
    ],
  );

  Widget metricChips() {
    final evalDate = activeHeatDate;
    final evalMin = hour * 60;
    final free = rooms
        .where(
          (r) =>
              status(r, evalDate, evalMin, math.min(1440, evalMin + 60)) ==
              '空闲',
        )
        .length;
    final activeClassesNow = rows('courses')
        .where(
          (c) =>
              isCourseActiveOnDate(c, evalDate) &&
              safeInt(c['start']) < math.min(1440, evalMin + 60) &&
              safeInt(c['end']) > evalMin,
        )
        .length;
    final items = [
      (activeClassesNow, '${clock(evalMin)} 在授课堂', Icons.menu_book_rounded),
      (free, '${clock(evalMin)} 空闲空间', Icons.door_sliding_outlined),
      (
        buildings.fold<int>(0, (v, b) => v + people(b, hour, evalDate)),
        '课表与作息推演人数',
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
              borderRadius: BorderRadius.circular(HigTokens.rControl),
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
                label(it.$2, size: HigTokens.subhead, color: pal.muted),
              ],
            ),
          ),
      ],
    );
  }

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
        borderRadius: BorderRadius.circular(HigTokens.rControl),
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
    final backText = _returnToPortraitSettings ? '返回更多' : '返回场景';
    return ColoredBox(
      color: pal.solidPageBg.withValues(alpha: pageAlpha),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                narrow ? 12 : 28,
                12,
                narrow ? 16 : 28,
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
                      size: HigTokens.title1,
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
                  const SizedBox(width: 6),
                  // Keep top-right Frosted Notification Bell consistently accessible in subpages too!
                  GlassCircleButton(
                    size: 40,
                    icon: unreadNotifications > 0
                        ? Icons.notifications_active_rounded
                        : Icons.notifications_none_rounded,
                    tooltip: '通知中心',
                    badgeCount: unreadNotifications,
                    onTap: openNotificationsModal,
                  ),
                ],
              ),
            ),
            Expanded(
              child: data == null
                  ? (error.isEmpty
                        ? const GlassSkeletonView()
                        : Center(
                            child: GlassEmptyState(
                              icon: Icons.wifi_off_rounded,
                              title: error,
                              subtitle: '请确认校园后端服务已启动且网络连接正常',
                              actionText: '重新连接',
                              actionIcon: Icons.refresh_rounded,
                              onAction: refresh,
                            ),
                          ))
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
                                if (page == 2 || page == 7 || syncStale)
                                  dataVersionBar(),
                                switch (page) {
                                  1 => buildingPanel(),
                                  2 => timetablePage(),
                                  4 => bookingsPage(),
                                  5 => repairsPage(),
                                  7 => adminWorkbenchPage(),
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
            Expanded(
              child: label(
                title,
                size: HigTokens.title2,
                weight: FontWeight.w700,
              ),
            ),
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
        size: HigTokens.body,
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
              prefixIcon: Icon(Icons.search_rounded),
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
            GlassEmptyState(
              icon: Icons.domain_disabled_rounded,
              title: '没有匹配的校园建筑',
              subtitle: '请尝试切换分类标签或重置搜索关键词',
              actionText: '显示全部建筑',
              actionIcon: Icons.filter_alt_off_rounded,
              onAction: () => setState(() {
                query = '';
                category = '全部';
              }),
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
                          size: HigTokens.subhead,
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

  /// Top-Right Notification Center Modal (uses exact same `showGlassModal` + `GlassDialog` frosted transition!).
  Future<void> openNotificationsModal() async {
    bool onlyUnread = false;
    await showGlassModal<void>(
      builder: (modalCtx) => StatefulBuilder(
        builder: (c, setModalState) {
          final allItems = rows('notifications');
          final unreadCnt = allItems
              .where((n) => safeInt(n['isRead']) == 0)
              .length;
          final filtered = onlyUnread
              ? allItems.where((n) => safeInt(n['isRead']) == 0).toList()
              : allItems;
          final publicAnnouncements = rows('announcements');

          IconData kindIcon(String k) => switch (k) {
            'booking' => Icons.event_available_rounded,
            'course' => Icons.calendar_month_rounded,
            'repair' => Icons.handyman_rounded,
            'announce' => Icons.campaign_rounded,
            _ => Icons.notifications_rounded,
          };

          Color kindColor(String k) => switch (k) {
            'booking' => pal.freeColor,
            'repair' => pal.warnColor,
            _ => pal.ink,
          };

          int pageForTarget(String target) => switch (target) {
            'buildings' => 1,
            'timetable' => 2,
            'rooms' => 3,
            'bookings' => 4,
            'repairs' => 5,
            'announcements' => 6,
            'workbench' => 7,
            _ => 0,
          };

          return GlassDialog(
            maxWidth: 490,
            title: signed ? '通知中心' : '校园动态与通知',
            titleTrailing: (signed && unreadCnt > 0)
                ? GlassButton(
                    compact: true,
                    icon: Icons.done_all_rounded,
                    text: '全部已读',
                    onPressed: () async {
                      await submit('notification/read', {'all': true});
                      if (c.mounted) setModalState(() {});
                    },
                  )
                : null,
            content: !signed
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: pal.cardFill,
                          borderRadius: BorderRadius.circular(HigTokens.rCard),
                          border: Border.all(color: pal.glassBorder),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.lock_person_outlined,
                              color: pal.ink,
                              size: 22,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: label(
                                '登录校园账户即可实时接收预约审核结果、班级调课与报修进度提醒',
                                size: 13.5,
                                color: pal.muted,
                              ),
                            ),
                            const SizedBox(width: 8),
                            GlassButton(
                              primary: true,
                              compact: true,
                              text: '登录',
                              onPressed: () {
                                Navigator.of(c).pop();
                                account();
                              },
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      label(
                        '最新校园公告（${publicAnnouncements.length}）',
                        size: HigTokens.subhead,
                        weight: FontWeight.w700,
                        color: pal.muted,
                      ),
                      const SizedBox(height: 8),
                      if (publicAnnouncements.isEmpty)
                        const GlassEmptyState(
                          icon: Icons.campaign_outlined,
                          title: '暂无公开公告',
                          subtitle: '学校发布的最新通知公告将在此实时展示',
                        )
                      else
                        for (final a in publicAnnouncements.take(6))
                          Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.all(13),
                            decoration: BoxDecoration(
                              color: pal.inputFill,
                              borderRadius:
                                  BorderRadius.circular(HigTokens.rCard),
                              border: Border.all(color: pal.glassBorder),
                            ),
                            child: InkWell(
                              onTap: () {
                                Navigator.of(c).pop();
                                go(6);
                              },
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  label(
                                    safeStr(a['title']),
                                    size: HigTokens.body,
                                    weight: FontWeight.w700,
                                  ),
                                  const SizedBox(height: 4),
                                  label(
                                    safeStr(a['body']),
                                    size: 13.5,
                                    color: pal.muted,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 4),
                                  label(
                                    formatTimestamp(a['created']),
                                    size: 12,
                                    color: pal.muted,
                                    tabularFigures: true,
                                  ),
                                ],
                              ),
                            ),
                          ),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      GlassSegmentedControl<bool>(
                        value: onlyUnread,
                        segments: [
                          (
                            false,
                            '全部通知（${allItems.length}）',
                            Icons.inbox_rounded,
                          ),
                          (
                            true,
                            '未读（$unreadCnt）',
                            Icons.mark_email_unread_outlined,
                          ),
                        ],
                        onChanged: (v) => setModalState(() => onlyUnread = v),
                      ),
                      const SizedBox(height: 12),
                      if (filtered.isEmpty)
                        GlassEmptyState(
                          icon: onlyUnread
                              ? Icons.task_alt_rounded
                              : Icons.notifications_paused_outlined,
                          title: onlyUnread ? '太棒了，所有通知均已读' : '暂无站内通知',
                          subtitle: '预约审核结果、排课调课变动、报修工单与重要校园公告将第一时间汇聚于此',
                          actionText: onlyUnread && allItems.isNotEmpty
                              ? '查看历史通知'
                              : null,
                          onAction: onlyUnread && allItems.isNotEmpty
                              ? () => setModalState(() => onlyUnread = false)
                              : null,
                        )
                      else
                        for (final n in filtered)
                          Builder(
                            builder: (_) {
                              final unread = safeInt(n['isRead']) == 0;
                              final kind = safeStr(n['kind']);
                              final kCol = kindColor(kind);
                              final targetP = pageForTarget(
                                safeStr(n['targetPage']),
                              );
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: Material(
                                  color: Colors.transparent,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(
                                      HigTokens.rCard,
                                    ),
                                    onTap: () async {
                                      if (unread) {
                                        await submit('notification/read', {
                                          'id': n['id'],
                                        });
                                      }
                                      if (c.mounted) Navigator.of(c).pop();
                                      if (targetP != 0) go(targetP);
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.all(13),
                                      decoration: BoxDecoration(
                                        color: unread
                                            ? pal.cardFill
                                            : pal.inputFill.withValues(
                                                alpha: 0.65,
                                              ),
                                        borderRadius: BorderRadius.circular(
                                          HigTokens.rCard,
                                        ),
                                        border: Border.all(
                                          color: unread
                                              ? pal.accent.withValues(
                                                  alpha: 0.32,
                                                )
                                              : pal.glassBorder,
                                        ),
                                      ),
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Container(
                                            width: 36,
                                            height: 36,
                                            decoration: BoxDecoration(
                                              color: kCol.withValues(
                                                alpha: 0.14,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(11),
                                            ),
                                            alignment: Alignment.center,
                                            child: Icon(
                                              kindIcon(kind),
                                              size: 19,
                                              color: kCol,
                                            ),
                                          ),
                                          const SizedBox(width: 11),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Row(
                                                  children: [
                                                    if (unread) ...[
                                                      Container(
                                                        width: 7.5,
                                                        height: 7.5,
                                                        decoration:
                                                            BoxDecoration(
                                                              color:
                                                                  pal.busyColor,
                                                              shape: BoxShape
                                                                  .circle,
                                                            ),
                                                      ),
                                                      const SizedBox(width: 6),
                                                    ],
                                                    Expanded(
                                                      child: label(
                                                        safeStr(n['title']),
                                                        size: HigTokens.body,
                                                        weight: unread
                                                            ? FontWeight.w700
                                                            : FontWeight.w600,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                                const SizedBox(height: 4),
                                                label(
                                                  safeStr(n['body']),
                                                  size: 13.5,
                                                  color: pal.muted,
                                                ),
                                                const SizedBox(height: 5),
                                                label(
                                                  formatTimestamp(n['created']),
                                                  size: 12,
                                                  color: pal.muted,
                                                  tabularFigures: true,
                                                ),
                                              ],
                                            ),
                                          ),
                                          if (targetP != 0)
                                            Icon(
                                              Icons.chevron_right_rounded,
                                              size: 18,
                                              color: pal.muted,
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                    ],
                  ),
            actions: [
              GlassButton(
                text: '关闭',
                onPressed: () => Navigator.of(c).pop(),
              ),
            ],
          );
        },
      ),
    );
  }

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
              roomFinderMode = false;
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
            size: HigTokens.subhead,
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
      old.active != active ||
      old.color != color ||
      old.values.length != values.length;
}
