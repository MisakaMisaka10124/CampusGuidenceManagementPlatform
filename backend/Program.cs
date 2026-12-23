using System.Collections.Concurrent;
using System.Globalization;
using System.Security.Claims;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Xml.Linq;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.Cookies;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.AspNetCore.DataProtection.KeyManagement;
using Microsoft.AspNetCore.DataProtection.Repositories;
using Microsoft.AspNetCore.Http.Json;
using Microsoft.Extensions.FileProviders;

var rawAdminEnv = Environment.GetEnvironmentVariable("CAMPUS_ADMIN_PASSWORD");
if (rawAdminEnv != null && (string.IsNullOrWhiteSpace(rawAdminEnv) || rawAdminEnv.Length < 8)) {
    throw new InvalidOperationException("环境变量 CAMPUS_ADMIN_PASSWORD 不能为空且长度须至少为 8 位。");
}

var builder = WebApplication.CreateBuilder(args);
var directory = Path.GetFullPath(Environment.GetEnvironmentVariable("CAMPUS_DATA") ?? "data");
Directory.CreateDirectory(directory);

// HTTPS / Cookie Secure switch: enabled automatically in Production unless CAMPUS_ALLOW_HTTP=true, or explicitly via CAMPUS_REQUIRE_HTTPS=true
bool allowHttp = string.Equals(Environment.GetEnvironmentVariable("CAMPUS_ALLOW_HTTP"), "true", StringComparison.OrdinalIgnoreCase);
bool requireHttps = string.Equals(Environment.GetEnvironmentVariable("CAMPUS_REQUIRE_HTTPS"), "true", StringComparison.OrdinalIgnoreCase)
    || (builder.Environment.IsProduction() && !allowHttp);

builder.Services.AddDataProtection()
    .AddKeyManagementOptions(o => o.XmlRepository = new CampusKeyRepository(Path.Combine(directory, "keys")));

var db = new Store(directory, builder.Configuration);

// Optional CORS whitelist for separated frontend development (`flutter run -d chrome`) or configured origins
var corsOrigins = (Environment.GetEnvironmentVariable("CAMPUS_CORS_ORIGINS") ?? "")
    .Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
builder.Services.AddCors(options => {
    options.AddPolicy("campus_cors", policy => {
        if (corsOrigins.Length > 0) {
            policy.WithOrigins(corsOrigins).AllowAnyHeader().AllowAnyMethod().AllowCredentials();
        } else if (builder.Environment.IsDevelopment()) {
            policy.SetIsOriginAllowed(origin => {
                if (!Uri.TryCreate(origin, UriKind.Absolute, out var uri)) return false;
                return uri.Host is "localhost" or "127.0.0.1";
            }).AllowAnyHeader().AllowAnyMethod().AllowCredentials();
        }
    });
});

builder.Services.AddAuthentication("campus").AddCookie("campus", o => {
    o.Cookie.Name = "campus.session";
    o.Cookie.SameSite = SameSiteMode.Lax;
    o.Cookie.HttpOnly = true;
    o.Cookie.SecurePolicy = requireHttps ? CookieSecurePolicy.Always : CookieSecurePolicy.SameAsRequest;
    o.ExpireTimeSpan = TimeSpan.FromDays(7);
    o.SlidingExpiration = true;
    o.Events.OnValidatePrincipal = c => {
        var name = c.Principal?.Identity?.Name;
        var svClaim = c.Principal?.FindFirst("sv")?.Value;
        if (string.IsNullOrEmpty(name) || string.IsNullOrEmpty(svClaim)) {
            c.RejectPrincipal();
            return Task.CompletedTask;
        }
        var u = db.Read(s => s.FindUser(name));
        if (u == null || u.SessionVersion.ToString(CultureInfo.InvariantCulture) != svClaim || u.Role == "disabled") {
            c.RejectPrincipal();
            return Task.CompletedTask;
        }
        if (c.Principal?.IsInRole(u.Role) != true) {
            c.ReplacePrincipal(AuthHelper.BuildPrincipal(u));
            c.ShouldRenew = true;
        }
        return Task.CompletedTask;
    };
    o.Events.OnRedirectToLogin = c => { c.Response.StatusCode = 401; return Task.CompletedTask; };
    o.Events.OnRedirectToAccessDenied = c => { c.Response.StatusCode = 403; return Task.CompletedTask; };
});
builder.Services.AddAuthorization();
builder.Services.Configure<RouteHandlerOptions>(o => o.ThrowOnBadRequest = true);

var app = builder.Build();
app.Lifetime.ApplicationStopped.Register(db.Dispose);

if (requireHttps) {
    app.UseHsts();
    app.UseHttpsRedirection();
}

// Security headers & unified JSON error handling middleware
app.Use(async (c, next) => {
    c.Response.Headers["X-Content-Type-Options"] = "nosniff";
    c.Response.Headers["X-Frame-Options"] = "SAMEORIGIN";
    c.Response.Headers["Referrer-Policy"] = "strict-origin-when-cross-origin";
    c.Response.Headers["Content-Security-Policy"] = "frame-ancestors 'self'";

    if (c.Request.Path.StartsWithSegments("/api")) {
        c.Response.Headers.CacheControl = "no-store";
        if (c.Request.Method == "POST" && !c.Request.HasJsonContentType()) {
            c.Response.StatusCode = 415;
            await c.Response.WriteAsJsonAsync(new { error = "请求头 Content-Type 须为 application/json" });
            return;
        }
    }
    try {
        await next();
    } catch (ConflictDataException e) {
        if (!c.Response.HasStarted) {
            c.Response.StatusCode = 409;
            await c.Response.WriteAsJsonAsync(new { error = e.Message });
        }
    } catch (InvalidDataException e) {
        if (!c.Response.HasStarted) {
            c.Response.StatusCode = 400;
            await c.Response.WriteAsJsonAsync(new { error = e.Message });
        }
    } catch (BadHttpRequestException) {
        if (!c.Response.HasStarted) {
            c.Response.StatusCode = 400;
            await c.Response.WriteAsJsonAsync(new { error = "请求体 JSON 格式无效或缺少必要参数" });
        }
    } catch (JsonException) {
        if (!c.Response.HasStarted) {
            c.Response.StatusCode = 400;
            await c.Response.WriteAsJsonAsync(new { error = "JSON 数据格式解析失败" });
        }
    } catch (Exception ex) {
        Console.Error.WriteLine($"[异常] {c.Request.Method} {c.Request.Path}: {ex.Message}");
        if (!c.Response.HasStarted) {
            c.Response.StatusCode = 500;
            await c.Response.WriteAsJsonAsync(new { error = "服务器处理请求时发生错误，请稍后重试" });
        }
    }
});

app.UseCors("campus_cors");
app.UseAuthentication();
app.UseAuthorization();

// Enforce first-login password change before any authenticated write operation except /api/password and /api/logout
app.Use(async (c, next) => {
    if (c.Request.Method == "POST"
        && c.Request.Path.StartsWithSegments("/api")
        && !c.Request.Path.Equals("/api/password", StringComparison.OrdinalIgnoreCase)
        && !c.Request.Path.Equals("/api/logout", StringComparison.OrdinalIgnoreCase)
        && !c.Request.Path.Equals("/api/login", StringComparison.OrdinalIgnoreCase)
        && !c.Request.Path.Equals("/api/register", StringComparison.OrdinalIgnoreCase)
        && c.User.Identity?.IsAuthenticated == true) {
        var mustChange = db.Read(s => s.FindUser(c.User.Identity.Name)?.MustChangePassword == 1);
        if (mustChange) {
            c.Response.StatusCode = 403;
            await c.Response.WriteAsJsonAsync(new { error = "当前账号使用初始或临时密码，请先修改密码后再执行操作", mustChangePassword = true });
            return;
        }
    }
    await next();
});

app.MapGet("/api/captcha", (HttpContext c) => {
    var ip = AuthHelper.ClientIp(c);
    if (!RateGuard.Allow($"captcha:ip:{ip}", maxCount: 20, windowSeconds: 60)) {
        return Results.Json(new { error = "验证码获取过于频繁，请稍后再试" }, statusCode: 429);
    }
    var cid = AuthHelper.EnsureClientCookie(c, requireHttps);
    var purpose = AuthHelper.NormalizePurpose(c.Request.Query["purpose"]);
    var replaceId = c.Request.Query["replace"].ToString();
    var (id, bmpBase64) = CaptchaBank.Issue(ip, cid, purpose, replaceId);
    return Results.Ok(new { id, image = bmpBase64, purpose });
});

app.MapPost("/api/login", async (Credentials f, HttpContext c) => {
    var ip = AuthHelper.ClientIp(c);
    var accKey = (f.Name ?? "").Trim().ToLowerInvariant();
    if (!RateGuard.Allow($"login:ip:{ip}", maxCount: 10, windowSeconds: 60)
        || (accKey.Length > 0 && !RateGuard.Allow($"login:acc:{accKey}", maxCount: 6, windowSeconds: 60))) {
        return Results.Json(new { error = "登录尝试过于频繁，请 1 分钟后再试" }, statusCode: 429);
    }
    var cid = AuthHelper.ReadClientCookie(c);
    if (!CaptchaBank.VerifyAndConsume(f.CaptchaId, f.CaptchaCode, ip, cid, "login")) {
        return Results.Json(new { error = "图形验证码错误、已过期或用途不匹配，请刷新重试" }, statusCode: 400);
    }
    var u = db.Read(s => s.FindUser(f.Name));
    // Always execute constant-time PBKDF2 outside DB lock to prevent username enumeration & lock contention
    bool verified = u != null
        ? (u.Role != "disabled" && u.Verify(f.Password ?? ""))
        : Account.Dummy.Verify(f.Password ?? "");
    if (!verified || u == null) {
        return Results.Json(new { error = "账号或密码有误" }, statusCode: 401);
    }
    await AuthHelper.SignIn(c, u);
    return Results.Ok(new { mustChangePassword = u.MustChangePassword == 1 });
});

app.MapPost("/api/register", async (RegisterInput f, HttpContext c) => {
    var ip = AuthHelper.ClientIp(c);
    if (!RateGuard.Allow($"reg:ip:{ip}", maxCount: 8, windowSeconds: 60)) {
        return Results.Json(new { error = "注册请求过于频繁，请稍后再试" }, statusCode: 429);
    }
    var cid = AuthHelper.ReadClientCookie(c);
    if (!CaptchaBank.VerifyAndConsume(f.CaptchaId, f.CaptchaCode, ip, cid, "register")) {
        return Results.Json(new { error = "图形验证码错误、已过期或用途不匹配，请刷新重试" }, statusCode: 400);
    }
    // Self-registration strictly permits student role only (P0.2 / S2)
    var role = string.IsNullOrWhiteSpace(f.Role) ? "student" : f.Role.Trim();
    Store.Check(role == "student", "自助注册仅开放学生账号，教师账号请由管理员创建开通");
    var userName = (f.Name ?? "").Trim();
    var pwd = f.Password ?? "";
    Store.Check(userName.Length is >= 2 and <= 32, "登录账号需 2 至 32 个字符");
    Store.Check(pwd.Length is >= 8 and <= 128, "登录密码需 8 至 128 位");
    Store.Text(f.RealName, max: 64, label: "真实姓名");
    var code = (f.Code ?? "").Trim();
    Store.Check(code.Length is >= 2 and <= 64, "请填写 2 至 64 位有效学号");
    var phone = (f.Phone ?? "").Trim();
    Store.Check(phone.Length is >= 7 and <= 20, "请填写有效的手机号");

    // Derive PBKDF2 hash outside DB lock
    var created = Account.Create(userName, pwd, "student", f.RealName.Trim(), code, (f.ClassId ?? "").Trim(), phone);

    Account? registered = null;
    db.Change(s => {
        Store.Check(s.FindUser(userName) == null, "该登录账号或学号已被注册");
        Store.Check(!s.Users.Any(u => string.Equals(u.Code, code, StringComparison.OrdinalIgnoreCase)), "该登录账号或学号已被注册");
        Store.Check(s.Classes.Any(cl => cl.Id == created.ClassId), "请选择有效的所属班级");
        s.Users.Add(created);
        s.TryNotifyUser(created.Name, "system", "欢迎加入校园图景", $"您的学生账号已开通并关联班级 {s.ClassLabel(created.ClassId)}，课表与预约状态变化将实时推送至右上角通知中心。", "timetable", created.ClassId);
        registered = created;
    });

    await AuthHelper.SignIn(c, registered!);
    return Results.Ok();
});

