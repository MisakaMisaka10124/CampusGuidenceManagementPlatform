/// 前端网络统一配置：后端「主机位」（协议 / 主机 / 端口 / 子路径）与「网络位」（接口前缀与全部接口路径）。
///
/// 更换服务器地址或调整后端路由时只改本文件；业务代码一律通过 [ApiPaths] 引用接口，
/// 禁止在页面里手写 `'admin/xxx'` 之类的字符串。后端对应的路由表位于 `backend/ApiRoutes.cs`，
/// 两边的路径必须保持一致。
library;

/// 主机位：后端服务所在的协议、主机与端口。
class ApiHost {
  ApiHost._();

  /// 构建期显式指定的后端地址，可带子路径：
  /// `--dart-define=CAMPUS_API=https://campus.example.edu` 或 `https://example.edu/campus`。
  /// Web 端留空时使用当前页面同源地址；原生 staging / prod 构建必须显式配置。
  static const String override = String.fromEnvironment('CAMPUS_API');

  /// 本地开发时后端监听的协议与端口（与 `backend/ApiRoutes.cs` 中 `NetworkConfig.DefaultPort` 一致）。
  static const String devScheme = 'http';
  static const int devPort = 5180;

  /// iOS 模拟器 / 桌面端访问宿主机后端使用的回环主机。
  static const String devLoopbackHost = '127.0.0.1';

  /// Android 模拟器访问宿主机回环地址使用的特殊主机。
  static const String androidEmulatorHost = '10.0.2.2';

  /// 真机联调时可通过 `--dart-define=CAMPUS_DEV_HOST=192.168.x.x` 指定局域网内开发机地址。
  static const String devHostOverride = String.fromEnvironment('CAMPUS_DEV_HOST');

  static String devOrigin({required bool android}) {
    final host = devHostOverride.isNotEmpty
        ? devHostOverride
        : (android ? androidEmulatorHost : devLoopbackHost);
    return '$devScheme://$host:$devPort';
  }

  /// 原生端三维场景本地资产服务的回环主机；必须与 Android `MainActivity.kt`、
  /// iOS `AppDelegate.swift` 中的回环白名单保持一致。
  static const String sceneLoopbackHost = '127.0.0.1';

  /// 单个请求的超时时间。
  static const Duration requestTimeout = Duration(seconds: 20);

  /// 大文件（导入 / 导出 / 备份）请求的超时时间。
  static const Duration longRequestTimeout = Duration(seconds: 90);

  /// 原生端直连授时使用的 NTP 服务器与端口（后端对应 `NetworkConfig.NtpServers`）。
  static const List<String> ntpServers = [
    'ntp.ntsc.ac.cn',
    'ntp.aliyun.com',
    'ntp.tencent.com',
    'time.apple.com',
    'pool.ntp.org',
  ];
  static const int ntpPort = 123;
}

/// 网络位：接口前缀与全部接口路径（相对于 `主机位 + /prefix/`）。
class ApiPaths {
  ApiPaths._();

  static const String prefix = 'api';

  // 公开 / 会话
  static const String time = 'time';
  static const String session = 'session';
  static const String captcha = 'captcha';
  static const String login = 'login';
  static const String register = 'register';
  static const String logout = 'logout';
  static const String password = 'password';
  static const String profile = 'profile';
  static const String state = 'state';
  static const String weather = 'weather';
  static const String ssoStatus = 'sso/status';

