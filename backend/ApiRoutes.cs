// 后端网络统一配置：「主机位」（监听地址、端口、外部服务主机）与「网络位」（接口前缀与全部路由）。
// 更换端口 / 外部服务 / 路由时只改本文件；前端对应的接口表位于 frontend/lib/api_config.dart，两边路径必须一致。

using System.Net;
using System.Net.Sockets;

/// 主机位：服务监听地址与依赖的外部主机。
static class NetworkConfig {
    /// 未通过 --urls / ASPNETCORE_URLS / CAMPUS_URLS 指定时使用的默认监听地址。
    public const string DefaultScheme = "http";
    public const string DefaultHost = "localhost";
    public const int DefaultPort = 5180;
    public static string DefaultListenUrl => $"{DefaultScheme}://{DefaultHost}:{DefaultPort}";

    /// 可选环境变量：以逗号或分号分隔的监听地址，例如 `http://0.0.0.0:5180`。
    public const string ListenUrlsEnv = "CAMPUS_URLS";

    /// Development 环境未配置 CAMPUS_CORS_ORIGINS 时自动放行的本机前端主机。
    public static readonly string[] DevCorsHosts = ["localhost", "127.0.0.1"];

    /// NTPv4 授时服务器（UDP）。
    public const int NtpPort = 123;
    public static readonly string[] NtpServers = [
        "ntp.ntsc.ac.cn",
        "ntp.aliyun.com",
        "ntp.tencent.com",
        "time.apple.com",
        "pool.ntp.org"
    ];

    /// UDP 123 被拦截时使用 HTTPS Date 响应头回退授时的站点。
    public static readonly string[] HttpDateFallbacks = [
        "https://www.aliyun.com",
        "https://www.baidu.com"
    ];

    /// Open-Meteo 天气接口与默认校园坐标（哈尔滨）。优先级：管理员在运营规则里配置的坐标 > CAMPUS_WEATHER_LAT / CAMPUS_WEATHER_LON > 默认值。
    public const string WeatherApiBase = "https://api.open-meteo.com/v1/forecast";
    public const double DefaultWeatherLat = 45.757;
    public const double DefaultWeatherLon = 126.642;
    public const string DefaultWeatherCity = "哈尔滨";

    /// 后端同源托管的 Flutter Web 构建产物（相对 ContentRoot）。
    public const string FrontendBuildRelativePath = "../frontend/build/web";

    /// 出站调用外部服务（LLM）时禁止访问的地址：回环、内网、链路本地、CGNAT、组播、保留段与 NAT64。
    public static bool IsPrivateAddress(IPAddress ip) {
        if (IPAddress.IsLoopback(ip)) return true;
        if (ip.IsIPv4MappedToIPv6) ip = ip.MapToIPv4();
        if (ip.AddressFamily == AddressFamily.InterNetworkV6) {
            var v6 = ip.GetAddressBytes();
            // 64:ff9b::/96 与 64:ff9b:1::/48 会被 NAT64 网关转成内嵌的 IPv4 地址
            bool nat64 = v6[0] == 0x00 && v6[1] == 0x64 && v6[2] == 0xff && v6[3] == 0x9b;
            return ip.IsIPv6LinkLocal || ip.IsIPv6SiteLocal || ip.IsIPv6UniqueLocal || ip.IsIPv6Multicast
                || ip.Equals(IPAddress.IPv6Any) || nat64;
        }
        var b = ip.GetAddressBytes();
        return b[0] == 10
            || b[0] == 127
            || b[0] == 0
            || b[0] >= 224
            || (b[0] == 169 && b[1] == 254)
            || (b[0] == 172 && b[1] is >= 16 and <= 31)
            || (b[0] == 192 && b[1] == 168)
            || (b[0] == 192 && b[1] == 0 && b[2] is 0 or 2)
            || (b[0] == 198 && b[1] == 51 && b[2] == 100)
            || (b[0] == 203 && b[1] == 0 && b[2] == 113)
            || (b[0] == 100 && b[1] is >= 64 and <= 127);
    }