app.MapPost("/api/password", async (PasswordChange f, HttpContext c) => {
    var ip = AuthHelper.ClientIp(c);
    var userName = c.User.Identity?.Name ?? "";
    if (!RateGuard.Allow($"pwd:ip:{ip}", maxCount: 8, windowSeconds: 60)
        || !RateGuard.Allow($"pwd:acc:{userName.ToLowerInvariant()}", maxCount: 6, windowSeconds: 60)) {
        return Results.Json(new { error = "修改密码尝试过于频繁，请稍后再试" }, statusCode: 429);
    }
    var oldPwd = f.OldPassword ?? "";
    var newPwd = f.NewPassword ?? "";
    Store.Check(newPwd.Length is >= 8 and <= 128, "新密码需 8 至 128 位");
    Store.Check(newPwd != oldPwd, "新密码不能与原密码相同");

    var current = db.Read(s => s.FindUser(userName));
    Store.Check(current != null, "账号不存在");
    Store.Check(current!.Verify(oldPwd), "原密码不正确");

    var nextVersion = current.SessionVersion + 1;
    var rehashed = Account.Create(
        current.Name, newPwd, current.Role, current.RealName,
        current.Code, current.ClassId, current.Phone,
        sessionVersion: nextVersion, mustChangePassword: 0);

    Account? updated = null;
    db.Change(s => {
        var i = s.Users.FindIndex(u => string.Equals(u.Name, current.Name, StringComparison.OrdinalIgnoreCase));
        Store.Check(i >= 0, "账号不存在");
        updated = rehashed with { SessionVersion = s.Users[i].SessionVersion + 1 };
        s.Users[i] = updated;
    });

    // Re-issue cookie with incremented SessionVersion for this client; all older cookies immediately fail with 401
    await AuthHelper.SignIn(c, updated!);
    return Results.Ok();
}).RequireAuthorization();

app.MapPost("/api/profile", (ProfileInput f, HttpContext c) => db.Change(s => {
    var i = s.Users.FindIndex(u => string.Equals(u.Name, c.User.Identity?.Name, StringComparison.OrdinalIgnoreCase));
    Store.Check(i >= 0, "账号不存在");
    var phone = (f.Phone ?? "").Trim();
    Store.Check(phone.Length == 0 || phone.Length is >= 7 and <= 20, "手机号格式无效");
    var real = string.IsNullOrWhiteSpace(f.RealName) ? s.Users[i].RealName : f.RealName.Trim();
    Store.Text(real, max: 64, label: "姓名");
    s.Users[i] = s.Users[i] with { RealName = real, Phone = phone };
    // Keep denormalized fallback Teacher label synced while TeacherId remains the relational source of truth
    var uid = s.Users[i].Name;
    for (int k = 0; k < s.Courses.Count; k++) {
        if (string.Equals(s.Courses[k].TeacherId, uid, StringComparison.OrdinalIgnoreCase)) {
            s.Courses[k] = s.Courses[k] with { Teacher = real };
        }
    }
})).RequireAuthorization();

app.MapPost("/api/logout", async (HttpContext c) => {
    var name = c.User.Identity?.Name;
    if (!string.IsNullOrEmpty(name)) {
        // Increment SessionVersion so any copied session cookie is immediately invalidated server-side
        db.Change(s => {
            var i = s.Users.FindIndex(u => string.Equals(u.Name, name, StringComparison.OrdinalIgnoreCase));
            if (i >= 0) s.Users[i] = s.Users[i] with { SessionVersion = s.Users[i].SessionVersion + 1 };
        }, bumpVersion: false);
    }
    await c.SignOutAsync("campus");
    return Results.Ok();
});

app.MapGet("/api/state", (HttpContext c) => db.Read(s => {
    var now = CampusClock.Now;
    var u = s.FindUser(c.User.Identity?.Name);
    var isAdmin = u?.Role == "admin";
    var isTeacher = u?.Role == "teacher";
    var teacherNames = s.Users
        .Where(x => x.Role == "teacher")
        .ToDictionary(x => x.Name, x => string.IsNullOrWhiteSpace(x.RealName) ? x.Name : x.RealName, StringComparer.OrdinalIgnoreCase);

    var courses = s.Courses.Select(x => new {
        x.Id,
        x.Room,
        x.Day,
        x.Start,
        x.End,
        x.Name,
        x.ClassId,
        x.TeacherId,
        Teacher = (!string.IsNullOrEmpty(x.TeacherId) && teacherNames.TryGetValue(x.TeacherId, out var tName))
            ? tName
            : x.Teacher
    }).ToArray();

    var teachers = s.Users
        .Where(x => x.Role == "teacher")
        .Select(x => new {
            id = x.Name,
            name = string.IsNullOrWhiteSpace(x.RealName) ? x.Name : x.RealName,
            code = x.Code
        }).ToArray();

    var bookingsView = s.Bookings
        .Where(b => isAdmin || string.Equals(b.Owner, u?.Name, StringComparison.OrdinalIgnoreCase))
        .Select(b => new {
            b.Id,
            b.Room,
            b.Date,
            b.Start,
            b.End,
            b.Purpose,
            b.Owner,
            Status = s.EffectiveBookingStatus(b, now),
            b.Created
        }).ToArray();

    var activeBusy = s.Bookings
        .Where(b => s.IsBookingOccupying(b, now))
        .Select(b => new {
            b.Room,
            b.Date,
            b.Start,
            b.End,
            Status = s.EffectiveBookingStatus(b, now)
        }).ToArray();

    var userNotifications = u != null
        ? s.Notifications
            .Where(n => string.Equals(n.Recipient, u.Name, StringComparison.OrdinalIgnoreCase))
            .OrderByDescending(n => n.Created)
            .ToArray()
        : [];
    var unreadCount = userNotifications.Count(n => n.IsRead == 0);

    return new {
        version = s.Version,
        updatedAt = s.UpdatedAt,
        serverTime = now.ToString("O", CultureInfo.InvariantCulture),
        accounts = isAdmin
            ? s.Users.Select(x => new { x.Name, x.Role, x.RealName, x.Code, x.ClassId, x.Phone }).ToArray()
            : [],
        teachers,
        user = u?.Name,
        admin = isAdmin,
        teacher = isTeacher,
        mustChangePassword = u?.MustChangePassword == 1,
        role = u?.Role ?? "",
        realName = u?.RealName ?? "",
        code = u?.Code ?? "",
        classId = u?.ClassId ?? "",
        phone = u?.Phone ?? "",
        notifications = userNotifications,
        unreadNotifications = unreadCount,
        s.Buildings,
        s.Rooms,
        courses,
        classes = s.Classes,
        announcements = s.Announcements.OrderByDescending(a => a.Created).ToArray(),
        bookings = bookingsView,
        busy = activeBusy,
        repairs = s.Repairs
            .Where(r => isAdmin || string.Equals(r.Owner, u?.Name, StringComparison.OrdinalIgnoreCase))
            .ToArray(),
        maintenance = s.Repairs
            .Where(r => r.Status == "处理中" && s.IsRepairCurrentlyOrFutureActive(r, now))
            .Select(r => new { r.Room, r.Building, r.ExpectedEnd })
            .ToArray()
    };
}));

app.MapPost("/api/book", (BookingInput f, HttpContext c) => db.Change(s => {
    var now = CampusClock.Now;
    var today = CampusClock.Today;
    s.SweepExpiredBookings(now);
    Store.Check(s.Rooms.Any(r => r.Id == f.Room), "教室不存在");
    Store.Check(f.Date >= today, "请选择今天或以后的日期");
    Store.Slot(f.Start, f.End);
    if (f.Date == today) {
        Store.Check(f.Start >= CampusClock.MinutesNow, "不能预约今天已过去的时段");
    }
    Store.Text(f.Purpose, max: 300, label: "预约用途");
    var owner = c.User.Identity!.Name!;
    if (!c.User.IsInRole("admin")) {
        var pendingCount = s.Bookings.Count(b =>
            string.Equals(b.Owner, owner, StringComparison.OrdinalIgnoreCase)
            && s.EffectiveBookingStatus(b, now) == "待审核");
        Store.Check(pendingCount < 3, "您当前已有 3 条待审核预约，请等待审核后再提交新申请");
    }
    Store.Check(!s.Conflict(f.Room, f.Date, f.Start, f.End, now), "该时段已被课程、预约或维护工单占用");
    var bookingId = Guid.NewGuid();
    s.Bookings.Add(new(bookingId, f.Room, f.Date, f.Start, f.End, f.Purpose.Trim(), owner, "待审核", now));
    s.TryNotifyRole("admin", "booking", "新教室预约待审核", $"{owner} 申请预约 {s.RoomLabel(f.Room)}（{f.Date:yyyy-MM-dd} {State.FormatClock(f.Start)}-{State.FormatClock(f.End)}）：{f.Purpose.Trim()}", "bookings", bookingId.ToString(), excludeUser: owner);
})).RequireAuthorization();

app.MapPost("/api/repair", (RepairInput f, HttpContext c) => db.Change(s => {
    Store.Text(f.Note, max: 300, label: "故障描述");
    var room = (f.Room ?? "").Trim();
    Store.Check(
        s.Buildings.Any(b => b.Id == f.Building)
        && (room == "" || s.Rooms.Any(r => r.Id == room && r.Building == f.Building)),
        "报修位置无效");
    var owner = c.User.Identity!.Name!;
    var repairId = Guid.NewGuid();
    s.Repairs.Add(new(repairId, f.Building, room, f.Note.Trim(), owner, CampusClock.Now, "待处理", ""));
    var loc = room == "" ? s.BuildingLabel(f.Building) : s.RoomLabel(room);
    s.TryNotifyRole("admin", "repair", "新设施报修工单", $"{owner} 提交报修（{loc}）：{f.Note.Trim()}", "repairs", repairId.ToString(), excludeUser: owner);
})).RequireAuthorization();

