using System.Buffers.Binary;
using System.Collections.Concurrent;
using System.Globalization;
using System.Net;
using System.Net.Sockets;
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
using Microsoft.AspNetCore.HttpOverrides;
using Microsoft.Extensions.FileProviders;

var rawAdminEnv = Environment.GetEnvironmentVariable("CAMPUS_ADMIN_PASSWORD");
if (rawAdminEnv != null && (string.IsNullOrWhiteSpace(rawAdminEnv) || rawAdminEnv.Length > 128 || !Store.HasLetterAndDigit(rawAdminEnv))) {
    throw new InvalidOperationException("环境变量 CAMPUS_ADMIN_PASSWORD 须同时包含英文字母和数字，且不超过 128 位。");
}

// 1. Standard time calibration runs asynchronously inside MidnightNtpCalibrationWorker so server startup never blocks

var builder = WebApplication.CreateBuilder(args);
var listenUrls = NetworkConfig.ResolveListenUrls(builder.Configuration["urls"]);
if (listenUrls.Length > 0) builder.WebHost.UseUrls(listenUrls);
var directory = RuntimePaths.ResolveDataDirectory(Environment.GetEnvironmentVariable("CAMPUS_DATA"), AppContext.BaseDirectory);
Directory.CreateDirectory(directory);

bool allowHttp = string.Equals(Environment.GetEnvironmentVariable("CAMPUS_ALLOW_HTTP"), "true", StringComparison.OrdinalIgnoreCase);
bool requireHttps = string.Equals(Environment.GetEnvironmentVariable("CAMPUS_REQUIRE_HTTPS"), "true", StringComparison.OrdinalIgnoreCase)
    || (builder.Environment.IsProduction() && !allowHttp);
bool crossSiteCookies = string.Equals(Environment.GetEnvironmentVariable("CAMPUS_CROSS_SITE_COOKIES"), "true", StringComparison.OrdinalIgnoreCase);
int sessionDays = Math.Clamp(int.TryParse(Environment.GetEnvironmentVariable("CAMPUS_SESSION_DAYS"), out var parsedSessionDays) ? parsedSessionDays : 30, 1, 90);
AuthHelper.SessionDays = sessionDays;
AuthHelper.CookieSameSite = crossSiteCookies ? SameSiteMode.None : SameSiteMode.Lax;
AuthHelper.CookieRequireSecure = requireHttps || crossSiteCookies;

bool trustProxy = string.Equals(Environment.GetEnvironmentVariable("CAMPUS_TRUST_PROXY"), "true", StringComparison.OrdinalIgnoreCase);
var knownProxyRaw = (Environment.GetEnvironmentVariable("CAMPUS_KNOWN_PROXIES") ?? "")
    .Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
var knownNetworkRaw = (Environment.GetEnvironmentVariable("CAMPUS_KNOWN_NETWORKS") ?? "")
    .Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
bool enableForwardedHeaders = trustProxy || knownProxyRaw.Length > 0 || knownNetworkRaw.Length > 0;
ForwardedHeadersOptions? forwardedOptions = null;
if (enableForwardedHeaders) {
    forwardedOptions = new ForwardedHeadersOptions {
        ForwardedHeaders = ForwardedHeaders.XForwardedFor | ForwardedHeaders.XForwardedProto,
        // Only the hop appended by our own proxy is trusted; client-supplied XFF entries further left
        // must never become the rate-limit key.
        ForwardLimit = 1
    };
    foreach (var rawIp in knownProxyRaw) {
        if (IPAddress.TryParse(rawIp, out var ipAddr)) {
            forwardedOptions.KnownProxies.Add(ipAddr);
        } else {
            Console.Error.WriteLine($"[代理配置警告] 忽略无效的 CAMPUS_KNOWN_PROXIES 地址：{rawIp}");
        }
    }
    foreach (var rawNet in knownNetworkRaw) {
        if (System.Net.IPNetwork.TryParse(rawNet, out var ipNet)) {
            forwardedOptions.KnownIPNetworks.Add(ipNet);
        } else {
            Console.Error.WriteLine($"[代理配置警告] 忽略无效的 CAMPUS_KNOWN_NETWORKS 网段：{rawNet}");
        }
    }
    // ASP.NET Core 默认只信任本机回环地址发来的 X-Forwarded-For：反代在另一台机器或容器里时必须登记它的地址
    if (knownProxyRaw.Length == 0 && knownNetworkRaw.Length == 0) {
        Console.Error.WriteLine("[代理配置提示] CAMPUS_TRUST_PROXY=true 但未设置 CAMPUS_KNOWN_PROXIES / CAMPUS_KNOWN_NETWORKS：只有本机（127.0.0.1/::1）上的反向代理会被信任，其他机器上的反代转发的真实 IP 不会生效");
    }
}

var keyRepository = new CampusKeyRepository(Path.Combine(directory, "keys"));
builder.Services.AddDataProtection()
    .SetApplicationName("CampusAtlas")
    .AddKeyManagementOptions(o => o.XmlRepository = keyRepository);

var db = new Store(directory, builder.Configuration);

var corsOrigins = (Environment.GetEnvironmentVariable("CAMPUS_CORS_ORIGINS") ?? "")
    .Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
builder.Services.AddCors(options => {
    options.AddPolicy("campus_cors", policy => {
        if (corsOrigins.Length > 0) {
            policy.WithOrigins(corsOrigins).AllowAnyHeader().AllowAnyMethod().AllowCredentials();
        } else if (builder.Environment.IsDevelopment()) {
            policy.SetIsOriginAllowed(origin => {
                if (!Uri.TryCreate(origin, UriKind.Absolute, out var uri)) return false;
                return NetworkConfig.DevCorsHosts.Contains(uri.Host, StringComparer.OrdinalIgnoreCase);
            }).AllowAnyHeader().AllowAnyMethod().AllowCredentials();
        }
    });
});

builder.Services.AddAuthentication("campus").AddCookie("campus", o => {
    o.Cookie.Name = "campus.session";
    o.Cookie.SameSite = AuthHelper.CookieSameSite;
    o.Cookie.HttpOnly = true;
    o.Cookie.IsEssential = true;
    o.Cookie.SecurePolicy = AuthHelper.CookieRequireSecure ? CookieSecurePolicy.Always : CookieSecurePolicy.SameAsRequest;
    o.ExpireTimeSpan = TimeSpan.FromDays(sessionDays);
    o.SlidingExpiration = true;
    o.Events.OnValidatePrincipal = c => {
        var name = c.Principal?.Identity?.Name;
        var svClaim = c.Principal?.FindFirst("sv")?.Value;
        if (string.IsNullOrEmpty(name) || string.IsNullOrEmpty(svClaim)) {
            c.RejectPrincipal();
            return Task.CompletedTask;
        }
        var u = db.RequestUser(c.HttpContext, name);
        if (u == null || u.SessionVersion.ToString(CultureInfo.InvariantCulture) != svClaim || !u.IsActive) {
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

// 2. Daily 00:00:00 (Midnight UTC+8) automatic NTP standard time re-calibration worker
builder.Services.AddHostedService<MidnightNtpCalibrationWorker>();
// 3. Periodic background sweep for expired pending bookings, expired waitlists, and post-repair waitlist promotion
builder.Services.AddHostedService(_ => new WaitlistAndMaintenanceSweepWorker(db));

var app = builder.Build();
app.Lifetime.ApplicationStopped.Register(db.Dispose);

var llmKeyProtector = app.Services.GetRequiredService<IDataProtectionProvider>()
    .CreateProtector("CampusAtlas.LlmKey.v1");

LlmRuntimeConfig ResolveLlmConfig(State s) {
    bool enabled = s.IsLlmEnabled();
    string endpoint = s.LlmEndpoint;
    string model = s.LlmModel;
    string apiKey = "";
    var enc = s.GetMeta("ops.llmApiKeyEnc");
    if (!string.IsNullOrWhiteSpace(enc)) {
        try { apiKey = llmKeyProtector.Unprotect(enc); } catch { apiKey = ""; }
    }
    if (string.IsNullOrWhiteSpace(apiKey) && s.HasEnvLlmKey) {
        apiKey = Environment.GetEnvironmentVariable("CAMPUS_LLM_API_KEY") ?? "";
    }
    if (!string.IsNullOrWhiteSpace(endpoint) && State.ValidateLlmEndpoint(endpoint) != null) {
        enabled = false;
    }
    return new LlmRuntimeConfig(enabled, endpoint, model, apiKey);
}

static bool TryGetPermittedCaller(Store store, HttpContext ctx, string requiredPerm, out Account? caller) {
    caller = store.RequestUser(ctx, ctx.User.Identity?.Name);
    return State.HasPermission(caller, requiredPerm);
}

if (forwardedOptions != null) {
    app.UseForwardedHeaders(forwardedOptions);
}

if (requireHttps) {
    app.UseHsts();
    app.UseHttpsRedirection();
}

app.Use(async (c, next) => {
    c.Response.Headers["X-Content-Type-Options"] = "nosniff";
    c.Response.Headers["X-Frame-Options"] = "SAMEORIGIN";
    c.Response.Headers["Referrer-Policy"] = "strict-origin-when-cross-origin";
    c.Response.Headers["Content-Security-Policy"] = "frame-ancestors 'self'";

    if (c.Request.Path.StartsWithSegments(ApiRoutes.Prefix)) {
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

app.Use(async (c, next) => {
    if (c.Request.Path.StartsWithSegments(ApiRoutes.Prefix)
        && !ApiRoutes.PasswordGateExempt.Any(p => c.Request.Path.Equals(p, StringComparison.OrdinalIgnoreCase))
        && c.User.Identity?.IsAuthenticated == true) {
        var mustChange = db.RequestUser(c, c.User.Identity.Name)?.MustChangePassword == 1;
        if (mustChange) {
            c.Response.StatusCode = 403;
            await c.Response.WriteAsJsonAsync(new { error = "当前账号使用初始或临时密码，请先修改密码后再执行操作", mustChangePassword = true });
            return;
        }
    }
    await next();
});

// Authoritative NTP-calibrated standard time endpoint for RTT calibration & diagnostics
app.MapGet(ApiRoutes.Time, () => {
    var now = CampusClock.Now;
    return Results.Ok(new {
        utcNow = CampusClock.UtcNow.ToString("O", CultureInfo.InvariantCulture),
        campusNow = now.ToString("O", CultureInfo.InvariantCulture),
        epochMs = CampusClock.UtcNow.ToUnixTimeMilliseconds(),
        offsetMs = CampusClock.OffsetMilliseconds,
        source = CampusClock.Source,
        calibrated = CampusClock.IsCalibrated,
        lastCalibratedAt = CampusClock.LastCalibratedAt,
        lastTrigger = CampusClock.LastTrigger,
        warning = CampusClock.LastWarning
    });
});

// Lightweight session verification endpoint for Web & Mobile persistent login bootstrap (F-41) + App startup status & version push (§1)
app.MapGet(ApiRoutes.Session, async (HttpContext c) => {
    bool hadCookie = c.Request.Cookies.ContainsKey("campus.session");
    var latestVersion = db.Read(s => s.LatestAppVersion);
    if (c.User.Identity?.IsAuthenticated == true && !string.IsNullOrEmpty(c.User.Identity.Name)) {
        var u = db.RequestUser(c, c.User.Identity.Name);
        if (u != null && u.IsActive) {
            return Results.Ok(new {
                authenticated = true,
                expired = false,
                user = u.Name,
                role = u.Role,
                realName = u.RealName,
                accountStatus = "active",
                disableReasonCategory = "",
                mustChangePassword = u.MustChangePassword == 1,
                sessionDays = AuthHelper.SessionDays,
                latestAppVersion = latestVersion
            });
        }
        if (u != null && !u.IsActive) {
            if (hadCookie) await c.SignOutAsync("campus");
            var effStatus = u.EffectiveStatus;
            return Results.Ok(new {
                authenticated = false,
                expired = false,
                user = (string?)null,
                role = "",
                realName = "",
                accountStatus = effStatus,
                disableReasonCategory = effStatus == "disabled" ? State.FormatPublicDisableCategory(u.DisableReason) : "",
                mustChangePassword = false,
                sessionDays = AuthHelper.SessionDays,
                latestAppVersion = latestVersion
            });
        }
    }
    if (hadCookie) {
        await c.SignOutAsync("campus");
    }
    return Results.Ok(new {
        authenticated = false,
        expired = hadCookie,
        user = (string?)null,
        role = "",
        realName = "",
        accountStatus = "guest",
        disableReasonCategory = "",
        mustChangePassword = false,
        sessionDays = AuthHelper.SessionDays,
        latestAppVersion = latestVersion
    });
});

app.MapGet(ApiRoutes.Captcha, (HttpContext c) => {
    var ip = AuthHelper.ClientIp(c);
    if (!RateGuard.Allow($"captcha:ip:{ip}", maxCount: 20, windowSeconds: 60)) {
        return Results.Json(new { error = "验证码获取过于频繁，请稍后再试" }, statusCode: 429);
    }
    var cid = AuthHelper.EnsureClientCookie(c, AuthHelper.CookieRequireSecure);
    var purpose = AuthHelper.NormalizePurpose(c.Request.Query["purpose"]);
    var replaceId = c.Request.Query["replace"].ToString();
    var (id, bmpBase64) = CaptchaBank.Issue(ip, cid, purpose, replaceId);
    return Results.Ok(new { id, image = bmpBase64, purpose });
});

app.MapPost(ApiRoutes.Login, async (Credentials f, HttpContext c) => {
    var ip = AuthHelper.ClientIp(c);
    var accKey = (f.Name ?? "").Trim().ToLowerInvariant();
    if (!RateGuard.Allow($"login:ip:{ip}", maxCount: 10, windowSeconds: 60)) {
        return Results.Json(new { error = "登录尝试过于频繁，请 1 分钟后再试" }, statusCode: 429);
    }
    if (accKey.Length == 0 || string.IsNullOrEmpty(f.Password)) {
        return Results.Json(new { error = "请填写账号和密码" }, statusCode: 400);
    }
    // 已锁定时直接拒绝，不消耗验证码
    var accRate = $"login:acc:{accKey}";
    if (RateGuard.Count(accRate, windowSeconds: 60) >= 6) {
        return Results.Json(new { error = "登录尝试过于频繁，请 1 分钟后再试" }, statusCode: 429);
    }
    var cid = AuthHelper.ReadClientCookie(c);
    if (!CaptchaBank.VerifyAndConsume(f.CaptchaId, f.CaptchaCode, ip, cid, "login")) {
        return Results.Json(new { error = "图形验证码错误、已过期或用途不匹配，请刷新重试" }, statusCode: 400);
    }
    // 账号级锁定只统计通过验证码后的尝试；先原子占位再校验密码，并发请求不能一起越过上限，成功后退还名额
    if (!RateGuard.Allow(accRate, maxCount: 6, windowSeconds: 60)) {
        return Results.Json(new { error = "登录尝试过于频繁，请 1 分钟后再试" }, statusCode: 429);
    }
    var u = db.ReadUser(f.Name);
    bool passwordOk = u != null
        ? u.Verify(f.Password)
        : Account.Dummy.Verify(f.Password);
    if (!passwordOk || u == null) {
        return Results.Json(new { error = "账号或密码有误" }, statusCode: 401);
    }
    if (!u.IsActive) {
        var effStatus = u.EffectiveStatus;
        var errText = effStatus switch {
            "pending" => "账号注册申请正在等待审核，审核通过后方可登录",
            "rejected" => "账号注册申请未通过核验，如有疑问请联系管理员",
            "archived" => "该账号已归档注销，无法登录",
            _ => "该账号已被停用，如有疑问请联系管理员"
        };
        return Results.Json(new {
            error = errText,
            accountStatus = effStatus,
            disableReasonCategory = effStatus == "disabled" ? State.FormatPublicDisableCategory(u.DisableReason) : ""
        }, statusCode: 403);
    }
    RateGuard.Release(accRate);
    await AuthHelper.SignIn(c, u);
    return Results.Ok(new {
        mustChangePassword = u.MustChangePassword == 1,
        accountStatus = "active"
    });
});

app.MapPost(ApiRoutes.Register, async (RegisterInput f, HttpContext c) => {
    var ip = AuthHelper.ClientIp(c);
    if (!RateGuard.Allow($"reg:ip:{ip}", maxCount: 8, windowSeconds: 60)) {
        return Results.Json(new { error = "注册请求过于频繁，请稍后再试" }, statusCode: 429);
    }
    var role = string.IsNullOrWhiteSpace(f.Role) ? "student" : f.Role.Trim();
    Store.Check(role == "student", "自助注册仅开放学生账号，教师账号请由管理员创建开通");
    var userName = (f.Name ?? "").Trim();
    var pwd = f.Password ?? "";
    Store.Check(userName.Length is >= 2 and <= 32, "登录账号需 2 至 32 个字符");
    Store.Password(pwd, "登录密码");
    Store.PersonName(f.RealName, "真实姓名");
    var code = (f.Code ?? "").Trim();
    Store.Check(code.Length is >= 2 and <= 64, "请填写 2 至 64 位有效学号");
    var phone = (f.Phone ?? "").Trim();
    Store.Check(Store.IsMainlandMobile(phone), "请填写有效的大陆手机号");
    // 字段先校验，填错时不浪费验证码
    var cid = AuthHelper.ReadClientCookie(c);
    if (!CaptchaBank.VerifyAndConsume(f.CaptchaId, f.CaptchaCode, ip, cid, "register")) {
        return Results.Json(new { error = "图形验证码错误、已过期或用途不匹配，请刷新重试" }, statusCode: 400);
    }

    var created = Account.Create(userName, pwd, "student", f.RealName.Trim(), code, (f.ClassId ?? "").Trim(), phone);

    Account? registered = null;
    db.Change(s => {
        Store.Check(s.FindUser(userName) == null, "该登录账号或学号已被注册");
        Store.Check(!s.Users.Any(u => string.Equals(u.Code, code, StringComparison.OrdinalIgnoreCase)), "该登录账号或学号已被注册");
        var cls = s.ResolveClassStrict(created.ClassId, revealCandidates: false);
        Store.Check(cls != null && cls.Active == 1, "请选择有效的所属班级");
        created = created with { ClassId = cls!.Id };
        s.Users.Add(created);
        s.ClearStaffDepartments(created.Name);
        var classCourseCount = s.Courses.Count(x => string.Equals(x.ClassId, cls.Id, StringComparison.OrdinalIgnoreCase));
        s.TryNotifyUser(created.Name, "system", "欢迎加入校园数字孪生管理系统", $"您的学生账号已开通并绑定 {cls.Name}，系统已自动为您分发本班 {classCourseCount} 门课程至个人周课表。", "timetable", cls.Id);
        registered = created;
    });

    await AuthHelper.SignIn(c, registered!);
    return Results.Ok();
});

app.MapPost(ApiRoutes.Password, async (PasswordChange f, HttpContext c) => {
    var ip = AuthHelper.ClientIp(c);
    var userName = c.User.Identity?.Name ?? "";
    if (!RateGuard.Allow($"pwd:ip:{ip}", maxCount: 8, windowSeconds: 60)
        || !RateGuard.Allow($"pwd:acc:{userName.ToLowerInvariant()}", maxCount: 6, windowSeconds: 60)) {
        return Results.Json(new { error = "修改密码尝试过于频繁，请稍后再试" }, statusCode: 429);
    }
    var oldPwd = f.OldPassword ?? "";
    var newPwd = f.NewPassword ?? "";
    Store.Password(newPwd, "新密码");
    Store.Check(newPwd != oldPwd, "新密码不能与原密码相同");

    var current = db.Read(s => s.FindUser(userName));
    Store.Check(current != null && current.IsActive, "账号不存在或已停用");
    Store.Check(current!.Verify(oldPwd), "原密码不正确");

    var (newSalt, newHash) = Account.ComputePasswordHash(newPwd);

    Account? updated = null;
    db.Change(s => {
        var i = s.Users.FindIndex(u => string.Equals(u.Name, current.Name, StringComparison.OrdinalIgnoreCase));
        Store.Check(i >= 0, "账号不存在");
        var latest = s.Users[i];
        Store.Check(latest.IsActive, "账号已被管理员停用，无法修改密码");
        Store.Check(latest.Verify(oldPwd), "原密码校验已失效，请重新确认");
        updated = latest with {
            Salt = newSalt,
            Hash = newHash,
            MustChangePassword = 0,
            SessionVersion = latest.SessionVersion + 1
        };
        s.Users[i] = updated;
    });

    await AuthHelper.SignIn(c, updated!);
    return Results.Ok();
}).RequireAuthorization();

app.MapPost(ApiRoutes.Profile, (ProfileInput f, HttpContext c) => db.Change(s => {
    var i = s.Users.FindIndex(u => string.Equals(u.Name, c.User.Identity?.Name, StringComparison.OrdinalIgnoreCase));
    Store.Check(i >= 0, "账号不存在");
    var phone = (f.Phone ?? "").Trim();
    Store.Check(phone.Length == 0 || Store.IsMainlandMobile(phone), "请填写有效的大陆手机号");
    var real = string.IsNullOrWhiteSpace(f.RealName) ? s.Users[i].RealName : f.RealName.Trim();
    Store.PersonName(real, "姓名");
    s.Users[i] = s.Users[i] with { RealName = real, Phone = phone };
    var uid = s.Users[i].Name;
    for (int k = 0; k < s.Courses.Count; k++) {
        if (string.Equals(s.Courses[k].TeacherId, uid, StringComparison.OrdinalIgnoreCase)) {
            s.Courses[k] = s.Courses[k] with { Teacher = real };
        }
    }
    for (int k = 0; k < s.Announcements.Count; k++) {
        if (string.Equals(s.Announcements[k].AuthorId, uid, StringComparison.OrdinalIgnoreCase)) {
            s.Announcements[k] = s.Announcements[k] with { Author = real };
        }
    }
})).RequireAuthorization();

app.MapPost(ApiRoutes.Logout, async (HttpContext c) => {
    var name = c.User.Identity?.Name;
    if (!string.IsNullOrEmpty(name)) {
        db.Change(s => {
            var i = s.Users.FindIndex(u => string.Equals(u.Name, name, StringComparison.OrdinalIgnoreCase));
            if (i >= 0) s.Users[i] = s.Users[i] with { SessionVersion = s.Users[i].SessionVersion + 1 };
        }, bumpVersion: false);
    }
    await c.SignOutAsync("campus");
    return Results.Ok();
});

app.MapGet(ApiRoutes.State, (HttpContext c) => db.Read(s => {
    var now = CampusClock.Now;
    var today = DateOnly.FromDateTime(now.DateTime);
    var u = s.FindUser(c.User.Identity?.Name);
    var isSigned = u != null && u.IsActive;
    var isAdmin = isSigned && u!.Role == "admin";
    var isTeacher = isSigned && u!.Role == "teacher";
    var usersByKey = s.Users
        .DistinctBy(x => x.Name, StringComparer.OrdinalIgnoreCase)
        .ToDictionary(x => x.Name, x => x, StringComparer.OrdinalIgnoreCase);
    var teacherNames = s.Users
        .Where(x => x.Role == "teacher")
        .DistinctBy(x => x.Name, StringComparer.OrdinalIgnoreCase)
        .ToDictionary(x => x.Name, x => string.IsNullOrWhiteSpace(x.RealName) ? x.Name : x.RealName, StringComparer.OrdinalIgnoreCase);

    var courses = s.Courses.Select(x => {
        bool tDisabled = !string.IsNullOrEmpty(x.TeacherId)
            && usersByKey.TryGetValue(x.TeacherId, out var tu)
            && !tu.IsActive;
        var baseName = (!string.IsNullOrEmpty(x.TeacherId) && teacherNames.TryGetValue(x.TeacherId, out var tName))
            ? tName
            : x.Teacher;
        return new {
            x.Id,
            x.Room,
            x.Day,
            x.Start,
            x.End,
            x.Name,
            x.ClassId,
            TeacherId = isSigned ? x.TeacherId : "",
            Teacher = baseName,
            teacherDisabled = tDisabled,
            x.StartWeek,
            x.EndWeek,
            x.WeekType
        };
    }).ToArray();

    // Privacy isolation (F-18): anonymous callers receive NO teacher account IDs/employee codes, NO classSizes, NO active booking busy slots; non-admin signed users do not receive staff employee codes
    object[] teachers = isSigned
        ? s.Users
            .Where(x => x.Role == "teacher" && x.IsActive)
            .Select(x => (object)new {
                id = x.Name,
                name = string.IsNullOrWhiteSpace(x.RealName) ? x.Name : x.RealName,
                code = isAdmin ? x.Code : "",
                departmentIds = s.GetAccountDepartmentIds(x)
            }).ToArray()
        : [];

    bool canApproveBookings = isSigned && State.HasPermission(u, "booking:approve");
    bool canManageRepairs = isSigned && State.HasPermission(u, "repair:manage");
    bool canReadAnalytics = isSigned && State.HasPermission(u, "analytics:read");
    bool canRunEvac = isSigned && State.HasPermission(u, "evac:run");
    var effectivePerms = isSigned ? State.EffectivePermissions(u) : Array.Empty<string>();

    var bookingsView = isSigned
        ? s.Bookings
            .Where(b => canApproveBookings || canReadAnalytics || string.Equals(b.Owner, u!.Name, StringComparison.OrdinalIgnoreCase))
            .Select(b => new {
                b.Id,
                b.Room,
                b.Date,
                b.Start,
                b.End,
                b.Purpose,
                b.Owner,
                Status = s.EffectiveBookingStatus(b, now),
                b.Created,
                b.SeriesId
            }).ToArray()
        : [];

    object[] activeBusy = isSigned
        ? s.Bookings
            .Where(b => s.IsBookingOccupying(b, now))
            .Select(b => (object)new {
                b.Room,
                b.Date,
                b.Start,
                b.End,
                Status = s.EffectiveBookingStatus(b, now)
            }).ToArray()
        : [];

    var waitlistsView = isSigned
        ? s.Waitlists
            .Where(w => canApproveBookings || string.Equals(w.Owner, u!.Name, StringComparison.OrdinalIgnoreCase))
            .OrderByDescending(w => w.Created)
            .ToArray()
        : [];

    var bookingById = s.Bookings.DistinctBy(b => b.Id).ToDictionary(b => b.Id);
    var waitlistById = s.Waitlists.DistinctBy(w => w.Id).ToDictionary(w => w.Id);
    var userNotifications = isSigned
        ? s.Notifications
            .Where(n => string.Equals(n.Recipient, u!.Name, StringComparison.OrdinalIgnoreCase))
            .OrderByDescending(n => n.Created)
            .Select(n => new {
                n.Id, n.Recipient, n.Kind, n.Title, n.Body, n.TargetPage, n.TargetId, n.IsRead, n.Created,
                expired = State.NotificationExpired(n, bookingById, waitlistById, now)
            })
            .ToArray()
        : [];
    var unreadCount = userNotifications.Count(n => n.IsRead == 0 && !n.expired);

    var rawWeek = s.WeekOfDate(today);
    var activeWeek = Math.Clamp(rawWeek, 1, s.TotalWeeks);

    var classSizes = isSigned ? State.ClassSizesFor(s, u) : new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);

    var todayExam = s.ExamOn(today);
    var todayEvents = s.EventsOn(today).Select(e => new { e.Id, e.Title, e.StartDate, e.EndDate, e.Kind }).ToArray();

    var userGrade = isSigned && !string.IsNullOrEmpty(u!.ClassId)
        ? (s.Classes.FirstOrDefault(cl => string.Equals(cl.Id, u.ClassId, StringComparison.OrdinalIgnoreCase))?.Grade ?? "")
        : "";
    var announcementsView = s.Announcements
        .Select(a => {
            var schedStatus = State.AnnouncementScheduleStatus(a, now);
            var mine = isSigned && !string.IsNullOrEmpty(a.AuthorId) && string.Equals(a.AuthorId, u!.Name, StringComparison.OrdinalIgnoreCase);
            return new {
                a.Id,
                a.Title,
                a.Body,
                a.Author,
                a.Created,
                a.Pinned,
                // Account IDs are only revealed to admins and the author themselves (F-55).
                AuthorId = isAdmin || mine ? a.AuthorId : "",
                a.TargetScope,
                a.TargetValue,
                a.PublishAt,
                a.ExpiresAt,
                scheduleStatus = schedStatus,
                mine
            };
        })
        .Where(a => {
            if (isAdmin) return true;
            if (a.mine) return true;
            if (a.scheduleStatus != "已发布") return false;
            return s.AnnouncementMatchesUserScoped(a.TargetScope, a.TargetValue, isSigned ? u : null, userGrade);
        })
        .OrderByDescending(a => a.Pinned)
        .ThenByDescending(a => a.Created)
        .ToArray();

    return new {
        version = s.Version,
        updatedAt = s.UpdatedAt,
        serverTime = now.ToString("O", CultureInfo.InvariantCulture),
        timeCalibration = new {
            epochMs = CampusClock.UtcNow.ToUnixTimeMilliseconds(),
            offsetMs = CampusClock.OffsetMilliseconds,
            source = CampusClock.Source,
            calibrated = CampusClock.IsCalibrated,
            lastCalibratedAt = CampusClock.LastCalibratedAt,
            lastTrigger = CampusClock.LastTrigger,
            warning = CampusClock.LastWarning
        },
        semester = new {
            name = s.SemesterName,
            startDate = s.SemesterStartMonday.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
            totalWeeks = s.TotalWeeks,
            examStartWeek = s.ExamStartWeek,
            rawCurrentWeek = rawWeek,
            currentWeek = activeWeek,
            isOddWeek = activeWeek % 2 == 1,
            inSession = rawWeek >= 1 && rawWeek <= s.TotalWeeks,
            inExamPeriod = todayExam != null,
            activeExamTitle = todayExam?.Title ?? ""
        },
        // 建筑入口与应急集结点：存于 Meta「map.navigation」，未配置或格式不对时用内置默认值
        navigation = CampusNavigationData.For(s),
        // 限流阈值、LLM 是否配置、数据库类型只给管理员；其余人只拿预约与公告规则
        opsConfig = isAdmin
            ? (object)new {
                bookingAdvanceDays = s.BookingAdvanceDays,
                maxPendingBookings = s.MaxPendingBookingQuota,
                pendingExpireHours = s.PendingBookingExpireHours,
                announcementMaxChars = s.AnnouncementMaxChars,
                aiRatePerMin = s.AiQueryRatePerMin,
                llmConfigured = s.IsLlmConfigured(),
                supportsSnapshot = db.SupportsFileSnapshot
            }
            : new {
                bookingAdvanceDays = s.BookingAdvanceDays,
                maxPendingBookings = s.MaxPendingBookingQuota,
                pendingExpireHours = s.PendingBookingExpireHours,
                announcementMaxChars = s.AnnouncementMaxChars
            },
        calendarEvents = s.CalendarEvents.OrderBy(e => e.StartDate).ToArray(),
        todayEvents,
        departments = s.Departments
            .OrderBy(d => d.SortOrder)
            .ThenBy(d => d.Code, StringComparer.OrdinalIgnoreCase)
            .Select(d => new {
                d.Id,
                d.Code,
                d.Name,
                active = d.Active == 1,
                d.SortOrder,
                isSystem = d.IsUnassigned
            })
            .ToArray(),
        stage1MigrationReport = isAdmin ? s.BuildStage1GovernanceSummary() : null,
        accounts = isAdmin
            ? s.Users.Select(x => new {
                x.Name,
                x.Role,
                x.RealName,
                x.Code,
                x.ClassId,
                x.Phone,
                x.Permissions,
                status = x.EffectiveStatus,
                x.DisableReason,
                x.DisabledAt,
                departmentIds = s.GetAccountDepartmentIds(x)
            }).ToArray()
            : [],
        classSizes,
        teachers,
        user = isSigned ? u!.Name : null,
        admin = isAdmin,
        teacher = isTeacher,
        permissions = effectivePerms,
        mustChangePassword = isSigned && u!.MustChangePassword == 1,
        role = isSigned ? u!.Role : "",
        accountStatus = isSigned ? u!.EffectiveStatus : "guest",
        departmentIds = isSigned ? s.GetAccountDepartmentIds(u!) : Array.Empty<string>(),
        realName = isSigned ? u!.RealName : "",
        code = isSigned ? u!.Code : "",
        classId = isSigned ? u!.ClassId : "",
        phone = isSigned ? u!.Phone : "",
        notifications = userNotifications,
        unreadNotifications = unreadCount,
        s.Buildings,
        s.Rooms,
        courses,
        classes = s.Classes.Select(cl => {
            Account? ht = !string.IsNullOrEmpty(cl.HeadTeacherId) && usersByKey.TryGetValue(cl.HeadTeacherId, out var htu) ? htu : null;
            bool canSeeHtPhone = isSigned && (isAdmin
                || (ht != null && string.Equals(ht.Name, u!.Name, StringComparison.OrdinalIgnoreCase))
                || (u!.Role == "student" && string.Equals(u.ClassId, cl.Id, StringComparison.OrdinalIgnoreCase)));
            return new {
                cl.Id,
                cl.Name,
                cl.Grade,
                // 兼容别名：只读派生自唯一事实来源 Departments(cl.DepartmentId)
                Department = s.ClassDepartmentName(cl),
                cl.DepartmentId,
                HeadTeacherId = isSigned ? cl.HeadTeacherId : "",
                headTeacherName = isSigned && ht != null ? (string.IsNullOrWhiteSpace(ht.RealName) ? ht.Name : ht.RealName) : "",
                headTeacherPhone = canSeeHtPhone && ht != null ? ht.Phone : "",
                headTeacherDisabled = ht != null && !ht.IsActive,
                cl.Active
            };
        }).ToArray(),
        announcements = announcementsView,
        bookings = bookingsView,
        busy = activeBusy,
        waitlists = waitlistsView,
        // 照片原图不随轮询下发，前端按需请求 repair/photo
        repairs = isSigned
            ? s.Repairs
                .Where(r => canManageRepairs || canReadAnalytics || string.Equals(r.Owner, u!.Name, StringComparison.OrdinalIgnoreCase))
                .Select(r => new {
                    r.Id, r.Building, r.Room, r.Note, r.Owner, r.Created, r.Status, r.ExpectedEnd,
                    r.Category, r.Urgency, r.Rating, r.Feedback,
                    hasPhoto = !string.IsNullOrEmpty(r.PhotoData)
                })
                .ToArray()
            : [],
        maintenance = s.Repairs
            .Where(r => r.Status == "处理中" && s.IsRepairCurrentlyOrFutureActive(r, now))
            .Select(r => new { r.Room, r.Building, r.ExpectedEnd })
            .ToArray(),
        evacuationPlans = canRunEvac
            ? s.EvacuationPlans.OrderByDescending(p => p.Created).ToArray()
            : []
    };
}));

app.MapGet(ApiRoutes.RepairPhoto, (Guid id, HttpContext c) => {
    var photo = db.Read(s => {
        var u = s.FindUser(c.User.Identity?.Name);
        if (u == null || !u.IsActive) return null;
        var r = s.Repairs.FirstOrDefault(x => x.Id == id);
        if (r == null) return null;
        bool allowed = State.HasPermission(u, "repair:manage") || State.HasPermission(u, "analytics:read")
            || string.Equals(r.Owner, u.Name, StringComparison.OrdinalIgnoreCase);
        return allowed ? r.PhotoData : null;
    });
    return string.IsNullOrEmpty(photo)
        ? Results.Json(new { error = "照片不存在或无权查看" }, statusCode: 404)
        : Results.Ok(new { photoData = photo });
}).RequireAuthorization();

// C5: Cached real-time weather proxy with graceful offline fallback
app.MapGet(ApiRoutes.Weather, async (CancellationToken ct) => {
    var location = db.Read(s => s.WeatherLocation);
    var snapshot = await CampusWeatherService.GetWeatherAsync(location, ct);
    return Results.Ok(snapshot);
});

// D2 / §8.5: Head Teacher ("我的班级") student roster & contact view (strictly scoped to HeadTeacherId classes; audited on access)
app.MapGet(ApiRoutes.TeacherMyClasses, (HttpContext c) => {
    var callerName = c.User.Identity?.Name ?? "";
    var reqClassId = (c.Request.Query["classId"].ToString() ?? "").Trim();
    object? resultPayload = null;
    bool forbidden = false;
    bool unauthorized = false;
    db.Change(s => {
        var now = CampusClock.Now;
        var u = s.FindUser(callerName);
        if (u == null || !u.IsActive) {
            unauthorized = true;
            s.NoOp = true;
            return;
        }
        if (u.Role is not ("teacher" or "admin")) {
            forbidden = true;
            s.NoOp = true;
            return;
        }
        var targetClasses = s.Classes
            .Where(cl => cl.Active == 1 && (u.Role == "admin"
                ? (string.IsNullOrEmpty(reqClassId) ? !string.IsNullOrEmpty(cl.HeadTeacherId) : string.Equals(cl.Id, reqClassId, StringComparison.OrdinalIgnoreCase))
                : s.IsHeadTeacherOf(u, cl.Id)))
            .ToList();
        if (!string.IsNullOrEmpty(reqClassId) && u.Role != "admin" && !targetClasses.Any(cl => string.Equals(cl.Id, reqClassId, StringComparison.OrdinalIgnoreCase))) {
            forbidden = true;
            s.NoOp = true;
            return;
        }
        if (!string.IsNullOrEmpty(reqClassId)) {
            targetClasses = targetClasses.Where(cl => string.Equals(cl.Id, reqClassId, StringComparison.OrdinalIgnoreCase)).ToList();
        }
        var classItems = targetClasses.Select(cl => {
            var dept = s.FindDepartment(cl.DepartmentId);
            var students = s.Users
                .Where(stu => stu.Role == "student" && string.Equals(stu.ClassId, cl.Id, StringComparison.OrdinalIgnoreCase))
                .OrderBy(stu => stu.Code, StringComparer.OrdinalIgnoreCase)
                .ThenBy(stu => stu.Name, StringComparer.OrdinalIgnoreCase)
                .Select(stu => new {
                    name = stu.Name,
                    realName = stu.RealName,
                    code = stu.Code,
                    phone = stu.Phone,
                    status = stu.EffectiveStatus
                })
                .ToArray();
            var stuNames = students.Select(x => x.name).ToHashSet(StringComparer.OrdinalIgnoreCase);
            int pendingBookings = s.Bookings.Count(b => stuNames.Contains(b.Owner) && s.EffectiveBookingStatus(b, now) == "待审核");
            int courseCount = s.Courses.Count(cr => string.Equals(cr.ClassId, cl.Id, StringComparison.OrdinalIgnoreCase));
            return new {
                id = cl.Id,
                name = cl.Name,
                grade = cl.Grade,
                departmentId = cl.DepartmentId,
                departmentName = s.ClassDepartmentName(cl),
                studentCount = students.Length,
                pendingBookings,
                courseCount,
                students
            };
        }).ToArray();

        if (classItems.Length > 0 && RateGuard.Allow($"roster-audit:{u.Name.ToLowerInvariant()}", 12, 60)) {
            s.RecordAudit(u.Name, u.Role, "class.roster_view", "class",
                string.Join(",", classItems.Select(x => x.id)),
                $"班主任/管理员查阅所负责班级学生名册与联系方式（共 {classItems.Length} 个班）");
        } else {
            s.NoOp = true;
        }
        resultPayload = new { count = classItems.Length, classes = classItems };
    }, bumpVersion: false);

    if (unauthorized) return Results.Unauthorized();
    if (forbidden) return Results.Forbid();
    return Results.Ok(resultPayload);
}).RequireAuthorization();

// A3: Standard RFC 5545 .ics calendar export (expanded by semester week, odd/even parity, skipping statutory holidays)
app.MapGet(ApiRoutes.TimetableIcs, (HttpContext c) => db.Read(s => {
    var u = s.FindUser(c.User.Identity?.Name);
    if (u == null || !u.IsActive) return Results.Unauthorized();
    var reqClass = (c.Request.Query["classId"].ToString() ?? "").Trim();
    var reqTeacher = (c.Request.Query["teacherId"].ToString() ?? "").Trim();
    var reqRoom = (c.Request.Query["roomId"].ToString() ?? "").Trim();

    IEnumerable<Course> query = s.Courses;
    string calLabel = s.SemesterName;
    if (!string.IsNullOrEmpty(reqRoom)) {
        query = query.Where(x => string.Equals(x.Room, reqRoom, StringComparison.OrdinalIgnoreCase));
        calLabel = $"{s.RoomLabel(reqRoom)} 课表";
    } else if (u.Role == "admin" || State.HasPermission(u, "course:write")) {
        if (!string.IsNullOrEmpty(reqClass)) {
            query = query.Where(x => string.Equals(x.ClassId, reqClass, StringComparison.OrdinalIgnoreCase));
            calLabel = $"{s.ClassLabel(reqClass)} 课表";
        } else if (!string.IsNullOrEmpty(reqTeacher)) {
            query = query.Where(x => string.Equals(x.TeacherId, reqTeacher, StringComparison.OrdinalIgnoreCase));
            calLabel = $"{reqTeacher} 授课课表";
        }
    } else if (u.Role == "teacher") {
        if (!string.IsNullOrEmpty(reqClass)) {
            Store.Check(
                s.IsHeadTeacherOf(u, reqClass)
                || s.Courses.Any(x => string.Equals(x.TeacherId, u.Name, StringComparison.OrdinalIgnoreCase) && string.Equals(x.ClassId, reqClass, StringComparison.OrdinalIgnoreCase)),
                "仅班主任或本班任课教师可导出该班课表");
            query = query.Where(x => string.Equals(x.ClassId, reqClass, StringComparison.OrdinalIgnoreCase));
            calLabel = $"{s.ClassLabel(reqClass)} 课表";
        } else {
            query = query.Where(x => string.Equals(x.TeacherId, u.Name, StringComparison.OrdinalIgnoreCase));
            calLabel = $"{(string.IsNullOrWhiteSpace(u.RealName) ? u.Name : u.RealName)} 授课课表";
        }
    } else {
        query = query.Where(x => string.Equals(x.ClassId, u.ClassId, StringComparison.OrdinalIgnoreCase));
        calLabel = $"{s.ClassLabel(u.ClassId)} 课表";
    }

    static string EscIcs(string v) => (v ?? "")
        .Replace("\\", "\\\\")
        .Replace(";", "\\;")
        .Replace(",", "\\,")
        .Replace("\r\n", "\\n")
        .Replace("\r", "\\n")
        .Replace("\n", "\\n");

    var sb = new StringBuilder();
    sb.Append("BEGIN:VCALENDAR\r\n");
    sb.Append("VERSION:2.0\r\n");
    sb.Append("PRODID:-//CampusAtlas//Campus Digital Twin//ZH\r\n");
    sb.Append("CALSCALE:GREGORIAN\r\n");
    sb.Append("METHOD:PUBLISH\r\n");
    sb.Append($"X-WR-CALNAME:{EscIcs(calLabel)}\r\n");
    sb.Append("X-WR-TIMEZONE:Asia/Shanghai\r\n");

    var stampUtc = CampusClock.UtcNow.ToString("yyyyMMdd'T'HHmmss'Z'", CultureInfo.InvariantCulture);
    var teacherNames = s.Users
        .Where(x => x.Role == "teacher")
        .DistinctBy(x => x.Name, StringComparer.OrdinalIgnoreCase)
        .ToDictionary(x => x.Name, x => string.IsNullOrWhiteSpace(x.RealName) ? x.Name : x.RealName, StringComparer.OrdinalIgnoreCase);

    foreach (var crs in query.OrderBy(x => x.Day).ThenBy(x => x.Start)) {
        var tDisplay = !string.IsNullOrEmpty(crs.TeacherId) && teacherNames.TryGetValue(crs.TeacherId, out var tn) ? tn : crs.Teacher;
        var loc = s.RoomLabel(crs.Room);
        var cls = s.ClassLabel(crs.ClassId);
        int endW = Math.Min(crs.EndWeek, s.TotalWeeks);
        for (int w = Math.Max(1, crs.StartWeek); w <= endW; w++) {
            if (!State.CourseMatchesWeek(crs.StartWeek, crs.EndWeek, crs.WeekType, w)) continue;
            var date = s.SemesterStartMonday.AddDays((w - 1) * 7 + (crs.Day - 1));
            if (s.HolidayOn(date) != null) continue;
            var dtStart = $"{date:yyyyMMdd}T{crs.Start / 60:D2}{crs.Start % 60:D2}00";
            var dtEnd = $"{date:yyyyMMdd}T{crs.End / 60:D2}{crs.End % 60:D2}00";
            sb.Append("BEGIN:VEVENT\r\n");
            // 课程 Id 来自导入数据，UID 只保留安全字符，避免换行或分号破坏日历结构
            sb.Append($"UID:campus-{new string(crs.Id.Where(ch => char.IsAsciiLetterOrDigit(ch) || ch is '-' or '_' or '.').ToArray())}-w{w}@campusatlas\r\n");
            sb.Append($"DTSTAMP:{stampUtc}\r\n");
            sb.Append($"DTSTART;TZID=Asia/Shanghai:{dtStart}\r\n");
            sb.Append($"DTEND;TZID=Asia/Shanghai:{dtEnd}\r\n");
            sb.Append($"SUMMARY:{EscIcs(crs.Name)}\r\n");
            sb.Append($"LOCATION:{EscIcs(loc)}\r\n");
            sb.Append($"DESCRIPTION:{EscIcs($"第{w}周 · 任课教师：{tDisplay} · 班级：{cls} · 学期：{s.SemesterName}")}\r\n");
            sb.Append("END:VEVENT\r\n");
        }
    }
    sb.Append("END:VCALENDAR\r\n");
    var bytes = Encoding.UTF8.GetBytes(sb.ToString());
    return Results.File(bytes, "text/calendar; charset=utf-8", "campus-timetable.ics");
})).RequireAuthorization();

// Supports single booking AND periodic weekly booking (`repeatWeeks`: 1..8) with unified quota, SeriesId, date/length guards, and per-week report (F-14, F-15)
app.MapPost(ApiRoutes.Book, (BookingInput f, HttpContext c) => {
    const int MaxRepeatWeeks = 8;
    const int MaxBookingPurposeLength = 260;

    var now = CampusClock.Now;
    var today = CampusClock.Today;

    Store.Check(!f.RepeatWeeks.HasValue || f.RepeatWeeks.Value is >= 1 and <= MaxRepeatWeeks,
        $"周期预约周数须在 1 至 {MaxRepeatWeeks} 周之间");
    int repeat = f.RepeatWeeks ?? 1;
    Store.Check(f.Date >= today, "请选择今天或以后的日期");
    Store.Slot(f.Start, f.End);
    if (f.Date == today) {
        Store.Check(f.Start > CampusClock.MinutesNow, "不能预约今天已开始或已过去的时段");
    }
    Store.Text(f.Purpose, max: MaxBookingPurposeLength, label: "预约用途");

    var owner = c.User.Identity!.Name!;
    var isAdmin = c.User.IsInRole("admin");
    var targetDates = Enumerable.Range(0, repeat).Select(k => f.Date.AddDays(k * 7)).ToList();
    var weekResults = new List<object>();
    var conflictMessages = new List<string>();
    string seriesId = "";
    long nextVer = 0;
    string nextUpdatedAt = "";
    bool hasConflict = false;

    db.Change(s => {
        // E7: Respect dynamic operational thresholds from Meta config
        int maxAdvanceDays = s.BookingAdvanceDays;
        int maxPendingQuota = s.MaxPendingBookingQuota;
        var maxAllowedDate = today.AddDays(maxAdvanceDays);
        Store.Check(f.Date <= maxAllowedDate, $"仅支持提前预约未来 {maxAdvanceDays} 天内的时段");
        var lastDate = f.Date.AddDays((repeat - 1) * 7);
        Store.Check(lastDate <= maxAllowedDate, $"周期预约末次日期（{lastDate:yyyy-MM-dd}）超出未来 {maxAdvanceDays} 天可预约范围");

        s.SweepExpiredBookings(now);
        var roomObj = s.Rooms.FirstOrDefault(r => r.Id == f.Room);
        Store.Check(roomObj != null, "教室不存在");
        Store.Check(s.IsBookableRoom(roomObj!), "只有教室、自习室、研讨室和图书馆可以预约");

        if (!isAdmin) {
            var pendingCount = s.Bookings.Count(b =>
                string.Equals(b.Owner, owner, StringComparison.OrdinalIgnoreCase)
                && s.EffectiveBookingStatus(b, now) == "待审核");
            Store.Check(pendingCount + repeat <= maxPendingQuota,
                $"当前已有 {pendingCount} 条待审核预约，本次申请 {repeat} 条将超出待审核配额上限（最多同时 {maxPendingQuota} 条待审）");
        }

        for (int k = 0; k < targetDates.Count; k++) {
            var dt = targetDates[k];
            var examEv = !isAdmin ? s.ExamOn(dt) : null;
            if (examEv != null && s.IsTeachingRoom(roomObj!)) {
                var reason = $"处于考试周（{examEv.Title}），教学教室已统一用于考场安排";
                weekResults.Add(new { weekIndex = k + 1, date = dt.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), ok = false, message = reason });
                conflictMessages.Add($"{dt:yyyy-MM-dd}：{reason}");
                hasConflict = true;
            } else if (s.Conflict(f.Room, dt, f.Start, f.End, now)) {
                var reason = "该时段已被课程、预约或维护工单占用";
                weekResults.Add(new { weekIndex = k + 1, date = dt.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), ok = false, message = reason });
                conflictMessages.Add($"{dt:yyyy-MM-dd}：{reason}");
                hasConflict = true;
            } else if (!isAdmin && s.HasOtherQueuedWaitlist(f.Room, dt, f.Start, f.End, owner)) {
                // 空出的时段先归排在前面的候补，直接预约不能插队
                var reason = "该时段已有人在候补，请加入候补队列";
                weekResults.Add(new { weekIndex = k + 1, date = dt.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), ok = false, message = reason });
                conflictMessages.Add($"{dt:yyyy-MM-dd}：{reason}");
                hasConflict = true;
            } else {
                weekResults.Add(new { weekIndex = k + 1, date = dt.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), ok = true, message = "可预约" });
            }
        }

        if (hasConflict) {
            return;
        }

        seriesId = repeat > 1 ? Guid.NewGuid().ToString("N") : "";
        var cleanPurpose = f.Purpose.Trim();
        Guid firstId = Guid.Empty;
        weekResults.Clear();
        for (int k = 0; k < targetDates.Count; k++) {
            var dt = targetDates[k];
            var bid = Guid.NewGuid();
            if (firstId == Guid.Empty) firstId = bid;
            var purposeText = repeat > 1 ? $"{cleanPurpose}（周期第{k + 1}/{repeat}周）" : cleanPurpose;
            s.Bookings.Add(new(bid, f.Room, dt, f.Start, f.End, purposeText, owner, "待审核", now, seriesId));
            weekResults.Add(new { weekIndex = k + 1, bookingId = bid, date = dt.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), ok = true, message = "已提交待审核" });
        }

        var summary = repeat > 1
            ? $"{owner} 提交了周期预约（{f.Date:yyyy-MM-dd} 起连续 {repeat} 周 · {State.FormatClock(f.Start)}-{State.FormatClock(f.End)}）"
            : $"{owner} 申请预约 {s.RoomLabel(f.Room)}（{f.Date:yyyy-MM-dd} {State.FormatClock(f.Start)}-{State.FormatClock(f.End)}）：{cleanPurpose}";
        s.TryNotifyPermission("booking:approve", "booking", "新教室预约待审核", summary, "bookings", firstId.ToString(), excludeUser: owner);
        s.RecordAudit(owner, c.User.FindFirst(ClaimTypes.Role)?.Value ?? "user", "booking.create", "booking", firstId.ToString(), summary);
        s.TouchVersion();
        nextVer = s.Version;
        nextUpdatedAt = s.UpdatedAt;
    }, bumpVersion: false);

    if (hasConflict) {
        return Results.Json(new {
            error = repeat > 1
                ? $"周期预约存在 {conflictMessages.Count} 周冲突，无法整批提交：{string.Join("；", conflictMessages.Take(3))}"
                : conflictMessages[0],
            results = weekResults
        }, statusCode: 409);
    }

    return Results.Ok(new {
        version = nextVer,
        updatedAt = nextUpdatedAt,
        seriesId,
        createdCount = targetDates.Count,
        results = weekResults
    });
}).RequireAuthorization();

app.MapPost(ApiRoutes.BookCancel, (CancelBookingInput f, HttpContext c) => {
    int cancelledCount = 0;
    long nextVer = 0;
    string nextUpdatedAt = "";
    db.Change(s => {
        var now = CampusClock.Now;
        s.SweepExpiredBookings(now);
        var i = s.Bookings.FindIndex(b => b.Id == f.Id);
        Store.Check(i >= 0, "预约记录不存在");
        var b = s.Bookings[i];
        var caller = c.User.Identity?.Name ?? "";
        bool isAdmin = c.User.IsInRole("admin");
        Store.Check(isAdmin || string.Equals(b.Owner, caller, StringComparison.OrdinalIgnoreCase), "无权取消他人预约");
        bool cancelSeries = f.CancelSeries == true && !string.IsNullOrEmpty(b.SeriesId);
        // 整组取消按组内仍可取消的记录判断，不被点开的那一条（可能已结束或已拒绝）挡住
        if (!cancelSeries) {
            Store.Check(b.Status is "待审核" or "已通过", "仅待审核或已通过的预约可取消");
            Store.Check(!State.BookingEnded(b, now), "预约时段已结束，不能再取消");
        }

        var freedSlots = new HashSet<(string Room, DateOnly Date)>();
        if (cancelSeries) {
            for (int k = 0; k < s.Bookings.Count; k++) {
                var item = s.Bookings[k];
                if (item.SeriesId == b.SeriesId
                    && string.Equals(item.Owner, b.Owner, StringComparison.OrdinalIgnoreCase)
                    && (isAdmin || string.Equals(item.Owner, caller, StringComparison.OrdinalIgnoreCase))
                    && item.Status is "待审核" or "已通过"
                    && !State.BookingEnded(item, now)) {
                    s.Bookings[k] = item with { Status = "已取消" };
                    freedSlots.Add((item.Room, item.Date));
                    cancelledCount++;
                }
            }
            Store.Check(cancelledCount > 0, "这组周期预约没有可取消的记录");
            if (isAdmin && !string.Equals(b.Owner, caller, StringComparison.OrdinalIgnoreCase)) {
                s.TryNotifyUser(b.Owner, "booking", "周期预约已被管理员整组取消", $"您预约的 {s.RoomLabel(b.Room)} 周期预约（共 {cancelledCount} 周）已被管理员整组取消释放。", "bookings", b.Id.ToString());
            }
        } else {
            s.Bookings[i] = b with { Status = "已取消" };
            freedSlots.Add((b.Room, b.Date));
            cancelledCount = 1;
            if (isAdmin && !string.Equals(b.Owner, caller, StringComparison.OrdinalIgnoreCase)) {
                s.TryNotifyUser(b.Owner, "booking", "预约已被管理员取消", $"您预约的 {s.RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {State.FormatClock(b.Start)}-{State.FormatClock(b.End)}）已被取消释放。", "bookings", b.Id.ToString());
            }
        }

        s.RecordAudit(caller, isAdmin ? "admin" : (s.FindUser(caller)?.Role ?? ""), "booking.cancel", "booking", b.Id.ToString(),
            $"取消预约 {s.RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {State.FormatClock(b.Start)}-{State.FormatClock(b.End)}，申请人 {b.Owner}，共 {cancelledCount} 条）");
        // Immediately check & promote waitlisted users waiting on all freed room & date slots (F-10)
        foreach (var (rm, dt) in freedSlots) {
            s.PromoteWaitlistForRoomDate(rm, dt, now);
        }
        s.TouchVersion();
        nextVer = s.Version;
        nextUpdatedAt = s.UpdatedAt;
    }, bumpVersion: false);

    return Results.Ok(new { version = nextVer, updatedAt = nextUpdatedAt, cancelledCount });
}).RequireAuthorization();

// Join Waitlist when a room slot is occupied; automatically promotes & notifies upon cancellation/release (F-10, F-14)
app.MapPost(ApiRoutes.Waitlist, (BookingInput f, HttpContext c) => db.Change(s => {
    var now = CampusClock.Now;
    var today = CampusClock.Today;
    s.SweepExpiredBookings(now);
    var roomObj = s.Rooms.FirstOrDefault(r => r.Id == f.Room);
    Store.Check(roomObj != null, "教室不存在");
    Store.Check(s.IsBookableRoom(roomObj!), "只有教室、自习室、研讨室和图书馆可以预约");
    Store.Check(f.Date >= today, "请选择今天或以后的日期");
    Store.Check(f.Date <= today.AddDays(s.BookingAdvanceDays), $"仅支持候补未来 {s.BookingAdvanceDays} 天内的时段");
    Store.Slot(f.Start, f.End);
    if (f.Date == today) {
        Store.Check(f.Start > CampusClock.MinutesNow, "不能候补今天已开始或已过去的时段");
    }
    if (!c.User.IsInRole("admin")) {
        var examEv = s.ExamOn(f.Date);
        Store.Check(examEv == null || !s.IsTeachingRoom(roomObj!),
            $"日期 {f.Date:yyyy-MM-dd} 处于考试周（{examEv?.Title}），教学教室不开放候补预约");
    }
    Store.Text(f.Purpose, max: 260, label: "候补用途");
    var owner = c.User.Identity!.Name!;
    Store.Check(s.Conflict(f.Room, f.Date, f.Start, f.End, now), "当前时段处于空闲状态，可直接提交预约无需候补");
    Store.Check(!s.Bookings.Any(b => string.Equals(b.Owner, owner, StringComparison.OrdinalIgnoreCase) && b.Room == f.Room && b.Date == f.Date && b.Start < f.End && b.End > f.Start && s.IsBookingOccupying(b, now)), "您在该时段已有生效或待审预约");
    Store.Check(!s.Waitlists.Any(w => string.Equals(w.Owner, owner, StringComparison.OrdinalIgnoreCase) && w.Status == "候补中" && w.Room == f.Room && w.Date == f.Date && w.Start < f.End && w.End > f.Start), "您已在该时段的候补队列中");
    var myWaitCount = s.Waitlists.Count(w => string.Equals(w.Owner, owner, StringComparison.OrdinalIgnoreCase) && w.Status == "候补中");
    Store.Check(myWaitCount < 5, "每人最多同时保留 5 条候补申请");

    var wid = Guid.NewGuid();
    s.Waitlists.Add(new(wid, f.Room, f.Date, f.Start, f.End, f.Purpose.Trim(), owner, "候补中", now));
    s.TryNotifyUser(owner, "booking", "已加入教室候补队列", $"您已加入 {s.RoomLabel(f.Room)}（{f.Date:yyyy-MM-dd} {State.FormatClock(f.Start)}-{State.FormatClock(f.End)}）候补，一旦原占用释放将立即通知并为您自动递补。", "bookings", wid.ToString());
})).RequireAuthorization();

app.MapPost(ApiRoutes.WaitlistCancel, (IdInput f, HttpContext c) => db.Change(s => {
    var i = s.Waitlists.FindIndex(w => w.Id == f.Id);
    Store.Check(i >= 0 && s.Waitlists[i].Status == "候补中", "候补记录不存在或状态已变化");
    var caller = c.User.Identity?.Name ?? "";
    Store.Check(c.User.IsInRole("admin") || string.Equals(s.Waitlists[i].Owner, caller, StringComparison.OrdinalIgnoreCase), "无权取消他人候补");
    var w = s.Waitlists[i];
    s.Waitlists[i] = w with { Status = "已取消" };
    // 暂缓中的队首退出后，后面的候补可能马上能递补
    s.PromoteWaitlistForRoomDate(w.Room, w.Date, CampusClock.Now);
})).RequireAuthorization();

// B7: Enhanced repair submission with category, urgency, optional compressed photo, and duplicate open-ticket warning
app.MapPost(ApiRoutes.Repair, (RepairInput f, HttpContext c) => {
    Store.Text(f.Note, max: 300, label: "故障描述");
    var room = (f.Room ?? "").Trim();
    var category = string.IsNullOrWhiteSpace(f.Category) ? "其他" : f.Category.Trim();
    Store.Check(category.Length <= 32, "故障分类不能超过 32 字");
    var urgency = string.IsNullOrWhiteSpace(f.Urgency) ? "一般" : f.Urgency.Trim();
    Store.Check(urgency is "一般" or "加急" or "紧急", "紧急程度须为 一般、加急 或 紧急");
    var photo = (f.PhotoData ?? "").Trim();
    if (photo.Length > 0) {
        Store.Check(photo.Length <= 320_000 && RepairPhoto.IsValid(photo), "报修照片须为 JPG/PNG/WebP 格式且压缩后不超过 240KB");
    }

    int dupCount = 0;
    string dupNote = "";
    bool blockedByDup = false;
    long nextVer = 0;
    string nextUpdatedAt = "";
    var owner = c.User.Identity!.Name!;

    db.Change(s => {
        Store.Check(
            s.Buildings.Any(b => b.Id == f.Building)
            && (room == "" || s.Rooms.Any(r => r.Id == room && r.Building == f.Building)),
            "报修位置无效");
        var openDups = s.Repairs
            .Where(r => r.Building == f.Building && r.Room == room && r.Status != "已完成")
            .ToList();
        if (openDups.Count > 0 && f.AllowDuplicate != true) {
            blockedByDup = true;
            dupCount = openDups.Count;
            dupNote = openDups[0].Note;
            return;
        }
        var repairId = Guid.NewGuid();
        s.Repairs.Add(new(repairId, f.Building, room, f.Note.Trim(), owner, CampusClock.Now, "待处理", "", category, urgency, photo, 0, ""));
        var loc = room == "" ? s.BuildingLabel(f.Building) : s.RoomLabel(room);
        var urgPrefix = urgency == "一般" ? "" : $"【{urgency}】";
        s.TryNotifyPermission("repair:manage", "repair", $"{urgPrefix}新设施报修工单（{category}）", $"{owner} 提交报修（{loc}）：{f.Note.Trim()}", "repairs", repairId.ToString(), excludeUser: owner);
        s.TouchVersion();
        nextVer = s.Version;
        nextUpdatedAt = s.UpdatedAt;
    }, bumpVersion: false);

    if (blockedByDup) {
        return Results.Json(new {
            error = $"该位置当前已有 {dupCount} 条未完成的报修工单（如：{dupNote}），确认重复提交请点击「仍然提交」。",
            duplicate = true,
            duplicateCount = dupCount,
            existingNote = dupNote
        }, statusCode: 409);
    }
    return Results.Ok(new { version = nextVer, updatedAt = nextUpdatedAt });
}).RequireAuthorization();

// B7: Owner/admin satisfaction rating & feedback on completed repair tickets
app.MapPost(ApiRoutes.RepairRate, (RepairRateInput f, HttpContext c) => db.Change(s => {
    var i = s.Repairs.FindIndex(r => r.Id == f.Id);
    Store.Check(i >= 0, "报修工单不存在");
    var cur = s.Repairs[i];
    var caller = c.User.Identity?.Name ?? "";
    Store.Check(
        c.User.IsInRole("admin") || string.Equals(cur.Owner, caller, StringComparison.OrdinalIgnoreCase),
        "仅报修提交人本人或管理员可评价该工单");
    Store.Check(cur.Status == "已完成", "仅已完成的报修工单可提交评价");
    Store.Check(cur.Rating == 0, "该工单已经评价过");
    Store.Check(f.Rating is >= 1 and <= 5, "评分须在 1 至 5 星之间");
    var fb = (f.Feedback ?? "").Trim();
    Store.Check(fb.Length <= 500, "评价说明不能超过 500 字");
    s.Repairs[i] = cur with { Rating = f.Rating, Feedback = fb };
    var loc = string.IsNullOrEmpty(cur.Room) ? s.BuildingLabel(cur.Building) : s.RoomLabel(cur.Room);
    // 管理员代评不再通知管理员自己这一方
    if (string.Equals(cur.Owner, caller, StringComparison.OrdinalIgnoreCase)) {
        s.TryNotifyPermission("repair:manage", "repair", $"报修工单收到 {f.Rating} 星评价", $"{caller} 对「{loc} · {cur.Note}」给出了 {f.Rating} 星评价{(fb.Length > 0 ? $"：{fb}" : "")}。", "repairs", cur.Id.ToString(), excludeUser: caller);
    }
})).RequireAuthorization();

const int MaxPinnedAnnouncements = State.MaxPinnedAnnouncements;

static (string Scope, string Value, string PubAt, string ExpAt) ValidateAnnouncementTargeting(
    State s, string? rawScope, string? rawValue, string? rawPub, string? rawExp) {
    var scope = string.IsNullOrWhiteSpace(rawScope) ? "all" : rawScope.Trim().ToLowerInvariant();
    Store.Check(scope is "all" or "grade" or "class", "投放范围须为 all（全校）、grade（指定年级）或 class（指定班级）");
    var val = (rawValue ?? "").Trim();
    if (scope == "all") {
        val = "";
    } else if (scope == "grade") {
        Store.Check(val.Length is >= 2 and <= 32, "定向年级不能为空（例如 2023 或 2024）");
    } else if (scope == "class") {
        var resolved = s.ResolveClass(val);
        Store.Check(resolved != null, $"定向班级不存在：{val}");
        val = resolved!.Id;
    }

    string pubStr = "";
    DateTimeOffset pubDt = default;
    if (!string.IsNullOrWhiteSpace(rawPub)) {
        Store.Check(CampusClock.TryParseExpectedEnd(rawPub, out pubDt), "定时发布时间格式无效，请使用 yyyy-MM-dd HH:mm");
        pubStr = pubDt.ToString("O", CultureInfo.InvariantCulture);
    }

    string expStr = "";
    DateTimeOffset expDt = default;
    if (!string.IsNullOrWhiteSpace(rawExp)) {
        Store.Check(CampusClock.TryParseExpectedEnd(rawExp, out expDt), "自动下架时间格式无效，请使用 yyyy-MM-dd HH:mm");
        expStr = expDt.ToString("O", CultureInfo.InvariantCulture);
    }

    if (pubStr.Length > 0 && expStr.Length > 0) {
        Store.Check(expDt > pubDt, "自动下架时间必须晚于定时发布时间");
    }
    return (scope, val, pubStr, expStr);
}

// 教师公告只能投放给本人有授课安排或担任班主任的班级；管理员与其他获授权角色不受此限制
static void CheckTeacherAnnouncementScope(State s, Account? u, string scope, string classId) {
    if (u == null || u.Role != "teacher") return;
    Store.Check(scope == "class", "教师公告只能发布给本人授课或担任班主任的班级");
    Store.Check(
        s.IsHeadTeacherOf(u, classId)
        || s.Courses.Any(x =>
            string.Equals(x.TeacherId, u.Name, StringComparison.OrdinalIgnoreCase)
            && string.Equals(x.ClassId, classId, StringComparison.OrdinalIgnoreCase)),
        "只能向本人授课或担任班主任的班级发布公告");
}

app.MapPost(ApiRoutes.Announce, (AnnounceInput f, HttpContext c) => db.Change(s => {
    var now = CampusClock.Now;
    var authorId = c.User.Identity!.Name!;
    var authorUser = s.FindUser(authorId);
    Store.Check(State.HasPermission(authorUser, "announce:write"), "当前账号无公告发布权限");
    Store.Text(f.Title, max: 300, label: "公告标题");
    Store.Text(f.Body, max: s.AnnouncementMaxChars, label: "公告正文");
    var (scope, targetVal, pubStr, expStr) = ValidateAnnouncementTargeting(s, f.TargetScope, f.TargetValue, f.PublishAt, f.ExpiresAt);
    CheckTeacherAnnouncementScope(s, authorUser, scope, targetVal);
    var authorDisplay = authorUser != null && !string.IsNullOrWhiteSpace(authorUser.RealName) ? authorUser.RealName : authorId;
    var annId = Guid.NewGuid();
    int pinned = f.Pinned != 0 ? 1 : 0;
    if (pinned == 1) {
        Store.Check(s.Announcements.Count(a => a.Pinned == 1 && State.AnnouncementScheduleStatus(a, now) != "已下架") < MaxPinnedAnnouncements, $"最多同时置顶 {MaxPinnedAnnouncements} 条公告，请先取消其他置顶公告");
    }
    var ann = new Announcement(annId, f.Title.Trim(), f.Body.Trim(), authorDisplay, now, pinned, authorId, scope, targetVal, pubStr, expStr);
    s.Announcements.Add(ann);
    s.RecordAudit(authorId, authorUser?.Role ?? "teacher", "announce.create", "announcement", annId.ToString(), $"发布公告《{ann.Title}》（范围：{scope}）");

    if (State.AnnouncementScheduleStatus(ann, now) == "已发布") {
        s.NotifyAnnouncement(ann);
    }
})).RequireAuthorization();

app.MapPost(ApiRoutes.AnnounceUpdate, (AnnounceUpdateInput f, HttpContext c) => db.Change(s => {
    var i = s.Announcements.FindIndex(a => a.Id == f.Id);
    Store.Check(i >= 0, "公告不存在");
    var cur = s.Announcements[i];
    var caller = c.User.Identity?.Name ?? "";
    var callerUser = s.FindUser(caller);
    Store.Check(
        c.User.IsInRole("admin")
        || (!string.IsNullOrEmpty(cur.AuthorId) && string.Equals(cur.AuthorId, caller, StringComparison.OrdinalIgnoreCase)),
        "仅管理员或发布人本人可编辑该公告");
    var nextTitle = f.Title != null ? f.Title.Trim() : cur.Title;
    var nextBody = f.Body != null ? f.Body.Trim() : cur.Body;
    Store.Text(nextTitle, max: 300, label: "公告标题");
    Store.Text(nextBody, max: s.AnnouncementMaxChars, label: "公告正文");
    int nextPinned = f.Pinned.HasValue ? (f.Pinned.Value != 0 ? 1 : 0) : cur.Pinned;
    Store.Check(c.User.IsInRole("admin") || State.HasPermission(callerUser, "announce:write"), "当前账号已无公告发布权限，无法编辑公告");
    if (nextPinned == 1) {
        Store.Check(s.Announcements.Count(a => a.Id != cur.Id && a.Pinned == 1 && State.AnnouncementScheduleStatus(a, CampusClock.Now) != "已下架") < MaxPinnedAnnouncements, $"最多同时置顶 {MaxPinnedAnnouncements} 条公告，请先取消其他置顶公告");
    }
    var (scope, targetVal, pubStr, expStr) = ValidateAnnouncementTargeting(
        s,
        f.TargetScope ?? cur.TargetScope,
        f.TargetValue ?? cur.TargetValue,
        f.PublishAt ?? cur.PublishAt,
        f.ExpiresAt ?? cur.ExpiresAt);
    // 只改正文、置顶或时间时保留原投放范围，范围或目标变化才按授课班级重新校验
    if (scope != cur.TargetScope || !string.Equals(targetVal, cur.TargetValue, StringComparison.OrdinalIgnoreCase)) {
        CheckTeacherAnnouncementScope(s, callerUser, scope, targetVal);
    }
    s.Announcements[i] = cur with {
        Title = nextTitle,
        Body = nextBody,
        Pinned = nextPinned,
        TargetScope = scope,
        TargetValue = targetVal,
        PublishAt = pubStr,
        ExpiresAt = expStr
    };
    s.NotifyAnnouncementEdit(cur, s.Announcements[i], CampusClock.Now);
    s.RecordAudit(caller, callerUser?.Role ?? "teacher", "announce.update", "announcement", cur.Id.ToString(), $"更新公告《{nextTitle}》");
})).RequireAuthorization();

app.MapPost(ApiRoutes.AnnounceDelete, (IdInput f, HttpContext c) => db.Change(s => {
    var i = s.Announcements.FindIndex(a => a.Id == f.Id);
    Store.Check(i >= 0, "公告不存在");
    var cur = s.Announcements[i];
    var caller = c.User.Identity?.Name ?? "";
    Store.Check(
        c.User.IsInRole("admin")
        || (!string.IsNullOrEmpty(cur.AuthorId) && string.Equals(cur.AuthorId, caller, StringComparison.OrdinalIgnoreCase)),
        "仅管理员或发布人本人可删除该公告");
    Store.Check(c.User.IsInRole("admin") || State.HasPermission(s.FindUser(caller), "announce:write"), "当前账号已无公告发布权限，无法删除公告");
    s.Announcements.RemoveAt(i);
    s.RecordAudit(caller, s.FindUser(caller)?.Role ?? "", "announce.delete", "announcement", cur.Id.ToString(), $"删除公告《{cur.Title}》");
})).RequireAuthorization();

// C6: Emergency evacuation drill plan persistence (evac:run; edit/delete limited to admin or the plan's creator)
app.MapPost(ApiRoutes.EvacuationPlan, (EvacuationPlanInput f, HttpContext c) => db.Change(s => {
    var caller = c.User.Identity!.Name!;
    var callerUser = s.FindUser(caller);
    Store.Check(State.HasPermission(callerUser, "evac:run"), "当前账号无应急疏散推演权限");
    Store.Text(f.Name, max: 100, label: "演练预案名称");
    var incidentType = string.IsNullOrWhiteSpace(f.IncidentType) ? "火情演练" : f.IncidentType.Trim();
    Store.Check(incidentType is "火情演练" or "道路封控" or "地震应急" or "综合演练", "演练类型无效");
    var bId = (f.BuildingId ?? "").Trim();
    Store.Check(s.Buildings.Any(b => b.Id == bId), "事发建筑不存在");
    var assembly = (f.AssemblyPoint ?? "").Trim();
    Store.Text(assembly, max: 64, label: "应急集结点");
    Store.Check(CampusNavigationData.For(s).AssemblyPoints.Any(p => p.Id == assembly), "应急集结点不存在");
    var radius = Math.Clamp(f.BlockRadius <= 0 ? 60.0 : f.BlockRadius, 15.0, 220.0);
    var note = (f.Note ?? "").Trim();
    Store.Check(note.Length <= 400, "预案备注不能超过 400 字");
    if (f.Id.HasValue && f.Id.Value != Guid.Empty) {
        var idx = s.EvacuationPlans.FindIndex(p => p.Id == f.Id.Value);
        Store.Check(idx >= 0, "应急演练预案不存在");
        var cur = s.EvacuationPlans[idx];
        Store.Check(callerUser?.Role == "admin" || string.Equals(cur.CreatedBy, caller, StringComparison.OrdinalIgnoreCase),
            "仅管理员或预案创建人可修改该预案");
        s.EvacuationPlans[idx] = cur with {
            Name = f.Name.Trim(),
            IncidentType = incidentType,
            BuildingId = bId,
            AssemblyPoint = assembly,
            BlockRadius = radius,
            Note = note
        };
        s.RecordAudit(caller, callerUser?.Role ?? "", "evac.update", "evacuation", cur.Id.ToString(), $"修改应急演练预案「{f.Name.Trim()}」");
    } else {
        var id = Guid.NewGuid();
        s.EvacuationPlans.Add(new(id, f.Name.Trim(), incidentType, bId, assembly, radius, note, caller, CampusClock.Now));
        s.RecordAudit(caller, callerUser?.Role ?? "", "evac.create", "evacuation", id.ToString(), $"新建应急演练预案「{f.Name.Trim()}」");
    }
})).RequireAuthorization();

app.MapPost(ApiRoutes.EvacuationDelete, (IdInput f, HttpContext c) => db.Change(s => {
    var caller = c.User.Identity!.Name!;
    var callerUser = s.FindUser(caller);
    Store.Check(State.HasPermission(callerUser, "evac:run"), "当前账号无应急疏散推演权限");
    var idx = s.EvacuationPlans.FindIndex(p => p.Id == f.Id);
    Store.Check(idx >= 0, "应急演练预案不存在");
    Store.Check(callerUser?.Role == "admin" || string.Equals(s.EvacuationPlans[idx].CreatedBy, caller, StringComparison.OrdinalIgnoreCase),
        "仅管理员或预案创建人可删除该预案");
    var removedPlan = s.EvacuationPlans[idx];
    s.EvacuationPlans.RemoveAt(idx);
    s.RecordAudit(caller, callerUser?.Role ?? "", "evac.delete", "evacuation", removedPlan.Id.ToString(), $"删除应急演练预案「{removedPlan.Name}」");
})).RequireAuthorization();

app.MapPost(ApiRoutes.NotificationRead, (NotificationReadInput f, HttpContext c) => db.Change(s => {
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

var management = app.MapGroup(string.Empty).RequireAuthorization(p => p.RequireRole("admin"));

management.MapPost(ApiRoutes.AdminTimeCalibrate, async () => {
    var result = await CampusClock.CalibrateAsync("manual-admin");
    if (result.Busy) {
        return Results.Json(new {
            error = result.Message,
            busy = true,
            source = result.Source,
            offsetMs = result.OffsetMs,
            lastCalibratedAt = CampusClock.LastCalibratedAt,
            warning = CampusClock.LastWarning
        }, statusCode: 409);
    }
    if (!result.Success) {
        return Results.Json(new {
            error = result.Message,
            campusNow = CampusClock.Now.ToString("O", CultureInfo.InvariantCulture),
            offsetMs = result.OffsetMs,
            source = result.Source,
            lastCalibratedAt = CampusClock.LastCalibratedAt,
            warning = CampusClock.LastWarning
        }, statusCode: 503);
    }
    return Results.Ok(new {
        ok = true,
        campusNow = CampusClock.Now.ToString("O", CultureInfo.InvariantCulture),
        offsetMs = result.OffsetMs,
        source = result.Source,
        lastCalibratedAt = CampusClock.LastCalibratedAt,
        warning = ""
    });
});

management.MapPost(ApiRoutes.AdminSemester, (SemesterInput f, HttpContext c) => {
    var warnings = new List<string>();
    int promoted = 0;
    long nextVer = 0;
    string nextUpdatedAt = "";
    db.Change(s => {
        var now = CampusClock.Now;
        Store.Text(f.Name, max: 100, label: "学期名称");
        Store.Check(f.TotalWeeks is >= 4 and <= 30, "学期总周数需在 4 至 30 周之间");
        int examWeek = f.ExamStartWeek ?? (f.TotalWeeks - 1);
        Store.Check(examWeek >= 1 && examWeek <= f.TotalWeeks + 1, $"考试周起始周须在 1 至 {f.TotalWeeks + 1} 之间");
        var alignedMonday = State.AlignMonday(f.StartDate);
        s.SetMeta("semester.name", f.Name.Trim());
        s.SetMeta("semester.startDate", alignedMonday.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture));
        s.SetMeta("semester.totalWeeks", f.TotalWeeks.ToString(CultureInfo.InvariantCulture));
        s.SetMeta("semester.examStartWeek", examWeek.ToString(CultureInfo.InvariantCulture));
        s.SetMeta("seed.calendarInitialized", "1");
        s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "semester.update", "semester", f.Name.Trim(),
            $"更新学期配置「{f.Name.Trim()}」：开学周一 {alignedMonday:yyyy-MM-dd}，共 {f.TotalWeeks} 周，考试周起始第 {examWeek} 周");

        warnings = s.AuditCalendarAndSemesterImpact(now, notifyOwners: true);
        promoted = s.SweepAndPromoteAllWaitlists(now);
        if (warnings.Count > 0) {
            s.TryNotifyRole("admin", "system", $"学期配置变更复检发现 {warnings.Count} 项受影响记录", string.Join("；", warnings.Take(5)), "bookings");
        }
        s.TouchVersion();
        nextVer = s.Version;
        nextUpdatedAt = s.UpdatedAt;
    }, bumpVersion: false);
    return Results.Ok(new { version = nextVer, updatedAt = nextUpdatedAt, warnings, promotedWaitlists = promoted });
});

management.MapPost(ApiRoutes.AdminCalendar, (CalendarEventInput f, HttpContext c) => {
    var warnings = new List<string>();
    int promoted = 0;
    long nextVer = 0;
    string nextUpdatedAt = "";
    db.Change(s => {
        var now = CampusClock.Now;
        Store.Text(f.Title, max: 100, label: "校历事件名称");
        Store.Check(f.EndDate >= f.StartDate, "结束日期不能早于开始日期");
        var kind = (f.Kind ?? "holiday").Trim().ToLowerInvariant();
        Store.Check(kind is "holiday" or "exam" or "event", "事件类型须为 holiday（停课假期）、exam（考试周）或 event（校级活动）");
        if (f.Id.HasValue && f.Id.Value != Guid.Empty) {
            var i = s.CalendarEvents.FindIndex(e => e.Id == f.Id.Value);
            Store.Check(i >= 0, "校历事件不存在");
            s.CalendarEvents[i] = new(f.Id.Value, f.Title.Trim(), f.StartDate, f.EndDate, kind);
            s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "calendar.update", "calendar", f.Id.Value.ToString(),
                $"修改校历事件「{f.Title.Trim()}」（{f.StartDate:yyyy-MM-dd} 至 {f.EndDate:yyyy-MM-dd}，{kind}）");
        } else {
            var id = Guid.NewGuid();
            s.CalendarEvents.Add(new(id, f.Title.Trim(), f.StartDate, f.EndDate, kind));
            s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "calendar.create", "calendar", id.ToString(),
                $"新增校历事件「{f.Title.Trim()}」（{f.StartDate:yyyy-MM-dd} 至 {f.EndDate:yyyy-MM-dd}，{kind}）");
        }
        s.SetMeta("seed.calendarInitialized", "1");
        warnings = s.AuditCalendarAndSemesterImpact(now, notifyOwners: true);
        promoted = s.SweepAndPromoteAllWaitlists(now);
        if (warnings.Count > 0) {
            s.TryNotifyRole("admin", "system", $"校历事件变更复检发现 {warnings.Count} 项受影响记录", string.Join("；", warnings.Take(5)), "bookings");
        }
        s.TouchVersion();
        nextVer = s.Version;
        nextUpdatedAt = s.UpdatedAt;
    }, bumpVersion: false);
    return Results.Ok(new { version = nextVer, updatedAt = nextUpdatedAt, warnings, promotedWaitlists = promoted });
});

management.MapPost(ApiRoutes.AdminCalendarDelete, (IdInput f, HttpContext c) => {
    var warnings = new List<string>();
    int promoted = 0;
    long nextVer = 0;
    string nextUpdatedAt = "";
    db.Change(s => {
        var now = CampusClock.Now;
        var i = s.CalendarEvents.FindIndex(e => e.Id == f.Id);
        Store.Check(i >= 0, "校历事件不存在");
        var removedEvent = s.CalendarEvents[i];
        s.CalendarEvents.RemoveAt(i);
        s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "calendar.delete", "calendar", removedEvent.Id.ToString(),
            $"删除校历事件「{removedEvent.Title}」（{removedEvent.StartDate:yyyy-MM-dd} 至 {removedEvent.EndDate:yyyy-MM-dd}）");
        s.SetMeta("seed.calendarInitialized", "1");
        warnings = s.AuditCalendarAndSemesterImpact(now, notifyOwners: true);
        promoted = s.SweepAndPromoteAllWaitlists(now);
        if (warnings.Count > 0) {
            s.TryNotifyRole("admin", "system", $"删除校历事件后复检发现 {warnings.Count} 项受影响记录", string.Join("；", warnings.Take(5)), "bookings");
        }
        s.TouchVersion();
        nextVer = s.Version;
        nextUpdatedAt = s.UpdatedAt;
    }, bumpVersion: false);
    return Results.Ok(new { version = nextVer, updatedAt = nextUpdatedAt, warnings, promotedWaitlists = promoted });
});

management.MapPost(ApiRoutes.AdminUser, (AdminCreateUserInput f, HttpContext c) => {
    var userName = (f.Name ?? "").Trim();
    var pwd = f.Password ?? "";
    var role = (f.Role ?? "").Trim();
    Store.Check(userName.Length is >= 2 and <= 32, "账号需 2 至 32 个字符");
    Store.Password(pwd, "初始密码");
    Store.Check(role is "student" or "teacher" or "admin" or "dept_admin" or "maintainer" or "observer", "角色无效");
    Store.PersonName(f.RealName, "真实姓名");
    var code = (f.Code ?? "").Trim();
    Store.Check(code.Length is >= 2 and <= 64, "学号/工号需 2 至 64 位");
    var phone = (f.Phone ?? "").Trim();
    Store.Check(phone.Length == 0 || Store.IsMainlandMobile(phone), "请填写有效的大陆手机号");
    var rawCid = role == "student" ? (f.ClassId ?? "").Trim() : "";
    if (role == "student" && f.DepartmentIds is { Length: > 0 }) {
        throw new InvalidDataException("学生所属院系由所在班级自动派生，请通过选择班级确定院系");
    }
    var account = Account.Create(userName, pwd, role, f.RealName.Trim(), code, rawCid, phone, mustChangePassword: 1);

    return db.Change(s => {
        Store.Check(s.FindUser(userName) == null, "账号名称已存在");
        Store.Check(!s.Users.Any(u => string.Equals(u.Code, code, StringComparison.OrdinalIgnoreCase)), "学号或工号已存在");
        string[] assignedDepts = [];
        if (role == "student") {
            var cls = s.ResolveClassStrict(rawCid);
            Store.Check(cls != null && cls.Active == 1, "学生所属班级不存在或已停用");
            account = account with { ClassId = cls!.Id };
        } else if (f.DepartmentIds != null) {
            assignedDepts = s.ResolveAssignableDepartmentIdsStrict(f.DepartmentIds);
        }
        s.Users.Add(account);
        if (role == "student") {
            s.ClearStaffDepartments(account.Name);
        } else if (assignedDepts.Length > 0) {
            s.SetStaffDepartments(account.Name, assignedDepts);
        }
        var extra = role == "student"
            ? $"，已自动分发所属班级 {s.ClassLabel(account.ClassId)} 的课程表"
            : "";
        s.TryNotifyUser(account.Name, "system", "校园账户已开通", $"管理员已为您创建账户（身份：{role}{extra}），首次登录请及时修改初始密码。", "timetable", account.Name);
        s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "user.create", "user", account.Name, $"创建账户「{account.Name}」（{account.RealName}，角色：{role}）");
    });
});

// Admin Reset User Password (F-11): supports resetting teacher02-26 or any user, sets MustChangePassword=1 & revokes old sessions
management.MapPost(ApiRoutes.AdminUserResetPassword, (AdminResetPasswordInput f, HttpContext c) => {
    var target = (f.Name ?? "").Trim();
    Store.Check(target.Length is >= 2 and <= 32, "目标账号名称无效");
    var actor = c.User.Identity?.Name ?? "admin";
    if (!RateGuard.Allow($"reset-pwd:{actor}", 20, 60)) {
        return Results.Json(new { error = "重置密码操作过于频繁（每分钟最多 20 次），请稍候再试" }, statusCode: 429);
    }
    bool generated = string.IsNullOrWhiteSpace(f.NewPassword);
    var tempPwd = generated ? Store.GenerateStrongPassword() : f.NewPassword!;
    Store.Password(tempPwd, "重置密码");
    var (newSalt, newHash) = Account.ComputePasswordHash(tempPwd);

    string canonicalName = "";
    string realName = "";
    long nextVer = 0;
    string nextUpdatedAt = "";
    db.Change(s => {
        var idx = s.Users.FindIndex(u => string.Equals(u.Name, target, StringComparison.OrdinalIgnoreCase));
        Store.Check(idx >= 0, $"账号不存在：{target}");
        var cur = s.Users[idx];
        Store.Check(cur.IsActive, "该账号已停用，请先启用恢复账号后再重置密码");
        canonicalName = cur.Name;
        realName = cur.RealName;
        s.Users[idx] = cur with {
            Salt = newSalt,
            Hash = newHash,
            MustChangePassword = 1,
            SessionVersion = cur.SessionVersion + 1
        };
        s.TryNotifyUser(cur.Name, "system", "登录密码已被管理员重置", "管理员已为您生成新的临时密码，所有历史会话已吊销，请使用临时密码登录后立即修改密码。", "profile", cur.Name);
        s.RecordAudit(actor, "admin", "user.reset_password", "user", cur.Name, $"重置账号「{cur.Name}」密码并吊销其全部会话");
        s.TouchVersion();
        nextVer = s.Version;
        nextUpdatedAt = s.UpdatedAt;
    }, bumpVersion: false);

    return Results.Ok(new {
        version = nextVer,
        updatedAt = nextUpdatedAt,
        name = canonicalName,
        realName,
        temporaryPassword = generated ? tempPwd : "",
        mustChangePassword = true,
        message = generated
            ? $"已重置「{canonicalName}」密码并吊销所有旧会话，请安全交付该一次性临时密码"
            : $"已按您填写的密码重置「{canonicalName}」并吊销所有旧会话"
    });
});

// Batch Register Students & Teachers with high-entropy passwords, parallel PBKDF2, admin restriction, one-time CSV export (F-8, F-17)
management.MapPost(ApiRoutes.AdminImportUsers, (BatchUsersInput f, HttpContext c) => {
    var rows = f.Users ?? [];
    Store.Check(rows.Length > 0, "上传列表为空，请提供至少一条用户记录");
    Store.Check(Array.IndexOf(rows, null) < 0, $"第 {Array.IndexOf(rows, null) + 1} 条记录为空");
    Store.Check(rows.Length <= 500, "单次批量注册最多支持 500 条记录");

    // Pre-validate synchronously, then compute PBKDF2 hashes in parallel outside DB lock (F-17)
    var prepared = new (int Row, BatchUserRow Raw, string GeneratedPwd, Account? Prehashed, string? PreError)[rows.Length];
    var validTasks = new List<(int Index, int Row, BatchUserRow Raw, string UName, string Role, string Real, string Code, string ClassId, string Phone, string Pwd)>();

    for (int idx = 0; idx < rows.Length; idx++) {
        var r = rows[idx];
        var uName = (r.Name ?? "").Trim();
        var role = string.IsNullOrWhiteSpace(r.Role) ? "student" : r.Role.Trim().ToLowerInvariant();
        if (role is "学生") role = "student";
        else if (role is "教师" or "老师") role = "teacher";
        else if (role is "管理员") role = "admin";
        var real = (r.RealName ?? "").Trim();
        var code = (r.Code ?? "").Trim();
        var phone = (r.Phone ?? "").Trim();
        var pwd = string.IsNullOrWhiteSpace(r.Password)
            ? Store.GenerateStrongPassword()
            : r.Password!;

        var rowNo = r.Row is > 0 ? r.Row.Value : idx + 1;
        if (uName.Length is < 2 or > 32) {
            prepared[idx] = (rowNo, r, "", null, "账号长度须为 2 至 32 位");
        } else if (role == "admin") {
            prepared[idx] = (rowNo, r, "", null, "安全限制：禁止通过批量注册创建管理员（admin）账号，请使用单账号管理入口逐个审批创建");
        } else if (role is not ("student" or "teacher")) {
            prepared[idx] = (rowNo, r, "", null, $"无效角色：{r.Role}（批量注册仅支持 student/teacher）");
        } else if (!Store.IsPersonName(real)) {
            prepared[idx] = (rowNo, r, "", null, "真实姓名只能使用中文或英文字母");
        } else if (code.Length is < 2 or > 64) {
            prepared[idx] = (rowNo, r, "", null, "学号或工号需为 2 至 64 位");
        } else if (pwd.Length > 128 || !Store.HasLetterAndDigit(pwd)) {
            prepared[idx] = (rowNo, r, "", null, "初始密码须同时包含英文字母和数字，且不超过 128 位");
        } else if (r.Password != null && pwd.Length > 0 && pwd[0] is '=' or '+' or '-' or '@') {
            prepared[idx] = (rowNo, r, "", null, "初始密码不能以 = + - @ 开头（导出的 CSV 在 Excel 中会被当成公式）");
        } else if (phone.Length > 0 && !Store.IsMainlandMobile(phone)) {
            prepared[idx] = (rowNo, r, "", null, "手机号须为有效的大陆手机号");
        } else {
            validTasks.Add((idx, rowNo, r, uName, role, real, code, (r.ClassId ?? "").Trim(), phone, pwd));
        }
    }

    // 已存在的账号或学号先剔除，避免重复上传时白算一轮 PBKDF2；入锁后仍会再校验一次
    var (existingNames, existingCodes) = db.Read(s => (
        s.Users.Select(u => u.Name).ToHashSet(StringComparer.OrdinalIgnoreCase),
        s.Users.Select(u => u.Code).Where(x => x.Length > 0).ToHashSet(StringComparer.OrdinalIgnoreCase)));
    validTasks.RemoveAll(t => {
        if (existingNames.Contains(t.UName)) {
            prepared[t.Index] = (t.Row, t.Raw, "", null, $"账号已存在：{t.UName}");
            return true;
        }
        if (existingCodes.Contains(t.Code)) {
            prepared[t.Index] = (t.Row, t.Raw, "", null, $"学号/工号重复：{t.Code}");
            return true;
        }
        return false;
    });

    Parallel.ForEach(validTasks, new ParallelOptions { MaxDegreeOfParallelism = Math.Clamp(Environment.ProcessorCount, 2, 8) }, t => {
        var acc = Account.Create(t.UName, t.Pwd, t.Role, t.Real, t.Code, t.ClassId, t.Phone, mustChangePassword: 1);
        prepared[t.Index] = (t.Row, t.Raw, t.Pwd, acc, null);
    });

    var results = new List<BatchUserResult>();
    var csvRows = new List<(int Row, string Name, string RealName, string Role, string Code, string ClassId, string Password)>();
    int succeeded = 0, failed = 0;

    // 落库前的逐行校验：正式导入与试跑共用
    (string? Error, Account Acc) CheckUserRow(State s, Account acc) {
        if (s.FindUser(acc.Name) != null) return ($"账号已存在：{acc.Name}", acc);
        if (s.Users.Any(u => string.Equals(u.Code, acc.Code, StringComparison.OrdinalIgnoreCase))) return ($"学号/工号重复：{acc.Code}", acc);
        if (acc.Role != "student") return (null, acc with { ClassId = "" });
        try {
            var cls = s.ResolveClassStrict(acc.ClassId);
            return cls == null ? ($"所属班级不存在：{acc.ClassId}", acc) : (null, acc with { ClassId = cls.Id });
        } catch (InvalidDataException ex) {
            return (ex.Message, acc);
        }
    }

    // 先在只读副本上试跑：一行都不会成功就不建快照；会写库时快照失败就中止，与课表导入同一口径
    bool willAdd = db.Read(s => {
        bool any = false;
        foreach (var item in prepared) {
            if (item.PreError != null || item.Prehashed == null) continue;
            var (err, acc) = CheckUserRow(s, item.Prehashed);
            if (err != null) continue;
            s.Users.Add(acc);
            any = true;
        }
        return any;
    });
    var autoSnap = willAdd ? db.TryCreateAutoSnapshot("pre-import-users") : null;
    if (willAdd && db.SupportsFileSnapshot && autoSnap == null) {
        return Results.Json(new { error = "无法创建导入前的保护快照，已中止导入，请检查磁盘空间后重试" }, statusCode: 500);
    }
    db.Change(s => {
        foreach (var item in prepared) {
            if (item.PreError != null || item.Prehashed == null) {
                failed++;
                results.Add(new(item.Row, item.Raw.Name ?? "", item.Raw.RealName ?? "", item.Raw.Role ?? "", "", false, item.PreError ?? "校验失败"));
                continue;
            }
            var (rowError, acc) = CheckUserRow(s, item.Prehashed);
            if (rowError != null) {
                failed++;
                results.Add(new(item.Row, acc.Name, acc.RealName, acc.Role, "", false, rowError));
                continue;
            }

            s.Users.Add(acc);
            if (acc.Role == "student") {
                s.ClearStaffDepartments(acc.Name);
            }
            var courseCnt = acc.Role == "student"
                ? s.Courses.Count(cr => string.Equals(cr.ClassId, acc.ClassId, StringComparison.OrdinalIgnoreCase))
                : s.Courses.Count(cr => string.Equals(cr.TeacherId, acc.Name, StringComparison.OrdinalIgnoreCase));
            s.TryNotifyUser(acc.Name, "system", "校园账户已批量开通", $"欢迎 {acc.RealName}！系统已为您同步关联 {courseCnt} 门课程表，首次登录请修改初始密码。", "timetable", acc.Name);
            succeeded++;
            // Never echo plaintext passwords in JSON response (F-17); deliver exclusively via one-time CSV export endpoint
            results.Add(new(item.Row, acc.Name, acc.RealName, acc.Role, "******（请点击一次性导出文件获取）", true, ""));
            csvRows.Add((item.Row, acc.Name, acc.RealName, acc.Role, acc.Code, acc.ClassId, item.GeneratedPwd));
        }
        if (succeeded > 0) {
            s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "user.batch_import", "users", $"{succeeded}", $"批量导入账号成功 {succeeded} 人、失败 {failed} 人（前序快照：{autoSnap ?? "无"}）");
            s.TouchVersion();
        }
    }, bumpVersion: false);

    string exportToken = "";
    if (csvRows.Count > 0) {
        var sb = new StringBuilder();
        sb.Append('\uFEFF'); // UTF-8 BOM for Excel Chinese compatibility
        sb.AppendLine("行号,账号,姓名,角色,学号或工号,班级编号,初始密码(首次登录须修改)");
        static string CsvQuote(string v) => "\"" + v.Replace("\"", "\"\"") + "\"";
        static string CsvEsc(string v) => CsvQuote(State.CsvSafeCell(v));
        foreach (var row in csvRows) {
            // 密码列不能加防公式前缀，否则导出的口令与实际口令不一致
            sb.AppendLine(string.Join(",", row.Row.ToString(CultureInfo.InvariantCulture), CsvEsc(row.Name), CsvEsc(row.RealName), CsvEsc(row.Role), CsvEsc(row.Code), CsvEsc(row.ClassId), CsvQuote(row.Password)));
        }
        exportToken = OneTimeExportStore.Store(c.User.Identity!.Name!, sb.ToString(), TimeSpan.FromMinutes(10));
    }

    var payload = new {
        succeeded,
        failed,
        snapshotName = autoSnap,
        exportToken,
        exportExpiresInSeconds = exportToken.Length > 0 ? 600 : 0,
        results,
        error = failed > 0 && succeeded == 0 ? $"全部 {failed} 行用户校验未通过，请查看逐行报告" : null
    };
    return failed > 0 && succeeded == 0
        ? Results.Json(payload, statusCode: 400)
        : Results.Ok(payload);
});

management.MapGet(ApiRoutes.AdminImportUsersExport, (string token, HttpContext c) => {
    var owner = c.User.Identity?.Name ?? "";
    var csv = OneTimeExportStore.Consume(token, owner);
    if (csv == null) {
        return Results.Json(new { error = "一次性密码导出凭证无效、已过期或已被领取" }, statusCode: 404);
    }
    c.Response.Headers.ContentDisposition = "attachment; filename=\"campus-batch-users-passwords.csv\"";
    return Results.Text(csv, "text/csv; charset=utf-8");
});

management.MapPost(ApiRoutes.AdminUserDelete, (KeyInput f, HttpContext c) => db.Change(s => {
    var target = (f.Id ?? "").Trim();
    var idx = s.Users.FindIndex(u => string.Equals(u.Name, target, StringComparison.OrdinalIgnoreCase));
    Store.Check(idx >= 0, "要删除的用户不存在");
    var user = s.Users[idx];
    Store.Check(!string.Equals(user.Name, c.User.Identity?.Name, StringComparison.OrdinalIgnoreCase), "不能删除当前正在登录的管理员自身账号");
    if (user.Role == "admin") {
        Store.Check(s.Users.Count(u => u.Role == "admin") > 1, "系统至少需保留一名管理员，无法删除最后一名管理员");
    }
    var taughtCount = s.Courses.Count(x => string.Equals(x.TeacherId, user.Name, StringComparison.OrdinalIgnoreCase));
    Store.Check(taughtCount == 0, $"无法删除：该教师名下仍关联 {taughtCount} 门课程，请先改派任课教师或删除对应课程");
    var activeBookCount = s.Bookings.Count(b => string.Equals(b.Owner, user.Name, StringComparison.OrdinalIgnoreCase) && s.IsBookingOccupying(b, CampusClock.Now));
    Store.Check(activeBookCount == 0, $"无法删除：该用户名下仍有 {activeBookCount} 条生效或待审核预约，请先取消相关预约");
    var activeRepairCount = s.Repairs.Count(r => string.Equals(r.Owner, user.Name, StringComparison.OrdinalIgnoreCase) && r.Status != "已完成");
    Store.Check(activeRepairCount == 0, $"无法删除：该用户名下仍有 {activeRepairCount} 条未完成的报修，请先处理完毕");
    var activeWaitCount = s.Waitlists.Count(w => string.Equals(w.Owner, user.Name, StringComparison.OrdinalIgnoreCase) && w.Status == "候补中");
    Store.Check(activeWaitCount == 0, $"无法删除：该用户名下仍有 {activeWaitCount} 条候补，请先取消");
    int historyCount = s.Bookings.Count(b => string.Equals(b.Owner, user.Name, StringComparison.OrdinalIgnoreCase))
        + s.Repairs.Count(r => string.Equals(r.Owner, user.Name, StringComparison.OrdinalIgnoreCase))
        + s.Waitlists.Count(w => string.Equals(w.Owner, user.Name, StringComparison.OrdinalIgnoreCase));
    // 疏散预案按创建人姓名判权：账号删除后清空创建人，避免同名新账号继承编辑与删除权限
    for (int k = 0; k < s.EvacuationPlans.Count; k++) {
        if (string.Equals(s.EvacuationPlans[k].CreatedBy, user.Name, StringComparison.OrdinalIgnoreCase)) {
            s.EvacuationPlans[k] = s.EvacuationPlans[k] with { CreatedBy = "" };
        }
    }

    // Preserve historical announcements but strip AuthorId & mark author as deactivated so a recreated same-name account NEVER inherits edit/delete rights (F-13)
    for (int k = 0; k < s.Announcements.Count; k++) {
        var ann = s.Announcements[k];
        if (string.Equals(ann.AuthorId, user.Name, StringComparison.OrdinalIgnoreCase)
            || (string.IsNullOrEmpty(ann.AuthorId) && string.Equals(ann.Author, user.Name, StringComparison.OrdinalIgnoreCase))) {
            var marked = ann.Author.EndsWith("（已注销）", StringComparison.Ordinal) ? ann.Author : $"{ann.Author}（已注销）";
            s.Announcements[k] = ann with { Author = marked, AuthorId = "" };
        }
    }

    // Clean up historical owned rows so foreign keys stay strictly consistent
    for (int k = 0; k < s.Classes.Count; k++) {
        if (string.Equals(s.Classes[k].HeadTeacherId, user.Name, StringComparison.OrdinalIgnoreCase)) {
            s.Classes[k] = s.Classes[k] with { HeadTeacherId = "" };
        }
    }
    s.ClearStaffDepartments(user.Name);
    s.Notifications.RemoveAll(n => string.Equals(n.Recipient, user.Name, StringComparison.OrdinalIgnoreCase));
    s.Waitlists.RemoveAll(w => string.Equals(w.Owner, user.Name, StringComparison.OrdinalIgnoreCase));
    s.Bookings.RemoveAll(b => string.Equals(b.Owner, user.Name, StringComparison.OrdinalIgnoreCase));
    s.Repairs.RemoveAll(r => string.Equals(r.Owner, user.Name, StringComparison.OrdinalIgnoreCase));
    s.Users.RemoveAt(idx);
    s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "user.delete", "user", user.Name,
        $"删除账号「{user.RealName}({user.Name})」（角色 {user.Role}），清理历史预约、候补与报修 {historyCount} 条");
}));

// C5: Independent Account Status Toggle & Impact Preview (Role/ClassId/DepartmentIds/Permissions preserved intact)
management.MapPost(ApiRoutes.AdminUserStatus, (UserStatusInput f, HttpContext c) => {
    var target = (f.Name ?? "").Trim();
    var nextStatus = (f.Status ?? "").Trim().ToLowerInvariant();
    Store.Check(target.Length is >= 2 and <= 32, "目标账号名称无效");
    Store.Check(nextStatus is "active" or "disabled", "目标状态仅支持 active（正常启用）或 disabled（停用账号）");
    var reason = (f.Reason ?? "").Trim();
    Store.Check(reason.Length <= 200, "停用原因不能超过 200 字");
    var actor = c.User.Identity?.Name ?? "admin";

    if (f.PreviewOnly == true) {
        return Results.Ok(db.Read(s => {
            var now = CampusClock.Now;
            var today = DateOnly.FromDateTime(now.ToOffset(CampusClock.ZoneOffset).DateTime);
            var cur = s.FindUser(target);
            Store.Check(cur != null, $"账号不存在：{target}");
            var futureBookings = s.Bookings.Count(b => string.Equals(b.Owner, cur!.Name, StringComparison.OrdinalIgnoreCase) && b.Date >= today && s.IsBookingOccupying(b, now));
            var activeWaitlists = s.Waitlists.Count(w => string.Equals(w.Owner, cur!.Name, StringComparison.OrdinalIgnoreCase) && w.Status == "候补中");
            var taughtCourses = s.Courses.Count(cr => string.Equals(cr.TeacherId, cur!.Name, StringComparison.OrdinalIgnoreCase));
            var headClasses = s.Classes.Where(cl => string.Equals(cl.HeadTeacherId, cur!.Name, StringComparison.OrdinalIgnoreCase)).Select(cl => cl.Name).ToArray();
            var openRepairs = s.Repairs.Count(r => string.Equals(r.Owner, cur!.Name, StringComparison.OrdinalIgnoreCase) && r.Status != "已完成");
            return new {
                preview = true,
                name = cur!.Name,
                realName = cur.RealName,
                role = cur.Role,
                currentStatus = cur.EffectiveStatus,
                targetStatus = nextStatus,
                futureBookings,
                activeWaitlists,
                taughtCourses,
                headTeacherClasses = headClasses,
                openRepairs
            };
        }));
    }

    return db.Change(s => {
        var now = CampusClock.Now;
        var idx = s.Users.FindIndex(u => string.Equals(u.Name, target, StringComparison.OrdinalIgnoreCase));
        Store.Check(idx >= 0, $"账号不存在：{target}");
        var cur = s.Users[idx];
        Store.Check(!string.Equals(cur.Name, actor, StringComparison.OrdinalIgnoreCase), "不能停用或变更当前登录管理员自身账号状态");
        var prevStatus = cur.EffectiveStatus;
        var normalizedRole = cur.Role == "disabled"
            ? (s.Courses.Any(cr => string.Equals(cr.TeacherId, cur.Name, StringComparison.OrdinalIgnoreCase)) ? "teacher" : "student")
            : cur.Role;

        if (nextStatus == "disabled") {
            if (normalizedRole == "admin") {
                Store.Check(
                    s.Users.Any(u => u.Role == "admin" && u.IsActive && !string.Equals(u.Name, cur.Name, StringComparison.OrdinalIgnoreCase)),
                    "系统至少需保留一名启用中的系统管理员，无法停用最后一名管理员");
            }
            if (prevStatus == "disabled" && cur.DisableReason == reason && cur.Role == normalizedRole) {
                s.NoOp = true;
                return;
            }
            if (cur.IsActive) {
                s.TryNotifyUser(cur.Name, "system", "校园账号已被停用",
                    $"您的账号已由管理员设为停用状态（{State.FormatPublicDisableCategory(reason)}），如有疑问请联系管理员。", "profile", cur.Name);
            }
            s.Users[idx] = cur with {
                Role = normalizedRole,
                Status = "disabled",
                DisableReason = reason,
                DisabledAt = now.ToString("O", CultureInfo.InvariantCulture),
                SessionVersion = cur.SessionVersion + 1
            };
            s.ReleaseDisabledUser(cur.Name, now);
            var headClasses = s.Classes.Where(cl => string.Equals(cl.HeadTeacherId, cur.Name, StringComparison.OrdinalIgnoreCase)).ToList();
            if (headClasses.Count > 0) {
                var classNames = string.Join("、", headClasses.Select(cl => cl.Name));
                s.TryNotifyRole("admin", "system", "停用教师存在待交接班主任班级",
                    $"已停用教师「{cur.RealName}({cur.Name})」，其仍关联班主任班级：{classNames}，请及时前往班级管理完成班主任交接。", "timetable", cur.Name, excludeUser: actor);
            }
            s.RecordAudit(actor, "admin", "user.status_disable", "user", cur.Name,
                $"停用账号「{cur.RealName}({cur.Name})」（保留角色 {normalizedRole}、班级 {cur.ClassId} 与院系归属不变；原因：{reason}）",
                $"{{\"status\":\"{prevStatus}\"}}", "{\"status\":\"disabled\"}");
        } else {
            if (prevStatus == "active" && cur.Role == normalizedRole) {
                s.NoOp = true;
                return;
            }
            if (normalizedRole == "student") {
                Store.Check(
                    !string.IsNullOrEmpty(cur.ClassId) && s.Classes.Any(cl => string.Equals(cl.Id, cur.ClassId, StringComparison.OrdinalIgnoreCase)),
                    "该学生账号尚未绑定有效班级，请先在角色与班级设置中指定班级后再启用");
            }
            s.Users[idx] = cur with {
                Role = normalizedRole,
                Status = "active",
                DisableReason = "",
                DisabledAt = "",
                SessionVersion = cur.SessionVersion + 1
            };
            s.TryNotifyUser(cur.Name, "system", "校园账号已恢复启用", "管理员已恢复启用您的校园账号，原有角色、班级与权限保持不变。", "timetable", cur.Name);
            s.RecordAudit(actor, "admin", "user.status_enable", "user", cur.Name,
                $"恢复启用账号「{cur.RealName}({cur.Name})」（原角色 {normalizedRole}、班级 {cur.ClassId} 原样恢复）",
                $"{{\"status\":\"{prevStatus}\"}}", "{\"status\":\"active\"}");
        }
    });
});

management.MapPost(ApiRoutes.AdminRole, (RoleChange f, HttpContext c) => db.Change(s => {
    var i = s.Users.FindIndex(u => string.Equals(u.Name, f.Name, StringComparison.OrdinalIgnoreCase));
    var reqRole = (f.Role ?? "").Trim();
    Store.Check(reqRole != "disabled", "停用账号已独立为账号状态，请使用「停用/启用账号」操作，无需覆盖原角色");
    Store.Check(i >= 0 && State.ValidRoles.Contains(reqRole), "账号或目标角色无效");
    Store.Check(
        reqRole == "admin" || s.Users.Any(u => u.Role == "admin" && u.IsActive && !string.Equals(u.Name, f.Name, StringComparison.OrdinalIgnoreCase)),
        "系统至少需保留一名启用中的管理员");

    var cur = s.Users[i];
    Store.Check(!string.Equals(cur.Name, c.User.Identity?.Name, StringComparison.OrdinalIgnoreCase) || cur.Role == reqRole,
        "不能修改当前登录管理员自身的角色，请由其他管理员操作");
    var taughtCourses = s.Courses
        .Where(cr => string.Equals(cr.TeacherId, cur.Name, StringComparison.OrdinalIgnoreCase))
        .ToList();

    if (cur.Role == "teacher" && reqRole != "teacher") {
        Store.Check(
            taughtCourses.Count == 0,
            $"无法变更角色：教师「{cur.RealName}({cur.Name})」名下仍有 {taughtCourses.Count} 门课程，请先改派任课教师或调整课表");
        var htClasses = s.Classes.Where(cl => string.Equals(cl.HeadTeacherId, cur.Name, StringComparison.OrdinalIgnoreCase)).ToList();
        Store.Check(
            htClasses.Count == 0,
            $"无法变更角色：教师「{cur.RealName}({cur.Name})」仍担任班级（{string.Join("、", htClasses.Select(cl => cl.Name))}）的班主任，请先解除或交接班主任任命");
    }

    if (reqRole == "student" && f.DepartmentIds is { Length: > 0 }) {
        throw new InvalidDataException("学生所属院系由所在班级自动派生，请通过调整班级修改院系");
    }

    string nextClassId;
    if (reqRole == "student") {
        // 非学生转学生时不沿用旧 ClassId，必须显式指定班级
        var requestedCid = !string.IsNullOrWhiteSpace(f.ClassId) ? f.ClassId.Trim()
            : cur.Role == "student" ? cur.ClassId : "";
        var resolvedClass = s.ResolveClassStrict(requestedCid);
        Store.Check(resolvedClass != null && resolvedClass.Active == 1, "变更为学生角色时必须绑定有效的所属班级");
        nextClassId = resolvedClass!.Id;
    } else {
        nextClassId = "";
    }

    bool deptsChanged = false;
    if (reqRole == "student") {
        deptsChanged = s.ClearStaffDepartments(cur.Name);
    } else if (f.DepartmentIds != null) {
        var resolvedDepts = s.ResolveAssignableDepartmentIdsStrict(f.DepartmentIds);
        deptsChanged = s.SetStaffDepartments(cur.Name, resolvedDepts);
    }

    if (cur.Role == reqRole && string.Equals(cur.ClassId, nextClassId, StringComparison.OrdinalIgnoreCase) && !deptsChanged) {
        s.NoOp = true;
        return;
    }

    var oldClassId = cur.ClassId;
    s.Users[i] = cur with {
        Role = reqRole,
        ClassId = nextClassId,
        // 只调班级不影响会话吊销，角色或院系范围变化则递增会话版本
        SessionVersion = (cur.Role != reqRole || deptsChanged) ? cur.SessionVersion + 1 : cur.SessionVersion
    };
    if (reqRole == "student" && !string.Equals(oldClassId, nextClassId, StringComparison.OrdinalIgnoreCase)) {
        s.NotifyStudentClassTransfer(cur, oldClassId, nextClassId);
    }
    s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "user.role_change", "user", cur.Name,
        $"更新账户「{cur.Name}」角色/归属：{cur.Role} -> {reqRole}，classId={nextClassId}",
        $"{{\"role\":\"{cur.Role}\",\"classId\":\"{oldClassId}\"}}",
        $"{{\"role\":\"{reqRole}\",\"classId\":\"{nextClassId}\"}}");
}));

// §2.4 / §8.3: Department Entity CRUD (Code immutable after creation; UNASSIGNED protected)
management.MapPost(ApiRoutes.AdminDepartment, (DepartmentInput f, HttpContext c) => {
    var actor = c.User.Identity?.Name ?? "admin";
    if (f.PreviewOnly == true) {
        return Results.Ok(db.Read(s => {
            var dept = s.FindDepartment(f.Id) ?? s.FindDepartmentByCode(f.Code);
            Store.Check(dept != null, "院系不存在");
            var deptClasses = s.Classes.Where(cl => string.Equals(cl.DepartmentId, dept!.Id, StringComparison.OrdinalIgnoreCase)).ToList();
            var classIds = deptClasses.Select(cl => cl.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
            int studentCnt = s.Users.Count(u => u.Role == "student" && classIds.Contains(u.ClassId));
            int staffCnt = s.AccountDepartments.Count(ad => string.Equals(ad.DepartmentId, dept!.Id, StringComparison.OrdinalIgnoreCase));
            return new {
                preview = true,
                id = dept!.Id,
                code = dept.Code,
                name = dept.Name,
                classCount = deptClasses.Count,
                studentCount = studentCnt,
                staffCount = staffCnt
            };
        }));
    }

    return db.Change(s => {
        s.EnsureBuiltinUnassignedDepartment();
        var rawId = (f.Id ?? "").Trim();
        var rawCode = (f.Code ?? "").Trim().ToUpperInvariant();
        Store.Text(f.Name, max: 128, label: "院系名称");
        var cleanName = State.NormalizeDepartmentText(f.Name!);
        Store.Check(cleanName.Length is >= 2 and <= 128, "院系名称需为 2 至 128 字");
        int sortOrder = Math.Clamp(f.SortOrder ?? 100, 1, 9000);

        if (f.IsEdit == true) {
            var idx = s.Departments.FindIndex(d =>
                (!string.IsNullOrEmpty(rawId) && string.Equals(d.Id, rawId, StringComparison.OrdinalIgnoreCase))
                || (string.IsNullOrEmpty(rawId) && !string.IsNullOrEmpty(rawCode) && string.Equals(d.Code, rawCode, StringComparison.OrdinalIgnoreCase)));
            Store.Check(idx >= 0, "要编辑的院系不存在");
            var cur = s.Departments[idx];
            Store.Check(!cur.IsUnassigned, "系统内置「未分配院系（UNASSIGNED）」不可编辑或停用");
            if (!string.IsNullOrEmpty(rawCode) && !string.Equals(cur.Code, rawCode, StringComparison.OrdinalIgnoreCase)) {
                throw new InvalidDataException("院系编码创建后不可修改");
            }
            Store.Check(
                !s.Departments.Any(d => !string.Equals(d.Id, cur.Id, StringComparison.OrdinalIgnoreCase) && string.Equals(d.Name, cleanName, StringComparison.OrdinalIgnoreCase)),
                $"院系名称「{cleanName}」已存在");
            int nextActive = f.Active.HasValue ? (f.Active.Value ? 1 : 0) : cur.Active;
            var updated = cur with { Name = cleanName, Active = nextActive, SortOrder = sortOrder };
            if (cur == updated) {
                s.NoOp = true;
                return;
            }
            s.Departments[idx] = updated;
            s.RecordAudit(actor, "admin", "department.update", "department", cur.Id,
                $"更新院系「{updated.Name}（{updated.Code}）」（启用={(updated.Active == 1)}，排序={updated.SortOrder}）",
                $"{{\"name\":\"{cur.Name}\",\"active\":{cur.Active}}}",
                $"{{\"name\":\"{updated.Name}\",\"active\":{updated.Active}}}");
            return;
        }

        Store.Check(
            rawCode.Length is >= 2 and <= 32
            && rawCode.All(ch => ch is (>= 'A' and <= 'Z') or (>= '0' and <= '9') or '-')
            && rawCode[0] != '-' && rawCode[^1] != '-',
            "院系编码须为 2 至 32 位大写字母、数字或连字符（如 CS、SE、AI-ENG）");
        Store.Check(!string.Equals(rawCode, State.UnassignedDepartmentCode, StringComparison.OrdinalIgnoreCase), "编码 UNASSIGNED 为系统保留编码");
        if (s.Departments.Any(d => string.Equals(d.Code, rawCode, StringComparison.OrdinalIgnoreCase))) {
            throw new ConflictDataException($"院系编码「{rawCode}」已存在");
        }
        if (s.Departments.Any(d => string.Equals(d.Name, cleanName, StringComparison.OrdinalIgnoreCase))) {
            throw new ConflictDataException($"院系名称「{cleanName}」已存在");
        }
        var newId = !string.IsNullOrEmpty(rawId) ? rawId.ToLowerInvariant() : $"dept-{rawCode.ToLowerInvariant()}";
        Store.Check(
            newId.Length is >= 2 and <= 48 && newId.All(ch => ch is (>= 'a' and <= 'z') or (>= '0' and <= '9') or '-' or '_'),
            "院系内部 ID 格式无效");
        if (s.Departments.Any(d => string.Equals(d.Id, newId, StringComparison.OrdinalIgnoreCase))) {
            newId = $"dept-{rawCode.ToLowerInvariant()}-{Guid.NewGuid().ToString("N")[..6]}";
        }
        var created = new Department(newId, rawCode, cleanName, f.Active == false ? 0 : 1, sortOrder);
        s.Departments.Add(created);
        s.RecordAudit(actor, "admin", "department.create", "department", created.Id,
            $"新增院系建制「{created.Name}」（编码：{created.Code}）");
    });
});

management.MapPost(ApiRoutes.AdminClass, (ClassInput ci, HttpContext c) => {
    var actor = c.User.Identity?.Name ?? "admin";
    if (ci.PreviewOnly == true) {
        return Results.Ok(db.Read(s => {
            var now = CampusClock.Now;
            var cur = s.Classes.FirstOrDefault(x => string.Equals(x.Id, (ci.Id ?? "").Trim(), StringComparison.OrdinalIgnoreCase));
            Store.Check(cur != null, "班级不存在");
            var targetDept = s.ResolveAssignableDepartmentStrict(ci.DepartmentId, ci.Department);
            var stuNames = s.Users
                .Where(u => u.Role == "student" && string.Equals(u.ClassId, cur!.Id, StringComparison.OrdinalIgnoreCase))
                .Select(u => u.Name)
                .ToHashSet(StringComparer.OrdinalIgnoreCase);
            int pendingBookings = s.Bookings.Count(b => stuNames.Contains(b.Owner) && s.EffectiveBookingStatus(b, now) == "待审核");
            int courseCnt = s.Courses.Count(cr => string.Equals(cr.ClassId, cur!.Id, StringComparison.OrdinalIgnoreCase));
            int targetedAnns = s.Announcements.Count(a => a.TargetScope == "class" && string.Equals(a.TargetValue, cur!.Id, StringComparison.OrdinalIgnoreCase));
            return new {
                preview = true,
                classId = cur!.Id,
                className = cur.Name,
                oldDepartmentId = cur.DepartmentId,
                oldDepartmentName = s.ClassDepartmentName(cur),
                newDepartmentId = targetDept.Id,
                newDepartmentName = targetDept.Name,
                oldHeadTeacherId = cur.HeadTeacherId,
                newHeadTeacherId = (ci.HeadTeacherId ?? cur.HeadTeacherId).Trim(),
                studentCount = stuNames.Count,
                courseCount = courseCnt,
                pendingBookingCount = pendingBookings,
                targetedAnnouncementCount = targetedAnns
            };
        }));
    }

    return db.Change(s => {
        var existing = ci.IsEdit == true
            ? s.Classes.FirstOrDefault(x => string.Equals(x.Id, (ci.Id ?? "").Trim(), StringComparison.OrdinalIgnoreCase))
            : null;
        var nextHeadTeacherId = ci.HeadTeacherId != null ? ci.HeadTeacherId.Trim() : (existing?.HeadTeacherId ?? "");
        int nextActive = ci.Active.HasValue ? (ci.Active.Value ? 1 : 0) : (existing?.Active ?? 1);
        var deptKey = !string.IsNullOrWhiteSpace(ci.DepartmentId) ? ci.DepartmentId : (ci.DepartmentCode ?? "");
        var candidate = new SchoolClass(ci.Id, ci.Name, ci.Grade, ci.Department ?? "", deptKey, nextHeadTeacherId, nextActive);
        if (!s.UpsertClass(candidate, isEditOnly: ci.IsEdit == true, allowOverwrite: false, actor: actor)) {
            s.NoOp = true;
            return;
        }
        var saved = s.Classes.First(x => string.Equals(x.Id, (ci.Id ?? "").Trim(), StringComparison.OrdinalIgnoreCase));
        s.RecordAudit(actor, "admin", ci.IsEdit == true ? "class.update" : "class.create", "class", saved.Id,
            $"{(ci.IsEdit == true ? "修改" : "新增")}班级「{saved.Name}」（{saved.Grade} · 院系：{s.ClassDepartmentName(saved)} · 班主任：{(string.IsNullOrEmpty(saved.HeadTeacherId) ? "未指派" : saved.HeadTeacherId)}）",
            existing == null ? "" : $"{{\"departmentId\":\"{existing.DepartmentId}\",\"headTeacherId\":\"{existing.HeadTeacherId}\"}}",
            $"{{\"departmentId\":\"{saved.DepartmentId}\",\"headTeacherId\":\"{saved.HeadTeacherId}\"}}");
    });
});

management.MapPost(ApiRoutes.AdminClassDelete, (KeyInput f, HttpContext http) => db.Change(s => {
    var cid = (f.Id ?? "").Trim();
    var idx = s.Classes.FindIndex(c => string.Equals(c.Id, cid, StringComparison.OrdinalIgnoreCase));
    Store.Check(idx >= 0, "班级不存在");
    var stuCnt = s.Users.Count(u => u.Role == "student" && string.Equals(u.ClassId, cid, StringComparison.OrdinalIgnoreCase));
    Store.Check(stuCnt == 0, $"无法删除班级：仍有 {stuCnt} 名学生归属该班级，请先迁移或删除学生");
    var crsCnt = s.Courses.Count(c => string.Equals(c.ClassId, cid, StringComparison.OrdinalIgnoreCase));
    Store.Check(crsCnt == 0, $"无法删除班级：仍有 {crsCnt} 门课程排给该班级，请先处理相关课程");
    for (int k = 0; k < s.Users.Count; k++) {
        if (s.Users[k].Role != "student" && string.Equals(s.Users[k].ClassId, cid, StringComparison.OrdinalIgnoreCase)) {
            s.Users[k] = s.Users[k] with { ClassId = "" };
        }
    }
    var removedClass = s.Classes[idx];
    for (int k = 0; k < s.Announcements.Count; k++) {
        var ann = s.Announcements[k];
        if (ann.TargetScope == "class" && string.Equals(ann.TargetValue, removedClass.Id, StringComparison.OrdinalIgnoreCase)) {
            s.Announcements[k] = ann with { TargetValue = $"已删除:{removedClass.Id}" };
        }
    }
    s.Classes.RemoveAt(idx);
    s.RecordAudit(http.User.Identity?.Name ?? "admin", "admin", "class.delete", "class", removedClass.Id, $"删除班级「{removedClass.Name}」");
}));

app.MapPost(ApiRoutes.AdminBooking, (Decision d, HttpContext c) => {
    if (!TryGetPermittedCaller(db, c, "booking:approve", out var caller)) return Results.Forbid();
    return db.Change(s => {
        var now = CampusClock.Now;
        s.SweepExpiredBookings(now);
        s.ReviewPendingBooking(d.Id, d.Status, caller!, now);
    });
}).RequireAuthorization();

app.MapPost(ApiRoutes.AdminBookingBatch, (BatchDecision d, HttpContext c) => {
    if (!TryGetPermittedCaller(db, c, "booking:approve", out var caller)) return Results.Forbid();
    var ids = (d.Ids ?? []).Distinct().ToList();
    Store.Check(ids.Count is >= 1 and <= 200, "请选择 1 至 200 条申请");
    Store.Check(d.Status is "已通过" or "已拒绝", "审核结果只能是通过或拒绝");
    var results = new List<object>();
    long nextVer = 0;
    string nextUpdatedAt = "";
    db.Change(s => {
        var now = CampusClock.Now;
        s.SweepExpiredBookings(now);
        foreach (var id in ids) {
            try {
                s.ReviewPendingBooking(id, d.Status, caller!, now);
                results.Add(new { id, ok = true, error = "" });
            } catch (InvalidDataException ex) {
                results.Add(new { id, ok = false, error = ex.Message });
            }
        }
        s.TouchVersion();
        nextVer = s.Version;
        nextUpdatedAt = s.UpdatedAt;
    }, bumpVersion: false);
    return Results.Ok(new { version = nextVer, updatedAt = nextUpdatedAt, results });
}).RequireAuthorization();

app.MapPost(ApiRoutes.AdminRepair, (RepairDecision d, HttpContext c) => {
    if (!TryGetPermittedCaller(db, c, "repair:manage", out var caller)) return Results.Forbid();
    return db.Change(s => {
        var now = CampusClock.Now;
        var i = s.Repairs.FindIndex(r => r.Id == d.Id);
        Store.Check(
            i >= 0 && ((s.Repairs[i].Status == "待处理" && d.Status == "处理中") || (s.Repairs[i].Status == "处理中" && d.Status == "已完成")),
            "工单状态已变化");
        string expectedEnd = "";
        DateTimeOffset parsedExp = default;
        if (d.Status == "处理中") {
            if (!string.IsNullOrWhiteSpace(d.ExpectedEnd)) {
                Store.Check(CampusClock.TryParseExpectedEnd(d.ExpectedEnd, out parsedExp) && parsedExp > now, "预计恢复时间须晚于当前时间");
                expectedEnd = parsedExp.ToString("O", CultureInfo.InvariantCulture);
            } else {
                parsedExp = now.AddHours(4);
                expectedEnd = parsedExp.ToString("O", CultureInfo.InvariantCulture);
            }
        }
        var cur = s.Repairs[i];
        s.Repairs[i] = cur with { Status = d.Status, ExpectedEnd = expectedEnd };
        var loc = string.IsNullOrEmpty(cur.Room) ? s.BuildingLabel(cur.Building) : s.RoomLabel(cur.Room);
        var extra = d.Status == "处理中" ? $"（预计恢复时间：{parsedExp:yyyy-MM-dd HH:mm}）" : "，空间已恢复开放";
        s.TryNotifyUser(cur.Owner, "repair", $"报修工单状态更新：{d.Status}", $"您报修的「{loc} · {cur.Note}」当前进度为「{d.Status}」{extra}。", "repairs", cur.Id.ToString());
        s.RecordAudit(caller!.Name, caller.Role, "repair.status", "repair", cur.Id.ToString(), $"推进报修工单「{loc}」状态：{cur.Status} -> {d.Status}", $"{{\"status\":\"{cur.Status}\"}}", $"{{\"status\":\"{d.Status}\"}}");
        if (d.Status == "已完成") {
            s.SweepAndPromoteAllWaitlists(now);
        } else {
            // 维修期间落在该空间的已通过预约和候补，提醒当事人另做安排
            bool Affected(string room, DateOnly date, int start, int end) {
                if (!(room == cur.Room || (cur.Room == "" && s.Rooms.Any(x => x.Id == room && x.Building == cur.Building)))) return false;
                var day0 = new DateTimeOffset(date.Year, date.Month, date.Day, 0, 0, 0, CampusClock.ZoneOffset);
                return day0.AddMinutes(end) > now && day0.AddMinutes(start) < parsedExp;
            }
            foreach (var b in s.Bookings.Where(b => b.Status == "已通过" && Affected(b.Room, b.Date, b.Start, b.End)).ToList()) {
                s.TryNotifyUser(b.Owner, "booking", "预约教室进入维修", $"您预约的 {s.RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {State.FormatClock(b.Start)}-{State.FormatClock(b.End)}）所在空间正在维修{extra}，届时可能无法使用，请留意或改约。", "bookings", b.Id.ToString());
            }
            foreach (var w in s.Waitlists.Where(w => w.Status == "候补中" && Affected(w.Room, w.Date, w.Start, w.End)).ToList()) {
                s.TryNotifyUser(w.Owner, "booking", "候补教室进入维修", $"您候补的 {s.RoomLabel(w.Room)}（{w.Date:yyyy-MM-dd} {State.FormatClock(w.Start)}-{State.FormatClock(w.End)}）所在空间正在维修{extra}，维修期间不会递补。", "bookings", w.Id.ToString());
            }
        }
    });
}).RequireAuthorization();

management.MapPost(ApiRoutes.AdminBuilding, (BuildingInput b, HttpContext c) => db.Change(s => {
    var bid = (b.Id ?? "").Trim().ToLowerInvariant();
    Store.Check(bid.Length is >= 2 and <= 32 && bid.All(ch => ch is (>= 'a' and <= 'z') or (>= '0' and <= '9') or '_' or '-'),
        "建筑编号须为 2 至 32 位小写字母、数字、连字符或下划线");
    Store.Text(b.Name, max: 128, label: "建筑名称");
    Store.Text(b.Kind, max: 64, label: "用途分类");
    Store.Check(b.Floors is >= 1 and <= 99, "楼层数须在 1 至 99 层之间");
    var i = s.Buildings.FindIndex(x => string.Equals(x.Id, bid, StringComparison.OrdinalIgnoreCase));
    if (b.IsNew == true) {
        if (i >= 0) throw new ConflictDataException($"建筑编号「{bid}」已存在");
        double x = b.X ?? 0;
        double z = b.Z ?? 0;
        Store.Check(x is >= -600 and <= 600 && z is >= -600 and <= 600, "建筑场景坐标 X/Z 须在 -600 至 600 之间");
        s.Buildings.Add(new(bid, b.Name.Trim(), b.Kind.Trim(), b.Floors, x, z));
        s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "building.create", "building", bid, $"新增建筑「{b.Name.Trim()}」（{b.Kind.Trim()}，{b.Floors} 层）");
    } else {
        Store.Check(i >= 0, "建筑不存在");
        Store.Check(!s.Rooms.Any(r => r.Building == s.Buildings[i].Id && r.Floor > b.Floors),
            "楼层数不可低于已有教室的最高楼层");
        var cur = s.Buildings[i];
        double nx = b.X ?? cur.X;
        double nz = b.Z ?? cur.Z;
        Store.Check(nx is >= -600 and <= 600 && nz is >= -600 and <= 600, "建筑场景坐标 X/Z 须在 -600 至 600 之间");
        var bookableBefore = s.Rooms.Where(x => x.Building == cur.Id && s.IsBookableRoom(x)).ToList();
        s.Buildings[i] = cur with { Name = b.Name.Trim(), Kind = b.Kind.Trim(), Floors = b.Floors, X = nx, Z = nz };
        foreach (var room in bookableBefore.Where(x => !s.IsBookableRoom(x))) s.RetireRoomBookability(room.Id, CampusClock.Now);
        s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "building.update", "building", cur.Id, $"修改建筑「{b.Name.Trim()}」（{b.Kind.Trim()}，{b.Floors} 层）");
    }
}));

management.MapPost(ApiRoutes.AdminBuildingDelete, (KeyInput f, HttpContext c) => db.Change(s => {
    var bid = (f.Id ?? "").Trim();
    var idx = s.Buildings.FindIndex(b => string.Equals(b.Id, bid, StringComparison.OrdinalIgnoreCase));
    Store.Check(idx >= 0, "建筑不存在");
    var actualId = s.Buildings[idx].Id;
    var rmCnt = s.Rooms.Count(r => r.Building == actualId);
    Store.Check(rmCnt == 0, $"无法删除建筑：该建筑下仍有 {rmCnt} 间教室，请先删除关联教室");
    var rpCnt = s.Repairs.Count(r => r.Building == actualId && r.Status != "已完成");
    Store.Check(rpCnt == 0, $"无法删除建筑：该建筑仍有 {rpCnt} 条未完成报修工单");
    int removedRepairs = s.Repairs.RemoveAll(r => r.Building == actualId);
    int removedPlans = s.EvacuationPlans.RemoveAll(p => p.BuildingId == actualId);
    var removedBuilding = s.Buildings[idx];
    s.Buildings.RemoveAt(idx);
    s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "building.delete", "building", actualId,
        $"删除建筑「{removedBuilding.Name}」，一并删除已完成报修 {removedRepairs} 条、疏散预案 {removedPlans} 份");
}));

management.MapPost(ApiRoutes.AdminRoom, (Room r, HttpContext c) => db.Change(s => {
    int countBefore = s.Rooms.Count;
    var bookableBefore = s.Rooms.Where(s.IsBookableRoom).Select(x => x.Id).ToList();
    if (!s.UpsertRoom(r)) { s.NoOp = true; return; }
    foreach (var rid in bookableBefore) {
        var after = s.Rooms.FirstOrDefault(x => x.Id == rid);
        if (after != null && !s.IsBookableRoom(after)) s.RetireRoomBookability(rid, CampusClock.Now);
    }
    // 空 Id 时按「同楼同名」命中已有教室，审计要按实际结果记 create 或 update
    bool created = s.Rooms.Count > countBefore;
    var saved = created
        ? s.Rooms[^1]
        : s.Rooms.First(x => string.IsNullOrWhiteSpace(r.Id)
            ? x.Building == r.Building && string.Equals(x.Name, r.Name.Trim(), StringComparison.OrdinalIgnoreCase)
            : string.Equals(x.Id, r.Id.Trim(), StringComparison.OrdinalIgnoreCase));
    s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", created ? "room.create" : "room.update", "room", saved.Id,
        $"{(created ? "新增" : "修改")}教室 {saved.Building} · {saved.Name}（{saved.Capacity} 座）");
}));

management.MapPost(ApiRoutes.AdminRoomDelete, (KeyInput f, HttpContext c) => db.Change(s => {
    var idx = s.Rooms.FindIndex(r => string.Equals(r.Id, (f.Id ?? "").Trim(), StringComparison.OrdinalIgnoreCase));
    Store.Check(idx >= 0, "教室不存在");
    var rid = s.Rooms[idx].Id;
    var crsCnt = s.Courses.Count(c => c.Room == rid);
    Store.Check(crsCnt == 0, $"无法删除教室：该教室排有 {crsCnt} 门课程，请先调课或删除关联课程");
    var bkCnt = s.Bookings.Count(b => b.Room == rid && s.IsBookingOccupying(b, CampusClock.Now));
    Store.Check(bkCnt == 0, $"无法删除教室：该教室有 {bkCnt} 条待审或已生效预约，请先取消预约");
    var rpCnt = s.Repairs.Count(r => r.Room == rid && r.Status != "已完成");
    Store.Check(rpCnt == 0, $"无法删除教室：该教室有未完成报修工单");
    var wlCnt = s.Waitlists.Count(w => w.Room == rid && w.Status == "候补中");
    Store.Check(wlCnt == 0, $"无法删除教室：该教室还有 {wlCnt} 条候补，请先取消");
    // Clean up completed repair logs and historical bookings/waitlists referencing this room so zero orphans remain (F-13)
    s.Repairs.RemoveAll(r => r.Room == rid);
    s.Waitlists.RemoveAll(w => w.Room == rid);
    s.Bookings.RemoveAll(b => b.Room == rid);
    s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "room.delete", "room", rid,
        $"删除教室 {s.RoomLabel(rid)}，并清理其历史预约、候补与已完成报修");
    s.Rooms.RemoveAt(idx);
}));

app.MapPost(ApiRoutes.AdminCourse, (CourseInput f, HttpContext c) => {
    if (!TryGetPermittedCaller(db, c, "course:write", out var caller)) return Results.Forbid();
    return db.Change(s => {
        var now = CampusClock.Now;
        var (saved, _, scheduleChanged) = s.UpsertCourse(f, sendIndividualNotifications: true);
        s.RecordAudit(caller!.Name, caller.Role, "course.upsert", "course", saved.Id, $"维护课程《{saved.Name}》（{s.RoomLabel(saved.Room)} {State.WeekdayLabel(saved.Day)} {State.FormatClock(saved.Start)}-{State.FormatClock(saved.End)}）");
        if (scheduleChanged) {
            s.SweepAndPromoteAllWaitlists(now);
        }
    });
}).RequireAuthorization();

app.MapPost(ApiRoutes.AdminCourseDelete, (KeyInput f, HttpContext c) => {
    if (!TryGetPermittedCaller(db, c, "course:write", out var caller)) return Results.Forbid();
    return db.Change(s => {
        var now = CampusClock.Now;
        var cid = (f.Id ?? "").Trim();
        var idx = s.Courses.FindIndex(x => x.Id == cid);
        Store.Check(idx >= 0, "课程不存在");
        var removed = s.Courses[idx];
        s.Courses.RemoveAt(idx);
        var desc = $"原排于 {State.WeekdayLabel(removed.Day)} {State.FormatClock(removed.Start)}-{State.FormatClock(removed.End)}（{s.RoomLabel(removed.Room)}）的《{removed.Name}》已从课表中移除。";
        s.TryNotifyUser(removed.TeacherId, "course", $"课程移除通知：{removed.Name}", desc, "timetable");
        s.TryNotifyClass(removed.ClassId, "course", $"班级课表变更：{removed.Name} 已移除", desc, "timetable");
        s.RecordAudit(caller!.Name, caller.Role, "course.delete", "course", removed.Id, $"移除课程《{removed.Name}》");
        s.SweepAndPromoteAllWaitlists(now);
    });
}).RequireAuthorization();

// Unified Batch Import (Classes -> Rooms -> Courses with explicit-ID upsert, pre-import auto snapshot, idempotency, version bump, and audit) (F-8, F-9, F-18, E4)
management.MapPost(ApiRoutes.AdminImport, (ImportInput f, HttpContext c) => {
    var results = new List<ImportItemResult>();
    int succeeded = 0, failed = 0, skippedDuplicate = 0, actualMutations = 0;
    bool anyCourseScheduleChanged = false;
    var mutatedClasses = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
    var mutatedTeachers = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
    int distributedStudents = 0;
    var importWarnings = new List<string>();

    var classes = f.Classes ?? [];
    var rooms = f.Rooms ?? [];
    var courses = f.Courses ?? [];
    Store.Check(Array.IndexOf(classes, null) < 0, $"第 {Array.IndexOf(classes, null) + 1} 条班级记录为空");
    Store.Check(Array.IndexOf(rooms, null) < 0, $"第 {Array.IndexOf(rooms, null) + 1} 条教室记录为空");
    Store.Check(Array.IndexOf(courses, null) < 0, $"第 {Array.IndexOf(courses, null) + 1} 条课程记录为空");
    bool hasAnyItems = classes.Length > 0 || rooms.Length > 0 || courses.Length > 0;
    if (!hasAnyItems) {
        return Results.Json(new { error = "导入内容为空：至少需要一条班级、教室或课程记录（修改学期起点请使用学期设置）" }, statusCode: 400);
    }
    if (classes.Length + rooms.Length + courses.Length > State.MaxImportItems) {
        return Results.Json(new { error = $"单次导入最多 {State.MaxImportItems} 条记录，请拆分后分批导入" }, statusCode: 400);
    }
    // 先在只读副本上试跑一遍：全部失败或全部幂等时不建快照；会写库时快照失败就中止
    bool willMutate = db.Read(s => {
        var now = CampusClock.Now;
        s.SweepExpiredBookings(now);
        bool any = f.SemesterStartDate.HasValue
            && s.GetMeta("semester.startDate") != State.AlignMonday(f.SemesterStartDate.Value).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
        foreach (var cl in classes) {
            var deptKey = !string.IsNullOrWhiteSpace(cl.DepartmentId) ? cl.DepartmentId : (cl.DepartmentCode ?? "");
            var candidate = new SchoolClass(cl.Id, cl.Name, cl.Grade, cl.Department ?? "", deptKey, cl.HeadTeacherId ?? "", cl.Active == false ? 0 : 1);
            try { any |= s.UpsertClass(candidate, isEditOnly: false, allowOverwrite: true); } catch (Exception ex) when (ex is InvalidDataException or ConflictDataException) { }
        }
        foreach (var r in rooms) {
            try { any |= s.ImportRoom(r, now); } catch (Exception ex) when (ex is InvalidDataException or ConflictDataException) { }
        }
        foreach (var cItem in courses) {
            try { any |= !s.UpsertCourse(cItem, sendIndividualNotifications: false).Item2; } catch (Exception ex) when (ex is InvalidDataException or ConflictDataException) { }
        }
        return any;
    });
    var autoSnap = willMutate ? db.TryCreateAutoSnapshot("pre-import") : null;
    if (willMutate && db.SupportsFileSnapshot && autoSnap == null) {
        return Results.Json(new { error = "无法创建导入前的保护快照，已中止导入，请检查磁盘空间后重试" }, statusCode: 500);
    }

    db.Change(s => {
        var now = CampusClock.Now;
        s.SweepExpiredBookings(now);

        for (int idx = 0; idx < classes.Length; idx++) {
            var cl = classes[idx];
            try {
                var deptKey = !string.IsNullOrWhiteSpace(cl.DepartmentId) ? cl.DepartmentId : (cl.DepartmentCode ?? "");
                var candidate = new SchoolClass(cl.Id, cl.Name, cl.Grade, cl.Department ?? "", deptKey, cl.HeadTeacherId ?? "", cl.Active == false ? 0 : 1);
                bool mutated = s.UpsertClass(candidate, isEditOnly: false, allowOverwrite: true, actor: c.User.Identity?.Name ?? "admin");
                succeeded++;
                if (mutated) actualMutations++;
                else skippedDuplicate++;
                results.Add(new("class", idx + 1, cl.Id ?? "", true, mutated ? "导入成功" : "幂等跳过（班级无变更）"));
            } catch (Exception ex) when (ex is InvalidDataException or ConflictDataException) {
                failed++;
                results.Add(new("class", idx + 1, cl.Id ?? "", false, ex.Message));
            }
        }

        for (int idx = 0; idx < rooms.Length; idx++) {
            var r = rooms[idx];
            try {
                bool mutated = s.ImportRoom(r, CampusClock.Now);
                succeeded++;
                if (mutated) actualMutations++;
                else skippedDuplicate++;
                results.Add(new("room", idx + 1, string.IsNullOrEmpty(r.Id) ? $"{r.Building}-{r.Name}" : r.Id, true, mutated ? "导入成功" : "幂等跳过（教室无变更）"));
            } catch (Exception ex) when (ex is InvalidDataException or ConflictDataException) {
                failed++;
                results.Add(new("room", idx + 1, string.IsNullOrEmpty(r.Id) ? $"{r.Building}-{r.Name}" : r.Id, false, ex.Message));
            }
        }

        for (int idx = 0; idx < courses.Length; idx++) {
            var cItem = courses[idx];
            try {
                var (saved, wasIdempotentSkip, schedChanged) = s.UpsertCourse(cItem, sendIndividualNotifications: false);
                succeeded++;
                if (wasIdempotentSkip) {
                    skippedDuplicate++;
                } else {
                    actualMutations++;
                    mutatedClasses.Add(saved.ClassId);
                    mutatedTeachers.Add(saved.TeacherId);
                    if (schedChanged) anyCourseScheduleChanged = true;
                }
                results.Add(new("course", cItem.Row is > 0 ? cItem.Row.Value : idx + 1, saved.Id, true, wasIdempotentSkip ? "幂等跳过（已存在相同排课）" : $"已排入第{saved.StartWeek}-{saved.EndWeek}周（{State.WeekTypeText(saved.WeekType)}）并分发至 {s.ClassLabel(saved.ClassId)}"));
            } catch (Exception ex) when (ex is InvalidDataException or ConflictDataException) {
                failed++;
                results.Add(new("course", cItem.Row is > 0 ? cItem.Row.Value : idx + 1, string.IsNullOrEmpty(cItem.Id) ? $"{cItem.Room}-{cItem.Day}-{cItem.Start}" : cItem.Id, false, ex.Message));
            }
        }

        bool semesterChanged = false;
        // 学期起点独立生效：即使本次所有行都幂等跳过，也不能声称导入成功却忽略它
        if (f.SemesterStartDate.HasValue) {
            var aligned = State.AlignMonday(f.SemesterStartDate.Value);
            var formatted = aligned.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            if (s.GetMeta("semester.startDate") != formatted) {
                s.SetMeta("semester.startDate", formatted);
                semesterChanged = true;
            }
        }

        if (semesterChanged) importWarnings = s.AuditCalendarAndSemesterImpact(now, notifyOwners: true);
        if (anyCourseScheduleChanged || semesterChanged) {
            s.SweepAndPromoteAllWaitlists(now);
        }

        foreach (var cid in mutatedClasses) {
            var classStudents = s.Users.Where(u => u.Role == "student" && string.Equals(u.ClassId, cid, StringComparison.OrdinalIgnoreCase)).ToList();
            distributedStudents += classStudents.Count;
            var totalForClass = s.Courses.Count(x => string.Equals(x.ClassId, cid, StringComparison.OrdinalIgnoreCase));
            foreach (var stu in classStudents) {
                s.TryNotifyUser(stu.Name, "course", "新课表已按名单分发到账", $"{stu.RealName}同学，管理员已更新 {s.ClassLabel(cid)} 课程表（共 {totalForClass} 门课程，含起止周次与单双周安排），点击即可查看周课表网格。", "timetable", cid);
            }
        }
        foreach (var tid in mutatedTeachers) {
            var totalForTea = s.Courses.Count(x => string.Equals(x.TeacherId, tid, StringComparison.OrdinalIgnoreCase));
            s.TryNotifyUser(tid, "course", "授课课表已同步分发", $"管理员已完成最新排课导入，您当前共关联 {totalForTea} 门授课任务（含起止周与单双周），请核对授课课表。", "timetable", tid);
        }

        if (actualMutations > 0 || semesterChanged) {
            s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "data.batch_import", "import", $"{actualMutations}", $"批量导入变更 {actualMutations} 项、跳过 {skippedDuplicate} 项、失败 {failed} 项（前序快照：{autoSnap ?? "无"}）");
            s.TouchVersion();
        }
    }, bumpVersion: false);

    var payload = new {
        succeeded,
        failed,
        skippedDuplicate,
        actualMutations,
        snapshotName = autoSnap,
        distributedClasses = mutatedClasses.Count,
        distributedStudents,
        distributedTeachers = mutatedTeachers.Count,
        results,
        warnings = importWarnings,
        error = failed > 0 && succeeded == 0 ? $"全部 {failed} 条记录校验失败，请检查 results 明细" : null
    };
    return failed > 0 && succeeded == 0
        ? Results.Json(payload, statusCode: 400)
        : Results.Ok(payload);
});

// ============================================================================
// Stage 4: Strictly Isolated Read-Only AI & Knowledge Base (D1/D4/D5/D6, T-AI1~5)
// ============================================================================

app.MapPost(ApiRoutes.AiQuery, async (AiQueryInput f, HttpContext c, CancellationToken ct) => {
    var ip = AuthHelper.ClientIp(c);
    bool isGuest = c.User.Identity?.IsAuthenticated != true;
    var callerName = isGuest ? $"guest:{ip}" : (c.User.Identity!.Name ?? "guest");
    // Hard ceiling checked before touching the database so anonymous floods never reach Load/Save.
    if (!RateGuard.Allow($"ai:ip:{ip}", State.MaxAiQueryRatePerMin, 60)) {
        return Results.Json(new { error = "智能问答请求过于频繁，请稍候再试" }, statusCode: 429);
    }
    // 空问题/超长问题不需要读库：先于 db.Read 拒绝，登录用户也先过一道硬上限，管理员调低的阈值在读库后再精确判断
    var qLen = (f.Question ?? "").Trim().Length;
    if (qLen == 0 || qLen > 300) {
        return Results.Ok(new AiQueryResult("请输入 1 至 300 字的校园查询问题，例如「明天下午三点哪有 60 座带投影的空教室」。", "rule-engine", false, "", "invalid", false, [], [], 0));
    }
    if (!RateGuard.Allow($"ai-hard:{callerName}", State.MaxAiQueryRatePerMin, 60)) {
        return Results.Json(new { error = "智能问答请求过于频繁，请稍候再试" }, statusCode: 429);
    }
    var (snap, llmCfg, rateLimit, callerRole) = db.Read(s => {
        var now = CampusClock.Now;
        var u = c.User.Identity?.IsAuthenticated == true ? s.FindUser(c.User.Identity.Name) : null;
        return (s.ToReadOnlySnapshot(u, now), ResolveLlmConfig(s), s.AiQueryRatePerMin, u?.Role ?? "guest");
    });

    if (!RateGuard.Allow($"ai:{callerName}", rateLimit, 60)) {
        return Results.Json(new { error = $"智能问答请求过于频繁（每分钟限 {rateLimit} 次），请稍候再试" }, statusCode: 429);
    }

    var result = await ReadOnlyKnowledgeService.QueryAsync(snap, f.Question ?? "", llmCfg, ct);

    // T-AI2 / E2: Audit every AI query (actor, intent, blocked flag, mode) without storing sensitive payloads
    var qPreview = (f.Question ?? "").Trim();
    if (qPreview.Length > 120) qPreview = qPreview[..120] + "…";
    // Guests: at most a few audit rows per source per minute so anonymous traffic cannot flood the audit table.
    // 登录用户同样设上限（每分钟 30 条），被安全策略拦截的查询始终记录。
    bool writeAudit = result.Blocked || RateGuard.Allow($"ai-audit:{callerName}", isGuest ? 3 : 30, 60);
    if (writeAudit) {
        db.Change(s => {
            s.RecordAudit(
                isGuest ? $"guest:{ip}" : (c.User.Identity!.Name ?? "user"),
                callerRole,
                result.Blocked ? "ai.query.blocked" : "ai.query",
                "ai",
                result.Intent,
                $"[{result.Mode}] 提问「{qPreview}」-> 命中 {result.Items.Length} 条"
                + (result.Mode == "llm-cli" ? $"，执行 {result.Citations.Count(x => x.StartsWith("$ ", StringComparison.Ordinal))} 条只读命令" : "")
                + $"（{result.ElapsedMs}ms）");
        }, bumpVersion: false);
    }

    return Results.Ok(result);
});

app.MapPost(ApiRoutes.AiRecommendRooms, (RoomRecommendRequest req, HttpContext c) => {
    // 匿名也可调用，且每次都要读库做全校空闲演算：先按来源 IP / 登录账号限流，再读库
    var recIp = AuthHelper.ClientIp(c);
    if (!RateGuard.Allow($"ai-rec:ip:{recIp}", State.MaxAiQueryRatePerMin, 60)
        || (c.User.Identity?.IsAuthenticated == true && !RateGuard.Allow($"ai-rec:{c.User.Identity.Name}", State.MaxAiQueryRatePerMin, 60))) {
        return Results.Json(new { error = "房间推荐请求过于频繁，请稍候再试" }, statusCode: 429);
    }
    if ((req.EquipmentKeyword?.Length ?? 0) > 40 || (req.FromBuildingId?.Length ?? 0) > 64 || (req.Date?.Length ?? 0) > 16) {
        return Results.BadRequest(new { error = "推荐条件过长，请缩短后重试" });
    }
    var snap = db.Read(s => {
        var u = c.User.Identity?.IsAuthenticated == true ? s.FindUser(c.User.Identity.Name) : null;
        return s.ToReadOnlySnapshot(u, CampusClock.Now);
    });
    var items = ReadOnlyKnowledgeService.RecommendRooms(snap, req, out var notice);
    return Results.Ok(new {
        count = items.Length,
        items,
        notice
    });
});

app.MapPost(ApiRoutes.AiCourseConflicts, (CourseConflictRequest req, HttpContext c) => {
    var caller = db.Read(s => s.FindUser(c.User.Identity?.Name));
    if (caller == null || !caller.IsActive || !(caller.Role is "admin" or "teacher" or "dept_admin" || State.HasPermission(caller, "course:write"))) {
        return Results.Forbid();
    }
    Store.Check(!string.IsNullOrWhiteSpace(req.Room) && !string.IsNullOrWhiteSpace(req.Name) && !string.IsNullOrWhiteSpace(req.ClassId),
        "请填写课程名称、教室和班级");
    Store.Slot(req.Start, req.End);
    Store.Check(req.Day is >= 1 and <= 7, "星期须为 1 至 7");
    var snap = db.Read(s => s.ToReadOnlySnapshot(caller, CampusClock.Now));
    var analysis = ReadOnlyKnowledgeService.AnalyzeCourseConflicts(snap, req);
    return Results.Ok(analysis);
}).RequireAuthorization();

app.MapGet(ApiRoutes.AiInsights, (HttpContext c) => {
    var caller = db.Read(s => s.FindUser(c.User.Identity?.Name));
    if (caller == null || !caller.IsActive || !(caller.Role is "admin" or "teacher" or "dept_admin" or "observer" or "maintainer" || State.HasPermission(caller, "analytics:read"))) {
        return Results.Forbid();
    }
    var snap = db.Read(s => s.ToReadOnlySnapshot(caller, CampusClock.Now));
    return Results.Ok(ReadOnlyKnowledgeService.BuildInsights(snap, partialScope: !State.HasPermission(caller, "analytics:read")));
}).RequireAuthorization();

// ============================================================================
// Stage 4: Enterprise Operations & Governance (E1 ~ E7)
// ============================================================================

// E1: Multi-dimensional Analytics Dashboard & CSV Export
static object BuildAnalyticsPayload(State s, DateTimeOffset now) {
    var teachingRooms = s.Rooms.Where(s.IsTeachingRoom).ToList();
    int totalRooms = s.Rooms.Count;
    int totalTeachingRooms = teachingRooms.Count;

    var buildingStats = s.Buildings.Select(b => {
        var bRooms = s.Rooms.Where(r => r.Building == b.Id).ToList();
        var bRoomIds = bRooms.Select(r => r.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var bCourses = s.Courses.Where(c => bRoomIds.Contains(c.Room)).ToList();
        var bBookings = s.Bookings.Where(bk => bRoomIds.Contains(bk.Room)).ToList();
        var bRepairs = s.Repairs.Where(rp => rp.Building == b.Id).ToList();
        double utilizationPct = s.TeachingUtilizationPct(bRooms, bCourses);
        return new {
            buildingId = b.Id,
            buildingName = b.Name,
            kind = b.Kind,
            roomCount = bRooms.Count,
            courseCount = bCourses.Count,
            bookingCount = bBookings.Count,
            approvedBookings = bBookings.Count(bk => bk.Status == "已通过"),
            repairCount = bRepairs.Count,
            openRepairs = bRepairs.Count(rp => rp.Status != "已完成"),
            utilizationPct
        };
    }).OrderByDescending(x => x.utilizationPct).ThenByDescending(x => x.courseCount).ToArray();

    int totalBookings = s.Bookings.Count;
    int approvedBookings = s.Bookings.Count(b => b.Status == "已通过");
    int pendingBookings = s.Bookings.Count(b => s.EffectiveBookingStatus(b, now) == "待审核");
    int rejectedBookings = s.Bookings.Count(b => b.Status == "已拒绝");
    int cancelledBookings = s.Bookings.Count(b => b.Status == "已取消");
    int expiredBookings = s.Bookings.Count(b => s.EffectiveBookingStatus(b, now) == "已过期");
    int decidedBookings = approvedBookings + rejectedBookings;
    double approvalRatePct = decidedBookings > 0 ? Math.Round(approvedBookings * 100.0 / decidedBookings, 1) : 100.0;

    int totalRepairs = s.Repairs.Count;
    int completedRepairs = s.Repairs.Count(r => r.Status == "已完成");
    int openRepairs = totalRepairs - completedRepairs;
    var ratedRepairs = s.Repairs.Where(r => r.Rating is >= 1 and <= 5).ToList();
    double avgRating = ratedRepairs.Count > 0 ? Math.Round(ratedRepairs.Average(r => r.Rating), 2) : 0.0;

    var repairByCategory = s.Repairs
        .GroupBy(r => string.IsNullOrWhiteSpace(r.Category) ? "其他" : r.Category)
        .Select(g => new {
            category = g.Key,
            total = g.Count(),
            open = g.Count(r => r.Status != "已完成"),
            completed = g.Count(r => r.Status == "已完成"),
            urgent = g.Count(r => r.Urgency == "紧急")
        })
        .OrderByDescending(x => x.total)
        .ToArray();

    var weekdayLoad = Enumerable.Range(1, 5).Select(dow => new {
        day = dow,
        label = State.WeekdayLabel(dow),
        courseCount = s.Courses.Count(c => c.Day == dow),
        occupiedRooms = s.Courses.Where(c => c.Day == dow).Select(c => c.Room).Distinct(StringComparer.OrdinalIgnoreCase).Count()
    }).ToArray();

    return new {
        generatedAt = now.ToString("O", CultureInfo.InvariantCulture),
        semesterName = s.SemesterName,
        summary = new {
            buildings = s.Buildings.Count,
            rooms = totalRooms,
            teachingRooms = totalTeachingRooms,
            classes = s.Classes.Count,
            courses = s.Courses.Count,
            users = s.Users.Count,
            activeUsers = s.Users.Count(u => u.IsActive),
            totalBookings,
            approvedBookings,
            pendingBookings,
            rejectedBookings,
            cancelledBookings,
            expiredBookings,
            approvalRatePct,
            totalRepairs,
            openRepairs,
            completedRepairs,
            ratedRepairs = ratedRepairs.Count,
            avgRepairRating = avgRating
        },
        buildingStats,
        repairByCategory,
        weekdayLoad
    };
}

app.MapGet(ApiRoutes.AdminAnalytics, (HttpContext c) => {
    if (!TryGetPermittedCaller(db, c, "analytics:read", out _)) return Results.Forbid();
    return Results.Ok(db.Read(s => BuildAnalyticsPayload(s, CampusClock.Now)));
}).RequireAuthorization();

app.MapGet(ApiRoutes.AdminAnalyticsExport, (HttpContext c) => {
    if (!TryGetPermittedCaller(db, c, "analytics:read", out _)) return Results.Forbid();
    var csv = db.Read(s => {
        var now = CampusClock.Now;
        var sb = new StringBuilder();
        sb.Append('\uFEFF');
        static string Esc(string v) => "\"" + State.CsvSafeCell(v ?? "").Replace("\"", "\"\"") + "\"";
        sb.AppendLine($"校园数字孪生运行统计报表,{Esc(s.SemesterName)},导出时间,{now:yyyy-MM-dd HH:mm:ss}");
        sb.AppendLine();
        sb.AppendLine("建筑编号,建筑名称,用途分类,空间数量,课程门次,预约总数,已通过预约,报修总数,未完成报修,教学周利用率(%)");
        foreach (var b in s.Buildings) {
            var bRooms = s.Rooms.Where(r => r.Building == b.Id).ToList();
            var ids = bRooms.Select(r => r.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
            var bCourses = s.Courses.Where(x => ids.Contains(x.Room)).ToList();
            var bBooks = s.Bookings.Where(x => ids.Contains(x.Room)).ToList();
            var bReps = s.Repairs.Where(x => x.Building == b.Id).ToList();
            double util = s.TeachingUtilizationPct(bRooms, bCourses);
            sb.AppendLine(string.Join(",",
                Esc(b.Id), Esc(b.Name), Esc(b.Kind),
                bRooms.Count, bCourses.Count, bBooks.Count,
                bBooks.Count(x => x.Status == "已通过"),
                bReps.Count, bReps.Count(x => x.Status != "已完成"),
                util.ToString("F1", CultureInfo.InvariantCulture)));
        }
        sb.AppendLine();
        sb.AppendLine("报修分类,总工单数,待处理/处理中,已完成,紧急工单");
        foreach (var g in s.Repairs.GroupBy(r => string.IsNullOrWhiteSpace(r.Category) ? "其他" : r.Category).OrderByDescending(x => x.Count())) {
            sb.AppendLine(string.Join(",", Esc(g.Key), g.Count(), g.Count(x => x.Status != "已完成"), g.Count(x => x.Status == "已完成"), g.Count(x => x.Urgency == "紧急")));
        }
        return sb.ToString();
    });
    c.Response.Headers.ContentDisposition = "attachment; filename=\"campus-analytics-report.csv\"";
    return Results.Text(csv, "text/csv; charset=utf-8");
}).RequireAuthorization();

// E2: Audit Log Query
app.MapGet(ApiRoutes.AdminAudit, (HttpContext c) => {
    if (!TryGetPermittedCaller(db, c, "audit:read", out _)) return Results.Forbid();
    var q = (c.Request.Query["q"].ToString() ?? "").Trim();
    var actionFilter = (c.Request.Query["action"].ToString() ?? "").Trim();
    var actorFilter = (c.Request.Query["actor"].ToString() ?? "").Trim();
    int limit = Math.Clamp(int.TryParse(c.Request.Query["limit"], out var l) ? l : 150, 1, 500);
    return Results.Ok(db.Read(s => {
        IEnumerable<AuditLogEntry> items = s.AuditLogs;
        if (!string.IsNullOrEmpty(actionFilter)) {
            items = items.Where(x => x.Action.Contains(actionFilter, StringComparison.OrdinalIgnoreCase));
        }
        if (!string.IsNullOrEmpty(actorFilter)) {
            items = items.Where(x => x.Actor.Contains(actorFilter, StringComparison.OrdinalIgnoreCase));
        }
        if (!string.IsNullOrEmpty(q)) {
            items = items.Where(x =>
                x.Summary.Contains(q, StringComparison.OrdinalIgnoreCase)
                || x.Action.Contains(q, StringComparison.OrdinalIgnoreCase)
                || x.Actor.Contains(q, StringComparison.OrdinalIgnoreCase)
                || x.TargetId.Contains(q, StringComparison.OrdinalIgnoreCase));
        }
        var matched = items.ToList();
        var list = matched.OrderByDescending(x => x.Created).Take(limit).ToArray();
        return new { total = matched.Count, count = list.Length, items = list };
    }));
}).RequireAuthorization();

// E3: Fine-Grained RBAC Role & Permissions Editor
management.MapPost(ApiRoutes.AdminUserPermissions, (UserPermissionsInput f, HttpContext c) => db.Change(s => {
    var target = (f.Name ?? "").Trim();
    var idx = s.Users.FindIndex(u => string.Equals(u.Name, target, StringComparison.OrdinalIgnoreCase));
    Store.Check(idx >= 0, $"账号不存在：{target}");
    var cur = s.Users[idx];

    string nextRole = string.IsNullOrWhiteSpace(f.Role) ? cur.Role : f.Role.Trim();
    Store.Check(nextRole != "disabled", "停用账号已独立为账号状态，请使用「停用/启用账号」操作，无需覆盖原角色");
    Store.Check(State.ValidRoles.Contains(nextRole), $"无效角色：{nextRole}");
    Store.Check(
        nextRole == "admin" || s.Users.Any(u => u.Role == "admin" && u.IsActive && !string.Equals(u.Name, cur.Name, StringComparison.OrdinalIgnoreCase)),
        "系统至少需保留一名启用中的管理员");
    Store.Check(!string.Equals(cur.Name, c.User.Identity?.Name, StringComparison.OrdinalIgnoreCase),
        "不能修改当前登录管理员自身的角色或权限，请由其他管理员操作");

    if (cur.Role == "teacher" && nextRole != "teacher") {
        var taught = s.Courses.Count(x => string.Equals(x.TeacherId, cur.Name, StringComparison.OrdinalIgnoreCase));
        Store.Check(taught == 0, $"无法变更角色：该教师名下仍有 {taught} 门授课任务");
        var htClasses = s.Classes.Where(cl => string.Equals(cl.HeadTeacherId, cur.Name, StringComparison.OrdinalIgnoreCase)).ToList();
        Store.Check(htClasses.Count == 0, $"无法变更角色：该教师仍担任班级（{string.Join("、", htClasses.Select(cl => cl.Name))}）的班主任，请先解除或交接任命");
    }

    if (nextRole == "student" && f.DepartmentIds is { Length: > 0 }) {
        throw new InvalidDataException("学生所属院系由所在班级自动派生，请通过调整班级修改院系");
    }

    string nextClassId = cur.ClassId;
    if (nextRole == "student") {
        var reqCid = string.IsNullOrWhiteSpace(f.ClassId) ? cur.ClassId : f.ClassId.Trim();
        var cls = s.ResolveClassStrict(reqCid);
        Store.Check(cls.Active == 1, "目标班级已停用，请选择在用班级");
        nextClassId = cls.Id;
    } else {
        nextClassId = "";
    }

    bool deptsChanged = false;
    if (nextRole == "student") {
        deptsChanged = s.ClearStaffDepartments(cur.Name);
    } else if (f.DepartmentIds != null) {
        var resolvedDepts = s.ResolveAssignableDepartmentIdsStrict(f.DepartmentIds);
        deptsChanged = s.SetStaffDepartments(cur.Name, resolvedDepts);
    }

    string nextPerms = cur.Permissions;
    if (f.Permissions != null) {
        var tokens = f.Permissions
            .Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(x => x.ToLowerInvariant())
            .Distinct()
            .ToArray();
        foreach (var tok in tokens) {
            Store.Check(State.ValidPermissions.Contains(tok, StringComparer.OrdinalIgnoreCase), $"无效权限标识：{tok}");
        }
        nextPerms = string.Join(",", tokens);
    }

    bool roleOrPermChanged = cur.Role != nextRole || cur.Permissions != nextPerms || deptsChanged;
    if (!roleOrPermChanged && string.Equals(cur.ClassId, nextClassId, StringComparison.OrdinalIgnoreCase)) {
        s.NoOp = true;
        return;
    }
    var oldCid = cur.ClassId;
    s.Users[idx] = cur with {
        Role = nextRole,
        ClassId = nextClassId,
        Permissions = nextPerms,
        SessionVersion = roleOrPermChanged ? cur.SessionVersion + 1 : cur.SessionVersion
    };
    if (nextRole == "student" && !string.Equals(oldCid, nextClassId, StringComparison.OrdinalIgnoreCase)) {
        s.NotifyStudentClassTransfer(cur, oldCid, nextClassId);
    }
    s.RecordAudit(
        c.User.Identity?.Name ?? "admin", "admin", "user.permissions", "user", cur.Name,
        $"更新账户「{cur.Name}」角色/权限：role={nextRole}, permissions=[{nextPerms}]",
        $"{{\"role\":\"{cur.Role}\",\"permissions\":\"{cur.Permissions}\"}}",
        $"{{\"role\":\"{nextRole}\",\"permissions\":\"{nextPerms}\"}}");
}));

// E4: SQLite WAL-safe Snapshot Backup, Download & Transactional Rollback
management.MapGet(ApiRoutes.AdminBackups, () => Results.Ok(new {
    supportsSnapshot = db.SupportsFileSnapshot,
    items = db.ListSnapshots(),
    note = db.SupportsFileSnapshot
        ? "SQLite 在线 WAL 安全快照（VACUUM INTO 原子生成，回滚前自动生成 pre-restore 保护快照）"
        : "当前编译为 MySQL 模式，请使用数据库端 mysqldump / 定时快照备份。"
}));

management.MapPost(ApiRoutes.AdminBackup, (BackupCreateInput f, HttpContext c) => {
    var created = db.CreateSnapshot(f.Label);
    db.Change(s => {
        s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "backup.create", "snapshot", created.Name,
            $"创建数据库在线快照「{created.Name}」（{created.SizeBytes / 1024} KB）");
    }, bumpVersion: false);
    return Results.Ok(new {
        name = created.Name,
        sizeBytes = created.SizeBytes,
        createdAt = created.Created.ToString("O", CultureInfo.InvariantCulture)
    });
});

management.MapGet(ApiRoutes.AdminBackupDownload, (string name, HttpContext c) => {
    var path = db.ResolveSnapshotPath(name);
    var bytes = File.ReadAllBytes(path);
    db.Change(s => {
        s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "backup.download", "snapshot", Path.GetFileName(path),
            $"下载数据库快照「{Path.GetFileName(path)}」（{bytes.Length / 1024} KB）");
    }, bumpVersion: false);
    return Results.File(bytes, "application/octet-stream", Path.GetFileName(path));
});

management.MapPost(ApiRoutes.AdminBackupRestore, (BackupRestoreInput f, HttpContext c) => {
    var actor = c.User.Identity?.Name ?? "admin";
    var (safetySnap, ver) = db.RestoreSnapshot(f.Name, actor);
    return Results.Ok(new {
        ok = true,
        restoredFrom = f.Name,
        preRestoreSnapshot = safetySnap,
        version = ver,
        message = $"已从快照「{f.Name}」完成事务级回滚，回滚前数据已自动备份至「{safetySnap}」"
    });
});

// E5: Semester Archiving & New Semester Rollover
management.MapGet(ApiRoutes.AdminArchives, () => Results.Ok(db.Read(s => new {
    currentSemester = s.SemesterName,
    items = s.SemesterArchives.OrderByDescending(a => a.Created).ToArray()
})));

management.MapPost(ApiRoutes.AdminSemesterArchive, (SemesterArchiveInput f, HttpContext c) => {
    Store.Check(f.Confirm, "学期归档与换期属于高危操作，请明确勾选二次确认（confirm = true）");
    var actor = c.User.Identity?.Name ?? "admin";
    // 参数先校验完再建保护快照，免得填错一次就多一份无用快照
    if (!string.IsNullOrWhiteSpace(f.NextSemesterName)) Store.Text(f.NextSemesterName, max: 100, label: "新学期名称");
    if (f.NextTotalWeeks.HasValue) Store.Check(f.NextTotalWeeks.Value is >= 4 and <= 30, "新学期总周数需在 4 至 30 周之间");
    var (curTotal, curExam) = db.Read(s => (s.TotalWeeks, s.ExamStartWeek));
    int nextTotal = f.NextTotalWeeks ?? curTotal;
    int nextExam = f.NextExamStartWeek ?? curExam;
    Store.Check(nextExam >= 1 && nextExam <= nextTotal + 1,
        f.NextExamStartWeek.HasValue
            ? $"考试周起始周须在 1 至 {nextTotal + 1} 之间"
            : $"当前考试周从第 {curExam} 周开始，超出新学期 {nextTotal} 周，请一并设置考试周起始周");
    var safetySnap = db.TryCreateAutoSnapshot("pre-archive");
    if (db.SupportsFileSnapshot && safetySnap == null) {
        return Results.Json(new { error = "无法创建归档前的保护快照，已中止归档，请检查磁盘空间后重试" }, statusCode: 500);
    }
    Guid archiveId = Guid.Empty;
    long nextVer = 0;
    string archivedName = "";

    db.Change(s => {
        var now = CampusClock.Now;
        archivedName = s.SemesterName;
        var summaryObj = new {
            semester = s.SemesterName,
            startDate = s.SemesterStartMonday.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
            totalWeeks = s.TotalWeeks,
            buildings = s.Buildings.Count,
            rooms = s.Rooms.Count,
            classes = s.Classes.Count,
            courses = s.Courses.Count,
            bookings = s.Bookings.Count,
            approvedBookings = s.Bookings.Count(b => b.Status == "已通过"),
            repairs = s.Repairs.Count,
            completedRepairs = s.Repairs.Count(r => r.Status == "已完成"),
            preArchiveSnapshot = safetySnap ?? ""
        };
        archiveId = Guid.NewGuid();
        s.SemesterArchives.Add(new(
            archiveId,
            s.SemesterName,
            s.SemesterStartMonday,
            s.TotalWeeks,
            s.Courses.Count,
            s.Bookings.Count,
            s.Repairs.Count,
            JsonSerializer.Serialize(summaryObj),
            actor,
            now));

        if (!string.IsNullOrWhiteSpace(f.NextSemesterName)) {
            Store.Text(f.NextSemesterName, max: 100, label: "新学期名称");
            s.SetMeta("semester.name", f.NextSemesterName.Trim());
        }
        if (f.NextStartDate.HasValue) {
            s.SetMeta("semester.startDate", State.AlignMonday(f.NextStartDate.Value).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture));
        }
        if (f.NextTotalWeeks.HasValue) {
            Store.Check(f.NextTotalWeeks.Value is >= 4 and <= 30, "新学期总周数需在 4 至 30 周之间");
            s.SetMeta("semester.totalWeeks", f.NextTotalWeeks.Value.ToString(CultureInfo.InvariantCulture));
        }
        if (f.NextExamStartWeek.HasValue) {
            s.SetMeta("semester.examStartWeek", f.NextExamStartWeek.Value.ToString(CultureInfo.InvariantCulture));
        }
        if (f.ClearCurrentSemesterData == true) {
            s.Courses.Clear();
            s.Bookings.Clear();
            s.Waitlists.Clear();
            s.CalendarEvents.Clear();
            s.SetMeta("seed.calendarInitialized", "1");
        } else if (f.NextStartDate.HasValue || f.NextTotalWeeks.HasValue || f.NextExamStartWeek.HasValue) {
            // 学期起止或考试周变了：与手动改学期一样复检现有预约并通知，再重新递补候补
            s.AuditCalendarAndSemesterImpact(now, notifyOwners: true);
            s.SweepAndPromoteAllWaitlists(now);
        }
        // 班级的 Grade 存的是入学届（如 2023），学年推进不改变入学届，因此「年级递进」不再改写该字段
        s.RecordAudit(actor, "admin", "semester.archive", "semester", archiveId.ToString(),
            $"归档学期「{archivedName}」（清空课表预约：{f.ClearCurrentSemesterData == true}，前序快照：{safetySnap ?? "无"}）");
        s.TouchVersion();
        nextVer = s.Version;
    }, bumpVersion: false);

    return Results.Ok(new {
        ok = true,
        archiveId,
        archivedSemester = archivedName,
        preArchiveSnapshot = safetySnap,
        version = nextVer,
        gradeNote = f.PromoteStudentGrades == true ? "班级年级字段表示入学届，学年推进不改变入学届，已保持不变" : null
    });
});

// E6: Open Data Sync API Keys & Unified SSO/OIDC Status + Callback Placeholder
static string HashApiKey(string rawKey) =>
    Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(rawKey))).ToLowerInvariant();

management.MapGet(ApiRoutes.AdminApiKeys, () => Results.Ok(db.Read(s => new {
    items = s.ApiKeys.OrderByDescending(k => k.Created).Select(k => new {
        k.Id, k.Name, k.KeyPrefix, k.Scope, enabled = k.Enabled == 1, k.CreatedBy, k.Created, k.LastUsed
    }).ToArray()
})));

management.MapPost(ApiRoutes.AdminApiKey, (ApiKeyCreateInput f, HttpContext c) => {
    Store.Text(f.Name, max: 64, label: "密钥名称");
    var scope = string.IsNullOrWhiteSpace(f.Scope) ? "read:all" : f.Scope.Trim();
    Store.Check(scope is "read:all" or "read:schedule" or "read:facilities", "权限范围仅支持 read:all、read:schedule 或 read:facilities");
    var rawKey = "ck_" + Convert.ToHexString(RandomNumberGenerator.GetBytes(20)).ToLowerInvariant();
    var prefix = rawKey[..11] + "…";
    var hash = HashApiKey(rawKey);
    var id = Guid.NewGuid();
    var actor = c.User.Identity?.Name ?? "admin";
    db.Change(s => {
        Store.Check(s.ApiKeys.Count < 30, "最多同时保留 30 个开放同步 API 密钥");
        s.ApiKeys.Add(new(id, f.Name.Trim(), prefix, hash, scope, 1, actor, CampusClock.Now, ""));
        s.RecordAudit(actor, "admin", "apikey.create", "apikey", id.ToString(), $"签发开放同步只读密钥「{f.Name.Trim()}」（{prefix}，scope={scope}）");
    });
    return Results.Ok(new {
        id,
        name = f.Name.Trim(),
        keyPrefix = prefix,
        apiKey = rawKey,
        scope,
        note = "密钥明文仅此一次展示，请妥善保存并通过请求头 X-API-Key 调用 /api/open/sync/snapshot。"
    });
});

management.MapPost(ApiRoutes.AdminApiKeyDelete, (IdInput f, HttpContext c) => db.Change(s => {
    var idx = s.ApiKeys.FindIndex(k => k.Id == f.Id);
    Store.Check(idx >= 0, "API 密钥不存在");
    var removed = s.ApiKeys[idx];
    s.ApiKeys.RemoveAt(idx);
    s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "apikey.revoke", "apikey", removed.Id.ToString(), $"吊销开放同步密钥「{removed.Name}」（{removed.KeyPrefix}）");
}));

app.MapGet(ApiRoutes.OpenSyncSnapshot, (HttpContext c) => {
    var rawKey = (c.Request.Headers["X-API-Key"].ToString() ?? "").Trim();
    if (string.IsNullOrEmpty(rawKey) || rawKey.Length < 16) {
        return Results.Json(new { error = "缺少有效请求头 X-API-Key" }, statusCode: 401);
    }
    if (!RateGuard.Allow($"opensync:ip:{AuthHelper.ClientIp(c)}", maxCount: 30, windowSeconds: 60)) {
        return Results.Json(new { error = "请求过于频繁，请稍后再试" }, statusCode: 429);
    }
    var hash = HashApiKey(rawKey);
    var hashBytes = Encoding.UTF8.GetBytes(hash);
    var hit = db.Read(s => {
        var key = s.ApiKeys.FirstOrDefault(k => k.Enabled == 1 && CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(k.KeyHash), hashBytes));
        if (key == null) return null;
        var includeSchedule = key.Scope is "read:all" or "read:schedule";
        var includeFacilities = key.Scope is "read:all" or "read:facilities";
        object payload = new {
            semester = new { name = s.SemesterName, startDate = s.SemesterStartMonday, totalWeeks = s.TotalWeeks, version = s.Version },
            scope = key.Scope,
            buildings = includeFacilities ? s.Buildings : [],
            rooms = includeFacilities ? s.Rooms : [],
            departments = includeSchedule
                ? s.Departments.OrderBy(d => d.SortOrder).Select(d => new { d.Id, d.Code, d.Name, active = d.Active == 1 }).ToArray()
                : [],
            classes = includeSchedule
                ? s.Classes.Select(cl => new { cl.Id, cl.Name, cl.Grade, Department = s.ClassDepartmentName(cl), cl.DepartmentId, cl.Active }).ToArray()
                : [],
            courses = includeSchedule ? s.Courses : [],
            calendarEvents = includeSchedule ? s.CalendarEvents : []
        };
        return new { key.Id, key.LastUsed, Payload = payload };
    });
    if (hit == null) {
        return Results.Json(new { error = "X-API-Key 无效或已吊销" }, statusCode: 401);
    }
    var now = CampusClock.Now;
    bool stale = !DateTimeOffset.TryParse(hit.LastUsed, CultureInfo.InvariantCulture, DateTimeStyles.None, out var last)
        || now - last >= TimeSpan.FromMinutes(5);
    if (stale) {
        db.Change(s => {
            var idx = s.ApiKeys.FindIndex(k => k.Id == hit.Id);
            if (idx >= 0) s.ApiKeys[idx] = s.ApiKeys[idx] with { LastUsed = now.ToString("O", CultureInfo.InvariantCulture) };
        }, bumpVersion: false);
    }
    return Results.Ok(hit.Payload);
});

app.MapGet(ApiRoutes.SsoStatus, () => {
    var issuer = (Environment.GetEnvironmentVariable("CAMPUS_SSO_ISSUER") ?? "").Trim();
    var provider = (Environment.GetEnvironmentVariable("CAMPUS_SSO_PROVIDER") ?? "OIDC / CAS").Trim();
    // 票据校验尚未实现：即使配置了 issuer 也不能宣称“已接入”
    return Results.Ok(new {
        configured = issuer.Length > 0,
        implemented = false,
        provider,
        issuer,
        callbackPath = ApiRoutes.SsoCallback,
        note = issuer.Length > 0
            ? $"已登记认证提供方（{provider}），但服务端尚未实现票据校验，单点登录暂不可用，请继续使用账号密码登录。"
            : "单点登录尚未实现，仅预留 CAMPUS_SSO_ISSUER / CAMPUS_SSO_CLIENT_ID 配置项；当前请使用账号密码登录。"
    });
});

app.MapPost(ApiRoutes.SsoCallback, (SsoCallbackInput f) => Results.Json(new {
    error = "单点登录尚未实现（服务端未接入票据校验），请使用账号密码登录。",
    configured = !string.IsNullOrEmpty((Environment.GetEnvironmentVariable("CAMPUS_SSO_ISSUER") ?? "").Trim()),
    implemented = false
}, statusCode: 501));

// E7: Dynamic Operational Configuration Center (incl. Encrypted Read-Only LLM Config)
management.MapGet(ApiRoutes.AdminConfig, () => Results.Ok(db.Read(s => {
    var hasStoredKey = !string.IsNullOrWhiteSpace(s.GetMeta("ops.llmApiKeyEnc"));
    var hasEnvKey = s.HasEnvLlmKey;
    return new {
        bookingAdvanceDays = s.BookingAdvanceDays,
        maxPendingBookings = s.MaxPendingBookingQuota,
        pendingExpireHours = s.PendingBookingExpireHours,
        announcementMaxChars = s.AnnouncementMaxChars,
        aiRatePerMin = s.AiQueryRatePerMin,
        weatherLat = s.WeatherLocation.Lat,
        weatherLon = s.WeatherLocation.Lon,
        weatherCity = s.WeatherLocation.City,
        llmEnabled = s.IsLlmEnabled(),
        llmEndpoint = s.LlmEndpoint,
        llmModel = s.LlmModel,
        llmKeyConfigured = hasStoredKey || hasEnvKey,
        llmKeySource = hasStoredKey ? "已保存" : (hasEnvKey ? "已从环境变量读取" : "未设置"),
        latestAppVersion = s.LatestAppVersion,
        configuredLatestAppVersion = s.GetMeta("ops.latestAppVersion") ?? ""
    };
})));

management.MapPost(ApiRoutes.AdminConfig, (OpsConfigInput f, HttpContext c) => db.Change(s => {
    if (f.BookingAdvanceDays.HasValue) {
        Store.Check(f.BookingAdvanceDays.Value is >= 7 and <= 365, "预约提前天数上限须在 7 至 365 天之间");
        s.SetMeta("ops.bookingAdvanceDays", f.BookingAdvanceDays.Value.ToString(CultureInfo.InvariantCulture));
    }
    if (f.MaxPendingBookings.HasValue) {
        Store.Check(f.MaxPendingBookings.Value is >= 1 and <= 50, "单人待审预约配额须在 1 至 50 条之间");
        s.SetMeta("ops.maxPendingBookings", f.MaxPendingBookings.Value.ToString(CultureInfo.InvariantCulture));
    }
    if (f.PendingExpireHours.HasValue) {
        Store.Check(f.PendingExpireHours.Value is >= 1 and <= 168, "待审预约自动过期时长须在 1 至 168 小时之间");
        s.SetMeta("ops.pendingExpireHours", f.PendingExpireHours.Value.ToString(CultureInfo.InvariantCulture));
    }
    if (f.AnnouncementMaxChars.HasValue) {
        Store.Check(f.AnnouncementMaxChars.Value is >= 200 and <= 10000, "公告正文字数上限须在 200 至 10000 字之间");
        s.SetMeta("ops.announcementMaxChars", f.AnnouncementMaxChars.Value.ToString(CultureInfo.InvariantCulture));
    }
    if (f.AiRatePerMin.HasValue) {
        Store.Check(f.AiRatePerMin.Value is >= 5 and <= State.MaxAiQueryRatePerMin, $"智能问答频率上限须在 5 至 {State.MaxAiQueryRatePerMin} 次/分钟之间");
        s.SetMeta("ops.aiRatePerMin", f.AiRatePerMin.Value.ToString(CultureInfo.InvariantCulture));
    }
    if (f.LlmEnabled.HasValue) {
        s.SetMeta("ops.llmEnabled", f.LlmEnabled.Value ? "1" : "0");
    }
    if (f.ClearWeatherCoord == true && !f.WeatherLat.HasValue && !f.WeatherLon.HasValue) {
        // 删除手动坐标，回到环境变量或默认坐标
        s.Meta.RemoveAll(m => m.Key is "ops.weatherLat" or "ops.weatherLon");
    } else if (f.WeatherLat.HasValue || f.WeatherLon.HasValue) {
        Store.Check(f.WeatherLat is >= -90 and <= 90 && f.WeatherLon is >= -180 and <= 180, "天气坐标须同时填写纬度（-90 至 90）和经度（-180 至 180）");
        s.SetMeta("ops.weatherLat", f.WeatherLat!.Value.ToString("0.####", CultureInfo.InvariantCulture));
        s.SetMeta("ops.weatherLon", f.WeatherLon!.Value.ToString("0.####", CultureInfo.InvariantCulture));
    }
    if (f.WeatherCity != null) {
        Store.Check(f.WeatherCity.Trim().Length <= 20, "城市名称不能超过 20 字");
        s.SetMeta("ops.weatherCity", f.WeatherCity.Trim());
    }
    if (f.LlmEndpoint != null) {
        var ep = f.LlmEndpoint.Trim();
        if (ep.Length > 0) {
            var epError = State.ValidateLlmEndpoint(ep);
            Store.Check(epError == null, epError ?? "");
        }
        s.SetMeta("ops.llmEndpoint", ep);
    }
    if (f.LlmModel != null) {
        Store.Check(f.LlmModel.Trim().Length <= 120, "模型名称不能超过 120 字");
        s.SetMeta("ops.llmModel", f.LlmModel.Trim());
    }
    if (f.ClearLlmKey == true) {
        s.Meta.RemoveAll(m => m.Key == "ops.llmApiKeyEnc");
        s.SetMeta("ops.llmApiKeyCleared", "1");
    } else if (!string.IsNullOrWhiteSpace(f.LlmApiKey)) {
        var raw = f.LlmApiKey.Trim();
        Store.Check(raw.Length <= 256, "LLM API Key 长度不能超过 256 字符");
        s.SetMeta("ops.llmApiKeyEnc", llmKeyProtector.Protect(raw));
        s.Meta.RemoveAll(m => m.Key == "ops.llmApiKeyCleared");
    }
    if (f.LatestAppVersion != null) {
        var ver = State.NormalizeReleaseSemVer(f.LatestAppVersion);
        if (string.IsNullOrWhiteSpace(f.LatestAppVersion)) {
            s.Meta.RemoveAll(m => m.Key == "ops.latestAppVersion");
        } else {
            Store.Check(ver != null, "客户端最新正式版本号须为 X.Y.Z 三段纯数字格式（如 1.2.1），不含预发布后缀");
            s.SetMeta("ops.latestAppVersion", ver!);
        }
    }
    s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "config.update", "ops_config", "global",
        $"更新运营规则配置（提前{s.BookingAdvanceDays}天、配额{s.MaxPendingBookingQuota}条、过期{s.PendingBookingExpireHours}h、AI限流{s.AiQueryRatePerMin}/m、LLM启用={s.IsLlmEnabled()}、App版本={s.LatestAppVersion}）");
}));

var web = RuntimePaths.ResolveWebRoot(Environment.GetEnvironmentVariable("CAMPUS_WEB_ROOT"), builder.Environment.ContentRootPath, AppContext.BaseDirectory);
var indexHtmlPath = Path.Combine(web, "index.html");
Console.WriteLine($"[路径] Web 根目录：{web}");
Console.WriteLine($"[路径] 数据目录：{directory}");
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
            // Flutter Web 产物（main.dart.js、图标字体等）文件名不带哈希，只有带 ?v= 版本号的资源可长缓存，其余走 ETag 协商。
            bool versioned = c.Context.Request.Query.ContainsKey("v");
            c.Context.Response.Headers.CacheControl = versioned
                ? "public, max-age=604800"
                : "no-cache";
        }
    });

    app.MapFallback((HttpContext c) => {
        var p = c.Request.Path.Value ?? "";
        if (c.Request.Path.StartsWithSegments(ApiRoutes.Prefix) || Path.HasExtension(p)) {
            return Results.NotFound();
        }
        c.Response.Headers.CacheControl = "no-cache";
        return Results.File(indexHtmlPath, "text/html; charset=utf-8");
    });
} else {
    Console.WriteLine($"[警告] 未找到前端构建产物：{web}");
    Console.WriteLine("请先在项目根目录执行：cd frontend && flutter pub get && flutter build web --no-web-resources-cdn");
    app.MapGet("/", () => Results.Content(
        "<!doctype html><html lang=\"zh-CN\"><meta charset=\"utf-8\"><title>前端尚未构建</title><body style=\"font-family:sans-serif;max-width:640px;margin:48px auto;line-height:1.7\"><h2>前端构建产物不存在</h2><p>仓库不包含 <code>frontend/build/web</code> 构建产物，请先按 README 构建前端后再重启后端：</p><pre style=\"background:#f4f4f4;padding:12px;border-radius:8px\">cd frontend\nflutter pub get\nflutter build web --no-web-resources-cdn\ncd ..\ndotnet run --project backend/Campus.csproj </pre></body></html>",
        "text/html; charset=utf-8", statusCode: 503));
}

app.Run();

// --- Domain Records ---
record IdInput(Guid Id);
record CancelBookingInput(Guid Id, bool? CancelSeries = false);
record KeyInput(string Id);
record RoleChange(string Name, string Role, string? ClassId = null, string[]? DepartmentIds = null);
record UserStatusInput(string Name, string Status, string? Reason = null, bool? PreviewOnly = false);
record AdminResetPasswordInput(string Name, string? NewPassword = null);
record AdminCreateUserInput(string Name, string Password, string Role, string RealName, string Code, string? ClassId, string? Phone, string[]? DepartmentIds = null);
record BatchUserRow(string? Name, string? RealName, string? Role, string? Code, string? ClassId, string? Phone, string? Password = null, int? Row = null);
record BatchUsersInput(BatchUserRow[]? Users);
record BatchUserResult(int Row, string Name, string RealName, string Role, string InitialPassword, bool Ok, string Error);
record Credentials(string Name, string Password, string? CaptchaId = null, string? CaptchaCode = null);
record Department(string Id, string Code, string Name, int Active = 1, int SortOrder = 100) {
    public bool IsUnassigned => string.Equals(Code, State.UnassignedDepartmentCode, StringComparison.OrdinalIgnoreCase)
        || string.Equals(Id, State.UnassignedDepartmentId, StringComparison.OrdinalIgnoreCase);
}
record DepartmentInput(string? Id = null, string? Code = null, string? Name = null, bool? Active = null, int? SortOrder = null, bool? IsEdit = false, bool? PreviewOnly = false);
record AccountDepartment(string Id, string AccountId, string DepartmentId);
record Building(string Id, string Name, string Kind, int Floors, double X, double Z);
record BuildingInput(string Id, string Name, string Kind, int Floors, double? X = null, double? Z = null, bool? IsNew = false);
record Room(string Id, string Building, int Floor, string Name, int Capacity, string Kind, string Equipment);
record SchoolClass(string Id, string Name, string Grade, string Department, string DepartmentId = "", string HeadTeacherId = "", int Active = 1);
record ClassInput(string Id, string Name, string Grade, string? Department = null, bool? IsEdit = null, string? DepartmentId = null, string? HeadTeacherId = null, bool? Active = null, bool? PreviewOnly = false, string? DepartmentCode = null);
record Course(string Id, string Room, int Day, int Start, int End, string Name, string ClassId, string TeacherId, string Teacher, int StartWeek, int EndWeek, int WeekType);
record CourseInput(string? Id, string Room, int Day, int Start, int End, string Name, string ClassId, string? TeacherId = null, string? Teacher = null, int? StartWeek = null, int? EndWeek = null, int? WeekType = null, string? WeekParity = null, int? Row = null);
record Announcement(Guid Id, string Title, string Body, string Author, DateTimeOffset Created, int Pinned, string AuthorId, string TargetScope = "all", string TargetValue = "", string PublishAt = "", string ExpiresAt = "");
record CalendarEvent(Guid Id, string Title, DateOnly StartDate, DateOnly EndDate, string Kind);
record CalendarEventInput(Guid? Id, string Title, DateOnly StartDate, DateOnly EndDate, string? Kind = "holiday");
record SemesterInput(string Name, DateOnly StartDate, int TotalWeeks, int? ExamStartWeek = null);
record ImportInput(Room[]? Rooms, CourseInput[]? Courses, ClassInput[]? Classes, DateOnly? SemesterStartDate = null);
record ImportItemResult(string Type, int Row, string Key, bool Ok, string Message);
record BookingInput(string Room, DateOnly Date, int Start, int End, string Purpose, int? RepeatWeeks = null);
record Booking(Guid Id, string Room, DateOnly Date, int Start, int End, string Purpose, string Owner, string Status, DateTimeOffset Created, string SeriesId);
record WaitlistEntry(Guid Id, string Room, DateOnly Date, int Start, int End, string Purpose, string Owner, string Status, DateTimeOffset Created);
record RepairInput(string Building, string? Room, string Note, string? Category = "其他", string? Urgency = "一般", string? PhotoData = "", bool? AllowDuplicate = false);
record Repair(Guid Id, string Building, string Room, string Note, string Owner, DateTimeOffset Created, string Status, string ExpectedEnd, string Category = "其他", string Urgency = "一般", string PhotoData = "", int Rating = 0, string Feedback = "");
record RepairRateInput(Guid Id, int Rating, string? Feedback = "");
record Decision(Guid Id, string Status);
record BatchDecision(List<Guid>? Ids, string Status);
record RepairDecision(Guid Id, string Status, string? ExpectedEnd = null);
record RegisterInput(string Name, string Password, string? Role, string RealName, string Code, string? ClassId, string? Phone, string? CaptchaId = null, string? CaptchaCode = null);
record ProfileInput(string? RealName, string? Phone);
record PasswordChange(string? OldPassword, string? NewPassword);
record AnnounceInput(string Title, string Body, int? Pinned = 0, string? TargetScope = "all", string? TargetValue = "", string? PublishAt = "", string? ExpiresAt = "");
record AnnounceUpdateInput(Guid Id, string? Title = null, string? Body = null, int? Pinned = null, string? TargetScope = null, string? TargetValue = null, string? PublishAt = null, string? ExpiresAt = null);
record EvacuationPlan(Guid Id, string Name, string IncidentType, string BuildingId, string AssemblyPoint, double BlockRadius, string Note, string CreatedBy, DateTimeOffset Created);
record EvacuationPlanInput(Guid? Id, string Name, string? IncidentType, string BuildingId, string AssemblyPoint, double BlockRadius, string? Note = "");
record NotificationItem(Guid Id, string Recipient, string Kind, string Title, string Body, string TargetPage, string TargetId, int IsRead, DateTimeOffset Created);
record NotificationReadInput(Guid? Id = null, bool? All = null);
record MetaItem(string Key, string Value);
record AuditLogEntry(Guid Id, string Actor, string ActorRole, string Action, string TargetType, string TargetId, string Summary, string BeforeJson, string AfterJson, DateTimeOffset Created);
record SemesterArchive(Guid Id, string SemesterName, DateOnly StartDate, int TotalWeeks, int CourseCount, int BookingCount, int RepairCount, string SummaryJson, string ArchivedBy, DateTimeOffset Created);
record ApiKeyEntry(Guid Id, string Name, string KeyPrefix, string KeyHash, string Scope, int Enabled, string CreatedBy, DateTimeOffset Created, string LastUsed);

// Stage 4 AI & Enterprise Input DTOs
record AiQueryInput(string Question);
record UserPermissionsInput(string Name, string? Role = null, string? Permissions = null, string? ClassId = null, string[]? DepartmentIds = null);
record BackupCreateInput(string? Label = null);
record BackupRestoreInput(string Name);
record SemesterArchiveInput(string? NextSemesterName = null, DateOnly? NextStartDate = null, int? NextTotalWeeks = null, int? NextExamStartWeek = null, bool? ClearCurrentSemesterData = false, bool? PromoteStudentGrades = false, bool Confirm = false);
record ApiKeyCreateInput(string Name, string? Scope = "read:all");
record WeatherLocation(double Lat, double Lon, string City);
record OpsConfigInput(
    int? BookingAdvanceDays = null,
    int? MaxPendingBookings = null,
    int? PendingExpireHours = null,
    int? AnnouncementMaxChars = null,
    int? AiRatePerMin = null,
    bool? LlmEnabled = null,
    string? LlmEndpoint = null,
    string? LlmModel = null,
    string? LlmApiKey = null,
    bool? ClearLlmKey = false,
    double? WeatherLat = null,
    double? WeatherLon = null,
    string? WeatherCity = null,
    bool? ClearWeatherCoord = false,
    string? LatestAppVersion = null);
record SsoCallbackInput(string? Provider = null, string? Ticket = null, string? State = null);

record Account(string Name, string Role, string RealName, string Code, string ClassId, string Phone, string Salt, string Hash, int SessionVersion, int MustChangePassword, string Permissions = "", string Status = "active", string DisableReason = "", string DisabledAt = "") {
    public static readonly Account Dummy = Create("__dummy__", "DummyPass_AntiEnum_99!", "student", "占位", "D000", "");

    /// 账号状态唯一事实来源为 Status；同时兼容内存中未迁移的旧 Role="disabled" 测试样本。
    public string EffectiveStatus =>
        Role == "disabled" ? "disabled"
        : string.IsNullOrWhiteSpace(Status) ? "active"
        : Status.Trim().ToLowerInvariant();

    public bool IsActive => EffectiveStatus == "active" && Role != "disabled";

    public static (string Salt, string Hash) ComputePasswordHash(string password) {
        var salt = RandomNumberGenerator.GetBytes(16);
        return (Convert.ToBase64String(salt), Convert.ToBase64String(Derive(password, salt)));
    }

    public static Account Create(
        string n, string p, string r, string rn, string code, string cid,
        string phone = "", int sessionVersion = 1, int mustChangePassword = 0, string permissions = "",
        string status = "active", string disableReason = "", string disabledAt = "") {
        var (salt, hash) = ComputePasswordHash(p);
        return new(n, r, rn, code, cid, phone, salt, hash, sessionVersion, mustChangePassword, permissions, status, disableReason, disabledAt);
    }

    static byte[] Derive(string p, byte[] salt) =>
        Rfc2898DeriveBytes.Pbkdf2(p, salt, 120000, HashAlgorithmName.SHA256, 32);

    public bool Verify(string p) =>
        p is { Length: > 0 and <= 128 }
        && CryptographicOperations.FixedTimeEquals(
            Derive(p, Convert.FromBase64String(Salt)),
            Convert.FromBase64String(Hash));
}

/// Standalone Backend RFC 5905 NTPv4 Standard Time Service:
/// Calibrates on project startup and automatically at 00:00:00 midnight every day,
/// providing authoritative NTP-calibrated timestamps for all database records and week calculations.
readonly record struct NtpCalibrationResult(bool Success, bool Busy, string Source, long OffsetMs, string Message);

static class CampusClock {
    const ulong NtpToUnixEpochSeconds = 2_208_988_800UL;
    const double MaxTrustedOffsetMinutes = 5.0;
    static readonly string[] NtpServers = NetworkConfig.NtpServers;
    static readonly string[] HttpDateFallbacks = NetworkConfig.HttpDateFallbacks;
    static readonly HttpClient HttpDateClient = new(new SocketsHttpHandler { AllowAutoRedirect = false }) {
        Timeout = TimeSpan.FromMilliseconds(1800)
    };

    static long offsetTicks = 0;
    static volatile string source = "SystemUTC(Pending)";
    static volatile string lastCalibratedAt = "";
    static volatile string lastTrigger = "init";
    static volatile string lastWarning = "";
    static readonly SemaphoreSlim syncLock = new(1, 1);

    public static readonly TimeSpan ZoneOffset = TimeSpan.FromHours(8);
    public static DateTimeOffset UtcNow => DateTimeOffset.UtcNow.AddTicks(Interlocked.Read(ref offsetTicks));
    public static DateTimeOffset Now => UtcNow.ToOffset(ZoneOffset);
    public static DateOnly Today => DateOnly.FromDateTime(Now.DateTime);
    public static int MinutesNow => Now.Hour * 60 + Now.Minute;
    public static long OffsetMilliseconds => Interlocked.Read(ref offsetTicks) / TimeSpan.TicksPerMillisecond;
    public static string Source => source;
    public static string LastCalibratedAt => lastCalibratedAt;
    public static string LastTrigger => lastTrigger;
    public static string LastWarning => lastWarning;
    /// 仅当「最近一次校准成功」才算已校准；曾经成功但最近失败时沿用旧偏移，但不再冒充已校准。
    public static bool IsCalibrated => lastCalibratedAt.Length > 0 && lastWarning.Length == 0;

    public static async Task<NtpCalibrationResult> CalibrateAsync(string trigger, CancellationToken ct = default) {
        if (!await syncLock.WaitAsync(TimeSpan.FromMilliseconds(250), ct)) {
            return new NtpCalibrationResult(false, true, Source, OffsetMilliseconds, "标准时间校准正在进行中，请稍后再试");
        }
        bool rejectedByOffset = false;
        try {
            // 1. Primary: RFC 5905 UDP Port 123 NTPv4 Query with endpoint, originate-echo & ±5min threshold verification
            foreach (var host in NtpServers) {
                if (ct.IsCancellationRequested) break;
                var (ntpResult, offsetRejected) = await TryQueryUdpNtpAsync(host, ct);
                if (offsetRejected) rejectedByOffset = true;
                if (ntpResult.HasValue) {
                    Interlocked.Exchange(ref offsetTicks, ntpResult.Value.Offset.Ticks);
                    source = $"NTP({host})";
                    lastTrigger = trigger;
                    lastWarning = "";
                    lastCalibratedAt = Now.ToString("O", CultureInfo.InvariantCulture);
                    Console.WriteLine($"[NTP授时] ({trigger}) 校准成功：{source}，时钟偏移 {OffsetMilliseconds}ms，标准时间 {Now:yyyy-MM-dd HH:mm:ss}");
                    return new NtpCalibrationResult(true, false, source, OffsetMilliseconds, "校准成功");
                }
            }

            // 2. Secondary fallback (when campus firewall blocks UDP 123): HTTPS Date header with RTT compensation & ±5min threshold
            var http = HttpDateClient;
            foreach (var url in HttpDateFallbacks) {
                if (ct.IsCancellationRequested) break;
                try {
                    var t0 = DateTimeOffset.UtcNow;
                    using var req = new HttpRequestMessage(HttpMethod.Head, url);
                    using var resp = await http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct);
                    var t1 = DateTimeOffset.UtcNow;
                    if (resp.Headers.Date.HasValue) {
                        var remoteUtc = resp.Headers.Date.Value.ToUniversalTime();
                        var midLocal = t0 + TimeSpan.FromTicks((t1 - t0).Ticks / 2);
                        var delta = remoteUtc - midLocal;
                        if (Math.Abs(delta.TotalMinutes) <= MaxTrustedOffsetMinutes) {
                            Interlocked.Exchange(ref offsetTicks, delta.Ticks);
                            source = $"HTTPS-Date({new Uri(url).Host})";
                            lastTrigger = trigger;
                            lastWarning = "";
                            lastCalibratedAt = Now.ToString("O", CultureInfo.InvariantCulture);
                            Console.WriteLine($"[NTP授时] ({trigger}) UDP 123 受限，已通过 HTTPS 授时校准：{source}，偏移 {OffsetMilliseconds}ms");
                            return new NtpCalibrationResult(true, false, source, OffsetMilliseconds, "HTTPS 授时校准成功");
                        }
                        rejectedByOffset = true;
                        Console.Error.WriteLine($"[NTP授时安全拦截] ({trigger}) 拒绝异常 HTTPS 授时源 {url}，偏移 {delta.TotalMinutes:F1} 分钟超过 ±{MaxTrustedOffsetMinutes} 分钟阈值");
                    }
                } catch { }
            }

            // 3. Offline / rejected fallback (never report success on failure)
            if (string.IsNullOrEmpty(lastCalibratedAt)) {
                source = "SystemClock(OfflineFallback)";
            }
            lastTrigger = trigger;
            lastWarning = rejectedByOffset
                ? "检测到异常授时应答（偏移超过 5 分钟阈值）已拒绝，已回退本地基准时钟"
                : "外网授时源不可达，已回退本地基准时钟";
            Console.WriteLine($"[NTP授时] ({trigger}) {lastWarning}：{Now:yyyy-MM-dd HH:mm:ss}");
            return new NtpCalibrationResult(false, false, source, OffsetMilliseconds, lastWarning);
        } finally {
            syncLock.Release();
        }
    }

    static async Task<((DateTimeOffset NetworkUtc, TimeSpan Offset)? Result, bool OffsetRejected)> TryQueryUdpNtpAsync(string host, CancellationToken ct) {
        bool offsetRejected = false;
        try {
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            cts.CancelAfter(TimeSpan.FromMilliseconds(1600));
            var addresses = await Dns.GetHostAddressesAsync(host, cts.Token);
            var ip = addresses.FirstOrDefault(a => a.AddressFamily == AddressFamily.InterNetwork)
                ?? addresses.FirstOrDefault();
            if (ip == null) return (null, false);

            var targetEndPoint = new IPEndPoint(ip, NetworkConfig.NtpPort);
            using var udp = new UdpClient(ip.AddressFamily);
            var req = new byte[48];
            req[0] = 0x23; // LI = 0, VN = 4 (NTPv4), Mode = 3 (Client)

            var t1 = DateTimeOffset.UtcNow;
            WriteNtpTimestamp(req.AsSpan(40, 8), t1, randomizeLowBits: true);
            var expectedOriginate = req.AsSpan(40, 8).ToArray();

            await udp.SendAsync(req, targetEndPoint, cts.Token);

            // Loop until matching authoritative reply arrives or timeout expires, discarding spoofed/unrelated packets
            while (!cts.IsCancellationRequested) {
                var recv = await udp.ReceiveAsync(cts.Token);
                var t4 = DateTimeOffset.UtcNow;

                // 1. Strict source endpoint verification (exact IP & UDP port 123)
                if (!recv.RemoteEndPoint.Address.Equals(ip) || recv.RemoteEndPoint.Port != NetworkConfig.NtpPort) {
                    Console.Error.WriteLine($"[NTP授时安全拦截] 丢弃非预期来源 UDP 包：{recv.RemoteEndPoint}（期望 {targetEndPoint}）");
                    continue;
                }

                var buf = recv.Buffer;
                if (buf.Length < 48) continue;

                // 2. Strict RFC 5905 Originate Timestamp (bytes 24..32) echo verification
                if (!buf.AsSpan(24, 8).SequenceEqual(expectedOriginate)) {
                    Console.Error.WriteLine($"[NTP授时安全拦截] 丢弃 Originate 回显不匹配的应答包（{host}）");
                    continue;
                }

                byte li = (byte)(buf[0] >> 6);
                byte stratum = buf[1];
                byte mode = (byte)(buf[0] & 0x07);
                if (li == 3 || stratum == 0 || stratum >= 16 || (mode != 4 && mode != 5)) return (null, offsetRejected);

                var t2 = ReadNtpTimestamp(buf.AsSpan(32, 8));
                var t3 = ReadNtpTimestamp(buf.AsSpan(40, 8));
                if (t3 == null || t2 == null) return (null, offsetRejected);
                if (t3.Value.Year is < 2024 or > 2100) return (null, offsetRejected);

                var rtt = (t4 - t1) - (t3.Value - t2.Value);
                if (rtt < TimeSpan.FromMilliseconds(-500) || rtt > TimeSpan.FromSeconds(5)) return (null, offsetRejected);

                // RFC 5905 clock offset: ((t2 - t1) + (t3 - t4)) / 2
                long offsetTicksCalc = ((t2.Value - t1).Ticks + (t3.Value - t4).Ticks) / 2;
                var offset = TimeSpan.FromTicks(offsetTicksCalc);

                // 3. Reject unreasonable clock jumps (> ±5 minutes) to prevent clock-skew attacks
                if (Math.Abs(offset.TotalMinutes) > MaxTrustedOffsetMinutes) {
                    offsetRejected = true;
                    Console.Error.WriteLine($"[NTP授时安全拦截] 拒绝 {host} 异常偏移 {offset.TotalMinutes:F2} 分钟（阈值 ±{MaxTrustedOffsetMinutes} 分钟）");
                    return (null, true);
                }

                return ((DateTimeOffset.UtcNow.Add(offset), offset), false);
            }
            return (null, offsetRejected);
        } catch {
            return (null, offsetRejected);
        }
    }

    static void WriteNtpTimestamp(Span<byte> dest, DateTimeOffset utc, bool randomizeLowBits = false) {
        long unixMs = utc.ToUnixTimeMilliseconds();
        ulong ntpSec = (ulong)(unixMs / 1000) + NtpToUnixEpochSeconds;
        ulong frac = (ulong)((unixMs % 1000) * 0x1_0000_0000L / 1000L);
        if (randomizeLowBits) {
            // Embed 16-bit cryptographic nonce in sub-millisecond low fraction bits (< 0.016ms impact) for anti-spoofing
            uint nonce = (uint)RandomNumberGenerator.GetInt32(0, 65536);
            frac = (frac & 0xFFFF_0000UL) | nonce;
        }
        BinaryPrimitives.WriteUInt32BigEndian(dest[..4], (uint)ntpSec);
        BinaryPrimitives.WriteUInt32BigEndian(dest[4..8], (uint)frac);
    }

    static DateTimeOffset? ReadNtpTimestamp(ReadOnlySpan<byte> src) {
        uint sec = BinaryPrimitives.ReadUInt32BigEndian(src[..4]);
        uint frac = BinaryPrimitives.ReadUInt32BigEndian(src[4..8]);
        if (sec < NtpToUnixEpochSeconds) return null;
        ulong unixSec = sec - NtpToUnixEpochSeconds;
        long fracTicks = (long)((frac * 10_000_000UL) >> 32);
        return DateTimeOffset.FromUnixTimeSeconds((long)unixSec).AddTicks(fracTicks);
    }

    static readonly string[] LocalTimeFormats = [
        "yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss.FFFFFFF",
    ];
    static readonly string[] OffsetTimeFormats = [
        "yyyy-MM-dd'T'HH:mm:ss.FFFFFFFzzz", "yyyy-MM-dd'T'HH:mm:sszzz", "yyyy-MM-dd'T'HH:mmzzz",
    ];
    static readonly string[] UtcTimeFormats = [
        "yyyy-MM-dd'T'HH:mm:ss.FFFFFFF'Z'", "yyyy-MM-dd'T'HH:mm:ss'Z'", "yyyy-MM-dd'T'HH:mm'Z'",
    ];

    /// 只认明确格式：不带时区的按校园时间，带偏移或 Z 的按其本义；纯日期、斜杠日期等歧义写法一律拒绝。
    public static bool TryParseExpectedEnd(string? raw, out DateTimeOffset result) {
        result = default;
        if (string.IsNullOrWhiteSpace(raw)) return false;
        var s = raw.Trim();
        var inv = CultureInfo.InvariantCulture;
        if (DateTime.TryParseExact(s, LocalTimeFormats, inv, DateTimeStyles.None, out var local)) {
            result = new DateTimeOffset(DateTime.SpecifyKind(local, DateTimeKind.Unspecified), ZoneOffset);
            return true;
        }
        if (DateTimeOffset.TryParseExact(s, OffsetTimeFormats, inv, DateTimeStyles.None, out var withOffset)
            || DateTimeOffset.TryParseExact(s, UtcTimeFormats, inv, DateTimeStyles.AssumeUniversal, out withOffset)) {
            result = withOffset.ToOffset(ZoneOffset);
            return true;
        }
        return false;
    }
}

/// Runs asynchronous startup NTP calibration (non-blocking) and daily 00:00:00 (UTC+8) re-calibration.
sealed class MidnightNtpCalibrationWorker : BackgroundService {
    protected override async Task ExecuteAsync(CancellationToken stoppingToken) {
        await Task.Yield();
        try {
            await CalibrateWithRetryAsync("startup", stoppingToken);
        } catch (OperationCanceledException) {
            return;
        }

        while (!stoppingToken.IsCancellationRequested) {
            var now = CampusClock.Now;
            var nextMidnight = new DateTimeOffset(now.Year, now.Month, now.Day, 0, 0, 0, CampusClock.ZoneOffset).AddDays(1);
            var delay = nextMidnight - now;
            if (delay < TimeSpan.FromSeconds(5)) delay = TimeSpan.FromSeconds(5);
            try {
                await Task.Delay(delay, stoppingToken);
                if (!stoppingToken.IsCancellationRequested) {
                    await CalibrateWithRetryAsync("daily-midnight-00:00", stoppingToken);
                }
            } catch (OperationCanceledException) {
                break;
            } catch (Exception ex) {
                Console.Error.WriteLine($"[NTP定时校准异常] {ex.Message}");
                await Task.Delay(TimeSpan.FromMinutes(5), stoppingToken);
            }
        }
    }

    // 失败后按 5、15、60 分钟退避重试，成功或已有校准在进行即停
    static async Task CalibrateWithRetryAsync(string trigger, CancellationToken ct) {
        TimeSpan[] backoff = [TimeSpan.FromMinutes(5), TimeSpan.FromMinutes(15), TimeSpan.FromMinutes(60)];
        for (int attempt = 0; ; attempt++) {
            try {
                var r = await CampusClock.CalibrateAsync(attempt == 0 ? trigger : $"{trigger}-retry{attempt}", ct);
                if (r.Success || r.Busy) return;
            } catch (OperationCanceledException) {
                throw;
            } catch (Exception ex) {
                Console.Error.WriteLine($"[NTP校准异常] ({trigger}) {ex.Message}");
            }
            if (attempt >= backoff.Length) return;
            await Task.Delay(backoff[attempt], ct);
        }
    }
}

/// C5: Cached Open-Meteo weather proxy with graceful offline fallback (15-min TTL, 8s timeout).
static class CampusWeatherService {
    static readonly SemaphoreSlim gate = new(1, 1);
    static readonly HttpClient http = new(CreateHandler()) { Timeout = TimeSpan.FromSeconds(8) };

    internal static SocketsHttpHandler CreateHandler() => new() {
        AllowAutoRedirect = false,
        ConnectCallback = NetworkConfig.ConnectPublicOnlyAsync
    };
    static DateTimeOffset cachedAt = DateTimeOffset.MinValue;
    static WeatherCore? cached;
    static WeatherLocation? cachedFor;
    static WeatherCore? lastLive;
    static WeatherLocation? lastLiveFor;

    public static string CurrentDayPhase(DateTimeOffset now) {
        int h = now.ToOffset(CampusClock.ZoneOffset).Hour;
        if (h is >= 5 and <= 7) return "dawn";
        if (h is >= 8 and <= 16) return "noon";
        if (h is >= 17 and <= 19) return "dusk";
        return "night";
    }

    static (string Condition, string Label) MapWmoCode(int code) => code switch {
        0 => ("clear", "晴朗"),
        1 or 2 or 3 => ("clear", "多云"),
        45 or 48 => ("fog", "轻雾"),
        51 or 53 or 55 or 56 or 57 or 61 or 63 or 65 or 66 or 67 or 80 or 81 or 82 or 95 or 96 or 99 => ("rain", "降雨"),
        71 or 73 or 75 or 77 or 85 or 86 => ("snow", "降雪"),
        // 不认识的代码（或缺失）不能当成晴天报出去
        _ => ("clear", "多云")
    };

    sealed record WeatherCore(string Source, string Condition, string Label, double TempC, int WmoCode, string FetchedAt);

    static object WithPhase(WeatherCore w, WeatherLocation loc, DateTimeOffset now) => new {
        city = loc.City,
        source = w.Source,
        condition = w.Condition,
        label = w.Label,
        tempC = w.TempC,
        wmoCode = w.WmoCode,
        dayPhase = CurrentDayPhase(now),
        fetchedAt = w.FetchedAt
    };

    public static async Task<object> GetWeatherAsync(WeatherLocation loc, CancellationToken ct = default) {
        var now = CampusClock.Now;
        bool Fresh() => cached != null && cachedFor == loc && (now - cachedAt) < TimeSpan.FromMinutes(15);
        if (Fresh()) return WithPhase(cached!, loc, now);
        await gate.WaitAsync(ct);
        try {
            if (Fresh()) return WithPhase(cached!, loc, now);
            cachedFor = loc;
            var lat = loc.Lat.ToString("0.####", CultureInfo.InvariantCulture);
            var lon = loc.Lon.ToString("0.####", CultureInfo.InvariantCulture);
            var url = $"{NetworkConfig.WeatherApiBase}?latitude={lat}&longitude={lon}&current=temperature_2m,weather_code,is_day&timezone=Asia%2FShanghai";
            try {
                using var resp = await http.GetAsync(url, ct);
                if (resp.IsSuccessStatusCode) {
                    using var stream = await resp.Content.ReadAsStreamAsync(ct);
                    using var doc = await JsonDocument.ParseAsync(stream, cancellationToken: ct);
                    if (doc.RootElement.TryGetProperty("current", out var cur)
                        && cur.TryGetProperty("temperature_2m", out var tp)
                        && tp.TryGetDouble(out var temp)) {
                        int wmo = cur.TryGetProperty("weather_code", out var wc) && wc.TryGetInt32(out var code) ? code : -1;
                        var (cond, label) = MapWmoCode(wmo);
                        cached = new WeatherCore("open-meteo", cond, label, Math.Round(temp, 1), wmo, now.ToString("O", CultureInfo.InvariantCulture));
                        cachedAt = now;
                        lastLive = cached;
                        lastLiveFor = loc;
                        return WithPhase(cached, loc, now);
                    }
                    Console.Error.WriteLine("[天气] Open-Meteo 应答里没有当前温度");
                } else {
                    Console.Error.WriteLine($"[天气] Open-Meteo 返回 HTTP {(int)resp.StatusCode}");
                }
            } catch (Exception ex) {
                Console.Error.WriteLine($"[天气] 拉取实时气象失败：{ex.Message}");
            }

            if (lastLive != null && lastLiveFor == loc) {
                cached = lastLive;
                cachedAt = now.AddMinutes(-12); // 仍显示上次实时读数，3 分钟后再试
                return WithPhase(cached, loc, now);
            }

            cached = new WeatherCore("offline", "clear", "晴朗（离线默认）", 22.0, 0, now.ToString("O", CultureInfo.InvariantCulture));
            cachedAt = now.AddMinutes(-12); // Retry online sooner (in 3 min) when offline
            return WithPhase(cached, loc, now);
        } finally {
            gate.Release();
        }
    }
}

/// Periodic background worker: sweeps expired pending bookings, marks past waitlists as expired with notifications,
/// and promotes active waitlists once a blocking repair's ExpectedEnd expires even with zero API traffic.
sealed class WaitlistAndMaintenanceSweepWorker(Store store) : BackgroundService {
    protected override async Task ExecuteAsync(CancellationToken stoppingToken) {
        try {
            await Task.Delay(TimeSpan.FromSeconds(10), stoppingToken);
        } catch (OperationCanceledException) {
            return;
        }
        while (!stoppingToken.IsCancellationRequested) {
            try {
                store.SweepBackground(CampusClock.Now);
            } catch (Exception ex) {
                Console.Error.WriteLine($"[后台巡检异常] 候补与预约过期清扫失败: {ex.Message}");
            }
            try {
                await Task.Delay(TimeSpan.FromMinutes(5), stoppingToken);
            } catch (OperationCanceledException) {
                break;
            }
        }
    }
}

static class AuthHelper {
    const string ClientCookieName = "campus.cid";

    public static int SessionDays { get; set; } = 30;
    public static SameSiteMode CookieSameSite { get; set; } = SameSiteMode.Lax;
    public static bool CookieRequireSecure { get; set; } = false;

    public static string ClientIp(HttpContext c) =>
        c.Connection.RemoteIpAddress?.ToString() ?? "unknown";

    public static string EnsureClientCookie(HttpContext c, bool secure) {
        if (c.Request.Cookies.TryGetValue(ClientCookieName, out var existing) && existing is { Length: >= 16 and <= 64 }) {
            return existing;
        }
        var token = Convert.ToHexString(RandomNumberGenerator.GetBytes(16));
        c.Response.Cookies.Append(ClientCookieName, token, new CookieOptions {
            HttpOnly = true,
            SameSite = CookieSameSite,
            Secure = secure || CookieRequireSecure,
            IsEssential = true,
            MaxAge = TimeSpan.FromDays(SessionDays)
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
                ExpiresUtc = DateTimeOffset.UtcNow.AddDays(SessionDays)
            });
}

static class OneTimeExportStore {
    // 每个管理员只挤掉自己更早的导出，避免他人连续导入把尚未领取的初始密码挤出缓存
    const int MaxItems = 500;
    const int MaxItemsPerOwner = 5;
    sealed record ExportEntry(string Owner, string Csv, DateTimeOffset Exp, long Seq);
    static readonly ConcurrentDictionary<string, ExportEntry> entries = new();
    static long seq = 0;

    public static string Store(string owner, string csv, TimeSpan ttl) {
        var now = CampusClock.UtcNow;
        foreach (var kv in entries) {
            if (kv.Value.Exp < now) entries.TryRemove(kv.Key, out _);
        }
        var mine = entries.Where(kv => string.Equals(kv.Value.Owner, owner, StringComparison.OrdinalIgnoreCase))
            .OrderBy(kv => kv.Value.Seq).ToList();
        foreach (var old in mine.Take(Math.Max(0, mine.Count - MaxItemsPerOwner + 1))) {
            entries.TryRemove(old.Key, out _);
        }
        if (entries.Count >= MaxItems) {
            foreach (var old in entries.OrderBy(kv => kv.Value.Seq).Take(entries.Count - MaxItems + 5)) {
                entries.TryRemove(old.Key, out _);
            }
        }
        var token = Convert.ToHexString(RandomNumberGenerator.GetBytes(16)).ToLowerInvariant();
        entries[token] = new ExportEntry(owner, csv, now.Add(ttl), Interlocked.Increment(ref seq));
        return token;
    }

    public static string? Consume(string token, string owner) {
        if (string.IsNullOrWhiteSpace(token)) return null;
        if (!entries.TryGetValue(token.Trim().ToLowerInvariant(), out var item)) return null;
        if (!string.Equals(item.Owner, owner, StringComparison.OrdinalIgnoreCase)) return null;
        if (!entries.TryRemove(token.Trim().ToLowerInvariant(), out var removed)) return null;
        if (removed.Exp < CampusClock.UtcNow) return null;
        return removed.Csv;
    }
}

static class RateGuard {
    sealed class Bucket {
        public readonly Queue<long> Hits = new();
        public long WindowMs;
    }

    static readonly ConcurrentDictionary<string, Bucket> buckets = new();
    static long lastCleanupTicks = Environment.TickCount64;

    public static int Count(string key, int windowSeconds) {
        if (!buckets.TryGetValue(key, out var bucket)) return 0;
        long cutoff = Environment.TickCount64 - windowSeconds * 1000L;
        lock (bucket) {
            while (bucket.Hits.Count > 0 && bucket.Hits.Peek() < cutoff) bucket.Hits.Dequeue();
            return bucket.Hits.Count;
        }
    }

    public static bool Allow(string key, int maxCount, int windowSeconds) {
        long nowMs = Environment.TickCount64;
        long windowMs = windowSeconds * 1000L;
        long cutoff = nowMs - windowMs;

        if (nowMs - Interlocked.Read(ref lastCleanupTicks) > 60_000L && buckets.Count > 1000) {
            Interlocked.Exchange(ref lastCleanupTicks, nowMs);
            foreach (var kv in buckets) {
                lock (kv.Value) {
                    long bucketCutoff = nowMs - kv.Value.WindowMs;
                    while (kv.Value.Hits.Count > 0 && kv.Value.Hits.Peek() < bucketCutoff) kv.Value.Hits.Dequeue();
                    if (kv.Value.Hits.Count == 0) buckets.TryRemove(kv.Key, out _);
                }
            }
        }

        var bucket = buckets.GetOrAdd(key, _ => new Bucket());
        lock (bucket) {
            bucket.WindowMs = Math.Max(bucket.WindowMs, windowMs);
            while (bucket.Hits.Count > 0 && bucket.Hits.Peek() < cutoff) {
                bucket.Hits.Dequeue();
            }
            if (bucket.Hits.Count >= maxCount) return false;
            bucket.Hits.Enqueue(nowMs);
            return true;
        }
    }

    /// 退还最近一次 Allow 占用的名额（例如登录成功不计入账号失败次数）。
    public static void Release(string key) {
        if (!buckets.TryGetValue(key, out var bucket)) return;
        lock (bucket) {
            if (bucket.Hits.Count == 0) return;
            var keep = bucket.Hits.Take(bucket.Hits.Count - 1).ToArray();
            bucket.Hits.Clear();
            foreach (var h in keep) bucket.Hits.Enqueue(h);
        }
    }
}

class State {
    public const int MaxImportItems = 5000;

    /// 以 = + - @ 制表符或回车开头的单元格会被电子表格当公式执行，加单引号前缀按文本处理。
    public static string CsvSafeCell(string v) =>
        v.Length > 0 && v[0] is '=' or '+' or '-' or '@' or '\t' or '\r' ? "'" + v : v;

    // Backup (download contains every password hash) and global config stay admin-only and are not grantable.
    public static readonly string[] ValidPermissions = [
        "course:write", "booking:approve", "repair:manage", "announce:write",
        "audit:read", "analytics:read", "evac:run"
    ];

    public const string UnassignedDepartmentId = "unassigned";
    public const string UnassignedDepartmentCode = "UNASSIGNED";
    public const string UnassignedDepartmentName = "未分配院系";

    public static readonly string[] ValidRoles = [
        "admin", "dept_admin", "maintainer", "observer", "teacher", "student"
    ];

    public static readonly string[] ValidAccountStatuses = [
        "pending", "active", "disabled", "rejected", "archived"
    ];

    public List<Department> Departments { get; set; } = [];
    public List<Account> Users { get; set; } = [];
    public List<AccountDepartment> AccountDepartments { get; set; } = [];
    public List<Building> Buildings { get; set; } = [];
    public List<Room> Rooms { get; set; } = [];
    public List<Course> Courses { get; set; } = [];
    public List<Booking> Bookings { get; set; } = [];
    public List<WaitlistEntry> Waitlists { get; set; } = [];
    public List<Repair> Repairs { get; set; } = [];
    public List<SchoolClass> Classes { get; set; } = [];
    public List<Announcement> Announcements { get; set; } = [];
    public List<CalendarEvent> CalendarEvents { get; set; } = [];
    public List<NotificationItem> Notifications { get; set; } = [];
    public List<EvacuationPlan> EvacuationPlans { get; set; } = [];
    public List<AuditLogEntry> AuditLogs { get; set; } = [];
    public List<SemesterArchive> SemesterArchives { get; set; } = [];
    public List<ApiKeyEntry> ApiKeys { get; set; } = [];
    public List<MetaItem> Meta { get; set; } = [];

    public const int MaxPinnedAnnouncements = 5;

    // E7: Dynamic operational configuration backed by Meta table with safe bounded defaults
    public int BookingAdvanceDays =>
        int.TryParse(GetMeta("ops.bookingAdvanceDays"), out var v) ? Math.Clamp(v, 7, 365) : 180;
    public int MaxPendingBookingQuota =>
        int.TryParse(GetMeta("ops.maxPendingBookings"), out var v) ? Math.Clamp(v, 1, 50) : 8;
    public int PendingBookingExpireHours =>
        int.TryParse(GetMeta("ops.pendingExpireHours"), out var v) ? Math.Clamp(v, 1, 168) : 24;
    public TimeSpan PendingBookingTtl => TimeSpan.FromHours(PendingBookingExpireHours);
    public int AnnouncementMaxChars =>
        int.TryParse(GetMeta("ops.announcementMaxChars"), out var v) ? Math.Clamp(v, 200, 10000) : 2000;
    public int AiQueryRatePerMin =>
        int.TryParse(GetMeta("ops.aiRatePerMin"), out var v) ? Math.Clamp(v, 5, 120) : 20;

    public WeatherLocation WeatherLocation {
        get {
            static double? Parse(string? v) =>
                double.TryParse(v, NumberStyles.Float, CultureInfo.InvariantCulture, out var d) && double.IsFinite(d) ? d : null;
            var lat = Parse(GetMeta("ops.weatherLat")) ?? Parse(Environment.GetEnvironmentVariable("CAMPUS_WEATHER_LAT"));
            var lon = Parse(GetMeta("ops.weatherLon")) ?? Parse(Environment.GetEnvironmentVariable("CAMPUS_WEATHER_LON"));
            if (lat is not (>= -90 and <= 90) || lon is not (>= -180 and <= 180)) {
                lat = NetworkConfig.DefaultWeatherLat;
                lon = NetworkConfig.DefaultWeatherLon;
            }
            var city = GetMeta("ops.weatherCity");
            if (string.IsNullOrWhiteSpace(city)) {
                city = Environment.GetEnvironmentVariable("CAMPUS_WEATHER_CITY");
            }
            if (string.IsNullOrWhiteSpace(city)) {
                city = lat == NetworkConfig.DefaultWeatherLat && lon == NetworkConfig.DefaultWeatherLon ? NetworkConfig.DefaultWeatherCity : "";
            }
            return new WeatherLocation(lat.Value, lon.Value, city!.Trim());
        }
    }

    public bool IsLlmEnabled() {
        var flag = GetMeta("ops.llmEnabled");
        if (!string.IsNullOrEmpty(flag)) return flag == "1" || string.Equals(flag, "true", StringComparison.OrdinalIgnoreCase);
        return HasEnvLlmKey;
    }

    // An admin-saved value (even empty) always wins over the environment, so clearing in the UI really clears.
    public string LlmEndpoint =>
        GetMeta("ops.llmEndpoint") ?? (Environment.GetEnvironmentVariable("CAMPUS_LLM_ENDPOINT") ?? "");

    public string LlmModel =>
        GetMeta("ops.llmModel") ?? (Environment.GetEnvironmentVariable("CAMPUS_LLM_MODEL") ?? "");

    public bool LlmKeyCleared => GetMeta("ops.llmApiKeyCleared") == "1";

    public bool HasEnvLlmKey =>
        !LlmKeyCleared && !string.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("CAMPUS_LLM_API_KEY"));

    /// 正式版三段纯数字语义版本号校验与规范化（允许可选 v 前缀，拒绝 -beta 等预发布后缀，防止向正式包误推测试版）。
    public static string? NormalizeReleaseSemVer(string? raw) {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var s = raw.Trim();
        if (s.StartsWith('v') || s.StartsWith('V')) s = s[1..];
        var parts = s.Split('.');
        if (parts.Length != 3) return null;
        var nums = new int[3];
        for (int i = 0; i < 3; i++) {
            var seg = parts[i];
            if (seg.Length is < 1 or > 5 || !seg.All(ch => ch is >= '0' and <= '9')) return null;
            if (seg.Length > 1 && seg[0] == '0') return null;
            if (!int.TryParse(seg, NumberStyles.None, CultureInfo.InvariantCulture, out nums[i])) return null;
        }
        return $"{nums[0]}.{nums[1]}.{nums[2]}";
    }

    public static readonly string DefaultServerReleaseVersion = ResolveAssemblyReleaseVersion();

    static string ResolveAssemblyReleaseVersion() {
        var info = System.Reflection.CustomAttributeExtensions
            .GetCustomAttribute<System.Reflection.AssemblyInformationalVersionAttribute>(typeof(State).Assembly)
            ?.InformationalVersion ?? "";
        var plusIdx = info.IndexOf('+');
        if (plusIdx >= 0) info = info[..plusIdx];
        var normalized = NormalizeReleaseSemVer(info);
        // dotnet 默认未传 -p:Version 时为 1.0.0，此时回退当前代码基线版本 1.2.1
        return normalized != null && normalized != "1.0.0" ? normalized : "1.2.1";
    }

    public string LatestAppVersion =>
        NormalizeReleaseSemVer(GetMeta("ops.latestAppVersion"))
        ?? NormalizeReleaseSemVer(Environment.GetEnvironmentVariable("CAMPUS_LATEST_APP_VERSION"))
        ?? DefaultServerReleaseVersion;

    public bool IsLlmConfigured() =>
        IsLlmEnabled()
        && !string.IsNullOrWhiteSpace(LlmEndpoint)
        && (!string.IsNullOrWhiteSpace(GetMeta("ops.llmApiKeyEnc")) || HasEnvLlmKey);

    /// Outbound LLM calls must use HTTPS to a public host; loopback / private / link-local targets are refused (SSRF guard).
    public static string? ValidateLlmEndpoint(string endpoint) {
        if (!Uri.TryCreate(endpoint, UriKind.Absolute, out var uri)) return "LLM 接口地址须为有效的 URL";
        if (uri.Scheme != Uri.UriSchemeHttps) return "LLM 接口地址必须使用 https";
        if (!string.IsNullOrEmpty(uri.UserInfo)) return "LLM 接口地址不能包含用户名或密码";
        var host = uri.IdnHost.Trim('[', ']').ToLowerInvariant();
        if (host is "localhost" || host.EndsWith(".localhost", StringComparison.Ordinal) || host.EndsWith(".local", StringComparison.Ordinal)) {
            return "LLM 接口地址不能指向本机或内网主机";
        }
        if (IPAddress.TryParse(host, out var ip) && NetworkConfig.IsPrivateAddress(ip)) {
            return "LLM 接口地址不能指向本机、内网或链路本地地址";
        }
        return null;
    }

    // E3: Fine-grained RBAC helper (presets + custom per-user permissions)
    public static string[] EffectivePermissions(Account? u) {
        if (u == null || !u.IsActive) return [];
        if (u.Role == "admin") return ["*", .. ValidPermissions];
        var set = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        switch (u.Role) {
            case "dept_admin":
                foreach (var p in new[] { "course:write", "booking:approve", "announce:write", "analytics:read", "audit:read", "evac:run" }) set.Add(p);
                break;
            case "maintainer":
                foreach (var p in new[] { "repair:manage", "analytics:read" }) set.Add(p);
                break;
            case "observer":
                foreach (var p in new[] { "analytics:read", "audit:read" }) set.Add(p);
                break;
            case "teacher":
                foreach (var p in new[] { "announce:write", "evac:run" }) set.Add(p);
                break;
        }
        if (!string.IsNullOrWhiteSpace(u.Permissions)) {
            foreach (var tok in u.Permissions.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)) {
                if (ValidPermissions.Contains(tok, StringComparer.OrdinalIgnoreCase)) {
                    set.Add(tok.ToLowerInvariant());
                }
            }
        }
        return set.OrderBy(x => x, StringComparer.Ordinal).ToArray();
    }

    public static bool HasPermission(Account? u, string permission) {
        if (u == null || !u.IsActive) return false;
        if (u.Role == "admin") return true;
        return EffectivePermissions(u).Contains(permission, StringComparer.OrdinalIgnoreCase);
    }

    /// 停用原因对外提示类别映射（§1.1：不暴露内部管理备注原文）。
    public static string FormatPublicDisableCategory(string? rawReason) {
        var r = (rawReason ?? "").Trim();
        if (r.Length == 0) return "账号已被停用，如有疑问请联系管理员";
        if (r.Contains("毕业") || r.Contains("退学") || r.Contains("离职") || r.Contains("调离")) return "学籍或教职工在岗状态已结束";
        if (r.Contains("违纪") || r.Contains("违规") || r.Contains("爽约")) return "账号因违反平台管理规定被停用";
        if (r.Contains("安全") || r.Contains("盗用") || r.Contains("异常")) return "账号因安全风险保护被临时停用";
        return "账号已被管理员停用，如有疑问请联系管理员";
    }

    public static string NormalizeDepartmentText(string? raw) {
        if (string.IsNullOrWhiteSpace(raw)) return "";
        var sb = new StringBuilder(raw.Length);
        foreach (var ch in raw.Trim()) {
            if (ch == '\u3000' || char.IsWhiteSpace(ch)) continue;
            if (ch == '（') sb.Append('(');
            else if (ch == '）') sb.Append(')');
            else sb.Append(ch);
        }
        return sb.ToString();
    }

    public void EnsureBuiltinUnassignedDepartment() {
        var idx = Departments.FindIndex(d => d.IsUnassigned);
        if (idx < 0) {
            Departments.Add(new Department(UnassignedDepartmentId, UnassignedDepartmentCode, UnassignedDepartmentName, 1, 9999));
        } else if (Departments[idx].Active != 1 || Departments[idx].Code != UnassignedDepartmentCode) {
            Departments[idx] = Departments[idx] with { Code = UnassignedDepartmentCode, Active = 1 };
        }
    }

    public Department? FindDepartment(string? id) =>
        string.IsNullOrWhiteSpace(id)
            ? null
            : Departments.FirstOrDefault(d => string.Equals(d.Id, id.Trim(), StringComparison.OrdinalIgnoreCase));

    public Department? FindDepartmentByCode(string? code) =>
        string.IsNullOrWhiteSpace(code)
            ? null
            : Departments.FirstOrDefault(d => string.Equals(d.Code, code.Trim(), StringComparison.OrdinalIgnoreCase));

    /// 班级院系显示名唯一派生自 Departments(cl.DepartmentId)；仅在纯内存未初始化院系表的测试场景回退旧字段。
    public string ClassDepartmentName(SchoolClass cl) {
        var dept = FindDepartment(cl.DepartmentId);
        if (dept != null) return dept.Name;
        if (Departments.Count == 0 && !string.IsNullOrWhiteSpace(cl.Department)) return cl.Department;
        return UnassignedDepartmentName;
    }

    /// 严格解析可指派的在用院系（拒绝空值、不存在、已停用或 UNASSIGNED）。
    public Department ResolveAssignableDepartmentStrict(string? departmentIdOrCode, string? legacyDepartmentName = null) {
        var key = (departmentIdOrCode ?? "").Trim();
        Department? hit = null;
        if (!string.IsNullOrEmpty(key)) {
            hit = FindDepartment(key) ?? FindDepartmentByCode(key);
        }
        if (hit == null && !string.IsNullOrWhiteSpace(legacyDepartmentName)) {
            var norm = NormalizeDepartmentText(legacyDepartmentName);
            hit = FindDepartmentByCode(norm)
                ?? Departments.FirstOrDefault(d => string.Equals(NormalizeDepartmentText(d.Name), norm, StringComparison.OrdinalIgnoreCase));
        }
        Store.Check(hit != null, $"所属院系不存在或未在院系建制中登记：{(string.IsNullOrEmpty(key) ? legacyDepartmentName : key)}");
        Store.Check(!hit!.IsUnassigned, "不能将系统兜底「未分配院系（UNASSIGNED）」作为新建或指派目标，请选择具体院系");
        Store.Check(hit.Active == 1, $"院系「{hit.Name}」已停用，不能继续归属或指派");
        return hit;
    }

    public string[] ResolveAssignableDepartmentIdsStrict(IEnumerable<string>? rawIds) {
        if (rawIds == null) return [];
        var resolved = new List<string>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var raw in rawIds) {
            if (string.IsNullOrWhiteSpace(raw)) continue;
            var dept = ResolveAssignableDepartmentStrict(raw);
            if (seen.Add(dept.Id)) resolved.Add(dept.Id);
        }
        return resolved.ToArray();
    }

    /// 单一事实来源获取账号院系集合：学生严格由 ClassId -> SchoolClass.DepartmentId 动态派生（不在关联表冗余落库）；教职工从 AccountDepartments 读取。
    public string[] GetAccountDepartmentIds(Account? u) {
        if (u == null) return [];
        if (u.Role == "student") {
            if (string.IsNullOrWhiteSpace(u.ClassId)) return [];
            var cls = Classes.FirstOrDefault(c => string.Equals(c.Id, u.ClassId, StringComparison.OrdinalIgnoreCase));
            if (cls == null || cls.Active != 1 || string.IsNullOrWhiteSpace(cls.DepartmentId)) return [];
            var dept = FindDepartment(cls.DepartmentId);
            return dept != null && dept.Active == 1 && !dept.IsUnassigned ? [dept.Id] : [];
        }
        return AccountDepartments
            .Where(ad => string.Equals(ad.AccountId, u.Name, StringComparison.OrdinalIgnoreCase))
            .Select(ad => FindDepartment(ad.DepartmentId))
            .Where(d => d != null && d.Active == 1 && !d.IsUnassigned)
            .Select(d => d!.Id)
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToArray();
    }

    public bool ClearStaffDepartments(string accountName) =>
        AccountDepartments.RemoveAll(ad => string.Equals(ad.AccountId, accountName, StringComparison.OrdinalIgnoreCase)) > 0;

    public bool SetStaffDepartments(string accountName, IReadOnlyCollection<string> departmentIds) {
        var existing = AccountDepartments
            .Where(ad => string.Equals(ad.AccountId, accountName, StringComparison.OrdinalIgnoreCase))
            .Select(ad => ad.DepartmentId)
            .OrderBy(x => x, StringComparer.OrdinalIgnoreCase)
            .ToArray();
        var next = departmentIds
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .OrderBy(x => x, StringComparer.OrdinalIgnoreCase)
            .ToArray();
        if (existing.SequenceEqual(next, StringComparer.OrdinalIgnoreCase)) return false;
        ClearStaffDepartments(accountName);
        foreach (var did in next) {
            var pk = $"{accountName.Trim().ToLowerInvariant()}:{did.Trim().ToLowerInvariant()}";
            AccountDepartments.Add(new AccountDepartment(pk, accountName.Trim(), did.Trim()));
        }
        return true;
    }

    /// D2 / §8.5: 班主任关系唯一事实来源为 SchoolClass.HeadTeacherId（不新建角色、不落冗余授权行）。
    public bool IsHeadTeacherOf(Account? account, string? classId) {
        if (account == null || !account.IsActive || account.Role != "teacher" || string.IsNullOrWhiteSpace(classId)) return false;
        return Classes.Any(cl =>
            cl.Active == 1
            && string.Equals(cl.Id, classId.Trim(), StringComparison.OrdinalIgnoreCase)
            && string.Equals(cl.HeadTeacherId, account.Name, StringComparison.OrdinalIgnoreCase));
    }

    public void NotifyStudentClassTransfer(Account student, string oldClassId, string newClassId) {
        var oldCls = string.IsNullOrEmpty(oldClassId) ? null : Classes.FirstOrDefault(c => string.Equals(c.Id, oldClassId, StringComparison.OrdinalIgnoreCase));
        var newCls = string.IsNullOrEmpty(newClassId) ? null : Classes.FirstOrDefault(c => string.Equals(c.Id, newClassId, StringComparison.OrdinalIgnoreCase));
        if (student.IsActive && newCls != null) {
            TryNotifyUser(student.Name, "system", "所属班级变更通知",
                $"您的所属班级已由「{oldCls?.Name ?? "未分配"}」调整为「{newCls.Name}（{ClassDepartmentName(newCls)}）」，课表与班级定向公告已同步切换。",
                "timetable", newCls.Id);
        }
        if (oldCls != null && !string.IsNullOrEmpty(oldCls.HeadTeacherId)) {
            TryNotifyUser(oldCls.HeadTeacherId, "system", "本班学生转出提醒",
                $"学生「{student.RealName}（{student.Code}）」已由 {oldCls.Name} 调整至 {newCls?.Name ?? "其他班级"}。",
                "timetable", oldCls.Id);
        }
        if (newCls != null && !string.IsNullOrEmpty(newCls.HeadTeacherId) && !string.Equals(newCls.HeadTeacherId, oldCls?.HeadTeacherId, StringComparison.OrdinalIgnoreCase)) {
            TryNotifyUser(newCls.HeadTeacherId, "system", "新学生转入本班提醒",
                $"学生「{student.RealName}（{student.Code}）」已转入您负责的班级 {newCls.Name}。",
                "timetable", newCls.Id);
        }
    }

    public object BuildStage1GovernanceSummary() {
        var unassignedClasses = Classes
            .Where(cl => string.IsNullOrEmpty(cl.DepartmentId) || (FindDepartment(cl.DepartmentId)?.IsUnassigned ?? true))
            .Select(cl => new { id = cl.Id, name = cl.Name, grade = cl.Grade })
            .ToArray();
        var classesWithoutHeadTeacher = Classes
            .Where(cl => cl.Active == 1 && string.IsNullOrEmpty(cl.HeadTeacherId))
            .Select(cl => new { id = cl.Id, name = cl.Name, departmentName = ClassDepartmentName(cl) })
            .ToArray();
        var classesWithDisabledHeadTeacher = Classes
            .Where(cl => cl.Active == 1 && !string.IsNullOrEmpty(cl.HeadTeacherId) && (FindUser(cl.HeadTeacherId) is { IsActive: false }))
            .Select(cl => new { id = cl.Id, name = cl.Name, headTeacherId = cl.HeadTeacherId })
            .ToArray();
        var deptAdminsWithoutDept = Users
            .Where(u => u.Role == "dept_admin" && GetAccountDepartmentIds(u).Length == 0)
            .Select(u => new { name = u.Name, realName = u.RealName, status = u.EffectiveStatus })
            .ToArray();
        var rawMigratedDisabled = GetMeta("migration.stage1DisabledReview") ?? "";
        var disabledReviewAccounts = rawMigratedDisabled
            .Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(FindUser)
            .Where(u => u != null)
            .Select(u => new { name = u!.Name, realName = u.RealName, role = u.Role, status = u.EffectiveStatus })
            .ToArray();
        return new {
            departmentCount = Departments.Count(d => !d.IsUnassigned && d.Active == 1),
            unassignedClassCount = unassignedClasses.Length,
            unassignedClasses,
            classesWithoutHeadTeacherCount = classesWithoutHeadTeacher.Length,
            classesWithoutHeadTeacher,
            classesWithDisabledHeadTeacher,
            deptAdminsWithoutDept,
            disabledReviewAccounts
        };
    }

    // 管理员与 analytics:read 可看全校班级人数；只有 evac:run 的账号只拿本人授课或班主任班级的人数，其余教室由前端按容量估算
    public static Dictionary<string, int> ClassSizesFor(State s, Account? u) {
        var sizes = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        if (u == null || !u.IsActive) return sizes;
        bool full = u.Role == "admin" || HasPermission(u, "analytics:read");
        if (!full && !HasPermission(u, "evac:run") && !s.Classes.Any(cl => s.IsHeadTeacherOf(u, cl.Id))) return sizes;
        var taught = full
            ? null
            : s.Courses
                .Where(x => string.Equals(x.TeacherId, u.Name, StringComparison.OrdinalIgnoreCase) && !string.IsNullOrEmpty(x.ClassId))
                .Select(x => x.ClassId)
                .Concat(s.Classes.Where(cl => s.IsHeadTeacherOf(u, cl.Id)).Select(cl => cl.Id))
                .ToHashSet(StringComparer.OrdinalIgnoreCase);
        foreach (var g in s.Users
            .Where(x => x.Role == "student" && x.IsActive && !string.IsNullOrEmpty(x.ClassId))
            .GroupBy(x => x.ClassId, StringComparer.OrdinalIgnoreCase)) {
            if (taught == null || taught.Contains(g.Key)) sizes[g.Key] = g.Count();
        }
        return sizes;
    }

    public const int MaxAuditLogs = 2000;
    public const int MaxAiAuditLogs = 500;
    public const int MaxAiQueryRatePerMin = 120;

    // E2: Structured audit trail (capped at newest 2,000 entries to bound DB growth)
    public void RecordAudit(string actor, string actorRole, string action, string targetType, string targetId, string summary, string beforeJson = "", string afterJson = "") {
        var sText = summary.Length > 500 ? summary[..500] : summary;
        var bText = beforeJson.Length > 1500 ? beforeJson[..1500] : beforeJson;
        var aText = afterJson.Length > 1500 ? afterJson[..1500] : afterJson;
        AuditLogs.Add(new(
            Guid.NewGuid(),
            string.IsNullOrWhiteSpace(actor) ? "anonymous" : actor,
            string.IsNullOrWhiteSpace(actorRole) ? "guest" : actorRole,
            action,
            targetType,
            targetId,
            sText,
            bText,
            aText,
            CampusClock.Now));
        if (AuditLogs.Count > MaxAuditLogs) {
            // AI query rows are capped separately and evicted first, so query traffic never pushes out write-operation audits.
            var aiRows = AuditLogs.Where(x => x.Action.StartsWith("ai.query", StringComparison.Ordinal)).OrderByDescending(x => x.Created).ToList();
            if (aiRows.Count > MaxAiAuditLogs) {
                var evict = aiRows.Skip(MaxAiAuditLogs).Select(x => x.Id).ToHashSet();
                AuditLogs.RemoveAll(x => evict.Contains(x.Id));
            }
            if (AuditLogs.Count > MaxAuditLogs) {
                AuditLogs = AuditLogs.OrderByDescending(x => x.Created).Take(MaxAuditLogs).ToList();
            }
        }
    }

    // T-AI1 / T-AI2: Strictly sanitized, immutable read-only projection for ReadOnlyKnowledgeService.
    // NEVER projects Salt, Hash, Phone, SessionVersion, ApiKeys, or PhotoData.
    public CampusReadOnlySnapshot ToReadOnlySnapshot(Account? caller, DateTimeOffset now) {
        bool signed = caller != null && caller.IsActive;
        bool canReadAnalytics = signed && HasPermission(caller, "analytics:read");
        bool canReadBookings = canReadAnalytics || (signed && HasPermission(caller, "booking:approve"));
        bool canReadRepairs = canReadAnalytics || (signed && HasPermission(caller, "repair:manage"));
        string userGrade = signed && !string.IsNullOrEmpty(caller!.ClassId)
            ? (Classes.FirstOrDefault(cl => string.Equals(cl.Id, caller.ClassId, StringComparison.OrdinalIgnoreCase))?.Grade ?? "")
            : "";

        var roBuildings = Buildings.Select(b => new RoBuilding(b.Id, b.Name, b.Kind, b.Floors, b.X, b.Z)).ToList();
        var roRooms = Rooms.Select(r => new RoRoom(r.Id, r.Building, r.Floor, r.Name, r.Capacity, r.Kind, r.Equipment)).ToList();
        var roClasses = Classes.Select(c => new RoClass(c.Id, c.Name, c.Grade, ClassDepartmentName(c))).ToList();
        var teacherAccounts = Users.Where(x => x.Role == "teacher").ToList();
        // 游客看不到教师登录账号：用仅在本次快照内有效的代号关联课程与教师
        var guestAlias = signed
            ? null
            : teacherAccounts
                .Select((x, i) => (x.Name, Alias: $"~t{i + 1}"))
                .DistinctBy(p => p.Name, StringComparer.OrdinalIgnoreCase)
                .ToDictionary(p => p.Name, p => p.Alias, StringComparer.OrdinalIgnoreCase);
        string TeacherKey(string id) =>
            guestAlias == null || string.IsNullOrEmpty(id) ? id : guestAlias.GetValueOrDefault(id, "");
        var roTeachers = teacherAccounts
            .Select(x => new RoTeacher(TeacherKey(x.Name), string.IsNullOrWhiteSpace(x.RealName) ? (signed ? x.Name : "任课教师") : x.RealName, ""))
            .ToList();
        var roCourses = Courses.Select(c => new RoCourse(c.Id, c.Room, c.Day, c.Start, c.End, c.Name, c.ClassId, TeacherKey(c.TeacherId), c.Teacher, c.StartWeek, c.EndWeek, c.WeekType)).ToList();
        var roBookings = signed
            ? Bookings
                .Where(b => canReadBookings || string.Equals(b.Owner, caller!.Name, StringComparison.OrdinalIgnoreCase) || IsBookingOccupying(b, now))
                .Select(b => new RoBooking(
                    b.Id, b.Room, b.Date, b.Start, b.End,
                    (canReadBookings || string.Equals(b.Owner, caller!.Name, StringComparison.OrdinalIgnoreCase)) ? b.Purpose : "已预约时段",
                    (canReadBookings || string.Equals(b.Owner, caller!.Name, StringComparison.OrdinalIgnoreCase)) ? b.Owner : "",
                    EffectiveBookingStatus(b, now), b.Created))
                .ToList()
            : Bookings
                .Where(b => IsBookingOccupying(b, now))
                .Select(b => new RoBooking(b.Id, b.Room, b.Date, b.Start, b.End, "已预约时段", "", EffectiveBookingStatus(b, now), b.Created))
                .ToList();
        var roRepairs = Repairs
            .Where(r => canReadRepairs
                || (signed && string.Equals(r.Owner, caller!.Name, StringComparison.OrdinalIgnoreCase))
                || (r.Status == "处理中" && IsRepairCurrentlyOrFutureActive(r, now)))
            .Select(r => new RoRepair(
                r.Id, r.Building, r.Room,
                (canReadRepairs || (signed && string.Equals(r.Owner, caller!.Name, StringComparison.OrdinalIgnoreCase))) ? r.Note : "设施维护中",
                (canReadRepairs || (signed && string.Equals(r.Owner, caller!.Name, StringComparison.OrdinalIgnoreCase))) ? r.Owner : "",
                r.Created, r.Status, r.ExpectedEnd, r.Category, r.Urgency, r.Rating))
            .ToList();
        var roAnnouncements = Announcements
            .Where(a => AnnouncementScheduleStatus(a, now) == "已发布"
                && AnnouncementMatchesUserScoped(a.TargetScope, a.TargetValue, signed ? caller : null, userGrade))
            .Select(a => new RoAnnouncement(a.Id, a.Title, a.Body, a.Author, a.Created, a.Pinned, a.TargetScope, a.TargetValue))
            .ToList();
        var roCalendar = CalendarEvents.Select(e => new RoCalendarEvent(e.Id, e.Title, e.StartDate, e.EndDate, e.Kind)).ToList();

        return new CampusReadOnlySnapshot(
            SemesterName, SemesterStartMonday, TotalWeeks, ExamStartWeek, now,
            signed ? caller!.Name : "guest",
            signed ? caller!.Role : "guest",
            signed ? caller!.ClassId : "",
            canReadBookings,
            canReadRepairs,
            roBuildings, roRooms, roClasses, roTeachers, roCourses, roBookings, roRepairs, roAnnouncements, roCalendar,
            BookingAdvanceDays);
    }

    public static string FormatClock(int m) => $"{(m / 60):D2}:{(m % 60):D2}";
    public static string WeekdayLabel(int d) => d is >= 1 and <= 7 ? $"星期{"一二三四五六日"[d - 1]}" : $"周{d}";
    public static string WeekTypeText(int wt) => wt switch { 1 => "仅单周", 2 => "仅双周", _ => "每周" };

    public static DateOnly AlignMonday(DateOnly d) => d.AddDays(-(((int)d.DayOfWeek + 6) % 7));

    public string SemesterName =>
        Meta.FirstOrDefault(m => m.Key == "semester.name")?.Value ?? "2026-2027学年第一学期";

    public DateOnly SemesterStartMonday =>
        DateOnly.TryParseExact(Meta.FirstOrDefault(m => m.Key == "semester.startDate")?.Value, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var d)
            ? AlignMonday(d)
            : new DateOnly(2026, 9, 7);

    public int TotalWeeks =>
        int.TryParse(Meta.FirstOrDefault(m => m.Key == "semester.totalWeeks")?.Value, out var w) && w is >= 4 and <= 30 ? w : 20;

    public int ExamStartWeek =>
        int.TryParse(Meta.FirstOrDefault(m => m.Key == "semester.examStartWeek")?.Value, out var ew) && ew >= 1 ? ew : 19;

    public int WeekOfDate(DateOnly d) {
        int diff = d.DayNumber - SemesterStartMonday.DayNumber;
        return diff < 0 ? -((-diff - 1) / 7 + 1) : (diff / 7) + 1;
    }

    public string? GetMeta(string key) =>
        Meta.FirstOrDefault(m => m.Key == key)?.Value;

    public CalendarEvent? HolidayOn(DateOnly d) =>
        CalendarEvents.FirstOrDefault(e => e.Kind == "holiday" && d >= e.StartDate && d <= e.EndDate);

    /// Exam days come from calendar "exam" events plus the semester's exam-week range, which is what
    /// the frontend shows as 考试周; both must block bookings the same way (F-10).
    public CalendarEvent? ExamOn(DateOnly d) {
        var ev = CalendarEvents.FirstOrDefault(e => e.Kind == "exam" && d >= e.StartDate && d <= e.EndDate);
        if (ev != null) return ev;
        int w = WeekOfDate(d);
        if (w < ExamStartWeek || w > TotalWeeks) return null;
        var start = SemesterStartMonday.AddDays((ExamStartWeek - 1) * 7);
        return new CalendarEvent(Guid.Empty, "期末考试周", start, SemesterStartMonday.AddDays(TotalWeeks * 7 - 1), "exam");
    }

    public List<CalendarEvent> EventsOn(DateOnly d) =>
        CalendarEvents.Where(e => d >= e.StartDate && d <= e.EndDate).ToList();

    /// 教学用房：排课、利用率和考试周规则只看这几类，实验室、办公室、宿舍、场地都不算。
    public static readonly HashSet<string> TeachingRoomKinds = new(StringComparer.Ordinal) { "教室", "多媒体教室", "研讨室", "自习室" };

    public static readonly HashSet<string> BookableRoomKinds = new(StringComparer.Ordinal) { "教室", "多媒体教室", "研讨室", "自习室", "图书馆" };

    public bool IsTeachingRoom(Room r) => TeachingRoomKinds.Contains(r.Kind);

    /// 只有教学楼里的教室、研讨室、自习室和图书馆开放预约（艺体中心等仍可排课，但不对外预约）。
    public bool IsBookableRoom(Room r) =>
        BookableRoomKinds.Contains(r.Kind) && Buildings.Any(b => b.Id == r.Building && b.Kind == "教学");

    /// 房间改动后不再开放预约：与删教室同一口径，仍有待审或已生效预约就拒绝；候补随之失效并通知候补人。
    public void RetireRoomBookability(string rid, DateTimeOffset now) {
        var bkCnt = Bookings.Count(b => b.Room == rid && IsBookingOccupying(b, now));
        Store.Check(bkCnt == 0, $"修改后 {RoomLabel(rid)} 将不再开放预约，但仍有 {bkCnt} 条待审或已生效预约，请先取消预约");
        for (int i = 0; i < Waitlists.Count; i++) {
            var w = Waitlists[i];
            if (w.Room != rid || w.Status != "候补中") continue;
            Waitlists[i] = w with { Status = "已失效" };
            TryNotifyUser(w.Owner, "booking", "候补已失效", $"您候补的 {RoomLabel(w.Room)}（{w.Date:yyyy-MM-dd} {FormatClock(w.Start)}-{FormatClock(w.End)}）已调整为不开放预约，候补自动失效。", "bookings", w.Id.ToString());
        }
    }

    /// 批量导入单行教室：改成不再开放预约时与编辑教室同一保护，仍有占用就整行回退后抛出。
    public bool ImportRoom(Room r, DateTimeOffset now) {
        var roomsBefore = Rooms.ToList();
        var repairsBefore = Repairs.ToList();
        var bookableBefore = roomsBefore.Where(IsBookableRoom).Select(x => x.Id).ToList();
        try {
            bool mutated = UpsertRoom(r);
            foreach (var rid in bookableBefore) {
                var after = Rooms.FirstOrDefault(x => x.Id == rid);
                if (after != null && !IsBookableRoom(after)) RetireRoomBookability(rid, now);
            }
            return mutated;
        } catch (Exception ex) when (ex is InvalidDataException or ConflictDataException) {
            Rooms = roomsBefore;
            Repairs = repairsBefore;
            throw;
        }
    }

    public static bool CourseMatchesWeek(int startWeek, int endWeek, int weekType, int week) =>
        week >= startWeek
        && week <= endWeek
        && (weekType == 0 || (weekType == 1 && week % 2 == 1) || (weekType == 2 && week % 2 == 0));

    public static bool WeeksOverlap(int s1, int e1, int t1, int s2, int e2, int t2) {
        int lo = Math.Max(s1, s2), hi = Math.Min(e1, e2);
        for (int w = lo; w <= hi; w++) {
            if (CourseMatchesWeek(s1, e1, t1, w) && CourseMatchesWeek(s2, e2, t2, w)) return true;
        }
        return false;
    }

    public bool IsCourseActiveOnDate(Course c, DateOnly d) {
        if (Day(d) != c.Day) return false;
        if (HolidayOn(d) != null) return false;
        int w = WeekOfDate(d);
        if (w < 1 || w > TotalWeeks) return false;
        return CourseMatchesWeek(c.StartWeek, c.EndWeek, c.WeekType, w);
    }

    public string BuildingLabel(string id) => Buildings.FirstOrDefault(b => b.Id == id)?.Name ?? id;
    public string ClassLabel(string id) => Classes.FirstOrDefault(c => string.Equals(c.Id, id, StringComparison.OrdinalIgnoreCase))?.Name ?? id;
    public string RoomLabel(string id) {
        var r = Rooms.FirstOrDefault(x => x.Id == id);
        return r == null ? id : $"{BuildingLabel(r.Building)} · {r.Name}";
    }

    public SchoolClass? ResolveClass(string? idOrName) {
        if (string.IsNullOrWhiteSpace(idOrName)) return null;
        var key = idOrName.Trim();
        return Classes.FirstOrDefault(c => string.Equals(c.Id, key, StringComparison.OrdinalIgnoreCase))
            ?? Classes.FirstOrDefault(c => string.Equals(c.Name, key, StringComparison.OrdinalIgnoreCase));
    }

    public SchoolClass ResolveClassStrict(string? idOrName, bool revealCandidates = true) {
        var key = (idOrName ?? "").Trim();
        Store.Check(!string.IsNullOrEmpty(key), "缺少必填字段：班级 (classId)");
        var byId = Classes.FirstOrDefault(c => string.Equals(c.Id, key, StringComparison.OrdinalIgnoreCase));
        if (byId != null) return byId;
        var byName = Classes.Where(c => string.Equals(c.Name, key, StringComparison.OrdinalIgnoreCase)).ToList();
        Store.Check(byName.Count > 0, $"班级不存在：{key} (classId)");
        Store.Check(byName.Count == 1, revealCandidates
            ? $"存在同名班级「{key}」，请改用班级编号 (classId) 明确指定，候选：{string.Join("、", byName.Select(c => c.Id))}"
            : $"存在同名班级「{key}」，请从班级下拉列表中选择");
        return byName[0];
    }

    public Room? ResolveRoom(string? idOrLabel) {
        if (string.IsNullOrWhiteSpace(idOrLabel)) return null;
        var key = idOrLabel.Trim();
        return Rooms.FirstOrDefault(r => string.Equals(r.Id, key, StringComparison.OrdinalIgnoreCase))
            ?? Rooms.FirstOrDefault(r => string.Equals($"{BuildingLabel(r.Building)}{r.Name}", key.Replace("·", "").Replace(" ", ""), StringComparison.OrdinalIgnoreCase));
    }

    public Room ResolveRoomStrict(string? idOrLabel) {
        var key = (idOrLabel ?? "").Trim();
        Store.Check(!string.IsNullOrEmpty(key), "缺少必填字段：教室 (room)");
        var byId = Rooms.FirstOrDefault(r => string.Equals(r.Id, key, StringComparison.OrdinalIgnoreCase));
        if (byId != null) return byId;
        var norm = key.Replace("·", "").Replace(" ", "");
        var byLabel = Rooms.Where(r => string.Equals($"{BuildingLabel(r.Building)}{r.Name}", norm, StringComparison.OrdinalIgnoreCase)).ToList();
        Store.Check(byLabel.Count > 0, $"缺少或无效字段：教室不存在 ({key})");
        Store.Check(byLabel.Count == 1, $"教室标识「{key}」存在歧义，请使用教室 ID 明确指定，候选：{string.Join("、", byLabel.Select(r => r.Id))}");
        return byLabel[0];
    }

    public Account ResolveTeacherStrict(string? teacherId, string? teacherName) {
        var rawTid = (teacherId ?? "").Trim();
        var rawTName = (teacherName ?? "").Trim();
        if (!string.IsNullOrEmpty(rawTid)) {
            var exact = Users.FirstOrDefault(u => u.Role == "teacher" && u.IsActive && string.Equals(u.Name, rawTid, StringComparison.OrdinalIgnoreCase));
            Store.Check(exact != null, $"teacherId 须为启用中的教师账号：{rawTid} 不存在、已停用或非教师身份（按姓名关联请填 teacher 字段）");
            return exact!;
        }
        Store.Check(!string.IsNullOrEmpty(rawTName), "缺少必填字段：任课教师 (teacherId)");
        var matches = Users.Where(u => u.Role == "teacher" && u.IsActive
            && (string.Equals(u.Name, rawTName, StringComparison.OrdinalIgnoreCase) || string.Equals(u.RealName, rawTName, StringComparison.OrdinalIgnoreCase))).ToList();
        Store.Check(matches.Count > 0, $"任课教师不存在或已停用：{rawTName}（请关联有效的启用中教师账号）");
        Store.Check(matches.Count == 1, $"存在同名教师「{rawTName}」，请通过教师账号 ID (teacherId) 明确指定，候选：{string.Join("、", matches.Select(t => t.Name))}");
        return matches[0];
    }

    public void NotifyAnnouncement(Announcement ann) {
        var prefix = ann.Pinned == 1 ? "【重要置顶】" : "校园公告：";
        var summary = ann.Body.Length > 120 ? ann.Body[..120] + "…" : ann.Body;
        var id = ann.Id.ToString();
        if (ann.TargetScope == "class") {
            TryNotifyClass(ann.TargetValue, "announce", $"{prefix}{ann.Title}", summary, "announcements", id, excludeUser: ann.AuthorId);
        } else if (ann.TargetScope == "grade") {
            TryNotifyGrade(ann.TargetValue, "announce", $"{prefix}{ann.Title}", summary, "announcements", id, excludeUser: ann.AuthorId);
        } else {
            TryNotifyAllUsers("announce", $"{prefix}{ann.Title}", summary, "announcements", id, excludeUser: ann.AuthorId);
        }
    }

    // 与 NotifyAnnouncement 的投放口径一致（包含目标班级学生及该班班主任）
    List<Account> AnnouncementRecipients(Announcement ann) {
        bool notAuthor(Account u) => !string.Equals(u.Name, ann.AuthorId, StringComparison.OrdinalIgnoreCase);
        if (ann.TargetScope == "class") {
            if (string.IsNullOrWhiteSpace(ann.TargetValue)) return [];
            var cls = Classes.FirstOrDefault(c => string.Equals(c.Id, ann.TargetValue, StringComparison.OrdinalIgnoreCase));
            var htId = cls?.HeadTeacherId ?? "";
            return Users.Where(u => u.IsActive && notAuthor(u) && (
                (u.Role == "student" && string.Equals(u.ClassId, ann.TargetValue, StringComparison.OrdinalIgnoreCase))
                || (!string.IsNullOrEmpty(htId) && string.Equals(u.Name, htId, StringComparison.OrdinalIgnoreCase)))).ToList();
        }
        if (ann.TargetScope == "grade") {
            if (string.IsNullOrWhiteSpace(ann.TargetValue)) return [];
            var gradeClasses = Classes.Where(c => string.Equals(c.Grade, ann.TargetValue, StringComparison.OrdinalIgnoreCase)).ToList();
            var classIds = gradeClasses.Select(c => c.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
            var htIds = gradeClasses.Where(c => !string.IsNullOrEmpty(c.HeadTeacherId)).Select(c => c.HeadTeacherId).ToHashSet(StringComparer.OrdinalIgnoreCase);
            return Users.Where(u => u.IsActive && notAuthor(u) && (
                (u.Role == "student" && classIds.Contains(u.ClassId))
                || htIds.Contains(u.Name))).ToList();
        }
        return Users.Where(u => u.IsActive && notAuthor(u)).ToList();
    }

    /// 编辑公告后只给新增受众补发：变为已发布或范围扩大时才发，原本已收到或原本就在受众里的不重发。
    public void NotifyAnnouncementEdit(Announcement old, Announcement next, DateTimeOffset now) {
        if (AnnouncementScheduleStatus(next, now) != "已发布") return;
        var id = next.Id.ToString();
        var skip = Notifications.Where(n => n.Kind == "announce" && n.TargetId == id).Select(n => n.Recipient).ToHashSet(StringComparer.OrdinalIgnoreCase);
        if (AnnouncementScheduleStatus(old, now) == "已发布") {
            foreach (var u in AnnouncementRecipients(old)) skip.Add(u.Name);
        }
        var prefix = next.Pinned == 1 ? "【重要置顶】" : "校园公告：";
        var summary = next.Body.Length > 120 ? next.Body[..120] + "…" : next.Body;
        foreach (var u in AnnouncementRecipients(next)) {
            if (skip.Contains(u.Name)) continue;
            TryNotifyUser(u.Name, "announce", $"{prefix}{next.Title}", summary, "announcements", id);
        }
    }

    /// 定时公告到点后补发通知；只补最近一天内到点的，避免老库升级后把历史公告全部重发一遍。
    public int NotifyDueScheduledAnnouncements(DateTimeOffset now) {
        int sent = 0;
        for (int i = 0; i < Announcements.Count; i++) {
            var ann = Announcements[i];
            if (!CampusClock.TryParseExpectedEnd(ann.PublishAt, out var pubDt) || pubDt > now || now - pubDt > TimeSpan.FromDays(1)) continue;
            if (AnnouncementScheduleStatus(ann, now) != "已发布") continue;
            var id = ann.Id.ToString();
            if (Notifications.Any(n => n.Kind == "announce" && n.TargetId == id)) continue;
            // 到点时置顶位已满（例如旧数据），这条按普通公告发布
            if (ann.Pinned == 1 && Announcements.Count(a => a.Id != ann.Id && a.Pinned == 1 && AnnouncementScheduleStatus(a, now) == "已发布") >= MaxPinnedAnnouncements) {
                ann = ann with { Pinned = 0 };
                Announcements[i] = ann;
                sent++;
            }
            int before = Notifications.Count;
            NotifyAnnouncement(ann);
            if (Notifications.Count > before) sent++;
        }
        return sent;
    }

    public static string AnnouncementScheduleStatus(Announcement a, DateTimeOffset now) {
        if (CampusClock.TryParseExpectedEnd(a.PublishAt, out var pubDt) && pubDt > now) return "待发布";
        if (CampusClock.TryParseExpectedEnd(a.ExpiresAt, out var expDt) && expDt <= now) return "已下架";
        return "已发布";
    }

    public bool AnnouncementMatchesUserScoped(string scope, string targetValue, Account? user, string userGrade) =>
        AnnouncementMatchesUser(scope, targetValue, user, userGrade);

    public static bool AnnouncementMatchesUser(string scope, string targetValue, Account? user, string userGrade) {
        if (string.IsNullOrEmpty(scope) || string.Equals(scope, "all", StringComparison.OrdinalIgnoreCase)) return true;
        bool isClass = string.Equals(scope, "class", StringComparison.OrdinalIgnoreCase);
        bool isGrade = string.Equals(scope, "grade", StringComparison.OrdinalIgnoreCase);
        if (!isClass && !isGrade) return false;
        if (user == null || !user.IsActive) return false;
        // 阶段 5 重构为 CanViewAnnouncement 之前，非学生管理/教职角色仍兼容查看，学生按班级/年级命中
        if (user.Role != "student") return true;
        if (isClass) {
            return !string.IsNullOrEmpty(targetValue) && string.Equals(user.ClassId, targetValue, StringComparison.OrdinalIgnoreCase);
        }
        return !string.IsNullOrEmpty(targetValue) && string.Equals(userGrade, targetValue, StringComparison.OrdinalIgnoreCase);
    }

    public List<string> AuditCalendarAndSemesterImpact(DateTimeOffset now, bool notifyOwners = false) {
        var warnings = new List<string>();
        var today = DateOnly.FromDateTime(now.ToOffset(CampusClock.ZoneOffset).DateTime);
        int maxWeeks = TotalWeeks;

        var overWeekCourses = Courses.Where(c => c.EndWeek > maxWeeks).ToList();
        if (overWeekCourses.Count > 0) {
            warnings.Add($"有 {overWeekCourses.Count} 门课程的结束周次超过当前学期总周数（{maxWeeks} 周），例如《{overWeekCourses[0].Name}》({overWeekCourses[0].StartWeek}-{overWeekCourses[0].EndWeek}周)");
        }

        var roomMap = Rooms.DistinctBy(r => r.Id, StringComparer.OrdinalIgnoreCase).ToDictionary(r => r.Id, StringComparer.OrdinalIgnoreCase);
        int courseBookingOverlaps = 0;
        int examBookingConflicts = 0;
        int holidayBookingConflicts = 0;
        foreach (var b in Bookings) {
            if (b.Date < today || !IsBookingOccupying(b, now)) continue;
            var clash = Courses.FirstOrDefault(c => c.Room == b.Room && IsCourseActiveOnDate(c, b.Date) && c.Start < b.End && c.End > b.Start);
            if (clash != null) {
                courseBookingOverlaps++;
                if (notifyOwners) {
                    TryNotifyUserOnce(
                        b.Owner,
                        "booking",
                        "预约与调整后的课程冲突",
                        $"您预约的 {RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {FormatClock(b.Start)}-{FormatClock(b.End)}）与调整后的课程《{clash.Name}》（{FormatClock(clash.Start)}-{FormatClock(clash.End)}）时段重叠，请联系管理员协调或改约。",
                        "bookings",
                        b.Id.ToString());
                }
            }
            var owner = FindUser(b.Owner);
            var hol = HolidayOn(b.Date);
            if (hol != null) {
                holidayBookingConflicts++;
                if (notifyOwners) {
                    TryNotifyUserOnce(
                        b.Owner,
                        "booking",
                        $"校历停课假期提醒：{hol.Title}",
                        $"您预约的 {RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {FormatClock(b.Start)}-{FormatClock(b.End)}）落入校历假期「{hol.Title}」，请核对是否需要取消或调整时间。",
                        "bookings",
                        b.Id.ToString());
                }
            }
            var exm = ExamOn(b.Date);
            if (owner?.Role != "admin" && roomMap.TryGetValue(b.Room, out var rm) && IsTeachingRoom(rm) && exm != null) {
                examBookingConflicts++;
                if (notifyOwners) {
                    TryNotifyUserOnce(
                        b.Owner,
                        "booking",
                        $"校历考试周冲突提醒：{exm.Title}",
                        $"您预约的教学楼教室 {RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {FormatClock(b.Start)}-{FormatClock(b.End)}）落入考试周「{exm.Title}」，请配合管理员协调改期或取消。",
                        "bookings",
                        b.Id.ToString());
                }
            }
        }
        if (courseBookingOverlaps > 0) {
            warnings.Add($"检测到 {courseBookingOverlaps} 条未来有效预约与调整后的课程排期产生时段重叠，请管理员前往预约列表核查协调");
        }
        if (holidayBookingConflicts > 0) {
            warnings.Add($"检测到 {holidayBookingConflicts} 条未来有效预约落入法定停课假期区间，已提醒预约人核查确认");
        }
        if (examBookingConflicts > 0) {
            warnings.Add($"检测到 {examBookingConflicts} 条非管理员教学楼预约落入考试周区间，请管理员核查是否需要取消或改期");
        }
        return warnings;
    }

    /// 同一收件人、同一对象、同一标题只提醒一次（校历反复编辑时不重复打扰）。
    public void TryNotifyUserOnce(string recipient, string kind, string title, string body, string targetPage, string targetId) {
        if (Notifications.Any(n => n.TargetId == targetId && n.Title == title
            && string.Equals(n.Recipient, recipient, StringComparison.OrdinalIgnoreCase))) return;
        TryNotifyUser(recipient, kind, title, body, targetPage, targetId);
    }

    public void TryNotifyUser(string recipient, string kind, string title, string body, string targetPage, string targetId = "") {
        try {
            if (string.IsNullOrWhiteSpace(recipient)) return;
            var user = FindUser(recipient);
            if (user == null || !user.IsActive) return;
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
                .Where(n => string.Equals(n.Recipient, user.Name, StringComparison.OrdinalIgnoreCase))
                .OrderByDescending(n => n.Created)
                .ToList();
            if (mine.Count > 100) {
                var removeIds = mine.Skip(100).Select(n => n.Id).ToHashSet();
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

    // 管理员与被授予该权限的账号都能处理这类待办，每人只通知一次
    public void TryNotifyPermission(string permission, string kind, string title, string body, string targetPage, string targetId = "", string? excludeUser = null) {
        foreach (var u in Users.Where(u => HasPermission(u, permission) && !string.Equals(u.Name, excludeUser, StringComparison.OrdinalIgnoreCase)).ToList()) {
            TryNotifyUser(u.Name, kind, title, body, targetPage, targetId);
        }
    }

    public void TryNotifyClass(string classId, string kind, string title, string body, string targetPage, string targetId = "", string? excludeUser = null) {
        if (string.IsNullOrWhiteSpace(classId)) return;
        var notified = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var u in Users.Where(u => u.Role == "student" && u.IsActive && string.Equals(u.ClassId, classId, StringComparison.OrdinalIgnoreCase)).ToList()) {
            if (string.Equals(u.Name, excludeUser, StringComparison.OrdinalIgnoreCase)) continue;
            if (notified.Add(u.Name)) TryNotifyUser(u.Name, kind, title, body, targetPage, targetId);
        }
        var cls = Classes.FirstOrDefault(c => string.Equals(c.Id, classId, StringComparison.OrdinalIgnoreCase));
        if (cls != null && !string.IsNullOrEmpty(cls.HeadTeacherId) && !string.Equals(cls.HeadTeacherId, excludeUser, StringComparison.OrdinalIgnoreCase)) {
            if (notified.Add(cls.HeadTeacherId)) TryNotifyUser(cls.HeadTeacherId, kind, title, body, targetPage, targetId);
        }
    }

    public void TryNotifyGrade(string grade, string kind, string title, string body, string targetPage, string targetId = "", string? excludeUser = null) {
        if (string.IsNullOrWhiteSpace(grade)) return;
        var matchedClasses = Classes
            .Where(c => string.Equals(c.Grade, grade, StringComparison.OrdinalIgnoreCase))
            .ToList();
        var gradeClasses = matchedClasses.Select(c => c.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var notified = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var u in Users.Where(u => u.Role == "student" && u.IsActive && gradeClasses.Contains(u.ClassId) && !string.Equals(u.Name, excludeUser, StringComparison.OrdinalIgnoreCase)).ToList()) {
            if (notified.Add(u.Name)) TryNotifyUser(u.Name, kind, title, body, targetPage, targetId);
        }
        foreach (var htId in matchedClasses.Select(c => c.HeadTeacherId).Where(x => !string.IsNullOrEmpty(x))) {
            if (!string.Equals(htId, excludeUser, StringComparison.OrdinalIgnoreCase) && notified.Add(htId)) {
                TryNotifyUser(htId, kind, title, body, targetPage, targetId);
            }
        }
    }

    public void TryNotifyAllUsers(string kind, string title, string body, string targetPage, string targetId = "", string? excludeUser = null) {
        foreach (var u in Users.Where(u => u.IsActive && !string.Equals(u.Name, excludeUser, StringComparison.OrdinalIgnoreCase)).ToList()) {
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

    /// 他人在重叠时段仍在候补：空出的时段先归候补队列，直接预约不能插队。
    public bool HasOtherQueuedWaitlist(string room, DateOnly date, int start, int end, string owner) =>
        Waitlists.Any(w => w.Status == "候补中" && w.Room == room && w.Date == date && w.Start < end && w.End > start
            && !string.Equals(w.Owner, owner, StringComparison.OrdinalIgnoreCase));

    public bool IsBookingOccupying(Booking b, DateTimeOffset now) =>
        !BookingEnded(b, now) && EffectiveBookingStatus(b, now) is "待审核" or "已通过";

    /// 预约类通知在对应预约已结束、已被处理（审批人视角）或已不存在时转入历史，不再计入未读。
    public static bool NotificationExpired(NotificationItem n, IReadOnlyDictionary<Guid, Booking> bookings,
        IReadOnlyDictionary<Guid, WaitlistEntry> waitlists, DateTimeOffset now) {
        if (n.Kind != "booking" || !Guid.TryParse(n.TargetId, out var id)) return false;
        if (bookings.TryGetValue(id, out var b)) {
            if (BookingEnded(b, now)) return true;
            return !string.Equals(n.Recipient, b.Owner, StringComparison.OrdinalIgnoreCase) && b.Status != "待审核";
        }
        if (waitlists.TryGetValue(id, out var w)) {
            return w.Status != "候补中" || SlotPassed(w.Date, w.Start, now);
        }
        return true;
    }

    public static bool BookingEnded(Booking b, DateTimeOffset now) => SlotPassed(b.Date, b.End, now);

    static bool SlotPassed(DateOnly date, int minute, DateTimeOffset now) {
        var local = now.ToOffset(CampusClock.ZoneOffset);
        var today = DateOnly.FromDateTime(local.DateTime);
        return date < today || (date == today && minute <= local.Hour * 60 + local.Minute);
    }

    /// 单条与批量审批共用：状态校验全部通过后才落改动，失败时抛 InvalidDataException 且不留半截修改。
    public void ReviewPendingBooking(Guid id, string status, Account caller, DateTimeOffset now) {
        var i = Bookings.FindIndex(b => b.Id == id);
        Store.Check(i >= 0 && Bookings[i].Status == "待审核" && status is "已通过" or "已拒绝", "申请状态已变化或已过期");
        var b = Bookings[i];
        Store.Check(caller.Role == "admin" || !string.Equals(b.Owner, caller.Name, StringComparison.OrdinalIgnoreCase), "不能审核自己提交的预约，请由其他审核人处理");
        if (status == "已通过") {
            Store.Check(!Conflict(b.Room, b.Date, b.Start, b.End, now, b.Id), "时段存在冲突，无法通过");
            var ownerAcc = FindUser(b.Owner);
            Store.Check(ownerAcc != null && ownerAcc.IsActive, "申请人账号已停用或不存在，无法通过");
            var roomObj = Rooms.FirstOrDefault(r => r.Id == b.Room);
            Store.Check(roomObj != null && IsBookableRoom(roomObj), "该房间已不开放预约，无法通过");
            var examEv = ExamOn(b.Date);
            Store.Check(ownerAcc!.Role == "admin" || examEv == null || roomObj == null || !IsTeachingRoom(roomObj),
                $"该日处于考试周（{examEv?.Title}），教学教室统一用于考场安排，无法通过");
        }
        Bookings[i] = b with { Status = status };
        TryNotifyUser(b.Owner, "booking", $"预约审核结果：{status}", $"您预约的 {RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {FormatClock(b.Start)}-{FormatClock(b.End)}）已由管理员审核为「{status}」。", "bookings", b.Id.ToString());
        RecordAudit(caller.Name, caller.Role, "booking.review", "booking", b.Id.ToString(), $"审核预约 {RoomLabel(b.Room)} ({b.Date:yyyy-MM-dd})：{status}", "{\"status\":\"待审核\"}", $"{{\"status\":\"{status}\"}}");
        if (status == "已拒绝") {
            PromoteWaitlistForRoomDate(b.Room, b.Date, now);
        }
    }

    public int SweepExpiredBookings(DateTimeOffset now) {
        var today = DateOnly.FromDateTime(now.ToOffset(CampusClock.ZoneOffset).DateTime);
        var nowMin = now.ToOffset(CampusClock.ZoneOffset).Hour * 60 + now.ToOffset(CampusClock.ZoneOffset).Minute;
        int mutations = 0;

        for (int i = 0; i < Bookings.Count; i++) {
            if (Bookings[i].Status == "待审核" && EffectiveBookingStatus(Bookings[i], now) == "已过期") {
                var b = Bookings[i];
                Bookings[i] = b with { Status = "已过期" };
                mutations++;
                TryNotifyUser(b.Owner, "booking", "预约申请已过期",
                    $"您预约的 {RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {FormatClock(b.Start)}-{FormatClock(b.End)}）未在有效期内审核，已自动过期。",
                    "bookings", b.Id.ToString());
            }
        }
        for (int i = 0; i < Waitlists.Count; i++) {
            var w = Waitlists[i];
            if (w.Status == "候补中" && (w.Date < today || (w.Date == today && w.Start <= nowMin))) {
                Waitlists[i] = w with { Status = "已过期" };
                mutations++;
                TryNotifyUser(
                    w.Owner,
                    "booking",
                    "候补排队已过期",
                    $"您候补的 {RoomLabel(w.Room)}（{w.Date:yyyy-MM-dd} {FormatClock(w.Start)}-{FormatClock(w.End)}）已超过开始时间，自动过期。",
                    "bookings",
                    w.Id.ToString());
            }
        }
        // Sweep all active waitlists so freed slots from expired bookings OR expired maintenance repairs are promoted
        mutations += SweepAndPromoteAllWaitlists(now);
        mutations += NotifyDueScheduledAnnouncements(now);
        UnversionedMutations += mutations;
        return mutations;
    }

    /// 本次事务里 sweep 产生、但调用方未必会 bump 的变更数；Store.Change 据此补 bump，保证各端能感知。
    public int UnversionedMutations;

    /// 编辑发现提交内容与现状完全相同时置位：Store.Change 不落库、不涨版本。
    public bool NoOp;

    /// 周均教学分钟数：只算教学教室里周一至周五的课，单/双周课按半周计；宿舍、场地与周末课不进来。
    public double WeeklyTeachingMinutes(IEnumerable<Course> courses) {
        var teachingIds = Rooms.Where(IsTeachingRoom).Select(r => r.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
        return TeachingUtilization.WeeklyMinutes(courses
            .Where(c => teachingIds.Contains(c.Room))
            .Select(c => (c.Day, c.Start, c.End, c.WeekType)));
    }

    /// 教学周利用率：分子与分母都只含教学教室（5 天 × 480 分钟/间），上限 100%。
    public double TeachingUtilizationPct(IEnumerable<Room> rooms, IEnumerable<Course> courses) =>
        TeachingUtilization.Pct(rooms.Count(IsTeachingRoom), WeeklyTeachingMinutes(courses));

    /// 账号被禁用后释放其占用：取消未来的预约与候补，空出的时段交给排队中的候补递补。
    public void ReleaseDisabledUser(string name, DateTimeOffset now) {
        var today = DateOnly.FromDateTime(now.ToOffset(CampusClock.ZoneOffset).DateTime);
        for (int i = 0; i < Bookings.Count; i++) {
            var b = Bookings[i];
            if (string.Equals(b.Owner, name, StringComparison.OrdinalIgnoreCase) && b.Date >= today && IsBookingOccupying(b, now)) {
                Bookings[i] = b with { Status = "已取消" };
                UnversionedMutations++;
            }
        }
        for (int i = 0; i < Waitlists.Count; i++) {
            var w = Waitlists[i];
            if (string.Equals(w.Owner, name, StringComparison.OrdinalIgnoreCase) && w.Status == "候补中") {
                Waitlists[i] = w with { Status = "已取消" };
                UnversionedMutations++;
            }
        }
        SweepAndPromoteAllWaitlists(now);
    }

    public int SweepAndPromoteAllWaitlists(DateTimeOffset now) {
        var activeKeys = Waitlists
            .Where(w => w.Status == "候补中")
            .Select(w => (w.Room, w.Date))
            .Distinct()
            .ToList();
        int totalPromoted = 0;
        foreach (var (rm, dt) in activeKeys) {
            totalPromoted += PromoteWaitlistForRoomDate(rm, dt, now);
        }
        return totalPromoted;
    }

    public int PromoteWaitlistForRoomDate(string room, DateOnly date, DateTimeOffset now) {
        var today = DateOnly.FromDateTime(now.ToOffset(CampusClock.ZoneOffset).DateTime);
        var nowMin = now.ToOffset(CampusClock.ZoneOffset).Hour * 60 + now.ToOffset(CampusClock.ZoneOffset).Minute;
        var roomObj = Rooms.FirstOrDefault(r => r.Id == room);
        var examEv = ExamOn(date);
        int promoted = 0;

        var candidates = Waitlists
            .Select((w, idx) => (w, idx))
            .Where(x => x.w.Status == "候补中" && x.w.Room == room && x.w.Date == date)
            .OrderBy(x => x.w.Created)
            .ToList();

        // 排在前面但暂缓递补的时段：后排与之重叠的候补不得插队
        var heldSlots = new List<(int Start, int End)>();
        foreach (var (w, idx) in candidates) {
            // 1. Expire started waitlists
            if (w.Date < today || (w.Date == today && w.Start <= nowMin)) {
                Waitlists[idx] = w with { Status = "已过期" };
                UnversionedMutations++;
                TryNotifyUser(
                    w.Owner,
                    "booking",
                    "候补排队已过期",
                    $"您候补的 {RoomLabel(w.Room)}（{w.Date:yyyy-MM-dd} {FormatClock(w.Start)}-{FormatClock(w.End)}）已超过开始时间，自动过期。",
                    "bookings",
                    w.Id.ToString());
                continue;
            }

            // 2. Validate room and owner account still exist & active
            var ownerAcc = FindUser(w.Owner);
            if (roomObj == null || !IsBookableRoom(roomObj) || ownerAcc == null || !ownerAcc.IsActive) {
                Waitlists[idx] = w with { Status = "已失效" };
                UnversionedMutations++;
                continue;
            }

            // 3. Respect exam-period block for non-admin teaching-room requests
            if (ownerAcc.Role != "admin" && examEv != null && IsTeachingRoom(roomObj)) {
                continue;
            }

            if (heldSlots.Any(h => w.Start < h.End && h.Start < w.End)) {
                continue;
            }

            // 4. Respect dynamic pending booking quota (E7)
            if (ownerAcc.Role != "admin") {
                int quota = MaxPendingBookingQuota;
                int pendingCnt = Bookings.Count(b =>
                    string.Equals(b.Owner, ownerAcc.Name, StringComparison.OrdinalIgnoreCase)
                    && EffectiveBookingStatus(b, now) == "待审核");
                if (pendingCnt >= quota) {
                    if (Conflict(w.Room, w.Date, w.Start, w.End, now)) continue;
                    heldSlots.Add((w.Start, w.End));
                    var wid = w.Id.ToString();
                    const string heldTitle = "候补暂缓递补（待审核额度已满）";
                    if (!Notifications.Any(n => n.TargetId == wid && n.Title == heldTitle)) {
                        UnversionedMutations++;
                        TryNotifyUser(
                            w.Owner,
                            "booking",
                            heldTitle,
                            $"{RoomLabel(w.Room)}（{w.Date:yyyy-MM-dd} {FormatClock(w.Start)}-{FormatClock(w.End)}）已释放空位，但您当前待审核预约已达上限（{quota} 条），系统已为您保留排位并暂缓递补，待审核数下降后自动递补。",
                            "bookings",
                            wid);
                    }
                    continue;
                }
            }

            if (!Conflict(w.Room, w.Date, w.Start, w.End, now)) {
                var newBookingId = Guid.NewGuid();
                Waitlists[idx] = w with { Status = "已递补" };
                Bookings.Add(new(newBookingId, w.Room, w.Date, w.Start, w.End, $"{w.Purpose}（候补自动递补）", w.Owner, "待审核", now, ""));
                promoted++;
                TryNotifyUser(
                    w.Owner,
                    "booking",
                    "候补房间已释放并自动递补",
                    $"您候补的 {RoomLabel(w.Room)}（{w.Date:yyyy-MM-dd} {FormatClock(w.Start)}-{FormatClock(w.End)}）原占用已释放，系统已自动为您生成预约申请（待审核有效期 {PendingBookingExpireHours} 小时）。",
                    "bookings",
                    newBookingId.ToString());
                TryNotifyPermission(
                    "booking:approve",
                    "booking",
                    "候补预约自动递补待审核",
                    $"{w.Owner} 候补的 {RoomLabel(w.Room)}（{w.Date:yyyy-MM-dd} {FormatClock(w.Start)}-{FormatClock(w.End)}）已自动递补为待审核预约。",
                    "bookings",
                    newBookingId.ToString(),
                    excludeUser: w.Owner);
            }
        }
        return promoted;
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
        Courses.Any(c => c.Room == room && IsCourseActiveOnDate(c, date) && c.Start < end && c.End > start)
        || Bookings.Any(b => b.Id != skip && b.Room == room && b.Date == date && b.Start < end && b.End > start && IsBookingOccupying(b, now))
        || IsRoomInMaintenanceAt(room, date, start, now);

    public bool UpsertClass(SchoolClass c, bool isEditOnly, bool allowOverwrite = false, string actor = "admin") {
        var id = (c.Id ?? "").Trim();
        Store.Check(id.Length is >= 2 and <= 32, "班级编号需 2 至 32 字");
        Store.Text(c.Name, max: 128, label: "班级名称");
        Store.Text(c.Grade, max: 64, label: "年级");

        var i = Classes.FindIndex(x => string.Equals(x.Id, id, StringComparison.OrdinalIgnoreCase));
        if (isEditOnly) {
            Store.Check(i >= 0, $"要编辑的班级不存在（班级编号不可修改）：{id}");
        } else if (i >= 0 && !allowOverwrite) {
            throw new ConflictDataException($"班级编号「{id}」已存在，请更换编号或直接编辑原班级");
        }

        string resolvedDeptId = "";
        string legacyDeptText = "";
        if (Departments.Count > 0) {
            var existing = i >= 0 ? Classes[i] : null;
            bool keepingExistingUnassigned = isEditOnly
                && existing != null
                && (string.IsNullOrEmpty(existing.DepartmentId) || (FindDepartment(existing.DepartmentId)?.IsUnassigned ?? true))
                && (string.IsNullOrWhiteSpace(c.DepartmentId) || string.Equals(c.DepartmentId.Trim(), UnassignedDepartmentId, StringComparison.OrdinalIgnoreCase))
                && (string.IsNullOrWhiteSpace(c.Department) || string.Equals(NormalizeDepartmentText(c.Department), UnassignedDepartmentName, StringComparison.OrdinalIgnoreCase));
            if (keepingExistingUnassigned) {
                EnsureBuiltinUnassignedDepartment();
                resolvedDeptId = UnassignedDepartmentId;
            } else {
                var dept = ResolveAssignableDepartmentStrict(c.DepartmentId, c.Department);
                resolvedDeptId = dept.Id;
            }
            // 单一事实来源（H1）：院系名称只存 Departments 表，Classes.DepartmentId 为唯一归属事实来源，不再双写自由文本
            legacyDeptText = "";
        } else {
            Store.Text(c.Department, max: 128, label: "院系");
            legacyDeptText = c.Department.Trim();
        }

        var nextHeadTeacherId = (c.HeadTeacherId ?? "").Trim();
        Account? nextHeadTeacher = null;
        if (!string.IsNullOrEmpty(nextHeadTeacherId)) {
            nextHeadTeacher = Users.FirstOrDefault(u => u.Role == "teacher" && u.IsActive && string.Equals(u.Name, nextHeadTeacherId, StringComparison.OrdinalIgnoreCase));
            Store.Check(nextHeadTeacher != null, $"班主任账号「{nextHeadTeacherId}」不存在、非教师身份或已停用");
            nextHeadTeacherId = nextHeadTeacher!.Name;
        }

        int nextActive = c.Active == 0 ? 0 : 1;
        var canonicalId = i >= 0 ? Classes[i].Id : id;
        var normalized = new SchoolClass(canonicalId, c.Name.Trim(), c.Grade.Trim(), legacyDeptText, resolvedDeptId, nextHeadTeacherId, nextActive);

        if (i < 0) {
            Classes.Add(normalized);
            if (nextHeadTeacher != null) {
                TryNotifyUser(nextHeadTeacher.Name, "system", "班主任任命通知",
                    $"您已被任命为班级「{normalized.Name}（{ClassDepartmentName(normalized)}）」的班主任，可在「我的班级」查看本班名册与发布班级公告。",
                    "timetable", normalized.Id);
            }
            return true;
        }

        var prev = Classes[i];
        if (prev == normalized) return false;
        Classes[i] = normalized;

        // 院系重新划分联动通知：学生院系由 ClassId -> DepartmentId 单一派生，无需改写冗余表，仅通知新旧院系管理员与班主任
        if (!string.Equals(prev.DepartmentId, normalized.DepartmentId, StringComparison.OrdinalIgnoreCase) && Departments.Count > 0) {
            var oldDeptName = ClassDepartmentName(prev);
            var newDeptName = ClassDepartmentName(normalized);
            var affectedDeptAdmins = Users
                .Where(u => u.IsActive && u.Role == "dept_admin" && GetAccountDepartmentIds(u).Any(d =>
                    string.Equals(d, prev.DepartmentId, StringComparison.OrdinalIgnoreCase)
                    || string.Equals(d, normalized.DepartmentId, StringComparison.OrdinalIgnoreCase)))
                .ToList();
            foreach (var da in affectedDeptAdmins) {
                if (string.Equals(da.Name, actor, StringComparison.OrdinalIgnoreCase)) continue;
                TryNotifyUser(da.Name, "system", "班级院系划分变更通知",
                    $"班级「{normalized.Name}」所属院系已由「{oldDeptName}」调整为「{newDeptName}」。", "timetable", normalized.Id);
            }
            if (!string.IsNullOrEmpty(normalized.HeadTeacherId)) {
                TryNotifyUser(normalized.HeadTeacherId, "system", "负责班级院系变更通知",
                    $"您担任班主任的班级「{normalized.Name}」所属院系已由「{oldDeptName}」调整为「{newDeptName}」。", "timetable", normalized.Id);
            }
        }

        // 班主任任命/解除/交接通知新旧班主任与全班学生
        if (!string.Equals(prev.HeadTeacherId, normalized.HeadTeacherId, StringComparison.OrdinalIgnoreCase)) {
            if (!string.IsNullOrEmpty(prev.HeadTeacherId) && !string.Equals(prev.HeadTeacherId, actor, StringComparison.OrdinalIgnoreCase)) {
                TryNotifyUser(prev.HeadTeacherId, "system", "班主任卸任交接通知",
                    $"您不再担任班级「{normalized.Name}」的班主任，该班班主任职责已即时移交。", "timetable", normalized.Id);
            }
            if (nextHeadTeacher != null && !string.Equals(nextHeadTeacher.Name, actor, StringComparison.OrdinalIgnoreCase)) {
                TryNotifyUser(nextHeadTeacher.Name, "system", "班主任任命通知",
                    $"您已被任命为班级「{normalized.Name}（{ClassDepartmentName(normalized)}）」的班主任，可在「我的班级」查看本班名册与发布班级公告。",
                    "timetable", normalized.Id);
            }
            var htLabel = nextHeadTeacher != null
                ? (string.IsNullOrWhiteSpace(nextHeadTeacher.RealName) ? nextHeadTeacher.Name : nextHeadTeacher.RealName)
                : "暂未指派";
            foreach (var stu in Users.Where(u => u.Role == "student" && u.IsActive && string.Equals(u.ClassId, normalized.Id, StringComparison.OrdinalIgnoreCase)).ToList()) {
                TryNotifyUser(stu.Name, "system", "本班班主任变更通知",
                    nextHeadTeacher != null
                        ? $"班级「{normalized.Name}」班主任已更新为 {htLabel}。"
                        : $"班级「{normalized.Name}」原班主任已卸任，新班主任待指派。",
                    "timetable", normalized.Id);
            }
        }
        return true;
    }

    public bool UpsertRoom(Room r) {
        var id = (r.Id ?? "").Trim();
        Store.Text(r.Name, max: 64, label: "教室编号");
        Store.Text(r.Kind, max: 64, label: "教室类型");
        Store.Text(r.Equipment, max: 300, label: "设备配置");
        Store.Check(
            r.Capacity is > 0 and <= 2000
            && Buildings.Any(b => b.Id == r.Building && r.Floor >= 1 && r.Floor <= b.Floors),
            "教室容量（1-2000）或所属建筑楼层无效");
        var nameTrim = r.Name.Trim();
        var kindTrim = r.Kind.Trim();
        var eqTrim = r.Equipment.Trim();

        if (id != "") {
            Store.Check(id.Length is >= 2 and <= 64, "教室 ID 需 2 至 64 字");
            var existingIdx = Rooms.FindIndex(x => string.Equals(x.Id, id, StringComparison.OrdinalIgnoreCase));
            var canonicalId = existingIdx >= 0 ? Rooms[existingIdx].Id : id;
            var dup = Rooms.FirstOrDefault(x =>
                !string.Equals(x.Id, canonicalId, StringComparison.OrdinalIgnoreCase)
                && x.Building == r.Building
                && string.Equals(x.Name, nameTrim, StringComparison.OrdinalIgnoreCase));
            Store.Check(dup == null, $"同一建筑下教室编号重复：{nameTrim}");
            var normalized = new Room(canonicalId, r.Building, r.Floor, nameTrim, r.Capacity, kindTrim, eqTrim);
            if (existingIdx >= 0) {
                if (Rooms[existingIdx] == normalized) return false;
                var oldBuilding = Rooms[existingIdx].Building;
                Rooms[existingIdx] = normalized;
                // 教室换楼后，挂在它下面的报修也要跟着换，否则按楼筛报修会漏掉
                if (oldBuilding != normalized.Building) {
                    for (int k = 0; k < Repairs.Count; k++) {
                        if (Repairs[k].Room == canonicalId) Repairs[k] = Repairs[k] with { Building = normalized.Building };
                    }
                }
                return true;
            }
            // Support idempotent/explicit-ID creation (e.g. batch import with pre-assigned ID)
            Rooms.Add(normalized);
            return true;
        }

        var duplicate = Rooms.FirstOrDefault(x => x.Building == r.Building && string.Equals(x.Name, nameTrim, StringComparison.OrdinalIgnoreCase));
        if (duplicate != null) {
            var dupIdx = Rooms.IndexOf(duplicate);
            var updated = new Room(duplicate.Id, r.Building, r.Floor, nameTrim, r.Capacity, kindTrim, eqTrim);
            if (Rooms[dupIdx] == updated) return false;
            Rooms[dupIdx] = updated;
            return true;
        }
        Rooms.Add(new Room(Guid.NewGuid().ToString(), r.Building, r.Floor, nameTrim, r.Capacity, kindTrim, eqTrim));
        return true;
    }

    public static int ParseWeekType(int? numeric, string? label) {
        if (!string.IsNullOrWhiteSpace(label)) {
            var s = label.Trim().ToLowerInvariant();
            if (s is "1" or "odd" or "单" or "单周" or "仅单周") return 1;
            if (s is "2" or "even" or "双" or "双周" or "仅双周") return 2;
            if (s is "0" or "all" or "全" or "全周" or "每周") return 0;
            throw new InvalidDataException($"无效的单双周标识：{label}（支持 每周/单周/双周 或 0/1/2）");
        }
        int wt = numeric ?? 0;
        Store.Check(wt is 0 or 1 or 2, "单双周字段 weekType 仅支持 0（每周）、1（仅单周）、2（仅双周）");
        return wt;
    }

    public (Course Saved, bool WasIdempotentSkip, bool ScheduleChanged) UpsertCourse(CourseInput f, bool sendIndividualNotifications) {
        var now = CampusClock.Now;
        var today = CampusClock.Today;
        var id = (f.Id ?? "").Trim();
        Store.Check(!string.IsNullOrWhiteSpace(f.Name) && f.Name.Trim().Length <= 300, "缺少或无效字段：课程名称 (name)");

        var resolvedRoom = ResolveRoomStrict(f.Room);
        var roomId = resolvedRoom.Id;

        Store.Check(f.Day is >= 1 and <= 7, "缺少或无效字段：星期 (day 需为 1 至 7)");
        Store.Slot(f.Start, f.End);

        int maxWeeks = TotalWeeks;
        int startWeek = f.StartWeek ?? 1;
        int endWeek = f.EndWeek ?? Math.Min(18, maxWeeks);
        int weekType = ParseWeekType(f.WeekType, f.WeekParity);
        Store.Check(
            startWeek >= 1 && endWeek >= startWeek && endWeek <= maxWeeks,
            $"课程起止周次无效（第 {startWeek} 周至第 {endWeek} 周，须满足 1 ≤ 起始周 ≤ 结束周 ≤ 当前学期总周数 {maxWeeks}）");
        Store.Check(WeeksOverlap(startWeek, endWeek, weekType, startWeek, endWeek, weekType), $"第 {startWeek}-{endWeek} 周范围内不存在匹配的{(weekType == 1 ? "单周" : "双周")}教学周");

        var cls = ResolveClassStrict(f.ClassId);
        var classId = cls.Id;

        var teacherAcc = ResolveTeacherStrict(f.TeacherId, f.Teacher);
        var teacherId = teacherAcc.Name;
        var teacherDisplay = string.IsNullOrWhiteSpace(teacherAcc.RealName) ? teacherAcc.Name : teacherAcc.RealName;
        var nameTrim = f.Name.Trim();

        int existingIdx = -1;
        if (id != "") {
            Store.Check(id.Length is >= 2 and <= 64, "课程 ID 需 2 至 64 字");
            existingIdx = Courses.FindIndex(x => string.Equals(x.Id, id, StringComparison.OrdinalIgnoreCase));
        }

        // Idempotent match: exact existing ID with identical fields, or no explicit ID matching an identical course
        if (existingIdx >= 0) {
            var cur = Courses[existingIdx];
            var candidateSame = new Course(cur.Id, roomId, f.Day, f.Start, f.End, nameTrim, classId, teacherId, teacherDisplay, startWeek, endWeek, weekType);
            if (cur == candidateSame) {
                return (cur, true, false);
            }
        } else if (id == "") {
            var identical = Courses.FirstOrDefault(x =>
                x.Room == roomId
                && x.Day == f.Day
                && x.Start == f.Start
                && x.End == f.End
                && x.StartWeek == startWeek
                && x.EndWeek == endWeek
                && x.WeekType == weekType
                && string.Equals(x.ClassId, classId, StringComparison.OrdinalIgnoreCase)
                && string.Equals(x.TeacherId, teacherId, StringComparison.OrdinalIgnoreCase)
                && string.Equals(x.Name, nameTrim, StringComparison.OrdinalIgnoreCase));
            if (identical != null) {
                return (identical, true, false);
            }
        }

        var excludeId = existingIdx >= 0 ? Courses[existingIdx].Id : "";

        // 1. Room conflict (checks week range & odd/even week overlap + active future bookings on active course dates!)
        Store.Check(
            !Courses.Any(x => x.Id != excludeId && x.Room == roomId && x.Day == f.Day && x.Start < f.End && x.End > f.Start && WeeksOverlap(startWeek, endWeek, weekType, x.StartWeek, x.EndWeek, x.WeekType)),
            $"教室时段冲突：{RoomLabel(roomId)} 在 {WeekdayLabel(f.Day)} {FormatClock(f.Start)}-{FormatClock(f.End)}（第{startWeek}-{endWeek}周·{WeekTypeText(weekType)}）已有课程");

        var candidateForBookingCheck = new Course("__chk__", roomId, f.Day, f.Start, f.End, nameTrim, classId, teacherId, teacherDisplay, startWeek, endWeek, weekType);
        Store.Check(
            !Bookings.Any(x => x.Room == roomId && x.Date >= today && x.Start < f.End && x.End > f.Start && IsBookingOccupying(x, now) && IsCourseActiveOnDate(candidateForBookingCheck, x.Date)),
            "教室时段冲突：该教室在对应教学周日期已有生效预约");

        // 2. Same teacher conflict (week-aware & odd/even-aware!)
        Store.Check(
            !Courses.Any(x => x.Id != excludeId && string.Equals(x.TeacherId, teacherId, StringComparison.OrdinalIgnoreCase) && x.Day == f.Day && x.Start < f.End && x.End > f.Start && WeeksOverlap(startWeek, endWeek, weekType, x.StartWeek, x.EndWeek, x.WeekType)),
            $"任课教师冲突：{teacherDisplay}（{teacherId}）在该周次与时段已有授课安排");

        // 3. Same class conflict (week-aware & odd/even-aware!)
        Store.Check(
            !Courses.Any(x => x.Id != excludeId && string.Equals(x.ClassId, classId, StringComparison.OrdinalIgnoreCase) && x.Day == f.Day && x.Start < f.End && x.End > f.Start && WeeksOverlap(startWeek, endWeek, weekType, x.StartWeek, x.EndWeek, x.WeekType)),
            $"班级课表冲突：{cls.Name}（{classId}）在该周次与时段已有其他课程");

        var canonicalId = existingIdx >= 0 ? Courses[existingIdx].Id : (id == "" ? Guid.NewGuid().ToString() : id);
        var normalized = new Course(
            canonicalId,
            roomId,
            f.Day,
            f.Start,
            f.End,
            nameTrim,
            classId,
            teacherId,
            teacherDisplay,
            startWeek,
            endWeek,
            weekType);

        if (existingIdx < 0) {
            Courses.Add(normalized);
            if (sendIndividualNotifications) {
                var desc = $"《{normalized.Name}》（第{startWeek}-{endWeek}周·{WeekTypeText(weekType)}）已排入 {WeekdayLabel(normalized.Day)} {FormatClock(normalized.Start)}-{FormatClock(normalized.End)} · {RoomLabel(normalized.Room)}（{cls.Name} · {teacherDisplay}）。";
                TryNotifyUser(teacherId, "course", $"新增授课安排：{normalized.Name}", desc, "timetable", normalized.Id);
                TryNotifyClass(classId, "course", $"新课程分发到账：{normalized.Name}", desc, "timetable", normalized.Id);
            }
            return (normalized, false, false);
        }

        var prev = Courses[existingIdx];
        Courses[existingIdx] = normalized;
        bool scheduleChanged = prev.Room != normalized.Room
            || prev.Day != normalized.Day
            || prev.Start != normalized.Start
            || prev.End != normalized.End
            || prev.StartWeek != normalized.StartWeek
            || prev.EndWeek != normalized.EndWeek
            || prev.WeekType != normalized.WeekType;
        if (sendIndividualNotifications && prev != normalized) {
            var desc = $"《{normalized.Name}》调整为第{startWeek}-{endWeek}周（{WeekTypeText(weekType)}）{WeekdayLabel(normalized.Day)} {FormatClock(normalized.Start)}-{FormatClock(normalized.End)} · {RoomLabel(normalized.Room)}（{cls.Name} · {teacherDisplay}）。";
            TryNotifyUser(teacherId, "course", $"授课调课通知：{normalized.Name}", desc, "timetable", normalized.Id);
            if (!string.Equals(prev.TeacherId, teacherId, StringComparison.OrdinalIgnoreCase) && !string.IsNullOrEmpty(prev.TeacherId)) {
                TryNotifyUser(prev.TeacherId, "course", $"授课调整通知：{prev.Name}", $"原由您授课的《{prev.Name}》已重新调配任课教师或班次。", "timetable", normalized.Id);
            }
            TryNotifyClass(classId, "course", $"班级调课通知：{normalized.Name}", desc, "timetable", normalized.Id);
            if (!string.Equals(prev.ClassId, classId, StringComparison.OrdinalIgnoreCase) && !string.IsNullOrEmpty(prev.ClassId)) {
                TryNotifyClass(prev.ClassId, "course", $"班级课表变更：{prev.Name}", $"原安排在本班的《{prev.Name}》已调整至其他班次。", "timetable", normalized.Id);
            }
        }
        return (normalized, false, scheduleChanged);
    }
}

class Store : IDisposable {
    public void Dispose() => db.Dispose();
    readonly object gate = new();
    readonly ICampusDatabase db;
    readonly string dataDir;
    readonly string snapshotsDir;
    public bool SupportsFileSnapshot => db.SupportsFileSnapshot;

    static readonly Building[] CanonicalBuildings = [
        new("main", "A座教学楼", "教学", 10, -23, -155),
        new("east", "B座教学楼", "教学", 7, 68, -121),
        new("west", "C座教学楼", "教学", 7, -108, -195),
        new("home", "一公寓", "生活", 6, -66, 189),
        new("dorm2", "二公寓", "生活", 6, 28, 216),
        new("home3", "三公寓", "生活", 6, -51, 365),
        new("dorm4", "四公寓", "生活", 6, 23, 363),
        new("home5", "五公寓", "生活", 6, 29, 472),
        new("arts", "艺体中心", "文体", 3, 109, 314),
        new("dining", "学生食堂", "餐饮", 2, 197, 270),
        new("cafe", "小食堂", "餐饮", 2, -153, 342),
        new("track", "田径场", "运动", 1, -330, -316),
        new("courts", "篮球场", "运动", 1, 232, 484)
    ];

    static readonly Dictionary<string, string> LegacyBuildingRenames = new(StringComparer.OrdinalIgnoreCase) {
        ["main"] = "A座教学楼",
        ["east"] = "B座教学楼",
        ["west"] = "C座教学楼",
        ["home"] = "一公寓",
        ["home3"] = "三公寓",
        ["home5"] = "五公寓"
    };

    static readonly HashSet<string> LegacyOldBuildingNames = new(StringComparer.Ordinal) {
        "中央主楼", "东翼教学楼", "西翼教学楼", "学生公寓", "第三公寓", "第五公寓"
    };

    static readonly (string Id, string Code, string Name, int SortOrder)[] StandardDepartments = [
        ("dept-cs", "CS", "计算机学院", 10),
        ("dept-se", "SE", "软件学院", 20),
        ("dept-ai", "AI", "人工智能学院", 30),
        ("dept-ee", "EE", "电子信息学院", 40),
        ("dept-art", "ART", "艺术设计学院", 50)
    ];

    static readonly (string Id, string Name, string Grade, string DeptId, string Dept)[] StandardClasses = [
        ("cs2301", "计算机2301班", "2023", "dept-cs", "计算机学院"),
        ("cs2302", "计算机2302班", "2023", "dept-cs", "计算机学院"),
        ("se2301", "软件2301班", "2023", "dept-se", "软件学院"),
        ("cs2303", "计算机2303班", "2023", "dept-cs", "计算机学院"),
        ("cs2304", "计算机2304班", "2023", "dept-cs", "计算机学院"),
        ("cs2401", "计算机2401班", "2024", "dept-cs", "计算机学院"),
        ("cs2402", "计算机2402班", "2024", "dept-cs", "计算机学院"),
        ("se2302", "软件2302班", "2023", "dept-se", "软件学院"),
        ("se2303", "软件2303班", "2023", "dept-se", "软件学院"),
        ("se2401", "软件2401班", "2024", "dept-se", "软件学院"),
        ("se2402", "软件2402班", "2024", "dept-se", "软件学院"),
        ("ai2301", "人工智能2301班", "2023", "dept-ai", "人工智能学院"),
        ("ai2302", "人工智能2302班", "2023", "dept-ai", "人工智能学院"),
        ("ai2401", "人工智能2401班", "2024", "dept-ai", "人工智能学院"),
        ("ai2402", "人工智能2402班", "2024", "dept-ai", "人工智能学院"),
        ("ds2301", "数据科学2301班", "2023", "dept-ai", "人工智能学院"),
        ("ds2401", "数据科学2401班", "2024", "dept-ai", "人工智能学院"),
        ("ee2301", "电子信息2301班", "2023", "dept-ee", "电子信息学院"),
        ("ee2302", "电子信息2302班", "2023", "dept-ee", "电子信息学院"),
        ("ee2401", "电子信息2401班", "2024", "dept-ee", "电子信息学院"),
        ("ee2402", "电子信息2402班", "2024", "dept-ee", "电子信息学院"),
        ("iot2301", "物联网2301班", "2023", "dept-ee", "电子信息学院"),
        ("art2301", "数字媒体2301班", "2023", "dept-art", "艺术设计学院"),
        ("art2302", "视觉传达2302班", "2023", "dept-art", "艺术设计学院"),
        ("art2401", "数字媒体2401班", "2024", "dept-art", "艺术设计学院"),
        ("art2402", "工业设计2402班", "2024", "dept-art", "艺术设计学院")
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
        dataDir = dir;
        snapshotsDir = Path.Combine(dir, "snapshots");
        Directory.CreateDirectory(snapshotsDir);
#if DB_MYSQL
        var connStr = (Environment.GetEnvironmentVariable("CAMPUS_MYSQL_CONNECTION") ?? "").Trim();
        if (string.IsNullOrEmpty(connStr)) {
            throw new InvalidOperationException("MySQL 模式必须通过环境变量 CAMPUS_MYSQL_CONNECTION 注入连接串，禁止在配置文件中硬编码回退。");
        }
        Console.WriteLine("[数据库] 编译期后端：MySQL");
        db = new MySqlDatabase(connStr);
#else
        Console.WriteLine($"[数据库] 编译期后端：SQLite ({Path.Combine(dir, "campus.db")})");
        db = new SqliteDatabase(Path.Combine(dir, "campus.db"));
#endif
        db.EnsureSchema();
        BackupBeforeRoomsMigration();
        BackupBeforeStage1Migration();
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

    /// Stage 1 院系建制与账号状态解耦迁移前自动落快照及 JSON 备份（同时覆盖 SQLite 与 MySQL，§5.1）。
    void BackupBeforeStage1Migration() {
        var pending = db.Transaction(false, () => {
            var st = Load();
            return st.Users.Count > 0 && st.GetMeta("migration.stage1OrgStatusApplied") != "1" ? st : null;
        });
        if (pending == null) return;
        var snap = TryCreateAutoSnapshot("pre-stage1-org");
        Console.WriteLine(snap != null
            ? $"[迁移] Stage 1 院系建制与账号状态迁移前已自动快照：{snap}"
            : "[迁移] 当前为 MySQL 模式，正在导出 Stage 1 迁移前账号与班级逻辑备份 JSON");
        try {
            var backupPayload = new {
                createdAt = CampusClock.Now.ToString("O", CultureInfo.InvariantCulture),
                classes = pending.Classes,
                users = pending.Users.Select(u => new { u.Name, u.Role, u.RealName, u.Code, u.ClassId, u.Phone, u.Permissions, u.Status })
            };
            var path = Path.Combine(snapshotsDir, $"stage1-pre-org-{CampusClock.Now:yyyyMMdd-HHmmss}.json");
            File.WriteAllText(path, JsonSerializer.Serialize(backupPayload, new JsonSerializerOptions { WriteIndented = true }));
        } catch (Exception ex) {
            Console.Error.WriteLine($"[迁移警告] 写出 Stage 1 逻辑备份失败：{ex.Message}");
        }
    }

    /// 重建教学楼房间会删除旧房间上的课程和预约：执行前先做数据库快照，并把将被删除的记录另存一份 JSON（MySQL 没有文件快照时也能找回）。
    void BackupBeforeRoomsMigration() {
        var pending = db.Transaction(false, () => {
            var st = Load();
            return st.Users.Count > 0 && st.GetMeta(CampusRooms.MigrationKey) != "1" ? st : null;
        });
        if (pending == null) return;
        var snap = TryCreateAutoSnapshot("pre-rooms-v2");
        Console.WriteLine(snap != null
            ? $"[迁移] 重建教学楼房间前已自动快照：{snap}"
            : "[迁移] 当前数据库不支持文件快照，重建教学楼房间前请确认已有数据库备份");
        var targets = CampusRooms.Floors.Keys.ToHashSet(StringComparer.Ordinal);
        var oldRoomIds = pending.Rooms.Where(r => targets.Contains(r.Building)).Select(r => r.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var removed = new {
            rooms = pending.Rooms.Where(r => oldRoomIds.Contains(r.Id)),
            courses = pending.Courses.Where(c => oldRoomIds.Contains(c.Room)),
            bookings = pending.Bookings.Where(b => oldRoomIds.Contains(b.Room)),
            waitlists = pending.Waitlists.Where(w => oldRoomIds.Contains(w.Room)),
            repairs = pending.Repairs.Where(r => oldRoomIds.Contains(r.Room)).Select(r => r with { PhotoData = "" })
        };
        try {
            var path = Path.Combine(snapshotsDir, $"rooms-v2-removed-{CampusClock.Now:yyyyMMdd-HHmmss}.json");
            File.WriteAllText(path, JsonSerializer.Serialize(removed, new JsonSerializerOptions { WriteIndented = true }));
            Console.WriteLine($"[迁移] 将被删除的旧房间、课程、预约、候补和报修已另存：{path}");
        } catch (Exception ex) {
            Console.Error.WriteLine($"[迁移警告] 另存旧数据失败：{ex.Message}");
        }
    }

    public static string GenerateStrongPassword() {
        const string upper = "ABCDEFGHJKLMNPQRSTUVWXYZ";
        const string lower = "abcdefghijkmnpqrstuvwxyz";
        const string digits = "23456789";
        const string symbols = "!@#$%^&*_-+=";
        const string all = upper + lower + digits + symbols;
        var chars = new char[12];
        chars[0] = upper[RandomNumberGenerator.GetInt32(upper.Length)];
        chars[1] = lower[RandomNumberGenerator.GetInt32(lower.Length)];
        chars[2] = digits[RandomNumberGenerator.GetInt32(digits.Length)];
        chars[3] = symbols[RandomNumberGenerator.GetInt32(symbols.Length)];
        for (int i = 4; i < chars.Length; i++) {
            chars[i] = all[RandomNumberGenerator.GetInt32(all.Length)];
        }
        // Fisher-Yates shuffle using CSPRNG
        for (int i = chars.Length - 1; i > 0; i--) {
            int j = RandomNumberGenerator.GetInt32(i + 1);
            (chars[i], chars[j]) = (chars[j], chars[i]);
        }
        // 口令会原样写进一次性 CSV，首字符不能是电子表格公式前缀（= + - @），否则 Excel 会把口令当公式
        if (symbols.Contains(chars[0])) {
            int k = Array.FindIndex(chars, ch => !symbols.Contains(ch));
            (chars[0], chars[k]) = (chars[k], chars[0]);
        }
        return new string(chars);
    }

    static string RandomPassword() => GenerateStrongPassword();

    static (int StartWeek, int EndWeek, int WeekType) SeedWeekPattern(int seq) => (seq % 10) switch {
        4 => (1, 16, 1), // 第 1-16 周 仅单周
        8 => (2, 16, 2), // 第 2-16 周 仅双周
        2 or 6 => (1, 16, 0), // 第 1-16 周 每周
        _ => (1, 18, 0)  // 第 1-18 周 每周
    };

    static void SeedSemesterAndCalendar(State state) {
        if (state.Meta.All(m => m.Key != "semester.name")) {
            // Compute sensible default semester start Monday relative to calibrated current date so today is an active teaching week!
            var today = CampusClock.Today;
            DateOnly startMonday;
            string semName;
            if (today.Month >= 8) {
                startMonday = State.AlignMonday(new DateOnly(today.Year, 9, 7));
                semName = $"{today.Year}-{today.Year + 1}学年第一学期";
            } else if (today.Month == 1) {
                startMonday = State.AlignMonday(new DateOnly(today.Year - 1, 9, 7));
                semName = $"{today.Year - 1}-{today.Year}学年第一学期";
            } else {
                startMonday = State.AlignMonday(new DateOnly(today.Year, 2, 23));
                semName = $"{today.Year - 1}-{today.Year}学年第二学期";
            }
            state.SetMeta("semester.name", semName);
            state.SetMeta("semester.startDate", startMonday.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture));
            state.SetMeta("semester.totalWeeks", "20");
            state.SetMeta("semester.examStartWeek", "19");
        }
        if (state.GetMeta("seed.calendarInitialized") != "1") {
            if (state.CalendarEvents.Count == 0) {
                var sm = state.SemesterStartMonday;
                if (sm.Month >= 8) {
                    state.CalendarEvents.Add(new(Guid.NewGuid(), "国庆节法定停课假期", new DateOnly(sm.Year, 10, 1), new DateOnly(sm.Year, 10, 7), "holiday"));
                    state.CalendarEvents.Add(new(Guid.NewGuid(), "元旦法定停课假期", new DateOnly(sm.Year + 1, 1, 1), new DateOnly(sm.Year + 1, 1, 3), "holiday"));
                    state.CalendarEvents.Add(new(Guid.NewGuid(), "期末集中考试周", sm.AddDays(18 * 7), sm.AddDays(20 * 7 - 1), "exam"));
                } else {
                    state.CalendarEvents.Add(new(Guid.NewGuid(), "劳动节法定停课假期", new DateOnly(sm.Year, 5, 1), new DateOnly(sm.Year, 5, 5), "holiday"));
                    state.CalendarEvents.Add(new(Guid.NewGuid(), "期末集中考试周", sm.AddDays(18 * 7), sm.AddDays(20 * 7 - 1), "exam"));
                }
            }
            state.SetMeta("seed.calendarInitialized", "1");
        }
    }

    static void Seed(State state) {
        var envPwd = Environment.GetEnvironmentVariable("CAMPUS_ADMIN_PASSWORD");
        var adminPwd = envPwd ?? RandomPassword();
        var teacher01Pwd = RandomPassword();
        var student01Pwd = RandomPassword();

        if (envPwd == null) {
            Console.WriteLine($"[首次初始化] 管理员 admin 初始密码：{adminPwd}（首次登录须修改密码）");
        } else {
            Console.WriteLine("[首次初始化] 管理员 admin 使用环境变量 CAMPUS_ADMIN_PASSWORD 指定的密码（首次登录须修改密码）");
        }
        Console.WriteLine($"[首次初始化] 演示教师 teacher01 初始密码：{teacher01Pwd}（首次登录须修改密码）");
        Console.WriteLine($"[首次初始化] 演示学生 student01 初始密码：{student01Pwd}（首次登录须修改密码）");

        state.Users.Add(Account.Create("admin", adminPwd, "admin", "系统管理员", "A001", "", "13700137000", mustChangePassword: 1));
        for (int idx = 0; idx < StandardTeachers.Length; idx++) {
            var t = StandardTeachers[idx];
            var pwd = idx == 0 ? teacher01Pwd : RandomPassword();
            state.Users.Add(Account.Create(t.Account, pwd, "teacher", t.RealName, t.Code, "", t.Phone, mustChangePassword: 1));
        }
        state.Users.Add(Account.Create("student01", student01Pwd, "student", "张三", "2023001", "cs2301", "13900139001", mustChangePassword: 1));

        state.EnsureBuiltinUnassignedDepartment();
        foreach (var sd in StandardDepartments) {
            state.Departments.Add(new Department(sd.Id, sd.Code, sd.Name, 1, sd.SortOrder));
        }
        state.Classes = StandardClasses
            .Select(c => new SchoolClass(
                c.Id,
                c.Name,
                c.Grade,
                "",
                c.DeptId,
                HeadTeacherId: c.Id == "cs2301" ? "teacher01" : "",
                Active: 1))
            .ToList();
        state.SetStaffDepartments("teacher01", ["dept-cs"]);
        state.SetMeta("migration.stage1OrgStatusApplied", "1");
        SeedSemesterAndCalendar(state);

        state.Announcements.Add(new(Guid.NewGuid(), "欢迎使用校园数字孪生管理系统", "系统已接入 NTP 标准授时与教学周校历引擎：支持按起止周与单双周查看周课表网格、智能找空教室及候补自动递补。", "admin", CampusClock.Now, 1, "admin"));
        state.Buildings = [.. CanonicalBuildings];

        var scheduledRooms = new List<Room>();
        foreach (var b in state.Buildings) {
            if (CampusRooms.Floors.ContainsKey(b.Id)) {
                var real = CampusRooms.All.Where(r => r.Building == b.Id).ToList();
                state.Rooms.AddRange(real);
                scheduledRooms.AddRange(real.Where(r => r.Kind == "教室"));
            } else if (b.Kind is "教学" or "文体") {
                for (int f = 1; f <= b.Floors; f++) {
                    for (int i = 1; i <= 6; i++) {
                        var n = $"{f}0{i}";
                        var room = new Room(b.Id + n, b.Id, f, n, 24 + 12 * (i % 4), i % 4 == 3 ? "研讨室" : "多媒体教室", i % 2 == 0 ? "投影仪、白板" : "白板");
                        state.Rooms.Add(room);
                        scheduledRooms.Add(room);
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

        CampusRooms.GenerateDemoCourses(state, scheduledRooms, SeedWeekPattern);
        state.SetMeta(CampusRooms.MigrationKey, "1");
        state.SetMeta(CampusRooms.NotebookLabsMigrationKey, "1");

        foreach (var acc in new[] { "admin", "teacher01", "student01" }) {
            state.TryNotifyUser(acc, "announce", "欢迎使用校园数字孪生管理系统", "NTP 标准授时、学期周次校历、周课表网格与空教室智能找房已全面启用。", "announcements");
        }
        state.SetMeta("seed.initialized", "1");
        state.SetMeta("seed.calendarInitialized", "1");
        state.TouchVersion(1);
    }

    static bool MigrateExistingData(State state) {
        bool changed = false;

        for (int i = 0; i < state.Users.Count; i++) {
            var u = state.Users[i];
            if (u.Verify("Pass12345")) {
                var rotated = RandomPassword();
                state.Users[i] = Account.Create(
                    u.Name, rotated, u.Role, u.RealName, u.Code, u.ClassId, u.Phone,
                    sessionVersion: u.SessionVersion + 1, mustChangePassword: 1, permissions: u.Permissions);
                Console.WriteLine($"[安全迁移] 已清除账号 {u.Name} 的历史弱口令，新临时密码：{rotated}（首次登录须修改密码）");
                changed = true;
            }
        }

        // Only backfill standard demo classes/teachers once before seed.initialized is recorded;
        // once initialized, admin-deleted classes/teachers will never resurrect on restart.
        // A legacy database that already has classes/teachers keeps the admin's edits: only fill empty sets (F-52).
        if (state.GetMeta("seed.initialized") != "1") {
            bool fillClasses = state.Classes.Count == 0;
            bool fillTeachers = !state.Users.Any(u => u.Role == "teacher");
            foreach (var sc in fillClasses ? StandardClasses : []) {
                if (!state.Classes.Any(c => string.Equals(c.Id, sc.Id, StringComparison.OrdinalIgnoreCase))) {
                    state.Classes.Add(new(sc.Id, sc.Name, sc.Grade, sc.Dept, sc.DeptId));
                    changed = true;
                }
            }

            foreach (var st in fillTeachers ? StandardTeachers : []) {
                if (state.FindUser(st.Account) == null) {
                    var code = state.Users.Any(u => string.Equals(u.Code, st.Code, StringComparison.OrdinalIgnoreCase))
                        ? $"{st.Code}_{st.Account}"
                        : st.Code;
                    state.Users.Add(Account.Create(st.Account, RandomPassword(), "teacher", st.RealName, code, "", st.Phone, mustChangePassword: 1));
                    changed = true;
                }
            }
            state.SetMeta("seed.initialized", "1");
            changed = true;
        }

        // One-time backfill of Announcement.AuthorId for legacy rows. Running it on every start would let a
        // later account with the same name inherit edit/delete rights over an orphaned announcement (F-55).
        bool backfillAuthors = state.GetMeta("migration.announcementAuthorIdBackfilled") != "1";
        if (backfillAuthors) {
            state.SetMeta("migration.announcementAuthorIdBackfilled", "1");
            changed = true;
        }
        for (int i = 0; backfillAuthors && i < state.Announcements.Count; i++) {
            var a = state.Announcements[i];
            if (!string.IsNullOrWhiteSpace(a.AuthorId)) continue;
            if (a.Author.EndsWith("（已注销）", StringComparison.Ordinal)) continue;
            var byAcc = state.FindUser(a.Author);
            if (byAcc != null) {
                state.Announcements[i] = a with { AuthorId = byAcc.Name };
                changed = true;
                continue;
            }
            var byReal = state.Users.Where(u => string.Equals(u.RealName, a.Author, StringComparison.OrdinalIgnoreCase)).ToList();
            if (byReal.Count == 1) {
                state.Announcements[i] = a with { AuthorId = byReal[0].Name };
                changed = true;
            }
        }

        // Standardize building names (A/B/C座教学楼, 一~五公寓), add 二公寓/四公寓 if missing, and remove non-building 白桥 (bridge)
        // 旧版遗留的白桥只清理一次：之后管理员若自建 id 为 bridge 的建筑，重启不再被误删
        if (state.GetMeta("migration.bridgeRemoved") != "1") {
            state.SetMeta("migration.bridgeRemoved", "1");
            changed = true;
            if (state.Buildings.Any(b => b.Id == "bridge")) {
                state.Waitlists.RemoveAll(w => w.Room.StartsWith("bridge", StringComparison.OrdinalIgnoreCase));
                state.Bookings.RemoveAll(bk => bk.Room.StartsWith("bridge", StringComparison.OrdinalIgnoreCase));
                state.Repairs.RemoveAll(rp => rp.Building == "bridge" || rp.Room.StartsWith("bridge", StringComparison.OrdinalIgnoreCase));
                state.Courses.RemoveAll(cr => cr.Room.StartsWith("bridge", StringComparison.OrdinalIgnoreCase));
                state.Rooms.RemoveAll(rm => rm.Building == "bridge");
                state.Buildings.RemoveAll(b => b.Id == "bridge");
            }
        }

        // Canonical buildings are added at most once per database; afterwards admin deletions and
        // coordinate edits are authoritative and must never be reverted on restart (F-67).
        bool canonicalApplied = state.GetMeta("migration.canonicalBuildingsApplied") == "1";
        if (!canonicalApplied) {
            state.SetMeta("migration.canonicalBuildingsApplied", "1");
            changed = true;
        }
        foreach (var canon in CanonicalBuildings) {
            var idx = state.Buildings.FindIndex(b => b.Id == canon.Id);
            if (idx < 0 && canonicalApplied) continue;
            if (idx < 0) {
                state.Buildings.Add(canon);
                if (canon.Floors > 1) {
                    for (int f = 1; f <= canon.Floors; f++) {
                        for (int rIdx = 1; rIdx <= 2; rIdx++) {
                            var rName = $"{f}0{rIdx}";
                            var rId = canon.Id + rName;
                            if (!state.Rooms.Any(rm => rm.Id == rId)) {
                                state.Rooms.Add(new(rId, canon.Id, f, rName, 20, "房间", "无"));
                            }
                        }
                    }
                }
                changed = true;
            } else if (!canonicalApplied) {
                // 旧名称改标准名也只在首次迁移时做一次，之后管理员改的名字始终以管理员为准
                var cur = state.Buildings[idx];
                var nextName = (LegacyBuildingRenames.TryGetValue(cur.Id, out var stdName) && LegacyOldBuildingNames.Contains(cur.Name))
                    ? stdName
                    : cur.Name;
                if (cur.Name != nextName) {
                    state.Buildings[idx] = cur with { Name = nextName };
                    changed = true;
                }
            }
        }

        if (CampusRooms.ApplyMigration(state, SeedWeekPattern)) {
            Console.WriteLine("[迁移] 已按实际门牌重建 A、B、C 座房间，并在新教室上重新生成演示课表");
            changed = true;
        }
        if (CampusRooms.ApplyNotebookLabsMigration(state)) {
            changed = true;
        }

        int beforeMeta = state.Meta.Count, beforeCal = state.CalendarEvents.Count;
        SeedSemesterAndCalendar(state);
        if (state.Meta.Count != beforeMeta || state.CalendarEvents.Count != beforeCal) {
            changed = true;
        }

        // Repair only genuinely malformed week bounds (never rewrite valid courses heuristically by course count)
        int maxWeeks = state.TotalWeeks;
        for (int i = 0; i < state.Courses.Count; i++) {
            var c = state.Courses[i];
            int sw = c.StartWeek < 1 ? 1 : c.StartWeek;
            int ew = c.EndWeek < sw ? Math.Max(sw, Math.Min(18, maxWeeks)) : c.EndWeek;
            int wt = c.WeekType is >= 0 and <= 2 ? c.WeekType : 0;
            if (sw != c.StartWeek || ew != c.EndWeek || wt != c.WeekType) {
                Console.Error.WriteLine($"[启动巡检修复] 课程 {c.Id}({c.Name}) 周次参数非法 ({c.StartWeek}-{c.EndWeek}, type={c.WeekType})，已修正为 ({sw}-{ew}, type={wt})");
                state.Courses[i] = c with { StartWeek = sw, EndWeek = ew, WeekType = wt };
                changed = true;
            }
        }

        if (MigrateStage1OrganizationAndStatus(state)) {
            changed = true;
        }

        // Non-destructive course integrity & week-aware (WeeksOverlap) audit: NEVER silently reassign teacher or class!
        var activeTeachers = state.Users.Where(u => u.Role == "teacher" && u.IsActive).ToList();
        var allUsersByName = state.Users.DistinctBy(u => u.Name, StringComparer.OrdinalIgnoreCase).ToDictionary(u => u.Name, StringComparer.OrdinalIgnoreCase);
        var classById = state.Classes.DistinctBy(cl => cl.Id, StringComparer.OrdinalIgnoreCase).ToDictionary(cl => cl.Id, StringComparer.OrdinalIgnoreCase);
        var roomIds = state.Rooms.Select(r => r.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var diagnostics = new List<string>();
        void ReportCaseDuplicates(string label, IEnumerable<string> keys) {
            foreach (var g in keys.GroupBy(k => k, StringComparer.OrdinalIgnoreCase).Where(g => g.Count() > 1)) {
                diagnostics.Add($"{label}主键仅大小写不同的重复记录：{string.Join(" / ", g)}（请人工合并）");
            }
        }
        ReportCaseDuplicates("账号", state.Users.Select(u => u.Name));
        ReportCaseDuplicates("班级", state.Classes.Select(c => c.Id));
        ReportCaseDuplicates("教室", state.Rooms.Select(r => r.Id));
        ReportCaseDuplicates("建筑", state.Buildings.Select(b => b.Id));
        ReportCaseDuplicates("课程", state.Courses.Select(c => c.Id));
        var seenCourses = new List<Course>();

        for (int i = 0; i < state.Courses.Count; i++) {
            var c = state.Courses[i];

            if (!roomIds.Contains(c.Room)) {
                diagnostics.Add($"课程 {c.Id}({c.Name}) 引用了不存在的教室 {c.Room}");
            }

            if (string.IsNullOrWhiteSpace(c.ClassId) || !classById.TryGetValue(c.ClassId, out var cls)) {
                diagnostics.Add($"课程 {c.Id}({c.Name}) 引用了无效班级「{c.ClassId}」");
            } else if (c.ClassId != cls.Id) {
                c = c with { ClassId = cls.Id };
                state.Courses[i] = c;
                changed = true;
            }

            if (string.IsNullOrWhiteSpace(c.TeacherId)) {
                diagnostics.Add($"课程 {c.Id}({c.Name}) 缺少任课教师账号 ID");
            } else if (!allUsersByName.TryGetValue(c.TeacherId, out var teaUser)) {
                diagnostics.Add($"课程 {c.Id}({c.Name}) 引用的任课教师账号「{c.TeacherId}」不存在");
            } else if (teaUser.Role != "teacher") {
                diagnostics.Add($"课程 {c.Id}({c.Name}) 的任课教师「{teaUser.RealName}({teaUser.Name})」当前角色为 {teaUser.Role}（非教师），需人工改派");
            } else {
                var display = string.IsNullOrWhiteSpace(teaUser.RealName) ? teaUser.Name : teaUser.RealName;
                if (c.TeacherId != teaUser.Name || c.Teacher != display) {
                    c = c with { TeacherId = teaUser.Name, Teacher = display };
                    state.Courses[i] = c;
                    changed = true;
                }
            }

            // Week-aware overlap check (respects StartWeek, EndWeek and odd/even WeekType)
            foreach (var prev in seenCourses) {
                if (prev.Day != c.Day || prev.Start >= c.End || prev.End <= c.Start) continue;
                if (!State.WeeksOverlap(prev.StartWeek, prev.EndWeek, prev.WeekType, c.StartWeek, c.EndWeek, c.WeekType)) continue;
                if (string.Equals(prev.Room, c.Room, StringComparison.OrdinalIgnoreCase)) {
                    diagnostics.Add($"教室时段冲突：{c.Id}({c.Name}) 与 {prev.Id}({prev.Name}) 在 {c.Room} 周次重叠");
                }
                if (!string.IsNullOrWhiteSpace(c.ClassId) && string.Equals(prev.ClassId, c.ClassId, StringComparison.OrdinalIgnoreCase)) {
                    diagnostics.Add($"班级时段冲突：{c.Id}({c.Name}) 与 {prev.Id}({prev.Name}) 班级 {c.ClassId} 周次重叠");
                }
                if (!string.IsNullOrWhiteSpace(c.TeacherId) && string.Equals(prev.TeacherId, c.TeacherId, StringComparison.OrdinalIgnoreCase)) {
                    diagnostics.Add($"教师时段冲突：{c.Id}({c.Name}) 与 {prev.Id}({prev.Name}) 教师 {c.TeacherId} 周次重叠");
                }
            }
            seenCourses.Add(c);
        }

        if (diagnostics.Count > 0) {
            foreach (var line in diagnostics.Take(30)) {
                Console.Error.WriteLine($"[启动巡检告警] {line}");
            }
            var summary = $"启动课表完整性巡检发现 {diagnostics.Count} 项异常（系统未自动改派，请管理员人工核查）：" + string.Join("；", diagnostics.Take(5));
            if (summary.Length > 280) summary = summary[..280] + "…";
            // Only notify when the findings change, so an unchanged problem does not spam admins on every restart.
            if (state.GetMeta("startup.courseDiagnostics") != summary) {
                state.SetMeta("startup.courseDiagnostics", summary);
                state.TryNotifyRole("admin", "system", $"启动课表巡检发现 {diagnostics.Count} 项异常", summary, "timetable");
                changed = true;
            }
        } else if (state.Meta.Any(m => m.Key == "startup.courseDiagnostics")) {
            state.Meta.RemoveAll(m => m.Key == "startup.courseDiagnostics");
            changed = true;
        }
        _ = activeTeachers;

        if (state.Notifications.Count == 0 && state.GetMeta("seed.notificationsSent") != "1") {
            state.SetMeta("seed.notificationsSent", "1");
            foreach (var acc in new[] { "admin", "teacher01", "student01" }) {
                state.TryNotifyUser(acc, "announce", "站内通知中心已开启", "预约审核、调课通知、候补释放提醒、报修进度与重要公告已统一接入右上角磨砂通知弹窗。", "announcements");
            }
            changed = true;
        }

        if (state.Meta.All(m => m.Key != "version")) {
            state.TouchVersion(1);
            changed = true;
        }

        return changed;
    }

    /// Stage 1 (§2.4 / C5): 院系建制归一化（Classes.DepartmentId 成为唯一院系事实来源，清空旧自由文本）、Role=disabled 迁为 Status=disabled 独立字段并清理冗余学生院系行。
    public static bool MigrateStage1OrganizationAndStatus(State state) {
        bool changed = false;
        int deptCountBefore = state.Departments.Count;
        state.EnsureBuiltinUnassignedDepartment();
        if (state.Departments.Count != deptCountBefore) changed = true;

        bool firstRun = state.GetMeta("migration.stage1OrgStatusApplied") != "1";
        if (firstRun) {
            foreach (var sd in StandardDepartments) {
                if (!state.Departments.Any(d => string.Equals(d.Code, sd.Code, StringComparison.OrdinalIgnoreCase)
                    || string.Equals(d.Id, sd.Id, StringComparison.OrdinalIgnoreCase))) {
                    state.Departments.Add(new Department(sd.Id, sd.Code, sd.Name, 1, sd.SortOrder));
                    changed = true;
                }
            }
        }

        // 规范化院系名索引：仅完全相同的标准名称/编码自动映射，疑似同院系绝不静默合并，统一落入 UNASSIGNED 待管理员核对
        var deptByNormName = state.Departments
            .Where(d => !d.IsUnassigned && d.Active == 1)
            .GroupBy(d => State.NormalizeDepartmentText(d.Name), StringComparer.OrdinalIgnoreCase)
            .ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);

        int matchedClasses = 0;
        var unmatchedClassNotes = new List<string>();
        for (int i = 0; i < state.Classes.Count; i++) {
            var cl = state.Classes[i];
            Department? resolved = !string.IsNullOrWhiteSpace(cl.DepartmentId)
                ? (state.FindDepartment(cl.DepartmentId) ?? state.FindDepartmentByCode(cl.DepartmentId))
                : null;
            if (resolved == null && !string.IsNullOrWhiteSpace(cl.Department)) {
                var normText = State.NormalizeDepartmentText(cl.Department);
                deptByNormName.TryGetValue(normText, out resolved);
                resolved ??= state.FindDepartmentByCode(normText);
                if (resolved == null) {
                    unmatchedClassNotes.Add($"{cl.Id}({cl.Name}:原文本=\"{cl.Department}\")");
                }
            }
            var targetDeptId = resolved?.Id ?? State.UnassignedDepartmentId;
            if (!resolved?.IsUnassigned == true) matchedClasses++;
            int nextActive = cl.Active == 0 ? 0 : 1;
            // 单一事实来源：迁移完成后清空 Classes.Department 旧自由文本，防止两处存储分叉
            if (!string.Equals(cl.DepartmentId, targetDeptId, StringComparison.Ordinal) || cl.Department.Length > 0 || cl.Active != nextActive) {
                state.Classes[i] = cl with {
                    Department = "",
                    DepartmentId = targetDeptId,
                    Active = nextActive
                };
                changed = true;
            }
        }

        // C5: 账号状态与角色解耦——将旧 Role="disabled" 迁移为 Status="disabled"，保留授课教师身份或置 student 并记入待核对名单
        var migratedDisabledNames = new List<string>();
        for (int i = 0; i < state.Users.Count; i++) {
            var u = state.Users[i];
            var nextRole = u.Role;
            var nextStatus = string.IsNullOrWhiteSpace(u.Status) ? "active" : u.Status.Trim().ToLowerInvariant();
            if (!State.ValidAccountStatuses.Contains(nextStatus)) nextStatus = "active";

            if (string.Equals(u.Role, "disabled", StringComparison.OrdinalIgnoreCase)) {
                bool hasTaughtCourses = state.Courses.Any(cr => string.Equals(cr.TeacherId, u.Name, StringComparison.OrdinalIgnoreCase))
                    || state.Classes.Any(cl => string.Equals(cl.HeadTeacherId, u.Name, StringComparison.OrdinalIgnoreCase));
                nextRole = hasTaughtCourses ? "teacher" : "student";
                nextStatus = "disabled";
                migratedDisabledNames.Add(u.Name);
            }
            var nextClassId = nextRole == "student" ? u.ClassId : "";
            if (u.Role != nextRole || u.Status != nextStatus || u.ClassId != nextClassId) {
                state.Users[i] = u with {
                    Role = nextRole,
                    Status = nextStatus,
                    ClassId = nextClassId
                };
                changed = true;
            }
            // 学生院系由 ClassId -> SchoolClass.DepartmentId 动态派生，清理任何非教职工的冗余关联行
            if (nextRole == "student" && state.ClearStaffDepartments(u.Name)) {
                changed = true;
            }
        }

        if (migratedDisabledNames.Count > 0) {
            var existingReview = (state.GetMeta("migration.stage1DisabledReview") ?? "")
                .Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                .ToHashSet(StringComparer.OrdinalIgnoreCase);
            foreach (var n in migratedDisabledNames) existingReview.Add(n);
            state.SetMeta("migration.stage1DisabledReview", string.Join(",", existingReview.OrderBy(x => x, StringComparer.OrdinalIgnoreCase)));
            changed = true;
        }

        if (firstRun) {
            state.SetMeta("migration.stage1OrgStatusApplied", "1");
            int unassignedCnt = state.Classes.Count(c => string.Equals(c.DepartmentId, State.UnassignedDepartmentId, StringComparison.OrdinalIgnoreCase));
            state.RecordAudit("system", "admin", "migration.stage1_org_status", "system", "stage1",
                $"完成 Stage 1 院系建制与账号状态解耦迁移：在用院系 {state.Departments.Count(d => !d.IsUnassigned)} 个，自动匹配班级 {matchedClasses} 个，未匹配归入 UNASSIGNED {unassignedCnt} 个{(unmatchedClassNotes.Count > 0 ? $"（{string.Join("；", unmatchedClassNotes.Take(5))}）" : "")}，迁移旧停用账号 {migratedDisabledNames.Count} 个");
            changed = true;
        }

        return changed;
    }

    static State LoadFrom(ICampusDatabase source) => new() {
        Departments = source.Rows<Department>("Departments"),
        Users = source.Rows<Account>("Users"),
        AccountDepartments = source.Rows<AccountDepartment>("AccountDepartments"),
        Buildings = source.Rows<Building>("Buildings"),
        Rooms = source.Rows<Room>("Rooms"),
        Courses = source.Rows<Course>("Courses"),
        Bookings = source.Rows<Booking>("Bookings"),
        Waitlists = source.Rows<WaitlistEntry>("Waitlists"),
        Repairs = source.Rows<Repair>("Repairs"),
        Classes = source.Rows<SchoolClass>("Classes"),
        Announcements = source.Rows<Announcement>("Announcements"),
        CalendarEvents = source.Rows<CalendarEvent>("CalendarEvents"),
        Notifications = source.Rows<NotificationItem>("Notifications"),
        EvacuationPlans = source.Rows<EvacuationPlan>("EvacuationPlans"),
        AuditLogs = source.Rows<AuditLogEntry>("AuditLogs"),
        SemesterArchives = source.Rows<SemesterArchive>("SemesterArchives"),
        ApiKeys = source.Rows<ApiKeyEntry>("ApiKeys"),
        Meta = source.Rows<MetaItem>("Meta")
    };

    State Load() => LoadFrom(db);

    static State Clone(State old) => new() {
        Departments = [.. old.Departments],
        Users = [.. old.Users],
        AccountDepartments = [.. old.AccountDepartments],
        Buildings = [.. old.Buildings],
        Rooms = [.. old.Rooms],
        Courses = [.. old.Courses],
        Bookings = [.. old.Bookings],
        Waitlists = [.. old.Waitlists],
        Repairs = [.. old.Repairs],
        Classes = [.. old.Classes],
        Announcements = [.. old.Announcements],
        CalendarEvents = [.. old.CalendarEvents],
        Notifications = [.. old.Notifications],
        EvacuationPlans = [.. old.EvacuationPlans],
        AuditLogs = [.. old.AuditLogs],
        SemesterArchives = [.. old.SemesterArchives],
        ApiKeys = [.. old.ApiKeys],
        Meta = [.. old.Meta]
    };

    void Save(State old, State current) {
        // Phase 1: Bottom-up deletions ONLY (never UPDATE retained rows during prune; case-insensitive for string PKs) (F-40)
        static object NormKey(object k) => k is string s ? s.ToUpperInvariant() : k;

        List<T> PruneDeleted<T, TKey>(string table, List<T> before, List<T> after, Func<T, TKey> keyOf)
            where T : notnull
            where TKey : notnull {
            if (before.Count == 0) return before;
            var keepKeys = new HashSet<object>(after.Select(x => NormKey(keyOf(x))));
            var toDelete = new List<object>();
            var remaining = new List<T>(before.Count);
            foreach (var row in before) {
                var rawKey = keyOf(row);
                if (keepKeys.Contains(NormKey(rawKey))) {
                    remaining.Add(row);
                } else {
                    toDelete.Add(rawKey);
                }
            }
            if (toDelete.Count == 0) return before;
            db.DeleteIds<T>(table, toDelete);
            return remaining;
        }

        var oldNotifs = PruneDeleted("Notifications", old.Notifications, current.Notifications, x => x.Id);
        var oldEvacs = PruneDeleted("EvacuationPlans", old.EvacuationPlans, current.EvacuationPlans, x => x.Id);
        var oldWaits = PruneDeleted("Waitlists", old.Waitlists, current.Waitlists, x => x.Id);
        var oldBooks = PruneDeleted("Bookings", old.Bookings, current.Bookings, x => x.Id);
        var oldRepairs = PruneDeleted("Repairs", old.Repairs, current.Repairs, x => x.Id);
        var oldCourses = PruneDeleted("Courses", old.Courses, current.Courses, x => x.Id);
        var oldAnns = PruneDeleted("Announcements", old.Announcements, current.Announcements, x => x.Id);
        var oldRooms = PruneDeleted("Rooms", old.Rooms, current.Rooms, x => x.Id);
        var oldAudits = PruneDeleted("AuditLogs", old.AuditLogs, current.AuditLogs, x => x.Id);
        var oldArchives = PruneDeleted("SemesterArchives", old.SemesterArchives, current.SemesterArchives, x => x.Id);
        var oldApiKeys = PruneDeleted("ApiKeys", old.ApiKeys, current.ApiKeys, x => x.Id);
        var oldAccDepts = PruneDeleted("AccountDepartments", old.AccountDepartments, current.AccountDepartments, x => x.Id);
        var oldUsers = PruneDeleted("Users", old.Users, current.Users, x => x.Name);
        var oldDepts = PruneDeleted("Departments", old.Departments, current.Departments, x => x.Id);

        // Phase 2: Top-down upserts & remaining syncs so parent foreign keys always exist before child inserts
        db.Sync("Departments", oldDepts, current.Departments);
        db.Sync("Users", oldUsers, current.Users);
        db.Sync("AccountDepartments", oldAccDepts, current.AccountDepartments);
        db.Sync("Classes", old.Classes, current.Classes);
        db.Sync("Buildings", old.Buildings, current.Buildings);
        db.Sync("Rooms", oldRooms, current.Rooms);
        db.Sync("Courses", oldCourses, current.Courses);
        db.Sync("Bookings", oldBooks, current.Bookings);
        db.Sync("Waitlists", oldWaits, current.Waitlists);
        db.Sync("Repairs", oldRepairs, current.Repairs);
        db.Sync("Announcements", oldAnns, current.Announcements);
        db.Sync("CalendarEvents", old.CalendarEvents, current.CalendarEvents);
        db.Sync("Notifications", oldNotifs, current.Notifications);
        db.Sync("EvacuationPlans", oldEvacs, current.EvacuationPlans);
        db.Sync("AuditLogs", oldAudits, current.AuditLogs);
        db.Sync("SemesterArchives", oldArchives, current.SemesterArchives);
        db.Sync("ApiKeys", oldApiKeys, current.ApiKeys);
        db.Sync("Meta", old.Meta, current.Meta);
    }

    // E4: WAL-safe atomic SQLite snapshot creation, listing, download resolution & transactional rollback
    public (string Name, long SizeBytes, DateTimeOffset Created) CreateSnapshot(string? rawLabel, string? keepName = null) {
        Check(db.SupportsFileSnapshot, "当前数据库模式（MySQL）请使用 mysqldump / 云数据库快照能力；SQLite 模式支持一键在线热快照");
        var cleanLabel = new string((rawLabel ?? "manual").Trim().ToLowerInvariant()
            .Select(ch => ch is (>= 'a' and <= 'z') or (>= '0' and <= '9') or '-' or '_' ? ch : '-')
            .ToArray()).Trim('-');
        if (cleanLabel.Length == 0) cleanLabel = "manual";
        if (cleanLabel.Length > 24) cleanLabel = cleanLabel[..24];
        var stamp = CampusClock.Now.ToString("yyyyMMdd-HHmmss-fff", CultureInfo.InvariantCulture);
        string fileName, fullPath;
        lock (gate) {
            Directory.CreateDirectory(snapshotsDir);
            // 同一毫秒同名也不能互相覆盖
            fileName = $"campus-{stamp}-{cleanLabel}.db";
            fullPath = Path.Combine(snapshotsDir, fileName);
            for (int n = 2; File.Exists(fullPath); n++) {
                fileName = $"campus-{stamp}-{cleanLabel}-{n}.db";
                fullPath = Path.Combine(snapshotsDir, fileName);
            }
            db.CreateSnapshot(fullPath);
            // 自动快照（pre-*）和手动快照各留最新 30 份：频繁导入不会把手动备份挤掉
            var existing = new DirectoryInfo(snapshotsDir).GetFiles("*.db").OrderByDescending(f => f.LastWriteTimeUtc).ToList();
            foreach (var group in existing.GroupBy(f => f.Name.Contains("-pre-", StringComparison.OrdinalIgnoreCase))) {
                foreach (var oldFile in group.Skip(30)) {
                    if (keepName != null && string.Equals(oldFile.Name, keepName, StringComparison.OrdinalIgnoreCase)) continue;
                    try { oldFile.Delete(); } catch { }
                }
            }
        }
        var info = new FileInfo(fullPath);
        return (fileName, info.Exists ? info.Length : 0, CampusClock.Now);
    }

    public string? TryCreateAutoSnapshot(string label) {
        if (!db.SupportsFileSnapshot) return null;
        try {
            return CreateSnapshot(label).Name;
        } catch (Exception ex) {
            Console.Error.WriteLine($"[自动快照警告] 创建 {label} 快照失败：{ex.Message}");
            return null;
        }
    }

    public object[] ListSnapshots() {
        if (!Directory.Exists(snapshotsDir)) return [];
        return new DirectoryInfo(snapshotsDir)
            .GetFiles("*.db")
            .OrderByDescending(f => f.LastWriteTimeUtc)
            .Take(60)
            .Select(f => (object)new {
                name = f.Name,
                sizeBytes = f.Length,
                createdAt = new DateTimeOffset(f.LastWriteTimeUtc, TimeSpan.Zero).ToOffset(CampusClock.ZoneOffset).ToString("O", CultureInfo.InvariantCulture)
            })
            .ToArray();
    }

    public string ResolveSnapshotPath(string rawName) {
        var name = (rawName ?? "").Trim();
        Check(name.Length is >= 5 and <= 120
            && name.EndsWith(".db", StringComparison.OrdinalIgnoreCase)
            && !name.Contains('/') && !name.Contains('\\') && !name.Contains("..")
            && name.All(ch => ch is (>= 'a' and <= 'z') or (>= 'A' and <= 'Z') or (>= '0' and <= '9') or '-' or '_' or '.'),
            "快照文件名非法");
        var fullPath = Path.GetFullPath(Path.Combine(snapshotsDir, name));
        var rootPath = Path.GetFullPath(snapshotsDir);
        Check(fullPath.StartsWith(rootPath + Path.DirectorySeparatorChar, StringComparison.Ordinal), "非法快照路径访问");
        Check(File.Exists(fullPath), $"快照文件不存在：{name}");
        return fullPath;
    }

    /// C15: 快照恢复安全域与审计日志保护——回滚业务数据时绝不回退当前账号密码哈希、停用状态、权限与会话版本，且绝不抹除中间审计日志。
    public static void ApplySnapshotSecurityDomain(State current, State restored, DateTimeOffset now) {
        var currentByKey = current.Users
            .DistinctBy(u => u.Name, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(u => u.Name, u => u, StringComparer.OrdinalIgnoreCase);
        var seenInRestored = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var restoredClassIds = restored.Classes.Select(c => c.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);

        for (int k = 0; k < restored.Users.Count; k++) {
            var u = restored.Users[k];
            seenInRestored.Add(u.Name);
            if (currentByKey.TryGetValue(u.Name, out var cur)) {
                restored.Users[k] = u with {
                    Role = cur.Role,
                    Salt = cur.Salt,
                    Hash = cur.Hash,
                    MustChangePassword = cur.MustChangePassword,
                    Permissions = cur.Permissions,
                    Status = cur.EffectiveStatus,
                    DisableReason = cur.DisableReason,
                    DisabledAt = cur.DisabledAt,
                    SessionVersion = Math.Max(u.SessionVersion, cur.SessionVersion) + 1
                };
                if (!cur.IsActive) {
                    restored.ReleaseDisabledUser(u.Name, now);
                }
            } else {
                // 快照后已被删除的账号：仅以停用且不可登录的占位保留，保留快照时的角色身份而非写成非法角色
                var (deadSalt, deadHash) = Account.ComputePasswordHash(GenerateStrongPassword());
                var preservedRole = State.ValidRoles.Contains(u.Role) ? u.Role : "student";
                restored.Users[k] = u with {
                    Role = preservedRole,
                    Permissions = "",
                    Salt = deadSalt,
                    Hash = deadHash,
                    MustChangePassword = 1,
                    Status = "disabled",
                    DisableReason = "快照创建后账号已被删除",
                    DisabledAt = now.ToString("O", CultureInfo.InvariantCulture),
                    SessionVersion = u.SessionVersion + 1
                };
                restored.ReleaseDisabledUser(u.Name, now);
            }
        }

        // 快照创建之后新开通的账号（包括新管理员）予以保留，并统一递增会话版本
        foreach (var cur in currentByKey.Values) {
            if (seenInRestored.Contains(cur.Name)) continue;
            var safeClassId = string.IsNullOrEmpty(cur.ClassId) || restoredClassIds.Contains(cur.ClassId) ? cur.ClassId : "";
            restored.Users.Add(cur with {
                ClassId = safeClassId,
                Status = cur.EffectiveStatus,
                SessionVersion = cur.SessionVersion + 1
            });
        }

        // 教职工院系归属安全范围沿用当前指派（仅保留目标快照中存在的院系 ID；学生院系由 ClassId -> DepartmentId 单一派生，不落此表）
        var restoredDeptIds = restored.Departments.Select(d => d.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var activeStaffSet = restored.Users
            .Where(u => u.Role != "student" && currentByKey.ContainsKey(u.Name))
            .Select(u => u.Name)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        restored.AccountDepartments = current.AccountDepartments
            .Where(ad => activeStaffSet.Contains(ad.AccountId) && restoredDeptIds.Contains(ad.DepartmentId))
            .ToList();

        // 学号/工号唯一索引保护：优先保留当前活跃账号的 Code，防止已删除旧账号与新账号同号冲突
        var usedCodes = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var priorityOrder = restored.Users
            .Select((u, idx) => (u, idx, rank: currentByKey.ContainsKey(u.Name) ? (u.IsActive ? 0 : 1) : 2))
            .OrderBy(x => x.rank)
            .ThenBy(x => x.idx)
            .ToList();
        foreach (var (u, idx, _) in priorityOrder) {
            var code = (u.Code ?? "").Trim();
            if (code.Length == 0 || usedCodes.Add(code)) continue;
            var suffix = "_snap_" + u.Name;
            var prefixMax = Math.Max(1, 64 - suffix.Length);
            var deduped = (code.Length > prefixMax ? code[..prefixMax] : code) + suffix;
            if (deduped.Length > 64) deduped = deduped[..64];
            for (int n = 2; !usedCodes.Add(deduped); n++) {
                var altSuffix = $"_{n}";
                var head = deduped.Length + altSuffix.Length > 64 ? deduped[..(64 - altSuffix.Length)] : deduped;
                deduped = head + altSuffix;
            }
            restored.Users[idx] = u with { Code = deduped };
        }

        Check(restored.Users.Any(u => u.Role == "admin" && u.IsActive), "快照校验失败：合并当前账号安全状态后缺少启用中的有效管理员账号，已中止回滚");

        // 开放同步密钥与非业务安全配置（LLM 密钥、最新客户端版本号）沿用当前状态
        restored.ApiKeys = [.. current.ApiKeys];
        static bool IsPreservedOpsMeta(string key) =>
            key is "ops.llmApiKeyEnc" or "ops.llmApiKeyCleared" or "ops.latestAppVersion";
        restored.Meta.RemoveAll(m => IsPreservedOpsMeta(m.Key));
        restored.Meta.AddRange(current.Meta.Where(m => IsPreservedOpsMeta(m.Key)));

        // 审计日志只增不抹：保留快照创建至回滚期间产生的全部审计记录
        restored.AuditLogs = current.AuditLogs
            .Concat(restored.AuditLogs)
            .DistinctBy(a => a.Id)
            .OrderBy(a => a.Created)
            .ToList();
    }

    public (string PreRestoreSnapshot, long Version) RestoreSnapshot(string name, string actor) {
        Check(db.SupportsFileSnapshot, "仅 SQLite 模式支持在线事务快照回滚");
        var snapPath = ResolveSnapshotPath(name);
        var safetySnap = CreateSnapshot("pre-restore", keepName: Path.GetFileName(snapPath)).Name;
        long nextVer = 0;
        lock (gate) {
#if !DB_MYSQL
            // 在临时副本上做结构升级和读取，快照文件本身保持原样
            var workPath = Path.Combine(Path.GetTempPath(), $"campus-restore-{Guid.NewGuid():N}.db");
            State restored;
            try {
                File.Copy(snapPath, workPath);
                using var snapDb = new SqliteDatabase(workPath);
                snapDb.EnsureSchema();
                restored = snapDb.Transaction(false, () => LoadFrom(snapDb));
            } finally {
                foreach (var p in new[] { workPath, workPath + "-wal", workPath + "-shm" }) {
                    try { File.Delete(p); } catch { }
                }
            }
            Check(restored.Users.Any(u => u.Role == "admin" && u.IsActive), "快照校验失败：目标快照缺少有效管理员账号，已中止回滚");
            // 旧版本快照要补齐与启动时相同的数据迁移，否则要等下次重启才生效
            MigrateExistingData(restored);
            db.Transaction(true, () => {
                var current = Load();
                ApplySnapshotSecurityDomain(current, restored, CampusClock.Now);
                restored.RecordAudit(actor, "admin", "backup.restore", "snapshot", name,
                    $"管理员从快照「{name}」执行事务级数据回滚（回滚前自动保护快照：{safetySnap}），保留当前账号安全域与审计日志并吊销全部用户会话");
                restored.TouchVersion(Math.Max(current.Version, restored.Version) + 1);
                Save(current, restored);
                nextVer = restored.Version;
                return true;
            });
#endif
        }
        return (safetySnap, nextVer);
    }

    public T Read<T>(Func<State, T> read) {
        lock (gate) return db.Transaction(false, () => read(Load()));
    }

    public Account? ReadUser(string? name) {
        if (string.IsNullOrWhiteSpace(name)) return null;
        var key = name.Trim();
        lock (gate) return db.Transaction(false, () =>
            db.Rows<Account>("Users").FirstOrDefault(u => string.Equals(u.Name, key, StringComparison.OrdinalIgnoreCase)));
    }

    // 同一请求内的鉴权、改密门禁和权限校验共用一次 Users 查询；写操作内部仍以事务内的 State 为准
    public Account? RequestUser(HttpContext ctx, string? name) {
        var key = "campus.user:" + (name ?? "").Trim().ToLowerInvariant();
        if (ctx.Items.TryGetValue(key, out var cached)) return cached as Account;
        var u = ReadUser(name);
        ctx.Items[key] = u;
        return u;
    }

    public IResult Change(Action<State> edit, bool bumpVersion = true) {
        lock (gate) return db.Transaction(true, () => {
            var old = Load();
            var next = Clone(old);
            edit(next);
            if (next.NoOp && next.UnversionedMutations == 0) {
                return Results.Ok(new { version = old.Version, updatedAt = old.UpdatedAt });
            }
            if (bumpVersion || (next.UnversionedMutations > 0 && next.Version == old.Version)) next.TouchVersion();
            Save(old, next);
            return Results.Ok(new { version = next.Version, updatedAt = next.UpdatedAt });
        });
    }

    public int SweepBackground(DateTimeOffset now) {
        lock (gate) return db.Transaction(true, () => {
            var old = Load();
            var next = Clone(old);
            int changes = next.SweepExpiredBookings(now);
            // 候补失效、暂缓递补通知不计入递补数，但同样是需要落库并让各端感知的变更
            if (changes > 0 || next.UnversionedMutations > 0) {
                next.TouchVersion();
                Save(old, next);
            }
            return changes;
        });
    }

    public static void Check(bool ok, string msg) {
        if (!ok) throw new InvalidDataException(msg);
    }

    public static void Text(string? v, int max = 300, string label = "字段") =>
        Check(!string.IsNullOrWhiteSpace(v) && v.Trim().Length <= max, $"{label}需为 1 至 {max} 字");

    public static bool HasLetterAndDigit(string? password) {
        if (string.IsNullOrEmpty(password)) return false;
        bool letter = false, digit = false;
        foreach (var ch in password) {
            if (ch is >= 'A' and <= 'Z' or >= 'a' and <= 'z') letter = true;
            else if (ch is >= '0' and <= '9') digit = true;
            if (letter && digit) return true;
        }
        return false;
    }

    public static void Password(string? password, string label = "密码") {
        var pwd = password ?? "";
        Check(pwd.Length is >= 1 and <= 128 && HasLetterAndDigit(pwd), $"{label}须同时包含英文字母和数字，且不超过 128 位");
    }

    public static bool IsPersonName(string? name) {
        var value = (name ?? "").Trim();
        if (value.Length is < 1 or > 64) return false;
        bool sawLetter = false;
        bool prevSpace = true;
        foreach (var ch in value) {
            if (ch == ' ') {
                if (prevSpace) return false;
                prevSpace = true;
                continue;
            }
            bool letter = ch is >= 'A' and <= 'Z' or >= 'a' and <= 'z' || ch is >= '\u4e00' and <= '\u9fff';
            if (!letter) return false;
            sawLetter = true;
            prevSpace = false;
        }
        return sawLetter && !prevSpace;
    }

    public static void PersonName(string? name, string label = "姓名") =>
        Check(IsPersonName(name), $"{label}只能使用中文或英文字母");

    public static bool IsMainlandMobile(string? phone) {
        var value = (phone ?? "").Trim();
        if (value.Length != 11 || value[0] != '1' || value[1] is < '3' or > '9') return false;
        for (int i = 2; i < value.Length; i++) {
            if (value[i] is < '0' or > '9') return false;
        }
        return true;
    }

    public static void Slot(int a, int b) =>
        Check(a >= 0 && b <= 1440 && a < b, "结束时间应晚于开始时间");
}

sealed class CampusKeyRepository : IXmlRepository {
    readonly string dir;
    public CampusKeyRepository(string dir) {
        this.dir = dir;
        Directory.CreateDirectory(dir);
        // StoreElement 中途崩溃留下的临时文件；过期密钥不删，旧的 LLM Key 密文可能仍依赖它解密
        foreach (var orphan in Directory.EnumerateFiles(dir, "key-*.tmp")) File.Delete(orphan);
        _ = GetAllElements();
    }
    public IReadOnlyCollection<XElement> GetAllElements() {
        var list = new List<XElement>();
        foreach (var path in Directory.EnumerateFiles(dir, "key-*")) {
            if (path.EndsWith(".tmp", StringComparison.Ordinal)) continue;
            try {
                list.Add(XElement.Load(path));
            } catch (System.Xml.XmlException ex) {
                throw new InvalidOperationException($"会话密钥文件已损坏：{path}。请从备份恢复该文件，或删除后重启（已登录会话与已保存的 LLM Key 会失效）。", ex);
            }
        }
        return list;
    }
    public void StoreElement(XElement element, string friendlyName) {
        var path = Path.Combine(dir, friendlyName.EndsWith(".xml", StringComparison.Ordinal) ? friendlyName : friendlyName + ".xml");
        var tmp = path + ".tmp";
        using (var s = File.Create(tmp)) element.Save(s);
        File.Move(tmp, path, true);
    }
}

/// 单文件发布包的工作目录不确定，Web 根与数据目录以显式配置或可执行文件所在目录为准。
static class RuntimePaths {
    /// 单文件包里程序集嵌在可执行文件中，旁边没有 Campus.dll；dotnet run / 普通发布则有。
    public static bool IsSingleFile(string baseDir) => !File.Exists(Path.Combine(baseDir, "Campus.dll"));

    public static string ResolveDataDirectory(string? configured, string baseDir) {
        if (!string.IsNullOrWhiteSpace(configured)) return Path.GetFullPath(configured);
        return IsSingleFile(baseDir) ? Path.GetFullPath(Path.Combine(baseDir, "data")) : Path.GetFullPath("data");
    }

    public static string ResolveWebRoot(string? configured, string contentRoot, string baseDir) {
        if (!string.IsNullOrWhiteSpace(configured)) return Path.GetFullPath(configured);
        var candidates = new[] {
            Path.GetFullPath(Path.Combine(contentRoot, NetworkConfig.FrontendBuildRelativePath)),
            Path.GetFullPath(Path.Combine(baseDir, NetworkConfig.FrontendBuildRelativePath))
        };
        return candidates.FirstOrDefault(p => File.Exists(Path.Combine(p, "index.html"))) ?? candidates[0];
    }
}

static class RepairPhoto {
    /// data URL 的声明类型、base64 编码和文件头魔数三者都要对得上。
    public static bool IsValid(string dataUrl) {
        string? kind = null;
        foreach (var k in new[] { "jpeg", "png", "webp" }) {
            if (dataUrl.StartsWith($"data:image/{k};base64,", StringComparison.OrdinalIgnoreCase)) { kind = k; break; }
        }
        if (kind == null) return false;
        var b64 = dataUrl[(dataUrl.IndexOf(',') + 1)..];
        var buf = new byte[b64.Length * 3 / 4 + 3];
        if (!Convert.TryFromBase64String(b64, buf, out var n) || n < 12) return false;
        var h = buf.AsSpan(0, n);
        return kind switch {
            "jpeg" => h[0] == 0xFF && h[1] == 0xD8 && h[2] == 0xFF,
            "png" => h[..8].SequenceEqual(new byte[] { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A }),
            _ => h[..4].SequenceEqual("RIFF"u8) && h[8..12].SequenceEqual("WEBP"u8),
        };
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
        var now = CampusClock.UtcNow;

        if (!string.IsNullOrWhiteSpace(replaceId)) {
            items.TryRemove(replaceId.Trim(), out _);
        }

        foreach (var kv in items) {
            if (kv.Value.Exp < now) items.TryRemove(kv.Key, out _);
        }

        // 上限按「客户端 + 用途」分开算：同一浏览器里登录和注册两个标签页互不挤掉对方的验证码
        var clientEntries = items
            .Where(kv => (string.IsNullOrEmpty(clientCookie)
                ? kv.Value.Ip == ip
                : kv.Value.ClientCookie == clientCookie)
                && string.Equals(kv.Value.Purpose, purpose, StringComparison.OrdinalIgnoreCase))
            .OrderBy(kv => kv.Value.Seq)
            .ToList();
        int overflow = clientEntries.Count - (MaxPerClientItems - 1);
        for (int i = 0; i < overflow; i++) {
            items.TryRemove(clientEntries[i].Key, out _);
        }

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
        var key = id.Trim();
        if (!items.TryGetValue(key, out var entry)) return false;
        if (entry.Exp < CampusClock.UtcNow) { items.TryRemove(key, out _); return false; }
        // 用途或归属对不上时不消费：别的标签页、别的客户端拿错 id 不该把它作废
        if (!string.Equals(entry.Purpose, expectedPurpose, StringComparison.OrdinalIgnoreCase)) return false;
        // CDN 后面同一客户端的出口 IP 会逐请求变化，手机切网也会变：有客户端 Cookie 时只按 Cookie 绑定
        if (!string.IsNullOrEmpty(entry.ClientCookie)) {
            if (entry.ClientCookie != clientCookie) return false;
        } else if (entry.Ip != ip) return false;
        if (!items.TryRemove(new KeyValuePair<string, Entry>(key, entry))) return false;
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

/// 教学周利用率的唯一公式：分析报表、CSV 与 AI 洞察共用，避免同一栋楼出现两个数字。
static class TeachingUtilization {
    /// 周一至周五的课程分钟数，单/双周课按半周计；调用方负责只传教学教室里的课。
    public static double WeeklyMinutes(IEnumerable<(int Day, int Start, int End, int WeekType)> courses) =>
        courses
            .Where(c => c.Day is >= 1 and <= 5)
            .Sum(c => Math.Max(0, c.End - c.Start) * (c.WeekType == 0 ? 1.0 : 0.5));

    public static double Pct(int teachingRooms, double weeklyMinutes) {
        if (teachingRooms == 0) return 0.0;
        double capacity = teachingRooms * 5 * 480.0;
        return Math.Round(Math.Min(100.0, weeklyMinutes / capacity * 100.0), 1);
    }
}

sealed record NavPoint(string Id, string Name, double X, double Z);
sealed record NavigationData(Dictionary<string, double[]> Entrances, NavPoint[] AssemblyPoints);

/// 导航与疏散用的地图数据（F-78）：建筑入口坐标与应急集结点。
/// 存在 Meta「map.navigation」（JSON，同 NavigationData 结构），可随备份/恢复迁移；缺失或不合法时回退到内置默认值，
/// 前后端都以这里为准，前端不再写死。坐标必须落在步行网格范围内，否则整份数据视为不合法。
static class CampusNavigationData {
    public const string MetaKey = "map.navigation";
    const double MinX = -396, MaxX = -396 + 176 * 4, MinZ = -336, MaxZ = -336 + 216 * 4;

    public static readonly NavigationData Default = new(
        new Dictionary<string, double[]> {
            ["main"] = [-20, -180], ["east"] = [88, -184], ["west"] = [-92, -244],
            ["arts"] = [108, 224], ["dining"] = [164, 276], ["home"] = [-68, 152],
            ["dorm2"] = [28, 176], ["home3"] = [-48, 352], ["dorm4"] = [20, 364],
            ["home5"] = [28, 416], ["cafe"] = [-144, 312], ["track"] = [-256, -308],
            ["courts"] = [184, 480],
        },
        [
            new("track", "西侧田径场集结点", -256, -308),
            new("courts", "南侧篮球场集结点", 184, 480),
            new("north_plaza", "北大门广场集结点", 4, -290),
        ]);

    static readonly JsonSerializerOptions Json = new() { PropertyNameCaseInsensitive = true };

    public static NavigationData For(State s) => Parse(s.GetMeta(MetaKey)) ?? Default;

    public static NavigationData? Parse(string? raw) {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        try {
            var d = JsonSerializer.Deserialize<NavigationData>(raw, Json);
            if (d?.Entrances == null || d.AssemblyPoints == null || d.AssemblyPoints.Length == 0) return null;
            if (d.Entrances.Any(e => e.Key.Length is 0 or > 64 || e.Value is not { Length: 2 } || !InGrid(e.Value[0], e.Value[1]))) return null;
            if (d.AssemblyPoints.Any(p => p is null || p.Id is not { Length: > 0 and <= 64 } || p.Name is not { Length: > 0 and <= 40 } || !InGrid(p.X, p.Z))) return null;
            if (d.AssemblyPoints.Select(p => p.Id).Distinct().Count() != d.AssemblyPoints.Length) return null;
            return d;
        } catch (JsonException) {
            return null;
        }
    }

    static bool InGrid(double x, double z) =>
        double.IsFinite(x) && double.IsFinite(z) && x >= MinX && x <= MaxX && z >= MinZ && z <= MaxZ;
}