  // 登录用户业务
  static const String timetableIcs = 'timetable/ics';
  static const String teacherMyClasses = 'teacher/my-classes';
  static const String book = 'book';
  static const String bookUpdate = 'book/update';
  static const String bookCancel = 'book/cancel';
  static const String bookTemplate = 'book/template';
  static const String waitlist = 'waitlist';
  static const String waitlistConfirm = 'waitlist/confirm';
  static const String waitlistCancel = 'waitlist/cancel';
  static const String repair = 'repair';
  static const String repairAction = 'repair/action';
  static const String repairRate = 'repair/rate';
  static const String notificationList = 'notification/list';
  static const String notificationRead = 'notification/read';
  static const String notificationPreference = 'notification/preference';
  static const String announce = 'announce';
  static const String announceAction = 'announce/action';
  static const String announceUpdate = 'announce/update';
  static const String announceDelete = 'announce/delete';
  static const String evacuationPlan = 'evacuation/plan';
  static const String evacuationDelete = 'evacuation/delete';

  // 智能问答（只读）
  static const String aiQuery = 'ai/query';
  static const String aiRecommendRooms = 'ai/recommend-rooms';
  static const String aiCourseConflicts = 'ai/course-conflicts';
  static const String aiInsights = 'ai/insights';

  // 管理
  static const String adminTimeCalibrate = 'admin/time/calibrate';
  static const String adminSemester = 'admin/semester';
  static const String adminCalendar = 'admin/calendar';
  static const String adminCalendarDelete = 'admin/calendar/delete';
  static const String adminUser = 'admin/user';
  static const String adminUserProfile = 'admin/user/profile';
  static const String adminUserDelete = 'admin/user/delete';
  static const String adminUserResetPassword = 'admin/user/reset-password';
  static const String adminUserPermissions = 'admin/user/permissions';
  static const String adminUserStatus = 'admin/user/status';
  static const String adminStudentRoster = 'admin/student-roster';
  static const String adminPendingAction = 'admin/pending-action';
  static const String adminRole = 'admin/role';
  static const String adminImportUsers = 'admin/import-users';
  static String adminImportUsersExport(String token) =>
      'admin/import-users/export/${Uri.encodeComponent(token)}';
  static const String adminDepartment = 'admin/department';
  static const String adminClass = 'admin/class';
  static const String adminClassDelete = 'admin/class/delete';
  static const String adminBuilding = 'admin/building';
  static const String adminBuildingDelete = 'admin/building/delete';
  static const String adminRoom = 'admin/room';
  static const String adminRoomDelete = 'admin/room/delete';
  static const String adminCourse = 'admin/course';
  static const String adminCourseDelete = 'admin/course/delete';
  static const String adminImport = 'admin/import';
  static const String adminBooking = 'admin/booking';
  static const String adminBookingBatch = 'admin/booking/batch';
  static const String adminRepair = 'admin/repair';
  static const String repairPhoto = 'repair/photo';
  static const String adminAnalytics = 'admin/analytics';
  static const String adminAnalyticsExport = 'admin/analytics/export';
  static const String adminAudit = 'admin/audit';
  static const String adminBackups = 'admin/backups';
  static const String adminBackup = 'admin/backup';
  static String adminBackupDownload(String name) =>
      'admin/backup/download/${Uri.encodeComponent(name)}';
  static const String adminBackupRestore = 'admin/backup/restore';
  static const String adminArchives = 'admin/archives';
  static const String adminSemesterArchive = 'admin/semester/archive';
  static const String adminApiKeys = 'admin/api-keys';
  static const String adminApiKey = 'admin/api-key';
  static const String adminApiKeyDelete = 'admin/api-key/delete';
  static const String adminConfig = 'admin/config';

  /// 强制改密期间仍允许调用的接口（与后端 `ApiRoutes.PasswordGateExempt` 一致）。
  static const Set<String> passwordGateExempt = {
    password,
    logout,
    login,
    register,
    session,
    state,
    time,
    captcha,
    weather,
    ssoStatus,
  };

  /// 注册待审核（Status=pending）期间允许调用的接口（与后端 `ApiRoutes.PendingAccountExempt` 一致）。
  static const Set<String> pendingAccountExempt = {
    logout,
    login,
    register,
    session,
    state,
    time,
    captcha,
    weather,
    ssoStatus,
  };
}