app.MapPost("/api/announce", (AnnounceInput f, HttpContext c) => db.Change(s => {
    Store.Text(f.Title, max: 300, label: "公告标题");
    Store.Text(f.Body, max: 2000, label: "公告正文");
    var author = c.User.Identity!.Name!;
    var annId = Guid.NewGuid();
    s.Announcements.Add(new(annId, f.Title.Trim(), f.Body.Trim(), author, CampusClock.Now));
    s.TryNotifyAllUsers("announce", $"校园公告：{f.Title.Trim()}", f.Body.Trim().Length > 120 ? f.Body.Trim()[..120] + "…" : f.Body.Trim(), "announcements", annId.ToString(), excludeUser: author);
})).RequireAuthorization(p => p.RequireRole("admin", "teacher"));

app.MapPost("/api/notification/read", (NotificationReadInput f, HttpContext c) => db.Change(s => {
    var user = c.User.Identity?.Name ?? "";
    if (f.All == true) {
        for (int i = 0; i < s.Notifications.Count; i++) {
            if (string.Equals(s.Notifications[i].Recipient, user, StringComparison.OrdinalIgnoreCase) && s.Notifications[i].IsRead == 0) {
                s.Notifications[i] = s.Notifications[i] with { IsRead = 1 };
            }
        }
    } else if (f.Id != null) {
        var idx = s.Notifications.FindIndex(n => n.Id == f.Id.Value && string.Equals(n.Recipient, user, StringComparison.OrdinalIgnoreCase));
        if (idx >= 0 && s.Notifications[idx].IsRead == 0) {
            s.Notifications[idx] = s.Notifications[idx] with { IsRead = 1 };
        }
    }
}, bumpVersion: false)).RequireAuthorization();

var management = app.MapGroup("/api/admin").RequireAuthorization(p => p.RequireRole("admin"));

management.MapPost("/user", (AdminCreateUserInput f) => {
    var userName = (f.Name ?? "").Trim();
    var pwd = f.Password ?? "";
    var role = (f.Role ?? "").Trim();
    Store.Check(userName.Length is >= 2 and <= 32, "账号需 2 至 32 个字符");
    Store.Check(pwd.Length is >= 8 and <= 128, "初始密码需 8 至 128 位");
    Store.Check(role is "student" or "teacher" or "admin", "角色无效");
    Store.Text(f.RealName, max: 64, label: "真实姓名");
    var code = (f.Code ?? "").Trim();
    Store.Check(code.Length is >= 2 and <= 64, "学号/工号需 2 至 64 位");
    var phone = (f.Phone ?? "").Trim();
    Store.Check(phone.Length == 0 || phone.Length is >= 7 and <= 20, "手机号格式无效");
    var cid = role == "student" ? (f.ClassId ?? "").Trim() : "";
    var account = Account.Create(userName, pwd, role, f.RealName.Trim(), code, cid, phone, mustChangePassword: 1);

    return db.Change(s => {
        Store.Check(s.FindUser(userName) == null, "账号名称已存在");
        Store.Check(!s.Users.Any(u => string.Equals(u.Code, code, StringComparison.OrdinalIgnoreCase)), "学号或工号已存在");
        Store.Check(role != "student" || s.Classes.Any(cl => cl.Id == cid), "学生所属班级不存在");
        s.Users.Add(account);
        s.TryNotifyUser(account.Name, "system", "校园账户已开通", $"管理员已为您创建账户（身份：{role}），首次登录请及时修改初始密码。", "timetable", account.Name);
    });
});

management.MapPost("/role", (RoleChange f) => db.Change(s => {
    var i = s.Users.FindIndex(u => string.Equals(u.Name, f.Name, StringComparison.OrdinalIgnoreCase));
    Store.Check(i >= 0 && f.Role is "admin" or "teacher" or "student" or "disabled", "账号或目标角色无效");
    Store.Check(
        f.Role == "admin" || s.Users.Any(u => u.Role == "admin" && !string.Equals(u.Name, f.Name, StringComparison.OrdinalIgnoreCase)),
        "系统至少需保留一名管理员");
    // Increment SessionVersion on role change or disable so old role claims are immediately revoked
    s.Users[i] = s.Users[i] with { Role = f.Role, SessionVersion = s.Users[i].SessionVersion + 1 };
}));

management.MapPost("/class", (ClassInput c) => db.Change(s => {
    s.UpsertClass(new SchoolClass(c.Id, c.Name, c.Grade, c.Department), isEditOnly: c.IsEdit == true);
}));

management.MapPost("/booking", (Decision d) => db.Change(s => {
    var now = CampusClock.Now;
    s.SweepExpiredBookings(now);
    var i = s.Bookings.FindIndex(b => b.Id == d.Id);
    Store.Check(i >= 0 && s.Bookings[i].Status == "待审核" && d.Status is "已通过" or "已拒绝", "申请状态已变化或已过期");
    var b = s.Bookings[i];
    if (d.Status == "已通过") {
        Store.Check(!s.Conflict(b.Room, b.Date, b.Start, b.End, now, b.Id), "时段存在冲突，无法通过");
    }
    s.Bookings[i] = b with { Status = d.Status };
    s.TryNotifyUser(b.Owner, "booking", $"预约审核结果：{d.Status}", $"您预约的 {s.RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {State.FormatClock(b.Start)}-{State.FormatClock(b.End)}）已由管理员审核为「{d.Status}」。", "bookings", b.Id.ToString());
}));

management.MapPost("/repair", (RepairDecision d) => db.Change(s => {
    var i = s.Repairs.FindIndex(r => r.Id == d.Id);
    Store.Check(
        i >= 0 && ((s.Repairs[i].Status == "待处理" && d.Status == "处理中") || (s.Repairs[i].Status == "处理中" && d.Status == "已完成")),
        "工单状态已变化");
    string expectedEnd = "";
    DateTimeOffset parsedExp = default;
    if (d.Status == "处理中") {
        if (!string.IsNullOrWhiteSpace(d.ExpectedEnd)) {
            Store.Check(CampusClock.TryParseExpectedEnd(d.ExpectedEnd, out parsedExp) && parsedExp > CampusClock.Now, "预计恢复时间须晚于当前时间");
            expectedEnd = parsedExp.ToString("O", CultureInfo.InvariantCulture);
        } else {
            parsedExp = CampusClock.Now.AddHours(4);
            expectedEnd = parsedExp.ToString("O", CultureInfo.InvariantCulture);
        }
    }
    var cur = s.Repairs[i];
    s.Repairs[i] = cur with { Status = d.Status, ExpectedEnd = expectedEnd };
    var loc = string.IsNullOrEmpty(cur.Room) ? s.BuildingLabel(cur.Building) : s.RoomLabel(cur.Room);
    var extra = d.Status == "处理中" ? $"（预计恢复时间：{parsedExp:yyyy-MM-dd HH:mm}）" : "，空间已恢复开放";
    s.TryNotifyUser(cur.Owner, "repair", $"报修工单状态更新：{d.Status}", $"您报修的「{loc} · {cur.Note}」当前进度为「{d.Status}」{extra}。", "repairs", cur.Id.ToString());
}));

management.MapPost("/building", (Building b) => db.Change(s => {
    Store.Text(b.Name, max: 128, label: "建筑名称");
    Store.Text(b.Kind, max: 64, label: "用途分类");
    Store.Check(
        b.Floors is >= 1 and <= 99
        && s.Buildings.Any(x => x.Id == b.Id)
        && !s.Rooms.Any(r => r.Building == b.Id && r.Floor > b.Floors),
        "请检查建筑信息与楼层范围（不可低于已有教室最高楼层）");
    var i = s.Buildings.FindIndex(x => x.Id == b.Id);
    s.Buildings[i] = s.Buildings[i] with { Name = b.Name.Trim(), Kind = b.Kind.Trim(), Floors = b.Floors };
}));

management.MapPost("/room", (Room r) => db.Change(s => s.UpsertRoom(r)));

management.MapPost("/course", (CourseInput f) => db.Change(s => s.UpsertCourse(f)));

management.MapPost("/import", (ImportInput f) => {
    var results = new List<ImportItemResult>();
    int succeeded = 0, failed = 0;

    db.Change(s => {
        var now = CampusClock.Now;
        s.SweepExpiredBookings(now);

        // Unified strict order: 1. Classes -> 2. Rooms -> 3. Courses (P1.5 / M14)
        var classes = f.Classes ?? [];
        for (int idx = 0; idx < classes.Length; idx++) {
            var cl = classes[idx];
            try {
                s.UpsertClass(cl, isEditOnly: false);
                succeeded++;
                results.Add(new("class", idx + 1, cl.Id ?? "", true, ""));
            } catch (Exception ex) when (ex is InvalidDataException or ConflictDataException) {
                failed++;
                results.Add(new("class", idx + 1, cl.Id ?? "", false, ex.Message));
            }
        }

        var rooms = f.Rooms ?? [];
        for (int idx = 0; idx < rooms.Length; idx++) {
            var r = rooms[idx];
            try {
                s.UpsertRoom(r);
                succeeded++;
                results.Add(new("room", idx + 1, string.IsNullOrEmpty(r.Id) ? $"{r.Building}-{r.Name}" : r.Id, true, ""));
            } catch (Exception ex) when (ex is InvalidDataException or ConflictDataException) {
                failed++;
                results.Add(new("room", idx + 1, string.IsNullOrEmpty(r.Id) ? $"{r.Building}-{r.Name}" : r.Id, false, ex.Message));
            }
        }

        var courses = f.Courses ?? [];
        for (int idx = 0; idx < courses.Length; idx++) {
            var c = courses[idx];
            try {
                s.UpsertCourse(c);
                succeeded++;
                results.Add(new("course", idx + 1, string.IsNullOrEmpty(c.Id) ? $"{c.Room}-{c.Day}-{c.Start}" : c.Id, true, ""));
            } catch (Exception ex) when (ex is InvalidDataException or ConflictDataException) {
                failed++;
                results.Add(new("course", idx + 1, string.IsNullOrEmpty(c.Id) ? $"{c.Room}-{c.Day}-{c.Start}" : c.Id, false, ex.Message));
            }
        }
    }, bumpVersion: succeeded > 0);

    var payload = new {
        succeeded,
        failed,
        results,
        error = failed > 0 && succeeded == 0 ? $"全部 {failed} 条记录校验失败，请检查 results 明细" : null
    };
    return failed > 0 && succeeded == 0
        ? Results.Json(payload, statusCode: 400)
        : Results.Ok(payload);
});