    /// SocketsHttpHandler.ConnectCallback：跳过内网地址，优先 IPv4。
    /// 单个地址最多等 3 秒，避免服务器上 IPv6 不通时把整次天气请求拖到超时。
    public static async ValueTask<Stream> ConnectPublicOnlyAsync(SocketsHttpConnectionContext ctx, CancellationToken ct) {
        var addresses = await Dns.GetHostAddressesAsync(ctx.DnsEndPoint.Host, ct);
        var usable = addresses
            .Where(a => !IsPrivateAddress(a))
            .OrderBy(a => a.AddressFamily == AddressFamily.InterNetwork ? 0 : 1)
            .ToArray();
        if (usable.Length == 0) {
            throw new HttpRequestException($"拒绝连接内网或本机地址：{ctx.DnsEndPoint.Host}");
        }
        Exception? last = null;
        foreach (var address in usable) {
            var socket = new Socket(address.AddressFamily, SocketType.Stream, ProtocolType.Tcp) { NoDelay = true };
            try {
                using var attempt = CancellationTokenSource.CreateLinkedTokenSource(ct);
                attempt.CancelAfter(TimeSpan.FromSeconds(3));
                await socket.ConnectAsync(new IPEndPoint(address, ctx.DnsEndPoint.Port), attempt.Token);
                return new NetworkStream(socket, ownsSocket: true);
            } catch (Exception ex) when (ex is SocketException or IOException or OperationCanceledException) {
                socket.Dispose();
                if (ct.IsCancellationRequested) throw;
                last = ex;
            } catch {
                socket.Dispose();
                throw;
            }
        }
        throw new HttpRequestException($"无法连接 {ctx.DnsEndPoint.Host} 的任何公网地址", last);
    }

