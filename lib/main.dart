import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, LogicalKeyboardKey, SystemUiOverlayStyle;
import 'package:material_ui/material_ui.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode, launchUrl;

import 'account_rules.dart';
import 'announcement_scope.dart';
import 'api.dart';
import 'app_update.dart';
import 'build_config.dart';
import 'design.dart';
import 'navigation.dart';
import 'photo_compress.dart' show PhotoAccessDeniedException;
import 'qr_code.dart';
import 'qr_scan.dart';
import 'scene/scene.dart';
import 'time_sync.dart';

part 'resources.dart';
part 'workbench.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await BuildConfig.verifyNativeBuildEnv();
  await initSavedDarkMode();
  await initSavedBookingTemplates();
  await initSavedIgnoredUpdateVersion();
  runApp(const CampusApp());
}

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
    // 移动端适配：系统字体放大超过 1.3 倍时固定在 1.3，避免固定高度的卡片/按钮溢出；
    // 状态栏/导航栏透明（Android 15+ 强制边到边），图标明暗跟随应用的深浅色而不是系统设置。
    builder: (context, child) {
      final mq = MediaQuery.of(context);
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarContrastEnforced: false,
          statusBarIconBrightness: darkMode ? Brightness.light : Brightness.dark,
          statusBarBrightness: darkMode ? Brightness.dark : Brightness.light,
          systemNavigationBarIconBrightness:
              darkMode ? Brightness.light : Brightness.dark,
        ),
        child: MediaQuery(
          data: mq.copyWith(
            textScaler: mq.textScaler.clamp(
              minScaleFactor: 0.85,
              maxScaleFactor: 1.3,
            ),
          ),
          child: child ?? const SizedBox.shrink(),
        ),
      );
    },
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

String safeStr(dynamic v, [String fallback = '']) {
  final s = v?.toString() ?? '';
  return s.trim().isEmpty ? fallback : s;
}
int safeInt(dynamic v, [int fallback = 0]) {
  if (v is int) return v;
  final d = v is num ? v.toDouble() : double.tryParse(v?.toString().trim() ?? '');
  return d == null || !d.isFinite ? fallback : d.round();
}
double safeDouble(dynamic v, [double fallback = 0]) {
  final d = v is num ? v.toDouble() : double.tryParse(v?.toString().trim() ?? '');
  return d == null || !d.isFinite ? fallback : d;
}