var web = Path.GetFullPath(Path.Combine(builder.Environment.ContentRootPath, "../frontend/build/web"));
var indexHtmlPath = Path.Combine(web, "index.html");
if (Directory.Exists(web) && File.Exists(indexHtmlPath)) {
    var provider = new PhysicalFileProvider(web);
    app.UseDefaultFiles(new DefaultFilesOptions { FileProvider = provider });
    var types = new Microsoft.AspNetCore.StaticFiles.FileExtensionContentTypeProvider();
    types.Mappings[".frag"] = "application/octet-stream";
    types.Mappings[".wasm"] = "application/wasm";
    types.Mappings[".gz"] = "application/gzip";
    app.UseStaticFiles(new StaticFileOptions {
        FileProvider = provider,
        ContentTypeProvider = types,
        OnPrepareResponse = c => {
            var rel = c.Context.Request.Path.Value ?? "";
            // Entry HTML & bootstrap scripts use no-cache; large scene & hashed assets get 7-day cache (M8)
            bool isEntry = rel == "/"
                || rel.EndsWith(".html", StringComparison.OrdinalIgnoreCase)
                || rel.EndsWith("flutter_bootstrap.js", StringComparison.OrdinalIgnoreCase)
                || rel.EndsWith("flutter_service_worker.js", StringComparison.OrdinalIgnoreCase)
                || rel.EndsWith("version.json", StringComparison.OrdinalIgnoreCase)
                || rel.EndsWith("manifest.json", StringComparison.OrdinalIgnoreCase);
            c.Context.Response.Headers.CacheControl = isEntry
                ? "no-cache"
                : "public, max-age=604800";
        }
    });

    // SPA route fallback for client-side paths while leaving missing static assets and /api as 404 (M9)
    app.MapFallback((HttpContext c) => {
        var p = c.Request.Path.Value ?? "";
        if (p.StartsWith("/api", StringComparison.OrdinalIgnoreCase) || Path.HasExtension(p)) {
            return Results.NotFound();
        }
        c.Response.Headers.CacheControl = "no-cache";
        return Results.File(indexHtmlPath, "text/html; charset=utf-8");
    });
} else {
    Console.WriteLine($"[警告] 未找到前端构建产物：{web}");
    Console.WriteLine("请先在项目根目录执行：cd frontend && flutter pub get && flutter build web --no-web-resources-cdn");
    app.MapGet("/", () => Results.Content(
        "<!doctype html><html lang=\"zh-CN\"><meta charset=\"utf-8\"><title>前端尚未构建</title><body style=\"font-family:sans-serif;max-width:640px;margin:48px auto;line-height:1.7\"><h2>前端构建产物不存在</h2><p>仓库不包含 <code>frontend/build/web</code> 构建产物，请先按 README 构建前端后再重启后端：</p><pre style=\"background:#f4f4f4;padding:12px;border-radius:8px\">cd frontend\nflutter pub get\nflutter build web --no-web-resources-cdn\ncd ..\ndotnet run --project backend/Campus.csproj --urls http://localhost:5180</pre></body></html>",
        "text/html; charset=utf-8", statusCode: 503));
}

app.Run();

// --- Domain Records ---
record RoleChange(string Name, string Role);
record AdminCreateUserInput(string Name, string Password, string Role, string RealName, string Code, string? ClassId, string? Phone);
record Credentials(string Name, string Password, string? CaptchaId = null, string? CaptchaCode = null);
record Building(string Id, string Name, string Kind, int Floors, double X, double Z);
record Room(string Id, string Building, int Floor, string Name, int Capacity, string Kind, string Equipment);
record SchoolClass(string Id, string Name, string Grade, string Department);
record ClassInput(string Id, string Name, string Grade, string Department, bool? IsEdit = null);
record Course(string Id, string Room, int Day, int Start, int End, string Name, string ClassId, string TeacherId, string Teacher);
record CourseInput(string? Id, string Room, int Day, int Start, int End, string Name, string ClassId, string? TeacherId = null, string? Teacher = null);
record Announcement(Guid Id, string Title, string Body, string Author, DateTimeOffset Created);
record ImportInput(Room[]? Rooms, CourseInput[]? Courses, SchoolClass[]? Classes);
record ImportItemResult(string Type, int Row, string Key, bool Ok, string Error);
record BookingInput(string Room, DateOnly Date, int Start, int End, string Purpose);
record Booking(Guid Id, string Room, DateOnly Date, int Start, int End, string Purpose, string Owner, string Status, DateTimeOffset Created);
record RepairInput(string Building, string? Room, string Note);
record Repair(Guid Id, string Building, string Room, string Note, string Owner, DateTimeOffset Created, string Status, string ExpectedEnd);
record Decision(Guid Id, string Status);
record RepairDecision(Guid Id, string Status, string? ExpectedEnd = null);
record RegisterInput(string Name, string Password, string? Role, string RealName, string Code, string? ClassId, string? Phone, string? CaptchaId = null, string? CaptchaCode = null);
record ProfileInput(string? RealName, string? Phone);
record PasswordChange(string? OldPassword, string? NewPassword);
record AnnounceInput(string Title, string Body);
record NotificationItem(Guid Id, string Recipient, string Kind, string Title, string Body, string TargetPage, string TargetId, int IsRead, DateTimeOffset Created);
record NotificationReadInput(Guid? Id = null, bool? All = null);
record MetaItem(string Key, string Value);

record Account(string Name, string Role, string RealName, string Code, string ClassId, string Phone, string Salt, string Hash, int SessionVersion, int MustChangePassword) {
    public static readonly Account Dummy = Create("__dummy__", "DummyPass_AntiEnum_99!", "student", "占位", "D000", "");

    public static Account Create(
        string n, string p, string r, string rn, string code, string cid,
        string phone = "", int sessionVersion = 1, int mustChangePassword = 0) {
        var salt = RandomNumberGenerator.GetBytes(16);
        return new(
            n, r, rn, code, cid, phone,
            Convert.ToBase64String(salt),
            Convert.ToBase64String(Derive(p, salt)),
            sessionVersion,
            mustChangePassword);
    }

    static byte[] Derive(string p, byte[] salt) =>
        Rfc2898DeriveBytes.Pbkdf2(p, salt, 120000, HashAlgorithmName.SHA256, 32);

    public bool Verify(string p) =>
        p is { Length: > 0 and <= 128 }
        && CryptographicOperations.FixedTimeEquals(
            Derive(p, Convert.FromBase64String(Salt)),
            Convert.FromBase64String(Hash));
}

static class CampusClock {
    public static readonly TimeSpan ZoneOffset = TimeSpan.FromHours(8);
    public static DateTimeOffset Now => DateTimeOffset.UtcNow.ToOffset(ZoneOffset);
    public static DateOnly Today => DateOnly.FromDateTime(Now.DateTime);
    public static int MinutesNow => Now.Hour * 60 + Now.Minute;

    public static bool TryParseExpectedEnd(string? raw, out DateTimeOffset result) {
        result = default;
        if (string.IsNullOrWhiteSpace(raw)) return false;
        var s = raw.Trim();
        if (DateTimeOffset.TryParse(s, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var dto)) {
            // If input had no explicit timezone offset (e.g. "2026-12-23T18:00"), treat as campus UTC+8 local time
            if (!s.EndsWith("Z", StringComparison.OrdinalIgnoreCase) && !s.Contains('+') && s.LastIndexOf('-') <= 7) {
                if (DateTime.TryParse(s, CultureInfo.InvariantCulture, DateTimeStyles.None, out var localDt)) {
                    result = new DateTimeOffset(DateTime.SpecifyKind(localDt, DateTimeKind.Unspecified), ZoneOffset);
                    return true;
                }
            }
            result = dto.ToOffset(ZoneOffset);
            return true;
        }
        return false;
    }
}

static class AuthHelper {
    const string ClientCookieName = "campus.cid";

    public static string ClientIp(HttpContext c) =>
        c.Connection.RemoteIpAddress?.ToString() ?? "unknown";

    public static string EnsureClientCookie(HttpContext c, bool secure) {
        if (c.Request.Cookies.TryGetValue(ClientCookieName, out var existing) && existing is { Length: >= 16 and <= 64 }) {
            return existing;
        }
        var token = Convert.ToHexString(RandomNumberGenerator.GetBytes(16));
        c.Response.Cookies.Append(ClientCookieName, token, new CookieOptions {
            HttpOnly = true,
            SameSite = SameSiteMode.Lax,
            Secure = secure,
            IsEssential = true,
            MaxAge = TimeSpan.FromDays(7)
        });
        return token;
    }

    public static string ReadClientCookie(HttpContext c) =>
        c.Request.Cookies.TryGetValue(ClientCookieName, out var v) ? (v ?? "") : "";

    public static string NormalizePurpose(string? raw) =>
        string.Equals(raw?.Trim(), "register", StringComparison.OrdinalIgnoreCase) ? "register" : "login";

    public static ClaimsPrincipal BuildPrincipal(Account u) =>
        new(new ClaimsIdentity([
            new(ClaimTypes.Name, u.Name),
            new(ClaimTypes.Role, u.Role),
            new("sv", u.SessionVersion.ToString(CultureInfo.InvariantCulture))
        ], "campus"));

    public static Task SignIn(HttpContext c, Account u) =>
        c.SignInAsync(
            "campus",
            BuildPrincipal(u),
            new AuthenticationProperties {
                IsPersistent = true,
                AllowRefresh = true,
                ExpiresUtc = DateTimeOffset.UtcNow.AddDays(7)
            });
}

static class RateGuard {
    sealed class Bucket {
        public readonly Queue<long> Hits = new();
    }

    static readonly ConcurrentDictionary<string, Bucket> buckets = new();
    static long lastCleanupTicks = Environment.TickCount64;

    public static bool Allow(string key, int maxCount, int windowSeconds) {
        long nowMs = Environment.TickCount64;
        long cutoff = nowMs - windowSeconds * 1000L;

        // Periodic eviction to prevent unbounded memory growth
        if (nowMs - Interlocked.Read(ref lastCleanupTicks) > 60_000L && buckets.Count > 1000) {
            Interlocked.Exchange(ref lastCleanupTicks, nowMs);
            foreach (var kv in buckets) {
                lock (kv.Value) {
                    while (kv.Value.Hits.Count > 0 && kv.Value.Hits.Peek() < cutoff) kv.Value.Hits.Dequeue();
                    if (kv.Value.Hits.Count == 0) buckets.TryRemove(kv.Key, out _);
                }
            }
        }

        var bucket = buckets.GetOrAdd(key, _ => new Bucket());
        lock (bucket) {
            while (bucket.Hits.Count > 0 && bucket.Hits.Peek() < cutoff) {
                bucket.Hits.Dequeue();
            }
            if (bucket.Hits.Count >= maxCount) return false;
            bucket.Hits.Enqueue(nowMs);
            return true;
        }
    }
}

class State {
    public static readonly TimeSpan PendingBookingTtl = TimeSpan.FromHours(24);

    public List<Account> Users { get; set; } = [];
    public List<Building> Buildings { get; set; } = [];
    public List<Room> Rooms { get; set; } = [];
    public List<Course> Courses { get; set; } = [];
    public List<Booking> Bookings { get; set; } = [];
    public List<Repair> Repairs { get; set; } = [];
    public List<SchoolClass> Classes { get; set; } = [];
    public List<Announcement> Announcements { get; set; } = [];
    public List<NotificationItem> Notifications { get; set; } = [];
    public List<MetaItem> Meta { get; set; } = [];

    public static string FormatClock(int m) => $"{(m / 60):D2}:{(m % 60):D2}";
    public static string WeekdayLabel(int d) => d is >= 1 and <= 7 ? $"星期{"一二三四五六日"[d - 1]}" : $"周{d}";

    public string BuildingLabel(string id) => Buildings.FirstOrDefault(b => b.Id == id)?.Name ?? id;
    public string ClassLabel(string id) => Classes.FirstOrDefault(c => string.Equals(c.Id, id, StringComparison.OrdinalIgnoreCase))?.Name ?? id;
    public string RoomLabel(string id) {
        var r = Rooms.FirstOrDefault(x => x.Id == id);
        return r == null ? id : $"{BuildingLabel(r.Building)} · {r.Name}";
    }