    public static string[] ResolveListenUrls(string? configuredUrls) {
        if (!string.IsNullOrWhiteSpace(configuredUrls)) return [];
        var raw = Environment.GetEnvironmentVariable(ListenUrlsEnv);
        var urls = (raw ?? "").Split([',', ';'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        return urls.Length > 0 ? urls : [DefaultListenUrl];
    }
}

/// 网络位：全部 HTTP 接口路由。
static class ApiRoutes {
    public const string Prefix = "/api";

    // 公开 / 会话
    public const string Time = Prefix + "/time";
    public const string Session = Prefix + "/session";
    public const string Captcha = Prefix + "/captcha";
    public const string Login = Prefix + "/login";
    public const string Register = Prefix + "/register";
    public const string Password = Prefix + "/password";
    public const string Profile = Prefix + "/profile";
    public const string Logout = Prefix + "/logout";
    public const string State = Prefix + "/state";
    public const string Weather = Prefix + "/weather";
    public const string OpenSyncSnapshot = Prefix + "/open/sync/snapshot";
    public const string SsoStatus = Prefix + "/sso/status";
    public const string SsoCallback = Prefix + "/sso/callback";

    // 登录用户业务
    public const string TimetableIcs = Prefix + "/timetable/ics";
    public const string TeacherMyClasses = Prefix + "/teacher/my-classes";
    public const string Book = Prefix + "/book";
    public const string BookUpdate = Prefix + "/book/update";
    public const string BookCancel = Prefix + "/book/cancel";
    public const string BookTemplate = Prefix + "/book/template";
    public const string Waitlist = Prefix + "/waitlist";
    public const string WaitlistConfirm = Prefix + "/waitlist/confirm";
    public const string WaitlistCancel = Prefix + "/waitlist/cancel";
    public const string Repair = Prefix + "/repair";
    public const string RepairAction = Prefix + "/repair/action";
    public const string RepairRate = Prefix + "/repair/rate";
    public const string RepairPhoto = Prefix + "/repair/photo";
    public const string Announce = Prefix + "/announce";
    public const string AnnounceAction = Prefix + "/announce/action";
    public const string AnnounceUpdate = Prefix + "/announce/update";
    public const string AnnounceDelete = Prefix + "/announce/delete";
    public const string EvacuationPlan = Prefix + "/evacuation/plan";
    public const string EvacuationDelete = Prefix + "/evacuation/delete";
    public const string NotificationList = Prefix + "/notification/list";
    public const string NotificationRead = Prefix + "/notification/read";
    public const string NotificationPreference = Prefix + "/notification/preference";

    // 智能问答（只读）
    public const string AiQuery = Prefix + "/ai/query";
    public const string AiRecommendRooms = Prefix + "/ai/recommend-rooms";
    public const string AiCourseConflicts = Prefix + "/ai/course-conflicts";
    public const string AiInsights = Prefix + "/ai/insights";

    // 管理（均为完整路径）
    public const string Admin = Prefix + "/admin";
    public const string AdminTimeCalibrate = Admin + "/time/calibrate";
    public const string AdminSemester = Admin + "/semester";
    public const string AdminCalendar = Admin + "/calendar";
    public const string AdminCalendarDelete = Admin + "/calendar/delete";
    public const string AdminUser = Admin + "/user";
    public const string AdminUserProfile = Admin + "/user/profile";
    public const string AdminUserResetPassword = Admin + "/user/reset-password";
    public const string AdminUserDelete = Admin + "/user/delete";
    public const string AdminUserPermissions = Admin + "/user/permissions";
    public const string AdminUserStatus = Admin + "/user/status";
    public const string AdminStudentRoster = Admin + "/student-roster";
    public const string AdminPendingAction = Admin + "/pending-action";
    public const string AdminRole = Admin + "/role";
    public const string AdminImportUsers = Admin + "/import-users";
    public const string AdminImportUsersExport = Admin + "/import-users/export/{token}";
    public const string AdminDepartment = Admin + "/department";
    public const string AdminClass = Admin + "/class";
    public const string AdminClassDelete = Admin + "/class/delete";
    public const string AdminBooking = Admin + "/booking";
    public const string AdminBookingBatch = Admin + "/booking/batch";
    public const string AdminRepair = Admin + "/repair";
    public const string AdminBuilding = Admin + "/building";
    public const string AdminBuildingDelete = Admin + "/building/delete";
    public const string AdminRoom = Admin + "/room";
    public const string AdminRoomDelete = Admin + "/room/delete";
    public const string AdminCourse = Admin + "/course";
    public const string AdminCourseDelete = Admin + "/course/delete";
    public const string AdminImport = Admin + "/import";
    public const string AdminAnalytics = Admin + "/analytics";
    public const string AdminAnalyticsExport = Admin + "/analytics/export";
    public const string AdminAudit = Admin + "/audit";
    public const string AdminBackups = Admin + "/backups";
    public const string AdminBackup = Admin + "/backup";
    public const string AdminBackupDownload = Admin + "/backup/download/{name}";
    public const string AdminBackupRestore = Admin + "/backup/restore";
    public const string AdminArchives = Admin + "/archives";
    public const string AdminSemesterArchive = Admin + "/semester/archive";
    public const string AdminApiKeys = Admin + "/api-keys";
    public const string AdminApiKey = Admin + "/api-key";
    public const string AdminApiKeyDelete = Admin + "/api-key/delete";
    public const string AdminConfig = Admin + "/config";

    /// 强制改密期间仍允许调用的接口（与前端 ApiPaths.passwordGateExempt 一致），其余任何方法一律拦截。
    public static readonly string[] PasswordGateExempt = [Password, Logout, Login, Register, Session, State, Time, Captcha, Weather, SsoStatus];

    /// 注册待核验（Status=pending）账号允许调用的接口（仅可查看审核状态与退出登录，不可调用任何业务读写接口）。
    public static readonly string[] PendingAccountExempt = [Logout, Login, Register, Session, State, Time, Captcha, Weather, SsoStatus];
}