String day(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String clock(int m) {
  final v = m.clamp(0, 1440);
  return '${(v ~/ 60).toString().padLeft(2, '0')}:${(v % 60).toString().padLeft(2, '0')}';
}

final RegExp _tzSuffix = RegExp(r'(Z|[+-]\d{2}:?\d{2})$', caseSensitive: false);

String formatTimestamp(dynamic raw) {
  final s = safeStr(raw).trim();
  if (s.isEmpty) return '';
  final dt = DateTime.tryParse(s);
  // 不带时区的时间戳本来就是校园时间，按设备时区再换算会偏移
  if (dt != null && _tzSuffix.hasMatch(s)) {
    final local = dt.toUtc().add(const Duration(hours: 8));
    return '${day(local)} ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }
  final cleaned = s.replaceFirst('T', ' ');
  return cleaned.length > 16 ? cleaned.substring(0, 16) : cleaned;
}

String roleLabel(String? r) => switch (r) {
  'admin' => '管理员',
  'dept_admin' => '院系管理员',
  'maintainer' => '维修专员',
  'observer' => '只读观察员',
  'teacher' => '教师',
  'student' => '学生',
  'disabled' => '已停用',
  _ => '访客',
};

/// 校园时间（UTC+8）的墙钟时间，时间服务还没就绪时使用。
DateTime _campusWallClock() {
  final u = DateTime.now().toUtc().add(const Duration(hours: 8));
  return DateTime(u.year, u.month, u.day, u.hour, u.minute);
}

/// 默认预约时段：向上取整到半点；22:30 以后已没有可约时段，改为次日 08:00。
(DateTime, int) defaultBookingSlot(DateTime campusNow) {
  final today = DateTime(campusNow.year, campusNow.month, campusNow.day);
  final m = ((campusNow.hour * 60 + campusNow.minute + 29) ~/ 30) * 30;
  if (m > 1350) return (today.add(const Duration(days: 1)), 480);
  return (today, m < 480 ? 480 : m);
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
      finderBuilding = '',
      lastUserImportSummary = '',
      lastUserImportExportToken = '',
      lastCourseImportSummary = '',
      lastClassRoomImportSummary = '';
  List<RowData> lastUserImportRows = const [];
  List<RowData> lastCourseImportRows = const [];
  List<RowData> lastClassRoomImportRows = const [];
  int page = 0,
      _targetPage = 0,
      start = defaultBookingSlot(_campusWallClock()).$2,
      end = (defaultBookingSlot(_campusWallClock()).$2 + 90).clamp(30, 1440),
      capacity = 0,
      floor = 0,
      focus = 0,
      navFocus = 0,
      viewingWeek = 0,
      finderDurationMin = 90,
      finderMinSeats = 0;
  DateTime date = defaultBookingSlot(_campusWallClock()).$1;
  bool navOpen = false,
      navigating = false,
      profileOpen = false,
      settingsOpen = false,
      searchExpanded = false,
      searchFocused = false,
      onlyFree = false,
      sidebarOpen = true,
      uiHovering = false,
      _searchResultsWasShown = false,
      syncStale = false,
      timetableGridMode = true,
      roomFinderMode = true,
      finderNeedProjector = false,
      finderNeedBoard = false,
      _returnToPortraitSettings = false,
      _wasNarrow = false,
      _promptedForcePassword = false,
      _userPickedSlot = false,
      _userPinnedWeek = false,
      _ntpSlotSynced = false,
      _deepLinkApplied = false,
      evacActive = false;
  String dayPhaseOverride = 'auto',
      weatherOverride = 'auto',
      globalSearchCategory = '全部';
  bool globalSearchShowAll = false;
  bool navAccessibleOnly = false;
  DateTime? _weatherOverrideUntil;
  Timer? _weatherOverrideTimer;
  String _promptedUpdateVersion = '',
      _pendingLatestAppVersion = '',
      evacIncidentId = '',
      evacIncidentType = '火情演练',
      evacAssemblyId = 'track';
  double evacBlockRadius = 60.0;
  int evacFocusCount = 0;
  RowData? _weatherInfo;
  DateTime? _weatherAt;

  /// 超过 2 小时没刷新成功的天气不再采用，昼夜与天气回到按校园时间推算。
  RowData? get weatherInfo {
    final at = _weatherAt;
    if (at == null || DateTime.now().difference(at) > const Duration(hours: 2)) {
      return null;
    }
    return _weatherInfo;
  }
  List<List<List<double>>> evacRoutes = const [];
  String _buildingsSignature = '';
  List<_BookingTemplate> bookingTemplates = const [];
  final ValueNotifier<int> dataRevision = ValueNotifier<int>(0);
  final ValueNotifier<int> clockRevision = ValueNotifier<int>(0);
  final Set<String> _inFlightSubmits = <String>{};
  /// 预约/候补提交前因时段状态变化被拦下时暂存的用途，下次打开表单时带回。
  String _purposeDraft = '';
  Map<String, List<RowData>> _rowsCache = const {};
  Map<String, RowData> _buildingById = const {};
  Map<String, RowData> _roomById = const {};

  /// 教学用房：课表、利用率和考试周规则只看这几类。
  static const teachingRoomKinds = {'教室', '多媒体教室', '研讨室', '自习室'};
  bool isTeachingRoom(RowData r) =>
      teachingRoomKinds.contains(safeStr(r['kind']));

  static const bookableRoomKinds = {'教室', '多媒体教室', '研讨室', '自习室', '图书馆'};

  /// 只有教学楼里的教室、研讨室、自习室和图书馆开放预约，与后端 IsBookableRoom 一致。
  bool isBookableRoom(RowData r) =>
      bookableRoomKinds.contains(safeStr(r['kind'])) &&
      safeStr(_buildingById[safeStr(r['building'])]?['kind']) == '教学';
  Map<String, RowData> _departmentById = const {};
  Map<String, RowData> _classById = const {};
  Map<String, List<RowData>> _coursesByRoom = const {};
  Map<String, List<RowData>> _busyByRoom = const {};
  Map<String, List<RowData>> _maintByBuilding = const {};
  int _lastAcademicWeek = 0;
  DateTime? _lastCampusDay;
  double navButtonY = 230;
  String miniKind = '';
  double miniAnchorY = 230;
  WidgetBuilder? _miniBuilder;
  Completer<void>? _miniDone;
  bool _miniRequested = false;
  Timer? syncTimer;
  Timer? weatherTimer;
  int requestVersion = 0;
  final scaffold = GlobalKey<ScaffoldState>();
  final TextEditingController globalSearchCtrl = TextEditingController();
  final TextEditingController buildingQueryCtrl = TextEditingController();
  final FocusNode globalSearchFocus = FocusNode();
  final TextEditingController roomQueryCtrl = TextEditingController();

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
  late final AnimationController miniCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
    reverseDuration: const Duration(milliseconds: 220),
  );

  Offset revealCenter = Offset.zero;

  /// 建筑坐标/名称变了：清掉通道缓存，并让正在进行的推演按新数据重新算通道，而不是继续画旧线。
  void _refreshEvacRoutesIfBuildingsChanged() {
    final navChanged = CampusNavigator.applyNavigationData(data?['navigation']);
    if (!CampusNavigator.safeAssemblyPoints.any(
      (p) => p['id'] == evacAssemblyId,
    )) {
      evacAssemblyId = '${CampusNavigator.safeAssemblyPoints.first['id']}';
    }
    final sig = jsonEncode(rows('buildings'));
    final buildingsChanged = sig != _buildingsSignature;
    final first = _buildingsSignature.isEmpty;
    _buildingsSignature = sig;
    if (!navChanged && (!buildingsChanged || first)) return;
    CampusNavigator.clearCache();
    if (!evacActive) return;
    final target = _buildingById[evacIncidentId];
    if (target == null) {
      // 事发建筑已被删除：推演无从继续，清掉旧通道
      evacActive = false;
      evacRoutes = const [];
      return;
    }
    final next = CampusNavigator.buildEvacuationRoutes(
      incidentBuilding: target,
      assemblyPointId: evacAssemblyId,
      blockRadius: evacBlockRadius,
      buildings: rows('buildings'),
    );
    // 只有通道真的变了才重新聚焦，改名等无关字段不抢相机
    if (jsonEncode(next) != jsonEncode(evacRoutes)) {
      evacRoutes = next;
      evacFocusCount++;
    }
  }

  void _rebuildDataIndexes(RowData? fresh) {
    if (fresh == null) {
      _rowsCache = const {};
      _buildingById = const {};
      _roomById = const {};
      _departmentById = const {};
      _classById = const {};
      _coursesByRoom = const {};
      _busyByRoom = const {};
      _maintByBuilding = const {};
      dataRevision.value++;
      return;
    }
    final nextCache = <String, List<RowData>>{};
    const uniqueById = {'buildings', 'rooms', 'departments', 'classes'};
    for (final entry in fresh.entries) {
      final raw = entry.value;
      if (raw is List) {
        var list = raw.whereType<Map>().map((m) => Map<String, dynamic>.from(m));
        // 同一 id 出现多次时只保留第一条，列表与按 id 查到的对象保持一致
        if (uniqueById.contains(entry.key)) {
          final seen = <String>{};
          list = list.where((m) => seen.add(safeStr(m['id']).trim()));
        }
        nextCache[entry.key] = List<RowData>.unmodifiable(list);
      }
    }
    _rowsCache = nextCache;
    _buildingById = {
      for (final b in (nextCache['buildings'] ?? const <RowData>[]))
        safeStr(b['id']): b,
    };
    _roomById = {
      for (final r in (nextCache['rooms'] ?? const <RowData>[]))
        safeStr(r['id']): r,
    };
    _departmentById = {
      for (final d in (nextCache['departments'] ?? const <RowData>[]))
        safeStr(d['id']).toLowerCase(): d,
    };
    _classById = {
      for (final c in (nextCache['classes'] ?? const <RowData>[]))
        safeStr(c['id']).toLowerCase(): c,
    };
    final cByRoom = <String, List<RowData>>{};
    for (final c in (nextCache['courses'] ?? const <RowData>[])) {
      cByRoom.putIfAbsent(safeStr(c['room']), () => <RowData>[]).add(c);
    }
    _coursesByRoom = cByRoom;

    final bByRoom = <String, List<RowData>>{};
    for (final b in (nextCache['busy'] ?? const <RowData>[])) {
      bByRoom.putIfAbsent(safeStr(b['room']), () => <RowData>[]).add(b);
    }
    _busyByRoom = bByRoom;

    final mByBld = <String, List<RowData>>{};
    for (final m in (nextCache['maintenance'] ?? const <RowData>[])) {
      mByBld.putIfAbsent(safeStr(m['building']), () => <RowData>[]).add(m);
    }
    _maintByBuilding = mByBld;

    // Keep route endpoints valid against real buildings
    final bList = nextCache['buildings'] ?? const <RowData>[];
    if (bList.isNotEmpty) {
      if (!_buildingById.containsKey(routeA)) {
        routeA = safeStr(bList.first['id']);
      }
      if (!_buildingById.containsKey(routeB) || routeB == routeA) {
        final other = bList.firstWhere(
          (b) => safeStr(b['id']) != routeA,
          orElse: () => bList.first,
        );
        routeB = safeStr(other['id']);
      }
    }
    _revalidateNavigation(quiet: true);
    final owner = safeStr(fresh['user']).toLowerCase();
    if (owner != _templatesOwner) {
      _templatesOwner = owner;
    }
    _syncBookingTemplatesFromServer(fresh);
    dataRevision.value++;
  }

  // A25: 预约模板以服务端 BookingTemplates 表为单一真源，不再生成虚假本地默认模板
  String _templatesOwner = '';

  void _syncBookingTemplatesFromServer(RowData? fresh) {
    final raw = fresh?['bookingTemplates'];
    if (raw is List) {
      final loaded = <_BookingTemplate>[];
      for (final item in raw) {
        if (item is Map) {
          final roomId = safeStr(item['roomId']).trim();
          final title = safeStr(item['title']).trim();
          final purpose = safeStr(item['purpose']).trim();
          final st = safeInt(item['start'], 840).clamp(0, 1410);
          final en = safeInt(item['end'], 960).clamp(st + 30, 1440);
          final att = safeInt(item['attendeeCount'], 1).clamp(1, 2000);
          if (roomId.isNotEmpty && title.isNotEmpty) {
            loaded.add(
              _BookingTemplate(
                id: safeStr(item['id']),
                title: title,
                roomId: roomId,
                start: st,
                end: en,
                purpose: purpose.isNotEmpty ? purpose : title,
                attendeeCount: att,
              ),
            );
          }
        }
      }
      bookingTemplates = loaded;
    } else if (_templatesOwner.isEmpty) {
      bookingTemplates = const [];
    }
  }

  String stripBookingSystemSuffix(String raw) {
    var text = raw.trim();
    final rx = RegExp(
      r'(（(周期第\d+/\d+周|候补自动递补|候补确认递补|已改期|已补充重提)）)\s*$',
    );
    while (text.isNotEmpty) {
      final next = text.replaceFirst(rx, '').trim();
      if (next == text) break;
      text = next;
    }
    return text;
  }

  void resetRoomFilters({
    String building = '',
    String query = '',
    bool finder = false,
    bool resetDate = false,
  }) {
    roomQueryCtrl.text = query;
    updateView(() {
      roomFinderMode = finder;
      roomBuilding = building;
      floor = 0;
      capacity = 0;
      roomDevice = '';
      roomQuery = query;
      onlyFree = false;
      if (resetDate) {
        date = campusToday;
        _applyCurrentSlot();
      }
    });
  }

  /// 把时段回到校园标准时间的下一个半点（并视为用户没有手动选过时段）。
  void _applyCurrentSlot() {
    final now = campusNow;
    final nextStart = (((now.hour * 60 + now.minute + 29) ~/ 30) * 30).clamp(480, 1350);
    start = nextStart;
    end = (nextStart + 90).clamp(30, 1440);
    _userPickedSlot = false;
  }

  List<RowData> rows(String k) => _rowsCache[k] ?? const [];

  bool get signed => data?['user'] != null;
  bool get isPendingAccount => signed && safeStr(data?['accountStatus']) == 'pending';
  bool get admin => data?['admin'] == true;
  bool get teacher => data?['teacher'] == true;
  bool get mustChangePassword => signed && !isPendingAccount && data?['mustChangePassword'] == true;
  String get currentRole => safeStr(data?['role']);
  List<String> get permissions {
    final raw = data?['permissions'];
    return raw is List ? [for (final e in raw) if (e != null) e.toString()] : const [];
  }
  bool hasPermission(String perm) =>
      !isPendingAccount &&
      (admin || permissions.contains('*') || permissions.contains(perm));
  bool get isReadOnlyObserver => signed && currentRole == 'observer';
  bool get canApproveBookings => signed && hasPermission('booking:approve');
  bool get canManageRepairs => signed && hasPermission('repair:manage');
  bool get canWriteAnnouncements =>
      signed &&
      !isReadOnlyObserver &&
      (hasPermission('announce:write') ||
          hasPermission('announce:all') ||
          hasPermission('announce:public'));
  bool get canWriteCourses => signed && hasPermission('course:write');
  // A13: analytics:read 只给聚合统计，不再暴露他人预约与报修明细
  bool get seesAllBookings => canApproveBookings;
  bool get seesAllRepairs => canManageRepairs;
  bool get canOpenWorkbench =>
      signed &&
      !isPendingAccount &&
      (admin ||
          currentRole == 'dept_admin' ||
          hasPermission('analytics:read') ||
          hasPermission('audit:read') ||
          hasPermission('account:manage') ||
          hasPermission('account:review') ||
          hasPermission('class:manage') ||
          hasPermission('course:write') ||
          hasPermission('evac:run'));

  List<RowData> get myPermissionGrants => rows('myPermissionGrants');
  List<RowData> get pendingAdminActions => rows('pendingAdminActions');
  List<RowData> get permissionRegistry => rows('permissionRegistry');
  List<RowData> get registrationReviews => rows('registrationReviews');
  List<RowData> get studentRosters => rows('studentRosters');
  List<RowData> get profileChangeRequests => rows('profileChangeRequests');

  bool hasGlobalGrant(String perm) {
    if (admin) return true;
    final p = perm.trim().toLowerCase();
    return myPermissionGrants.any(
      (g) =>
          g['active'] == true &&
          g['deny'] != true &&
          safeStr(g['permission']).toLowerCase() == p &&
          safeStr(g['scopeType']).toLowerCase() == 'global',
    );
  }

  /// 单一事实来源：从服务端下发的有效授权行派生该权限可操作的院系集合（fail-closed：空集表示无任何院系范围）。
  Set<String> grantedDepartmentIdsFor(String perm) {
    if (hasGlobalGrant(perm)) {
      return {
        for (final d in assignableDepartments) safeStr(d['id']).toLowerCase(),
      };
    }
    final p = perm.trim().toLowerCase();
    return {
      for (final g in myPermissionGrants)
        if (g['active'] == true &&
            g['deny'] != true &&
            safeStr(g['permission']).toLowerCase() == p &&
            safeStr(g['scopeType']).toLowerCase() == 'department')
          safeStr(g['scopeId']).toLowerCase(),
    };
  }

  bool canWriteCourseForClassId(String cid) {
    if (!canWriteCourses) return false;
    if (hasGlobalGrant('course:write')) return true;
    final key = cid.trim().toLowerCase();
    if (key.isEmpty) return false;
    final cl = _classById[key];
    if (cl == null || safeInt(cl['active'], 1) != 1) return false;
    final deptId = safeStr(cl['departmentId']).toLowerCase();
    if (deptId.isNotEmpty &&
        grantedDepartmentIdsFor('course:write').contains(deptId)) {
      return true;
    }
    return myPermissionGrants.any(
      (g) =>
          g['active'] == true &&
          g['deny'] != true &&
          safeStr(g['permission']).toLowerCase() == 'course:write' &&
          safeStr(g['scopeType']).toLowerCase() == 'class' &&
          safeStr(g['scopeId']).toLowerCase() == key,
    );
  }

  bool canWriteCourseRow(RowData c) =>
      canWriteCourseForClassId(safeStr(c['classId']));
  int get unreadNotifications => safeInt(data?['unreadNotifications']);

  DateTime get campusNow => timeSync.campusNow;

  DateTime get campusToday => timeSync.campusToday;

  RowData get _semesterMap {
    final raw = data?['semester'];
    return raw is Map ? Map<String, dynamic>.from(raw) : const {};
  }

  String get semesterName {
    final n = safeStr(_semesterMap['name']).trim();
    return n.isNotEmpty ? n : '当前学期';
  }

  // 学期起点以后端为准；未同步时以本周为第 1 周，避免写死某个年份
  DateTime get semesterStartMonday {
    final raw = safeStr(_semesterMap['startDate']).trim();
    final parsed = DateTime.tryParse(raw);
    return CampusTimeSync.alignMonday(parsed ?? campusToday);
  }

  int get totalSemesterWeeks =>
      safeInt(_semesterMap['totalWeeks'], 20).clamp(4, 30);

  int get examStartWeek =>
      safeInt(_semesterMap['examStartWeek'], 19).clamp(1, totalSemesterWeeks + 1);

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

  /// Same rule as the backend's ExamOn: the semester exam-week range plus any calendar exam event.
  bool isExamWeek(int week) {
    if (week >= examStartWeek && week <= totalSemesterWeeks) return true;
    final monday = semesterStartMonday.add(Duration(days: (week - 1) * 7));
    final from = day(monday);
    final to = day(monday.add(const Duration(days: 6)));
    for (final ev in rows('calendarEvents')) {
      if (safeStr(ev['kind']) != 'exam') continue;
      final s = safeStr(ev['startDate']);
      final e = safeStr(ev['endDate']);
      if (s.isNotEmpty && e.isNotEmpty && s.compareTo(to) <= 0 && e.compareTo(from) >= 0) {
        return true;
      }
    }
    return false;
  }

  /// 按日期判断考试日，与后端 ExamOn 一致：考试事件 ∪ 学期考试周至末周。
  bool examOnDate(DateTime d) {
    final target = day(d);
    for (final ev in rows('calendarEvents')) {
      if (safeStr(ev['kind']) != 'exam') continue;
      final s = safeStr(ev['startDate']);
      final e = safeStr(ev['endDate']);
      if (s.isNotEmpty && e.isNotEmpty && target.compareTo(s) >= 0 && target.compareTo(e) <= 0) {
        return true;
      }
    }
    final w = weekOfDate(d);
    return w >= examStartWeek && w <= totalSemesterWeeks;
  }

  int get bookingAdvanceDays {
    final ops = data?['opsConfig'];
    return safeInt(ops is Map ? ops['bookingAdvanceDays'] : null, 180).clamp(7, 365);
  }

  int get openStartMin {
    final ops = data?['opsConfig'];
    return safeInt(ops is Map ? ops['openStartMin'] : null, 480).clamp(360, 1260);
  }

  int get openEndMin {
    final ops = data?['opsConfig'];
    return safeInt(ops is Map ? ops['openEndMin'] : null, 1350).clamp(540, 1440);
  }

  int get minBookingMinutes {
    final ops = data?['opsConfig'];
    return safeInt(ops is Map ? ops['minBookingMinutes'] : null, 30).clamp(15, 240);
  }

  int get maxBookingMinutes {
    final ops = data?['opsConfig'];
    return safeInt(ops is Map ? ops['maxBookingMinutes'] : null, 240).clamp(30, 720);
  }

  bool get seatAutoApprove {
    final ops = data?['opsConfig'];
    return ops is Map ? ops['seatAutoApprove'] != false : true;
  }

  String roomBookingMode(RowData r) {
    if (!isBookableRoom(r)) return '';
    final m = safeStr(r['bookingMode']).trim().toLowerCase();
    if (m == 'seat' || m == 'exclusive') return m;
    final kind = safeStr(r['kind']);
    return (kind == '图书馆' || kind == '自习室') ? 'seat' : 'exclusive';
  }

  /// A5 + A21 + A8: 与后端 EvaluateRoomAvailability 一致：考试周开放图书馆与全部按座自习室，仅收归独占教学教室；假期仅限按座自习室开放。
  String? bookingRuleBlock(RowData r, DateTime d) {
    final dd = DateTime(d.year, d.month, d.day);
    final mode = roomBookingMode(r);
    if (!admin && mode == 'exclusive' && isTeachingRoom(r) && examOnDate(dd)) {
      return '${day(dd)} 处于考试周，独占教学教室统一用于考场（图书馆与自习室座位照常开放）';
    }
    if (!admin && mode == 'exclusive' && holidayOn(dd) != null) {
      return '${day(dd)} 为法定停课假期，教学教室暂不开放包场预约（图书馆与自习室仍可按座预约）';
    }
    if (dd.isAfter(campusToday.add(Duration(days: bookingAdvanceDays)))) {
      return '仅支持预约未来 $bookingAdvanceDays 天内的时段';
    }
    return null;
  }

  /// A20: 检测所选时段与本人班级/授课课表的重叠提醒（非阻断）。
  List<String> personalScheduleConflicts(DateTime d, int a, int e) {
    if (!signed) return const [];
    final hits = <String>[];
    final me = safeStr(data?['user']).toLowerCase();
    final myCls = safeStr(data?['classId']).toLowerCase();
    for (final c in rows('courses')) {
      if (!isCourseActiveOnDate(c, d)) continue;
      if (safeInt(c['start']) >= e || safeInt(c['end']) <= a) continue;
      final hitStudent = currentRole == 'student' &&
          myCls.isNotEmpty &&
          safeStr(c['classId']).toLowerCase() == myCls;
      final hitTeacher = currentRole == 'teacher' &&
          me.isNotEmpty &&
          safeStr(c['teacherId']).toLowerCase() == me;
      if (hitStudent || hitTeacher) {
        hits.add(
          '与${hitTeacher ? '授课' : '班级'}课程《${safeStr(c['name'])}》（${clock(safeInt(c['start']))}-${clock(safeInt(c['end']))} · ${roomName(safeStr(c['room']))}）时间重叠',
        );
      }
    }
    return hits;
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
    if (canOpenWorkbench) {
      return const [6, 0, 1, 2, 3, 4, 5];
    }
    return const [0, 1, 2, 3, 4, 5];
  }

  String pageTitle(int i) => switch ((currentRole, i)) {
    ('admin', 6) => '管理工作台',
    (_, 6) => '工作台',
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

  List<RowData> get departments => rows('departments');
  List<RowData> get assignableDepartments => departments
      .where((d) => d['active'] == true && d['isSystem'] != true)
      .toList();
  RowData departmentById(String id) =>
      _departmentById[id.trim().toLowerCase()] ?? const {};
  String departmentName(String id) {
    if (id.trim().isEmpty) return '未分配院系';
    final d = departmentById(id);
    final n = safeStr(d['name']);
    return n.isNotEmpty ? n : id;
  }

  /// 单一事实来源：优先从 departments[cl.departmentId] 派生院系名，仅在院系表尚未加载时回退兼容字段。
  String classDepartmentName(RowData cl) {
    final did = safeStr(cl['departmentId']).trim();
    if (did.isNotEmpty) {
      final d = departmentById(did);
      final n = safeStr(d['name']);
      if (n.isNotEmpty) return n;
    }
    return safeStr(cl['department'], '未分配院系');
  }

  bool isClassDepartmentUnassigned(RowData cl) {
    final did = safeStr(cl['departmentId']).trim();
    if (did.isEmpty) return true;
    final d = departmentById(did);
    return d.isEmpty || d['isSystem'] == true;
  }

  List<String> get myDepartmentIds {
    final raw = data?['departmentIds'];
    return raw is List
        ? [for (final e in raw) if (e != null && e.toString().trim().isNotEmpty) e.toString().trim()]
        : const [];
  }

  String departmentListLabel(Iterable<String> ids, {String emptyText = '未分配院系'}) {
    final names = [
      for (final id in ids)
        if (id.trim().isNotEmpty) departmentName(id),
    ];
    return names.isEmpty ? emptyText : names.join('、');
  }

  /// 单一事实来源：班主任所负责班级直接由 classes[*].headTeacherId 派生，不维护平行状态副本。
  List<RowData> get myHeadTeacherClasses {
    if (!signed || currentRole != 'teacher') return const [];
    final me = safeStr(data?['user']).toLowerCase();
    if (me.isEmpty) return const [];
    return classes
        .where(
          (cl) =>
              safeInt(cl['active'], 1) == 1 &&
              safeStr(cl['headTeacherId']).toLowerCase() == me,
        )
        .toList();
  }

  String accountStatusLabel(String? s) => switch (s) {
    'disabled' => '已停用',
    'pending' => '待审核',
    'rejected' => '已拒绝',
    'archived' => '已归档',
    _ => '正常',
  };

  String courseTeacherLabel(RowData c) {
    final base = safeStr(c['teacher']);
    return c['teacherDisabled'] == true ? '$base（授课教师已停用）' : base;
  }

  List<RowData> get classes => rows('classes');
  String className(String id) {
    if (id.isEmpty) return '未分配班级';
    final c = _classById[id.toLowerCase()];
    final n = safeStr(c?['name']);
    return n.isNotEmpty ? n : id;
  }

  String get userRealOrAccount {
    final user = data?['user'] as String?;
    if (user == null) return '访客';
    final real = safeStr(data?['realName']);
    return real.isNotEmpty ? real : user;
  }

  String get displayName {
    if (!signed) return '访客 · 点击登录';
    if (isPendingAccount) return '待核验 · $userRealOrAccount';
    return '${roleLabel(currentRole)} · $userRealOrAccount';
  }

  List<RowData> get buildings => rows('buildings');
  List<RowData> get rooms => rows('rooms');
  RowData building(String id) => _buildingById[id] ?? const {};
  String buildingName(String id) {
    final n = safeStr(_buildingById[id]?['name']);
    return n.isNotEmpty ? n : id;
  }

  String roomName(String id) {
    if (id.trim().isEmpty) return '整栋建筑';
    final r = _roomById[id];
    return r == null
        ? '已删除的教室（$id）'
        : '${buildingName(safeStr(r['building']))} · ${safeStr(r['name'])}';
  }

  bool get isFullPageCoveringScene =>
      page != 0 && reveal.status == AnimationStatus.completed;

  bool get isScenePaused =>
      isFullPageCoveringScene ||
      reveal.isAnimating ||
      navCtrl.isAnimating ||
      miniCtrl.isAnimating ||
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
    if (!mounted) return;
    // Update lightweight clock listeners without rebuilding entire widget tree every tick (F-29)
    clockRevision.value++;

    final today = campusToday;
    final curWeek = currentAcademicWeek;
    bool needRootRebuild = false;

    // On first valid NTP sync, align default slot to NTP campusNow unless user manually picked one (F-27)
    if (!_ntpSlotSynced && !_userPickedSlot && timeSync.lastCalibratedAt != null) {
      _ntpSlotSynced = true;
      final (slotDay, nextStart) = defaultBookingSlot(campusNow);
      if (start != nextStart || !DateTime(date.year, date.month, date.day).isAtSameMomentAs(slotDay)) {
        date = slotDay;
        start = nextStart;
        end = (nextStart + 90).clamp(30, 1440);
        needRootRebuild = true;
      }
    }

    // 没手动选过时段时，默认时段随时间往后滚到下一个半点（保持时长），空闲判断不再停在打开页面那一刻
    if (!_userPickedSlot) {
      final (slotDay, nextStart) = defaultBookingSlot(campusNow);
      final cur = DateTime(date.year, date.month, date.day);
      if (cur.isBefore(slotDay) || (cur.isAtSameMomentAs(slotDay) && start < nextStart)) {
        final duration = (end - start).clamp(30, 900);
        date = slotDay;
        start = nextStart;
        end = (nextStart + duration).clamp(nextStart + 30, 1440);
        needRootRebuild = true;
      }
    }

    // Auto-advance date & academic week across midnight (F-27, F-34)
    if (_lastCampusDay == null || !_lastCampusDay!.isAtSameMomentAs(today)) {
      _lastCampusDay = today;
      if (DateTime(date.year, date.month, date.day).isBefore(today)) {
        date = today;
        needRootRebuild = true;
      }
      if (!_userPinnedWeek && viewingWeek != curWeek) {
        viewingWeek = curWeek;
        needRootRebuild = true;
      }
      _lastAcademicWeek = curWeek;
    } else if (_lastAcademicWeek != curWeek) {
      _lastAcademicWeek = curWeek;
      if (!_userPinnedWeek) {
        viewingWeek = curWeek;
        needRootRebuild = true;
      }
    }

    if (needRootRebuild) {
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    for (final ctrl in [reveal, navCtrl, settingsCtrl, profileCtrl, miniCtrl]) {
      ctrl.addStatusListener((status) {
        if (!mounted) return;
        setState(() {
          // 面板收起时它的 MouseRegion 随之移除，不会再收到 onExit，悬停暂停要在这里复位
          if (status == AnimationStatus.dismissed) uiHovering = false;
        });
      });
    }
    globalSearchFocus.addListener(() {
      if (mounted) {
        setState(() => searchFocused = globalSearchFocus.hasFocus);
      }
    });
    timeSync.addListener(_onTimeTick);
    timeSync.start(
      timeEndpointBuilder: () => api.endpoint(ApiPaths.time),
      client: api.client,
    );
    date = timeSync.campusToday;
    _lastCampusDay = date;
    _bootstrapSessionAndLoad();
    syncTimer = Timer.periodic(const Duration(seconds: 30), (_) => refresh());
    weatherTimer = Timer.periodic(
      const Duration(minutes: 15),
      (_) => _loadWeather(),
    );
  }

  /// Cold-start persistent session verification (F-41) + account status landing & version check (§1).
  Future<void> _bootstrapSessionAndLoad() async {
    bool expiredDetected = false;
    String accountStatus = '';
    String disableReason = '';
    String latestAppVersion = '';
    try {
      final hadLocal = await api.hasLocalSessionCookie();
      final res = await api.session();
      final isAuth = res['authenticated'] == true;
      final isExpired = res['expired'] == true;
      accountStatus = safeStr(res['accountStatus']);
      disableReason = safeStr(res['disableReasonCategory']);
      latestAppVersion = safeStr(res['latestAppVersion']);
      if (accountStatus == 'disabled') {
        await api.clearLocalSession();
      } else if (isExpired || (hadLocal && !isAuth)) {
        await api.clearLocalSession();
        expiredDetected = true;
      }
    } catch (_) {
      // Offline or unreachable at startup: fall through to refresh() error handling
    }
    await refresh();
    unawaited(_loadWeather());
    if (!mounted) return;
    if (accountStatus == 'disabled') {
      await _showAccountStatusGateDialog(
        title: '账号已停用',
        body: disableReason.isNotEmpty
            ? disableReason
            : '当前账号已被停用，如有疑问请联系管理员。',
      );
      if (!mounted) return;
    } else if (accountStatus == 'pending') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && isPendingAccount) {
          unawaited(openPendingRegistrationStatusModal());
        }
      });
    } else if (expiredDetected) {
      message('登录状态已过期或已在其他设备失效，请重新登录');
    }
    if (latestAppVersion.isNotEmpty) {
      _pendingLatestAppVersion = latestAppVersion;
      if (!mustChangePassword) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !mustChangePassword) {
            unawaited(_maybePromptAppUpdate(_pendingLatestAppVersion));
          }
        });
      }
    }
  }

  Future<void> _showAccountStatusGateDialog({
    required String title,
    required String body,
  }) => showGlassModal<void>(
    builder: (c) => GlassDialog(
      maxWidth: 420,
      title: title,
      content: label(body, size: HigTokens.body, color: pal.ink),
      actions: [
        GlassButton(
          primary: true,
          text: '知道了',
          onPressed: () => Navigator.of(c).pop(),
        ),
      ],
    ),
  );

  Future<void> _maybePromptAppUpdate(String latestRaw) async {
    if (!mounted) return;
    final isAndroid = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final isIOS = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
    if (!isAndroid && !isIOS) return;

    final cleanLatest = normalizeFormalReleaseVersion(latestRaw);
    if (cleanLatest == null || _promptedUpdateVersion == cleanLatest) return;
    if (!shouldPromptAppUpdate(
      currentVersion: BuildConfig.appVersion,
      latestVersion: cleanLatest,
      ignoredVersion: loadSavedIgnoredUpdateVersion(),
      isWeb: kIsWeb,
    )) {
      return;
    }
    _promptedUpdateVersion = cleanLatest;
    final apkUri = isAndroid ? buildAndroidReleaseApkUri(cleanLatest) : null;
    if (isAndroid && apkUri == null) return;

    bool launching = false;
    String launchError = '';
    await showGlassModal<void>(
      builder: (ctx) => StatefulBuilder(
        builder: (c, setModalState) => GlassDialog(
          maxWidth: 440,
          title: '发现新版本 v$cleanLatest',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              label(
                '当前版本：v${BuildConfig.appVersion}  →  最新版本：v$cleanLatest',
                size: HigTokens.subhead,
                weight: FontWeight.w600,
                color: pal.ink,
              ),
              const SizedBox(height: 8),
              label(
                isAndroid
                    ? '是否立即下载最新正式版安装包（campus-android-$cleanLatest-prod-release.apk）进行更新？'
                    : '新版本 v$cleanLatest 已发布，建议前往更新渠道获取最新版本以获得完整体验。',
                size: HigTokens.subhead,
                color: pal.muted,
              ),
              if (launchError.isNotEmpty) ...[
                const SizedBox(height: 10),
                label(launchError, size: HigTokens.footnote, color: pal.busyColor),
                if (apkUri != null) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: GlassButton(
                      text: '复制下载链接',
                      icon: Icons.copy_rounded,
                      onPressed: () => copyText(
                        apkUri.toString(),
                        '已复制安装包下载链接，可在系统浏览器中粘贴打开',
                      ),
                    ),
                  ),
                ],
              ],
            ],
          ),
          actions: [
            GlassButton(
              text: '直到下一个版本前永远不提示',
              onPressed: launching
                  ? null
                  : () {
                      saveIgnoredUpdateVersion(cleanLatest);
                      Navigator.of(c).pop();
                      message('在 v$cleanLatest 之后的新版本发布前将不再提示');
                    },
            ),
            if (isAndroid) ...[
              GlassButton(
                text: '暂不更新',
                onPressed: launching ? null : () => Navigator.of(c).pop(),
              ),
              GlassButton(
                primary: true,
                text: launching
                    ? '正在拉起下载…'
                    : (launchError.isEmpty ? '立即更新' : '重试下载'),
                onPressed: launching || apkUri == null
                    ? null
                    : () async {
                        setModalState(() {
                          launching = true;
                          launchError = '';
                        });
                        var launched = false;
                        try {
                          launched = await launchUrl(
                            apkUri,
                            mode: LaunchMode.externalApplication,
                          );
                        } catch (_) {
                          launched = false;
                        }
                        if (!c.mounted) return;
                        if (launched) {
                          Navigator.of(c).pop();
                          message('已开始下载新版本安装包，下载完成后请按系统提示安装');
                        } else {
                          setModalState(() {
                            launching = false;
                            launchError = '无法拉起系统下载器，请检查网络后重试，或复制下载链接到浏览器打开。';
                          });
                        }
                      },
              ),
            ] else
              GlassButton(
                primary: true,
                text: '知道了',
                onPressed: () => Navigator.of(c).pop(),
              ),
          ],
        ),
      ),
    );
  }

  int _weatherSeq = 0;

  Future<void> _loadWeather({bool showNotice = false}) async {
    final seq = ++_weatherSeq;
    try {
      final w = await api.weather();
      // 定时刷新的慢响应不能盖掉之后手动「立即同步」拿到的新数据
      if (mounted && seq == _weatherSeq) {
        setState(() {
          _weatherInfo = w;
          _weatherAt = DateTime.now();
        });
        if (showNotice) {
          final isOffline = w['isOffline'] == true || w['tempC'] == null;
          message(
            isOffline
                ? '气象服务离线（暂无法获取实时温度）'
                : '已同步气象：${safeStr(w['label'], '晴朗')} ${w['tempC']}°C',
          );
        }
      }
    } catch (_) {
      if (showNotice && mounted && seq == _weatherSeq) {
        message('天气服务暂不可用');
      }
    }
  }

  void _scheduleWeatherOverrideExpiry() {
    _weatherOverrideTimer?.cancel();
    if (dayPhaseOverride == 'auto' && weatherOverride == 'auto') {
      _weatherOverrideUntil = null;
      return;
    }
    _weatherOverrideUntil = DateTime.now().add(const Duration(minutes: 30));
    _weatherOverrideTimer = Timer(const Duration(minutes: 30), () {
      if (!mounted) return;
      setState(() {
        dayPhaseOverride = 'auto';
        weatherOverride = 'auto';
        _weatherOverrideUntil = null;
      });
    });
  }

  String get effectiveDayPhase {
    if (dayPhaseOverride != 'auto') return dayPhaseOverride;
    final fromApi = safeStr(weatherInfo?['dayPhase']);
    if (fromApi.isNotEmpty) return fromApi;
    final h = campusNow.hour;
    if (h >= 6 && h < 9) return 'dawn';
    if (h >= 9 && h < 17) return 'noon';
    if (h >= 17 && h < 19) return 'dusk';
    return 'night';
  }

  String get effectiveWeather {
    if (weatherOverride != 'auto') return weatherOverride;
    final fromApi = safeStr(weatherInfo?['condition']);
    if (fromApi.isEmpty || fromApi == 'unknown') return 'clear';
    return fromApi;
  }

  Map<String, dynamic>? _buildEvacScenePayload() {
    if (!evacActive || evacIncidentId.isEmpty) return null;
    final b = _buildingById[evacIncidentId];
    if (b == null) return null;
    final assembly = CampusNavigator.safeAssemblyPoints.firstWhere(
      (p) => p['id'] == evacAssemblyId,
      orElse: () => CampusNavigator.safeAssemblyPoints.first,
    );
    return {
      'active': true,
      'incident': [
        ((b['x'] as num?) ?? 0).toDouble(),
        ((b['z'] as num?) ?? 0).toDouble(),
      ],
      'radius': evacBlockRadius,
      'assembly': [
        (assembly['x'] as double),
        (assembly['z'] as double),
      ],
      'routes': evacRoutes,
    };
  }

  void _applyInitialDeepLinkIfNeeded() {
    if (_deepLinkApplied || buildings.isEmpty) return;
    _deepLinkApplied = true;
    final params = readInitialShareParams();
    if ((params['share'] ?? '').isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) openSharedTarget(params);
    });
  }

  /// 手机竖屏可拍照扫描；电脑只上传图片识别。
  void openQrScanner({required bool allowCamera}) {
    closeSettingsPopover();
    showQrScanner(
      context: context,
      darkMode: widget.darkMode,
      allowCamera: allowCamera,
      trustedOrigins: [api.resolvedOrigin, if (kIsWeb) Uri.base.origin],
      onShare: (params) {
        if (mounted) openSharedTarget(params);
      },
    );
  }

  /// 打开分享链接指向的建筑、教室或路线；网页打开链接与扫码共用。执行时按 id 取最新数据。
  void openSharedTarget(Map<String, String> params) {
    final kind = params['share'] ?? '';
    if (kind == 'building') {
      final bid = params['id'] ?? '';
      final b = _buildingById[bid];
      if (b == null) {
        message('该建筑已不存在');
        return;
      }
      if (page != 0) go(0);
      choose(bid, locate: true);
      buildingDetails(b);
    } else if (kind == 'room') {
      final r = _roomById[params['id'] ?? ''];
      if (r == null) {
        message('该教室已不存在');
        return;
      }
      if (page != 0) go(0);
      choose(safeStr(r['building']), locate: true);
      schedule(r);
    } else if (kind == 'route') {
      final from = params['from'] ?? '';
      final to = params['to'] ?? '';
      if (!_buildingById.containsKey(from) ||
          !_buildingById.containsKey(to) ||
          from == to) {
        message('分享的路线已失效');
        return;
      }
      if (CampusNavigator.findRoute(from, to, building(from), building(to)).isEmpty) {
        message('分享的路线已失效：未找到可行校内步行路线');
        return;
      }
      if (page != 0) go(0);
      setState(() {
        routeA = from;
        routeB = to;
        navigating = true;
        navFocus++;
      });
      message('已加载导航：${buildingName(from)} → ${buildingName(to)}');
    }
  }

  @override
  void dispose() {
    syncTimer?.cancel();
    weatherTimer?.cancel();
    _weatherOverrideTimer?.cancel();
    timeSync.removeListener(_onTimeTick);
    timeSync.dispose();
    globalSearchCtrl.dispose();
    buildingQueryCtrl.dispose();
    globalSearchFocus.dispose();
    roomQueryCtrl.dispose();
    dataRevision.dispose();
    clockRevision.dispose();
    reveal.dispose();
    navCtrl.dispose();
    profileCtrl.dispose();
    settingsCtrl.dispose();
    miniCtrl.dispose();
    api.client.close();
    super.dispose();
  }

  Future<bool>? _latestRefresh;

  /// A superseded call resolves with the outcome of the newest refresh, never a bare `true`.
  Future<bool> refresh() {
    final run = _refreshOnce(++requestVersion);
    _latestRefresh = run;
    return run.then((ok) {
      final latest = _latestRefresh;
      if (latest == null || identical(latest, run)) return ok;
      return latest;
    });
  }

  Future<bool> _refreshOnce(int version) async {
    try {
      // 待吊销的登出请求失败（5xx/限流）不能挡住数据刷新
      try {
        await api.flushPendingLogout();
      } catch (_) {}
      final fresh = await api.state();
      if (mounted && version == requestVersion) {
        final prevUser = safeStr(data?['user']);
        final nextUser = safeStr(fresh['user']);
        if (prevUser.isNotEmpty && prevUser != nextUser) _clearPrivateCaches();
        final cal = fresh['timeCalibration'];
        if (cal is Map) {
          timeSync.absorbBackendFallback(
            cal['epochMs'],
            cal['source']?.toString(),
            cal['warning']?.toString(),
            cal['calibrated'] is bool ? cal['calibrated'] as bool : null,
          );
        }
        final needsForcedPwd =
            fresh['user'] != null && fresh['mustChangePassword'] == true;
        final prevData = data;
        try {
          setState(() {
            data = fresh;
            _rebuildDataIndexes(fresh);
            // 同一账号被收回疏散权限时清除入口随之消失，覆盖层要一并撤下
            if (evacActive && !hasPermission('evac:run')) {
              evacActive = false;
              evacRoutes = const [];
            }
            _refreshEvacRoutesIfBuildingsChanged();
            error = '';
            syncStale = false;
            if (!needsForcedPwd) _promptedForcePassword = false;
            final curW = currentAcademicWeek;
            if (viewingWeek <= 0 || (!_userPinnedWeek && _lastAcademicWeek != curW)) {
              viewingWeek = curW;
            }
            _lastAcademicWeek = curW;
            if (DateTime(date.year, date.month, date.day).isBefore(campusToday)) {
              date = campusToday;
            }
            // Allow visitors to view guided sign-in pages for Timetable (2) & Bookings (4); reset Repair (5) or Admin Workbench (7) when unauthorized
            if ((page == 5 && (fresh['user'] == null || safeStr(fresh['accountStatus']) == 'pending')) ||
                (page == 7 && !canOpenWorkbench)) {
              page = 0;
              _targetPage = 0;
              reveal.value = 0;
            }
          });
        } catch (_) {
          // 新数据格式异常导致索引重建中途失败：退回上一份完整数据，不留半更新状态
          data = prevData;
          _rebuildDataIndexes(prevData);
          rethrow;
        }
        _applyInitialDeepLinkIfNeeded();
        if (needsForcedPwd && !_promptedForcePassword) {
          _promptedForcePassword = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && mustChangePassword) {
              changePassword(forced: true);
            }
          });
        }
        return true;
      }
      return version != requestVersion;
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
      return false;
    }
  }

  /// Drops everything that belongs to the previous account, including the one-time initial
  /// password CSV and import reports, so a different user on this device can never see them.
  /// 每次清理账号私有缓存（切换/登出）加一；跨 await 的一次性流程用它判断「结果是否还属于当前使用者」。
  int _authEpoch = 0;

  void _clearPrivateCaches() {
    _authEpoch++;
    _bookingSelection.clear();
    _purposeDraft = '';
    lastUserImportSummary = '';
    lastUserImportExportToken = '';
    lastCourseImportSummary = '';
    lastClassRoomImportSummary = '';
    lastUserImportRows = const [];
    lastCourseImportRows = const [];
    lastClassRoomImportRows = const [];
    adminSelectedClassId = '';
    adminSelectedTeacherId = '';
    adminSelectedRoomId = '';
    // 疏散推演的清除入口需要权限，换账号（主动登出、会话失效或另一窗口换号）后下一位使用者清不掉，一并撤下
    evacActive = false;
    evacRoutes = const [];
  }

  static const _guestStateKeys = {
    'version', 'updatedAt', 'serverTime', 'timeCalibration', 'semester',
    'navigation', 'calendarEvents', 'todayEvents', 'departments', 'buildings',
    'rooms', 'classes', 'maintenance',
  };
  static const _guestOpsKeys = {
    'bookingAdvanceDays', 'maxPendingBookings', 'pendingExpireHours',
    'openStartMin', 'openEndMin', 'minBookingMinutes', 'maxBookingMinutes',
    'maxFutureBookings', 'maxWeeklyBookingMinutes', 'maxDailyBookingRooms',
    'waitlistConfirmMinutes', 'noShowThreshold', 'noShowCooldownDays',
    'checkinGraceMinutes', 'seatAutoApprove', 'announcementMaxChars',
  };

  void _clearLocalAuthView() {
    _clearPrivateCaches();
    _bookingSelection.clear();
    closeMiniWindow();
    closeNavPopover();
    closeSettingsPopover();
    closeProfilePopover();
    if (data == null) return;
    final old = data!;
    final cleared = <String, dynamic>{
      for (final k in _guestStateKeys)
        if (old.containsKey(k)) k: old[k],
    };
    cleared['classes'] = [
      for (final cl in (old['classes'] is List ? old['classes'] as List : const []))
        if (cl is Map)
          {
            ...cl,
            'headTeacherId': '',
            'headTeacherName': '',
            'headTeacherPhone': '',
            'headTeacherDisabled': false,
          },
    ];
    cleared['courses'] = [
      for (final c in (old['courses'] is List ? old['courses'] as List : const []))
        if (c is Map) {...c, 'teacherId': ''},
    ];
    cleared['announcements'] = [
      for (final a in (old['announcements'] is List
          ? old['announcements'] as List
          : const []))
        if (a is Map &&
            safeStr(a['scheduleStatus']) == '已发布' &&
            const {'', 'all'}.contains(safeStr(a['targetScope']).toLowerCase()))
          {...a, 'authorId': '', 'mine': false},
    ];
    final ops = old['opsConfig'];
    cleared['opsConfig'] = ops is Map
        ? {for (final k in _guestOpsKeys) if (ops.containsKey(k)) k: ops[k]}
        : <String, dynamic>{};
    cleared.addAll({
      'user': null,
      'role': '',
      'accountStatus': 'guest',
      'departmentIds': const [],
      'unassignedDeptAdmin': false,
      'stage1MigrationReport': null,
      'stage2MigrationReport': null,
      'stage3MigrationSummary': null,
      'stage4MigrationSummary': null,
      'bookingEvents': const [],
      'bookingTemplates': const [],
      'myBookingStats': null,
      'repairEvents': const [],
      'repairMessages': const [],
      'repairMaintainers': const [],
      'maintainerStats': const [],
      'pendingAdminActions': const [],
      'permissionRegistry': const [],
      'myPermissionGrants': const [],
      'registrationReviews': const [],
      'studentRosters': const [],
      'profileChangeRequests': const [],
      'pendingRegistration': null,
      'myPendingNameChange': null,
      'realName': '',
      'classId': '',
      'code': '',
      'phone': '',
      'admin': false,
      'teacher': false,
      'mustChangePassword': false,
      'permissions': const [],
      'unreadNotifications': 0,
      'notifications': const [],
      'bookings': const [],
      'busy': const [],
      'waitlists': const [],
      'repairs': const [],
      'accounts': const [],
      'teachers': const [],
      'classSizes': const <String, dynamic>{},
      'evacuationPlans': const [],
    });
    setState(() {
      data = cleared;
      _rebuildDataIndexes(cleared);
      _promptedForcePassword = false;
      if (page == 5 || page == 7) {
        page = 0;
        _targetPage = 0;
        reveal.value = 0;
      }
    });
  }

  Future<void> logout() async {
    const lockKey = 'logout';
    if (_inFlightSubmits.contains(lockKey)) return;
    _inFlightSubmits.add(lockKey);
    try {
      // 本地会话与待吊销标记由 api.send 按应答情况处理，这里不再整体走离线登出，以免清掉期间新登录的会话
      await api.send(ApiPaths.logout, {});
    } catch (_) {
    } finally {
      _inFlightSubmits.remove(lockKey);
    }
    _clearLocalAuthView();
    final synced = await refresh();
    message(synced ? '已退出登录' : '已退出登录，公开数据刷新失败');
  }

  /// 复制到剪贴板并提示；部分浏览器或系统拒绝写剪贴板时给出失败提示而不是抛错。
  Future<bool> copyText(String text, String okMessage) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      message(okMessage);
      return true;
    } catch (_) {
      message('复制失败，请手动选中内容复制');
      return false;
    }
  }

  void message(String s) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s), behavior: SnackBarBehavior.floating),
      );
    }
  }

  /// 最近一次 submit 失败的原因与成功响应，供双人确认待办与表单提示共用。
  String lastSubmitError = '';
  RowData? lastSubmitResponse;
  bool get lastSubmitPendingConfirmation =>
      lastSubmitResponse?['pendingConfirmation'] == true;

  void messageAfterSubmit(String immediateOkText) {
    final pendingMsg = safeStr(lastSubmitResponse?['message']);
    if (lastSubmitPendingConfirmation) {
      message(pendingMsg.isNotEmpty ? pendingMsg : '已提交双管理员复核申请，待第二名管理员确认后生效');
      return;
    }
    final singleWarn = safeStr(lastSubmitResponse?['warning']);
    if (lastSubmitResponse?['singleAdminSelfConfirmed'] == true &&
        singleWarn.isNotEmpty) {
      message('$immediateOkText（$singleWarn）');
      return;
    }
    message(immediateOkText);
  }

  Future<bool> submit(String path, RowData body) async =>
      await submitForResult(path, body) != null;

  /// 与 submit 同样走强制改密门和防重复锁，成功时返回服务端应答，失败返回 null。
  Future<RowData?> submitForResult(String path, RowData body) async {
    lastSubmitError = '';
    lastSubmitResponse = null;
    final normalizedPath = path.trim().replaceFirst(RegExp(r'^/+'), '');
    if (isPendingAccount &&
        !ApiPaths.pendingAccountExempt.contains(normalizedPath)) {
      lastSubmitError = '当前账号注册申请正在等待身份核验审核，审核通过前仅可查看审核状态';
      message(lastSubmitError);
      unawaited(openPendingRegistrationStatusModal());
      return null;
    }
    if (mustChangePassword &&
        !ApiPaths.passwordGateExempt.contains(normalizedPath)) {
      lastSubmitError = '请先修改初始密码';
      message('请先修改初始密码');
      changePassword(forced: true);
      return null;
    }
    // Lock per identical request so a double tap is ignored, while approving a second
    // item on the same endpoint is still sent.
    final String lockKey;
    try {
      lockKey = '$normalizedPath ${jsonEncode(body)}';
    } catch (_) {
      lastSubmitError = '提交内容格式有误';
      message(lastSubmitError);
      return null;
    }
    if (_inFlightSubmits.contains(lockKey)) {
      lastSubmitError = '该操作正在提交中，请稍候';
      message(lastSubmitError);
      return null;
    }
    _inFlightSubmits.add(lockKey);
    final RowData res;
    try {
      res = await api.send(path, body);
    } catch (e) {
      lastSubmitError = e.toString().replaceFirst('Exception: ', '');
      message(lastSubmitError);
      return null;
    } finally {
      _inFlightSubmits.remove(lockKey);
    }
    lastSubmitResponse = res;
    final synced = await refresh();
    if (!synced) message('操作已写入服务器，但同步最新数据失败，请稍后手动刷新');
    return res;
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
      // 结果层直接移除时收不到 onExit，悬停暂停要在这里复位
      uiHovering = false;
      if (clearText) {
        globalSearchQuery = '';
        globalSearchCtrl.clear();
      }
    });
  }

  /// Computes the nearest active class date for course [c] (respecting startWeek/endWeek,
  /// odd/even week parity, and holiday suspensions) for accurate search navigation (F-25).
  DateTime _nearestCourseDate(RowData c) {
    final upcoming = _upcomingCourseDate(c);
    if (upcoming != null) return upcoming;
    // 本学期已上完：落到最近一次上过的那天，而不是学期第一次
    final targetWeekday = safeInt(c['day'], 1).clamp(1, 7);
    final sw = safeInt(c['startWeek'], 1).clamp(1, totalSemesterWeeks);
    final ew = safeInt(c['endWeek'], totalSemesterWeeks).clamp(sw, totalSemesterWeeks);
    for (int w = ew; w >= sw; w--) {
      if (!courseMatchesWeek(c, w)) continue;
      final candidate = semesterStartMonday.add(
        Duration(days: (w - 1) * 7 + (targetWeekday - 1)),
      );
      if (holidayOn(candidate) == null) return candidate;
    }
    final today = campusToday;
    final diff = (targetWeekday - today.weekday + 7) % 7;
    return today.add(Duration(days: diff));
  }

  /// 课程之后最近一次真正上课的日期；今天的已经下课就不算，本学期没有了返回 null。
  DateTime? _upcomingCourseDate(RowData c) {
    final targetWeekday = safeInt(c['day'], 1).clamp(1, 7);
    final today = campusToday;
    final now = campusNow;
    final nowMin = now.hour * 60 + now.minute;
    final sw = safeInt(c['startWeek'], 1).clamp(1, totalSemesterWeeks);
    final ew = safeInt(c['endWeek'], totalSemesterWeeks).clamp(sw, totalSemesterWeeks);
    for (int w = math.max(sw, currentAcademicWeek); w <= ew; w++) {
      if (!courseMatchesWeek(c, w)) continue;
      final candidate = semesterStartMonday.add(
        Duration(days: (w - 1) * 7 + (targetWeekday - 1)),
      );
      if (candidate.isBefore(today) || holidayOn(candidate) != null) continue;
      if (candidate == today && safeInt(c['end']) <= nowMin) continue;
      return candidate;
    }
    return null;
  }

  /// 搜索命中排序：名称完全一致、名称开头、名称包含、其他字段包含依次靠后；不命中返回 -1。
  static int _searchRank(String q, String primary, Iterable<String> others) {
    final p = primary.toLowerCase();
    if (p == q) return 0;
    if (p.startsWith(q)) return 1;
    if (p.contains(q)) return 2;
    for (final o in others) {
      if (o.toLowerCase().contains(q)) return 3;
    }
    return -1;
  }

  static List<_GlobalSearchHit> _topHits(
    List<(int, _GlobalSearchHit)> bucket,
    int quota,
  ) {
    final indexed = [
      for (var i = 0; i < bucket.length; i++) (bucket[i].$1, i, bucket[i].$2),
    ]..sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
    return [for (final e in indexed.take(quota)) e.$3];
  }

  String? _focusAnnouncementId;
  final GlobalKey _focusAnnouncementKey = GlobalKey();

  void _openAnnouncement(String id) {
    setState(() => _focusAnnouncementId = id);
    go(6);
    Future.delayed(const Duration(milliseconds: 450), () {
      final ctx = _focusAnnouncementKey.currentContext;
      if (!mounted || ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 300),
        alignment: 0.1,
      );
    });
    Future.delayed(const Duration(seconds: 4), () {
      if (mounted && _focusAnnouncementId == id) {
        setState(() => _focusAnnouncementId = null);
      }
    });
  }

  void _focusCourseSlotAndOpenRoom(RowData c, RowData rm) {
    final targetDate = _nearestCourseDate(c);
    final cStart = safeInt(c['start'], start).clamp(0, 1410);
    final cEnd = safeInt(c['end'], end).clamp(cStart + 30, 1440);
    final targetWeek = weekOfDate(targetDate).clamp(1, totalSemesterWeeks);
    setState(() {
      date = targetDate;
      start = cStart;
      end = cEnd;
      viewingWeek = targetWeek;
      _userPickedSlot = true;
      _userPinnedWeek = true;
    });
    choose(safeStr(rm['building']), locate: true);
    schedule(rm);
  }

  List<_GlobalSearchHit> buildGlobalSearchHits(String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty || data == null) return const [];
    final hits = <_GlobalSearchHit>[];
    final today = campusToday;
    final now = campusNow;
    final nowMin = (now.hour * 60 + now.minute).clamp(0, 1439);
    final curW = currentAcademicWeek;

    // 每类先按匹配程度排序，再取配额
    final bucket = <(int, _GlobalSearchHit)>[];
    for (final b in buildings) {
      final bid = safeStr(b['id']);
      final name = safeStr(b['name']);
      final kind = safeStr(b['kind']);
      final rank = _searchRank(q, name, [kind, bid]);
      if (rank >= 0) {
        final occ = buildingSceneData(b);
        final st = safeStr(occ['occState']);
        bucket.add((
          rank,
          _GlobalSearchHit(
            category: '建筑',
            icon: Icons.apartment_rounded,
            title: name,
            subtitle: '$kind · ${safeInt(b['floors'])} 层',
            badge: st.isNotEmpty ? st : null,
            badgeColor: st.isNotEmpty ? statusColor(st) : null,
            onSelect: () {
              collapseGlobalSearch();
              if (page != 0) go(0);
              choose(bid, locate: true);
              buildingDetails(b);
            },
          ),
        ));
      }
    }
    hits.addAll(_topHits(bucket, 20));
    bucket.clear();

    for (final r in rooms) {
      final rid = safeStr(r['id']);
      final rName = safeStr(r['name']);
      final bId = safeStr(r['building']);
      final bName = buildingName(bId);
      final equip = safeStr(r['equipment']);
      final kind = safeStr(r['kind']);
      final fullLabel = '$bName $rName';
      final rank = _searchRank(q, rName, [rid, fullLabel, equip, kind]);
      if (rank >= 0) {
        final rawSt = status(r, today, nowMin, nowMin + 1);
        final st = rawSt == '空闲' && bookingRuleBlock(r, today) != null ? '不开放预约' : rawSt;
        bucket.add((
          rank,
          _GlobalSearchHit(
            category: '教室',
            icon: Icons.meeting_room_rounded,
            title: '$bName · $rName',
            subtitle:
                '${safeInt(r['floor'])} 层 · ${safeInt(r['capacity'])} 座 · $kind · $equip',
            badge: st,
            badgeColor: statusColor(st),
            onSelect: () {
              collapseGlobalSearch();
              choose(bId, locate: true);
              // 徽标按「现在」判定，弹窗也要落在现在的时段，两者才一致
              resetRoomFilters(building: bId, query: rName, finder: false, resetDate: true);
              go(3);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) schedule(r);
              });
            },
          ),
        ));
      }
    }
    hits.addAll(_topHits(bucket, 30));
    bucket.clear();

    // 班级入口（C23）
    for (final cl in classes) {
      if (safeInt(cl['active'], 1) == 0) continue;
      final cid = safeStr(cl['id']);
      final cName = safeStr(cl['name']);
      final grade = safeStr(cl['grade']);
      final deptName = departmentName(safeStr(cl['departmentId']));
      final rank = _searchRank(q, cName, [cid, grade, deptName]);
      if (rank >= 0) {
        final clsCourses = rows('courses')
            .where((c) => safeStr(c['classId']).toLowerCase() == cid.toLowerCase())
            .length;
        bucket.add((
          rank,
          _GlobalSearchHit(
            category: '班级',
            icon: Icons.groups_rounded,
            title: '$cName（${gradeText(grade)}）',
            subtitle: '$deptName · 本学期共 $clsCourses 门课程',
            onSelect: () {
              collapseGlobalSearch();
              setState(() {
                adminTimetableMode = 'class';
                adminSelectedClassId = cid;
                viewingWeek = curW;
              });
              go(2);
            },
          ),
        ));
      }
    }
    hits.addAll(_topHits(bucket, 20));
    bucket.clear();

    // 教师：本周节数只算本周真正上课的（F-37）
    for (final t in rows('teachers')) {
      final tid = safeStr(t['id']);
      final tName = safeStr(t['name']);
      final tCode = safeStr(t['code']);
      final rank = _searchRank(q, tName, [tid, tCode]);
      if (rank >= 0) {
        final teacherCourses = rows('courses')
            .where((c) => safeStr(c['teacherId']).toLowerCase() == tid.toLowerCase())
            .toList();
        final weekActiveCnt = teacherCourses.where((c) {
          if (!courseMatchesWeek(c, curW)) return false;
          final d = semesterStartMonday.add(
            Duration(days: (curW - 1) * 7 + (safeInt(c['day'], 1) - 1)),
          );
          return holidayOn(d) == null;
        }).length;
        bucket.add((
          rank,
          _GlobalSearchHit(
            category: '教师',
            icon: Icons.person_rounded,
            title: '$tName · $tCode',
            subtitle: '账号 $tid · 第$curW周 $weekActiveCnt 节 · 本学期共 ${teacherCourses.length} 门',
            onSelect: () {
              collapseGlobalSearch();
              if (admin) {
                setState(() {
                  adminTimetableMode = 'teacher';
                  adminSelectedTeacherId = tid;
                  viewingWeek = curW;
                });
                go(2);
              } else {
                // 跳到该教师最近要上的一节课
                RowData activeFirst = const {};
                DateTime? soonest;
                for (final c in teacherCourses) {
                  final d = _upcomingCourseDate(c);
                  if (d == null) continue;
                  if (soonest == null ||
                      d.isBefore(soonest) ||
                      (d == soonest &&
                          safeInt(c['start']) < safeInt(activeFirst['start']))) {
                    soonest = d;
                    activeFirst = c;
                  }
                }
                if (activeFirst.isEmpty && teacherCourses.isNotEmpty) {
                  activeFirst = teacherCourses.first;
                }
                if (activeFirst.isNotEmpty) {
                  final rm = _roomById[safeStr(activeFirst['room'])];
                  if (rm != null) {
                    _focusCourseSlotAndOpenRoom(activeFirst, rm);
                    return;
                  }
                }
                go(2);
              }
            },
          ),
        ));
      }
    }
    hits.addAll(_topHits(bucket, 20));
    bucket.clear();

    // 课程：跳到最近一次真正上课的日期与时段（F-25），本学期已上完的排在后面
    for (final c in rows('courses')) {
      final cName = safeStr(c['name']);
      final tName = safeStr(c['teacher']);
      final clsLabel = className(safeStr(c['classId']));
      var rank = _searchRank(q, cName, [tName, clsLabel]);
      if (rank >= 0) {
        final ended = _upcomingCourseDate(c) == null;
        if (ended) rank += 10;
        final dIdx = (safeInt(c['day'], 1) - 1).clamp(0, 6);
        final rmId = safeStr(c['room']);
        bucket.add((
          rank,
          _GlobalSearchHit(
            category: '课程',
            icon: Icons.menu_book_rounded,
            title: '$cName · $tName [${courseWeekBadge(c)}]',
            subtitle:
                '星期${'一二三四五六日'[dIdx]} ${clock(safeInt(c['start']))}-${clock(safeInt(c['end']))} · ${roomName(rmId)} · $clsLabel${ended ? ' · 本学期已结课' : ''}',
            onSelect: () {
              collapseGlobalSearch();
              final rm = _roomById[rmId];
              if (rm != null) {
                _focusCourseSlotAndOpenRoom(c, rm);
              } else {
                go(2);
              }
            },
          ),
        ));
      }
    }
    hits.addAll(_topHits(bucket, 30));
    bucket.clear();

    // 公告：同等匹配程度时新的在前，点开后定位到那一条
    DateTime announcementTime(RowData a) =>
        DateTime.tryParse(safeStr(a['publishAt'])) ??
        DateTime.tryParse(safeStr(a['created'])) ??
        DateTime(1970);
    final announcements = [...rows('announcements')]
      ..sort((a, b) => announcementTime(b).compareTo(announcementTime(a)));
    for (final a in announcements) {
      final id = safeStr(a['id']);
      final title = safeStr(a['title']);
      final body = safeStr(a['body']);
      final rank = _searchRank(q, title, [body]);
      if (rank >= 0) {
        bucket.add((
          rank,
          _GlobalSearchHit(
            category: '公告',
            icon: Icons.campaign_rounded,
            title: title,
            subtitle: body,
            onSelect: () {
              collapseGlobalSearch();
              _openAnnouncement(id);
            },
          ),
        ));
      }
    }
    hits.addAll(_topHits(bucket, 20));

    return hits;
  }

  // --- Strictly Mutually Exclusive Floating Popovers (N4) ---
  void toggleSettingsPopover() {
    // 收起动画进行中再点一次是重新打开
    if (settingsOpen && settingsCtrl.status != AnimationStatus.reverse) {
      closeSettingsPopover();
    } else {
      collapseGlobalSearch(clearText: false);
      closeNavPopover();
      closeProfilePopover();
      closeMiniWindow();
      if (page != 0) go(0);
      final reopening = settingsOpen;
      setState(() => settingsOpen = true);
      settingsCtrl.forward(from: reopening ? null : 0);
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

  /// 预约审核页勾选的待审核申请。
  final Set<String> _bookingSelection = {};
  String _bookingStatusFilter = '全部';
  String _repairViewTab = 'pool';
  bool _batchReviewing = false;

  /// 二级页之间跳转的历史，返回时逐层回退；回到场景时清空。
  final List<int> _pageHistory = [];

  /// 返回上一层：先回到之前的二级页，没有历史时回到场景（从「更多」进来的会重新打开「更多」）。
  void goBack() {
    while (_pageHistory.isNotEmpty) {
      final prev = _pageHistory.removeLast();
      if (prev != page && prev != 0) {
        go(prev, pushHistory: false);
        return;
      }
    }
    go(0);
  }

  void go(
    int p, {
    Offset? from,
    bool fromPortraitSettings = false,
    bool pushHistory = true,
  }) {
    if (p < 0 || p > pages.length || (p != 0 && !visiblePageIndices.contains(p - 1))) {
      p = 0;
    }
    if (from != null) revealCenter = from;
    if (p != 0) {
      if (page == 0 || _targetPage == 0) {
        _pageHistory.clear();
        _returnToPortraitSettings = fromPortraitSettings;
      } else if (pushHistory && p != _targetPage) {
        _pageHistory.add(_targetPage);
      }
      collapseGlobalSearch(clearText: false);
      closeNavPopover();
      closeProfilePopover();
      closeSettingsPopover();
      closeMiniWindow();
    }
    if (p == _targetPage && (p != 0 || !reveal.isAnimating)) return;
    _targetPage = p;
    if (p == 0) {
      _pageHistory.clear();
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
    // 收起动画进行中再点一次是重新打开
    if (navOpen && navCtrl.status != AnimationStatus.reverse) {
      closeNavPopover();
    } else {
      collapseGlobalSearch(clearText: false);
      closeProfilePopover();
      closeSettingsPopover();
      closeMiniWindow();
      if (page != 0) go(0);
      final reopening = navOpen;
      setState(() => navOpen = true);
      navCtrl.forward(from: reopening ? null : 0);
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

  /// 侧栏 / 底栏入口的锚定小窗（天气、智能问答、疏散），与其他浮层互斥；关闭后 Future 才完成。
  Future<void> showMiniWindow(String kind, {required WidgetBuilder builder}) {
    collapseGlobalSearch(clearText: false);
    closeNavPopover();
    closeProfilePopover();
    closeSettingsPopover();
    if (page != 0) go(0);
    final prev = _miniDone;
    final done = Completer<void>();
    setState(() {
      miniKind = kind;
      _miniBuilder = builder;
      _miniDone = done;
    });
    if (prev != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => prev.complete());
    }
    miniCtrl.forward(from: prev != null ? 0.6 : 0);
    return done.future;
  }

  void closeMiniWindow() {
    final done = _miniDone;
    if (done == null) return;
    void finish() {
      if (!mounted || _miniDone != done) return;
      setState(() {
        miniKind = '';
        _miniBuilder = null;
        _miniDone = null;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => done.complete());
    }

    if (miniCtrl.value > 0) {
      miniCtrl.reverse().whenComplete(finish);
    } else {
      finish();
    }
  }

  /// 场景页内以锚定小窗呈现；从二级页（如工作台）调起时仍用居中弹窗。
  Future<void> showFloatingPanel(String kind, WidgetBuilder builder) {
    final anchored = _miniRequested || (page == 0 && _targetPage == 0);
    _miniRequested = false;
    return anchored
        ? showMiniWindow(kind, builder: builder)
        : showGlassModal<void>(builder: builder);
  }

  void closeFloating(BuildContext c) {
    if (GlassMiniWindowScope.isActive(c)) {
      closeMiniWindow();
    } else {
      Navigator.of(c).pop();
    }
  }

  /// 再次点同一入口时收起，否则打开对应小窗。
  void toggleMini(String kind, VoidCallback open, {double? anchorY}) {
    if (miniKind == kind) {
      closeMiniWindow();
      return;
    }
    if (anchorY != null) miniAnchorY = anchorY;
    _miniRequested = true;
    open();
    _miniRequested = false;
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

  /// 起终点变化后调用（须在 setState 内）：导航中路线仍可走就重新聚焦，起终点相同或走不通就退出导航。
  void _revalidateNavigation({bool quiet = false}) {
    if (!navigating) return;
    if (routeA != routeB && currentRoutePoints().isNotEmpty) {
      // 定时同步走 quiet，不能每次都把镜头拉回路线
      if (!quiet) navFocus++;
      return;
    }
    navigating = false;
    if (!quiet) {
      final why = routeA == routeB ? '起点与终点相同' : '未找到可行校内步行路线';
      WidgetsBinding.instance.addPostFrameCallback((_) => message('$why，已退出导航'));
    }
  }

  void stopNavigation() {
    setState(() => navigating = false);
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
    // 收起动画进行中再点一次是重新打开
    if (profileOpen && profileCtrl.status != AnimationStatus.reverse) {
      closeProfilePopover();
    } else {
      collapseGlobalSearch(clearText: false);
      closeNavPopover();
      closeSettingsPopover();
      closeMiniWindow();
      final reopening = profileOpen;
      setState(() => profileOpen = true);
      profileCtrl.forward(from: reopening ? null : 0);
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

  bool isMaintenanceActiveAt(RowData x, DateTime slotDt) =>
      isMaintenanceActiveDuring(x, slotDt, slotDt.add(const Duration(minutes: 1)));

  /// 维护从现在持续到预计完成时间，与时段 [slotStart, slotEnd) 有交集才算维护中。
  bool isMaintenanceActiveDuring(RowData x, DateTime slotStart, DateTime slotEnd) {
    final now = campusNow;
    final nowWall = DateTime(now.year, now.month, now.day, now.hour, now.minute);
    if (!slotEnd.isAfter(nowWall)) return false;
    final rawExp = safeStr(x['expectedEnd']).trim();
    if (rawExp.isEmpty) return true;
    final parsed = DateTime.tryParse(rawExp);
    if (parsed == null) return true;
    // 不带时区的值按校园时间（UTC+8）理解，不受设备时区影响
    final hasZone = RegExp(r'(Z|[+-]\d{2}:?\d{2})$', caseSensitive: false)
        .hasMatch(rawExp);
    final expCampus = hasZone
        ? parsed.toUtc().add(const Duration(hours: 8))
        : parsed;
    final expWall = DateTime(
      expCampus.year,
      expCampus.month,
      expCampus.day,
      expCampus.hour,
      expCampus.minute,
    );
    return slotStart.isBefore(expWall);
  }

  /// A5: 扫线法计算按座空间的峰值并发占用与剩余座位数（与后端 EvaluateRoomAvailability 口径完全一致）。
  int remainingSeatsForSlot(RowData r, DateTime d, int a, int e) {
    final cap = safeInt(r['capacity'], 1).clamp(1, 2000);
    final rid = safeStr(r['id']);
    final rBusy = _busyByRoom[rid];
    if (rBusy == null || rBusy.isEmpty) return cap;
    final dStr = day(d);
    final mode = roomBookingMode(r);
    if (mode != 'seat') {
      for (final x in rBusy) {
        if (x['date'] == dStr && safeInt(x['start']) < e && safeInt(x['end']) > a) {
          return 0;
        }
      }
      return cap;
    }
    final deltas = <(int, int)>[];
    for (final x in rBusy) {
      if (x['date'] != dStr) continue;
      final bs = safeInt(x['start']);
      final be = safeInt(x['end']);
      if (bs >= e || be <= a) continue;
      final seats = safeInt(x['attendeeCount'], 1).clamp(1, cap);
      deltas.add((math.max(a, bs), seats));
      deltas.add((math.min(e, be), -seats));
    }
    if (deltas.isEmpty) return cap;
    deltas.sort((x, y) => x.$1 != y.$1 ? x.$1.compareTo(y.$1) : x.$2.compareTo(y.$2));
    int cur = 0;
    int peak = 0;
    for (final item in deltas) {
      cur += item.$2;
      if (cur > peak) peak = cur;
    }
    return math.max(0, cap - peak);
  }

  String status(RowData r, DateTime d, int a, int e) {
    final rid = safeStr(r['id']);
    final bid = safeStr(r['building']);
    final dayStart = DateTime(d.year, d.month, d.day);
    final slotStart = dayStart.add(Duration(minutes: a));
    final slotEnd = dayStart.add(Duration(minutes: math.max(e, a + 1)));
    final bMaint = _maintByBuilding[bid];
    if (bMaint != null) {
      for (final x in bMaint) {
        final mRoom = safeStr(x['room']);
        if ((mRoom.isEmpty || mRoom == rid) &&
            isMaintenanceActiveDuring(x, slotStart, slotEnd)) {
          return '维护中';
        }
      }
    }
    final rCourses = _coursesByRoom[rid];
    if (rCourses != null) {
      for (final x in rCourses) {
        if (safeInt(x['start']) < e &&
            safeInt(x['end']) > a &&
            isCourseActiveOnDate(x, d)) {
          return '上课';
        }
      }
    }
    if (roomBookingMode(r) == 'seat') {
      return remainingSeatsForSlot(r, d, a, e) > 0 ? '空闲' : '已预约';
    }
    final rBusy = _busyByRoom[rid];
    if (rBusy != null) {
      final dStr = day(d);
      for (final x in rBusy) {
        if (x['date'] == dStr &&
            safeInt(x['start']) < e &&
            safeInt(x['end']) > a) {
          return '已预约';
        }
      }
    }
    return '空闲';
  }

  Color statusColor(String s) => switch (s) {
    '空闲' => pal.freeColor,
    '维护中' => pal.warnColor,
    '不开放预约' => pal.muted,
    _ => pal.busyColor,
  };

  /// Live current-time building occupancy summary using NTP-calibrated campusNow (F-27).
  Map<String, dynamic> buildingSceneData(RowData b) {
    final bid = safeStr(b['id']);
    final bRooms = rooms.where((r) => r['building'] == bid).toList();
    final now = campusNow;
    final today = campusToday;
    final nowMin = (now.hour * 60 + now.minute).clamp(0, 1439);
    final nowDt = DateTime(today.year, today.month, today.day)
        .add(Duration(minutes: nowMin));

    int inClass = 0, booked = 0, maint = 0, free = 0;
    for (final r in bRooms) {
      switch (status(r, today, nowMin, nowMin + 1)) {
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
    final bMaint = _maintByBuilding[bid] ?? const <RowData>[];
    final wholeBuildingMaint = bMaint.any(
      (m) => safeStr(m['room']).isEmpty && isMaintenanceActiveAt(m, nowDt),
    );
    final String occState;
    if (maint > 0 && (maint == total || wholeBuildingMaint)) {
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
      miniKind.isEmpty;

  void _handleSystemBack() {
    if (searchExpanded || globalSearchFocus.hasFocus) {
      collapseGlobalSearch();
    } else if (settingsOpen) {
      closeSettingsPopover();
    } else if (profileOpen) {
      closeProfilePopover();
    } else if (navOpen) {
      closeNavPopover();
    } else if (miniKind.isNotEmpty) {
      closeMiniWindow();
    } else if (page != 0) {
      goBack();
    }
  }

  static bool _isNarrowSize(Size size) =>
      size.width < 820 || size.height > size.width * 1.05;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 竖屏切到宽屏时收起只属于竖屏布局的设置页与展开搜索；放在这里而不是 build 里改状态
    final narrow = _isNarrowSize(MediaQuery.sizeOf(context));
    if (_wasNarrow && !narrow) {
      if (settingsOpen) {
        settingsOpen = false;
        settingsCtrl.value = 0;
      }
      searchExpanded = false;
    }
    _wasNarrow = narrow;
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final narrow = _isNarrowSize(size);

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
          } else if (miniKind.isNotEmpty) {
            closeMiniWindow();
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
                      // 终值 0.76（原 0.90 近乎实底）：场景能隐约透出；正文都在自带底色的卡片里，对比度不依赖此层
                      final pageAlpha = lerpDouble(
                        0.24,
                        0.76,
                        Curves.easeInOutCubic.transform(raw),
                      )!;
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          if (reveal.isAnimating)
                            Positioned.fill(
                              child: PointerInterceptor(
                                intercepting: interceptScenePointers,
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
                                  intercepting: interceptScenePointers,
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
      'buildings': buildings,
      'selected': selected,
      'dark': widget.darkMode,
      'paused': isScenePaused,
      'fullPageOpen': isFullPageCoveringScene,
      'focus': focus,
      'navFocus': navFocus,
      'route': navigating ? currentRoutePoints() : const [],
      'dayPhase': effectiveDayPhase,
      'weather': effectiveWeather,
      'evac': _buildEvacScenePayload(),
      'evacFocus': evacFocusCount,
    },
    onEvent: (e) {
      if (e['kind'] == 'select') {
        final id = safeStr(e['id']);
        choose(id);
        if (page == 0) buildingDetails(building(id));
      }
    },
  );

  Future<void> openAtmosphereModal() async {
    await showFloatingPanel(
      'weather',
      (c) => StatefulBuilder(
        builder: (c, setModalState) {
          final temp = weatherInfo?['tempC'];
          final apiLabel = safeStr(weatherInfo?['label'], '晴朗');
          final city = safeStr(weatherInfo?['city']);
          return GlassDialog(
            maxWidth: 460,
            title: '天气',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: pal.cardFill,
                    borderRadius: BorderRadius.circular(HigTokens.rControl),
                    border: Border.all(color: pal.glassBorder),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.wb_cloudy_outlined, size: 22, color: pal.ink),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            label(
                              '${city.isNotEmpty ? '$city · ' : ''}$apiLabel${temp != null ? ' · $temp°C' : ''}',
                              size: 14.5,
                              weight: FontWeight.w700,
                              tabularFigures: true,
                            ),
                          ],
                        ),
                      ),
                      GlassButton(
                        compact: true,
                        icon: Icons.refresh_rounded,
                        text: '同步',
                        onPressed: () async {
                          await _loadWeather(showNotice: true);
                          if (c.mounted) setModalState(() {});
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                label('昼夜光照时段', size: 13.5, weight: FontWeight.w700),
                const SizedBox(height: 8),
                GlassSegmentedControl<String>(
                  value: dayPhaseOverride,
                  segments: const [
                    ('auto', '自动', null),
                    ('dawn', '晨曦', null),
                    ('noon', '正午', null),
                    ('dusk', '黄昏', null),
                    ('night', '夜间', null),
                  ],
                  onChanged: (v) {
                    setState(() {
                      dayPhaseOverride = v;
                      _scheduleWeatherOverrideExpiry();
                    });
                    setModalState(() {});
                  },
                ),
                const SizedBox(height: 14),
                label('气象粒子效果', size: 13.5, weight: FontWeight.w700),
                const SizedBox(height: 8),
                GlassSegmentedControl<String>(
                  value: weatherOverride,
                  segments: const [
                    ('auto', '自动', null),
                    ('clear', '晴朗', null),
                    ('rain', '降雨', null),
                    ('snow', '降雪', null),
                    ('fog', '轻雾', null),
                  ],
                  onChanged: (v) {
                    setState(() {
                      weatherOverride = v;
                      _scheduleWeatherOverrideExpiry();
                    });
                    setModalState(() {});
                  },
                ),
                if (dayPhaseOverride != 'auto' || weatherOverride != 'auto') ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: pal.warnColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: pal.warnColor.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: label(
                            '手动演示覆盖生效中（${_weatherOverrideUntil != null ? '剩余约 ${math.max(1, _weatherOverrideUntil!.difference(DateTime.now()).inMinutes)} 分钟后自动恢复实时气象' : '30 分钟后自动恢复'}）',
                            size: HigTokens.footnote,
                            color: pal.warnColor,
                            weight: FontWeight.w600,
                          ),
                        ),
                        GlassButton(
                          compact: true,
                          text: '立即恢复',
                          onPressed: () {
                            setState(() {
                              dayPhaseOverride = 'auto';
                              weatherOverride = 'auto';
                              _scheduleWeatherOverrideExpiry();
                            });
                            setModalState(() {});
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              GlassButton(
                primary: true,
                text: '完成',
                onPressed: () => closeFloating(c),
              ),
            ],
          );
        },
      ),
    );
  }

  IconData get weatherIcon => switch (effectiveWeather) {
    'rain' => Icons.water_drop_outlined,
    'snow' => Icons.ac_unit_rounded,
    'fog' => Icons.blur_on_rounded,
    _ => (effectiveDayPhase == 'night'
        ? Icons.nights_stay_outlined
        : Icons.wb_sunny_outlined),
  };

  Widget modelOverlay(bool narrow, Size screenSize) {
    final navW = sidebarOpen ? 268.0 : 68.0;
    final topSafe = MediaQuery.paddingOf(context).top;
    final bottomSafe = MediaQuery.paddingOf(context).bottom;
    // Scaffold 已按键盘高度收缩 body：键盘弹起时浮层贴着键盘上沿，可用高度也要扣掉键盘
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final portraitPopupBottom = keyboardInset > 0 ? 8.0 : 94.0 + bottomSafe;
    // 「更多」、个人资料或小窗打开时，左上角搜索和右上角通知铃让位，不压在面板上
    final overlayPanelOpen = settingsOpen || profileOpen || miniKind.isNotEmpty;
    final maxPopoverHeight = math.max(
      160.0,
      screenSize.height -
          keyboardInset -
          (narrow ? portraitPopupBottom + topSafe + 16 : 56),
    );

    final showSearchResults =
        globalSearchQuery.trim().isNotEmpty &&
        !overlayPanelOpen &&
        !navOpen &&
        (narrow ? searchExpanded : (sidebarOpen && (searchFocused || globalSearchQuery.isNotEmpty)));
    // 结果层被直接移除（只剩空格、窗口变窄、面板盖住）时收不到 onExit，悬停暂停要手动复位
    if (_searchResultsWasShown && !showSearchResults && uiHovering) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && uiHovering) setState(() => uiHovering = false);
      });
    }
    _searchResultsWasShown = showSearchResults;
    final searchResultsTop = narrow ? topSafe + 66 : 64.0;
    final searchResultsMaxH = math.max(
      120.0,
      math.min(420.0, screenSize.height - keyboardInset - searchResultsTop - 16),
    );
    // 宽屏导航面板跟着按钮定位，可用高度按它实际的顶部算，与锚定小窗同一口径
    final navTop = (navButtonY - 36).clamp(
      16.0,
      math.max(16.0, screenSize.height - 380),
    ).toDouble();
    final navMaxH = narrow
        ? maxPopoverHeight
        : math.max(160.0, screenSize.height - keyboardInset - navTop - 16);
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
              intercepting: interceptScenePointers,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => collapseGlobalSearch(clearText: true),
                child: const SizedBox.expand(),
              ),
            ),
          ),

        // 1. Extended Campus Navigation Frosted Mini-Window
        if (navOpen)
          Positioned(
            key: const ValueKey('overlay-nav-popover'),
            left: narrow ? 12 : navW + 26,
            right: narrow ? 12 : null,
            width: narrow ? null : 364,
            top: narrow ? null : navTop,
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
                  intercepting: interceptScenePointers,
                  child: wrapUiPauseRegion(
                    ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: navMaxH),
                      child: SingleChildScrollView(
                        child: navigationMiniWindow(),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),

        // 2. Anchored Mini-Window (天气 / 智能问答 / 疏散)
        if (_miniBuilder != null) ...() {
          final miniTop = narrow
              ? 0.0
              : (miniAnchorY - 36).clamp(
                  16.0,
                  math.max(
                    16.0,
                    screenSize.height - 16 - math.min(520.0, screenSize.height - 32),
                  ),
                ).toDouble();
          final miniMaxH = narrow
              ? maxPopoverHeight
              : math.max(160.0, screenSize.height - keyboardInset - miniTop - 16);
          final miniW = math.min(
            switch (miniKind) {
              'weather' => 440.0,
              'evac' => 600.0,
              _ => 560.0,
            },
            math.max(300.0, screenSize.width - navW - 42),
          );
          return [
            Positioned(
              key: const ValueKey('overlay-mini-window'),
              left: narrow ? 12 : navW + 26,
              right: narrow ? 12 : null,
              width: narrow ? null : miniW,
              top: narrow ? null : miniTop,
              bottom: narrow ? portraitPopupBottom : null,
              child: FadeTransition(
                opacity: CurvedAnimation(
                  parent: miniCtrl,
                  curve: Curves.easeOutCubic,
                ),
                child: ScaleTransition(
                  alignment:
                      narrow ? Alignment.bottomCenter : Alignment.topLeft,
                  scale: CurvedAnimation(
                    parent: miniCtrl,
                    curve: Curves.easeOutBack,
                    reverseCurve: Curves.easeInCubic,
                  ),
                  child: PointerInterceptor(
                    intercepting: interceptScenePointers,
                    child: wrapUiPauseRegion(
                      GlassMiniWindowScope(
                        onClose: closeMiniWindow,
                        maxHeight: miniMaxH,
                        child: KeyedSubtree(
                          key: ValueKey('mini-$miniKind'),
                          child: Builder(builder: _miniBuilder!),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ];
        }(),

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
                  intercepting: interceptScenePointers,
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
                  intercepting: interceptScenePointers,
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

        // 4 + 5. 右上角：导航中的胶囊 + 通知铃（仅场景首页）。两者放进同一个玻璃组：
        //    iOS 上共用一个原生容器，相邻时由系统融合，铃铛为原生玻璃按钮
        if (!overlayPanelOpen &&
            ((navigating && !navOpen && !(narrow && searchExpanded)) ||
                page == 0))
          Positioned(
            key: const ValueKey('overlay-top-right-cluster'),
            top: topSafe + 12,
            right: 16,
            child: PointerInterceptor(
              intercepting: interceptScenePointers,
              child: wrapUiPauseRegion(
                GlassGroup(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (navigating &&
                          !navOpen &&
                          !(narrow && searchExpanded)) ...[
                        Glass(
                          radius: 23,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.navigation_rounded,
                                size: 17,
                                color: pal.ink,
                              ),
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
                        const SizedBox(width: 10),
                      ],
                      if (page == 0)
                        GlassCircleButton(
                          icon: unreadNotifications > 0
                              ? Icons.notifications_active_rounded
                              : Icons.notifications_none_rounded,
                          sfSymbol: unreadNotifications > 0
                              ? 'bell.badge'
                              : 'bell',
                          tooltip: signed ? '通知中心' : '校园通知与公告动态',
                          badgeCount: unreadNotifications,
                          onTap: openNotificationsModal,
                        )
                      else
                        const SizedBox(width: HigTokens.circleButtonSize),
                    ],
                  ),
                ),
              ),
            ),
          ),

        // 6. PORTRAIT TOP-LEFT MORPHING GLOBAL SEARCH (Circular Frosted Button -> Expands horizontally into Frosted Search Bar!)
        if (narrow && !overlayPanelOpen)
          Positioned(
            key: const ValueKey('overlay-portrait-top-left-search'),
            top: topSafe + 12,
            left: 14,
            child: PointerInterceptor(
              intercepting: interceptScenePointers,
              child: wrapUiPauseRegion(
                portraitMorphingSearchBar(screenSize.width),
              ),
            ),
          ),

        // 7. GLOBAL SEARCH RESULTS FROSTED PANEL (Landscape: right of top-of-sidebar search; Portrait: below expanded search bar)
        if (showSearchResults)
          Positioned(
            key: const ValueKey('overlay-global-search-results'),
            top: searchResultsTop,
            left: narrow ? 14 : navW + 26,
            right: narrow ? 14 : null,
            width: narrow ? null : 390,
            child: PointerInterceptor(
              intercepting: interceptScenePointers,
              child: wrapUiPauseRegion(
                globalSearchResultsCard(searchHits, searchResultsMaxH),
              ),
            ),
          ),

        // 8. Navigation Dock:
        //    - Portrait: 4 Core Entries Capsule ("课表", "导航", "问答", "更多")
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
                  intercepting: interceptScenePointers,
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
              intercepting: interceptScenePointers,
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
                      onChanged: (v) => setState(() {
                        globalSearchQuery = v;
                        // 删空后结果层直接移除收不到 onExit，悬停暂停要在这里复位
                        if (v.isEmpty) uiHovering = false;
                      }),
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
                hintText: '全局搜索',
                hintStyle: TextStyle(
                  fontSize: 13.5,
                  color: pal.muted,
                ),
                contentPadding: EdgeInsets.zero,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
              ),
              onChanged: (v) => setState(() {
                        globalSearchQuery = v;
                        // 删空后结果层直接移除收不到 onExit，悬停暂停要在这里复位
                        if (v.isEmpty) uiHovering = false;
                      }),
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

  Widget globalSearchResultsCard(List<_GlobalSearchHit> hits, double maxHeight) {
    return Glass(
      radius: HigTokens.rPanel,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: maxHeight,
        ),
        child: hits.isEmpty
            ? GlassEmptyState(
                icon: Icons.manage_search_rounded,
                title: '未找到「${globalSearchQuery.trim()}」相关结果',
                actionText: '清空搜索词',
                actionIcon: Icons.refresh_rounded,
                onAction: () {
                  globalSearchCtrl.clear();
                  setState(() {
                    globalSearchQuery = '';
                    uiHovering = false;
                  });
                },
              )
            : Builder(
                builder: (_) {
                  final cats = <String>[
                    '全部',
                    ...{for (final h in hits) h.category},
                  ];
                  final activeCat = cats.contains(globalSearchCategory)
                      ? globalSearchCategory
                      : '全部';
                  final filtered = activeCat == '全部'
                      ? hits
                      : hits.where((h) => h.category == activeCat).toList();
                  final visible = globalSearchShowAll
                      ? filtered
                      : filtered.take(12).toList();
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
                        child: Row(
                          children: [
                            Expanded(
                              child: label(
                                '全局检索 · 共 ${filtered.length} 条结果${activeCat != '全部' ? '（$activeCat）' : ''}',
                                size: HigTokens.footnote,
                                color: pal.muted,
                                weight: FontWeight.w600,
                                tabularFigures: true,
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
                      if (cats.length > 2)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Wrap(
                            spacing: 5,
                            runSpacing: 5,
                            children: [
                              for (final cat in cats)
                                GlassButton(
                                  compact: true,
                                  primary: activeCat == cat,
                                  text: cat,
                                  onPressed: () => setState(() {
                                    globalSearchCategory = cat;
                                    globalSearchShowAll = false;
                                  }),
                                ),
                            ],
                          ),
                        ),
                      Flexible(
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: visible.length +
                              (filtered.length > visible.length ? 1 : 0),
                          separatorBuilder: (_, __) =>
                              Divider(height: 1, color: pal.line),
                          itemBuilder: (_, idx) {
                            if (idx >= visible.length) {
                              return Padding(
                                padding: const EdgeInsets.symmetric(vertical: 8),
                                child: Center(
                                  child: GlassButton(
                                    compact: true,
                                    text: '展开剩余 ${filtered.length - visible.length} 条结果',
                                    onPressed: () => setState(
                                      () => globalSearchShowAll = true,
                                    ),
                                  ),
                                ),
                              );
                            }
                            final h = visible[idx];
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
                                                  fontSize: HigTokens.footnote,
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
                                          fontSize: HigTokens.footnote,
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
              );
                },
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
                      tooltip: '全局搜索',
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
                            miniRailButton(
                              'weather',
                              '天气',
                              weatherIcon,
                              openAtmosphereModal,
                            ),
                            miniRailButton(
                              'ai',
                              '问答',
                              Icons.auto_awesome_outlined,
                              openAiAssistantModal,
                            ),
                            IconButton(
                              tooltip: '扫描二维码',
                              onPressed: () =>
                                  openQrScanner(allowCamera: false),
                              icon: Icon(
                                Icons.qr_code_scanner_rounded,
                                color: pal.muted,
                              ),
                            ),
                            if (hasPermission('evac:run'))
                              miniRailButton(
                                'evac',
                                evacActive ? '疏散中' : '疏散',
                                Icons.emergency_share_rounded,
                                openEvacuationDrillModal,
                                highlight: evacActive,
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
                          Expanded(
                            child: label(
                              '校园数字孪生管理系统',
                              size: 16,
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
            miniSidebarEntry(
              'weather',
              '天气',
              weatherIcon,
              openAtmosphereModal,
            ),
            miniSidebarEntry(
              'ai',
              '问答',
              Icons.auto_awesome_outlined,
              openAiAssistantModal,
            ),
            _sidebarEntry(
              icon: Icons.qr_code_scanner_rounded,
              title: '扫描二维码',
              active: false,
              onTap: () => openQrScanner(allowCamera: false),
            ),
            if (hasPermission('evac:run'))
              miniSidebarEntry(
                'evac',
                evacActive ? '疏散中' : '疏散',
                Icons.emergency_share_rounded,
                openEvacuationDrillModal,
                highlight: evacActive,
              ),
          ],
        ),
      ),
      Divider(height: 1, color: pal.line),
      sidebarAccountSection(),
    ],
  );

  Widget miniRailButton(
    String kind,
    String tooltip,
    IconData icon,
    VoidCallback open, {
    bool highlight = false,
  }) => Builder(
    builder: (btnCtx) => IconButton(
      tooltip: tooltip,
      onPressed: () {
        final box = btnCtx.findRenderObject() as RenderBox?;
        toggleMini(
          kind,
          open,
          anchorY: box?.localToGlobal(Offset.zero).dy ?? 220,
        );
      },
      icon: Icon(
        icon,
        color: (miniKind == kind || highlight) ? pal.accent : pal.muted,
      ),
    ),
  );

  Widget miniSidebarEntry(
    String kind,
    String title,
    IconData icon,
    VoidCallback open, {
    bool highlight = false,
  }) => Builder(
    builder: (btnCtx) => _sidebarEntry(
      icon: icon,
      title: title,
      active: miniKind == kind || highlight,
      onTap: () {
        final box = btnCtx.findRenderObject() as RenderBox?;
        toggleMini(
          kind,
          open,
          anchorY: box?.localToGlobal(Offset.zero).dy ?? 220,
        );
      },
    ),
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
                onPressed: closeProfilePopover,
                icon: Icon(Icons.close_rounded, size: 18, color: pal.muted),
              ),
            ],
          ),
          Divider(height: 12, color: pal.line),
        ],
        if (isPendingAccount)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: pal.warnColor.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(HigTokens.rBadge),
              border: Border.all(color: pal.warnColor.withValues(alpha: 0.4)),
            ),
            child: label(
              '身份核验审核中：核验通过前仅可查看审核进度与公开地图，不可预约或报修',
              size: 13,
              color: pal.warnColor,
              weight: FontWeight.w700,
            ),
          )
        else if (mustChangePassword)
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
        if (!isPendingAccount && data?['myPendingNameChange'] is Map) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: pal.accentSoft,
              borderRadius: BorderRadius.circular(HigTokens.rBadge),
            ),
            child: label(
              '改名申请待审核：拟更正为「${safeStr((data!['myPendingNameChange'] as Map)['requestedRealName'])}」',
              size: 12.5,
              color: pal.accent,
              weight: FontWeight.w600,
            ),
          ),
        ],
        infoRow('姓名', realName.isNotEmpty ? realName : user),
        if (isPendingAccount) ...[
          infoRow('账号', user),
          if (data?['pendingRegistration'] is Map) ...[
            infoRow('申报学号', safeStr((data!['pendingRegistration'] as Map)['declaredCode'], '--')),
            infoRow('申报班级', safeStr((data!['pendingRegistration'] as Map)['declaredClassName'], '--')),
          ],
          infoRow('手机号', phone),
        ] else if (currentRole == 'student') ...[
          infoRow('学号', code),
          infoRow('班级', className(cid)),
          infoRow(
            '院系',
            _classById.containsKey(cid.toLowerCase())
                ? classDepartmentName(_classById[cid.toLowerCase()]!)
                : '未分配院系',
          ),
          if (_classById[cid.toLowerCase()] case final myCls?
              when safeStr(myCls['headTeacherName']).isNotEmpty)
            infoRow(
              '班主任',
              '${safeStr(myCls['headTeacherName'])}'
              '${safeStr(myCls['headTeacherPhone']).isNotEmpty ? '（${safeStr(myCls['headTeacherPhone'])}）' : ''}',
            ),
          infoRow('手机号', phone),
        ] else if (currentRole == 'teacher') ...[
          infoRow('账号', user),
          infoRow('工号', code),
          if (myDepartmentIds.isNotEmpty)
            infoRow('所属院系', departmentListLabel(myDepartmentIds)),
          if (myHeadTeacherClasses.isNotEmpty)
            infoRow(
              '班主任班级',
              myHeadTeacherClasses.map((cl) => safeStr(cl['name'])).join('、'),
            ),
          infoRow('手机号', phone),
        ] else ...[
          infoRow('账号', user),
          if (currentRole == 'dept_admin')
            infoRow(
              '管理院系',
              myDepartmentIds.isEmpty
                  ? '待分配院系（请联系系统管理员）'
                  : departmentListLabel(myDepartmentIds),
            )
          else if (myDepartmentIds.isNotEmpty)
            infoRow('所属院系', departmentListLabel(myDepartmentIds)),
          infoRow('手机号', phone),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            if (isPendingAccount)
              GlassButton(
                compact: true,
                primary: true,
                icon: Icons.verified_user_outlined,
                text: '查看审核进度',
                onPressed: () {
                  if (inPopover) closeProfilePopover();
                  openPendingRegistrationStatusModal();
                },
              )
            else ...[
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
              GlassButton(
                compact: true,
                icon: Icons.devices_rounded,
                text: '在线设备',
                onPressed: () {
                  if (inPopover) closeProfilePopover();
                  openActiveDevicesModal();
                },
              ),
            ],
            if (myHeadTeacherClasses.isNotEmpty)
              GlassButton(
                compact: true,
                icon: Icons.groups_rounded,
                text: '我的班级',
                onPressed: () {
                  if (inPopover) closeProfilePopover();
                  closeSettingsPopover();
                  openHeadTeacherClassesModal();
                },
              ),
            if (admin) ...[
              GlassButton(
                compact: true,
                text: '院系管理',
                onPressed: () {
                  if (inPopover) closeProfilePopover();
                  closeSettingsPopover();
                  manageDepartments();
                },
              ),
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
                await logout();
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
        page == 1 || (page >= 3 && page <= 7);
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
                icon: Icons.auto_awesome_outlined,
                title: '问答',
                active: miniKind == 'ai',
                onTap: () => toggleMini('ai', openAiAssistantModal),
              ),
            ),
            Expanded(
              child: _bottomNavItem(
                icon: Icons.grid_view_rounded,
                title: '更多',
                active: settingsOpen || inSecondaryPage,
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
    Widget featureTile({
      required IconData icon,
      required String title,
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
                child: label(
                  title,
                  size: HigTokens.subhead,
                  weight: FontWeight.w700,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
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

              featureTile(
                icon: Icons.calendar_month_rounded,
                title: pageTitle(1),
                active: page == 2,
                onTapDown: (d) => revealCenter = d.globalPosition,
                onTap: () => go(2, fromPortraitSettings: true),
              ),
              const SizedBox(height: 9),
              featureTile(
                icon: Icons.qr_code_scanner_rounded,
                title: '扫描二维码',
                onTap: () => openQrScanner(allowCamera: true),
              ),
              const SizedBox(height: 9),
              if (canOpenWorkbench) ...[
                featureTile(
                  icon: Icons.space_dashboard_rounded,
                  title: '管理工作台',
                  active: page == 7,
                  onTapDown: (d) => revealCenter = d.globalPosition,
                  onTap: () => go(7, fromPortraitSettings: true),
                ),
                const SizedBox(height: 9),
              ],

              // 1. Merged Campus Service Tiles (建筑目录 / 教室资源 / 设施报修 / 校园公告 / 预约 / 天气)
              Row(
                children: [
                  Expanded(
                    child: featureTile(
                      icon: Icons.apartment_rounded,
                      title: '建筑目录',
                      onTapDown: (d) => revealCenter = d.globalPosition,
                      onTap: () => go(1, fromPortraitSettings: true),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: featureTile(
                      icon: Icons.meeting_room_rounded,
                      title: pageTitle(2),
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
                      onTapDown: (d) => revealCenter = d.globalPosition,
                      onTap: () => go(6, fromPortraitSettings: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 9),
              Row(
                children: [
                  Expanded(
                    child: featureTile(
                      icon: Icons.event_available_rounded,
                      title: pageTitle(3),
                      onTapDown: (d) => revealCenter = d.globalPosition,
                      onTap: () => go(4, fromPortraitSettings: true),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: featureTile(
                      icon: weatherIcon,
                      title: '天气',
                      onTap: () => toggleMini('weather', openAtmosphereModal),
                    ),
                  ),
                ],
              ),
              if (hasPermission('evac:run')) ...[
                const SizedBox(height: 9),
                featureTile(
                  icon: Icons.emergency_share_rounded,
                  title: evacActive ? '疏散中' : '疏散',
                  active: evacActive,
                  onTap: () => toggleMini('evac', openEvacuationDrillModal),
                ),
              ],
              const SizedBox(height: 11),

              // 2. Account & Admin Management Card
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
                        _revalidateNavigation();
                      });
                    }, expanded: true),
                    const SizedBox(height: 8),
                    drop('终点', routeB, choices, (s) {
                      setState(() {
                        routeB = s;
                        _revalidateNavigation();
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
                  _revalidateNavigation();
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
                        : '约 $meters 米 · ${navAccessibleOnly ? '无障碍平稳步行' : '步行'}约 ${navAccessibleOnly ? math.max(1, (meters / 60).round()) : minutes} 分钟',
                    size: 14.5,
                    color: (samePoint || unreachable) ? pal.warnColor : pal.ink,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          InkWell(
            onTap: () => setState(() => navAccessibleOnly = !navAccessibleOnly),
            child: Row(
              children: [
                Checkbox(
                  value: navAccessibleOnly,
                  onChanged: (v) =>
                      setState(() => navAccessibleOnly = v ?? false),
                ),
                Expanded(
                  child: label(
                    '无障碍优先（坡道与电梯入口提示）',
                    size: 13,
                    weight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          if (!samePoint && !unreachable) ...[
            Builder(
              builder: (_) {
                final dstName = choices[routeB] ?? routeB;
                final dstBlockingRepair = rows('repairs').any(
                  (r) =>
                      safeStr(r['building']) == routeB &&
                      safeStr(r['impactScope']) == 'building' &&
                      (safeStr(r['status']) == '处理中' ||
                          safeStr(r['status']) == '已接单' ||
                          safeStr(r['status']) == '已挂起' ||
                          safeStr(r['status']) == '已重开'),
                );
                return Padding(
                  padding: const EdgeInsets.only(top: 2, bottom: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      label(
                        navAccessibleOnly
                            ? '室内引导：步行抵达「$dstName」主入口无障碍坡道后，请由一层大厅无障碍电梯前往目标楼层。'
                            : '室内引导：路线导航至「$dstName」室外主入口，进楼后按楼层指示牌前往对应教室。',
                        size: HigTokens.footnote,
                        color: pal.muted,
                      ),
                      if (dstBlockingRepair) ...[
                        const SizedBox(height: 4),
                        label(
                          '⚠ 封控提醒：「$dstName」当前有整栋级设施维修正在进行，部分出入口可能临时围挡，请注意绕行。',
                          size: HigTokens.footnote,
                          color: pal.warnColor,
                          weight: FontWeight.w700,
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.end,
            children: [
              if (!samePoint && !unreachable)
                GlassButton(
                  icon: Icons.qr_code_2_rounded,
                  text: '路线二维码',
                  onPressed: () {
                    final url = buildCampusShareUrl(
                      {
                        'share': 'route',
                        'from': routeA,
                        'to': routeB,
                      },
                      api.resolvedOrigin,
                    );
                    showShareQrModal(
                      context: context,
                      darkMode: widget.darkMode,
                      title: '分享校内步行路线',
                      subtitle: '${buildingName(routeA)} → ${buildingName(routeB)} · 约 $meters 米',
                      url: url,
                      onNotice: message,
                    );
                  },
                ),
              if (navigating)
                GlassButton(
                  icon: Icons.stop_circle_outlined,
                  text: '结束导航',
                  onPressed: stopNavigation,
                ),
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

  Widget dataVersionBar() {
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
                  ? '网络连接异常，当前展示可能不是最新数据'
                  : '已同步${updated.isNotEmpty ? ' · 更新于 $updated' : ''}',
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
    final backText = _pageHistory.isNotEmpty
        ? '返回上一页'
        : (_returnToPortraitSettings ? '返回更多' : '返回场景');
    return EdgeSwipeBack(
      onBack: goBack,
      child: ColoredBox(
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
                  Semantics(
                    button: true,
                    label: backText,
                    excludeSemantics: true,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(HigTokens.rBadge),
                      onTap: goBack,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.arrow_back_ios_new_rounded,
                                size: 17,
                                color: pal.accent,
                              ),
                              const SizedBox(width: 3),
                              label(
                                '返回',
                                size: HigTokens.headline,
                                color: pal.accent,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Icon(icons[page - 1], color: pal.accent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: label(
                      pageTitle(page - 1),
                      size: HigTokens.title1,
                      weight: FontWeight.w700,
                    ),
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
                                if (page == 7 || syncStale) dataVersionBar(),
                                switch (page) {
                                  1 => buildingPanel(),
                                  2 => timetablePage(),
                                  4 => bookingsPage(),
                                  5 => repairsPage(),
                                  7 => adminWorkbenchPage(),
                                  _ => announcementsPage(),
                                },
                                // 课表页：表格在最上面，同步状态放到页面底部
                                if (page == 2 && !syncStale) ...[
                                  const SizedBox(height: 12),
                                  dataVersionBar(),
                                ],
                              ],
                            ),
                    ),
            ),
          ],
        ),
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
        SectionHeading(title: title, action: action),
        const SizedBox(height: 14),
        child,
      ],
    ),
  );

  static const _preferredBuildingKinds = ['教学', '生活', '餐饮', '文体', '运动'];

  Widget buildingPanel() {
    final kinds = {for (final b in buildings) safeStr(b['kind'])}..remove('');
    final categories = [
      '全部',
      ..._preferredBuildingKinds.where(kinds.contains),
      ...(kinds.difference(_preferredBuildingKinds.toSet()).toList()..sort()),
    ];
    final cat = categories.contains(category) ? category : '全部';
    final q = query.trim().toLowerCase();
    final matches = buildings.where((b) {
      final n = safeStr(b['name']).toLowerCase();
      final k = safeStr(b['kind']);
      return (q.isEmpty || n.contains(q) || k.toLowerCase().contains(q)) &&
          (cat == '全部' || k == cat);
    }).toList();
    return section(
      '建筑目录',
      Column(
        children: [
          TextField(
            controller: buildingQueryCtrl,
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
                for (final v in categories)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(v),
                      selected: cat == v,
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
              actionText: '显示全部建筑',
              actionIcon: Icons.filter_alt_off_rounded,
              onAction: () => setState(() {
                buildingQueryCtrl.clear();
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
                          '${st.isNotEmpty ? ' · 当前$st' : ''}',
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
      action: admin
          ? GlassButton(
              primary: true,
              compact: true,
              icon: Icons.add_business_rounded,
              text: '新增建筑',
              onPressed: createBuilding,
            )
          : null,
    );
  }

  /// The modal future completes on pop while the 280ms exit transition still builds its fields.
  void disposeAfterModal(List<TextEditingController> controllers) {
    Future<void>.delayed(const Duration(milliseconds: 400), () {
      for (final c in controllers) {
        c.dispose();
      }
    });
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
            intercepting: interceptScenePointers,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: barrierDismissible
                  ? () => Navigator.of(c).maybePop()
                  : null,
              child: const SizedBox.expand(),
            ),
          ),
        ),
        PointerInterceptor(
          intercepting: interceptScenePointers,
          child: builder(c),
        ),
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

  /// B24: 个人通知偏好与免打扰设置弹窗
  Future<void> openNotificationPreferencesModal() async {
    if (!signed) return;
    final cats = <(String, String)>[
      ('announce', '校园公告'),
      ('booking', '教室预约'),
      ('repair', '设施报修'),
      ('course', '课程与调课'),
      ('system', '系统与账号'),
    ];
    final currentList = rows('notificationPreferences');
    final byCat = <String, RowData>{
      for (final p in currentList) safeStr(p['category']): Map<String, dynamic>.from(p),
    };
    final inApp = <String, bool>{
      for (final (k, _) in cats) k: byCat[k]?['inAppEnabled'] != false,
    };
    final push = <String, bool>{
      for (final (k, _) in cats) k: byCat[k]?['pushEnabled'] == true,
    };
    final email = <String, bool>{
      for (final (k, _) in cats) k: byCat[k]?['emailEnabled'] == true,
    };
    final firstPref = byCat.values.isNotEmpty ? byCat.values.first : null;
    final quietStartCtrl = TextEditingController(
      text: safeStr(firstPref?['quietStart']),
    );
    final quietEndCtrl = TextEditingController(
      text: safeStr(firstPref?['quietEnd']),
    );
    bool busy = false;
    String errMsg = '';

    try {
      await showGlassModal<void>(
        builder: (c) => StatefulBuilder(
          builder: (c, setModalState) => GlassDialog(
            maxWidth: 520,
            title: '通知偏好与免打扰设置',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.all(11),
                  decoration: BoxDecoration(
                    color: pal.cardFill,
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(color: pal.glassBorder),
                  ),
                  child: label(
                    '重要（critical）通知不可被偏好或免打扰关闭；免打扰时段内非重要提醒仍照常落库站内通知。当前推送/邮件通道为预留扩展口，未接入前统一以站内通知送达。',
                    size: HigTokens.footnote,
                    color: pal.muted,
                  ),
                ),
                const SizedBox(height: 12),
                for (final (k, title) in cats)
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: pal.inputFill,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: pal.glassBorder),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: label(
                            title,
                            size: 13.5,
                            weight: FontWeight.w700,
                          ),
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Checkbox(
                              value: inApp[k],
                              onChanged: (v) =>
                                  setModalState(() => inApp[k] = v ?? true),
                            ),
                            label('站内', size: 12.5),
                            const SizedBox(width: 6),
                            Checkbox(
                              value: push[k],
                              onChanged: (v) =>
                                  setModalState(() => push[k] = v ?? false),
                            ),
                            label('推送', size: 12.5, color: pal.muted),
                            const SizedBox(width: 6),
                            Checkbox(
                              value: email[k],
                              onChanged: (v) =>
                                  setModalState(() => email[k] = v ?? false),
                            ),
                            label('邮件', size: 12.5, color: pal.muted),
                          ],
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: quietStartCtrl,
                        decoration: const InputDecoration(
                          labelText: '免打扰开始',
                          hintText: '22:00（留空关闭）',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: quietEndCtrl,
                        decoration: const InputDecoration(
                          labelText: '免打扰结束',
                          hintText: '07:00（留空关闭）',
                        ),
                      ),
                    ),
                  ],
                ),
                if (errMsg.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  label(errMsg, size: 13, color: pal.busyColor),
                ],
              ],
            ),
            actions: [
              GlassButton(
                text: '取消',
                onPressed: busy ? null : () => Navigator.of(c).pop(),
              ),
              GlassButton(
                primary: true,
                text: busy ? '保存中…' : '保存设置',
                onPressed: busy
                    ? null
                    : () async {
                        final qs = quietStartCtrl.text.trim();
                        final qe = quietEndCtrl.text.trim();
                        final hm = RegExp(r'^\d{2}:\d{2}$');
                        if ((qs.isNotEmpty || qe.isNotEmpty) &&
                            (!hm.hasMatch(qs) || !hm.hasMatch(qe))) {
                          setModalState(
                            () => errMsg = '免打扰时段请同时按 HH:mm 格式填写（如 22:00 和 07:00）',
                          );
                          return;
                        }
                        setModalState(() {
                          busy = true;
                          errMsg = '';
                        });
                        final res = await submitForResult(
                          ApiPaths.notificationPreference,
                          {
                            'preferences': [
                              for (final (k, _) in cats)
                                {
                                  'category': k,
                                  'inAppEnabled': inApp[k],
                                  'pushEnabled': push[k],
                                  'emailEnabled': email[k],
                                  'quietStart': qs,
                                  'quietEnd': qe,
                                },
                            ],
                          },
                        );
                        if (res != null) {
                          if (c.mounted) Navigator.of(c).pop();
                          message(safeStr(res['message'], '通知偏好设置已保存'));
                        } else if (c.mounted) {
                          setModalState(() {
                            busy = false;
                            errMsg = lastSubmitError.isNotEmpty
                                ? lastSubmitError
                                : '保存失败';
                          });
                        }
                      },
              ),
            ],
          ),
        ),
      );
    } finally {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      quietStartCtrl.dispose();
      quietEndCtrl.dispose();
    }
  }

  /// Top-Right Notification Center Modal (uses exact same `showGlassModal` + `GlassDialog` frosted transition!).
  Future<void> openNotificationsModal() async {
    String tab = 'todo'; // 'todo' | 'all'
    String kindFilter = 'all';
    bool marking = false;
    bool loadingPage = false;
    bool hasMore = false;
    int pageNum = 1;
    int totalMatched = 0;
    List<RowData> pagedItems = [];
    bool initialized = false;
    int fetchSeq = 0;

    Future<void> loadPage(
      BuildContext modalContext,
      void Function(VoidCallback) setModalState, {
      required bool reset,
    }) async {
      if (!signed) return;
      final seq = ++fetchSeq;
      final targetPage = reset ? 1 : pageNum + 1;
      if (modalContext.mounted) {
        setModalState(() => loadingPage = true);
      }
      try {
        final res = await api.getJson(ApiPaths.notificationList, {
          'tab': tab,
          'kind': kindFilter == 'all' ? '' : kindFilter,
          'page': '$targetPage',
          'pageSize': '30',
        });
        if (!modalContext.mounted || seq != fetchSeq) return;
        final list = (res['items'] is List)
            ? (res['items'] as List)
                  .whereType<Map>()
                  .map((m) => Map<String, dynamic>.from(m))
                  .toList()
            : <RowData>[];
        setModalState(() {
          pageNum = targetPage;
          totalMatched = safeInt(res['total'], list.length);
          hasMore = res['hasMore'] == true;
          pagedItems = reset ? list : [...pagedItems, ...list];
          loadingPage = false;
        });
      } catch (_) {
        if (modalContext.mounted && seq == fetchSeq) {
          setModalState(() => loadingPage = false);
        }
      }
    }

    await showGlassModal<void>(
      builder: (modalCtx) => ValueListenableBuilder<int>(
        valueListenable: dataRevision,
        builder: (modalCtx, _, __) => StatefulBuilder(
          builder: (c, setModalState) {
            if (signed && !initialized) {
              initialized = true;
              final initialTodos = rows('notifications')
                  .where((n) => n['activeTodo'] == true)
                  .toList();
              // 若暂无待办默认落到「全部」，方便直接看到未读公告/通知
              if (initialTodos.isEmpty) tab = 'all';
              unawaited(loadPage(c, setModalState, reset: true));
            }
            final fallbackItems = rows('notifications');
            final displayed = pagedItems.isNotEmpty || initialized
                ? pagedItems
                : fallbackItems;
            final unreadCnt = safeInt(data?['unreadNotifications']);
            final todoCnt = safeInt(data?['todoUnreadCount']);

            DateTime announcementTime(RowData a) =>
                DateTime.tryParse(safeStr(a['publishAt'])) ??
                DateTime.tryParse(safeStr(a['created'])) ??
                DateTime(1970);
            final publicAnnouncements = [...rows('announcements')]
              ..sort(
                (a, b) => announcementTime(b).compareTo(announcementTime(a)),
              );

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

            const kindChoices = <(String, String)>[
              ('all', '全部'),
              ('booking', '预约'),
              ('repair', '报修'),
              ('announce', '公告'),
              ('course', '课表'),
              ('system', '系统'),
            ];

            return GlassDialog(
              maxWidth: 520,
              title: signed ? '通知中心' : '校园动态与通知',
              titleTrailing: signed
                  ? Wrap(
                      spacing: 6,
                      children: [
                        GlassButton(
                          compact: true,
                          icon: Icons.tune_rounded,
                          text: '偏好',
                          onPressed: openNotificationPreferencesModal,
                        ),
                        if (unreadCnt > 0)
                          GlassButton(
                            compact: true,
                            icon: Icons.done_all_rounded,
                            text: '全部已读',
                            onPressed: marking
                                ? null
                                : () async {
                                    setModalState(() => marking = true);
                                    await submit(ApiPaths.notificationRead, {
                                      'all': true,
                                    });
                                    marking = false;
                                    if (c.mounted) {
                                      await loadPage(
                                        c,
                                        setModalState,
                                        reset: true,
                                      );
                                    }
                                  },
                          ),
                      ],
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
                            borderRadius: BorderRadius.circular(
                              HigTokens.rCard,
                            ),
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
                                  '登录校园账户即可实时接收预约审核结果、班级调课与报修进度站内通知',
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
                          '最新公开公告',
                          size: HigTokens.subhead,
                          weight: FontWeight.w700,
                          color: pal.muted,
                        ),
                        const SizedBox(height: 8),
                        if (publicAnnouncements.isEmpty)
                          const GlassEmptyState(
                            icon: Icons.campaign_outlined,
                            title: '暂无公开公告',
                          )
                        else
                          for (final a in publicAnnouncements.take(6))
                            Container(
                              margin: const EdgeInsets.only(bottom: 8),
                              padding: const EdgeInsets.all(13),
                              decoration: BoxDecoration(
                                color: pal.inputFill,
                                borderRadius: BorderRadius.circular(
                                  HigTokens.rCard,
                                ),
                                border: Border.all(color: pal.glassBorder),
                              ),
                              child: InkWell(
                                onTap: () {
                                  Navigator.of(c).pop();
                                  _openAnnouncement(safeStr(a['id']));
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
                                      size: HigTokens.footnote,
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
                        GlassSegmentedControl<String>(
                          value: tab,
                          segments: [
                            (
                              'todo',
                              todoCnt > 0 ? '待办 ($todoCnt)' : '待办',
                              Icons.assignment_late_outlined,
                            ),
                            (
                              'all',
                              unreadCnt > 0 ? '全部 ($unreadCnt未读)' : '全部',
                              Icons.inbox_rounded,
                            ),
                          ],
                          onChanged: (v) {
                            setModalState(() => tab = v);
                            unawaited(loadPage(c, setModalState, reset: true));
                          },
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final (k, text) in kindChoices)
                              GlassButton(
                                compact: true,
                                primary: kindFilter == k,
                                text: text,
                                onPressed: () {
                                  setModalState(() => kindFilter = k);
                                  unawaited(
                                    loadPage(c, setModalState, reset: true),
                                  );
                                },
                              ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        if (loadingPage && displayed.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 24),
                            child: Center(
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                              ),
                            ),
                          )
                        else if (displayed.isEmpty)
                          GlassEmptyState(
                            icon: tab == 'todo'
                                ? Icons.task_alt_rounded
                                : Icons.notifications_paused_outlined,
                            title: tab == 'todo' ? '当前没有待处理事项' : '暂无该类别通知',
                            actionText: tab == 'todo' ? '查看全部通知' : null,
                            onAction: tab == 'todo'
                                ? () {
                                    setModalState(() => tab = 'all');
                                    unawaited(
                                      loadPage(c, setModalState, reset: true),
                                    );
                                  }
                                : null,
                          )
                        else ...[
                          for (final n in displayed)
                            Builder(
                              builder: (_) {
                                final activeUnread = n['activeUnread'] == true;
                                final activeTodo = n['activeTodo'] == true;
                                final resolved =
                                    safeStr(n['resolvedAt']).isNotEmpty;
                                final isCritical =
                                    safeStr(n['priority']) == 'critical';
                                final kind = safeStr(n['kind']);
                                final kCol = kindColor(kind);
                                final targetP = kind == 'announce'
                                    ? 6
                                    : pageForTarget(safeStr(n['targetPage']));
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: Material(
                                    color: Colors.transparent,
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(
                                        HigTokens.rCard,
                                      ),
                                      onTap: () async {
                                        if (marking) return;
                                        if (safeInt(n['isRead']) == 0) {
                                          marking = true;
                                          final ok = await submit(
                                            ApiPaths.notificationRead,
                                            {'id': n['id']},
                                          );
                                          marking = false;
                                          if (!ok) return;
                                        }
                                        if (!c.mounted) return;
                                        Navigator.of(c).pop();
                                        final annId = safeStr(
                                          n['refId'],
                                          safeStr(n['targetId']),
                                        );
                                        final tPage = safeStr(n['targetPage']);
                                        if (kind == 'announce' &&
                                            annId.isNotEmpty) {
                                          _openAnnouncement(annId);
                                        } else if (tPage == 'profile') {
                                          if (!profileOpen) {
                                            toggleProfile(
                                              narrow:
                                                  MediaQuery.sizeOf(context)
                                                      .width <
                                                  900,
                                            );
                                          }
                                        } else if (targetP != 0) {
                                          go(targetP);
                                        }
                                      },
                                      child: Container(
                                        padding: const EdgeInsets.all(13),
                                        decoration: BoxDecoration(
                                          color: activeUnread || activeTodo
                                              ? pal.cardFill
                                              : pal.inputFill.withValues(
                                                  alpha: 0.65,
                                                ),
                                          borderRadius: BorderRadius.circular(
                                            HigTokens.rCard,
                                          ),
                                          border: Border.all(
                                            color: activeUnread || activeTodo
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
                                                  Wrap(
                                                    spacing: 5,
                                                    runSpacing: 4,
                                                    crossAxisAlignment:
                                                        WrapCrossAlignment
                                                            .center,
                                                    children: [
                                                      if (activeUnread)
                                                        Container(
                                                          width: 7.5,
                                                          height: 7.5,
                                                          decoration:
                                                              BoxDecoration(
                                                                color: pal
                                                                    .busyColor,
                                                                shape: BoxShape
                                                                    .circle,
                                                              ),
                                                        ),
                                                      if (isCritical)
                                                        Container(
                                                          padding:
                                                              const EdgeInsets.symmetric(
                                                                horizontal: 5,
                                                                vertical: 1.5,
                                                              ),
                                                          decoration: BoxDecoration(
                                                            color: pal.busyColor
                                                                .withValues(
                                                                  alpha: 0.14,
                                                                ),
                                                            borderRadius:
                                                                BorderRadius.circular(
                                                                  5,
                                                                ),
                                                          ),
                                                          child: Text(
                                                            '重要',
                                                            style: TextStyle(
                                                              fontSize: 10.5,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w700,
                                                              color:
                                                                  pal.busyColor,
                                                            ),
                                                          ),
                                                        ),
                                                      if (activeTodo)
                                                        Container(
                                                          padding:
                                                              const EdgeInsets.symmetric(
                                                                horizontal: 5,
                                                                vertical: 1.5,
                                                              ),
                                                          decoration: BoxDecoration(
                                                            color: pal.warnColor
                                                                .withValues(
                                                                  alpha: 0.16,
                                                                ),
                                                            borderRadius:
                                                                BorderRadius.circular(
                                                                  5,
                                                                ),
                                                          ),
                                                          child: Text(
                                                            '待办',
                                                            style: TextStyle(
                                                              fontSize: 10.5,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w700,
                                                              color:
                                                                  pal.warnColor,
                                                            ),
                                                          ),
                                                        )
                                                      else if (resolved)
                                                        Container(
                                                          padding:
                                                              const EdgeInsets.symmetric(
                                                                horizontal: 5,
                                                                vertical: 1.5,
                                                              ),
                                                          decoration: BoxDecoration(
                                                            color: pal.freeColor
                                                                .withValues(
                                                                  alpha: 0.14,
                                                                ),
                                                            borderRadius:
                                                                BorderRadius.circular(
                                                                  5,
                                                                ),
                                                          ),
                                                          child: Text(
                                                            '已处理',
                                                            style: TextStyle(
                                                              fontSize: 10.5,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w600,
                                                              color:
                                                                  pal.freeColor,
                                                            ),
                                                          ),
                                                        ),
                                                      label(
                                                        safeStr(n['title']),
                                                        size: HigTokens.body,
                                                        weight: activeUnread
                                                            ? FontWeight.w700
                                                            : FontWeight.w600,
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
                                                    formatTimestamp(
                                                      n['created'],
                                                    ),
                                                    size: HigTokens.footnote,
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
                          if (hasMore)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Center(
                                child: GlassButton(
                                  compact: true,
                                  text: loadingPage
                                      ? '加载中…'
                                      : '加载更多（已显示 ${displayed.length}/$totalMatched）',
                                  onPressed: loadingPage
                                      ? null
                                      : () => loadPage(
                                          c,
                                          setModalState,
                                          reset: false,
                                        ),
                                ),
                              ),
                            ),
                        ],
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
      ),
    );
  }

  void buildingDetails(RowData b) {
    if (b.isEmpty) return;
    final bid = safeStr(b['id']);
    if (!_buildingById.containsKey(bid)) {
      message('该建筑已不存在');
      return;
    }
    showGlassModal(
      builder: (c) => ValueListenableBuilder<int>(
        valueListenable: dataRevision,
        builder: (c, _, __) {
          final liveB = _buildingById[bid];
          if (liveB == null) {
            return GlassDialog(
              title: safeStr(b['name']),
              content: label('该建筑已被删除', color: pal.muted),
              actions: [
                GlassButton(text: '关闭', onPressed: () => Navigator.pop(c)),
              ],
            );
          }
          final occ = buildingSceneData(liveB);
          final st = safeStr(occ['occState']);
          return GlassDialog(
            title: safeStr(liveB['name']),
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                label('用途：${safeStr(liveB['kind'])} · 共 ${safeInt(liveB['floors'])} 层'),
                if (st.isNotEmpty && safeStr(liveB['kind']) == '教学') ...[
                  const SizedBox(height: 6),
                  label(
                    '当前房间占用：$st · 使用中 ${occ['busyRooms']} 间 · 空闲 ${occ['freeRooms']} 间'
                    '${safeInt(occ['maintRooms']) > 0 ? ' · 维护 ${occ['maintRooms']} 间' : ''}',
                    size: 14.5,
                    color: statusColor(st),
                    weight: FontWeight.w600,
                  ),
                ],
              ],
            ),
            actions: [
              GlassButton(
                text: '分享二维码',
                icon: Icons.qr_code_2_rounded,
                onPressed: () {
                  Navigator.pop(c);
                  final url = buildCampusShareUrl(
                    {
                      'share': 'building',
                      'id': bid,
                    },
                    api.resolvedOrigin,
                  );
                  showShareQrModal(
                    context: context,
                    darkMode: widget.darkMode,
                    title: safeStr(liveB['name']),
                    subtitle: '${safeStr(liveB['kind'])} · 共 ${safeInt(liveB['floors'])} 层',
                    url: url,
                    onNotice: message,
                  );
                },
              ),
              GlassButton(
                text: '设为导航终点',
                icon: Icons.alt_route_rounded,
                onPressed: () {
                  Navigator.pop(c);
                  setState(() {
                    if (routeA == bid) {
                      final fallback = buildings.firstWhere(
                        (x) => safeStr(x['id']) != bid,
                        orElse: () => liveB,
                      );
                      routeA = safeStr(fallback['id']);
                    }
                    routeB = bid;
                    _revalidateNavigation();
                  });
                  if (!navOpen) toggleNavPopover();
                },
              ),
              if (admin) ...[
                GlassButton(
                  text: '编辑建筑',
                  onPressed: () {
                    Navigator.pop(c);
                    editBuilding(liveB);
                  },
                ),
                GlassButton(
                  text: '删除建筑',
                  onPressed: () async {
                    Navigator.pop(c);
                    String detail = '确定删除「${safeStr(liveB['name'])}」吗？';
                    bool blocked = false;
                    try {
                      final prev = await api.send(ApiPaths.adminBuildingDelete, {
                        'id': bid,
                        'previewOnly': true,
                      });
                      final blockers = (prev['blockers'] as List? ?? const [])
                          .map((e) => e.toString())
                          .toList();
                      final imp = prev['impacts'] is Map ? prev['impacts'] as Map : const {};
                      if (blockers.isNotEmpty) {
                        blocked = true;
                        detail = '无法删除「${safeStr(liveB['name'])}」：${blockers.join('；')}。';
                      } else {
                        detail =
                            '删除影响预览：关联历史报修 ${imp['totalRepairs'] ?? 0} 条、疏散预案 ${imp['evacuationPlans'] ?? 0} 份将同步清理。\n确定永久删除「${safeStr(liveB['name'])}」吗？';
                      }
                    } catch (_) {}
                    if (blocked) {
                      message(detail);
                      return;
                    }
                    if (await confirmAction(
                      title: '确认删除建筑（影响预览）',
                      body: detail,
                      confirmText: '确认删除',
                    )) {
                      if (await submit(ApiPaths.adminBuildingDelete, {'id': bid})) {
                        if (!mounted) return;
                        setState(() {
                          if (selected == bid) selected = '';
                          // 删除成功但随后的刷新失败时，列表里不能还留着它
                          final cur = data;
                          if (cur != null && _buildingById.containsKey(bid)) {
                            final next = Map<String, dynamic>.from(cur);
                            next['buildings'] = [
                              for (final x in rows('buildings'))
                                if (safeStr(x['id']) != bid) x,
                            ];
                            data = next;
                            _rebuildDataIndexes(next);
                          }
                        });
                        message('建筑已删除');
                      }
                    }
                  },
                ),
              ],
              if (admin || safeStr(liveB['kind']) == '教学')
                GlassButton(
                  primary: true,
                  text: '查看教室',
                  onPressed: () {
                    Navigator.pop(c);
                    resetRoomFilters(building: bid, query: '', finder: false);
                    go(3);
                  },
                ),
            ],
          );
        },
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