    public void TryNotifyUser(string recipient, string kind, string title, string body, string targetPage, string targetId = "") {
        try {
            if (string.IsNullOrWhiteSpace(recipient)) return;
            var user = FindUser(recipient);
            if (user == null || user.Role == "disabled") return;
            Notifications.Add(new(
                Guid.NewGuid(),
                user.Name,
                kind,
                title.Length > 280 ? title[..280] : title,
                body.Length > 900 ? body[..900] : body,
                targetPage,
                targetId,
                0,
                CampusClock.Now));
            var mine = Notifications
                .Select((n, idx) => (n, idx))
                .Where(x => string.Equals(x.n.Recipient, user.Name, StringComparison.OrdinalIgnoreCase))
                .OrderByDescending(x => x.n.Created)
                .ToList();
            if (mine.Count > 100) {
                var removeIds = mine.Skip(100).Select(x => x.n.Id).ToHashSet();
                Notifications.RemoveAll(n => removeIds.Contains(n.Id));
            }
        } catch (Exception ex) {
            Console.Error.WriteLine($"[通知异常] 生成通知失败 ({recipient}): {ex.Message}");
        }
    }

    public void TryNotifyRole(string role, string kind, string title, string body, string targetPage, string targetId = "", string? excludeUser = null) {
        foreach (var u in Users.Where(u => u.Role == role && !string.Equals(u.Name, excludeUser, StringComparison.OrdinalIgnoreCase)).ToList()) {
            TryNotifyUser(u.Name, kind, title, body, targetPage, targetId);
        }
    }

    public void TryNotifyClass(string classId, string kind, string title, string body, string targetPage, string targetId = "") {
        if (string.IsNullOrWhiteSpace(classId)) return;
        foreach (var u in Users.Where(u => u.Role == "student" && string.Equals(u.ClassId, classId, StringComparison.OrdinalIgnoreCase)).ToList()) {
            TryNotifyUser(u.Name, kind, title, body, targetPage, targetId);
        }
    }

    public void TryNotifyAllUsers(string kind, string title, string body, string targetPage, string targetId = "", string? excludeUser = null) {
        foreach (var u in Users.Where(u => u.Role != "disabled" && !string.Equals(u.Name, excludeUser, StringComparison.OrdinalIgnoreCase)).ToList()) {
            TryNotifyUser(u.Name, kind, title, body, targetPage, targetId);
        }
    }

    public long Version =>
        long.TryParse(Meta.FirstOrDefault(m => m.Key == "version")?.Value, out var v) ? v : 1L;

    public string UpdatedAt =>
        Meta.FirstOrDefault(m => m.Key == "updatedAt")?.Value ?? CampusClock.Now.ToString("O", CultureInfo.InvariantCulture);

    public void TouchVersion(long? explicitVersion = null) {
        var nextVer = (explicitVersion ?? (Version + 1)).ToString(CultureInfo.InvariantCulture);
        var nowStr = CampusClock.Now.ToString("O", CultureInfo.InvariantCulture);
        SetMeta("version", nextVer);
        SetMeta("updatedAt", nowStr);
    }

    public void SetMeta(string key, string value) {
        var idx = Meta.FindIndex(m => m.Key == key);
        if (idx < 0) Meta.Add(new(key, value));
        else Meta[idx] = new(key, value);
    }

    public Account? FindUser(string? name) =>
        string.IsNullOrWhiteSpace(name)
            ? null
            : Users.FirstOrDefault(u => string.Equals(u.Name, name.Trim(), StringComparison.OrdinalIgnoreCase));

    public static int Day(DateOnly d) => ((int)d.DayOfWeek + 6) % 7 + 1;

    public string EffectiveBookingStatus(Booking b, DateTimeOffset now) {
        if (b.Status != "待审核") return b.Status;
        var today = DateOnly.FromDateTime(now.ToOffset(CampusClock.ZoneOffset).DateTime);
        var nowMin = now.ToOffset(CampusClock.ZoneOffset).Hour * 60 + now.ToOffset(CampusClock.ZoneOffset).Minute;
        if ((now - b.Created) > PendingBookingTtl || b.Date < today || (b.Date == today && b.End <= nowMin)) {
            return "已过期";
        }
        return "待审核";
    }

    public bool IsBookingOccupying(Booking b, DateTimeOffset now) =>
        EffectiveBookingStatus(b, now) is "待审核" or "已通过";

    public void SweepExpiredBookings(DateTimeOffset now) {
        for (int i = 0; i < Bookings.Count; i++) {
            if (Bookings[i].Status == "待审核" && EffectiveBookingStatus(Bookings[i], now) == "已过期") {
                Bookings[i] = Bookings[i] with { Status = "已过期" };
            }
        }
    }

    public bool IsRepairCurrentlyOrFutureActive(Repair r, DateTimeOffset now) {
        if (r.Status != "处理中") return false;
        if (CampusClock.TryParseExpectedEnd(r.ExpectedEnd, out var exp)) {
            return exp > now;
        }
        return true;
    }

    public bool IsRoomInMaintenanceAt(string room, DateOnly date, int start, DateTimeOffset now) {
        var slotStart = new DateTimeOffset(date.Year, date.Month, date.Day, 0, 0, 0, CampusClock.ZoneOffset).AddMinutes(start);
        return Repairs.Any(r => {
            if (r.Status != "处理中") return false;
            bool matchRoom = r.Room == room || (r.Room == "" && Rooms.Any(x => x.Id == room && x.Building == r.Building));
            if (!matchRoom) return false;
            if (CampusClock.TryParseExpectedEnd(r.ExpectedEnd, out var exp)) {
                return exp > now && slotStart < exp;
            }
            return true;
        });
    }

    public bool Conflict(string room, DateOnly date, int start, int end, DateTimeOffset now, Guid? skip = null) =>
        Courses.Any(c => c.Room == room && c.Day == Day(date) && c.Start < end && c.End > start)
        || Bookings.Any(b => b.Id != skip && b.Room == room && b.Date == date && b.Start < end && b.End > start && IsBookingOccupying(b, now))
        || IsRoomInMaintenanceAt(room, date, start, now);

    public void UpsertClass(SchoolClass c, bool isEditOnly) {
        var id = (c.Id ?? "").Trim();
        Store.Check(id.Length is >= 2 and <= 32, "班级编号需 2 至 32 字");
        Store.Text(c.Name, max: 128, label: "班级名称");
        Store.Text(c.Grade, max: 64, label: "年级");
        Store.Text(c.Department, max: 128, label: "院系");
        var normalized = new SchoolClass(id, c.Name.Trim(), c.Grade.Trim(), c.Department.Trim());
        var i = Classes.FindIndex(x => string.Equals(x.Id, id, StringComparison.OrdinalIgnoreCase));
        if (isEditOnly) {
            Store.Check(i >= 0, $"要编辑的班级不存在（班级编号不可修改）：{id}");
            Classes[i] = normalized with { Id = Classes[i].Id };
        } else if (i < 0) {
            Classes.Add(normalized);
        } else {
            Classes[i] = normalized with { Id = Classes[i].Id };
        }
    }

    public void UpsertRoom(Room r) {
        var id = (r.Id ?? "").Trim();
        Store.Text(r.Name, max: 64, label: "教室编号");
        Store.Text(r.Kind, max: 64, label: "教室类型");
        Store.Text(r.Equipment, max: 300, label: "设备配置");
        Store.Check(
            r.Capacity is > 0 and <= 2000
            && Buildings.Any(b => b.Id == r.Building && r.Floor >= 1 && r.Floor <= b.Floors),
            "教室容量（1-2000）或所属建筑楼层无效");
        var nameTrim = r.Name.Trim();
        Store.Check(
            !Rooms.Any(x => x.Id != id && x.Building == r.Building && string.Equals(x.Name, nameTrim, StringComparison.OrdinalIgnoreCase)),
            $"同一建筑下教室编号重复：{nameTrim}");
        var normalized = new Room(id == "" ? Guid.NewGuid().ToString() : id, r.Building, r.Floor, nameTrim, r.Capacity, r.Kind.Trim(), r.Equipment.Trim());
        if (id == "") {
            Rooms.Add(normalized);
        } else {
            var i = Rooms.FindIndex(x => x.Id == id);
            Store.Check(i >= 0, $"教室不存在：{id}");
            Rooms[i] = normalized;
        }
    }

    public void UpsertCourse(CourseInput f) {
        var now = CampusClock.Now;
        var today = CampusClock.Today;
        var id = (f.Id ?? "").Trim();
        Store.Check(!string.IsNullOrWhiteSpace(f.Name) && f.Name.Trim().Length <= 300, "缺少或无效字段：课程名称 (name)");
        Store.Check(!string.IsNullOrWhiteSpace(f.Room) && Rooms.Any(r => r.Id == f.Room), $"缺少或无效字段：教室不存在 ({f.Room})");
        Store.Check(f.Day is >= 1 and <= 7, "缺少或无效字段：星期 (day 需为 1 至 7)");
        Store.Slot(f.Start, f.End);
        var classId = (f.ClassId ?? "").Trim();
        Store.Check(!string.IsNullOrWhiteSpace(classId), "缺少必填字段：班级 (classId)");
        var cls = Classes.FirstOrDefault(c => string.Equals(c.Id, classId, StringComparison.OrdinalIgnoreCase));
        Store.Check(cls != null, $"班级不存在：{classId} (classId)");
        classId = cls!.Id;

        // Resolve TeacherId by authoritative teacher account (P1.1 / M5)
        Account? teacherAcc = null;
        var rawTid = (f.TeacherId ?? "").Trim();
        var rawTName = (f.Teacher ?? "").Trim();
        if (!string.IsNullOrEmpty(rawTid)) {
            teacherAcc = Users.FirstOrDefault(u => u.Role == "teacher" && string.Equals(u.Name, rawTid, StringComparison.OrdinalIgnoreCase));
            Store.Check(teacherAcc != null, $"任课教师账号不存在或非教师身份：{rawTid} (teacherId)");
        } else if (!string.IsNullOrEmpty(rawTName)) {
            var matches = Users.Where(u =>
                u.Role == "teacher" && (
                    string.Equals(u.Name, rawTName, StringComparison.OrdinalIgnoreCase)
                    || string.Equals(u.RealName, rawTName, StringComparison.OrdinalIgnoreCase)))
                .ToList();
            Store.Check(matches.Count > 0, $"任课教师不存在：{rawTName}（请关联有效的教师账号）");
            Store.Check(matches.Count == 1, $"存在同名教师「{rawTName}」，请通过教师账号 ID (teacherId) 明确指定");
            teacherAcc = matches[0];
        } else {
            Store.Check(false, "缺少必填字段：任课教师账号 (teacherId)");
        }

        var teacherId = teacherAcc!.Name;
        var teacherDisplay = string.IsNullOrWhiteSpace(teacherAcc.RealName) ? teacherAcc.Name : teacherAcc.RealName;

        // 1. Room conflict (courses + active future bookings)
        Store.Check(
            !Courses.Any(x => x.Id != id && x.Room == f.Room && x.Day == f.Day && x.Start < f.End && x.End > f.Start)
            && !Bookings.Any(x => x.Room == f.Room && Day(x.Date) == f.Day && x.Date >= today && x.Start < f.End && x.End > f.Start && IsBookingOccupying(x, now)),
            "课程时段冲突：该教室在此时间段已有课程或预约");

        // 2. Same teacher conflict
        Store.Check(
            !Courses.Any(x => x.Id != id && string.Equals(x.TeacherId, teacherId, StringComparison.OrdinalIgnoreCase) && x.Day == f.Day && x.Start < f.End && x.End > f.Start),
            $"任课教师冲突：{teacherDisplay}（{teacherId}）在该时段已有其他授课安排");

        // 3. Same class conflict
        Store.Check(
            !Courses.Any(x => x.Id != id && string.Equals(x.ClassId, classId, StringComparison.OrdinalIgnoreCase) && x.Day == f.Day && x.Start < f.End && x.End > f.Start),
            $"班级课表冲突：{cls.Name}（{classId}）在该时段已有其他课程");

        var normalized = new Course(
            id == "" ? Guid.NewGuid().ToString() : id,
            f.Room,
            f.Day,
            f.Start,
            f.End,
            f.Name.Trim(),
            classId,
            teacherId,
            teacherDisplay);

        if (id == "") {
            Courses.Add(normalized);
            var desc = $"《{normalized.Name}》已排入 {WeekdayLabel(normalized.Day)} {FormatClock(normalized.Start)}-{FormatClock(normalized.End)} · {RoomLabel(normalized.Room)}（{cls.Name} · {teacherDisplay}）。";
            TryNotifyUser(teacherId, "course", $"新增授课安排：{normalized.Name}", desc, "timetable", normalized.Id);
            TryNotifyClass(classId, "course", $"课表新增课程：{normalized.Name}", desc, "timetable", normalized.Id);
        } else {
            var i = Courses.FindIndex(x => x.Id == id);
            Store.Check(i >= 0, $"课程不存在：{id}");
            var prev = Courses[i];
            Courses[i] = normalized;
            if (prev != normalized) {
                var desc = $"《{normalized.Name}》调整为 {WeekdayLabel(normalized.Day)} {FormatClock(normalized.Start)}-{FormatClock(normalized.End)} · {RoomLabel(normalized.Room)}（{cls.Name} · {teacherDisplay}）。";
                TryNotifyUser(teacherId, "course", $"授课调课通知：{normalized.Name}", desc, "timetable", normalized.Id);
                if (!string.Equals(prev.TeacherId, teacherId, StringComparison.OrdinalIgnoreCase) && !string.IsNullOrEmpty(prev.TeacherId)) {
                    TryNotifyUser(prev.TeacherId, "course", $"授课调整通知：{prev.Name}", $"原由您授课的《{prev.Name}》已重新调配任课教师或班次。", "timetable", normalized.Id);
                }
                TryNotifyClass(classId, "course", $"班级调课通知：{normalized.Name}", desc, "timetable", normalized.Id);
                if (!string.Equals(prev.ClassId, classId, StringComparison.OrdinalIgnoreCase) && !string.IsNullOrEmpty(prev.ClassId)) {
                    TryNotifyClass(prev.ClassId, "course", $"班级课表变更：{prev.Name}", $"原安排在本班的《{prev.Name}》已调整至其他班次。", "timetable", normalized.Id);
                }
            }
        }
    }
}

class Store : IDisposable {
    public void Dispose() => db.Dispose();
    readonly object gate = new();
    readonly ICampusDatabase db;

    static readonly (string Id, string Name, string Grade, string Dept)[] StandardClasses = [
        ("cs2301", "计算机2301班", "2023", "计算机学院"),
        ("cs2302", "计算机2302班", "2023", "计算机学院"),
        ("se2301", "软件2301班", "2023", "软件学院"),
        ("cs2303", "计算机2303班", "2023", "计算机学院"),
        ("cs2304", "计算机2304班", "2023", "计算机学院"),
        ("cs2401", "计算机2401班", "2024", "计算机学院"),
        ("cs2402", "计算机2402班", "2024", "计算机学院"),
        ("se2302", "软件2302班", "2023", "软件学院"),
        ("se2303", "软件2303班", "2023", "软件学院"),
        ("se2401", "软件2401班", "2024", "软件学院"),
        ("se2402", "软件2402班", "2024", "软件学院"),
        ("ai2301", "人工智能2301班", "2023", "人工智能学院"),
        ("ai2302", "人工智能2302班", "2023", "人工智能学院"),
        ("ai2401", "人工智能2401班", "2024", "人工智能学院"),
        ("ai2402", "人工智能2402班", "2024", "人工智能学院"),
        ("ds2301", "数据科学2301班", "2023", "人工智能学院"),
        ("ds2401", "数据科学2401班", "2024", "人工智能学院"),
        ("ee2301", "电子信息2301班", "2023", "电子信息学院"),
        ("ee2302", "电子信息2302班", "2023", "电子信息学院"),
        ("ee2401", "电子信息2401班", "2024", "电子信息学院"),
        ("ee2402", "电子信息2402班", "2024", "电子信息学院"),
        ("iot2301", "物联网2301班", "2023", "电子信息学院"),
        ("art2301", "数字媒体2301班", "2023", "艺术设计学院"),
        ("art2302", "视觉传达2302班", "2023", "艺术设计学院"),
        ("art2401", "数字媒体2401班", "2024", "艺术设计学院"),
        ("art2402", "工业设计2402班", "2024", "艺术设计学院")
    ];

    static readonly (string Account, string RealName, string Code, string Phone)[] StandardTeachers = [
        ("teacher01", "王老师", "T001", "13800138001"),
        ("teacher02", "李老师", "T002", "13800138002"),
        ("teacher03", "张老师", "T003", "13800138003"),
        ("teacher04", "刘老师", "T004", "13800138004"),
        ("teacher05", "陈老师", "T005", "13800138005"),
        ("teacher06", "杨老师", "T006", "13800138006"),
        ("teacher07", "赵老师", "T007", "13800138007"),
        ("teacher08", "黄老师", "T008", "13800138008"),
        ("teacher09", "周老师", "T009", "13800138009"),
        ("teacher10", "吴老师", "T010", "13800138010"),
        ("teacher11", "徐老师", "T011", "13800138011"),
        ("teacher12", "孙老师", "T012", "13800138012"),
        ("teacher13", "胡老师", "T013", "13800138013"),
        ("teacher14", "朱老师", "T014", "13800138014"),
        ("teacher15", "高老师", "T015", "13800138015"),
        ("teacher16", "林老师", "T016", "13800138016"),
        ("teacher17", "何老师", "T017", "13800138017"),
        ("teacher18", "郭老师", "T018", "13800138018"),
        ("teacher19", "马老师", "T019", "13800138019"),
        ("teacher20", "罗老师", "T020", "13800138020"),
        ("teacher21", "梁老师", "T021", "13800138021"),
        ("teacher22", "宋老师", "T022", "13800138022"),
        ("teacher23", "郑老师", "T023", "13800138023"),
        ("teacher24", "谢老师", "T024", "13800138024"),
        ("teacher25", "韩老师", "T025", "13800138025"),
        ("teacher26", "唐老师", "T026", "13800138026")
    ];

    public Store(string dir, IConfiguration config) {
#if DB_MYSQL
        var connStr = Environment.GetEnvironmentVariable("CAMPUS_MYSQL_CONNECTION") ?? config.GetConnectionString("MySql") ?? "";
        Console.WriteLine("[数据库] 编译期后端：MySQL");
        db = new MySqlDatabase(connStr);
#else
        Console.WriteLine($"[数据库] 编译期后端：SQLite ({Path.Combine(dir, "campus.db")})");
        db = new SqliteDatabase(Path.Combine(dir, "campus.db"));
#endif
        db.EnsureSchema();
        db.Transaction(true, () => {
            var existing = Load();
            if (existing.Users.Count == 0) {
                var state = new State();
                Seed(state);
                Save(new State(), state);
            } else {
                var migrated = Clone(existing);
                if (MigrateExistingData(migrated)) {
                    migrated.TouchVersion();
                    Save(existing, migrated);
                }
            }
            return true;
        });
    }

    static string RandomPassword() => Convert.ToHexString(RandomNumberGenerator.GetBytes(9));

    static void Seed(State state) {
        var envPwd = Environment.GetEnvironmentVariable("CAMPUS_ADMIN_PASSWORD");
        var adminPwd = envPwd ?? RandomPassword();
        var teacher01Pwd = RandomPassword();
        var student01Pwd = RandomPassword();

        if (envPwd == null) {
            Console.WriteLine($"[首次初始化] 管理员 admin 初始密码：{adminPwd}（首次登录须修改密码）");
        }
        Console.WriteLine($"[首次初始化] 演示教师 teacher01 初始密码：{teacher01Pwd}（首次登录须修改密码）");
        Console.WriteLine($"[首次初始化] 演示学生 student01 初始密码：{student01Pwd}（首次登录须修改密码）");

        // Admin & demo accounts force password change on first login (P0.1 & P0.6)
        state.Users.Add(Account.Create("admin", adminPwd, "admin", "系统管理员", "A001", "", "13700137000", mustChangePassword: 1));
        for (int idx = 0; idx < StandardTeachers.Length; idx++) {
            var t = StandardTeachers[idx];
            var pwd = idx == 0 ? teacher01Pwd : RandomPassword();
            state.Users.Add(Account.Create(t.Account, pwd, "teacher", t.RealName, t.Code, "", t.Phone, mustChangePassword: 1));
        }
        state.Users.Add(Account.Create("student01", student01Pwd, "student", "张三", "2023001", "cs2301", "13900139001", mustChangePassword: 1));

        state.Classes = StandardClasses.Select(c => new SchoolClass(c.Id, c.Name, c.Grade, c.Dept)).ToList();
        state.Announcements.Add(new(Guid.NewGuid(), "欢迎使用校园图景", "多端单一数据源互通已开启，课表、教室占用、预约与报修在三维场景与各终端实时同步。", "admin", CampusClock.Now));
        state.Buildings = [
            new("main", "中央主楼", "教学", 8, -23, -155),
            new("east", "东翼教学楼", "教学", 5, 80, -115),
            new("west", "西翼教学楼", "教学", 5, -120, -190),
            new("arts", "艺体中心", "文体", 3, 109, 318),
            new("dining", "学生食堂", "餐饮", 2, 201, 275),
            new("home", "学生公寓", "生活", 6, -88, 192),
            new("track", "田径场", "运动", 1, -330, -316),
            new("courts", "篮球场", "运动", 1, 232, 484),
            new("cafe", "小食堂", "餐饮", 2, -165, 319),
            new("home3", "第三公寓", "生活", 6, -71, 357),
            new("home5", "第五公寓", "生活", 6, 6, 469),
            new("bridge", "白桥", "交通", 1, -231, 0)
        ];

        var rawCourseSlots = new List<(string Id, string RoomId, int Day, int SlotIdx, int Start, int End, string Subject)>();
        var subjects = new[] { "高等数学", "大学英语", "大学物理", "设计基础", "数据结构", "操作系统", "计算机网络", "软件工程" };

        foreach (var b in state.Buildings) {
            if (b.Kind is "教学" or "文体") {
                for (int f = 1; f <= b.Floors; f++) {
                    for (int i = 1; i <= 6; i++) {
                        var n = $"{f}0{i}";
                        var id = b.Id + n;
                        state.Rooms.Add(new(id, b.Id, f, n, 24 + 12 * (i % 4), i % 4 == 3 ? "研讨室" : "多媒体教室", i % 2 == 0 ? "投影仪、白板" : "白板"));
                        for (int d = 1; d <= 5; d++) {
                            var slotIdx = (f + i + d) % 5;
                            var h = 8 + slotIdx * 2;
                            var subj = subjects[(f + i + d - 1) % subjects.Length];
                            rawCourseSlots.Add(($"{id}-{d}", id, d, slotIdx, h * 60, h * 60 + 90, subj));
                        }
                    }
                }
            } else if (b.Floors > 1) {
                for (int f = 1; f <= b.Floors; f++) {
                    for (int i = 1; i <= 2; i++) {
                        var n = $"{f}0{i}";
                        state.Rooms.Add(new(b.Id + n, b.Id, f, n, 20, "房间", "无"));
                    }
                }
            } else {
                state.Rooms.Add(new(b.Id + "01", b.Id, 1, "01", 100, "场地", "无"));
            }
        }

        // Conflict-free assignment across all 630 courses:
        // In every (Day, SlotIdx), at most 26 rooms are active -> assign distinct ClassId and distinct TeacherId!
        foreach (var grp in rawCourseSlots.GroupBy(x => (x.Day, x.SlotIdx))) {
            var items = grp.ToList();
            for (int j = 0; j < items.Count; j++) {
                var item = items[j];
                var cls = state.Classes[(j + item.Day * 3 + item.SlotIdx * 7) % StandardClasses.Length];
                var tea = StandardTeachers[(j + item.Day * 5 + item.SlotIdx * 11) % StandardTeachers.Length];
                state.Courses.Add(new(item.Id, item.RoomId, item.Day, item.Start, item.End, item.Subject, cls.Id, tea.Account, tea.RealName));
            }
        }

        foreach (var acc in new[] { "admin", "teacher01", "student01" }) {
            state.TryNotifyUser(acc, "announce", "欢迎使用校园图景数字孪生平台", "右上角通知中心已就绪：预约审核结果、调课变动、报修进度与重要校园公告将实时推送至此。", "announcements");
        }
        state.TouchVersion(1);
    }

    /// Smoothly upgrades existing databases: rotates legacy weak Pass12345 passwords, backfills StandardClasses & StandardTeachers,
    /// and repairs courses missing TeacherId or ClassId with conflict-free associations.
    static bool MigrateExistingData(State state) {
        bool changed = false;

        // 1. Rotate any account still using legacy weak hardcoded password "Pass12345" (P0.1 / S1)
        for (int i = 0; i < state.Users.Count; i++) {
            var u = state.Users[i];
            if (u.Verify("Pass12345")) {
                var rotated = RandomPassword();
                state.Users[i] = Account.Create(
                    u.Name, rotated, u.Role, u.RealName, u.Code, u.ClassId, u.Phone,
                    sessionVersion: u.SessionVersion + 1, mustChangePassword: 1);
                Console.WriteLine($"[安全迁移] 已清除账号 {u.Name} 的历史弱口令，新临时密码：{rotated}（首次登录须修改密码）");
                changed = true;
            }
        }

        // 2. Ensure all 26 standard classes exist so all 630 seed courses have valid conflict-free class mappings
        foreach (var sc in StandardClasses) {
            if (!state.Classes.Any(c => string.Equals(c.Id, sc.Id, StringComparison.OrdinalIgnoreCase))) {
                state.Classes.Add(new(sc.Id, sc.Name, sc.Grade, sc.Dept));
                changed = true;
            }
        }

        // 3. Ensure all 26 standard teacher accounts exist (avoiding Code collisions)
        foreach (var st in StandardTeachers) {
            if (state.FindUser(st.Account) == null) {
                var code = state.Users.Any(u => string.Equals(u.Code, st.Code, StringComparison.OrdinalIgnoreCase))
                    ? $"{st.Code}_{st.Account}"
                    : st.Code;
                state.Users.Add(Account.Create(st.Account, RandomPassword(), "teacher", st.RealName, code, "", st.Phone, mustChangePassword: 1));
                changed = true;
            }
        }

        // 4. Link courses by TeacherId & repair unlinked/conflicting seed courses (P1.1 & P1.2)
        var teacherUsers = state.Users.Where(u => u.Role == "teacher").ToList();
        var classList = state.Classes.ToList();
        bool needsCourseRepair = state.Courses.Any(c =>
            string.IsNullOrWhiteSpace(c.ClassId)
            || !state.Classes.Any(cl => string.Equals(cl.Id, c.ClassId, StringComparison.OrdinalIgnoreCase))
            || string.IsNullOrWhiteSpace(c.TeacherId)
            || !teacherUsers.Any(t => string.Equals(t.Name, c.TeacherId, StringComparison.OrdinalIgnoreCase)));

        if (needsCourseRepair && teacherUsers.Count > 0 && classList.Count > 0) {
            // Track occupied (Day, Start, End) per class and per teacher so zero conflicts remain
            var usedClassSlots = new List<(string ClassId, int Day, int Start, int End)>();
            var usedTeacherSlots = new List<(string TeacherId, int Day, int Start, int End)>();
            var needsAssignIndices = new List<int>();

            // First pass: keep valid non-conflicting existing course links
            for (int i = 0; i < state.Courses.Count; i++) {
                var c = state.Courses[i];
                var cls = classList.FirstOrDefault(cl => string.Equals(cl.Id, c.ClassId, StringComparison.OrdinalIgnoreCase));
                var tea = !string.IsNullOrWhiteSpace(c.TeacherId)
                    ? teacherUsers.FirstOrDefault(t => string.Equals(t.Name, c.TeacherId, StringComparison.OrdinalIgnoreCase))
                    : teacherUsers.FirstOrDefault(t => string.Equals(t.RealName, c.Teacher, StringComparison.OrdinalIgnoreCase));

                bool classFree = cls != null && !usedClassSlots.Any(u =>
                    string.Equals(u.ClassId, cls.Id, StringComparison.OrdinalIgnoreCase) && u.Day == c.Day && u.Start < c.End && u.End > c.Start);
                bool teacherFree = tea != null && !usedTeacherSlots.Any(u =>
                    string.Equals(u.TeacherId, tea.Name, StringComparison.OrdinalIgnoreCase) && u.Day == c.Day && u.Start < c.End && u.End > c.Start);

                if (classFree && teacherFree) {
                    usedClassSlots.Add((cls!.Id, c.Day, c.Start, c.End));
                    usedTeacherSlots.Add((tea!.Name, c.Day, c.Start, c.End));
                    var display = string.IsNullOrWhiteSpace(tea.RealName) ? tea.Name : tea.RealName;
                    if (c.TeacherId != tea.Name || c.ClassId != cls.Id || c.Teacher != display) {
                        state.Courses[i] = c with { ClassId = cls.Id, TeacherId = tea.Name, Teacher = display };
                        changed = true;
                    }
                } else {
                    needsAssignIndices.Add(i);
                }
            }

            // Second pass: assign conflict-free ClassId & TeacherId to all remaining seed/legacy courses
            foreach (var idx in needsAssignIndices) {
                var c = state.Courses[idx];
                var chosenClass = classList
                    .Skip((idx + c.Day * 3) % classList.Count)
                    .Concat(classList)
                    .FirstOrDefault(cl => !usedClassSlots.Any(u =>
                        string.Equals(u.ClassId, cl.Id, StringComparison.OrdinalIgnoreCase) && u.Day == c.Day && u.Start < c.End && u.End > c.Start))
                    ?? classList[idx % classList.Count];

                var chosenTeacher = teacherUsers
                    .Skip((idx + c.Day * 5) % teacherUsers.Count)
                    .Concat(teacherUsers)
                    .FirstOrDefault(t => !usedTeacherSlots.Any(u =>
                        string.Equals(u.TeacherId, t.Name, StringComparison.OrdinalIgnoreCase) && u.Day == c.Day && u.Start < c.End && u.End > c.Start))
                    ?? teacherUsers[idx % teacherUsers.Count];

                usedClassSlots.Add((chosenClass.Id, c.Day, c.Start, c.End));
                usedTeacherSlots.Add((chosenTeacher.Name, c.Day, c.Start, c.End));
                var display = string.IsNullOrWhiteSpace(chosenTeacher.RealName) ? chosenTeacher.Name : chosenTeacher.RealName;
                state.Courses[idx] = c with { ClassId = chosenClass.Id, TeacherId = chosenTeacher.Name, Teacher = display };
                changed = true;
            }
        }

        if (state.Notifications.Count == 0) {
            foreach (var acc in new[] { "admin", "teacher01", "student01" }) {
                state.TryNotifyUser(acc, "announce", "站内通知中心已开启", "预约审核、调课通知、报修进度与新校园公告现已统一接入右上角磨砂通知弹窗。", "announcements");
            }
            changed = true;
        }

        if (state.Meta.Count == 0) {
            state.TouchVersion(1);
            changed = true;
        }

        return changed;
    }

    State Load() => new() {
        Users = db.Rows<Account>("Users"),
        Buildings = db.Rows<Building>("Buildings"),
        Rooms = db.Rows<Room>("Rooms"),
        Courses = db.Rows<Course>("Courses"),
        Bookings = db.Rows<Booking>("Bookings"),
        Repairs = db.Rows<Repair>("Repairs"),
        Classes = db.Rows<SchoolClass>("Classes"),
        Announcements = db.Rows<Announcement>("Announcements"),
        Notifications = db.Rows<NotificationItem>("Notifications"),
        Meta = db.Rows<MetaItem>("Meta")
    };

    static State Clone(State old) => new() {
        Users = [.. old.Users],
        Buildings = [.. old.Buildings],
        Rooms = [.. old.Rooms],
        Courses = [.. old.Courses],
        Bookings = [.. old.Bookings],
        Repairs = [.. old.Repairs],
        Classes = [.. old.Classes],
        Announcements = [.. old.Announcements],
        Notifications = [.. old.Notifications],
        Meta = [.. old.Meta]
    };

    void Save(State old, State current) {
        db.Sync("Users", old.Users, current.Users);
        db.Sync("Buildings", old.Buildings, current.Buildings);
        db.Sync("Rooms", old.Rooms, current.Rooms);
        db.Sync("Courses", old.Courses, current.Courses);
        db.Sync("Bookings", old.Bookings, current.Bookings);
        db.Sync("Repairs", old.Repairs, current.Repairs);
        db.Sync("Classes", old.Classes, current.Classes);
        db.Sync("Announcements", old.Announcements, current.Announcements);
        db.Sync("Notifications", old.Notifications, current.Notifications);
        db.Sync("Meta", old.Meta, current.Meta);
    }

    public T Read<T>(Func<State, T> read) {
        lock (gate) return db.Transaction(false, () => read(Load()));
    }

    public IResult Change(Action<State> edit, bool bumpVersion = true) {
        lock (gate) return db.Transaction(true, () => {
            var old = Load();
            var next = Clone(old);
            edit(next);
            if (bumpVersion) next.TouchVersion();
            Save(old, next);
            return Results.Ok(new { version = next.Version, updatedAt = next.UpdatedAt });
        });
    }

    public static void Check(bool ok, string msg) {
        if (!ok) throw new InvalidDataException(msg);
    }

    public static void Text(string? v, int max = 300, string label = "字段") =>
        Check(!string.IsNullOrWhiteSpace(v) && v.Trim().Length <= max, $"{label}需为 1 至 {max} 字");

    public static void Slot(int a, int b) =>
        Check(a >= 0 && b <= 1440 && a < b, "结束时间应晚于开始时间");
}

// Key store that only reads "key-*.xml", skipping macOS "._*" AppleDouble sidecar files
sealed class CampusKeyRepository : IXmlRepository {
    readonly string dir;
    public CampusKeyRepository(string dir) {
        this.dir = dir;
        Directory.CreateDirectory(dir);
    }
    public IReadOnlyCollection<XElement> GetAllElements() {
        var list = new List<XElement>();
        foreach (var path in Directory.EnumerateFiles(dir, "key-*.xml")) list.Add(XElement.Load(path));
        return list;
    }
    public void StoreElement(XElement element, string friendlyName) {
        var path = Path.Combine(dir, friendlyName);
        var tmp = path + ".tmp";
        using (var s = File.Create(tmp)) element.Save(s);
        File.Move(tmp, path, true);
    }
}

static class CaptchaBank {
    const string Alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    const int MaxGlobalItems = 2000;
    const int MaxPerClientItems = 6;

    sealed record Entry(byte[] Hash, DateTimeOffset Exp, string Ip, string ClientCookie, string Purpose, long Seq);

    static readonly ConcurrentDictionary<string, Entry> items = new();
    static long sequence = 0;

    static readonly Dictionary<char, string[]> Glyphs = new() {
        ['A'] = ["01110", "10001", "10001", "11111", "10001", "10001", "10001"],
        ['B'] = ["11110", "10001", "10001", "11110", "10001", "10001", "11110"],
        ['C'] = ["01111", "10000", "10000", "10000", "10000", "10000", "01111"],
        ['D'] = ["11110", "10001", "10001", "10001", "10001", "10001", "11110"],
        ['E'] = ["11111", "10000", "10000", "11110", "10000", "10000", "11111"],
        ['F'] = ["11111", "10000", "10000", "11110", "10000", "10000", "10000"],
        ['G'] = ["01111", "10000", "10000", "10011", "10001", "10001", "01111"],
        ['H'] = ["10001", "10001", "10001", "11111", "10001", "10001", "10001"],
        ['J'] = ["00111", "00010", "00010", "00010", "10010", "10010", "01100"],
        ['K'] = ["10001", "10010", "10100", "11000", "10100", "10010", "10001"],
        ['L'] = ["10000", "10000", "10000", "10000", "10000", "10000", "11111"],
        ['M'] = ["10001", "11011", "10101", "10101", "10001", "10001", "10001"],
        ['N'] = ["10001", "11001", "10101", "10011", "10001", "10001", "10001"],
        ['P'] = ["11110", "10001", "10001", "11110", "10000", "10000", "10000"],
        ['Q'] = ["01110", "10001", "10001", "10001", "10101", "10010", "01101"],
        ['R'] = ["11110", "10001", "10001", "11110", "10100", "10010", "10001"],
        ['S'] = ["01111", "10000", "10000", "01110", "00001", "00001", "11110"],
        ['T'] = ["11111", "00100", "00100", "00100", "00100", "00100", "00100"],
        ['U'] = ["10001", "10001", "10001", "10001", "10001", "10001", "01110"],
        ['V'] = ["10001", "10001", "10001", "10001", "10001", "01010", "00100"],
        ['W'] = ["10001", "10001", "10001", "10101", "10101", "11011", "10001"],
        ['X'] = ["10001", "10001", "01010", "00100", "01010", "10001", "10001"],
        ['Y'] = ["10001", "10001", "01010", "00100", "00100", "00100", "00100"],
        ['Z'] = ["11111", "00001", "00010", "00100", "01000", "10000", "11111"],
        ['2'] = ["01110", "10001", "00001", "00110", "01000", "10000", "11111"],
        ['3'] = ["11110", "00001", "00001", "01110", "00001", "00001", "11110"],
        ['4'] = ["00010", "00110", "01010", "10010", "11111", "00010", "00010"],
        ['5'] = ["11111", "10000", "11110", "00001", "00001", "10001", "01110"],
        ['6'] = ["01110", "10000", "11110", "10001", "10001", "10001", "01110"],
        ['7'] = ["11111", "00001", "00010", "00100", "01000", "01000", "01000"],
        ['8'] = ["01110", "10001", "10001", "01110", "10001", "10001", "01110"],
        ['9'] = ["01110", "10001", "10001", "01111", "00001", "00001", "01110"],
    };

    static byte[] HashText(string s) => SHA256.HashData(Encoding.UTF8.GetBytes(s));

    public static (string Id, string BmpBase64) Issue(string ip, string clientCookie, string purpose, string? replaceId) {
        var now = DateTimeOffset.UtcNow;

        // 1. Invalidate previous captcha immediately on refresh (P0.3 / B1)
        if (!string.IsNullOrWhiteSpace(replaceId)) {
            items.TryRemove(replaceId.Trim(), out _);
        }

        // 2. Evict expired entries
        foreach (var kv in items) {
            if (kv.Value.Exp < now) items.TryRemove(kv.Key, out _);
        }

        // 3. Enforce per-IP/client unconsumed quota
        var clientEntries = items
            .Where(kv => kv.Value.Ip == ip)
            .OrderBy(kv => kv.Value.Seq)
            .ToList();
        int overflow = clientEntries.Count - (MaxPerClientItems - 1);
        for (int i = 0; i < overflow; i++) {
            items.TryRemove(clientEntries[i].Key, out _);
        }

        // 4. Enforce global hard capacity cap to prevent memory DoS
        if (items.Count >= MaxGlobalItems) {
            foreach (var old in items.OrderBy(kv => kv.Value.Seq).Take(items.Count - MaxGlobalItems + 32)) {
                items.TryRemove(old.Key, out _);
            }
        }

        var chars = new char[4];
        for (int i = 0; i < 4; i++) chars[i] = Alphabet[RandomNumberGenerator.GetInt32(Alphabet.Length)];
        var code = new string(chars);
        var id = Guid.NewGuid().ToString("N");
        var seq = Interlocked.Increment(ref sequence);
        items[id] = new Entry(HashText(code), now.AddMinutes(5), ip, clientCookie, purpose, seq);
        return (id, RenderBmp(code));
    }

    public static bool VerifyAndConsume(string? id, string? input, string ip, string clientCookie, string expectedPurpose) {
        if (string.IsNullOrWhiteSpace(id) || string.IsNullOrWhiteSpace(input)) return false;
        if (!items.TryRemove(id.Trim(), out var entry)) return false;
        if (entry.Exp < DateTimeOffset.UtcNow) return false;
        if (!string.Equals(entry.Purpose, expectedPurpose, StringComparison.OrdinalIgnoreCase)) return false;
        if (entry.Ip != ip) return false;
        if (!string.IsNullOrEmpty(clientCookie) && !string.IsNullOrEmpty(entry.ClientCookie) && entry.ClientCookie != clientCookie) {
            return false;
        }
        var normalized = input.Trim().ToUpperInvariant();
        return CryptographicOperations.FixedTimeEquals(HashText(normalized), entry.Hash);
    }

    static string RenderBmp(string code) {
        const int W = 136, H = 46;
        int rowStride = (W * 3 + 3) & ~3;
        int imgSize = rowStride * H;
        var buf = new byte[54 + imgSize];
        buf[0] = (byte)'B'; buf[1] = (byte)'M';
        BitConverter.GetBytes(buf.Length).CopyTo(buf, 2);
        BitConverter.GetBytes(54).CopyTo(buf, 10);
        BitConverter.GetBytes(40).CopyTo(buf, 14);
        BitConverter.GetBytes(W).CopyTo(buf, 18);
        BitConverter.GetBytes(H).CopyTo(buf, 22);
        BitConverter.GetBytes((short)1).CopyTo(buf, 26);
        BitConverter.GetBytes((short)24).CopyTo(buf, 28);
        BitConverter.GetBytes(imgSize).CopyTo(buf, 34);

        void SetPx(int x, int y, byte r, byte g, byte b) {
            if ((uint)x >= W || (uint)y >= H) return;
            int invY = H - 1 - y;
            int o = 54 + invY * rowStride + x * 3;
            buf[o] = b; buf[o + 1] = g; buf[o + 2] = r;
        }

        for (int y = 0; y < H; y++) {
            for (int x = 0; x < W; x++) {
                byte v = (byte)(243 - (y * 7 / H));
                SetPx(x, y, v, v, (byte)(v + 2));
            }
        }

        for (int n = 0; n < 135; n++) {
            int nx = RandomNumberGenerator.GetInt32(W), ny = RandomNumberGenerator.GetInt32(H);
            byte c = (byte)RandomNumberGenerator.GetInt32(115, 200);
            SetPx(nx, ny, c, c, c);
        }

        for (int l = 0; l < 4; l++) {
            double phase = RandomNumberGenerator.GetInt32(0, 628) / 100.0;
            double freq = RandomNumberGenerator.GetInt32(6, 13) / 100.0;
            double amp = RandomNumberGenerator.GetInt32(5, 13);
            int baseY = RandomNumberGenerator.GetInt32(10, H - 10);
            byte col = (byte)RandomNumberGenerator.GetInt32(45, 130);
            for (int x = 0; x < W; x++) {
                int y = baseY + (int)Math.Round(Math.Sin(x * freq + phase) * amp);
                SetPx(x, y, col, col, col);
                SetPx(x, y + 1, col, col, col);
            }
        }

        double wavePhase = RandomNumberGenerator.GetInt32(0, 628) / 100.0;
        double waveAmp = RandomNumberGenerator.GetInt32(18, 34) / 10.0;
        int cursorX = RandomNumberGenerator.GetInt32(9, 15);
        for (int i = 0; i < code.Length; i++) {
            var rows = Glyphs[code[i]];
            int baseX = cursorX;
            cursorX += RandomNumberGenerator.GetInt32(26, 32);
            int baseY = 8 + RandomNumberGenerator.GetInt32(-3, 5);
            double tilt = RandomNumberGenerator.GetInt32(-26, 27) / 100.0;
            byte ink = (byte)RandomNumberGenerator.GetInt32(18, 56);
            for (int gy = 0; gy < 7; gy++) {
                for (int gx = 0; gx < 5; gx++) {
                    if (rows[gy][gx] != '1') continue;
                    for (int sy = 0; sy < 4; sy++) {
                        for (int sx = 0; sx < 4; sx++) {
                            int rawY = baseY + gy * 4 + sy;
                            int rawX = baseX + gx * 4 + sx + (int)Math.Round((rawY - 23) * tilt);
                            int warpedY = rawY + (int)Math.Round(Math.Sin(rawX * 0.11 + wavePhase) * waveAmp);
                            SetPx(rawX, warpedY, ink, ink, (byte)(ink + 4));
                        }
                    }
                }
            }
        }
        return Convert.ToBase64String(buf);
    }
}
