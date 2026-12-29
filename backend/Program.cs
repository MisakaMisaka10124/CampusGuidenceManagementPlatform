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
        var sidClaim = c.Principal?.FindFirst("sid")?.Value;
        if (string.IsNullOrEmpty(name) || string.IsNullOrEmpty(svClaim)) {
            c.RejectPrincipal();
            return Task.CompletedTask;
        }
        var (u, valid, effectiveSid, needsRenew) = db.ValidateRequestSession(c.HttpContext, name, svClaim, sidClaim);
        if (u == null || !valid) {
            c.RejectPrincipal();
            return Task.CompletedTask;
        }
        if (needsRenew || c.Principal?.IsInRole(u.Role) != true || c.Principal?.FindFirst("sid")?.Value != effectiveSid) {
            c.ReplacePrincipal(AuthHelper.BuildPrincipal(u, effectiveSid));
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
    var cname = ctx.User.Identity?.Name;
    var pair = store.Read(s => {
        var u = s.FindUser(cname);
        return (User: u, Allowed: s.HasPermission(u, requiredPerm, "any", ""));
    });
    caller = pair.User;
    return pair.Allowed;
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
    } catch (ForbiddenAccessException e) {
        if (!c.Response.HasStarted) {
            c.Response.StatusCode = 403;
            await c.Response.WriteAsJsonAsync(new { error = e.Message });
        }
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
    if (c.Request.Path.StartsWithSegments(ApiRoutes.Prefix) && c.User.Identity?.IsAuthenticated == true) {
        var reqUser = db.RequestUser(c, c.User.Identity.Name);
        if (reqUser != null && reqUser.EffectiveStatus == "pending"
            && !ApiRoutes.PendingAccountExempt.Any(p => c.Request.Path.Equals(p, StringComparison.OrdinalIgnoreCase))) {
            c.Response.StatusCode = 403;
            await c.Response.WriteAsJsonAsync(new {
                error = "当前账号注册申请正在等待身份核验审核，审核通过前仅可查看审核状态",
                accountStatus = "pending"
            });
            return;
        }
        if (reqUser?.MustChangePassword == 1
            && !ApiRoutes.PasswordGateExempt.Any(p => c.Request.Path.Equals(p, StringComparison.OrdinalIgnoreCase))) {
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

// Lightweight session verification endpoint for Web & Mobile persistent login bootstrap (F-41) + App startup status & version push (§1) + Multi-device session list (C3)
app.MapGet(ApiRoutes.Session, async (HttpContext c) => {
    bool hadCookie = c.Request.Cookies.ContainsKey("campus.session");
    var currentSid = c.User.FindFirst("sid")?.Value ?? "";
    var (latestVersion, u, activeSessions) = db.Read(s => {
        var now = CampusClock.Now;
        var user = c.User.Identity?.IsAuthenticated == true ? s.FindUser(c.User.Identity.Name) : null;
        var sessions = user != null && (user.IsActive || user.EffectiveStatus == "pending")
            ? s.FormatActiveSessionsForView(user.Name, currentSid, now)
            : [];
        return (s.LatestAppVersion, user, sessions);
    });
    if (u != null && (u.IsActive || u.EffectiveStatus == "pending")) {
        return Results.Ok(new {
            authenticated = true,
            expired = false,
            user = u.Name,
            role = u.Role,
            realName = u.RealName,
            accountStatus = u.EffectiveStatus,
            disableReasonCategory = "",
            mustChangePassword = u.IsActive && u.MustChangePassword == 1,
            sessionDays = AuthHelper.SessionDaysForRole(u.Role),
            currentSessionId = currentSid,
            sessions = activeSessions,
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
            currentSessionId = "",
            sessions = Array.Empty<object>(),
            latestAppVersion = latestVersion
        });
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
        currentSessionId = "",
        sessions = Array.Empty<object>(),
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
    var effStatus = u.EffectiveStatus;
    if (!u.IsActive && effStatus != "pending") {
        var errText = effStatus switch {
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
    // C2 + C4: 校验初始/重置临时激活凭证是否已过期
    if (u.MustChangePassword == 1) {
        bool credExpired = db.Read(s => s.IsActiveCredentialExpired(u.Name, CampusClock.Now));
        if (credExpired) {
            db.Change(s => {
                s.RecordAudit(u.Name, u.Role, "auth.login_expired_credential", "user", u.Name,
                    $"拒绝使用已过期的初始或临时激活凭证登录账号「{u.Name}」");
            }, bumpVersion: false);
            return Results.Json(new {
                error = "初始或临时激活密码已超过有效期，请联系管理员重新发放激活凭证",
                credentialExpired = true
            }, statusCode: 403);
        }
    }
    RateGuard.Release(accRate);
    var sid = db.IssueLoginSession(u, c);
    await AuthHelper.SignIn(c, u, sid);
    return Results.Ok(new {
        mustChangePassword = u.IsActive && u.MustChangePassword == 1,
        accountStatus = effStatus,
        sessionId = sid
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
    var code = (f.Code ?? "").Trim();
    Store.Check(code.Length is >= 2 and <= 64, "请填写 2 至 64 位有效学号");
    Store.StrongPassword(pwd, "student", userName, code, "登录密码");
    Store.PersonName(f.RealName, "真实姓名");
    var cleanRealName = f.RealName.Trim();
    var phone = (f.Phone ?? "").Trim();
    Store.Check(Store.IsMainlandMobile(phone), "请填写有效的大陆手机号");
    // 字段先校验，填错时不浪费验证码
    var cid = AuthHelper.ReadClientCookie(c);
    if (!CaptchaBank.VerifyAndConsume(f.CaptchaId, f.CaptchaCode, ip, cid, "register")) {
        return Results.Json(new { error = "图形验证码错误、已过期或用途不匹配，请刷新重试" }, statusCode: 400);
    }

    var baseAccount = Account.Create(userName, pwd, "student", cleanRealName, "", "", phone, status: "pending");
    Account? registered = null;
    bool autoVerified = false;
    bool isDispute = false;
    string finalClassId = "";

    db.Change(s => {
        var now = CampusClock.Now;
        Store.Check(s.FindUser(userName) == null, "该登录账号名称已被注册");
        var declaredCls = s.ResolveClassStrict((f.ClassId ?? "").Trim(), revealCandidates: false);
        Store.Check(declaredCls != null && declaredCls.Active == 1, "请选择有效的所属班级");

        var claimingAccount = s.FindAccountClaimingCode(code);
        isDispute = !string.IsNullOrEmpty(claimingAccount);
        var roster = s.StudentRosters.FirstOrDefault(r => string.Equals(r.Code, code, StringComparison.OrdinalIgnoreCase));
        bool rosterMatch = !isDispute
            && roster != null
            && string.Equals(roster.RealName.Trim(), cleanRealName, StringComparison.OrdinalIgnoreCase);

        if (rosterMatch) {
            var rosterCls = s.ResolveClass(roster!.ClassId) ?? declaredCls!;
            Store.Check(rosterCls.Active == 1, "学籍名单关联的班级已停用，请联系管理员核查");
            finalClassId = rosterCls.Id;
            var activeAcc = baseAccount with {
                Code = roster.Code,
                ClassId = rosterCls.Id,
                Status = "active"
            };
            s.Users.Add(activeAcc);
            s.ClearStaffDepartments(activeAcc.Name);
            s.SyncPresetPermissionGrants(activeAcc, now);
            s.RegistrationReviews.RemoveAll(r => string.Equals(r.AccountId, activeAcc.Name, StringComparison.OrdinalIgnoreCase));
            s.RegistrationReviews.Add(new RegistrationReview(
                activeAcc.Name,
                roster.Code,
                rosterCls.Id,
                "self_roster_auto",
                0,
                "",
                "approved",
                "system:roster",
                now.ToString("O", CultureInfo.InvariantCulture),
                "学籍名单（学号+姓名）完全匹配自动核验开通",
                now));
            var classCourseCount = s.Courses.Count(x => string.Equals(x.ClassId, rosterCls.Id, StringComparison.OrdinalIgnoreCase));
            s.TryNotifyUser(activeAcc.Name, "system", "学籍自动核验通过，欢迎加入校园管理系统",
                $"您的学号与姓名已匹配官方学籍名单，账号已自动开通并绑定 {rosterCls.Name}（共分发 {classCourseCount} 门课程）。",
                "timetable", rosterCls.Id);
            s.RecordAudit(activeAcc.Name, "student", "user.register_auto_verified", "user", activeAcc.Name,
                $"学生自助注册命中官方学籍名单自动开通：「{activeAcc.RealName}({activeAcc.Name})」，学号 {roster.Code}，班级 {rosterCls.Name}");
            registered = activeAcc;
            autoVerified = true;
            return;
        }

        // 未命中名单或学号已被占用：以 Status=pending 落库（正式 Code/ClassId 保持空值防唯一键冲突，原持有人不受任何影响），进入人工审核/申诉队列
        finalClassId = declaredCls!.Id;
        s.Users.Add(baseAccount);
        s.ClearStaffDepartments(baseAccount.Name);
        var rev = new RegistrationReview(
            baseAccount.Name,
            code,
            declaredCls.Id,
            "self",
            isDispute ? 1 : 0,
            claimingAccount,
            "pending",
            "",
            "",
            "",
            now);
        s.RegistrationReviews.RemoveAll(r => string.Equals(r.AccountId, baseAccount.Name, StringComparison.OrdinalIgnoreCase));
        s.RegistrationReviews.Add(rev);
        s.NotifyRegistrationReviewers(baseAccount, rev, declaredCls, now);
        s.RecordAudit(baseAccount.Name, "student", isDispute ? "user.register_dispute" : "user.register_pending", "user", baseAccount.Name,
            $"学生自助注册提交待核验申请：「{baseAccount.RealName}({baseAccount.Name})」，申报学号 {code}，申报班级 {declaredCls.Name}{(isDispute ? $"（学号已被 {claimingAccount} 占用，转入申诉核验）" : "")}");
        registered = baseAccount;
    });

    var regSid = db.IssueLoginSession(registered!, c);
    await AuthHelper.SignIn(c, registered!, regSid);
    return Results.Ok(new {
        ok = true,
        accountStatus = registered!.EffectiveStatus,
        autoVerified,
        isDispute,
        classId = finalClassId,
        message = autoVerified
            ? "学籍名单自动核验通过，学生账户已开通"
            : isDispute
                ? "检测到该学号已被认领，您的申请已进入学号申诉人工核验队列，原账号不受影响"
                : "注册申请已提交，待所属院系或管理员身份核验通过后即可使用完整功能"
    });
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
    if (f.ConfirmPassword != null) {
        Store.Check(newPwd == f.ConfirmPassword, "两次输入的新密码不一致，请重新核对");
    }
    Store.Check(newPwd != oldPwd, "新密码不能与原密码相同");

    var current = db.Read(s => s.FindUser(userName));
    Store.Check(current != null && current.IsActive, "账号不存在或未处于启用状态");
    Store.StrongPassword(newPwd, current!.Role, current.Name, current.Code, "新密码");
    Store.Check(current.Verify(oldPwd), "原密码不正确");

    var (newSalt, newHash) = Account.ComputePasswordHash(newPwd);
    var deviceLabel = AuthHelper.DescribeDevice(c);

    Account? updated = null;
    string nextSid = "";
    db.Change(s => {
        var now = CampusClock.Now;
        var i = s.Users.FindIndex(u => string.Equals(u.Name, current.Name, StringComparison.OrdinalIgnoreCase));
        Store.Check(i >= 0, "账号不存在");
        var latest = s.Users[i];
        Store.Check(latest.IsActive, "账号已被管理员停用，无法修改密码");
        Store.Check(latest.Verify(oldPwd), "原密码校验已失效，请重新确认");
        bool wasActivation = latest.MustChangePassword == 1;
        updated = latest with {
            Salt = newSalt,
            Hash = newHash,
            MustChangePassword = 0,
            SessionVersion = latest.SessionVersion + 1
        };
        s.Users[i] = updated;
        s.MarkCredentialActivated(updated.Name, now);
        s.RevokeAccountSessions(updated.Name, now);
        nextSid = s.CreateSessionRecord(updated, deviceLabel, ip, now).Id;
        s.RecordAudit(updated.Name, updated.Role, wasActivation ? "auth.credential_activate" : "auth.password_change", "user", updated.Name,
            wasActivation ? $"账号「{updated.Name}」完成首次登录改密激活并吊销旧会话" : $"账号「{updated.Name}」修改登录密码并使其他设备全部下线");
    });

    await AuthHelper.SignIn(c, updated!, nextSid);
    return Results.Ok(new { ok = true, sessionId = nextSid });
}).RequireAuthorization();

app.MapPost(ApiRoutes.Profile, (ProfileInput f, HttpContext c) => {
    object? customResp = null;
    db.Change(s => {
        var now = CampusClock.Now;
        var i = s.Users.FindIndex(u => string.Equals(u.Name, c.User.Identity?.Name, StringComparison.OrdinalIgnoreCase));
        Store.Check(i >= 0, "账号不存在");
        var cur = s.Users[i];
        Store.Check(cur.IsActive, "当前账号未启用，无法修改资料");
        var phone = f.Phone == null ? cur.Phone : f.Phone.Trim();
        Store.Check(phone.Length == 0 || Store.IsMainlandMobile(phone), "请填写有效的大陆手机号");
        var real = string.IsNullOrWhiteSpace(f.RealName) ? cur.RealName : f.RealName.Trim();
        Store.PersonName(real, "姓名");

        bool phoneChanged = !string.Equals(phone, cur.Phone, StringComparison.Ordinal);
        bool nameChanged = !string.Equals(real, cur.RealName, StringComparison.Ordinal);
        if (!phoneChanged && !nameChanged) {
            s.NoOp = true;
            return;
        }

        // C7: 修改手机号（无短信网关时降级为当前登录密码核验）或提交改名申请须核验当前密码
        if (phoneChanged) {
            Store.Check(!string.IsNullOrEmpty(f.CurrentPassword) && cur.Verify(f.CurrentPassword),
                "修改绑定手机号须输入当前登录密码进行身份核验");
            var oldPhone = cur.Phone;
            cur = cur with { Phone = phone };
            s.Users[i] = cur;
            s.RecordAudit(cur.Name, cur.Role, "user.phone_change", "user", cur.Name,
                $"本人经密码核验更新绑定手机号（{(string.IsNullOrEmpty(oldPhone) ? "空" : "已脱敏")} -> 已更新）");
        }

        if (nameChanged) {
            if (s.RequireNameChangeReview && cur.Role != "admin") {
                var reason = (f.Reason ?? "").Trim();
                Store.Check(reason.Length <= 200, "改名说明不能超过 200 字");
                for (int k = 0; k < s.ProfileChangeRequests.Count; k++) {
                    var oldReq = s.ProfileChangeRequests[k];
                    if (string.Equals(oldReq.AccountId, cur.Name, StringComparison.OrdinalIgnoreCase) && oldReq.Status == "pending") {
                        s.ProfileChangeRequests[k] = oldReq with {
                            Status = "cancelled",
                            ReviewedBy = cur.Name,
                            ReviewedAt = now.ToString("O", CultureInfo.InvariantCulture),
                            ReviewNote = "本人提交新改名申请覆盖"
                        };
                    }
                }
                var req = new ProfileChangeRequest(
                    Guid.NewGuid(),
                    cur.Name,
                    real,
                    reason,
                    "pending",
                    "",
                    "",
                    "",
                    now);
                s.ProfileChangeRequests.Add(req);

                if (cur.Role == "student" && !string.IsNullOrEmpty(cur.ClassId)) {
                    var cls = s.Classes.FirstOrDefault(cl => string.Equals(cl.Id, cur.ClassId, StringComparison.OrdinalIgnoreCase));
                    if (cls != null && !string.IsNullOrEmpty(cls.HeadTeacherId)) {
                        s.TryNotifyUser(cls.HeadTeacherId, "system", "本班学生改名申请待确认",
                            $"学生「{cur.RealName}（{cur.Code}）」申请将姓名更正为「{real}」{(reason.Length > 0 ? $"（说明：{reason}）" : "")}，可在工作台或我的班级中确认。",
                            "timetable", cls.Id);
                    }
                }
                var scopedReviewers = s.Users.Where(u =>
                    u.IsActive
                    && !string.Equals(u.Name, cur.Name, StringComparison.OrdinalIgnoreCase)
                    && s.CanManageTargetAccount(u, cur, "account:review", now)).ToList();
                foreach (var revUser in scopedReviewers) {
                    s.TryNotifyUser(revUser.Name, "system", "账号姓名变更申请待审核",
                        $"用户「{cur.RealName}（{cur.Name}）」申请将真实姓名更正为「{real}」，请前往管理工作台审核。",
                        "workbench", req.Id.ToString());
                }
                s.RecordAudit(cur.Name, cur.Role, "user.name_change_request", "user", cur.Name,
                    $"提交真实姓名变更审核申请：「{cur.RealName}」 -> 「{real}」{(reason.Length > 0 ? $"（说明：{reason}）" : "")}");
                customResp = new {
                    ok = true,
                    pendingNameReview = true,
                    requestId = req.Id,
                    requestedRealName = real,
                    phoneUpdated = phoneChanged,
                    message = phoneChanged
                        ? $"手机号已更新；姓名更正为「{real}」已提交审核，审核通过后生效"
                        : $"姓名更正申请（「{cur.RealName}」→「{real}」）已提交审核，审核通过后自动生效"
                };
                return;
            }

            var prevReal = cur.RealName;
            cur = cur with { RealName = real };
            s.Users[i] = cur;
            s.ApplyUserRealNameProjection(cur.Name, real);
            s.RecordAudit(cur.Name, cur.Role, "user.name_change", "user", cur.Name,
                $"更新真实姓名：「{prevReal}」 -> 「{real}」",
                $"{{\"realName\":\"{prevReal}\"}}",
                $"{{\"realName\":\"{real}\"}}");
        }
    });
    return customResp != null ? Results.Ok(customResp) : Results.Ok(new { ok = true });
}).RequireAuthorization();

app.MapPost(ApiRoutes.Logout, async (HttpContext c) => {
    LogoutInput? input = null;
    if (c.Request.ContentLength is > 0) {
        try {
            input = await c.Request.ReadFromJsonAsync<LogoutInput>();
        } catch {
            input = null;
        }
    }
    var name = c.User.Identity?.Name;
    var currentSid = c.User.FindFirst("sid")?.Value ?? "";
    var targetSid = (input?.SessionId ?? "").Trim();
    bool allDevices = input?.AllDevices == true;

    // C3: 单独踢出某台在线设备（若踢出的不是当前本机会话，当前设备保持登录不受影响）
    if (!string.IsNullOrEmpty(name) && !string.IsNullOrEmpty(targetSid) && !allDevices) {
        bool found = false;
        db.Change(s => {
            found = s.RevokeSingleSession(name, targetSid, CampusClock.Now);
            if (found) {
                s.RecordAudit(name, s.FindUser(name)?.Role ?? "user", "auth.session_revoke", "session", targetSid,
                    $"吊销指定终端会话 {targetSid}");
            } else {
                s.NoOp = true;
            }
        }, bumpVersion: false);
        Store.Check(found, "目标设备会话不存在或无权吊销");
        bool revokedCurrent = !string.IsNullOrEmpty(currentSid) && string.Equals(targetSid, currentSid, StringComparison.OrdinalIgnoreCase);
        if (revokedCurrent) {
            await c.SignOutAsync("campus");
        }
        return Results.Ok(new { ok = true, signedOutCurrent = revokedCurrent, revokedSessionId = targetSid });
    }

    if (!string.IsNullOrEmpty(name)) {
        db.Change(s => {
            var now = CampusClock.Now;
            var i = s.Users.FindIndex(u => string.Equals(u.Name, name, StringComparison.OrdinalIgnoreCase));
            if (allDevices || string.IsNullOrEmpty(currentSid)) {
                if (i >= 0) s.Users[i] = s.Users[i] with { SessionVersion = s.Users[i].SessionVersion + 1 };
                s.RevokeAccountSessions(name, now);
                if (allDevices && i >= 0) {
                    s.RecordAudit(name, s.Users[i].Role, "auth.logout_all_devices", "user", name, "用户执行「退出全部登录设备」吊销所有终端会话");
                }
            } else {
                s.RevokeSingleSession(name, currentSid, now);
            }
        }, bumpVersion: false);
    }
    await c.SignOutAsync("campus");
    return Results.Ok(new { ok = true, signedOutCurrent = true, allDevices });
});

app.MapGet(ApiRoutes.State, (HttpContext c) => db.Read(s => {
    var now = CampusClock.Now;
    var today = DateOnly.FromDateTime(now.DateTime);
    var u = s.FindUser(c.User.Identity?.Name);
    var isSigned = u != null && u.IsActive;
    var isPendingSigned = u != null && u.EffectiveStatus == "pending";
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
            // C22: 访客严格不返回教师标识与真实姓名，防止通过公开课表重构教师个人日程
            TeacherId = isSigned ? x.TeacherId : "",
            Teacher = isSigned ? baseName : "",
            teacherDisabled = isSigned && tDisabled,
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

    bool canManageRepairs = isSigned && s.HasPermission(u, "repair:manage", "any", "", now);
    bool canRunEvac = isSigned && s.HasPermission(u, "evac:run", "any", "", now);
    bool canReviewAccounts = isSigned && s.HasPermission(u, "account:review", "any", "", now);
    bool canImportAccounts = isSigned && s.HasPermission(u, "account:import", "any", "", now);
    bool canManageAccounts = isSigned && (s.HasPermission(u, "account:manage", "any", "", now) || s.HasPermission(u, "permission:grant", "any", "", now) || canReviewAccounts);
    bool hasGlobalAccountManage = isSigned && (s.HasPermission(u, "account:manage", "global", "", now) || s.HasPermission(u, "permission:grant", "global", "", now) || s.HasPermission(u, "account:review", "global", "", now));
    var effectivePerms = isSigned ? s.EffectivePermissionSummary(u!, now) : Array.Empty<string>();

    // A13 + §8.3 + A11: analytics:read 只给聚合统计，绝不泄漏他人预约明细与用途；审核人仅见职责范围内预约与本人预约
    var roomById = s.Rooms.DistinctBy(r => r.Id, StringComparer.OrdinalIgnoreCase).ToDictionary(r => r.Id, StringComparer.OrdinalIgnoreCase);
    var bookingsView = isSigned
        ? s.Bookings
            .Where(b => s.CanViewBookingDetail(u, b, now))
            .Select(b => {
                var effStatus = s.EffectiveBookingStatus(b, now);
                var rm = roomById.GetValueOrDefault(b.Room);
                var mode = rm != null ? s.EffectiveRoomBookingMode(rm) : "";
                var isMine = string.Equals(b.Owner, u!.Name, StringComparison.OrdinalIgnoreCase);
                var slotStart = State.SlotTimestamp(b.Date, b.Start);
                var slotEnd = State.SlotTimestamp(b.Date, b.End);
                var minutesToStart = (int)Math.Round((slotStart - now).TotalMinutes);
                var expiresAt = effStatus is "待审核" or "需补充说明"
                    ? s.ComputePendingBookingDeadline(b).ToString("O", CultureInfo.InvariantCulture)
                    : "";
                usersByKey.TryGetValue(b.Owner, out var ownerAcc);
                var ownerCls = ownerAcc != null && !string.IsNullOrEmpty(ownerAcc.ClassId) ? s.ResolveClass(ownerAcc.ClassId) : null;
                var ownerDept = ownerCls != null
                    ? s.ClassDepartmentName(ownerCls)
                    : (ownerAcc != null ? string.Join("、", s.GetAccountDepartmentIds(ownerAcc).Select(did => s.FindDepartment(did)?.Name ?? did)) : "");
                bool canReview = effStatus is "待审核" or "需补充说明" && s.CanApproveBooking(u, b, now);
                bool canRevoke = effStatus == "已通过" && !State.BookingEnded(b, now) && s.CanApproveBooking(u, b, now);
                bool canCheckIn = isMine && effStatus == "已通过" && string.IsNullOrEmpty(b.CheckedInAt)
                    && now >= slotStart.AddMinutes(-30) && now < slotEnd;
                bool canEarlyEnd = isMine && effStatus == "已通过" && now >= slotStart && now < slotEnd;
                bool canEdit = isMine && ((effStatus is "待审核" or "需补充说明") || (effStatus == "已通过" && now < slotStart));
                bool canRemind = isMine && effStatus == "待审核" && now < slotStart;
                return new {
                    b.Id,
                    b.Room,
                    b.Date,
                    b.Start,
                    b.End,
                    b.Purpose,
                    b.Owner,
                    Status = effStatus,
                    b.Created,
                    b.SeriesId,
                    attendeeCount = Math.Max(1, b.AttendeeCount),
                    bookingMode = mode,
                    reviewReason = b.ReviewReason,
                    reviewedBy = b.ReviewedBy,
                    reviewedAt = b.ReviewedAt,
                    checkedInAt = b.CheckedInAt,
                    expiresAt,
                    minutesToStart,
                    applicantName = ownerAcc != null && !string.IsNullOrWhiteSpace(ownerAcc.RealName) ? ownerAcc.RealName : b.Owner,
                    applicantRole = ownerAcc?.Role ?? "",
                    applicantClass = ownerCls?.Name ?? "",
                    applicantDepartment = ownerDept,
                    canReview,
                    canRevoke,
                    canCheckIn,
                    canEarlyEnd,
                    canEdit,
                    canRemind
                };
            }).ToArray()
        : [];

    object[] activeBusy = isSigned
        ? s.Bookings
            .Where(b => s.IsBookingOccupying(b, now))
            .Select(b => {
                var rm = roomById.GetValueOrDefault(b.Room);
                return (object)new {
                    b.Room,
                    b.Date,
                    b.Start,
                    b.End,
                    Status = s.EffectiveBookingStatus(b, now),
                    attendeeCount = Math.Max(1, b.AttendeeCount),
                    bookingMode = rm != null ? s.EffectiveRoomBookingMode(rm) : ""
                };
            })
            .Concat(s.Waitlists
                .Where(w => s.IsWaitlistOfferActive(w, now))
                .Select(w => {
                    var rm = roomById.GetValueOrDefault(w.Room);
                    return (object)new {
                        w.Room,
                        w.Date,
                        w.Start,
                        w.End,
                        Status = "待确认递补",
                        attendeeCount = Math.Max(1, w.AttendeeCount),
                        bookingMode = rm != null ? s.EffectiveRoomBookingMode(rm) : ""
                    };
                }))
            .ToArray()
        : [];

    var waitlistsView = isSigned
        ? s.Waitlists
            .Where(w => s.CanViewWaitlistDetail(u, w, now))
            .OrderByDescending(w => w.Status == "待确认递补" ? 2 : w.Status == "候补中" ? 1 : 0)
            .ThenByDescending(w => w.Created)
            .Select(w => {
                var rm = roomById.GetValueOrDefault(w.Room);
                var (rank, total) = s.GetWaitlistQueuePosition(w, now);
                bool offerActive = s.IsWaitlistOfferActive(w, now);
                return new {
                    w.Id,
                    w.Room,
                    w.Date,
                    w.Start,
                    w.End,
                    w.Purpose,
                    w.Owner,
                    Status = w.Status == "待确认递补" && !offerActive ? "已过期" : w.Status,
                    w.Created,
                    attendeeCount = Math.Max(1, w.AttendeeCount),
                    offeredUntil = w.OfferedUntil,
                    skipReason = w.SkipReason,
                    bookingMode = rm != null ? s.EffectiveRoomBookingMode(rm) : "",
                    queueRank = rank,
                    queueTotal = total,
                    canConfirm = offerActive && (isAdmin || string.Equals(w.Owner, u!.Name, StringComparison.OrdinalIgnoreCase))
                };
            })
            .ToArray()
        : [];

    var visibleBookingTargetIds = isSigned
        ? bookingsView.Select(b => b.Id.ToString()).Concat(waitlistsView.Select(w => w.Id.ToString())).ToHashSet(StringComparer.OrdinalIgnoreCase)
        : new HashSet<string>(StringComparer.OrdinalIgnoreCase);
    var bookingEventsView = isSigned
        ? s.BookingEvents
            .Where(ev => visibleBookingTargetIds.Contains(ev.TargetId))
            .OrderByDescending(ev => ev.Created)
            .Take(200)
            .ToArray()
        : [];

    var bookingTemplatesView = isSigned
        ? s.BookingTemplates
            .Where(t => string.Equals(t.Owner, u!.Name, StringComparison.OrdinalIgnoreCase))
            .OrderByDescending(t => t.UpdatedAt)
            .ToArray()
        : [];

    object? myBookingStats = null;
    if (isSigned) {
        var myOcc = s.Bookings
            .Where(b => string.Equals(b.Owner, u!.Name, StringComparison.OrdinalIgnoreCase) && s.IsBookingOccupying(b, now))
            .ToList();
        var weekMon = State.AlignMonday(today);
        var weekSun = weekMon.AddDays(6);
        int weeklyMins = myOcc.Where(b => b.Date >= weekMon && b.Date <= weekSun).Sum(b => Math.Max(0, b.End - b.Start));
        var myPending = myOcc.Where(b => s.EffectiveBookingStatus(b, now) is "待审核" or "需补充说明").ToList();
        int pendingUnits = myPending.Where(b => !string.IsNullOrEmpty(b.SeriesId)).Select(b => b.SeriesId).Distinct(StringComparer.OrdinalIgnoreCase).Count()
            + myPending.Count(b => string.IsNullOrEmpty(b.SeriesId));
        var (nsCnt, cdUntil) = s.GetUserNoShowStatus(u!.Name, now);
        myBookingStats = new {
            activeFutureCount = myOcc.Count,
            maxFutureBookings = s.MaxFutureBookingQuota,
            pendingUnits,
            maxPendingBookings = s.MaxPendingBookingQuota,
            weeklyMinutes = weeklyMins,
            maxWeeklyBookingMinutes = s.MaxWeeklyBookingMinutes,
            noShowCount = nsCnt,
            noShowThreshold = s.NoShowThreshold,
            cooldownUntil = cdUntil?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) ?? ""
        };
    }

    var bookingById = s.Bookings.DistinctBy(b => b.Id).ToDictionary(b => b.Id);
    var waitlistById = s.Waitlists.DistinctBy(w => w.Id).ToDictionary(w => w.Id);
    var myAllNotifs = isSigned
        ? s.Notifications
            .Where(n => string.Equals(n.Recipient, u!.Name, StringComparison.OrdinalIgnoreCase))
            .OrderByDescending(n => n.Created)
            .ToList()
        : [];
    var unreadCount = myAllNotifs.Count(n => State.IsNotificationActiveUnread(n, bookingById, waitlistById, now));
    var todoUnreadCount = myAllNotifs.Count(n => State.IsNotificationActiveTodo(n, bookingById, waitlistById, now));
    var userNotifications = myAllNotifs
        .Take(80)
        .UnionBy(myAllNotifs.Where(n => State.IsNotificationActiveTodo(n, bookingById, waitlistById, now)), n => n.Id)
        .OrderByDescending(n => n.Created)
        .Select(n => {
            var exp = State.NotificationExpired(n, bookingById, waitlistById, now);
            return new {
                n.Id,
                n.Recipient,
                n.Kind,
                n.Title,
                n.Body,
                n.TargetPage,
                n.TargetId,
                n.IsRead,
                n.Created,
                n.RefType,
                n.RefId,
                isTodo = n.IsTodo != 0,
                n.ResolvedAt,
                n.ReadAt,
                n.Priority,
                expired = exp,
                activeUnread = State.IsNotificationActiveUnread(n, bookingById, waitlistById, now),
                activeTodo = State.IsNotificationActiveTodo(n, bookingById, waitlistById, now)
            };
        })
        .ToArray();
    var notificationsTotal = myAllNotifs.Count;
    var notificationPreferencesView = isSigned
        ? State.NotificationCategories.Select(cat => {
            var pref = s.GetNotificationPreference(u!.Name, cat);
            return new {
                category = pref.Category,
                inAppEnabled = pref.InAppEnabled != 0,
                pushEnabled = pref.PushEnabled != 0,
                emailEnabled = pref.EmailEnabled != 0,
                quietStart = pref.QuietStart,
                quietEnd = pref.QuietEnd
            };
        }).ToArray()
        : [];

    var rawWeek = s.WeekOfDate(today);
    var activeWeek = Math.Clamp(rawWeek, 1, s.TotalWeeks);

    var classSizes = isSigned ? State.ClassSizesFor(s, u) : new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);

    var todayExam = s.ExamOn(today);
    var todayEvents = s.EventsOn(today).Select(e => new { e.Id, e.Title, e.StartDate, e.EndDate, e.Kind }).ToArray();

    var annAudCounts = s.AnnouncementAudiences
        .GroupBy(x => x.AnnouncementId, StringComparer.OrdinalIgnoreCase)
        .ToDictionary(g => g.Key, g => g.Count(), StringComparer.OrdinalIgnoreCase);
    var annReadsByAnn = s.AnnouncementReads
        .GroupBy(x => x.AnnouncementId, StringComparer.OrdinalIgnoreCase)
        .ToDictionary(g => g.Key, g => g.ToList(), StringComparer.OrdinalIgnoreCase);

    var announcementsView = s.Announcements
        .Where(a => s.CanViewAnnouncement(isSigned ? u : null, a, now))
        .Select(a => {
            var schedStatus = State.AnnouncementScheduleStatus(a, now);
            var effStatus = s.EffectiveAnnouncementStatus(a, now);
            var mine = isSigned && !string.IsNullOrEmpty(a.AuthorId) && string.Equals(a.AuthorId, u!.Name, StringComparison.OrdinalIgnoreCase);
            var canManage = isSigned && (isAdmin || mine || s.CanManageExistingAnnouncementScope(u, a, now));
            var aidStr = a.Id.ToString();
            var targets = State.EffectiveAnnouncementTargets(a);
            annReadsByAnn.TryGetValue(aidStr, out var rList);
            var myRead = isSigned && rList != null
                ? rList.FirstOrDefault(r => string.Equals(r.AccountId, u!.Name, StringComparison.OrdinalIgnoreCase))
                : null;
            int audTotal = annAudCounts.TryGetValue(aidStr, out var ac) ? ac : a.AudienceCount;
            int readCnt = rList?.Count ?? 0;
            int confirmCnt = rList?.Count(r => !string.IsNullOrEmpty(r.ConfirmedAt)) ?? 0;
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
                targets = targets.Select(t => new { targetType = t.TargetType, targetIds = t.TargetIds }).ToArray(),
                status = effStatus,
                a.PublishAt,
                a.ExpiresAt,
                pinScope = string.IsNullOrWhiteSpace(a.PinScope) ? State.DefaultPinScopeForTargets(targets) : a.PinScope,
                pinExpiresAt = a.PinExpiresAt,
                requireConfirm = a.RequireConfirm != 0,
                version = a.Version,
                audienceCount = canManage ? audTotal : 0,
                readCount = canManage ? readCnt : 0,
                confirmedCount = canManage ? confirmCnt : 0,
                readByMe = myRead != null,
                confirmedByMe = myRead != null && !string.IsNullOrEmpty(myRead.ConfirmedAt),
                canManage,
                scheduleStatus = schedStatus,
                mine
            };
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
                openStartMin = s.OpenStartMinutes,
                openEndMin = s.OpenEndMinutes,
                minBookingMinutes = s.MinBookingMinutes,
                maxBookingMinutes = s.MaxBookingMinutes,
                maxFutureBookings = s.MaxFutureBookingQuota,
                maxWeeklyBookingMinutes = s.MaxWeeklyBookingMinutes,
                maxDailyBookingRooms = s.MaxDailyBookingRooms,
                waitlistConfirmMinutes = s.WaitlistConfirmMinutes,
                noShowThreshold = s.NoShowThreshold,
                noShowCooldownDays = s.NoShowCooldownDays,
                checkinGraceMinutes = s.CheckinGraceMinutes,
                seatAutoApprove = s.SeatAutoApprove,
                announcementMaxChars = s.AnnouncementMaxChars,
                aiRatePerMin = s.AiQueryRatePerMin,
                llmConfigured = s.IsLlmConfigured(),
                llmOutboundEnabled = s.IsLlmConfigured(),
                llmOutboundHost = Uri.TryCreate(s.LlmEndpoint, UriKind.Absolute, out var epu) ? epu.Host : "",
                configVersion = s.OpsConfigVersion,
                supportsSnapshot = db.SupportsFileSnapshot
            }
            : new {
                bookingAdvanceDays = s.BookingAdvanceDays,
                maxPendingBookings = s.MaxPendingBookingQuota,
                pendingExpireHours = s.PendingBookingExpireHours,
                openStartMin = s.OpenStartMinutes,
                openEndMin = s.OpenEndMinutes,
                minBookingMinutes = s.MinBookingMinutes,
                maxBookingMinutes = s.MaxBookingMinutes,
                maxFutureBookings = s.MaxFutureBookingQuota,
                maxWeeklyBookingMinutes = s.MaxWeeklyBookingMinutes,
                maxDailyBookingRooms = s.MaxDailyBookingRooms,
                waitlistConfirmMinutes = s.WaitlistConfirmMinutes,
                noShowThreshold = s.NoShowThreshold,
                noShowCooldownDays = s.NoShowCooldownDays,
                checkinGraceMinutes = s.CheckinGraceMinutes,
                seatAutoApprove = s.SeatAutoApprove,
                announcementMaxChars = s.AnnouncementMaxChars,
                llmOutboundEnabled = s.IsLlmConfigured(),
                llmOutboundHost = Uri.TryCreate(s.LlmEndpoint, UriKind.Absolute, out var epu2) ? epu2.Host : ""
            },
        stage3MigrationSummary = isAdmin ? (s.GetMeta("migration.stage3Summary") ?? "") : null,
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
        stage2MigrationReport = isAdmin ? s.BuildStage2GovernanceSummary(now) : null,
        pendingAdminActions = isAdmin ? s.FormatPendingAdminActionsForView(now) : [],
        permissionRegistry = canManageAccounts ? State.FormatPermissionRegistryForView() : [],
        registrationReviews = canReviewAccounts
            ? s.RegistrationReviews
                .Where(r => s.CanReviewRegistration(u, r, now))
                .OrderByDescending(r => r.Status == "pending" ? 1 : 0)
                .ThenByDescending(r => r.Created)
                .Select(r => {
                    usersByKey.TryGetValue(r.AccountId, out var applicant);
                    var declCls = s.ResolveClass(r.DeclaredClassId);
                    return (object)new {
                        accountId = r.AccountId,
                        realName = applicant?.RealName ?? r.AccountId,
                        phone = applicant?.Phone ?? "",
                        declaredCode = r.DeclaredCode,
                        declaredClassId = r.DeclaredClassId,
                        declaredClassName = declCls != null ? $"{declCls.Name}（{s.ClassDepartmentName(declCls)}）" : r.DeclaredClassId,
                        registerSource = r.RegisterSource,
                        isDispute = r.IsDispute != 0,
                        disputedAccountId = r.DisputedAccountId,
                        status = r.Status,
                        reviewedBy = r.ReviewedBy,
                        reviewedAt = r.ReviewedAt,
                        reviewReason = r.ReviewReason,
                        created = r.Created
                    };
                })
                .ToArray()
            : [],
        studentRosters = (canReviewAccounts || canImportAccounts)
            ? s.StudentRosters
                .Where(sr => isAdmin
                    || s.HasPermission(u, "account:import", "class", sr.ClassId, now)
                    || s.HasPermission(u, "account:review", "class", sr.ClassId, now))
                .OrderBy(sr => sr.ClassId, StringComparer.OrdinalIgnoreCase)
                .ThenBy(sr => sr.Code, StringComparer.OrdinalIgnoreCase)
                .Select(sr => {
                    var cls = s.ResolveClass(sr.ClassId);
                    var claimedBy = s.FindAccountClaimingCode(sr.Code);
                    return (object)new {
                        code = sr.Code,
                        realName = sr.RealName,
                        classId = sr.ClassId,
                        className = cls != null ? $"{cls.Name}（{s.ClassDepartmentName(cls)}）" : sr.ClassId,
                        claimedBy,
                        importedBy = sr.ImportedBy,
                        created = sr.Created
                    };
                })
                .ToArray()
            : [],
        profileChangeRequests = isSigned
            ? s.ProfileChangeRequests
                .Where(pr => {
                    if (!usersByKey.TryGetValue(pr.AccountId, out var targetAcc)) return false;
                    return s.CanReviewProfileChange(u, targetAcc, now);
                })
                .OrderByDescending(pr => pr.Status == "pending" ? 1 : 0)
                .ThenByDescending(pr => pr.Created)
                .Select(pr => {
                    usersByKey.TryGetValue(pr.AccountId, out var targetAcc);
                    return (object)new {
                        id = pr.Id,
                        accountId = pr.AccountId,
                        currentRealName = targetAcc?.RealName ?? "",
                        role = targetAcc?.Role ?? "",
                        code = targetAcc?.Code ?? "",
                        classId = targetAcc?.ClassId ?? "",
                        className = targetAcc != null && !string.IsNullOrEmpty(targetAcc.ClassId) ? s.ClassLabel(targetAcc.ClassId) : "",
                        requestedRealName = pr.RequestedRealName,
                        reason = pr.Reason,
                        status = pr.Status,
                        reviewedBy = pr.ReviewedBy,
                        reviewedAt = pr.ReviewedAt,
                        reviewNote = pr.ReviewNote,
                        created = pr.Created
                    };
                })
                .ToArray()
            : [],
        accounts = canManageAccounts
            ? s.Users
                .Where(x => hasGlobalAccountManage
                    || string.Equals(x.Name, u!.Name, StringComparison.OrdinalIgnoreCase)
                    || s.CanManageTargetAccount(u, x, "account:manage", now)
                    || s.CanManageTargetAccount(u, x, "permission:grant", now)
                    || (x.EffectiveStatus == "pending" && s.RegistrationReviews.Any(r =>
                        string.Equals(r.AccountId, x.Name, StringComparison.OrdinalIgnoreCase) && s.CanReviewRegistration(u, r, now))))
                .Select(x => new {
                    x.Name,
                    x.Role,
                    x.RealName,
                    x.Code,
                    x.ClassId,
                    x.Phone,
                    // 兼容只读摘要（单一真源为 PermissionGrants，Users.Permissions 恒为空）
                    Permissions = "",
                    effectivePermissions = s.EffectivePermissionSummary(x, now),
                    permissionGrants = s.FormatPermissionGrantsForView(x, now),
                    credentialStatus = s.FormatCredentialStatusForView(x, now),
                    status = x.EffectiveStatus,
                    x.DisableReason,
                    x.DisabledAt,
                    mustChangePassword = x.MustChangePassword == 1,
                    departmentIds = s.GetAccountDepartmentIds(x)
                }).ToArray()
            : [],
        classSizes,
        teachers,
        user = (isSigned || isPendingSigned) ? u!.Name : null,
        admin = isAdmin,
        teacher = isTeacher,
        permissions = effectivePerms,
        myPermissionGrants = isSigned ? s.FormatPermissionGrantsForView(u!, now) : [],
        mustChangePassword = isSigned && u!.MustChangePassword == 1,
        role = (isSigned || isPendingSigned) ? u!.Role : "",
        accountStatus = (isSigned || isPendingSigned) ? u!.EffectiveStatus : "guest",
        pendingRegistration = isPendingSigned
            ? s.RegistrationReviews
                .Where(r => string.Equals(r.AccountId, u!.Name, StringComparison.OrdinalIgnoreCase))
                .Select(r => {
                    var declCls = s.ResolveClass(r.DeclaredClassId);
                    return (object)new {
                        declaredCode = r.DeclaredCode,
                        declaredClassId = r.DeclaredClassId,
                        declaredClassName = declCls != null ? $"{declCls.Name}（{s.ClassDepartmentName(declCls)}）" : r.DeclaredClassId,
                        isDispute = r.IsDispute != 0,
                        status = r.Status,
                        created = r.Created
                    };
                })
                .FirstOrDefault()
            : null,
        myPendingNameChange = isSigned
            ? s.ProfileChangeRequests
                .Where(pr => string.Equals(pr.AccountId, u!.Name, StringComparison.OrdinalIgnoreCase) && pr.Status == "pending")
                .Select(pr => (object)new {
                    id = pr.Id,
                    requestedRealName = pr.RequestedRealName,
                    reason = pr.Reason,
                    created = pr.Created
                })
                .FirstOrDefault()
            : null,
        departmentIds = isSigned ? s.GetAccountDepartmentIds(u!) : Array.Empty<string>(),
        unassignedDeptAdmin = isSigned && u!.Role == "dept_admin" && s.GetAccountDepartmentIds(u!).Length == 0,
        realName = (isSigned || isPendingSigned) ? u!.RealName : "",
        code = isSigned ? u!.Code : "",
        classId = isSigned ? u!.ClassId : "",
        phone = (isSigned || isPendingSigned) ? u!.Phone : "",
        notifications = userNotifications,
        notificationsTotal,
        unreadNotifications = unreadCount,
        todoUnreadCount,
        notificationPreferences = notificationPreferencesView,
        stage5MigrationSummary = isAdmin ? (s.GetMeta("migration.stage5Summary") ?? "") : null,
        s.Buildings,
        s.Rooms,
        courses,
        classes = s.Classes.Select(cl => {
            Account? ht = !string.IsNullOrEmpty(cl.HeadTeacherId) && usersByKey.TryGetValue(cl.HeadTeacherId, out var htu) ? htu : null;
            bool canSeeHtPhone = isSigned && (isAdmin
                || s.CanManageClass(u, cl, now)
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
                cl.Active,
                canManage = isSigned && s.CanManageClass(u, cl, now)
            };
        }).ToArray(),
        announcements = announcementsView,
        bookings = bookingsView,
        busy = activeBusy,
        waitlists = waitlistsView,
        bookingEvents = bookingEventsView,
        bookingTemplates = bookingTemplatesView,
        myBookingStats,
        // Stage 4 (D3 / B1-B13): 报修按工种∪楼栋范围过滤、分级手机号可见、9态状态机与允许动作集
        repairs = isSigned
            ? s.Repairs
                .Where(r => s.CanViewRepair(u, r, now))
                .OrderByDescending(r => r.Urgency == "紧急" ? 2 : r.Urgency == "加急" ? 1 : 0)
                .ThenByDescending(r => r.Created)
                .Select(r => {
                    usersByKey.TryGetValue(r.Owner, out var ownerAcc);
                    usersByKey.TryGetValue(r.AssigneeId, out var assigneeAcc);
                    var ownerCls = ownerAcc != null && !string.IsNullOrEmpty(ownerAcc.ClassId) ? s.ResolveClass(ownerAcc.ClassId) : null;
                    var ownerOrg = ownerCls != null
                        ? $"{ownerCls.Name}（{s.ClassDepartmentName(ownerCls)}）"
                        : (ownerAcc != null ? string.Join("、", s.GetAccountDepartmentIds(ownerAcc).Select(did => s.FindDepartment(did)?.Name ?? did)) : "");
                    bool overdue = r.Status is "处理中" or "已重开" && CampusClock.TryParseExpectedEnd(r.ExpectedEnd, out var expDt) && now > expDt;
                    var extraPhotos = s.RepairPhotos
                        .Where(p => string.Equals(p.RepairId, r.Id.ToString(), StringComparison.OrdinalIgnoreCase))
                        .OrderBy(p => p.Created)
                        .Select(p => new { p.Id, p.Kind, p.Uploader, p.Created })
                        .ToArray();
                    int followerCount = s.RepairFollowers.Count(f => string.Equals(f.RepairId, r.Id.ToString(), StringComparison.OrdinalIgnoreCase));
                    return new {
                        r.Id, r.Building, r.Room, r.Note, r.Owner, r.Created, r.Status,
                        statusCode = State.RepairStatusCode(r.Status),
                        r.ExpectedEnd, r.Category, r.Urgency, r.Rating, r.Feedback,
                        hasPhoto = !string.IsNullOrEmpty(r.PhotoData),
                        extraPhotos,
                        r.AssigneeId,
                        assigneeName = assigneeAcc != null ? (string.IsNullOrWhiteSpace(assigneeAcc.RealName) ? assigneeAcc.Name : assigneeAcc.RealName) : r.AssigneeId,
                        r.AcceptedAt, r.StartedAt, r.CompletedAt, r.ConfirmedAt, r.ConfirmedBy,
                        impactScope = State.NormalizeImpactScope(r.ImpactScope, r.Room),
                        r.StatusReason, r.RatingSource, r.RatingReply, r.RatingReplyBy, r.RatingReplyAt,
                        r.Version,
                        overdue,
                        reporterName = ownerAcc != null && !string.IsNullOrWhiteSpace(ownerAcc.RealName) ? ownerAcc.RealName : r.Owner,
                        reporterOrg = ownerOrg,
                        reporterPhone = s.CanSeeRepairReporterPhone(u, r, now) ? (ownerAcc?.Phone ?? "") : "",
                        followerCount,
                        isFollowing = s.IsRepairFollower(u!.Name, r.Id),
                        inMyScope = s.CanManageRepair(u, r, now),
                        allowedActions = s.RepairAllowedActions(u, r, now)
                    };
                })
                .ToArray()
            : [],
        repairEvents = isSigned
            ? s.RepairEvents
                .Where(ev => s.Repairs.Any(r => r.Id.ToString() == ev.RepairId && s.CanViewRepair(u, r, now)))
                .OrderByDescending(ev => ev.Created)
                .Take(250)
                .ToArray()
            : [],
        repairMessages = isSigned
            ? s.RepairMessages
                .Where(m => s.Repairs.Any(r => r.Id.ToString() == m.RepairId && s.CanViewRepair(u, r, now)))
                .OrderBy(m => m.Created)
                .Take(300)
                .ToArray()
            : [],
        repairCategories = State.StandardRepairCategories,
        repairMaintainers = (isSigned && (isAdmin || canManageRepairs))
            ? s.Users
                .Where(x => x.IsActive && (x.Role == "maintainer" || s.HasPermission(x, "repair:manage", "any", "", now)))
                .Select(x => new { id = x.Name, name = string.IsNullOrWhiteSpace(x.RealName) ? x.Name : x.RealName, role = x.Role })
                .ToArray()
            : [],
        maintainerStats = (isSigned && (isAdmin || canManageRepairs)) ? s.BuildMaintainerStats(now) : [],
        stage4MigrationSummary = isAdmin ? (s.GetMeta("migration.stage4Summary") ?? "") : null,
        maintenance = s.Repairs
            .Where(r => s.IsRepairCurrentlyOrFutureActive(r, now))
            .Select(r => new {
                Room = State.NormalizeImpactScope(r.ImpactScope, r.Room) == "building" ? "" : r.Room,
                r.Building,
                r.ExpectedEnd,
                impactScope = State.NormalizeImpactScope(r.ImpactScope, r.Room)
            })
            .ToArray(),
        evacuationPlans = canRunEvac
            ? s.EvacuationPlans
                .Where(p => s.CanViewEvacuationPlan(u, p, now))
                .OrderByDescending(p => p.Created)
                .ToArray()
            : []
    };
}));

app.MapGet(ApiRoutes.RepairPhoto, (Guid id, Guid? photoId, HttpContext c) => {
    var photo = db.Read(s => {
        var now = CampusClock.Now;
        var u = s.FindUser(c.User.Identity?.Name);
        if (u == null || !u.IsActive) return null;
        var r = s.Repairs.FirstOrDefault(x => x.Id == id);
        if (r == null || !s.CanViewRepair(u, r, now)) return null;
        if (photoId.HasValue && photoId.Value != Guid.Empty) {
            return s.RepairPhotos.FirstOrDefault(p => p.Id == photoId.Value && string.Equals(p.RepairId, r.Id.ToString(), StringComparison.OrdinalIgnoreCase))?.PhotoData;
        }
        return r.PhotoData;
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
            var pendingRegistrations = s.RegistrationReviews
                .Where(r => r.Status == "pending" && string.Equals(r.DeclaredClassId, cl.Id, StringComparison.OrdinalIgnoreCase))
                .Select(r => {
                    var appUser = s.FindUser(r.AccountId);
                    return new {
                        accountId = r.AccountId,
                        realName = appUser?.RealName ?? r.AccountId,
                        declaredCode = r.DeclaredCode,
                        isDispute = r.IsDispute != 0,
                        created = r.Created
                    };
                })
                .ToArray();
            var pendingNameChanges = s.ProfileChangeRequests
                .Where(pr => pr.Status == "pending" && stuNames.Contains(pr.AccountId))
                .Select(pr => {
                    var stu = s.FindUser(pr.AccountId);
                    return new {
                        id = pr.Id,
                        accountId = pr.AccountId,
                        currentRealName = stu?.RealName ?? "",
                        code = stu?.Code ?? "",
                        requestedRealName = pr.RequestedRealName,
                        reason = pr.Reason,
                        created = pr.Created
                    };
                })
                .ToArray();
            return new {
                id = cl.Id,
                name = cl.Name,
                grade = cl.Grade,
                departmentId = cl.DepartmentId,
                departmentName = s.ClassDepartmentName(cl),
                studentCount = students.Length,
                pendingBookings,
                courseCount,
                pendingRegistrations,
                pendingNameChanges,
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

    var now = CampusClock.Now;
    IEnumerable<Course> query = s.Courses;
    string calLabel = s.SemesterName;
    if (!string.IsNullOrEmpty(reqRoom)) {
        query = query.Where(x => string.Equals(x.Room, reqRoom, StringComparison.OrdinalIgnoreCase));
        calLabel = $"{s.RoomLabel(reqRoom)} 课表";
    } else if (s.HasPermission(u, "course:write", "global", "", now)) {
        if (!string.IsNullOrEmpty(reqClass)) {
            query = query.Where(x => string.Equals(x.ClassId, reqClass, StringComparison.OrdinalIgnoreCase));
            calLabel = $"{s.ClassLabel(reqClass)} 课表";
        } else if (!string.IsNullOrEmpty(reqTeacher)) {
            query = query.Where(x => string.Equals(x.TeacherId, reqTeacher, StringComparison.OrdinalIgnoreCase));
            calLabel = $"{reqTeacher} 授课课表";
        }
    } else if (s.HasPermission(u, "course:write", "any", "", now)) {
        if (!string.IsNullOrEmpty(reqClass)) {
            var cls = s.ResolveClass(reqClass);
            Store.Check(cls != null, $"班级不存在：{reqClass}");
            Store.Permit(s.CanWriteCourseForClass(u, cls!.Id, now), "无权导出其他院系班级课表");
            query = query.Where(x => string.Equals(x.ClassId, cls.Id, StringComparison.OrdinalIgnoreCase));
            calLabel = $"{s.ClassLabel(cls.Id)} 课表";
        } else if (!string.IsNullOrEmpty(reqTeacher)) {
            var allowedClassIds = s.Classes
                .Where(cl => s.CanWriteCourseForClass(u, cl.Id, now))
                .Select(cl => cl.Id)
                .ToHashSet(StringComparer.OrdinalIgnoreCase);
            var targetTea = s.FindUser(reqTeacher);
            bool sameDept = targetTea != null && s.GetAccountDepartmentIds(targetTea).Any(d => s.HasPermission(u, "course:write", "department", d, now));
            bool teachesAllowed = s.Courses.Any(cr => string.Equals(cr.TeacherId, reqTeacher, StringComparison.OrdinalIgnoreCase) && allowedClassIds.Contains(cr.ClassId));
            Store.Permit(sameDept || teachesAllowed, "无权导出非本院系教师课表");
            query = query.Where(x => string.Equals(x.TeacherId, reqTeacher, StringComparison.OrdinalIgnoreCase) && (sameDept || allowedClassIds.Contains(x.ClassId)));
            calLabel = $"{reqTeacher} 授课课表";
        } else {
            var allowedClassIds = s.Classes
                .Where(cl => s.CanWriteCourseForClass(u, cl.Id, now))
                .Select(cl => cl.Id)
                .ToHashSet(StringComparer.OrdinalIgnoreCase);
            query = query.Where(x => allowedClassIds.Contains(x.ClassId));
            calLabel = $"{s.SemesterName}（本院课表）";
        }
    } else if (u.Role == "teacher") {
        if (!string.IsNullOrEmpty(reqClass)) {
            Store.Permit(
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

    // A30: 统一个人日程导出——支持附加本人已通过预约与活跃候补到同一份 .ics 日历文件
    bool includeBookings = string.Equals(c.Request.Query["includeBookings"].ToString(), "true", StringComparison.OrdinalIgnoreCase)
        || c.Request.Query["includeBookings"].ToString() == "1";
    bool includeWaitlists = string.Equals(c.Request.Query["includeWaitlists"].ToString(), "true", StringComparison.OrdinalIgnoreCase)
        || c.Request.Query["includeWaitlists"].ToString() == "1";
    if (includeBookings) {
        var myBookings = s.Bookings
            .Where(b => string.Equals(b.Owner, u.Name, StringComparison.OrdinalIgnoreCase)
                && s.EffectiveBookingStatus(b, now) is "已通过" or "待审核")
            .OrderBy(b => b.Date).ThenBy(b => b.Start);
        foreach (var bk in myBookings) {
            var effSt = s.EffectiveBookingStatus(bk, now);
            var dtStart = $"{bk.Date:yyyyMMdd}T{bk.Start / 60:D2}{bk.Start % 60:D2}00";
            var dtEnd = $"{bk.Date:yyyyMMdd}T{bk.End / 60:D2}{bk.End % 60:D2}00";
            sb.Append("BEGIN:VEVENT\r\n");
            sb.Append($"UID:campus-booking-{bk.Id:N}@campusatlas\r\n");
            sb.Append($"DTSTAMP:{stampUtc}\r\n");
            sb.Append($"DTSTART;TZID=Asia/Shanghai:{dtStart}\r\n");
            sb.Append($"DTEND;TZID=Asia/Shanghai:{dtEnd}\r\n");
            sb.Append($"SUMMARY:{EscIcs($"[预约·{effSt}] {bk.Purpose}")}\r\n");
            sb.Append($"LOCATION:{EscIcs(s.RoomLabel(bk.Room))}\r\n");
            sb.Append($"DESCRIPTION:{EscIcs($"教室预约 · 状态：{effSt} · 预计人数：{Math.Max(1, bk.AttendeeCount)}人 · 请按时签到")}\r\n");
            sb.Append("END:VEVENT\r\n");
        }
    }
    if (includeWaitlists) {
        var myWaits = s.Waitlists
            .Where(w => string.Equals(w.Owner, u.Name, StringComparison.OrdinalIgnoreCase)
                && (w.Status == "候补中" || s.IsWaitlistOfferActive(w, now)))
            .OrderBy(w => w.Date).ThenBy(w => w.Start);
        foreach (var wl in myWaits) {
            var dtStart = $"{wl.Date:yyyyMMdd}T{wl.Start / 60:D2}{wl.Start % 60:D2}00";
            var dtEnd = $"{wl.Date:yyyyMMdd}T{wl.End / 60:D2}{wl.End % 60:D2}00";
            sb.Append("BEGIN:VEVENT\r\n");
            sb.Append($"UID:campus-waitlist-{wl.Id:N}@campusatlas\r\n");
            sb.Append($"DTSTAMP:{stampUtc}\r\n");
            sb.Append($"DTSTART;TZID=Asia/Shanghai:{dtStart}\r\n");
            sb.Append($"DTEND;TZID=Asia/Shanghai:{dtEnd}\r\n");
            sb.Append($"SUMMARY:{EscIcs($"[候补·{wl.Status}] {wl.Purpose}")}\r\n");
            sb.Append($"LOCATION:{EscIcs(s.RoomLabel(wl.Room))}\r\n");
            sb.Append($"DESCRIPTION:{EscIcs($"教室候补排队 · 状态：{wl.Status}")}\r\n");
            sb.Append("END:VEVENT\r\n");
        }
    }
    sb.Append("END:VCALENDAR\r\n");
    var bytes = Encoding.UTF8.GetBytes(sb.ToString());
    return Results.File(bytes, "text/calendar; charset=utf-8", "campus-timetable.ics");
})).RequireAuthorization();

// Supports single booking AND periodic weekly booking (`repeatWeeks`: 1..8) with Stage 3 seat/exclusive capacity model, unified EvaluateRoomAvailability, multi-dimensional quotas, partial periodic commit, admin override symmetry, and personal schedule clash warning (A1-A10, A20, A21, A26)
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
    var cleanPurpose = State.StripBookingSystemSuffix(f.Purpose);
    Store.Text(cleanPurpose, max: MaxBookingPurposeLength, label: "预约用途");

    var owner = c.User.Identity!.Name!;
    bool allowPartial = f.AllowPartial == true && repeat > 1;
    var targetDates = Enumerable.Range(0, repeat).Select(k => f.Date.AddDays(k * 7)).ToList();
    var weekResults = new List<object>();
    var conflictMessages = new List<string>();
    var scheduleWarnings = new List<string>();
    string seriesId = "";
    long nextVer = 0;
    string nextUpdatedAt = "";
    bool hasFailure = false;
    int createdCount = 0;
    int skippedCount = 0;

    db.Change(s => {
        var callerUser = s.FindUser(owner);
        Store.Permit(callerUser != null && callerUser.IsActive, "当前账号不可用");
        Store.Permit(callerUser!.Role != "observer", "只读观察员账号仅限浏览与统计查阅，不可提交教室预约申请");

        // A10 / H9: 管理员默认遵循同样业务规则，仅显式声明 adminOverride 且填写特批原因时允许覆盖并留痕审计
        bool useOverride = callerUser.Role == "admin" && f.AdminOverride == true;
        var overrideReason = (f.OverrideReason ?? "").Trim();
        if (useOverride) {
            Store.Check(overrideReason.Length is >= 2 and <= 300, "管理员特批覆盖预约规则须填写 2 至 300 字特批原因");
        }

        s.SweepExpiredBookings(now);
        var roomObj = s.Rooms.FirstOrDefault(r => r.Id == f.Room);
        Store.Check(roomObj != null, "教室不存在");
        Store.Check(s.IsBookableRoom(roomObj!), "只有教学楼内的教室、自习室、研讨室和图书馆可以预约");

        var mode = s.EffectiveRoomBookingMode(roomObj!);
        int reqSeats = mode == "seat" ? 1 : (f.AttendeeCount ?? 1);
        Store.Check(reqSeats >= 1 && reqSeats <= roomObj!.Capacity,
            mode == "seat" ? "按座预约每人每次仅可预约 1 个座位" : $"预计人数须在 1 至房间容量上限 {roomObj!.Capacity} 人之间");
        bool willAutoApprove = mode == "seat" && s.SeatAutoApprove;

        var okDates = new List<(int WeekIndex, DateOnly Date)>();
        var jumpedWaitlistOwners = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        for (int k = 0; k < targetDates.Count; k++) {
            var dt = targetDates[k];
            var avail = s.EvaluateRoomAvailability(roomObj, dt, f.Start, f.End, now,
                requestedSeats: reqSeats,
                enforceTimeAndHorizonRules: true,
                allowAdminOverride: useOverride,
                enforceExamRule: true);
            if (!avail.Available) {
                weekResults.Add(new { weekIndex = k + 1, date = dt.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), ok = false, canWaitlist = avail.CanWaitlist, remainingSeats = avail.RemainingSeats, message = avail.Reason });
                conflictMessages.Add($"{dt:yyyy-MM-dd}：{avail.Reason}");
                hasFailure = true;
                continue;
            }
            if (s.HasOtherQueuedWaitlist(f.Room, dt, f.Start, f.End, owner)) {
                if (!useOverride) {
                    var reason = "该时段已有人在候补队列中，请加入候补排队";
                    weekResults.Add(new { weekIndex = k + 1, date = dt.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), ok = false, canWaitlist = true, remainingSeats = avail.RemainingSeats, message = reason });
                    conflictMessages.Add($"{dt:yyyy-MM-dd}：{reason}");
                    hasFailure = true;
                    continue;
                }
                foreach (var wl in s.Waitlists.Where(w => w.Room == f.Room && w.Date == dt && w.Start < f.End && w.End > f.Start && w.Status is "候补中" or "待确认递补" && !string.Equals(w.Owner, owner, StringComparison.OrdinalIgnoreCase))) {
                    jumpedWaitlistOwners.Add(wl.Owner);
                }
            }
            okDates.Add((k + 1, dt));
        }

        if (hasFailure && (!allowPartial || okDates.Count == 0)) {
            return;
        }

        // A3 + A7 + A9: 多维配额与爽约冷却校验（只针对实际将要提交的周次）
        var planned = okDates.Select(x => (f.Room, x.Date, f.Start, f.End, willAutoApprove)).ToList();
        var quotaErr = s.ValidateUserBookingQuotas(callerUser, planned, now, allowAdminOverride: useOverride, isPeriodicSeries: repeat > 1);
        Store.Check(quotaErr == null, quotaErr ?? "预约配额校验未通过");

        seriesId = okDates.Count > 1 ? Guid.NewGuid().ToString("N") : "";
        Guid firstId = Guid.Empty;
        Booking? firstBooking = null;
        var createdResults = new List<object>();

        foreach (var (weekIdx, dt) in okDates) {
            var bid = Guid.NewGuid();
            if (firstId == Guid.Empty) firstId = bid;
            var initStatus = willAutoApprove ? "已通过" : "待审核";
            var purposeText = okDates.Count > 1 ? $"{cleanPurpose}（周期第{weekIdx}/{repeat}周）" : cleanPurpose;
            var createdBooking = new Booking(
                bid, f.Room, dt, f.Start, f.End, purposeText, owner, initStatus, now, seriesId,
                reqSeats,
                willAutoApprove ? "按座空间自动确认生效" : (useOverride ? $"管理员特批：{overrideReason}" : ""),
                willAutoApprove ? "system" : "",
                willAutoApprove ? now.ToString("O", CultureInfo.InvariantCulture) : "",
                "");
            firstBooking ??= createdBooking;
            s.Bookings.Add(createdBooking);
            s.RecordBookingEvent("booking", bid, willAutoApprove ? "auto_approve" : "create", "", initStatus,
                owner, callerUser.Role, useOverride ? $"管理员特批：{overrideReason}" : cleanPurpose, now, isOverride: useOverride);
            foreach (var warn in s.DetectPersonalScheduleConflicts(callerUser, dt, f.Start, f.End)) {
                if (!scheduleWarnings.Contains(warn)) scheduleWarnings.Add(warn);
            }
            createdResults.Add(new {
                weekIndex = weekIdx,
                bookingId = bid,
                date = dt.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
                status = initStatus,
                ok = true,
                message = willAutoApprove ? "按座预约已自动生效" : "已提交待审核"
            });
        }

        // 合并成功与跳过结果按周序返回
        if (allowPartial && weekResults.Count > 0) {
            createdResults.AddRange(weekResults);
        }
        weekResults = createdResults;
        createdCount = okDates.Count;
        skippedCount = targetDates.Count - okDates.Count;

        if (useOverride && jumpedWaitlistOwners.Count > 0) {
            foreach (var wOwner in jumpedWaitlistOwners) {
                s.TryNotifyUser(wOwner, "booking", "管理员特批占用候补时段提醒",
                    $"您候补的 {s.RoomLabel(f.Room)}（{f.Date:yyyy-MM-dd} {State.FormatClock(f.Start)}-{State.FormatClock(f.End)}）因管理员公务特批（原因：{overrideReason}）优先安排，您的候补排位仍予保留。",
                    "bookings", firstId.ToString());
            }
        }

        var summary = createdCount > 1
            ? $"{owner} 提交了周期预约（{s.RoomLabel(f.Room)} · 成功 {createdCount}/{repeat} 周 · {State.FormatClock(f.Start)}-{State.FormatClock(f.End)} · {reqSeats}人）"
            : $"{owner} {(willAutoApprove ? "按座预约生效" : "申请预约")} {s.RoomLabel(f.Room)}（{okDates[0].Date:yyyy-MM-dd} {State.FormatClock(f.Start)}-{State.FormatClock(f.End)}，{reqSeats}人）：{cleanPurpose}";
        if (!willAutoApprove && firstBooking != null) {
            s.NotifyBookingReviewers(firstBooking, "新教室预约待审核", summary, now);
        }
        s.RecordAudit(owner, callerUser.Role, useOverride ? "booking.admin_override" : "booking.create", "booking", firstId.ToString(),
            useOverride ? $"[特批覆盖：{overrideReason}] {summary}" : summary);
        s.TouchVersion();
        nextVer = s.Version;
        nextUpdatedAt = s.UpdatedAt;
    }, bumpVersion: false);

    if (hasFailure && createdCount == 0) {
        return Results.Json(new {
            error = repeat > 1
                ? $"周期预约存在 {conflictMessages.Count} 周冲突，无法整批提交：{string.Join("；", conflictMessages.Take(3))}"
                : conflictMessages[0],
            results = weekResults,
            serverTime = now.ToString("O", CultureInfo.InvariantCulture)
        }, statusCode: 409);
    }

    return Results.Ok(new {
        version = nextVer,
        updatedAt = nextUpdatedAt,
        serverTime = now.ToString("O", CultureInfo.InvariantCulture),
        seriesId,
        createdCount,
        skippedCount,
        partialSuccess = allowPartial && skippedCount > 0,
        scheduleWarnings = scheduleWarnings.ToArray(),
        results = weekResults
    });
}).RequireAuthorization();

// A2, A6, A7, A12: In-place booking edit/reschedule, resubmit after return-for-info, check-in, post-start early-end, and review reminder
app.MapPost(ApiRoutes.BookUpdate, (BookingUpdateInput f, HttpContext c) => {
    var now = CampusClock.Now;
    object? resp = null;
    db.Change(s => {
        var callerName = c.User.Identity?.Name ?? "";
        var caller = s.FindUser(callerName);
        Store.Permit(caller != null && caller.IsActive, "当前账号不可用");
        Store.Permit(caller!.Role != "observer", "只读观察员不可操作预约");

        s.SweepExpiredBookings(now);
        var idx = s.Bookings.FindIndex(b => b.Id == f.Id);
        Store.Check(idx >= 0, "预约记录不存在");
        var b = s.Bookings[idx];
        var effStatus = s.EffectiveBookingStatus(b, now);
        bool isOwner = string.Equals(b.Owner, caller.Name, StringComparison.OrdinalIgnoreCase);
        Store.Permit(isOwner || caller.Role == "admin", "仅申请人本人或管理员可修改该预约");

        var action = string.IsNullOrWhiteSpace(f.Action) ? "reschedule" : f.Action.Trim().ToLowerInvariant();
        var slotStart = State.SlotTimestamp(b.Date, b.Start);
        var slotEnd = State.SlotTimestamp(b.Date, b.End);

        if (action == "checkin") {
            Store.Check(effStatus == "已通过", "仅已通过的预约支持签到");
            Store.Check(string.IsNullOrEmpty(b.CheckedInAt), "该预约已完成签到，无需重复签到");
            Store.Check(now >= slotStart.AddMinutes(-30) && now < slotEnd, "签到窗口为预约开始前 30 分钟至预约结束前");
            var ts = now.ToString("O", CultureInfo.InvariantCulture);
            s.Bookings[idx] = b with { CheckedInAt = ts };
            s.RecordBookingEvent("booking", b.Id, "checkin", "已通过", "已通过", caller.Name, caller.Role, "按时签到使用", now);
            s.RecordAudit(caller.Name, caller.Role, "booking.checkin", "booking", b.Id.ToString(), $"预约签到：{s.RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {State.FormatClock(b.Start)}-{State.FormatClock(b.End)}）");
            resp = new { ok = true, action = "checkin", checkedInAt = ts, message = "签到成功，祝您使用愉快", serverTime = ts };
            return;
        }

        if (action == "earlyend") {
            Store.Check(effStatus == "已通过", "仅已通过的预约支持提前结束释放");
            Store.Check(now >= slotStart && now < slotEnd, "仅进行中的预约支持提前结束释放剩余时段");
            var localNow = now.ToOffset(CampusClock.ZoneOffset);
            int nowMin = localNow.Hour * 60 + localNow.Minute;
            int newEnd = Math.Clamp(Math.Max(b.Start + 5, nowMin), b.Start + 5, b.End);
            Store.Check(newEnd < b.End, "当前已临近预约结束时间，无需提前释放");
            var ts = now.ToString("O", CultureInfo.InvariantCulture);
            s.Bookings[idx] = b with {
                End = newEnd,
                CheckedInAt = string.IsNullOrEmpty(b.CheckedInAt) ? ts : b.CheckedInAt,
                ReviewReason = $"已于 {State.FormatClock(newEnd)} 提前结束并释放剩余时段"
            };
            s.RecordBookingEvent("booking", b.Id, "early_end", "已通过", "已通过", caller.Name, caller.Role, $"提前结束至 {State.FormatClock(newEnd)}，释放剩余 {b.End - newEnd} 分钟", now);
            s.PromoteWaitlistForRoomDate(b.Room, b.Date, now);
            s.RecordAudit(caller.Name, caller.Role, "booking.early_end", "booking", b.Id.ToString(), $"提前结束释放 {s.RoomLabel(b.Room)} 剩余时段（{State.FormatClock(newEnd)}-{State.FormatClock(b.End)}）");
            resp = new { ok = true, action = "earlyEnd", newEnd, freedMinutes = b.End - newEnd, message = $"已提前结束，释放剩余 {b.End - newEnd} 分钟供他人预约", serverTime = ts };
            return;
        }

        if (action == "remind") {
            Store.Check(effStatus == "待审核", "仅待审核中的预约可发起催办提醒");
            Store.Check(now < slotStart, "预约已到开始时间，无法催办");
            var lastRemind = s.BookingEvents
                .Where(ev => ev.TargetId == b.Id.ToString() && ev.EventType == "remind")
                .OrderByDescending(ev => ev.Created)
                .FirstOrDefault();
            Store.Check(lastRemind == null || (now - lastRemind.Created) >= TimeSpan.FromHours(2),
                "每条待审预约每 2 小时最多催办一次，请耐心等待审核人处理");
            s.RecordBookingEvent("booking", b.Id, "remind", "待审核", "待审核", caller.Name, caller.Role, "申请人发起审核催办", now);
            s.NotifyBookingReviewers(b, "预约审核催办提醒",
                $"{b.Owner} 催办审核 {s.RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {State.FormatClock(b.Start)}-{State.FormatClock(b.End)}），距开场约 {Math.Max(0, (int)Math.Round((slotStart - now).TotalMinutes))} 分钟。",
                now);
            resp = new { ok = true, action = "remind", message = "已向对应审核人发送催办提醒", serverTime = now.ToString("O", CultureInfo.InvariantCulture) };
            return;
        }

        // reschedule or resubmit (A6 / A11)
        Store.Check(effStatus is "待审核" or "需补充说明" || (effStatus == "已通过" && now < slotStart),
            "仅待审核、需补充说明或尚未开始的已通过预约支持原地修改或改期");
        string nextRoomId = string.IsNullOrWhiteSpace(f.Room) ? b.Room : f.Room.Trim();
        DateOnly nextDate = f.Date ?? b.Date;
        int nextStart = f.Start ?? b.Start;
        int nextEnd = f.End ?? b.End;
        string nextPurpose = f.Purpose != null ? State.StripBookingSystemSuffix(f.Purpose) : b.Purpose;
        Store.Text(nextPurpose, max: 260, label: "预约用途");

        var nextRoomObj = s.Rooms.FirstOrDefault(r => r.Id == nextRoomId);
        Store.Check(nextRoomObj != null && s.IsBookableRoom(nextRoomObj), "目标教室不存在或不开放预约");
        var nextMode = s.EffectiveRoomBookingMode(nextRoomObj!);
        int nextAttendees = nextMode == "seat" ? 1 : (f.AttendeeCount ?? Math.Max(1, b.AttendeeCount));
        Store.Check(nextAttendees >= 1 && nextAttendees <= nextRoomObj!.Capacity,
            nextMode == "seat" ? "按座预约每人每次仅可预约 1 个座位" : $"预计人数须在 1 至 {nextRoomObj!.Capacity} 人之间");

        bool useOverride = caller.Role == "admin" && f.AdminOverride == true;
        var overrideReason = (f.OverrideReason ?? "").Trim();
        if (useOverride) Store.Check(overrideReason.Length is >= 2 and <= 300, "管理员特批须填写 2 至 300 字原因");

        var avail = s.EvaluateRoomAvailability(nextRoomObj, nextDate, nextStart, nextEnd, now,
            requestedSeats: nextAttendees,
            skipBookingId: b.Id,
            enforceTimeAndHorizonRules: true,
            allowAdminOverride: useOverride,
            enforceExamRule: true);
        Store.Check(avail.Available, avail.Reason);

        bool slotMoved = nextRoomId != b.Room || nextDate != b.Date || nextStart != b.Start || nextEnd != b.End;
        bool strictlyNarrowed = nextRoomId == b.Room && nextDate == b.Date && nextStart >= b.Start && nextEnd <= b.End && nextAttendees <= Math.Max(1, b.AttendeeCount);
        bool keepApproved = (effStatus == "已通过" && strictlyNarrowed) || (nextMode == "seat" && s.SeatAutoApprove);
        string nextStatus = keepApproved ? "已通过" : "待审核";

        if (!strictlyNarrowed && !useOverride && s.HasOtherQueuedWaitlist(nextRoomId, nextDate, nextStart, nextEnd, b.Owner)) {
            throw new ConflictDataException("目标时段已有其他同学在候补排队，无法直接改期插队");
        }

        var ownerAcc = s.FindUser(b.Owner) ?? caller;
        var quotaErr = s.ValidateUserBookingQuotas(ownerAcc, [(nextRoomId, nextDate, nextStart, nextEnd, keepApproved)], now, skipBookingId: b.Id, allowAdminOverride: useOverride);
        Store.Check(quotaErr == null, quotaErr ?? "改期后超出预约配额限制");

        var updated = b with {
            Room = nextRoomId,
            Date = nextDate,
            Start = nextStart,
            End = nextEnd,
            Purpose = nextPurpose,
            AttendeeCount = nextAttendees,
            Status = nextStatus,
            Created = effStatus == "需补充说明" || !keepApproved ? now : b.Created,
            ReviewReason = keepApproved ? b.ReviewReason : ""
        };
        s.Bookings[idx] = updated;
        if (nextStatus == "已通过") {
            s.ResolveTodoNotifications("booking", b.Id.ToString(), now);
        }
        var evType = action == "resubmit" || effStatus == "需补充说明" ? "resubmit" : "reschedule";
        s.RecordBookingEvent("booking", b.Id, evType, effStatus, nextStatus, caller.Name, caller.Role,
            slotMoved ? $"原地改期至 {s.RoomLabel(nextRoomId)} {nextDate:yyyy-MM-dd} {State.FormatClock(nextStart)}-{State.FormatClock(nextEnd)}" : "补充或更新预约信息",
            now, isOverride: useOverride);

        if (slotMoved) {
            s.PromoteWaitlistForRoomDate(b.Room, b.Date, now);
        }
        if (nextStatus == "待审核") {
            s.NotifyBookingReviewers(updated, evType == "resubmit" ? "预约已补充说明重新提交" : "预约已原地改期待重新审核",
                $"{updated.Owner} 更新了 {s.RoomLabel(updated.Room)}（{updated.Date:yyyy-MM-dd} {State.FormatClock(updated.Start)}-{State.FormatClock(updated.End)}，{nextAttendees}人）：{nextPurpose}",
                now);
        }
        s.RecordAudit(caller.Name, caller.Role, $"booking.{evType}", "booking", b.Id.ToString(),
            $"原地修改预约 {s.RoomLabel(updated.Room)} ({updated.Date:yyyy-MM-dd} {State.FormatClock(updated.Start)}-{State.FormatClock(updated.End)}) -> {nextStatus}");

        var warnings = s.DetectPersonalScheduleConflicts(ownerAcc, nextDate, nextStart, nextEnd);
        resp = new {
            ok = true,
            action = evType,
            status = nextStatus,
            scheduleWarnings = warnings,
            message = nextStatus == "已通过" ? "预约修改成功，原审核通过状态已保留" : "修改已提交，已重新进入审核队列",
            serverTime = now.ToString("O", CultureInfo.InvariantCulture)
        };
    });
    return Results.Ok(resp ?? new { ok = true });
}).RequireAuthorization();

app.MapPost(ApiRoutes.BookCancel, (CancelBookingInput f, HttpContext c) => {
    int cancelledCount = 0;
    bool endedEarly = false;
    long nextVer = 0;
    string nextUpdatedAt = "";
    db.Change(s => {
        var now = CampusClock.Now;
        s.SweepExpiredBookings(now);
        var i = s.Bookings.FindIndex(b => b.Id == f.Id);
        Store.Check(i >= 0, "预约记录不存在");
        var b = s.Bookings[i];
        var callerName = c.User.Identity?.Name ?? "";
        var caller = s.FindUser(callerName);
        bool isOwner = string.Equals(b.Owner, callerName, StringComparison.OrdinalIgnoreCase);
        bool isAdmin = c.User.IsInRole("admin");
        bool canScopeRevoke = !isOwner && caller != null && s.CanApproveBooking(caller, b, now);
        Store.Permit(isOwner || isAdmin || canScopeRevoke, "无权取消他人预约");

        var reason = (f.Reason ?? "").Trim();
        Store.Check(reason.Length <= 300, "取消原因不能超过 300 字");
        // A11: 管理员或审核人代取消他人预约必须填写原因
        if (!isOwner) {
            Store.Check(reason.Length >= 2, "代取消他人预约须填写不少于 2 字的原因说明");
        }

        bool cancelSeries = f.CancelSeries == true && !string.IsNullOrEmpty(b.SeriesId);
        var effStatus = s.EffectiveBookingStatus(b, now);
        if (!cancelSeries) {
            Store.Check(effStatus is "待审核" or "已通过" or "需补充说明", "仅待审核、需补充说明或已通过的预约可取消");
            Store.Check(!State.BookingEnded(b, now), "预约时段已结束，不能再取消");
        }

        var freedSlots = new HashSet<(string Room, DateOnly Date)>();
        if (cancelSeries) {
            for (int k = 0; k < s.Bookings.Count; k++) {
                var item = s.Bookings[k];
                var itemSt = s.EffectiveBookingStatus(item, now);
                if (item.SeriesId == b.SeriesId
                    && string.Equals(item.Owner, b.Owner, StringComparison.OrdinalIgnoreCase)
                    && (isOwner || isAdmin || (caller != null && s.CanApproveBooking(caller, item, now)))
                    && itemSt is "待审核" or "已通过" or "需补充说明"
                    && !State.BookingEnded(item, now)) {
                    s.Bookings[k] = item with { Status = "已取消", ReviewReason = reason };
                    s.ResolveTodoNotifications("booking", item.Id.ToString(), now);
                    s.RecordBookingEvent("booking", item.Id, "cancel", itemSt, "已取消", callerName, caller?.Role ?? "", reason, now);
                    freedSlots.Add((item.Room, item.Date));
                    cancelledCount++;
                }
            }
            Store.Check(cancelledCount > 0, "这组周期预约没有可取消的记录");
            if (!isOwner) {
                s.TryNotifyUser(b.Owner, "booking", "周期预约已被管理员整组取消",
                    $"您预约的 {s.RoomLabel(b.Room)} 周期预约（共 {cancelledCount} 周）已被取消释放（原因：{reason}）。", "bookings", b.Id.ToString());
            }
        } else {
            var slotStart = State.SlotTimestamp(b.Date, b.Start);
            var slotEnd = State.SlotTimestamp(b.Date, b.End);
            // A7: 已开始的已通过预约取消时转为「提前结束释放剩余时段」，避免浪费未用时长
            if (effStatus == "已通过" && now >= slotStart && now < slotEnd) {
                var localNow = now.ToOffset(CampusClock.ZoneOffset);
                int nowMin = localNow.Hour * 60 + localNow.Minute;
                int newEnd = Math.Clamp(Math.Max(b.Start + 5, nowMin), b.Start + 5, b.End);
                var ts = now.ToString("O", CultureInfo.InvariantCulture);
                s.Bookings[i] = b with {
                    End = newEnd,
                    CheckedInAt = string.IsNullOrEmpty(b.CheckedInAt) ? ts : b.CheckedInAt,
                    ReviewReason = reason.Length > 0 ? $"提前结束：{reason}" : $"已于 {State.FormatClock(newEnd)} 提前结束释放剩余时段"
                };
                s.RecordBookingEvent("booking", b.Id, "early_end", "已通过", "已通过", callerName, caller?.Role ?? "", $"开始后提前释放至 {State.FormatClock(newEnd)}", now);
                endedEarly = true;
            } else {
                s.Bookings[i] = b with { Status = "已取消", ReviewReason = reason };
                s.ResolveTodoNotifications("booking", b.Id.ToString(), now);
                s.RecordBookingEvent("booking", b.Id, "cancel", effStatus, "已取消", callerName, caller?.Role ?? "", reason, now);
            }
            freedSlots.Add((b.Room, b.Date));
            cancelledCount = 1;
            if (!isOwner) {
                s.TryNotifyUser(b.Owner, "booking", "预约已被审核人/管理员取消",
                    $"您预约的 {s.RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {State.FormatClock(b.Start)}-{State.FormatClock(b.End)}）已被取消释放（原因：{reason}）。", "bookings", b.Id.ToString());
            }
        }

        s.RecordAudit(callerName, caller?.Role ?? (isAdmin ? "admin" : ""), endedEarly ? "booking.early_end" : "booking.cancel", "booking", b.Id.ToString(),
            $"{(endedEarly ? "提前结束释放" : "取消")}预约 {s.RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {State.FormatClock(b.Start)}-{State.FormatClock(b.End)}，申请人 {b.Owner}，共 {cancelledCount} 条{(reason.Length > 0 ? $"，原因：{reason}" : "")}）");
        foreach (var (rm, dt) in freedSlots) {
            s.PromoteWaitlistForRoomDate(rm, dt, now);
        }
        s.TouchVersion();
        nextVer = s.Version;
        nextUpdatedAt = s.UpdatedAt;
    }, bumpVersion: false);

    return Results.Ok(new { version = nextVer, updatedAt = nextUpdatedAt, cancelledCount, endedEarly });
}).RequireAuthorization();

// A25: Server-persisted personal booking templates (replaces local-only fake default templates & cross-device drift)
app.MapPost(ApiRoutes.BookTemplate, (BookingTemplateInput f, HttpContext c) => {
    var now = CampusClock.Now;
    object? resp = null;
    db.Change(s => {
        var callerName = c.User.Identity?.Name ?? "";
        var caller = s.FindUser(callerName);
        Store.Permit(caller != null && caller.IsActive, "当前账号不可用");
        Store.Permit(caller!.Role != "observer", "只读观察员不可保存预约模板");

        var action = string.IsNullOrWhiteSpace(f.Action) ? "upsert" : f.Action.Trim().ToLowerInvariant();
        if (action == "delete") {
            var id = (f.Id ?? "").Trim();
            Store.Check(id.Length > 0, "请指定要删除的模板 ID");
            int removed = s.BookingTemplates.RemoveAll(t => string.Equals(t.Id, id, StringComparison.OrdinalIgnoreCase) && string.Equals(t.Owner, caller.Name, StringComparison.OrdinalIgnoreCase));
            Store.Check(removed > 0, "模板不存在或无权删除");
            resp = new { ok = true, action = "delete", id };
            return;
        }

        Store.Text(f.Title, max: 64, label: "模板名称");
        var roomObj = s.Rooms.FirstOrDefault(r => r.Id == (f.RoomId ?? "").Trim());
        Store.Check(roomObj != null && s.IsBookableRoom(roomObj), "模板所选教室不存在或不开放预约");
        int start = f.Start ?? s.OpenStartMinutes;
        int end = f.End ?? Math.Min(s.OpenEndMinutes, start + 90);
        Store.Slot(start, end);
        Store.Check(start >= s.OpenStartMinutes && end <= s.OpenEndMinutes, $"模板时段须在开放时间 {State.FormatClock(s.OpenStartMinutes)}-{State.FormatClock(s.OpenEndMinutes)} 内");
        var cleanPurpose = State.StripBookingSystemSuffix(f.Purpose);
        Store.Text(cleanPurpose, max: 260, label: "模板用途");
        var mode = s.EffectiveRoomBookingMode(roomObj!);
        int attendees = mode == "seat" ? 1 : Math.Clamp(f.AttendeeCount ?? 1, 1, roomObj!.Capacity);

        var idKey = string.IsNullOrWhiteSpace(f.Id) ? Guid.NewGuid().ToString("N")[..12] : f.Id.Trim();
        Store.Check(idKey.Length is >= 2 and <= 64, "模板 ID 长度无效");
        var idx = s.BookingTemplates.FindIndex(t => string.Equals(t.Id, idKey, StringComparison.OrdinalIgnoreCase) && string.Equals(t.Owner, caller.Name, StringComparison.OrdinalIgnoreCase));
        if (idx < 0) {
            int myCount = s.BookingTemplates.Count(t => string.Equals(t.Owner, caller.Name, StringComparison.OrdinalIgnoreCase));
            Store.Check(myCount < 12, "每人最多保存 12 个常用预约模板，请先删除旧模板");
            var created = new BookingTemplate(idKey, caller.Name, f.Title!.Trim(), roomObj!.Id, start, end, cleanPurpose, attendees, now);
            s.BookingTemplates.Add(created);
            resp = new { ok = true, action = "create", template = created };
        } else {
            var updated = new BookingTemplate(s.BookingTemplates[idx].Id, caller.Name, f.Title!.Trim(), roomObj!.Id, start, end, cleanPurpose, attendees, now);
            s.BookingTemplates[idx] = updated;
            resp = new { ok = true, action = "update", template = updated };
        }
    });
    return Results.Ok(resp ?? new { ok = true });
}).RequireAuthorization();

// Join Waitlist when a room slot is full/occupied; unified with EvaluateRoomAvailability, queueRank, max-2 same-time cross-room cap, and confirmation window promotion (A14-A17)
app.MapPost(ApiRoutes.Waitlist, (BookingInput f, HttpContext c) => {
    var now = CampusClock.Now;
    object? resp = null;
    db.Change(s => {
        var callerUser = s.FindUser(c.User.Identity?.Name);
        Store.Permit(callerUser != null && callerUser.IsActive, "当前账号不可用");
        Store.Permit(callerUser!.Role != "observer", "只读观察员账号仅限浏览与统计查阅，不可加入教室候补队列");
        s.SweepExpiredBookings(now);

        var (nsCnt, cdUntil) = s.GetUserNoShowStatus(callerUser.Name, now);
        if (cdUntil.HasValue && callerUser.Role != "admin") {
            throw new InvalidDataException($"您近 30 天内有 {nsCnt} 次未签到爽约记录，冷却期至 {cdUntil.Value:yyyy-MM-dd}，期间暂停加入候补");
        }

        var roomObj = s.Rooms.FirstOrDefault(r => r.Id == f.Room);
        Store.Check(roomObj != null, "教室不存在");
        var mode = s.EffectiveRoomBookingMode(roomObj!);
        int reqSeats = mode == "seat" ? 1 : (f.AttendeeCount ?? 1);
        var cleanPurpose = State.StripBookingSystemSuffix(f.Purpose);
        Store.Text(cleanPurpose, max: 260, label: "候补用途");

        var avail = s.EvaluateRoomAvailability(roomObj, f.Date, f.Start, f.End, now,
            requestedSeats: reqSeats,
            enforceTimeAndHorizonRules: true,
            allowAdminOverride: callerUser.Role == "admin" && f.AdminOverride == true,
            enforceExamRule: true);
        if (avail.Available) {
            throw new InvalidDataException(mode == "seat"
                ? $"当前时段尚有 {avail.RemainingSeats}/{avail.Capacity} 个空闲座位，可直接预约无需候补"
                : "当前时段处于空闲状态，可直接提交预约无需候补");
        }
        Store.Check(avail.CanWaitlist, avail.Reason);

        var owner = callerUser.Name;
        // A16: 本人同时间段在任意房间已有预约时不允许再候补
        Store.Check(!s.Bookings.Any(b => string.Equals(b.Owner, owner, StringComparison.OrdinalIgnoreCase) && b.Date == f.Date && b.Start < f.End && b.End > f.Start && s.IsBookingOccupying(b, now)),
            "您在该时段已有生效或待审预约，不可同时段重复候补");
        Store.Check(!s.Waitlists.Any(w => string.Equals(w.Owner, owner, StringComparison.OrdinalIgnoreCase) && w.Status is "候补中" or "待确认递补" && w.Room == f.Room && w.Date == f.Date && w.Start < f.End && w.End > f.Start),
            "您已在该房间同时段的候补队列中");
        // A16: 同时间段跨房间最多候补 2 间
        var sameTimeWaitCount = s.Waitlists.Count(w => string.Equals(w.Owner, owner, StringComparison.OrdinalIgnoreCase) && w.Status is "候补中" or "待确认递补" && w.Date == f.Date && w.Start < f.End && w.End > f.Start);
        Store.Check(sameTimeWaitCount < 2, "同一时间段最多同时候补 2 间教室，其中一间确认递补后其余重叠候补将自动取消");
        var myWaitCount = s.Waitlists.Count(w => string.Equals(w.Owner, owner, StringComparison.OrdinalIgnoreCase) && w.Status is "候补中" or "待确认递补");
        Store.Check(myWaitCount < 5, "每人最多同时保留 5 条活跃候补申请");

        var wid = Guid.NewGuid();
        var entry = new WaitlistEntry(wid, f.Room, f.Date, f.Start, f.End, cleanPurpose, owner, "候补中", now, reqSeats, "", "");
        s.Waitlists.Add(entry);
        s.RecordBookingEvent("waitlist", wid, "waitlist_join", "", "候补中", owner, callerUser.Role, cleanPurpose, now);
        var (rank, total) = s.GetWaitlistQueuePosition(entry, now);
        s.TryNotifyUser(owner, "booking", "已加入教室候补队列",
            $"您已加入 {s.RoomLabel(f.Room)}（{f.Date:yyyy-MM-dd} {State.FormatClock(f.Start)}-{State.FormatClock(f.End)}）候补队列，当前排第 {rank}/{total} 位；一旦释放空位将向您发送限时确认通知。",
            "bookings", wid.ToString());
        resp = new { ok = true, id = wid, queueRank = rank, queueTotal = total, serverTime = now.ToString("O", CultureInfo.InvariantCulture) };
    });
    return Results.Ok(resp ?? new { ok = true });
}).RequireAuthorization();

// A14 + A16: Confirm or decline a waitlist promotion offer within the confirmation window
app.MapPost(ApiRoutes.WaitlistConfirm, (WaitlistConfirmInput f, HttpContext c) => {
    var now = CampusClock.Now;
    object? resp = null;
    db.Change(s => {
        var caller = s.FindUser(c.User.Identity?.Name);
        Store.Permit(caller != null && caller.IsActive, "当前账号不可用");
        Store.Permit(caller!.Role != "observer", "只读观察员账号不可确认或放弃候补预约");
        s.SweepExpiredBookings(now);
        var (created, autoCancelled) = s.ConfirmWaitlistOffer(f.Id, f.Decision ?? "confirm", caller!, now);
        resp = new {
            ok = true,
            decision = (f.Decision ?? "confirm").Trim().ToLowerInvariant(),
            bookingId = created?.Id,
            bookingStatus = created?.Status ?? "",
            autoCancelledOverlapWaitlists = autoCancelled,
            message = created != null
                ? $"递补确认成功！预约已{(created.Status == "已通过" ? "自动生效" : "进入审核")}{(autoCancelled > 0 ? $"，并自动取消 {autoCancelled} 条同时段其他候补" : "")}"
                : "已放弃本次递补，名额已顺延给下一位候补人",
            serverTime = now.ToString("O", CultureInfo.InvariantCulture)
        };
    });
    return Results.Ok(resp ?? new { ok = true });
}).RequireAuthorization();

app.MapPost(ApiRoutes.WaitlistCancel, (IdInput f, HttpContext c) => db.Change(s => {
    var now = CampusClock.Now;
    var i = s.Waitlists.FindIndex(w => w.Id == f.Id);
    Store.Check(i >= 0 && s.Waitlists[i].Status is "候补中" or "待确认递补", "候补记录不存在或状态已变化");
    var caller = c.User.Identity?.Name ?? "";
    var callerAcc = s.FindUser(caller);
    Store.Permit(c.User.IsInRole("admin") || string.Equals(s.Waitlists[i].Owner, caller, StringComparison.OrdinalIgnoreCase), "无权取消他人候补");
    var w = s.Waitlists[i];
    var prevSt = w.Status;
    s.Waitlists[i] = w with { Status = "已取消", OfferedUntil = "" };
    s.ResolveTodoNotifications("waitlist", w.Id.ToString(), now);
    s.RecordBookingEvent("waitlist", w.Id, "waitlist_cancel", prevSt, "已取消", caller, callerAcc?.Role ?? "", "主动取消候补", now);
    s.PromoteWaitlistForRoomDate(w.Room, w.Date, now);
})).RequireAuthorization();

// B7 / B11 / B13 / D3: Enhanced repair submission with rate-limit, duplicate follow target, and scoped maintainer routing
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
    Guid dupId = Guid.Empty;
    bool blockedByDup = false;
    long nextVer = 0;
    string nextUpdatedAt = "";
    var owner = c.User.Identity!.Name!;
    if (!RateGuard.Allow($"repair:user:{owner.ToLowerInvariant()}", maxCount: 5, windowSeconds: 3600)) {
        return Results.Json(new { error = "报修提交过于频繁（每小时最多 5 单），若为同一故障请直接关注现有工单" }, statusCode: 429);
    }

    db.Change(s => {
        var now = CampusClock.Now;
        var callerUser = s.FindUser(owner);
        Store.Permit(callerUser != null && callerUser.IsActive, "当前账号不可用");
        Store.Permit(callerUser!.Role != "observer", "只读观察员账号仅限浏览与统计查阅，不可提交设施报修工单");
        Store.Check(
            s.Buildings.Any(b => b.Id == f.Building)
            && (room == "" || s.Rooms.Any(r => r.Id == room && r.Building == f.Building)),
            "报修位置无效");
        var openDups = s.Repairs
            .Where(r => r.Building == f.Building && r.Room == room && !State.IsRepairTerminal(r.Status))
            .OrderByDescending(r => r.Created)
            .ToList();
        if (openDups.Count > 0 && f.AllowDuplicate != true) {
            blockedByDup = true;
            dupCount = openDups.Count;
            dupNote = openDups[0].Note;
            dupId = openDups[0].Id;
            return;
        }
        var repairId = Guid.NewGuid();
        var initScope = string.IsNullOrEmpty(room) ? "building" : "room";
        var created = new Repair(repairId, f.Building, room, f.Note.Trim(), owner, now, "待处理", "", category, urgency, photo, 0, "", ImpactScope: initScope);
        s.Repairs.Add(created);
        s.RecordRepairEvent(repairId, "create", "", "待处理", owner, callerUser.Role, $"提交报修（{category} / {urgency}）", now);
        var loc = room == "" ? s.BuildingLabel(f.Building) : s.RoomLabel(room);
        var urgPrefix = urgency == "一般" ? "" : $"【{urgency}】";
        s.NotifyRepairScopedMaintainers(created, $"{urgPrefix}新设施报修工单（{category}）", $"{owner} 提交报修（{loc}）：{f.Note.Trim()}", now, excludeUser: owner);
        s.RecordAudit(owner, callerUser.Role, "repair.create", "repair", repairId.ToString(), $"提交设施报修「{loc} · {category}/{urgency}」");
        s.TouchVersion();
        nextVer = s.Version;
        nextUpdatedAt = s.UpdatedAt;
    }, bumpVersion: false);

    if (blockedByDup) {
        return Results.Json(new {
            error = $"该位置当前已有 {dupCount} 条未完成的报修工单（如：{dupNote}），建议直接关注现有工单或确认后「仍然提交」。",
            duplicate = true,
            duplicateCount = dupCount,
            existingId = dupId,
            existingNote = dupNote
        }, statusCode: 409);
    }
    return Results.Ok(new { version = nextVer, updatedAt = nextUpdatedAt });
}).RequireAuthorization();

// B3, B6, B7, B11, B12: Reporter / follower / maintainer ticket interactions (follow, message, photo, cancel, confirm, reopen)
app.MapPost(ApiRoutes.RepairAction, (RepairActionInput f, HttpContext c) => {
    var now = CampusClock.Now;
    object? resp = null;
    db.Change(s => {
        var caller = s.FindUser(c.User.Identity?.Name);
        Store.Permit(caller != null && caller.IsActive, "当前账号不可用");
        Store.Permit(caller!.Role != "observer", "只读观察员不可执行工单写操作");
        var i = s.Repairs.FindIndex(r => r.Id == f.Id);
        Store.Check(i >= 0, "报修工单不存在");
        var cur = s.Repairs[i];
        var action = (f.Action ?? "").Trim().ToLowerInvariant();
        bool isAdmin = caller.Role == "admin";
        bool isOwner = string.Equals(cur.Owner, caller.Name, StringComparison.OrdinalIgnoreCase);
        bool isAssignee = !string.IsNullOrEmpty(cur.AssigneeId) && string.Equals(cur.AssigneeId, caller.Name, StringComparison.OrdinalIgnoreCase);
        var loc = string.IsNullOrEmpty(cur.Room) ? s.BuildingLabel(cur.Building) : s.RoomLabel(cur.Room);

        switch (action) {
            case "follow": {
                Store.Check(!State.IsRepairTerminal(cur.Status), "已完结工单无需关注");
                if (!s.IsRepairFollower(caller.Name, cur.Id)) {
                    s.RepairFollowers.Add(new RepairFollower($"{cur.Id:N}:{caller.Name.ToLowerInvariant()}", cur.Id.ToString(), caller.Name, now));
                    s.RecordRepairEvent(cur.Id, "follow", cur.Status, cur.Status, caller.Name, caller.Role, "关注同位置报修进度", now);
                }
                resp = new { ok = true, action = "follow", message = "已关注该报修工单，后续维修进度将同步通知您" };
                break;
            }
            case "unfollow": {
                s.RepairFollowers.RemoveAll(fl => string.Equals(fl.RepairId, cur.Id.ToString(), StringComparison.OrdinalIgnoreCase) && string.Equals(fl.AccountId, caller.Name, StringComparison.OrdinalIgnoreCase));
                resp = new { ok = true, action = "unfollow", message = "已取消关注该工单" };
                break;
            }
            case "message": {
                Store.Permit(s.CanViewRepair(caller, cur, now), "无权在该工单留言");
                Store.Check(!State.IsRepairTerminal(cur.Status), "工单已终结，不可继续留言");
                Store.Text(f.Body, max: 500, label: "留言内容");
                s.RepairMessages.Add(new RepairMessage(Guid.NewGuid(), cur.Id.ToString(), caller.Name, caller.Role, f.Body!.Trim(), now));
                s.NotifyRepairStakeholders(cur, $"报修工单新留言（{loc}）", $"{(string.IsNullOrWhiteSpace(caller.RealName) ? caller.Name : caller.RealName)}：{f.Body!.Trim()}", excludeUser: caller.Name);
                resp = new { ok = true, action = "message", message = "留言已发送" };
                break;
            }
            case "photo": {
                Store.Permit(isOwner || isAssignee || isAdmin || s.IsRepairFollower(caller.Name, cur.Id), "仅报修人、关注者、处理人或管理员可补充照片");
                Store.Check(!State.IsRepairTerminal(cur.Status), "工单已终结，不可补充照片");
                var pData = (f.PhotoData ?? "").Trim();
                Store.Check(pData.Length > 0 && pData.Length <= 320_000 && RepairPhoto.IsValid(pData), "照片须为 JPG/PNG/WebP 格式且不超过 240KB");
                int existingCnt = s.RepairPhotos.Count(p => string.Equals(p.RepairId, cur.Id.ToString(), StringComparison.OrdinalIgnoreCase));
                Store.Check(existingCnt < 4, "每条工单最多补充 4 张附加照片");
                var pKind = string.Equals(f.PhotoKind, "after", StringComparison.OrdinalIgnoreCase) ? "after" : "before";
                var pid = Guid.NewGuid();
                s.RepairPhotos.Add(new RepairPhotoItem(pid, cur.Id.ToString(), pKind, caller.Name, pData, now));
                s.RecordRepairEvent(cur.Id, "photo", cur.Status, cur.Status, caller.Name, caller.Role, pKind == "after" ? "上传完工现场照片" : "补充故障现场照片", now);
                resp = new { ok = true, action = "photo", photoId = pid, message = "照片已上传" };
                break;
            }
            case "cancel": {
                Store.Permit(isOwner || isAdmin, "仅报修提交人本人或管理员可撤销未开工工单");
                Store.Check(cur.Status is "待处理" or "已接单", "仅待处理或尚未开工的工单可取消");
                var reason = (f.Reason ?? "").Trim();
                Store.Check(reason.Length <= 300, "取消说明不能超过 300 字");
                s.Repairs[i] = cur with { Status = "已取消", StatusReason = reason, Version = cur.Version + 1 };
                s.ResolveTodoNotifications("repair", cur.Id.ToString(), now);
                s.RecordRepairEvent(cur.Id, "cancel", cur.Status, "已取消", caller.Name, caller.Role, reason.Length > 0 ? reason : "报修人主动取消", now);
                s.NotifyRepairStakeholders(cur, $"报修工单已取消（{loc}）", $"工单「{loc} · {cur.Note}」已被取消{(reason.Length > 0 ? $"（说明：{reason}）" : "")}。", excludeUser: caller.Name);
                s.SweepAndPromoteAllWaitlists(now);
                resp = new { ok = true, action = "cancel", message = "报修工单已取消" };
                break;
            }
            case "confirm": {
                Store.Permit(isOwner || isAdmin, "仅报修人本人或管理员可确认完工验收");
                Store.Check(cur.Status == "待验收", "仅「待验收」状态的工单可执行完工确认");
                s.Repairs[i] = cur with {
                    Status = "已完成",
                    ConfirmedAt = now.ToString("O", CultureInfo.InvariantCulture),
                    ConfirmedBy = caller.Name,
                    Version = cur.Version + 1
                };
                s.ResolveTodoNotifications("repair", cur.Id.ToString(), now);
                s.RecordRepairEvent(cur.Id, "confirm", "待验收", "已完成", caller.Name, caller.Role, "确认修复完工验收通过", now);
                s.NotifyRepairStakeholders(s.Repairs[i], $"报修工单已确认验收（{loc}）", $"工单「{loc} · {cur.Note}」已确认修复完成。", excludeUser: caller.Name);
                s.RecordAudit(caller.Name, caller.Role, "repair.confirm", "repair", cur.Id.ToString(), $"确认报修工单完工验收「{loc}」");
                resp = new { ok = true, action = "confirm", message = "已确认验收完成，欢迎提交满意度评价" };
                break;
            }
            case "reopen": {
                Store.Permit(isOwner || isAdmin, "仅报修人本人或管理员可发起重开工单");
                Store.Check(cur.Status is "待验收" or "已完成", "仅待验收或近期已完成的工单可重开");
                if (cur.Status == "已完成" && State.TryParseGrantExpiry(cur.ConfirmedAt, out var cAt)) {
                    Store.Check(now <= cAt.AddDays(7), "已验收超过 7 天的工单请重新提交新报修");
                }
                var reason = (f.Reason ?? "").Trim();
                Store.Check(reason.Length is >= 2 and <= 300, "重开工单须填写 2 至 300 字故障未彻底修复说明");
                var prevSt = cur.Status;
                s.Repairs[i] = cur with {
                    Status = "已重开",
                    StatusReason = reason,
                    ExpectedEnd = now.AddHours(4).ToString("O", CultureInfo.InvariantCulture),
                    CompletedAt = "",
                    ConfirmedAt = "",
                    ConfirmedBy = "",
                    Version = cur.Version + 1
                };
                s.RecordRepairEvent(cur.Id, "reopen", prevSt, "已重开", caller.Name, caller.Role, reason, now);
                if (!string.IsNullOrEmpty(cur.AssigneeId)) {
                    s.Notify(cur.AssigneeId, "repair", $"报修工单重开待复修（{loc}）",
                        $"报修人反馈「{loc} · {cur.Note}」需重开复修：{reason}",
                        "repairs", cur.Id.ToString(), refType: "repair", refId: cur.Id.ToString(),
                        dedupKey: $"repair-reopen:{cur.Id}:{cur.Version + 1}:{cur.AssigneeId.ToLowerInvariant()}",
                        isTodo: true, priority: cur.Urgency == "紧急" ? "critical" : "high",
                        actorId: caller.Name, nowOverride: now);
                    // 避免对 AssigneeId 重复发送，仅通知其他关注者（及代操作时的报修人）
                    foreach (var fl in s.RepairFollowers.Where(x => string.Equals(x.RepairId, cur.Id.ToString(), StringComparison.OrdinalIgnoreCase)).ToList()) {
                        if (!string.Equals(fl.AccountId, caller.Name, StringComparison.OrdinalIgnoreCase)
                            && !string.Equals(fl.AccountId, cur.AssigneeId, StringComparison.OrdinalIgnoreCase)) {
                            s.TryNotifyUser(fl.AccountId, "repair", $"报修工单已被重开（{loc}）", $"报修人反馈「{loc} · {cur.Note}」需重开复修：{reason}", "repairs", cur.Id.ToString());
                        }
                    }
                    if (!isOwner) {
                        s.TryNotifyUser(cur.Owner, "repair", $"报修工单已被重开（{loc}）", $"管理员已重开工单「{loc} · {cur.Note}」：{reason}", "repairs", cur.Id.ToString());
                    }
                } else {
                    s.NotifyRepairScopedMaintainers(s.Repairs[i], $"报修工单重开待认领（{loc}）",
                        $"报修人反馈「{loc} · {cur.Note}」需重开复修：{reason}", now, excludeUser: caller.Name);
                    s.NotifyRepairStakeholders(s.Repairs[i], $"报修工单已被重开（{loc}）", $"报修人反馈「{loc} · {cur.Note}」需重开复修：{reason}", excludeUser: caller.Name);
                }
                s.RecordAudit(caller.Name, caller.Role, "repair.reopen", "repair", cur.Id.ToString(), $"重开报修工单「{loc}」：{reason}");
                resp = new { ok = true, action = "reopen", message = "已重开工单并通知原处理人复修" };
                break;
            }
            default:
                throw new InvalidDataException($"不支持的工单操作：{action}");
        }
    });
    return Results.Ok(resp ?? new { ok = true });
}).RequireAuthorization();

// B1 + B2: Reporter-only rating (editable within 7 days, NO admin proxy rating), maintainer reply, and admin void
app.MapPost(ApiRoutes.RepairRate, (RepairRateInput f, HttpContext c) => {
    var now = CampusClock.Now;
    object? resp = null;
    db.Change(s => {
        var i = s.Repairs.FindIndex(r => r.Id == f.Id);
        Store.Check(i >= 0, "报修工单不存在");
        var cur = s.Repairs[i];
        var caller = s.FindUser(c.User.Identity?.Name);
        Store.Permit(caller != null && caller.IsActive, "当前账号不可用");
        Store.Permit(caller!.Role != "observer", "只读观察员账号不可提交或修改报修评价");
        var action = string.IsNullOrWhiteSpace(f.Action) ? "rate" : f.Action.Trim().ToLowerInvariant();
        var loc = string.IsNullOrEmpty(cur.Room) ? s.BuildingLabel(cur.Building) : s.RoomLabel(cur.Room);

        if (action == "void") {
            Store.Permit(caller!.Role == "admin", "仅系统管理员可作废异常评价");
            Store.Check(cur.Rating > 0, "该工单暂无可作废的评价");
            var reason = (f.Reason ?? "").Trim();
            Store.Check(reason.Length is >= 2 and <= 300, "作废异常评价须填写 2 至 300 字原因说明");
            s.Repairs[i] = cur with { Rating = 0, Feedback = "", RatingSource = "voided", RatingReply = "", RatingReplyBy = "", RatingReplyAt = "", Version = cur.Version + 1 };
            s.RecordRepairEvent(cur.Id, "void_rating", cur.Status, cur.Status, caller.Name, caller.Role, $"作废异常评价：{reason}", now);
            s.TryNotifyUser(cur.Owner, "repair", "您的报修评价已被管理员作废（可重新评价）", $"工单「{loc}」原评价已被作废（原因：{reason}），您可重新提交真实评价。", "repairs", cur.Id.ToString());
            s.RecordAudit(caller.Name, caller.Role, "repair.rating_void", "repair", cur.Id.ToString(), $"作废报修工单「{loc}」评价：{reason}");
            resp = new { ok = true, action = "void", message = "已作废该评价，报修人可重新提交评价" };
            return;
        }

        if (action == "reply") {
            bool isAssignee = !string.IsNullOrEmpty(cur.AssigneeId) && string.Equals(cur.AssigneeId, caller!.Name, StringComparison.OrdinalIgnoreCase);
            Store.Permit(isAssignee || caller!.Role == "admin", "仅完工处理人或管理员可回应工单评价");
            Store.Check(cur.Rating > 0, "报修人尚未提交评价，无法回应");
            var reply = (f.Reply ?? f.Feedback ?? "").Trim();
            Store.Check(reply.Length is >= 2 and <= 500, "维修回应须为 2 至 500 字");
            s.Repairs[i] = cur with {
                RatingReply = reply,
                RatingReplyBy = caller!.Name,
                RatingReplyAt = now.ToString("O", CultureInfo.InvariantCulture),
                Version = cur.Version + 1
            };
            s.RecordRepairEvent(cur.Id, "reply_rating", cur.Status, cur.Status, caller!.Name, caller!.Role, reply, now);
            s.TryNotifyUser(cur.Owner, "repair", "维修方已回应您的报修评价", $"处理人对您关于「{loc}」的评价作出回应：{reply}", "repairs", cur.Id.ToString());
            resp = new { ok = true, action = "reply", message = "已提交维修方回应" };
            return;
        }

        // B1: 严格禁止管理员代评（仅报修人本人可提交或 7 天内修改评价）
        Store.Permit(string.Equals(cur.Owner, caller!.Name, StringComparison.OrdinalIgnoreCase), "评价仅限报修人本人提交，管理员不可代评（仅支持异常评价作废）");
        Store.Check(cur.Status == "已完成", "仅已确认验收完成的报修工单可提交评价");
        if (cur.Rating > 0 && State.TryParseGrantExpiry(cur.ConfirmedAt, out var cAt)) {
            Store.Check(now <= cAt.AddDays(7), "确认验收超过 7 天后不可再修改评价");
        }
        Store.Check(f.Rating is >= 1 and <= 5, "请明确选择 1 至 5 星评分");
        var fb = (f.Feedback ?? "").Trim();
        Store.Check(fb.Length <= 500, "评价说明不能超过 500 字");
        bool isEdit = cur.Rating > 0;
        s.Repairs[i] = cur with { Rating = f.Rating, Feedback = fb, RatingSource = "reporter", Version = cur.Version + 1 };
        s.RecordRepairEvent(cur.Id, isEdit ? "edit_rating" : "rate", cur.Status, cur.Status, caller.Name, caller.Role, $"{f.Rating}星{(fb.Length > 0 ? $"：{fb}" : "")}", now);
        // §8.7: 评价与低分只发处理人与对应 Scope 管理员（不广播全校）
        if (!string.IsNullOrEmpty(cur.AssigneeId)) {
            s.TryNotifyUser(cur.AssigneeId, "repair", $"报修工单收到 {f.Rating} 星评价", $"{caller.Name} 对您完成的「{loc} · {cur.Note}」给出了 {f.Rating} 星评价{(fb.Length > 0 ? $"：{fb}" : "")}。", "repairs", cur.Id.ToString());
        }
        if (f.Rating <= 2) {
            foreach (var adm in s.Users.Where(u => u.IsActive && u.Role == "admin" && !string.Equals(u.Name, caller.Name, StringComparison.OrdinalIgnoreCase)).ToList()) {
                s.TryNotifyUser(adm.Name, "repair", $"【低分预警】报修工单收到 {f.Rating} 星评价", $"工单「{loc} · {cur.Note}」（处理人：{(string.IsNullOrEmpty(cur.AssigneeId) ? "未指派" : cur.AssigneeId)}）收到 {f.Rating} 星评价{(fb.Length > 0 ? $"：{fb}" : "")}。", "repairs", cur.Id.ToString());
            }
        }
        resp = new { ok = true, action = "rate", rating = f.Rating, message = isEdit ? "评价已更新" : $"感谢您的 {f.Rating} 星评价" };
    });
    return Results.Ok(resp ?? new { ok = true });
}).RequireAuthorization();

static (AnnouncementTarget[] Targets, string PrimaryScope, string PrimaryValue, string PublishAt, string ExpiresAt) ValidateAnnouncementTargeting(
    State s,
    AnnouncementTarget[]? rawTargets,
    string? rawScope,
    string? rawValue,
    string? rawPub,
    string? rawExp) {
    var inputList = new List<AnnouncementTarget>();
    if (rawTargets != null && rawTargets.Length > 0) {
        inputList.AddRange(rawTargets);
    } else {
        var sc = State.NormalizeAnnouncementTargetType(rawScope);
        Store.Check(!string.IsNullOrEmpty(sc), "投放范围须为 allLoggedIn（全校登录师生）、public（公开访客）、department（院系）、grade（年级）、class（班级）或 role（角色）");
        var v = (rawValue ?? "").Trim();
        var ids = sc is "allLoggedIn" or "public" || string.IsNullOrEmpty(v)
            ? Array.Empty<string>()
            : v.Split([',', '，', ';'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        inputList.Add(new AnnouncementTarget(sc, ids));
    }

    var validGrades = s.Classes
        .Where(c => c.Active == 1 && !string.IsNullOrWhiteSpace(c.Grade))
        .Select(c => c.Grade.Trim())
        .Distinct(StringComparer.OrdinalIgnoreCase)
        .ToDictionary(g => g, g => g, StringComparer.OrdinalIgnoreCase);

    var merged = new Dictionary<string, List<string>>(StringComparer.OrdinalIgnoreCase);
    foreach (var item in inputList) {
        var kind = State.NormalizeAnnouncementTargetType(item.TargetType);
        Store.Check(!string.IsNullOrEmpty(kind), $"不支持的公告投放目标类型：{item.TargetType}");
        if (kind is "public" or "allLoggedIn") {
            merged[kind] = [];
            continue;
        }
        var rawIds = (item.TargetIds ?? []).Where(x => !string.IsNullOrWhiteSpace(x)).Select(x => x.Trim()).Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        Store.Check(rawIds.Length > 0, $"投放目标「{kind}」至少需要选择一项具体对象");
        if (!merged.TryGetValue(kind, out var bucket)) merged[kind] = bucket = [];
        foreach (var id in rawIds) {
            switch (kind) {
                case "department": {
                    var dept = s.ResolveAssignableDepartmentStrict(id);
                    if (!bucket.Contains(dept.Id, StringComparer.OrdinalIgnoreCase)) bucket.Add(dept.Id);
                    break;
                }
                case "class": {
                    var cls = s.ResolveClass(id);
                    Store.Check(cls != null && cls.Active == 1, $"定向班级不存在或已停用：{id}");
                    if (!bucket.Contains(cls!.Id, StringComparer.OrdinalIgnoreCase)) bucket.Add(cls.Id);
                    break;
                }
                case "grade": {
                    // B16: 年级必须严格命中现有在册班级 Grade 去重值，禁止自由文本拼写失误
                    var cleanGrade = id.TrimEnd('级');
                    if (validGrades.TryGetValue(id, out var canonical) || validGrades.TryGetValue(cleanGrade, out canonical)) {
                        if (!bucket.Contains(canonical, StringComparer.OrdinalIgnoreCase)) bucket.Add(canonical);
                    } else {
                        var choices = validGrades.Count > 0 ? $"（当前可选年级：{string.Join("、", validGrades.Values.OrderBy(x => x))}）" : "（当前暂无有效在册年级）";
                        throw new InvalidDataException($"目标年级「{id}」不在在册班级年级列表中，请从下拉列表选择{choices}");
                    }
                    break;
                }
                case "role": {
                    var normRole = id.ToLowerInvariant();
                    Store.Check(State.ValidRoles.Contains(normRole), $"无效的目标角色：{id}");
                    if (!bucket.Contains(normRole, StringComparer.OrdinalIgnoreCase)) bucket.Add(normRole);
                    break;
                }
            }
        }
    }
    Store.Check(merged.Count > 0, "请至少指定一个公告投放目标");
    var normalized = merged.Select(kv => new AnnouncementTarget(kv.Key, kv.Value.ToArray())).ToArray();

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
    var primaryScope = normalized.Length == 1 ? normalized[0].TargetType : "multi";
    var primaryValue = normalized.Length == 1 && normalized[0].TargetIds.Length == 1
        ? normalized[0].TargetIds[0]
        : (normalized.Length == 1 ? string.Join(",", normalized[0].TargetIds) : "");
    return (normalized, primaryScope, primaryValue, pubStr, expStr);
}

// B17 + §8.3 + §8.6: 统一通过四参数 HasPermission 校验多目标公告投放权限与置顶池权限
static string EnsureAnnouncementTargetsPermission(
    State s, Account? u, IReadOnlyList<AnnouncementTarget> targets, bool checkPin, string? requestedPinScope, DateTimeOffset now) {
    Store.Permit(u != null && u.IsActive, "当前账号未启用，无权发布或修改公告");
    Store.Permit(u!.Role != "observer", "只读观察员不可发布或修改公告");
    foreach (var t in targets) {
        switch (t.TargetType) {
            case "public":
                Store.Permit(s.HasPermission(u, "announce:public", "global", "", now), "无权发布公开访客可见公告（需 announce:public 全局授权）");
                break;
            case "allLoggedIn":
                Store.Permit(s.HasPermission(u, "announce:all", "global", "", now), "无权发布全校师生广播公告（需 announce:all 全局授权）");
                break;
            case "grade":
            case "role":
                Store.Permit(
                    s.HasPermission(u, "announce:all", "global", "", now) || s.HasPermission(u, "announce:write", "global", "", now),
                    "无权发布跨院系全年级或按角色定向公告（请按所属院系或具体班级定向发布）");
                break;
            case "department":
                foreach (var did in t.TargetIds) {
                    Store.Permit(s.HasPermission(u, "announce:write", "department", did, now), $"无权向院系「{s.DepartmentLabel(did)}」发布公告");
                }
                break;
            case "class":
                foreach (var cid in t.TargetIds) {
                    Store.Permit(s.HasPermission(u, "announce:write", "class", cid, now), $"无权向班级「{s.ClassLabel(cid)}」发布公告（仅本院管理员、班主任、任课教师或被授予该班权限者可发）");
                }
                break;
        }
    }
    var pinScope = string.IsNullOrWhiteSpace(requestedPinScope) ? State.DefaultPinScopeForTargets(targets) : requestedPinScope.Trim();
    if (checkPin) {
        var (pinType, pinId) = State.ParsePinScope(pinScope);
        Store.Permit(s.HasPermission(u, "announce:pin", pinType, pinId, now), "当前账号无权在该置顶池内设置置顶公告");
    }
    return pinScope;
}

static string ResolvePinExpiresAt(string? rawPinExpiresAt, string pubStr, DateTimeOffset now) {
    var baseTime = CampusClock.TryParseExpectedEnd(pubStr, out var pubDt) && pubDt > now ? pubDt : now;
    if (string.IsNullOrWhiteSpace(rawPinExpiresAt)) {
        return baseTime.AddDays(State.DefaultPinDays).ToString("O", CultureInfo.InvariantCulture);
    }
    Store.Check(CampusClock.TryParseExpectedEnd(rawPinExpiresAt, out var parsed), "置顶到期时间格式无效，请使用 yyyy-MM-dd HH:mm");
    Store.Check(parsed > baseTime, "置顶到期时间必须晚于发布时间");
    Store.Check(parsed <= baseTime.AddDays(State.MaxPinDays), $"单次置顶最长不超过 {State.MaxPinDays} 天");
    return parsed.ToString("O", CultureInfo.InvariantCulture);
}

app.MapPost(ApiRoutes.Announce, (AnnounceInput f, HttpContext c) => {
    object? resp = null;
    db.Change(s => {
        var now = CampusClock.Now;
        var authorId = c.User.Identity!.Name!;
        var authorUser = s.FindUser(authorId);
        Store.Permit(authorUser != null && authorUser.IsActive && authorUser.Role != "observer", "只读观察员或停用账号不可发布公告");
        Store.Permit(s.HasPermission(authorUser, "announce:write", "any", "", now)
            || s.HasPermission(authorUser, "announce:all", "global", "", now)
            || s.HasPermission(authorUser, "announce:public", "global", "", now),
            "当前账号无公告发布权限");
        Store.Text(f.Title, max: 300, label: "公告标题");
        Store.Text(f.Body, max: s.AnnouncementMaxChars, label: "公告正文");

        var (targets, primaryScope, primaryVal, pubStr, expStr) = ValidateAnnouncementTargeting(
            s, f.Targets, f.TargetScope, f.TargetValue, f.PublishAt, f.ExpiresAt);
        int pinned = f.Pinned != 0 ? 1 : 0;
        var pinScope = EnsureAnnouncementTargetsPermission(s, authorUser, targets, checkPin: pinned == 1, f.PinScope, now);
        bool isDraft = f.IsDraft == true;
        bool hasPublic = targets.Any(t => string.Equals(t.TargetType, "public", StringComparison.OrdinalIgnoreCase));

        // B16: 发布前强制复核目标受众非零并明确指出零受众目标
        var preview = s.PreviewAnnouncementAudience(targets, authorId, now);
        if (!isDraft) {
            Store.Check(preview.ZeroTargets.Length == 0, $"存在无受众目标，已拦截发布：{string.Join("、", preview.ZeroTargets)}");
            Store.Check(hasPublic || preview.Total > 0, "预计通知受众为 0 人，已拦截发布，请检查目标范围");
        }

        string pinExpStr = "";
        if (pinned == 1) {
            int poolLimit = State.PinPoolLimit(pinScope);
            Store.Check(s.CountActivePinsInPool(pinScope, now) < poolLimit, $"当前置顶池（{pinScope}）最多同时置顶 {poolLimit} 条公告，请先取消其他置顶公告");
            pinExpStr = ResolvePinExpiresAt(f.PinExpiresAt, pubStr, now);
        }

        var authorDisplay = authorUser != null && !string.IsNullOrWhiteSpace(authorUser.RealName) ? authorUser.RealName : authorId;
        var annId = Guid.NewGuid();
        string initialStatus = isDraft
            ? "draft"
            : (CampusClock.TryParseExpectedEnd(pubStr, out var pubDt) && pubDt > now ? "scheduled" : "published");
        var ann = new Announcement(
            annId,
            f.Title.Trim(),
            f.Body.Trim(),
            authorDisplay,
            now,
            pinned,
            authorId,
            primaryScope,
            primaryVal,
            pubStr,
            expStr,
            State.SerializeAnnouncementTargets(targets),
            initialStatus,
            preview.Total,
            "",
            pinScope,
            pinExpStr,
            f.RequireConfirm == true ? 1 : 0,
            1);
        s.Announcements.Add(ann);
        s.RecordAudit(authorId, authorUser?.Role ?? "teacher", "announce.create", "announcement", annId.ToString(),
            $"发布公告《{ann.Title}》（状态：{initialStatus}，目标：{primaryScope}{(string.IsNullOrEmpty(primaryVal) ? "" : ":" + primaryVal)}，预计受众：{preview.Total}人）");

        int sent = 0;
        if (initialStatus == "published") {
            sent = s.NotifyAnnouncement(ann, now);
        }
        resp = new {
            ok = true,
            id = annId,
            status = initialStatus,
            audienceCount = preview.Total,
            sentCount = sent,
            message = initialStatus switch {
                "draft" => "公告草稿已保存",
                "scheduled" => $"定时公告已创建（预计覆盖 {preview.Total} 人，到点将重新复核并发送站内通知）",
                _ => $"公告已发布并发送站内通知（覆盖 {preview.Total} 人）"
            }
        };
    });
    return Results.Ok(resp ?? new { ok = true });
}).RequireAuthorization();

app.MapPost(ApiRoutes.AnnounceUpdate, (AnnounceUpdateInput f, HttpContext c) => {
    object? resp = null;
    db.Change(s => {
        var now = CampusClock.Now;
        var i = s.Announcements.FindIndex(a => a.Id == f.Id);
        Store.Check(i >= 0, "公告不存在");
        var cur = s.Announcements[i];
        var caller = c.User.Identity?.Name ?? "";
        var callerUser = s.FindUser(caller);
        bool isAuthor = !string.IsNullOrEmpty(cur.AuthorId) && string.Equals(cur.AuthorId, caller, StringComparison.OrdinalIgnoreCase);
        bool canManageScope = s.CanManageExistingAnnouncementScope(callerUser, cur, now);
        Store.Permit(isAuthor || canManageScope, "仅原发布人或所属范围管理员可编辑该公告");

        var nextTitle = f.Title != null ? f.Title.Trim() : cur.Title;
        var nextBody = f.Body != null ? f.Body.Trim() : cur.Body;
        Store.Text(nextTitle, max: 300, label: "公告标题");
        Store.Text(nextBody, max: s.AnnouncementMaxChars, label: "公告正文");
        int nextPinned = f.Pinned.HasValue ? (f.Pinned.Value != 0 ? 1 : 0) : cur.Pinned;
        int nextRequireConfirm = f.RequireConfirm.HasValue ? (f.RequireConfirm.Value ? 1 : 0) : cur.RequireConfirm;

        var curTargets = State.EffectiveAnnouncementTargets(cur);
        AnnouncementTarget[]? reqTargets = f.Targets;
        if (reqTargets == null && f.TargetScope == null && f.TargetValue == null) {
            reqTargets = curTargets.ToArray();
        }
        var (targets, primaryScope, primaryVal, pubStr, expStr) = ValidateAnnouncementTargeting(
            s,
            reqTargets,
            f.TargetScope ?? cur.TargetScope,
            f.TargetValue ?? cur.TargetValue,
            f.PublishAt ?? cur.PublishAt,
            f.ExpiresAt ?? cur.ExpiresAt);

        var nextTargetsJson = State.SerializeAnnouncementTargets(targets);
        var curTargetsJson = State.SerializeAnnouncementTargets(curTargets);
        bool scopeChanged = !string.Equals(nextTargetsJson, curTargetsJson, StringComparison.OrdinalIgnoreCase);
        bool newlyPinned = nextPinned == 1 && cur.Pinned == 0;
        var reqPinScope = f.PinScope ?? (scopeChanged ? null : cur.PinScope);
        string pinScope = string.IsNullOrWhiteSpace(reqPinScope) ? State.DefaultPinScopeForTargets(targets) : reqPinScope.Trim();
        // C11: 原作者在被收回 announce:write 后仍保留对本人已发公告的内容更正、取消置顶与下架权；扩大/变更范围或新设置顶才要求对应有效授权
        if (!isAuthor || scopeChanged || newlyPinned) {
            pinScope = EnsureAnnouncementTargetsPermission(s, callerUser, targets, checkPin: newlyPinned, reqPinScope, now);
        }

        string nextStatus = cur.Status;
        if (!string.IsNullOrWhiteSpace(f.Status)) {
            var reqSt = f.Status.Trim().ToLowerInvariant();
            Store.Check(reqSt is "draft" or "scheduled" or "published" or "offline", "无效的公告状态");
            nextStatus = reqSt;
        }
        if (nextStatus != "draft" && nextStatus != "offline") {
            nextStatus = CampusClock.TryParseExpectedEnd(pubStr, out var pubDt) && pubDt > now ? "scheduled" : "published";
        }

        bool hasPublic = targets.Any(t => string.Equals(t.TargetType, "public", StringComparison.OrdinalIgnoreCase));
        var preview = s.PreviewAnnouncementAudience(targets, cur.AuthorId, now);
        if (nextStatus is "published" or "scheduled") {
            Store.Check(preview.ZeroTargets.Length == 0, $"存在无受众目标，已拦截保存：{string.Join("、", preview.ZeroTargets)}");
            Store.Check(hasPublic || preview.Total > 0, "预计通知受众为 0 人，已拦截保存");
        }

        string pinExpStr = cur.PinExpiresAt;
        if (nextPinned == 1) {
            int poolLimit = State.PinPoolLimit(pinScope);
            Store.Check(s.CountActivePinsInPool(pinScope, now, excludeAnnId: cur.Id) < poolLimit,
                $"当前置顶池（{pinScope}）最多同时置顶 {poolLimit} 条公告，请先取消其他置顶公告");
            if (newlyPinned || f.PinExpiresAt != null || string.IsNullOrWhiteSpace(pinExpStr)) {
                pinExpStr = ResolvePinExpiresAt(f.PinExpiresAt, pubStr, now);
            }
        } else {
            pinExpStr = "";
        }

        bool contentChanged = nextTitle != cur.Title || nextBody != cur.Body;
        var changeNote = (f.ChangeNote ?? "").Trim();
        Store.Check(changeNote.Length <= 200, "变更说明不能超过 200 字");

        var updated = cur with {
            Title = nextTitle,
            Body = nextBody,
            Pinned = nextPinned,
            TargetScope = primaryScope,
            TargetValue = primaryVal,
            PublishAt = pubStr,
            ExpiresAt = expStr,
            TargetsJson = nextTargetsJson,
            Status = nextStatus,
            AudienceCount = preview.Total,
            PinScope = pinScope,
            PinExpiresAt = pinExpStr,
            RequireConfirm = nextRequireConfirm,
            Version = cur.Version + 1
        };
        s.Announcements[i] = updated;
        if (nextStatus == "offline") {
            s.ResolveTodoNotifications("announcement", cur.Id.ToString(), now, includeNonTodo: true,
                updateTitleTo: "该公告已撤回", updateBodyTo: $"公告《{cur.Title}》已下架撤回。");
        } else {
            s.NotifyAnnouncementEdit(cur, updated, now, notifyExisting: contentChanged, changeNote: changeNote, actorId: caller);
        }
        s.RecordAudit(caller, callerUser?.Role ?? "teacher", "announce.update", "announcement", cur.Id.ToString(),
            $"更新公告《{nextTitle}》{(changeNote.Length > 0 ? $"（变更说明：{changeNote}）" : "")}");
        resp = new { ok = true, id = cur.Id, version = updated.Version, status = nextStatus, audienceCount = preview.Total, message = "公告已更新" };
    });
    return Results.Ok(resp ?? new { ok = true });
}).RequireAuthorization();

app.MapPost(ApiRoutes.AnnounceDelete, (IdInput f, HttpContext c) => db.Change(s => {
    var now = CampusClock.Now;
    var i = s.Announcements.FindIndex(a => a.Id == f.Id);
    Store.Check(i >= 0, "公告不存在");
    var cur = s.Announcements[i];
    var caller = c.User.Identity?.Name ?? "";
    var callerUser = s.FindUser(caller);
    bool isAuthor = !string.IsNullOrEmpty(cur.AuthorId) && string.Equals(cur.AuthorId, caller, StringComparison.OrdinalIgnoreCase);
    bool canManageScope = s.CanManageExistingAnnouncementScope(callerUser, cur, now);
    // C11: 原作者保留删除本人已发公告的作者权，不因收权留下删不掉的孤儿公告
    Store.Permit(isAuthor || canManageScope, "仅原发布人或所属范围管理员可删除该公告");
    var aidStr = cur.Id.ToString();
    s.Announcements.RemoveAt(i);
    s.AnnouncementAudiences.RemoveAll(x => string.Equals(x.AnnouncementId, aidStr, StringComparison.OrdinalIgnoreCase));
    s.AnnouncementReads.RemoveAll(x => string.Equals(x.AnnouncementId, aidStr, StringComparison.OrdinalIgnoreCase));
    // B19 + §8.9 ⑦: 公告删除/撤回同步清除未读通知红点并改文案
    s.ResolveTodoNotifications("announcement", aidStr, now, includeNonTodo: true,
        updateTitleTo: "该公告已撤回", updateBodyTo: $"公告《{cur.Title}》已删除撤回。");
    s.RecordAudit(caller, callerUser?.Role ?? "", "announce.delete", "announcement", aidStr, $"删除公告《{cur.Title}》");
})).RequireAuthorization();

// Stage 5 (§8.6 / B16 / B18 / B19): 受众预览、直链详情（404拦截）、打开已读/确认收到、已读统计、限频催办、下架撤回
app.MapPost(ApiRoutes.AnnounceAction, (AnnounceActionInput f, HttpContext c) => {
    var now = CampusClock.Now;
    var action = (f.Action ?? "").Trim().ToLowerInvariant();
    bool isSigned = c.User.Identity?.IsAuthenticated == true && !string.IsNullOrWhiteSpace(c.User.Identity.Name);
    string callerName = isSigned ? c.User.Identity!.Name! : "";

    if (action == "detail") {
        Store.Check(f.Id.HasValue && f.Id.Value != Guid.Empty, "缺少公告编号");
        object? detailResp = null;
        db.Read(s => {
            var ann = s.Announcements.FirstOrDefault(a => a.Id == f.Id!.Value);
            var caller = isSigned ? s.FindUser(callerName) : null;
            if (ann == null || !s.CanViewAnnouncement(caller, ann, now)) return true;
            var aidStr = ann.Id.ToString();
            var targets = State.EffectiveAnnouncementTargets(ann);
            var myRead = caller != null
                ? s.AnnouncementReads.FirstOrDefault(r => string.Equals(r.AnnouncementId, aidStr, StringComparison.OrdinalIgnoreCase) && string.Equals(r.AccountId, caller.Name, StringComparison.OrdinalIgnoreCase))
                : null;
            detailResp = new {
                ann.Id,
                ann.Title,
                ann.Body,
                ann.Author,
                ann.Created,
                ann.Pinned,
                ann.TargetScope,
                ann.TargetValue,
                targets = targets.Select(t => new { targetType = t.TargetType, targetIds = t.TargetIds }).ToArray(),
                status = s.EffectiveAnnouncementStatus(ann, now),
                ann.PublishAt,
                ann.ExpiresAt,
                ann.PinScope,
                ann.PinExpiresAt,
                requireConfirm = ann.RequireConfirm != 0,
                ann.Version,
                readByMe = myRead != null,
                confirmedByMe = myRead != null && !string.IsNullOrEmpty(myRead.ConfirmedAt)
            };
            return true;
        });
        return detailResp == null ? Results.NotFound(new { error = "公告不存在或无权查看" }) : Results.Ok(detailResp);
    }

    if (!isSigned) return Results.Unauthorized();

    if (action == "preview") {
        object? previewResp = null;
        db.Read(s => {
            var caller = s.FindUser(callerName);
            var (targets, _, _, _, _) = ValidateAnnouncementTargeting(s, f.Targets, f.TargetScope, f.TargetValue, null, null);
            EnsureAnnouncementTargetsPermission(s, caller, targets, checkPin: false, null, now);
            var p = s.PreviewAnnouncementAudience(targets, callerName, now);
            bool hasPublic = targets.Any(t => string.Equals(t.TargetType, "public", StringComparison.OrdinalIgnoreCase));
            previewResp = new {
                total = p.Total,
                students = p.Students,
                headTeachers = p.HeadTeachers,
                staff = p.Staff,
                excludedAuthor = p.ExcludedAuthor,
                zeroTargets = p.ZeroTargets,
                blocked = p.ZeroTargets.Length > 0 || (!hasPublic && p.Total == 0),
                warning = p.Warning
            };
            return true;
        });
        return Results.Ok(previewResp);
    }

    if (action == "readstats") {
        Store.Check(f.Id.HasValue && f.Id.Value != Guid.Empty, "缺少公告编号");
        object? statsResp = null;
        db.Read(s => {
            var ann = s.Announcements.FirstOrDefault(a => a.Id == f.Id!.Value);
            Store.Check(ann != null, "公告不存在");
            var caller = s.FindUser(callerName);
            bool isAuthor = !string.IsNullOrEmpty(ann!.AuthorId) && string.Equals(ann.AuthorId, callerName, StringComparison.OrdinalIgnoreCase);
            Store.Permit(caller != null && (caller.Role == "admin" || isAuthor || s.CanManageExistingAnnouncementScope(caller, ann, now)), "仅发布人、系统管理员或所属院系管理员可查看已读统计");
            var aidStr = ann.Id.ToString();
            var audIds = s.AnnouncementAudiences
                .Where(x => string.Equals(x.AnnouncementId, aidStr, StringComparison.OrdinalIgnoreCase))
                .Select(x => x.AccountId)
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();
            if (audIds.Count == 0 && s.EffectiveAnnouncementStatus(ann, now) == "published") {
                audIds = s.ResolveAnnouncementAudience(State.EffectiveAnnouncementTargets(ann), excludeAccountId: ann.AuthorId, nowOverride: now)
                    .Select(u => u.Name).ToList();
            }
            var reads = s.AnnouncementReads
                .Where(r => string.Equals(r.AnnouncementId, aidStr, StringComparison.OrdinalIgnoreCase))
                .ToDictionary(r => r.AccountId, StringComparer.OrdinalIgnoreCase);
            var unreadUsers = audIds
                .Where(uid => !reads.ContainsKey(uid) || (ann.RequireConfirm != 0 && string.IsNullOrEmpty(reads[uid].ConfirmedAt)))
                .Select(uid => s.FindUser(uid))
                .Where(u => u != null && u.IsActive)
                .Cast<Account>()
                .ToList();
            var unreadByClass = unreadUsers
                .GroupBy(u => string.IsNullOrEmpty(u.ClassId) ? "_staff" : u.ClassId, StringComparer.OrdinalIgnoreCase)
                .Select(g => new {
                    classId = g.Key == "_staff" ? "" : g.Key,
                    className = g.Key == "_staff" ? "教职工 / 非班级人员" : s.ClassLabel(g.Key),
                    count = g.Count(),
                    members = g.Take(50).Select(u => new { name = u.Name, realName = string.IsNullOrWhiteSpace(u.RealName) ? u.Name : u.RealName, role = u.Role }).ToArray()
                })
                .OrderByDescending(g => g.count)
                .ToArray();
            statsResp = new {
                announcementId = ann.Id,
                totalAudience = audIds.Count,
                readCount = audIds.Count(uid => reads.ContainsKey(uid)),
                confirmedCount = audIds.Count(uid => reads.TryGetValue(uid, out var rr) && !string.IsNullOrEmpty(rr.ConfirmedAt)),
                unreadCount = unreadUsers.Count,
                requireConfirm = ann.RequireConfirm != 0,
                unreadByClass
            };
            return true;
        });
        return Results.Ok(statsResp);
    }

    object? mutResp = null;
    db.Change(s => {
        var caller = s.FindUser(callerName);
        Store.Permit(caller != null && caller.IsActive, "当前账号不可用");
        Store.Check(f.Id.HasValue && f.Id.Value != Guid.Empty, "缺少公告编号");
        var idx = s.Announcements.FindIndex(a => a.Id == f.Id!.Value);
        Store.Check(idx >= 0, "公告不存在");
        var cur = s.Announcements[idx];
        var aidStr = cur.Id.ToString();

        switch (action) {
            case "read":
            case "confirm": {
                Store.Permit(s.CanViewAnnouncement(caller, cur, now), "无权查看该公告");
                var readId = $"{aidStr}:{caller!.Name.ToLowerInvariant()}";
                var rIdx = s.AnnouncementReads.FindIndex(r => string.Equals(r.Id, readId, StringComparison.OrdinalIgnoreCase));
                var confirmTs = action == "confirm" ? now.ToString("O", CultureInfo.InvariantCulture) : "";
                if (rIdx < 0) {
                    s.AnnouncementReads.Add(new AnnouncementRead(readId, aidStr, caller.Name, now, confirmTs));
                } else if (action == "confirm" && string.IsNullOrEmpty(s.AnnouncementReads[rIdx].ConfirmedAt)) {
                    s.AnnouncementReads[rIdx] = s.AnnouncementReads[rIdx] with { ConfirmedAt = confirmTs };
                }
                if (action == "confirm" || cur.RequireConfirm == 0) {
                    s.ResolveTodoNotifications("announcement", aidStr, now, onlyRecipient: caller.Name);
                }
                mutResp = new { ok = true, action, readByMe = true, confirmedByMe = action == "confirm" || (rIdx >= 0 && !string.IsNullOrEmpty(s.AnnouncementReads[rIdx].ConfirmedAt)) };
                break;
            }
            case "remind": {
                Store.Permit(caller!.Role != "observer", "只读观察员不可发送催办提醒");
                bool isAuthor = !string.IsNullOrEmpty(cur.AuthorId) && string.Equals(cur.AuthorId, caller.Name, StringComparison.OrdinalIgnoreCase);
                Store.Permit(caller.Role == "admin" || isAuthor || s.CanManageExistingAnnouncementScope(caller, cur, now), "仅发布人或所属范围管理员可发送催读提醒");
                Store.Check(s.EffectiveAnnouncementStatus(cur, now) == "published", "仅已发布的公告可发送催读提醒");
                var metaKey = $"ann.remind.{aidStr}";
                if (DateTimeOffset.TryParse(s.GetMeta(metaKey), CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var lastRemind)
                    && now - lastRemind < TimeSpan.FromHours(2)) {
                    var waitMin = (int)Math.Ceiling((TimeSpan.FromHours(2) - (now - lastRemind)).TotalMinutes);
                    throw new InvalidDataException($"催读提醒频率受限，请在 {Math.Max(1, waitMin)} 分钟后再试");
                }
                var audIds = s.AnnouncementAudiences
                    .Where(x => string.Equals(x.AnnouncementId, aidStr, StringComparison.OrdinalIgnoreCase))
                    .Select(x => x.AccountId)
                    .Distinct(StringComparer.OrdinalIgnoreCase)
                    .ToList();
                if (audIds.Count == 0 && s.EffectiveAnnouncementStatus(cur, now) == "published") {
                    audIds = s.ResolveAnnouncementAudience(State.EffectiveAnnouncementTargets(cur), excludeAccountId: cur.AuthorId, nowOverride: now)
                        .Select(u => u.Name)
                        .ToList();
                }
                var reads = s.AnnouncementReads
                    .Where(r => string.Equals(r.AnnouncementId, aidStr, StringComparison.OrdinalIgnoreCase))
                    .ToDictionary(r => r.AccountId, StringComparer.OrdinalIgnoreCase);
                var unreadTargets = audIds
                    .Where(uid => !reads.ContainsKey(uid) || (cur.RequireConfirm != 0 && string.IsNullOrEmpty(reads[uid].ConfirmedAt)))
                    .ToList();
                Store.Check(unreadTargets.Count > 0, "当前全部受众均已完成阅读/确认，无需催读");
                int reminded = 0;
                foreach (var uid in unreadTargets) {
                    var n = s.Notify(uid, "announce", $"【催读提醒】{cur.Title}",
                        $"请及时查看公告《{cur.Title}》{(cur.RequireConfirm != 0 ? "并点击「确认收到」" : "")}。",
                        "announcements", aidStr, refType: "announcement", refId: aidStr,
                        dedupKey: $"ann-remind:{aidStr}:{now:yyyyMMddHH}:{uid.ToLowerInvariant()}",
                        isTodo: true, priority: cur.RequireConfirm != 0 ? "high" : "normal",
                        actorId: caller.Name, nowOverride: now);
                    if (n != null) reminded++;
                }
                s.SetMeta(metaKey, now.ToString("O", CultureInfo.InvariantCulture));
                s.RecordAudit(caller.Name, caller.Role, "announce.remind", "announcement", aidStr, $"向 {reminded} 名未读受众发送催读站内通知");
                mutResp = new { ok = true, action = "remind", remindedCount = reminded, message = $"已向 {reminded} 名未读受众发送站内通知提醒" };
                break;
            }
            case "offline": {
                Store.Permit(caller!.Role != "observer", "只读观察员不可下架公告");
                bool isAuthor = !string.IsNullOrEmpty(cur.AuthorId) && string.Equals(cur.AuthorId, caller.Name, StringComparison.OrdinalIgnoreCase);
                Store.Permit(caller.Role == "admin" || isAuthor || s.CanManageExistingAnnouncementScope(caller, cur, now), "仅发布人或所属范围管理员可下架该公告");
                s.Announcements[idx] = cur with { Status = "offline", Pinned = 0, PinExpiresAt = "", Version = cur.Version + 1 };
                s.ResolveTodoNotifications("announcement", aidStr, now, includeNonTodo: true,
                    updateTitleTo: "该公告已撤回", updateBodyTo: $"公告《{cur.Title}》已下架撤回。");
                s.RecordAudit(caller.Name, caller.Role, "announce.offline", "announcement", aidStr, $"下架撤回公告《{cur.Title}》");
                mutResp = new { ok = true, action = "offline", message = "公告已下架撤回，相关未读角标已同步清除" };
                break;
            }
            default:
                throw new InvalidDataException($"不支持的公告动作：{action}");
        }
    });
    return Results.Ok(mutResp ?? new { ok = true });
});

// C6 / C9: Emergency evacuation drill plan persistence (scoped evac:run; C11 creator retains edit/delete or scoped manager)
app.MapPost(ApiRoutes.EvacuationPlan, (EvacuationPlanInput f, HttpContext c) => db.Change(s => {
    var now = CampusClock.Now;
    var caller = c.User.Identity!.Name!;
    var callerUser = s.FindUser(caller);
    var bId = (f.BuildingId ?? "").Trim();
    Store.Check(s.Buildings.Any(b => b.Id == bId), "事发建筑不存在");
    Store.Permit(s.CanRunEvacuationForBuilding(callerUser, bId, now), "当前账号无权在该建筑发起应急疏散推演");
    Store.Text(f.Name, max: 100, label: "演练预案名称");
    var incidentType = string.IsNullOrWhiteSpace(f.IncidentType) ? "火情演练" : f.IncidentType.Trim();
    Store.Check(incidentType is "火情演练" or "道路封控" or "地震应急" or "综合演练", "演练类型无效");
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
        Store.Permit(s.CanManageEvacuationPlan(callerUser, cur, now), "仅预案创建人或所属范围管理员可修改该预案");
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
        s.EvacuationPlans.Add(new(id, f.Name.Trim(), incidentType, bId, assembly, radius, note, caller, now));
        s.RecordAudit(caller, callerUser?.Role ?? "", "evac.create", "evacuation", id.ToString(), $"新建应急演练预案「{f.Name.Trim()}」");
    }
})).RequireAuthorization();

app.MapPost(ApiRoutes.EvacuationDelete, (IdInput f, HttpContext c) => db.Change(s => {
    var now = CampusClock.Now;
    var caller = c.User.Identity!.Name!;
    var callerUser = s.FindUser(caller);
    var idx = s.EvacuationPlans.FindIndex(p => p.Id == f.Id);
    Store.Check(idx >= 0, "应急演练预案不存在");
    var removedPlan = s.EvacuationPlans[idx];
    Store.Permit(s.CanManageEvacuationPlan(callerUser, removedPlan, now), "仅预案创建人或所属范围管理员可删除该预案");
    s.EvacuationPlans.RemoveAt(idx);
    s.RecordAudit(caller, callerUser?.Role ?? "", "evac.delete", "evacuation", removedPlan.Id.ToString(), $"删除应急演练预案「{removedPlan.Name}」");
})).RequireAuthorization();

// §8.7 / §8.9 ⑧⑩: 通知中心分页下发（严格仅限本人 Recipient，任何角色含管理员不得读他人通知）
app.MapGet(ApiRoutes.NotificationList, (string? tab, string? kind, int? page, int? pageSize, HttpContext c) => db.Read(s => {
    var now = CampusClock.Now;
    var user = c.User.Identity?.Name ?? "";
    var p = Math.Max(1, page ?? 1);
    var ps = Math.Clamp(pageSize ?? 30, 1, 100);
    var normTab = (tab ?? "all").Trim().ToLowerInvariant();
    var normKind = (kind ?? "").Trim().ToLowerInvariant();
    var bookingById = s.Bookings.DistinctBy(b => b.Id).ToDictionary(b => b.Id);
    var waitlistById = s.Waitlists.DistinctBy(w => w.Id).ToDictionary(w => w.Id);

    var mine = s.Notifications
        .Where(n => string.Equals(n.Recipient, user, StringComparison.OrdinalIgnoreCase))
        .OrderByDescending(n => n.Created)
        .ToList();
    int unreadCount = mine.Count(n => State.IsNotificationActiveUnread(n, bookingById, waitlistById, now));
    int todoUnreadCount = mine.Count(n => State.IsNotificationActiveTodo(n, bookingById, waitlistById, now));

    IEnumerable<NotificationItem> filtered = mine;
    if (normTab == "todo") {
        filtered = filtered.Where(n => State.IsNotificationActiveTodo(n, bookingById, waitlistById, now));
    } else if (normTab == "unread") {
        filtered = filtered.Where(n => State.IsNotificationActiveUnread(n, bookingById, waitlistById, now));
    }
    if (!string.IsNullOrEmpty(normKind) && normKind != "all") {
        filtered = filtered.Where(n => string.Equals(n.Kind, normKind, StringComparison.OrdinalIgnoreCase));
    }
    var list = filtered.ToList();
    var items = list.Skip((p - 1) * ps).Take(ps).Select(n => {
        var exp = State.NotificationExpired(n, bookingById, waitlistById, now);
        return new {
            n.Id,
            n.Recipient,
            n.Kind,
            n.Title,
            n.Body,
            n.TargetPage,
            n.TargetId,
            n.IsRead,
            n.Created,
            n.RefType,
            n.RefId,
            isTodo = n.IsTodo != 0,
            n.ResolvedAt,
            n.ReadAt,
            n.Priority,
            expired = exp,
            activeUnread = State.IsNotificationActiveUnread(n, bookingById, waitlistById, now),
            activeTodo = State.IsNotificationActiveTodo(n, bookingById, waitlistById, now)
        };
    }).ToArray();

    return new {
        items,
        total = list.Count,
        page = p,
        pageSize = ps,
        hasMore = p * ps < list.Count,
        unreadCount,
        todoUnreadCount
    };
})).RequireAuthorization();

app.MapPost(ApiRoutes.NotificationRead, (NotificationReadInput f, HttpContext c) => db.Change(s => {
    var now = CampusClock.Now;
    var readTs = now.ToString("O", CultureInfo.InvariantCulture);
    var user = c.User.Identity?.Name ?? "";
    if (f.All == true) {
        for (int i = 0; i < s.Notifications.Count; i++) {
            if (string.Equals(s.Notifications[i].Recipient, user, StringComparison.OrdinalIgnoreCase) && s.Notifications[i].IsRead == 0) {
                s.Notifications[i] = s.Notifications[i] with { IsRead = 1, ReadAt = readTs };
            }
        }
    } else if (f.Id != null) {
        var idx = s.Notifications.FindIndex(n => n.Id == f.Id.Value && string.Equals(n.Recipient, user, StringComparison.OrdinalIgnoreCase));
        if (idx >= 0 && s.Notifications[idx].IsRead == 0) {
            s.Notifications[idx] = s.Notifications[idx] with { IsRead = 1, ReadAt = readTs };
        }
    }
}, bumpVersion: false)).RequireAuthorization();

// B24: 个人通知偏好与免打扰时段读写
app.MapGet(ApiRoutes.NotificationPreference, (HttpContext c) => db.Read(s => {
    var user = c.User.Identity?.Name ?? "";
    return new {
        preferences = State.NotificationCategories.Select(cat => {
            var p = s.GetNotificationPreference(user, cat);
            return new {
                category = p.Category,
                inAppEnabled = p.InAppEnabled != 0,
                pushEnabled = p.PushEnabled != 0,
                emailEnabled = p.EmailEnabled != 0,
                quietStart = p.QuietStart,
                quietEnd = p.QuietEnd
            };
        }).ToArray(),
        note = "重要(critical)通知不可被偏好或免打扰关闭；当前推送与邮件渠道预留扩展口，未接通前所有提醒均以站内通知方式送达。"
    };
})).RequireAuthorization();

app.MapPost(ApiRoutes.NotificationPreference, (NotificationPreferencesBatchInput f, HttpContext c) => {
    object? resp = null;
    db.Change(s => {
        var user = c.User.Identity!.Name!;
        var updates = new List<NotificationPreferenceInput>();
        if (f.Preferences != null && f.Preferences.Length > 0) {
            updates.AddRange(f.Preferences);
        } else if (!string.IsNullOrWhiteSpace(f.Category)) {
            updates.Add(new NotificationPreferenceInput(f.Category, f.InAppEnabled, f.PushEnabled, f.EmailEnabled, f.QuietStart, f.QuietEnd));
        }
        Store.Check(updates.Count > 0, "请提供要更新的通知偏好项");
        foreach (var item in updates) {
            var cat = (item.Category ?? "").Trim().ToLowerInvariant();
            Store.Check(State.NotificationCategories.Contains(cat), $"不支持的通知类别：{item.Category}");
            var cur = s.GetNotificationPreference(user, cat);
            var qs = item.QuietStart != null ? item.QuietStart.Trim() : cur.QuietStart;
            var qe = item.QuietEnd != null ? item.QuietEnd.Trim() : cur.QuietEnd;
            if (qs.Length > 0 || qe.Length > 0) {
                Store.Check(State.TryParseClockMinute(qs, out _) && State.TryParseClockMinute(qe, out _), "免打扰时段须按 HH:mm 格式同时填写开始与结束时间（例如 22:00 和 07:00）");
            }
            var next = cur with {
                InAppEnabled = item.InAppEnabled.HasValue ? (item.InAppEnabled.Value ? 1 : 0) : cur.InAppEnabled,
                PushEnabled = item.PushEnabled.HasValue ? (item.PushEnabled.Value ? 1 : 0) : cur.PushEnabled,
                EmailEnabled = item.EmailEnabled.HasValue ? (item.EmailEnabled.Value ? 1 : 0) : cur.EmailEnabled,
                QuietStart = qs,
                QuietEnd = qe
            };
            var idx = s.NotificationPreferences.FindIndex(p => string.Equals(p.Id, next.Id, StringComparison.OrdinalIgnoreCase));
            if (idx < 0) s.NotificationPreferences.Add(next);
            else s.NotificationPreferences[idx] = next;
        }
        resp = new {
            ok = true,
            message = "通知偏好与免打扰设置已保存（重要通知仍保证必达）",
            preferences = State.NotificationCategories.Select(cat => {
                var p = s.GetNotificationPreference(user, cat);
                return new {
                    category = p.Category,
                    inAppEnabled = p.InAppEnabled != 0,
                    pushEnabled = p.PushEnabled != 0,
                    emailEnabled = p.EmailEnabled != 0,
                    quietStart = p.QuietStart,
                    quietEnd = p.QuietEnd
                };
            }).ToArray()
        };
    }, bumpVersion: false);
    return Results.Ok(resp ?? new { ok = true });
}).RequireAuthorization();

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

app.MapPost(ApiRoutes.AdminUser, (AdminCreateUserInput f, HttpContext c) => {
    var userName = (f.Name ?? "").Trim();
    var pwd = f.Password ?? "";
    var role = (f.Role ?? "").Trim();
    Store.Check(userName.Length is >= 2 and <= 32, "账号需 2 至 32 个字符");
    Store.Check(role is "student" or "teacher" or "admin" or "dept_admin" or "maintainer" or "observer", "角色无效");
    var code = (f.Code ?? "").Trim();
    Store.Check(code.Length is >= 2 and <= 64, "学号/工号需 2 至 64 位");
    Store.StrongPassword(pwd, role, userName, code, "初始密码");
    Store.PersonName(f.RealName, "真实姓名");
    var phone = (f.Phone ?? "").Trim();
    Store.Check(phone.Length == 0 || Store.IsMainlandMobile(phone), "请填写有效的大陆手机号");
    var rawCid = role == "student" ? (f.ClassId ?? "").Trim() : "";
    if (role == "student" && f.DepartmentIds is { Length: > 0 }) {
        throw new InvalidDataException("学生所属院系由所在班级自动派生，请通过选择班级确定院系");
    }
    var account = Account.Create(userName, pwd, role, f.RealName.Trim(), code, rawCid, phone, mustChangePassword: 1);

    object? customResponse = null;
    db.Change(s => {
        var now = CampusClock.Now;
        var caller = s.FindUser(c.User.Identity?.Name);
        Store.Permit(s.HasPermission(caller, "account:manage", "any", "", now), "当前账号无账号创建与管理权限");
        bool isGlobal = s.HasPermission(caller, "account:manage", "global", "", now);
        if (!isGlobal) {
            Store.Permit(role is "student" or "teacher", "院系管理员仅可创建本院学生或教师账号，不可创建管理员或其他角色");
        }

        Store.Check(s.FindUser(userName) == null, "账号名称已存在");
        Store.Check(!s.Users.Any(u => string.Equals(u.Code, code, StringComparison.OrdinalIgnoreCase)), "学号或工号已存在");
        string[] assignedDepts = [];
        if (role == "student") {
            var cls = s.ResolveClassStrict(rawCid);
            Store.Check(cls != null && cls.Active == 1, "学生所属班级不存在或已停用");
            if (!isGlobal) {
                Store.Permit(s.HasPermission(caller, "account:manage", "class", cls!.Id, now), "无权在其他院系班级下创建学生账号");
            }
            account = account with { ClassId = cls!.Id };
        } else if (f.DepartmentIds != null && f.DepartmentIds.Length > 0) {
            assignedDepts = s.ResolveAssignableDepartmentIdsStrict(f.DepartmentIds);
            if (!isGlobal) {
                Store.Permit(assignedDepts.All(d => s.HasPermission(caller, "account:manage", "department", d, now)), "无权为非本院系范围指派教职工账号");
            }
        } else if (!isGlobal && role == "teacher") {
            var callerDepts = s.VisibleDepartmentIds(caller, "account:manage", now).DepartmentIds;
            Store.Check(callerDepts.Count == 1, "您管理多个院系，创建教师账号时请明确指定所属院系");
            assignedDepts = [.. callerDepts];
        }

        if (role == "admin") {
            Store.Permit(caller!.Role == "admin", "仅系统管理员可发起创建系统管理员账号");
            if (s.ActiveAdminCount >= 2) {
                var payload = JsonSerializer.Serialize(new PendingCreateAdminPayload(account.Name, account.RealName, account.Code, account.Phone, account.Salt, account.Hash));
                var pa = s.EnqueuePendingAdminAction(
                    "user.create_admin",
                    account.Name,
                    payload,
                    $"新建系统管理员账号「{account.RealName}（{account.Name}，工号 {account.Code}）」",
                    caller.Name,
                    now);
                customResponse = new {
                    ok = true,
                    pendingConfirmation = true,
                    pendingActionId = pa.Id,
                    summary = pa.Summary,
                    expiresAt = pa.ExpiresAt.ToString("O", CultureInfo.InvariantCulture),
                    message = "已提交双管理员复核申请，待另一名系统管理员确认后该管理员账号立即开通生效。"
                };
                return;
            }
        }

        s.Users.Add(account);
        if (role == "student") {
            s.ClearStaffDepartments(account.Name);
        } else if (assignedDepts.Length > 0) {
            s.SetStaffDepartments(account.Name, assignedDepts);
        }
        s.SyncPresetPermissionGrants(account, now);
        var cred = s.IssueTemporaryCredential(account.Name, "initial", caller!.Name, s.InitialCredentialTtlHours, "管理员建号", "新建账号初始激活凭证", now);
        var extra = role == "student"
            ? $"，已自动分发所属班级 {s.ClassLabel(account.ClassId)} 的课程表"
            : "";
        s.TryNotifyUser(account.Name, "system", "校园账户已开通", $"管理员已为您创建账户（身份：{role}{extra}），首次登录请及时修改初始密码。", "timetable", account.Name);
        bool singleSelf = role == "admin" && s.Users.Count(u => u.Role == "admin" && u.IsActive && !string.Equals(u.Name, account.Name, StringComparison.OrdinalIgnoreCase)) <= 1;
        var prefix = singleSelf ? "[单管理员强审计自确认] " : "";
        s.RecordAudit(caller.Name, caller.Role, "user.create", "user", account.Name, $"{prefix}创建账户「{account.Name}」（{account.RealName}，角色：{role}，初始激活有效期至 {cred.ExpiresAt:yyyy-MM-dd HH:mm}）");
        customResponse = new {
            ok = true,
            name = account.Name,
            credentialExpiresAt = cred.ExpiresAt.ToString("O", CultureInfo.InvariantCulture),
            singleAdminSelfConfirmed = singleSelf,
            warning = singleSelf ? "操作前系统仅有 1 名启用中的系统管理员，本次新建管理员已按单管理员自确认执行并记入强审计日志。" : null
        };
    });
    return customResponse != null ? Results.Ok(customResponse) : Results.Ok(new { ok = true });
}).RequireAuthorization();

// Admin / Scoped DeptAdmin Reset User Password or Reissue Activation Credential (F-11 + C2 + C4 + C10)
app.MapPost(ApiRoutes.AdminUserResetPassword, (AdminResetPasswordInput f, HttpContext c) => {
    var target = (f.Name ?? "").Trim();
    Store.Check(target.Length is >= 2 and <= 32, "目标账号名称无效");
    var actor = c.User.Identity?.Name ?? "";
    if (!RateGuard.Allow($"reset-pwd:{actor}", 20, 60)) {
        return Results.Json(new { error = "重置密码操作过于频繁（每分钟最多 20 次），请稍候再试" }, statusCode: 429);
    }
    bool generated = string.IsNullOrWhiteSpace(f.NewPassword);
    var tempPwd = generated ? Store.GenerateStrongPassword() : f.NewPassword!;
    if (!generated) {
        Store.StrongPassword(tempPwd, "student", target, null, "重置密码");
    }
    var (newSalt, newHash) = Account.ComputePasswordHash(tempPwd);
    var verifyMethod = string.IsNullOrWhiteSpace(f.VerificationMethod) ? (f.ReissueInitial == true ? "重发初始激活码" : "管理员核验") : f.VerificationMethod.Trim();
    var resetReason = (f.Reason ?? "").Trim();
    Store.Check(verifyMethod.Length <= 64 && resetReason.Length <= 200, "核验方式或原因长度超出限制");

    string canonicalName = "";
    string realName = "";
    string credExpiresAt = "";
    int ttlHoursUsed = 24;
    long nextVer = 0;
    string nextUpdatedAt = "";
    object? pendingResp = null;
    bool singleSelfAdmin = false;

    db.Change(s => {
        var now = CampusClock.Now;
        var caller = s.FindUser(actor);
        Store.Permit(s.HasPermission(caller, "account:reset-password", "any", "", now), "当前账号无密码重置权限");
        var idx = s.Users.FindIndex(u => string.Equals(u.Name, target, StringComparison.OrdinalIgnoreCase));
        Store.Check(idx >= 0, $"账号不存在：{target}");
        var cur = s.Users[idx];
        if (!generated) {
            Store.StrongPassword(tempPwd, cur.Role, cur.Name, cur.Code, "重置密码");
        }
        Store.Permit(s.CanManageTargetAccount(caller, cur, "account:reset-password", now), "无权跨院系或越级重置该账号密码");
        if (!s.HasPermission(caller, "account:reset-password", "global", "", now)) {
            Store.Permit(!string.Equals(cur.Name, caller!.Name, StringComparison.OrdinalIgnoreCase), "修改本人密码请使用个人密码修改功能");
        }
        Store.Check(cur.IsActive, "该账号未处于启用状态，请先启用或完成审核后再重置密码");
        canonicalName = cur.Name;
        realName = cur.RealName;

        if (cur.Role == "admin") {
            Store.Permit(caller!.Role == "admin", "仅系统管理员可发起重置系统管理员密码");
            if (s.ActiveAdminCount >= 2) {
                var payload = JsonSerializer.Serialize(new PendingResetAdminPwdPayload(
                    cur.Name,
                    generated,
                    generated ? "" : newSalt,
                    generated ? "" : newHash,
                    verifyMethod,
                    resetReason));
                var pa = s.EnqueuePendingAdminAction(
                    "user.reset_admin_password",
                    cur.Name,
                    payload,
                    $"重置系统管理员「{cur.RealName}（{cur.Name}）」登录密码（核验：{verifyMethod}）",
                    caller.Name,
                    now);
                s.TouchVersion();
                nextVer = s.Version;
                nextUpdatedAt = s.UpdatedAt;
                pendingResp = new {
                    version = nextVer,
                    updatedAt = nextUpdatedAt,
                    pendingConfirmation = true,
                    pendingActionId = pa.Id,
                    name = canonicalName,
                    realName,
                    temporaryPassword = "",
                    mustChangePassword = false,
                    summary = pa.Summary,
                    expiresAt = pa.ExpiresAt.ToString("O", CultureInfo.InvariantCulture),
                    message = "重置系统管理员密码须经第二名系统管理员复核确认；确认通过后旧会话立即吊销并展示一次性临时密码。"
                };
                return;
            }
            singleSelfAdmin = true;
        }

        s.Users[idx] = cur with {
            Salt = newSalt,
            Hash = newHash,
            MustChangePassword = 1,
            SessionVersion = cur.SessionVersion + 1
        };
        s.RevokeAccountSessions(cur.Name, now);
        bool isReissue = f.ReissueInitial == true;
        ttlHoursUsed = isReissue ? s.InitialCredentialTtlHours : s.ResetCredentialTtlHours;
        var cred = s.IssueTemporaryCredential(cur.Name, isReissue ? "reissue" : "reset", caller!.Name, ttlHoursUsed, verifyMethod, resetReason, now);
        credExpiresAt = cred.ExpiresAt.ToString("O", CultureInfo.InvariantCulture);

        s.TryNotifyUser(cur.Name, "system", isReissue ? "初始激活凭证已重新发放" : "登录密码已被管理员重置",
            "管理员已为您签发新的临时登录凭证并使旧凭证与历史会话立即失效；如非本人申请请立即联系管理员。", "profile", cur.Name);
        var auditPrefix = singleSelfAdmin ? "[单管理员强审计自确认] " : "";
        var detailSuffix = string.IsNullOrEmpty(resetReason)
            ? $"（核验方式：{verifyMethod}，有效期 {ttlHoursUsed}h）"
            : $"（核验方式：{verifyMethod}，原因：{resetReason}，有效期 {ttlHoursUsed}h）";
        s.RecordAudit(caller.Name, caller.Role, isReissue ? "user.reissue_credential" : "user.reset_password", "user", cur.Name,
            $"{auditPrefix}{(isReissue ? "重发初始激活凭证" : "重置密码")}「{cur.Name}」并吊销旧凭证与全部会话{detailSuffix}");
        s.TouchVersion();
        nextVer = s.Version;
        nextUpdatedAt = s.UpdatedAt;
    }, bumpVersion: false);

    if (pendingResp != null) return Results.Ok(pendingResp);

    return Results.Ok(new {
        version = nextVer,
        updatedAt = nextUpdatedAt,
        name = canonicalName,
        realName,
        temporaryPassword = generated ? tempPwd : "",
        credentialExpiresAt = credExpiresAt,
        mustChangePassword = true,
        singleAdminSelfConfirmed = singleSelfAdmin,
        warning = singleSelfAdmin ? "当前系统仅有 1 名启用中的系统管理员，本次重置已按单管理员自确认执行并记入强审计日志。" : null,
        message = generated
            ? $"已签发「{canonicalName}」一次性临时密码（{ttlHoursUsed} 小时内有效，旧密码与旧会话已立即失效），明文仅此一次展示，请带外安全交付"
            : $"已按您填写的临时密码重置「{canonicalName}」（{ttlHoursUsed} 小时内激活有效，旧会话已全部吊销）"
    });
}).RequireAuthorization();

// Batch Register Students & Teachers with high-entropy passwords, parallel PBKDF2, admin restriction, department-scope pre-check & one-time CSV export (F-8, F-17, §8.3)
app.MapPost(ApiRoutes.AdminImportUsers, (BatchUsersInput f, HttpContext c) => {
    var rows = f.Users ?? [];
    Store.Check(rows.Length > 0, "上传列表为空，请提供至少一条用户记录");
    Store.Check(Array.IndexOf(rows, null) < 0, $"第 {Array.IndexOf(rows, null) + 1} 条记录为空");
    Store.Check(rows.Length <= 500, "单次批量注册最多支持 500 条记录");

    var callerName = c.User.Identity?.Name ?? "";
    var scopePrecheck = db.Read(s => {
        var now = CampusClock.Now;
        var caller = s.FindUser(callerName);
        Store.Permit(s.HasPermission(caller, "account:import", "any", "", now), "当前账号无批量导入账号权限");
        bool isGlobal = s.HasPermission(caller, "account:import", "global", "", now);
        var allowedDepts = s.VisibleDepartmentIds(caller, "account:import", now).DepartmentIds;
        var forbiddenRows = new List<string>();
        var teacherDeptsByIdx = new Dictionary<int, string[]>();

        for (int idx = 0; idx < rows.Length; idx++) {
            var r = rows[idx];
            var rowNo = r.Row is > 0 ? r.Row.Value : idx + 1;
            var role = string.IsNullOrWhiteSpace(r.Role) ? "student" : r.Role.Trim().ToLowerInvariant();
            if (role is "学生") role = "student";
            else if (role is "教师" or "老师") role = "teacher";
            else if (role is "管理员") role = "admin";

            if (role == "teacher") {
                var rawDept = !string.IsNullOrWhiteSpace(r.DepartmentId) ? r.DepartmentId!.Trim() : (r.DepartmentCode ?? "").Trim();
                if (!string.IsNullOrEmpty(rawDept)) {
                    var dept = s.FindDepartment(rawDept) ?? s.FindDepartmentByCode(rawDept)
                        ?? s.Departments.FirstOrDefault(d => !d.IsUnassigned && string.Equals(State.NormalizeDepartmentText(d.Name), State.NormalizeDepartmentText(rawDept), StringComparison.OrdinalIgnoreCase));
                    if (dept != null && !dept.IsUnassigned && dept.Active == 1) {
                        if (!isGlobal && !allowedDepts.Contains(dept.Id)) {
                            forbiddenRows.Add($"第 {rowNo} 行（教师 {r.Name} · 院系 {dept.Name}）");
                        } else {
                            teacherDeptsByIdx[idx] = [dept.Id];
                        }
                    }
                } else if (!isGlobal && allowedDepts.Count == 1) {
                    teacherDeptsByIdx[idx] = [.. allowedDepts];
                }
            } else if (role == "student" && !isGlobal) {
                var cls = s.ResolveClass(r.ClassId);
                if (cls != null && !allowedDepts.Contains(cls.DepartmentId)) {
                    forbiddenRows.Add($"第 {rowNo} 行（学生 {r.Name} · 班级 {cls.Name} 属 {s.ClassDepartmentName(cls)}）");
                }
            }
        }
        return (CallerRole: caller!.Role, IsGlobal: isGlobal, AllowedDepts: allowedDepts, ForbiddenRows: forbiddenRows, TeacherDeptsByIdx: teacherDeptsByIdx);
    });

    if (scopePrecheck.ForbiddenRows.Count > 0) {
        return Results.Json(new {
            error = $"批量导入已整批拦截：包含 {scopePrecheck.ForbiddenRows.Count} 行非本院系范围记录（{string.Join("；", scopePrecheck.ForbiddenRows.Take(8))}）",
            forbiddenRows = scopePrecheck.ForbiddenRows
        }, statusCode: 403);
    }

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
        var rawDept = !string.IsNullOrWhiteSpace(r.DepartmentId) ? r.DepartmentId!.Trim() : (r.DepartmentCode ?? "").Trim();
        if (uName.Length is < 2 or > 32) {
            prepared[idx] = (rowNo, r, "", null, "账号长度须为 2 至 32 位");
        } else if (role == "admin") {
            prepared[idx] = (rowNo, r, "", null, "安全限制：禁止通过批量注册创建管理员（admin）账号，请使用单账号管理入口逐个审批创建");
        } else if (role is not ("student" or "teacher")) {
            prepared[idx] = (rowNo, r, "", null, $"无效角色：{r.Role}（批量注册仅支持 student/teacher）");
        } else if (role == "teacher" && !scopePrecheck.TeacherDeptsByIdx.ContainsKey(idx) && (!scopePrecheck.IsGlobal || !string.IsNullOrEmpty(rawDept))) {
            prepared[idx] = (rowNo, r, "", null, string.IsNullOrEmpty(rawDept) ? "多院系管理员导入教师须填写 departmentCode" : $"教师所属院系编码无效或已停用：{rawDept}");
        } else if (!Store.IsPersonName(real)) {
            prepared[idx] = (rowNo, r, "", null, "真实姓名只能使用中文或英文字母");
        } else if (code.Length is < 2 or > 64) {
            prepared[idx] = (rowNo, r, "", null, "学号或工号需为 2 至 64 位");
        } else if (Store.ValidateStrongPassword(pwd, role, uName, code, "初始密码") is { } strongErr) {
            prepared[idx] = (rowNo, r, "", null, strongErr);
        } else if (r.Password != null && pwd.Length > 0 && pwd[0] is '=' or '+' or '-' or '@') {
            prepared[idx] = (rowNo, r, "", null, "初始密码不能以 = + - @ 开头（导出的 CSV 在 Excel 中会被当成公式）");
        } else if (phone.Length > 0 && !Store.IsMainlandMobile(phone)) {
            prepared[idx] = (rowNo, r, "", null, "手机号须为有效的大陆手机号");
        } else {
            validTasks.Add((idx, rowNo, r, uName, role, real, code, (r.ClassId ?? "").Trim(), phone, pwd));
        }
    }

    // 已存在的账号或学号先剔除，避免重复上传时白算一轮 PBKDF2；入锁后仍会再校验一次
    // C14: 支持 dry-run 差异预览（previewOnly）与存量账号资料更新（updateExisting，不重设密码、不破坏凭证台账）
    bool previewOnly = f.PreviewOnly == true;
    bool updateExisting = f.UpdateExisting == true;
    var existingByName = db.Read(s => s.Users.DistinctBy(u => u.Name, StringComparer.OrdinalIgnoreCase).ToDictionary(u => u.Name, StringComparer.OrdinalIgnoreCase));
    var existingCodes = db.Read(s => s.Users.Where(u => u.Code.Length > 0).DistinctBy(u => u.Code, StringComparer.OrdinalIgnoreCase).ToDictionary(u => u.Code, u => u.Name, StringComparer.OrdinalIgnoreCase));

    var updateTasks = new List<(int Index, int Row, BatchUserRow Raw, string UName, string Role, string Real, string Code, string ClassId, string Phone)>();
    validTasks.RemoveAll(t => {
        if (existingByName.TryGetValue(t.UName, out var existAcc)) {
            if (!updateExisting) {
                prepared[t.Index] = (t.Row, t.Raw, "", null, $"账号已存在：{t.UName}");
                return true;
            }
            if (existAcc.Role is "admin" or "dept_admin" || !string.Equals(existAcc.Role, t.Role, StringComparison.OrdinalIgnoreCase)) {
                prepared[t.Index] = (t.Row, t.Raw, "", null, $"安全限制：批量更新不支持跨角色变更或修改管理员账号（{t.UName} 当前角色为 {existAcc.Role}）");
                return true;
            }
            if (existingCodes.TryGetValue(t.Code, out var ownerName) && !string.Equals(ownerName, t.UName, StringComparison.OrdinalIgnoreCase)) {
                prepared[t.Index] = (t.Row, t.Raw, "", null, $"学号/工号已被其他账号占用：{t.Code}");
                return true;
            }
            updateTasks.Add((t.Index, t.Row, t.Raw, t.UName, t.Role, t.Real, t.Code, t.ClassId, t.Phone));
            return true;
        }
        if (existingCodes.ContainsKey(t.Code)) {
            prepared[t.Index] = (t.Row, t.Raw, "", null, $"学号/工号重复：{t.Code}");
            return true;
        }
        return false;
    });

    if (previewOnly) {
        var previewPayload = db.Read(s => {
            var now = CampusClock.Now;
            var caller = s.FindUser(callerName);
            var previewResults = new List<BatchUserResult>();
            int willCreate = 0, willUpdate = 0, willSkip = 0, failedCnt = 0;
            var updateByIdx = updateTasks.ToDictionary(x => x.Index);
            var createByIdx = validTasks.ToDictionary(x => x.Index);

            for (int idx = 0; idx < rows.Length; idx++) {
                var r = rows[idx];
                var rowNo = r.Row is > 0 ? r.Row.Value : idx + 1;
                if (prepared[idx].PreError != null) {
                    failedCnt++;
                    previewResults.Add(new(rowNo, r.Name ?? "", r.RealName ?? "", r.Role ?? "", "", false, prepared[idx].PreError!));
                    continue;
                }
                if (updateByIdx.TryGetValue(idx, out var ut)) {
                    var cur = s.FindUser(ut.UName);
                    if (cur == null || (!scopePrecheck.IsGlobal && !s.CanManageTargetAccount(caller, cur, "account:import", now))) {
                        failedCnt++;
                        previewResults.Add(new(ut.Row, ut.UName, ut.Real, ut.Role, "", false, "无权更新非本院系现有账号"));
                        continue;
                    }
                    string nextCls = cur.ClassId;
                    if (ut.Role == "student") {
                        try {
                            var cls = s.ResolveClassStrict(ut.ClassId);
                            if (cls.Active != 1) throw new InvalidDataException($"所属班级已停用：{cls.Name}");
                            if (!scopePrecheck.IsGlobal && !scopePrecheck.AllowedDepts.Contains(cls.DepartmentId)) {
                                throw new InvalidDataException($"无权迁入非本院系班级：{cls.Name}");
                            }
                            nextCls = cls.Id;
                        } catch (InvalidDataException ex) {
                            failedCnt++;
                            previewResults.Add(new(ut.Row, ut.UName, ut.Real, ut.Role, "", false, ex.Message));
                            continue;
                        }
                    }
                    bool deptChanged = ut.Role == "teacher"
                        && scopePrecheck.TeacherDeptsByIdx.TryGetValue(idx, out var ptd)
                        && ptd.Length > 0
                        && !s.GetAccountDepartmentIds(cur).OrderBy(x => x, StringComparer.OrdinalIgnoreCase)
                            .SequenceEqual(ptd.OrderBy(x => x, StringComparer.OrdinalIgnoreCase), StringComparer.OrdinalIgnoreCase);
                    bool changed = cur.RealName != ut.Real || cur.Code != ut.Code || cur.Phone != ut.Phone || (ut.Role == "student" && cur.ClassId != nextCls) || deptChanged;
                    if (changed) {
                        willUpdate++;
                        previewResults.Add(new(ut.Row, ut.UName, ut.Real, ut.Role, "", true, "预计更新现有账号资料（不重设密码）"));
                    } else {
                        willSkip++;
                        previewResults.Add(new(ut.Row, ut.UName, ut.Real, ut.Role, "", true, "无变更，将幂等跳过"));
                    }
                    continue;
                }
                if (createByIdx.TryGetValue(idx, out var ct)) {
                    if (ct.Role == "student") {
                        try {
                            var cls = s.ResolveClassStrict(ct.ClassId);
                            if (cls.Active != 1) throw new InvalidDataException($"所属班级已停用：{cls.Name}");
                            if (!scopePrecheck.IsGlobal && !scopePrecheck.AllowedDepts.Contains(cls.DepartmentId)) {
                                throw new InvalidDataException($"无权导入非本院系班级：{cls.Name}");
                            }
                        } catch (InvalidDataException ex) {
                            failedCnt++;
                            previewResults.Add(new(ct.Row, ct.UName, ct.Real, ct.Role, "", false, ex.Message));
                            continue;
                        }
                    }
                    willCreate++;
                    previewResults.Add(new(ct.Row, ct.UName, ct.Real, ct.Role, "", true, "预计新建账号并签发临时初始口令"));
                }
            }
            return new {
                previewOnly = true,
                willCreate,
                willUpdate,
                willSkip,
                failed = failedCnt,
                results = previewResults
            };
        });
        return Results.Ok(previewPayload);
    }

    Parallel.ForEach(validTasks, new ParallelOptions { MaxDegreeOfParallelism = Math.Clamp(Environment.ProcessorCount, 2, 8) }, t => {
        var acc = Account.Create(t.UName, t.Pwd, t.Role, t.Real, t.Code, t.ClassId, t.Phone, mustChangePassword: 1);
        prepared[t.Index] = (t.Row, t.Raw, t.Pwd, acc, null);
    });

    var results = new List<BatchUserResult>();
    var csvRows = new List<(int Row, string Name, string RealName, string Role, string Code, string ClassId, string Password)>();
    int succeeded = 0, updatedCount = 0, failed = 0;

    // 落库前的逐行校验：正式导入与试跑共用
    (string? Error, Account Acc) CheckUserRow(State s, Account acc) {
        if (s.FindUser(acc.Name) != null) return ($"账号已存在：{acc.Name}", acc);
        if (s.Users.Any(u => string.Equals(u.Code, acc.Code, StringComparison.OrdinalIgnoreCase))) return ($"学号/工号重复：{acc.Code}", acc);
        if (acc.Role != "student") return (null, acc with { ClassId = "" });
        try {
            var cls = s.ResolveClassStrict(acc.ClassId);
            if (cls.Active != 1) return ($"所属班级已停用：{cls.Name}", acc);
            if (!scopePrecheck.IsGlobal && !scopePrecheck.AllowedDepts.Contains(cls.DepartmentId)) {
                return ($"无权导入非本院系班级：{cls.Name}", acc);
            }
            return (null, acc with { ClassId = cls.Id });
        } catch (InvalidDataException ex) {
            return (ex.Message, acc);
        }
    }

    // 先在只读副本上试跑：一行都不会成功就不建快照；会写库时快照/MySQL逻辑备份失败就中止
    bool willMutateUsers = updateTasks.Count > 0 || db.Read(s => {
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
    var autoSnap = willMutateUsers ? db.TryCreateAutoSnapshot("pre-import-users") : null;
    string? logicalBackup = null;
    if (willMutateUsers && db.SupportsFileSnapshot && autoSnap == null) {
        return Results.Json(new { error = "无法创建导入前的保护快照，已中止导入，请检查磁盘空间后重试" }, statusCode: 500);
    }
    if (willMutateUsers && !db.SupportsFileSnapshot) {
        logicalBackup = db.TryExportLogicalBackup("pre-import-users");
        if (logicalBackup == null) {
            return Results.Json(new { error = "MySQL 模式下导入前逻辑备份导出失败，已中止导入" }, statusCode: 500);
        }
    }
    var updateMap = updateTasks.ToDictionary(x => x.Index);
    db.Change(s => {
        var now = CampusClock.Now;
        var caller = s.FindUser(callerName);
        Store.Permit(s.HasPermission(caller, "account:import", "any", "", now), "当前账号无批量导入账号权限");
        for (int pIdx = 0; pIdx < prepared.Length; pIdx++) {
            if (updateMap.TryGetValue(pIdx, out var ut)) {
                var uIdx = s.Users.FindIndex(u => string.Equals(u.Name, ut.UName, StringComparison.OrdinalIgnoreCase));
                if (uIdx < 0) {
                    failed++;
                    results.Add(new(ut.Row, ut.UName, ut.Real, ut.Role, "", false, "账号不存在"));
                    continue;
                }
                var cur = s.Users[uIdx];
                if (!scopePrecheck.IsGlobal && !s.CanManageTargetAccount(caller, cur, "account:import", now)) {
                    failed++;
                    results.Add(new(ut.Row, ut.UName, ut.Real, ut.Role, "", false, "无权更新非本院系现有账号"));
                    continue;
                }
                string nextCls = cur.ClassId;
                if (ut.Role == "student") {
                    try {
                        var cls = s.ResolveClassStrict(ut.ClassId);
                        if (cls.Active != 1) throw new InvalidDataException($"所属班级已停用：{cls.Name}");
                        if (!scopePrecheck.IsGlobal && !scopePrecheck.AllowedDepts.Contains(cls.DepartmentId)) {
                            throw new InvalidDataException($"无权迁入非本院系班级：{cls.Name}");
                        }
                        nextCls = cls.Id;
                    } catch (InvalidDataException ex) {
                        failed++;
                        results.Add(new(ut.Row, ut.UName, ut.Real, ut.Role, "", false, ex.Message));
                        continue;
                    }
                }
                if (s.Users.Any(u => !string.Equals(u.Name, cur.Name, StringComparison.OrdinalIgnoreCase) && string.Equals(u.Code, ut.Code, StringComparison.OrdinalIgnoreCase))) {
                    failed++;
                    results.Add(new(ut.Row, ut.UName, ut.Real, ut.Role, "", false, $"学号/工号已被其他账号占用：{ut.Code}"));
                    continue;
                }
                var updated = cur with {
                    RealName = ut.Real,
                    Code = ut.Code,
                    Phone = ut.Phone,
                    ClassId = ut.Role == "student" ? nextCls : ""
                };
                bool deptChanged = ut.Role == "teacher"
                    && scopePrecheck.TeacherDeptsByIdx.TryGetValue(pIdx, out var td)
                    && td.Length > 0
                    && !s.GetAccountDepartmentIds(cur).OrderBy(x => x, StringComparer.OrdinalIgnoreCase)
                        .SequenceEqual(td.OrderBy(x => x, StringComparer.OrdinalIgnoreCase), StringComparer.OrdinalIgnoreCase);
                if (updated != cur || deptChanged) {
                    s.Users[uIdx] = updated;
                    if (updated.RealName != cur.RealName) {
                        s.ApplyUserRealNameProjection(updated.Name, updated.RealName);
                    }
                    if (deptChanged && scopePrecheck.TeacherDeptsByIdx.TryGetValue(pIdx, out var tdApply) && tdApply.Length > 0) {
                        s.SetStaffDepartments(updated.Name, tdApply);
                        s.SyncPresetPermissionGrants(updated, now);
                    }
                    updatedCount++;
                    succeeded++;
                    results.Add(new(ut.Row, updated.Name, updated.RealName, updated.Role, "（沿用原密码）", true, "已更新资料"));
                } else {
                    succeeded++;
                    results.Add(new(ut.Row, cur.Name, cur.RealName, cur.Role, "（无变更跳过）", true, "无变更跳过"));
                }
                continue;
            }
            var item = prepared[pIdx];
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
            } else if (scopePrecheck.TeacherDeptsByIdx.TryGetValue(pIdx, out var tDepts) && tDepts.Length > 0) {
                s.SetStaffDepartments(acc.Name, tDepts);
            }
            s.SyncPresetPermissionGrants(acc, now);
            s.IssueTemporaryCredential(acc.Name, "initial", callerName, s.InitialCredentialTtlHours, "批量导入开通", "批量注册初始激活凭证", now);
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
            s.RecordAudit(callerName, caller?.Role ?? scopePrecheck.CallerRole, "user.batch_import", "users", $"{succeeded}", $"批量导入账号成功 {succeeded} 人（其中更新 {updatedCount} 人）、失败 {failed} 人（前序保护：{autoSnap ?? logicalBackup ?? "无"}）");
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
        exportToken = OneTimeExportStore.Store(
            c.User.Identity!.Name!,
            sb.ToString(),
            TimeSpan.FromMinutes(10),
            csvRows.Select(x => x.Name).ToArray());
    }

    var payload = new {
        succeeded,
        updatedCount,
        failed,
        snapshotName = autoSnap,
        logicalBackupFile = logicalBackup,
        exportToken,
        exportExpiresInSeconds = exportToken.Length > 0 ? 600 : 0,
        results,
        error = failed > 0 && succeeded == 0 ? $"全部 {failed} 行用户校验未通过，请查看逐行报告" : null
    };
    return failed > 0 && succeeded == 0
        ? Results.Json(payload, statusCode: 400)
        : Results.Ok(payload);
}).RequireAuthorization();

app.MapGet(ApiRoutes.AdminImportUsersExport, (string token, HttpContext c) => {
    var owner = c.User.Identity?.Name ?? "";
    bool allowed = db.Read(s => s.HasPermission(s.FindUser(owner), "account:import", "any", "", CampusClock.Now));
    if (!allowed) return Results.Forbid();
    var consumed = OneTimeExportStore.ConsumeWithAccounts(token, owner);
    if (consumed == null) {
        return Results.Json(new { error = "一次性密码导出凭证无效、已过期或已被领取" }, statusCode: 404);
    }
    var (csv, exportedAccounts) = consumed.Value;
    db.Change(s => {
        var now = CampusClock.Now;
        var iso = now.ToString("O", CultureInfo.InvariantCulture);
        var caller = s.FindUser(owner);
        var set = exportedAccounts.ToHashSet(StringComparer.OrdinalIgnoreCase);
        for (int i = 0; i < s.CredentialIssues.Count; i++) {
            var ci = s.CredentialIssues[i];
            if (set.Contains(ci.AccountId) && string.IsNullOrEmpty(ci.ExportedAt) && string.IsNullOrEmpty(ci.RevokedAt)) {
                s.CredentialIssues[i] = ci with { ExportedAt = iso };
            }
        }
        s.RecordAudit(owner, caller?.Role ?? "admin", "credential.csv_export", "users", $"{exportedAccounts.Length}",
            $"领取并导出一批初始激活凭证 CSV（共 {exportedAccounts.Length} 个账号，一次性令牌已立即销毁）");
    }, bumpVersion: false);
    c.Response.Headers.ContentDisposition = "attachment; filename=\"campus-batch-users-passwords.csv\"";
    return Results.Text(csv, "text/csv; charset=utf-8");
}).RequireAuthorization();

management.MapPost(ApiRoutes.AdminUserDelete, (AdminUserDeleteInput f, HttpContext c) => {
    var actor = c.User.Identity?.Name ?? "admin";
    var target = (f.Id ?? "").Trim();
    if (f.PreviewOnly == true) {
        return Results.Ok(db.Read(s => {
            var u = s.FindUser(target);
            Store.Check(u != null, $"要删除的用户不存在：{target}");
            return s.BuildUserDeletePreview(u!, CampusClock.Now);
        }));
    }

    Store.Check(
        !string.IsNullOrWhiteSpace(f.ConfirmName) && string.Equals(f.ConfirmName.Trim(), target, StringComparison.OrdinalIgnoreCase),
        $"物理删除不可恢复，请准确输入目标登录账号名「{target}」以确认删除");

    object? customResp = null;
    db.Change(s => {
        var now = CampusClock.Now;
        var user = s.ValidatePhysicalUserDelete(target, actor, now);
        if (s.ActiveAdminCount >= 2) {
            var payload = JsonSerializer.Serialize(new PendingPhysicalDeletePayload(user.Name));
            var pa = s.EnqueuePendingAdminAction(
                "user.physical_delete",
                user.Name,
                payload,
                $"物理删除无业务记录账号「{user.RealName}（{user.Name}，角色：{user.Role}）」",
                actor,
                now);
            customResp = new {
                ok = true,
                pendingConfirmation = true,
                pendingActionId = pa.Id,
                summary = pa.Summary,
                expiresAt = pa.ExpiresAt.ToString("O", CultureInfo.InvariantCulture),
                message = "物理删除账号属于高危操作，已提交双管理员复核申请，待另一名系统管理员确认后执行（日常注销请使用「归档注销」）。"
            };
            return;
        }
        s.ExecutePhysicalUserDelete(user.Name, actor, singleAdminSelfConfirmed: true);
        customResp = new {
            ok = true,
            singleAdminSelfConfirmed = true,
            warning = "当前系统仅有 1 名启用中的系统管理员，本次物理删除已按单管理员自确认执行并记入强审计日志。"
        };
    });
    return Results.Ok(customResp ?? new { ok = true });
});

// C1 + C5 + C6 + C10: Unified Account Lifecycle Status Endpoint (pending->active/rejected review, active<->disabled toggle, and archived anonymization)
app.MapPost(ApiRoutes.AdminUserStatus, (UserStatusInput f, HttpContext c) => {
    var target = (f.Name ?? "").Trim();
    var nextStatus = (f.Status ?? "").Trim().ToLowerInvariant();
    Store.Check(target.Length is >= 2 and <= 32, "目标账号名称无效");
    Store.Check(nextStatus is "active" or "disabled" or "archived" or "rejected", "目标状态仅支持 active / disabled / archived / rejected");
    var reason = (f.Reason ?? "").Trim();
    Store.Check(reason.Length <= 200, "原因说明不能超过 200 字");
    var actor = c.User.Identity?.Name ?? "";

    if (f.PreviewOnly == true) {
        return Results.Ok(db.Read(s => {
            var now = CampusClock.Now;
            var caller = s.FindUser(actor);
            Store.Permit(s.HasPermission(caller, "account:disable", "any", "", now), "当前账号无停用、启用或归档账号权限");
            var today = DateOnly.FromDateTime(now.ToOffset(CampusClock.ZoneOffset).DateTime);
            var cur = s.FindUser(target);
            Store.Check(cur != null, $"账号不存在：{target}");
            Store.Permit(s.CanManageTargetAccount(caller, cur!, "account:disable", now), "无权跨院系或越级管理该账号状态");
            var futureBookings = s.Bookings.Count(b => string.Equals(b.Owner, cur!.Name, StringComparison.OrdinalIgnoreCase) && b.Date >= today && s.IsBookingOccupying(b, now));
            var activeWaitlists = s.Waitlists.Count(w => string.Equals(w.Owner, cur!.Name, StringComparison.OrdinalIgnoreCase) && w.Status == "候补中");
            var taughtCourses = s.Courses.Count(cr => string.Equals(cr.TeacherId, cur!.Name, StringComparison.OrdinalIgnoreCase));
            var headClasses = s.Classes.Where(cl => string.Equals(cl.HeadTeacherId, cur!.Name, StringComparison.OrdinalIgnoreCase)).Select(cl => cl.Name).ToArray();
            var openRepairs = s.Repairs.Count(r => string.Equals(r.Owner, cur!.Name, StringComparison.OrdinalIgnoreCase) && r.Status != "已完成");
            int totalHistory = taughtCourses
                + s.Bookings.Count(b => string.Equals(b.Owner, cur!.Name, StringComparison.OrdinalIgnoreCase))
                + s.Waitlists.Count(w => string.Equals(w.Owner, cur!.Name, StringComparison.OrdinalIgnoreCase))
                + s.Repairs.Count(r => string.Equals(r.Owner, cur!.Name, StringComparison.OrdinalIgnoreCase));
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
                openRepairs,
                totalHistory
            };
        }));
    }

    object? customResp = null;
    db.Change(s => {
        var now = CampusClock.Now;
        var caller = s.FindUser(actor);
        Store.Permit(caller != null && caller.IsActive, "当前账号未启用");
        var idx = s.Users.FindIndex(u => string.Equals(u.Name, target, StringComparison.OrdinalIgnoreCase));
        Store.Check(idx >= 0, $"账号不存在：{target}");
        var cur = s.Users[idx];

        // C1: 待核验学生注册申请审批（active=通过 / rejected=驳回）
        if (cur.EffectiveStatus == "pending" && nextStatus is "active" or "rejected") {
            Store.Permit(s.HasPermission(caller, "account:review", "any", "", now), "当前账号无注册身份核验审核权限");
            s.ApproveOrRejectRegistration(cur.Name, nextStatus == "active", f.ClassId, f.Code, reason, caller!, now);
            customResp = new {
                ok = true,
                name = cur.Name,
                status = nextStatus,
                message = nextStatus == "active" ? $"已核验通过并正式开通账号「{cur.Name}」" : $"已驳回注册申请「{cur.Name}」"
            };
            return;
        }
        Store.Check(nextStatus != "rejected", "仅处于待审核（pending）的注册申请可执行驳回操作");

        Store.Permit(s.HasPermission(caller, "account:disable", "any", "", now), "当前账号无停用、恢复或归档账号权限");
        Store.Permit(s.CanManageTargetAccount(caller, cur, "account:disable", now), "无权跨院系或越级变更该账号状态");
        Store.Check(!string.Equals(cur.Name, actor, StringComparison.OrdinalIgnoreCase), "不能停用、归档或变更当前登录账号自身状态");
        var normalizedRole = cur.Role == "disabled"
            ? (s.Courses.Any(cr => string.Equals(cr.TeacherId, cur.Name, StringComparison.OrdinalIgnoreCase)) ? "teacher" : "student")
            : cur.Role;

        if (nextStatus is "disabled" or "archived" && normalizedRole == "admin") {
            var opVerb = nextStatus == "archived" ? "归档注销" : "停用";
            Store.Permit(caller!.Role == "admin", $"仅系统管理员可发起{opVerb}系统管理员账号");
            Store.Check(
                s.Users.Any(u => u.Role == "admin" && u.IsActive && !string.Equals(u.Name, cur.Name, StringComparison.OrdinalIgnoreCase)),
                $"系统至少需保留一名启用中的系统管理员，无法{opVerb}最后一名管理员");
            if (cur.IsActive && s.ActiveAdminCount >= 2) {
                var payload = JsonSerializer.Serialize(new PendingDisableAdminPayload(cur.Name, reason, nextStatus));
                var pa = s.EnqueuePendingAdminAction(
                    "user.disable_admin",
                    cur.Name,
                    payload,
                    $"{opVerb}系统管理员账号「{cur.RealName}（{cur.Name}）」（原因：{(string.IsNullOrEmpty(reason) ? "未填写" : reason)}）",
                    caller.Name,
                    now);
                customResp = new {
                    ok = true,
                    pendingConfirmation = true,
                    pendingActionId = pa.Id,
                    summary = pa.Summary,
                    expiresAt = pa.ExpiresAt.ToString("O", CultureInfo.InvariantCulture),
                    message = $"{opVerb}系统管理员账号须经第二名系统管理员复核确认，确认通过后立即生效。"
                };
                return;
            }
        }

        bool singleSelf = nextStatus is "disabled" or "archived" && normalizedRole == "admin";
        s.ExecuteAccountStatusChange(cur.Name, nextStatus, reason, caller!.Name, caller.Role, now, singleAdminSelfConfirmed: singleSelf);
        if (singleSelf) {
            customResp = new {
                ok = true,
                singleAdminSelfConfirmed = true,
                warning = "当前系统仅有 1 名启用中的系统管理员，本次变更已按单管理员自确认执行并记入强审计日志。"
            };
        }
    });
    return Results.Ok(customResp ?? new { ok = true });
}).RequireAuthorization();

// C7: Admin / Scoped DeptAdmin Profile Correction (RealName/Code/Phone/ClassId/DepartmentIds) & Name-Change Review (including Head Teacher confirmation)
app.MapPost(ApiRoutes.AdminUserProfile, (AdminUserProfileInput f, HttpContext c) => {
    var actor = c.User.Identity?.Name ?? "";
    object? customResp = null;
    db.Change(s => {
        var now = CampusClock.Now;
        var caller = s.FindUser(actor);
        Store.Permit(caller != null && caller.IsActive, "当前账号未启用");

        // Mode A: 审批本人提交的改名申请（班主任可审本班学生，院系管理员可审本院，系统管理员可审全校）
        if (f.RequestId.HasValue && f.RequestId.Value != Guid.Empty) {
            var rIdx = s.ProfileChangeRequests.FindIndex(pr => pr.Id == f.RequestId.Value);
            Store.Check(rIdx >= 0, "改名审核申请不存在");
            var req = s.ProfileChangeRequests[rIdx];
            Store.Check(req.Status == "pending", $"该改名申请已处理（状态：{req.Status}）");
            var uIdx = s.Users.FindIndex(u => string.Equals(u.Name, req.AccountId, StringComparison.OrdinalIgnoreCase));
            Store.Check(uIdx >= 0, "申请人账号不存在");
            var targetAcc = s.Users[uIdx];
            Store.Permit(s.CanReviewProfileChange(caller, targetAcc, now), "无权跨院系或跨班级审核该姓名变更申请");
            bool approve = f.Approve != false;
            var note = (f.ReviewNote ?? f.Reason ?? "").Trim();
            Store.Check(note.Length <= 200, "审核备注不能超过 200 字");

            s.ProfileChangeRequests[rIdx] = req with {
                Status = approve ? "approved" : "rejected",
                ReviewedBy = caller!.Name,
                ReviewedAt = now.ToString("O", CultureInfo.InvariantCulture),
                ReviewNote = note
            };

            if (approve) {
                var oldReal = targetAcc.RealName;
                s.Users[uIdx] = targetAcc with { RealName = req.RequestedRealName };
                s.ApplyUserRealNameProjection(targetAcc.Name, req.RequestedRealName);
                s.TryNotifyUser(targetAcc.Name, "system", "姓名更正申请已审核通过",
                    $"您申请将姓名由「{oldReal}」更正为「{req.RequestedRealName}」已获审核通过并同步生效。", "profile", targetAcc.Name);
                s.RecordAudit(caller.Name, caller.Role, "user.name_change_approve", "user", targetAcc.Name,
                    $"审核通过账号「{targetAcc.Name}」姓名变更：「{oldReal}」 -> 「{req.RequestedRealName}」{(note.Length > 0 ? $"（备注：{note}）" : "")}",
                    $"{{\"realName\":\"{oldReal}\"}}",
                    $"{{\"realName\":\"{req.RequestedRealName}\"}}");
            } else {
                s.TryNotifyUser(targetAcc.Name, "system", "姓名更正申请未通过",
                    $"您申请将姓名更正为「{req.RequestedRealName}」未获通过{(note.Length > 0 ? $"（原因：{note}）" : "")}。", "profile", targetAcc.Name);
                s.RecordAudit(caller.Name, caller.Role, "user.name_change_reject", "user", targetAcc.Name,
                    $"驳回账号「{targetAcc.Name}」姓名变更申请（「{targetAcc.RealName}」 -> 「{req.RequestedRealName}」{(note.Length > 0 ? $"，原因：{note}" : "")}）");
            }
            customResp = new { ok = true, requestId = req.Id, status = approve ? "approved" : "rejected" };
            return;
        }

        // Mode B: 管理员/院系管理员资料纠错（姓名/学工号/手机号/班级/院系归属）
        var targetName = (f.Name ?? "").Trim();
        Store.Check(targetName.Length is >= 2 and <= 32, "请指定要纠错的账号名称");
        Store.Permit(s.HasPermission(caller, "account:manage", "any", "", now), "当前账号无资料纠错管理权限");
        bool isGlobal = s.HasPermission(caller, "account:manage", "global", "", now);
        var idx = s.Users.FindIndex(u => string.Equals(u.Name, targetName, StringComparison.OrdinalIgnoreCase));
        Store.Check(idx >= 0, $"账号不存在：{targetName}");
        var cur = s.Users[idx];
        Store.Check(cur.EffectiveStatus != "archived", "已归档注销账号不可纠错资料");
        Store.Permit(isGlobal || s.CanManageTargetAccount(caller, cur, "account:manage", now), "无权跨院系或越级修改该账号资料");

        var nextReal = f.RealName != null ? f.RealName.Trim() : cur.RealName;
        Store.PersonName(nextReal, "真实姓名");
        var nextCode = f.Code != null ? f.Code.Trim() : cur.Code;
        if (cur.EffectiveStatus != "pending" || !string.IsNullOrEmpty(nextCode)) {
            Store.Check(nextCode.Length is >= 2 and <= 64, "学号或工号需为 2 至 64 位");
            var dupCodeOwner = s.Users.FirstOrDefault(u =>
                !string.Equals(u.Name, cur.Name, StringComparison.OrdinalIgnoreCase)
                && string.Equals(u.Code, nextCode, StringComparison.OrdinalIgnoreCase));
            if (dupCodeOwner != null) {
                throw new ConflictDataException($"学号/工号「{nextCode}」已被账号「{dupCodeOwner.RealName}（{dupCodeOwner.Name}）」使用");
            }
        }
        var nextPhone = f.Phone != null ? f.Phone.Trim() : cur.Phone;
        Store.Check(nextPhone.Length == 0 || Store.IsMainlandMobile(nextPhone), "请填写有效的大陆手机号");

        string nextClassId = cur.ClassId;
        bool deptsChanged = false;
        if (cur.Role == "student") {
            if (f.DepartmentIds is { Length: > 0 }) {
                throw new InvalidDataException("学生所属院系由所在班级唯一派生，请直接修改学生班级");
            }
            if (f.ClassId != null && (!string.IsNullOrWhiteSpace(f.ClassId) || cur.EffectiveStatus != "pending")) {
                var cls = s.ResolveClassStrict(f.ClassId);
                Store.Check(cls.Active == 1, $"目标班级已停用：{cls.Name}");
                if (!isGlobal) {
                    Store.Permit(s.HasPermission(caller, "account:manage", "class", cls.Id, now), "无权将学生转入非本院系班级");
                }
                nextClassId = cls.Id;
            }
        } else if (f.DepartmentIds != null) {
            var targetDepts = s.ResolveAssignableDepartmentIdsStrict(f.DepartmentIds);
            if (!isGlobal) {
                Store.Permit(targetDepts.Length > 0 && targetDepts.All(d => s.HasPermission(caller, "account:manage", "department", d, now)),
                    "院系管理员仅可为教职工指派本院系范围");
            }
            deptsChanged = s.SetStaffDepartments(cur.Name, targetDepts);
        }

        bool realChanged = !string.Equals(cur.RealName, nextReal, StringComparison.Ordinal);
        bool codeChanged = !string.Equals(cur.Code, nextCode, StringComparison.OrdinalIgnoreCase);
        bool phoneChanged = !string.Equals(cur.Phone, nextPhone, StringComparison.Ordinal);
        bool classChanged = !string.Equals(cur.ClassId, nextClassId, StringComparison.OrdinalIgnoreCase);
        if (!realChanged && !codeChanged && !phoneChanged && !classChanged && !deptsChanged) {
            s.NoOp = true;
            return;
        }

        var oldCid = cur.ClassId;
        var updated = cur with {
            RealName = nextReal,
            Code = nextCode,
            Phone = nextPhone,
            ClassId = nextClassId,
            SessionVersion = deptsChanged ? cur.SessionVersion + 1 : cur.SessionVersion
        };
        s.Users[idx] = updated;
        if (deptsChanged) {
            s.SyncPresetPermissionGrants(updated, now);
        }
        if (realChanged) {
            s.ApplyUserRealNameProjection(updated.Name, nextReal);
            // 自动结清该账号名下待审改名单
            for (int k = 0; k < s.ProfileChangeRequests.Count; k++) {
                var pr = s.ProfileChangeRequests[k];
                if (string.Equals(pr.AccountId, updated.Name, StringComparison.OrdinalIgnoreCase) && pr.Status == "pending") {
                    s.ProfileChangeRequests[k] = pr with {
                        Status = "approved",
                        ReviewedBy = caller!.Name,
                        ReviewedAt = now.ToString("O", CultureInfo.InvariantCulture),
                        ReviewNote = "管理员资料纠错直接更新"
                    };
                }
            }
        }
        if (cur.Role == "student" && classChanged) {
            s.NotifyStudentClassTransfer(updated, oldCid, nextClassId);
        }

        var changes = new List<string>();
        if (realChanged) changes.Add($"姓名「{cur.RealName}」->「{nextReal}」");
        if (codeChanged) changes.Add($"学工号「{cur.Code}」->「{nextCode}」");
        if (phoneChanged) changes.Add("手机号已纠错");
        if (classChanged) changes.Add($"班级「{oldCid}」->「{nextClassId}」");
        if (deptsChanged) changes.Add("所属院系已调整");
        var reasonText = (f.Reason ?? "").Trim();
        s.TryNotifyUser(updated.Name, "system", "个人学籍/教职工资料已更正",
            $"管理员已为您更正账户资料（{string.Join("，", changes)}）。", "profile", updated.Name);
        s.RecordAudit(caller!.Name, caller.Role, "user.profile_correct", "user", updated.Name,
            $"纠错账号「{updated.Name}」资料：{string.Join("，", changes)}{(reasonText.Length > 0 ? $"（说明：{reasonText}）" : "")}",
            $"{{\"realName\":\"{cur.RealName}\",\"code\":\"{cur.Code}\",\"classId\":\"{oldCid}\"}}",
            $"{{\"realName\":\"{nextReal}\",\"code\":\"{nextCode}\",\"classId\":\"{nextClassId}\"}}");
        customResp = new { ok = true, name = updated.Name, changes };
    });
    return Results.Ok(customResp ?? new { ok = true });
}).RequireAuthorization();

// C1: Official Student Roster White-List Management (Single Source of Truth for pre-verified student auto-registration; ClaimedBy derived from Users.Code)
app.MapPost(ApiRoutes.AdminStudentRoster, (StudentRosterManageInput f, HttpContext c) => {
    var actor = c.User.Identity?.Name ?? "";
    var delCode = (f.DeleteCode ?? "").Trim();
    if (!string.IsNullOrEmpty(delCode)) {
        return db.Change(s => {
            var now = CampusClock.Now;
            var caller = s.FindUser(actor);
            Store.Permit(s.HasPermission(caller, "account:import", "any", "", now) || s.HasPermission(caller, "account:review", "any", "", now),
                "当前账号无学籍白名单管理权限");
            var idx = s.StudentRosters.FindIndex(r => string.Equals(r.Code, delCode, StringComparison.OrdinalIgnoreCase));
            Store.Check(idx >= 0, $"学籍白名单中不存在学号：{delCode}");
            var cur = s.StudentRosters[idx];
            bool isGlobal = s.HasPermission(caller, "account:import", "global", "", now) || s.HasPermission(caller, "account:review", "global", "", now);
            if (!isGlobal) {
                Store.Permit(
                    s.HasPermission(caller, "account:import", "class", cur.ClassId, now)
                    || s.HasPermission(caller, "account:review", "class", cur.ClassId, now),
                    "无权删除其他院系班级的学籍白名单记录");
            }
            s.StudentRosters.RemoveAt(idx);
            s.RecordAudit(caller!.Name, caller.Role, "roster.delete", "roster", cur.Code,
                $"移除学籍白名单记录：{cur.Code}（{cur.RealName}，班级 {cur.ClassId}）");
        });
    }

    var rows = f.Items ?? [];
    Store.Check(rows.Length is >= 1 and <= 2000, "单次导入学籍白名单需在 1 至 2000 条之间");

    var precheck = db.Read(s => {
        var now = CampusClock.Now;
        var caller = s.FindUser(actor);
        Store.Permit(s.HasPermission(caller, "account:import", "any", "", now) || s.HasPermission(caller, "account:review", "any", "", now),
            "当前账号无学籍白名单导入权限");
        bool isGlobal = s.HasPermission(caller, "account:import", "global", "", now) || s.HasPermission(caller, "account:review", "global", "", now);
        var forbidden = new List<string>();
        for (int idx = 0; idx < rows.Length; idx++) {
            var r = rows[idx];
            var rowNo = r.Row is > 0 ? r.Row.Value : idx + 1;
            var cls = s.ResolveClass(r.ClassId);
            if (cls != null && !isGlobal
                && !s.HasPermission(caller, "account:import", "class", cls.Id, now)
                && !s.HasPermission(caller, "account:review", "class", cls.Id, now)) {
                forbidden.Add($"第 {rowNo} 行（学号 {r.Code} · 班级 {cls.Name} 属 {s.ClassDepartmentName(cls)}）");
            }
        }
        return (IsGlobal: isGlobal, Forbidden: forbidden);
    });

    if (precheck.Forbidden.Count > 0) {
        return Results.Json(new {
            error = $"学籍白名单导入已整批拦截：包含 {precheck.Forbidden.Count} 行非本院系班级记录（{string.Join("；", precheck.Forbidden.Take(8))}）",
            forbiddenRows = precheck.Forbidden
        }, statusCode: 403);
    }

    int succeeded = 0, failed = 0;
    var results = new List<object>();
    db.Change(s => {
        var now = CampusClock.Now;
        var caller = s.FindUser(actor)!;
        for (int idx = 0; idx < rows.Length; idx++) {
            var r = rows[idx];
            var rowNo = r.Row is > 0 ? r.Row.Value : idx + 1;
            var code = (r.Code ?? "").Trim();
            var realName = (r.RealName ?? "").Trim();
            if (code.Length is < 2 or > 64) {
                failed++;
                results.Add(new { row = rowNo, code, ok = false, error = "学号长度须为 2 至 64 位" });
                continue;
            }
            if (!Store.IsPersonName(realName)) {
                failed++;
                results.Add(new { row = rowNo, code, ok = false, error = "真实姓名只能包含中文或英文字母" });
                continue;
            }
            SchoolClass cls;
            try {
                cls = s.ResolveClassStrict(r.ClassId);
                Store.Check(cls.Active == 1, $"班级已停用：{cls.Name}");
            } catch (InvalidDataException ex) {
                failed++;
                results.Add(new { row = rowNo, code, ok = false, error = ex.Message });
                continue;
            }
            var existIdx = s.StudentRosters.FindIndex(sr => string.Equals(sr.Code, code, StringComparison.OrdinalIgnoreCase));
            var entry = new StudentRoster(code, realName, cls.Id, caller.Name, now);
            if (existIdx >= 0) s.StudentRosters[existIdx] = entry;
            else s.StudentRosters.Add(entry);
            succeeded++;
            results.Add(new { row = rowNo, code, realName, classId = cls.Id, ok = true, error = "" });
        }
        if (succeeded > 0) {
            s.RecordAudit(caller.Name, caller.Role, "roster.import", "roster", $"{succeeded}",
                $"导入/更新官方学籍白名单成功 {succeeded} 条、失败 {failed} 条");
        } else {
            s.NoOp = true;
        }
    });

    var resp = new { succeeded, failed, results, error = failed > 0 && succeeded == 0 ? "全部学籍白名单行校验失败" : null };
    return failed > 0 && succeeded == 0 ? Results.Json(resp, statusCode: 400) : Results.Ok(resp);
}).RequireAuthorization();

app.MapPost(ApiRoutes.AdminRole, (RoleChange f, HttpContext c) => {
    object? customResp = null;
    db.Change(s => {
        var now = CampusClock.Now;
        var caller = s.FindUser(c.User.Identity?.Name);
        Store.Permit(s.HasPermission(caller, "account:manage", "any", "", now), "当前账号无角色与归属管理权限");
        bool isGlobal = s.HasPermission(caller, "account:manage", "global", "", now);
        var i = s.Users.FindIndex(u => string.Equals(u.Name, f.Name, StringComparison.OrdinalIgnoreCase));
        var reqRole = (f.Role ?? "").Trim();
        Store.Check(reqRole != "disabled", "停用账号已独立为账号状态，请使用「停用/启用账号」操作，无需覆盖原角色");
        Store.Check(i >= 0 && State.ValidRoles.Contains(reqRole), "账号或目标角色无效");
        var cur = s.Users[i];
        Store.Permit(s.CanManageTargetAccount(caller, cur, "account:manage", now), "无权跨院系或越级修改该账号角色与归属");
        if (!isGlobal) {
            Store.Permit(reqRole is "student" or "teacher", "院系管理员仅可将本院账号调整为学生或教师角色");
        }

        var (nextClassId, targetDepts) = s.ValidateRoleAndDepartmentTarget(caller!, isGlobal, "account:manage", cur, reqRole, f.ClassId, f.DepartmentIds, now);
        if ((cur.Role == "admin" || reqRole == "admin") && cur.Role != reqRole) {
            Store.Permit(caller!.Role == "admin", "仅系统管理员可提升或变更系统管理员角色");
            if (s.ActiveAdminCount >= 2) {
                var payload = JsonSerializer.Serialize(new PendingRoleAdminPayload(cur.Name, reqRole, nextClassId, targetDepts, f.ClearManualGrants == true));
                var pa = s.EnqueuePendingAdminAction(
                    "user.role_admin",
                    cur.Name,
                    payload,
                    $"变更管理员角色归属：「{cur.RealName}（{cur.Name}）」 {cur.Role} -> {reqRole}",
                    caller.Name,
                    now);
                customResp = new {
                    ok = true,
                    pendingConfirmation = true,
                    pendingActionId = pa.Id,
                    summary = pa.Summary,
                    expiresAt = pa.ExpiresAt.ToString("O", CultureInfo.InvariantCulture),
                    message = "提升或降级系统管理员角色须经第二名系统管理员复核确认，确认通过后立即生效。"
                };
                return;
            }
        }

        bool singleSelf = (cur.Role == "admin" || reqRole == "admin") && cur.Role != reqRole;
        var retainedManual = s.ExecuteRoleAndDepartmentChange(cur.Name, reqRole, nextClassId, f.DepartmentIds != null ? targetDepts : null, f.ClearManualGrants == true, caller!.Name, caller.Role, now, singleSelf);
        if (singleSelf || retainedManual.Length > 0) {
            customResp = new {
                ok = true,
                singleAdminSelfConfirmed = singleSelf,
                retainedManualGrants = retainedManual,
                warning = singleSelf ? "操作前系统仅有 1 名启用中的系统管理员，本次管理员角色变更已按单管理员自确认执行并记入强审计日志。" : null
            };
        }
    });
    return Results.Ok(customResp ?? new { ok = true });
}).RequireAuthorization();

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

app.MapPost(ApiRoutes.AdminClass, (ClassInput ci, HttpContext c) => {
    var actor = c.User.Identity?.Name ?? "";
    if (ci.PreviewOnly == true) {
        return Results.Ok(db.Read(s => {
            var now = CampusClock.Now;
            var caller = s.FindUser(actor);
            Store.Permit(s.HasPermission(caller, "class:manage", "any", "", now), "当前账号无班级建制管理权限");
            var cur = s.Classes.FirstOrDefault(x => string.Equals(x.Id, (ci.Id ?? "").Trim(), StringComparison.OrdinalIgnoreCase));
            Store.Check(cur != null, "班级不存在");
            Store.Permit(s.CanManageClass(caller, cur!, now), "无权跨院系查看或调整该班级");
            var deptKey = !string.IsNullOrWhiteSpace(ci.DepartmentId) ? ci.DepartmentId : (ci.DepartmentCode ?? "");
            var targetDept = s.ResolveAssignableDepartmentStrict(deptKey, ci.Department);
            if (!string.Equals(cur!.DepartmentId, targetDept.Id, StringComparison.OrdinalIgnoreCase)) {
                Store.Permit(
                    s.HasPermission(caller, "class:manage", "global", "", now)
                    || s.HasPermission(caller, "class:manage", "department", targetDept.Id, now),
                    "班级划出本院系需同时持有目标院系或全局班级管理授权");
            }
            var stuNames = s.Users
                .Where(u => u.Role == "student" && string.Equals(u.ClassId, cur.Id, StringComparison.OrdinalIgnoreCase))
                .Select(u => u.Name)
                .ToHashSet(StringComparer.OrdinalIgnoreCase);
            int pendingBookings = s.Bookings.Count(b => stuNames.Contains(b.Owner) && s.EffectiveBookingStatus(b, now) == "待审核");
            int courseCnt = s.Courses.Count(cr => string.Equals(cr.ClassId, cur.Id, StringComparison.OrdinalIgnoreCase));
            int targetedAnns = s.Announcements.Count(a => a.TargetScope == "class" && string.Equals(a.TargetValue, cur.Id, StringComparison.OrdinalIgnoreCase));
            return new {
                preview = true,
                classId = cur.Id,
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
        var now = CampusClock.Now;
        var caller = s.FindUser(actor);
        Store.Permit(s.HasPermission(caller, "class:manage", "any", "", now), "当前账号无班级建制管理权限");
        bool isGlobal = s.HasPermission(caller, "class:manage", "global", "", now);
        var existing = ci.IsEdit == true
            ? s.Classes.FirstOrDefault(x => string.Equals(x.Id, (ci.Id ?? "").Trim(), StringComparison.OrdinalIgnoreCase))
            : s.Classes.FirstOrDefault(x => string.Equals(x.Id, (ci.Id ?? "").Trim(), StringComparison.OrdinalIgnoreCase));
        if (existing != null) {
            Store.Permit(s.CanManageClass(caller, existing, now), "无权跨院系编辑该班级");
        }
        var nextHeadTeacherId = ci.HeadTeacherId != null ? ci.HeadTeacherId.Trim() : (existing?.HeadTeacherId ?? "");
        int nextActive = ci.Active.HasValue ? (ci.Active.Value ? 1 : 0) : (existing?.Active ?? 1);
        var deptKey = !string.IsNullOrWhiteSpace(ci.DepartmentId) ? ci.DepartmentId : (ci.DepartmentCode ?? "");
        var targetDept = (existing != null && string.IsNullOrWhiteSpace(deptKey) && string.IsNullOrWhiteSpace(ci.Department))
            ? (s.FindDepartment(existing.DepartmentId) ?? s.ResolveAssignableDepartmentStrict(deptKey, ci.Department))
            : s.ResolveAssignableDepartmentStrict(deptKey, ci.Department);
        if (!targetDept.IsUnassigned) {
            Store.Permit(
                isGlobal || s.HasPermission(caller, "class:manage", "department", targetDept.Id, now),
                "无权在该目标院系下创建或迁入班级");
        } else {
            Store.Permit(isGlobal, "未分配院系班级仅系统管理员可直接维护");
        }
        if (!isGlobal && !string.IsNullOrEmpty(nextHeadTeacherId) && !string.Equals(nextHeadTeacherId, existing?.HeadTeacherId, StringComparison.OrdinalIgnoreCase)) {
            var htAcc = s.FindUser(nextHeadTeacherId);
            if (htAcc != null && htAcc.Role == "teacher" && htAcc.IsActive) {
                var htDepts = s.GetAccountDepartmentIds(htAcc);
                Store.Permit(htDepts.Any(d => string.Equals(d, targetDept.Id, StringComparison.OrdinalIgnoreCase)),
                    "院系管理员仅可任命本院系教师担任班主任，跨院系任命需系统管理员全局确认");
            }
        }
        var candidate = new SchoolClass(ci.Id, ci.Name, ci.Grade, ci.Department ?? "", targetDept.Id, nextHeadTeacherId, nextActive);
        if (!s.UpsertClass(candidate, isEditOnly: ci.IsEdit == true, allowOverwrite: false, actor: caller!.Name)) {
            s.NoOp = true;
            return;
        }
        var saved = s.Classes.First(x => string.Equals(x.Id, (ci.Id ?? "").Trim(), StringComparison.OrdinalIgnoreCase));
        s.RecordAudit(caller.Name, caller.Role, ci.IsEdit == true ? "class.update" : "class.create", "class", saved.Id,
            $"{(ci.IsEdit == true ? "修改" : "新增")}班级「{saved.Name}」（{saved.Grade} · 院系：{s.ClassDepartmentName(saved)} · 班主任：{(string.IsNullOrEmpty(saved.HeadTeacherId) ? "未指派" : saved.HeadTeacherId)}）",
            existing == null ? "" : $"{{\"departmentId\":\"{existing.DepartmentId}\",\"headTeacherId\":\"{existing.HeadTeacherId}\"}}",
            $"{{\"departmentId\":\"{saved.DepartmentId}\",\"headTeacherId\":\"{saved.HeadTeacherId}\"}}");
    });
}).RequireAuthorization();

app.MapPost(ApiRoutes.AdminClassDelete, (KeyInput f, HttpContext http) => {
    if (f.PreviewOnly == true) {
        return Results.Ok(db.Read(s => {
            var now = CampusClock.Now;
            var caller = s.FindUser(http.User.Identity?.Name);
            Store.Permit(s.HasPermission(caller, "class:manage", "any", "", now), "当前账号无班级删除权限");
            var cid = (f.Id ?? "").Trim();
            var cls = s.Classes.FirstOrDefault(c => string.Equals(c.Id, cid, StringComparison.OrdinalIgnoreCase));
            Store.Check(cls != null, "班级不存在");
            Store.Permit(s.CanManageClass(caller, cls!, now), "无权跨院系查看或删除该班级");
            var stuCnt = s.Users.Count(u => u.Role == "student" && string.Equals(u.ClassId, cid, StringComparison.OrdinalIgnoreCase));
            var crsCnt = s.Courses.Count(c => string.Equals(c.ClassId, cid, StringComparison.OrdinalIgnoreCase));
            var annCnt = s.Announcements.Count(a => a.TargetScope == "class" && string.Equals(a.TargetValue, cls!.Id, StringComparison.OrdinalIgnoreCase));
            var blockers = new List<string>();
            if (stuCnt > 0) blockers.Add($"仍有 {stuCnt} 名学生归属该班级");
            if (crsCnt > 0) blockers.Add($"仍有 {crsCnt} 门课程排给该班级");
            return new {
                previewOnly = true,
                id = cls!.Id,
                name = cls.Name,
                canDelete = blockers.Count == 0,
                blockers,
                impacts = new { students = stuCnt, courses = crsCnt, announcements = annCnt },
                softDeactivateHint = blockers.Count > 0 ? "建议改用「停用班级」以保留历史课表与学籍归属记录。" : ""
            };
        }));
    }
    db.Change(s => {
        var now = CampusClock.Now;
        var caller = s.FindUser(http.User.Identity?.Name);
        Store.Permit(s.HasPermission(caller, "class:manage", "any", "", now), "当前账号无班级删除权限");
        var cid = (f.Id ?? "").Trim();
        var idx = s.Classes.FindIndex(c => string.Equals(c.Id, cid, StringComparison.OrdinalIgnoreCase));
        Store.Check(idx >= 0, "班级不存在");
        Store.Permit(s.CanManageClass(caller, s.Classes[idx], now), "无权跨院系删除该班级");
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
        s.PermissionGrants.RemoveAll(g => g.ScopeType == "class" && string.Equals(g.ScopeId, removedClass.Id, StringComparison.OrdinalIgnoreCase));
        s.Classes.RemoveAt(idx);
        s.RecordAudit(caller!.Name, caller.Role, "class.delete", "class", removedClass.Id, $"删除班级「{removedClass.Name}」");
    });
    return Results.Ok(new { ok = true });
}).RequireAuthorization();

app.MapPost(ApiRoutes.AdminBooking, (Decision d, HttpContext c) => {
    if (!TryGetPermittedCaller(db, c, "booking:approve", out var caller)) return Results.Forbid();
    int processedCount = 0;
    long nextVer = 0;
    string nextUpdatedAt = "";
    db.Change(s => {
        var now = CampusClock.Now;
        s.SweepExpiredBookings(now);
        var currentCaller = s.FindUser(caller!.Name)!;
        var anchor = s.Bookings.FirstOrDefault(b => b.Id == d.Id);
        Store.Check(anchor != null, "预约记录不存在");

        if (d.ApplySeries == true && !string.IsNullOrEmpty(anchor!.SeriesId)) {
            var targets = s.Bookings
                .Where(b => b.SeriesId == anchor.SeriesId
                    && (d.Status == "已撤销"
                        ? (s.EffectiveBookingStatus(b, now) == "已通过" && !State.BookingEnded(b, now))
                        : s.EffectiveBookingStatus(b, now) is "待审核" or "需补充说明"))
                .Select(b => b.Id)
                .ToList();
            Store.Check(targets.Count > 0, "该周期预约组内没有符合条件的记录");
            foreach (var tid in targets) {
                s.ReviewPendingBooking(tid, d.Status, currentCaller, now, reason: d.Reason, requireReason: true, adminOverride: d.AdminOverride == true);
                processedCount++;
            }
        } else {
            s.ReviewPendingBooking(d.Id, d.Status, currentCaller, now, reason: d.Reason, requireReason: true, adminOverride: d.AdminOverride == true);
            processedCount = 1;
        }
        s.TouchVersion();
        nextVer = s.Version;
        nextUpdatedAt = s.UpdatedAt;
    }, bumpVersion: false);
    return Results.Ok(new { ok = true, version = nextVer, updatedAt = nextUpdatedAt, processedCount });
}).RequireAuthorization();

app.MapPost(ApiRoutes.AdminBookingBatch, (BatchDecision d, HttpContext c) => {
    if (!TryGetPermittedCaller(db, c, "booking:approve", out var caller)) return Results.Forbid();
    var ids = (d.Ids ?? []).Distinct().ToList();
    Store.Check(ids.Count is >= 1 and <= 200, "请选择 1 至 200 条申请");
    Store.Check(d.Status is "已通过" or "已拒绝" or "需补充说明" or "已撤销", "审核结果仅支持已通过、已拒绝、需补充说明或已撤销");
    var results = new List<object>();
    int forbiddenCount = 0;
    long nextVer = 0;
    string nextUpdatedAt = "";
    db.Change(s => {
        var now = CampusClock.Now;
        s.SweepExpiredBookings(now);
        var currentCaller = s.FindUser(caller!.Name)!;
        foreach (var id in ids) {
            try {
                s.ReviewPendingBooking(id, d.Status, currentCaller, now, reason: d.Reason, requireReason: true);
                results.Add(new { id, ok = true, error = "" });
            } catch (ForbiddenAccessException ex) {
                forbiddenCount++;
                results.Add(new { id, ok = false, error = ex.Message });
            } catch (InvalidDataException ex) {
                results.Add(new { id, ok = false, error = ex.Message });
            }
        }
        s.TouchVersion();
        nextVer = s.Version;
        nextUpdatedAt = s.UpdatedAt;
    }, bumpVersion: false);
    if (forbiddenCount == ids.Count) {
        return Results.Json(new { error = "无权跨院系或超范围批量审核所选预约申请", results }, statusCode: 403);
    }
    return Results.Ok(new { version = nextVer, updatedAt = nextUpdatedAt, results });
}).RequireAuthorization();

app.MapPost(ApiRoutes.AdminRepair, (RepairDecision d, HttpContext c) => {
    if (!TryGetPermittedCaller(db, c, "repair:manage", out var caller)) return Results.Forbid();
    object? resp = null;
    db.Change(s => {
        var now = CampusClock.Now;
        var currentCaller = s.FindUser(caller!.Name)!;
        bool isAdmin = currentCaller.Role == "admin";
        var i = s.Repairs.FindIndex(r => r.Id == d.Id);
        Store.Check(i >= 0, "报修工单不存在");
        var cur = s.Repairs[i];
        if (d.ExpectedVersion.HasValue && d.ExpectedVersion.Value != cur.Version) {
            throw new ConflictDataException("工单已被其他人更新，请刷新后重试");
        }

        // 兼容旧版只传 status("处理中"/"已完成") 与新版显式 action
        var action = (d.Action ?? "").Trim().ToLowerInvariant();
        if (action.Length == 0) {
            action = d.Status switch {
                "已接单" => "accept",
                "处理中" => "start",
                "已挂起" => "suspend",
                "待验收" or "已完成" => "complete",
                "已驳回" => "reject",
                _ => ""
            };
        }
        Store.Check(action.Length > 0, "请指定有效的工单处理动作");
        var loc = string.IsNullOrEmpty(cur.Room) ? s.BuildingLabel(cur.Building) : s.RoomLabel(cur.Room);
        bool isAssignee = !string.IsNullOrEmpty(cur.AssigneeId) && string.Equals(cur.AssigneeId, currentCaller.Name, StringComparison.OrdinalIgnoreCase);

        void EnsureInScope() => Store.Permit(s.CanManageRepair(currentCaller, cur, now), "该报修工单不在您的负责工种或楼栋范围内");
        void EnsureAssigneeOrAdmin() => Store.Permit(isAssignee || isAdmin,
            string.IsNullOrEmpty(cur.AssigneeId) ? "请先认领接单后再操作该工单" : $"该工单已由处理人「{cur.AssigneeId}」锁定，其他维修专员仅可查看或留言");

        void PreemptBookingsForRepair(string scope, DateTimeOffset expTime) {
            if (scope == "none") return;
            var extra = $"（预计恢复时间：{expTime:yyyy-MM-dd HH:mm}）";
            bool Affected(string room, DateOnly date, int start, int end) {
                bool match = scope == "building"
                    ? s.Rooms.Any(x => x.Id == room && x.Building == cur.Building)
                    : (room == cur.Room || (cur.Room == "" && s.Rooms.Any(x => x.Id == room && x.Building == cur.Building)));
                if (!match) return false;
                var day0 = new DateTimeOffset(date.Year, date.Month, date.Day, 0, 0, 0, CampusClock.ZoneOffset);
                return day0.AddMinutes(end) > now && day0.AddMinutes(start) < expTime;
            }
            for (int bi = 0; bi < s.Bookings.Count; bi++) {
                var bk = s.Bookings[bi];
                var bSt = s.EffectiveBookingStatus(bk, now);
                if (bSt is not ("待审核" or "需补充说明") || !Affected(bk.Room, bk.Date, bk.Start, bk.End)) continue;
                var mReason = $"因教室设施进入维修{extra}已自动退回";
                s.Bookings[bi] = bk with { Status = "因维护取消", ReviewReason = mReason };
                s.RecordBookingEvent("booking", bk.Id, "preempt_maintenance", bSt, "因维护取消", currentCaller.Name, currentCaller.Role, mReason, now);
                s.TryNotifyUser(bk.Owner, "booking", "待审预约因教室维护已自动取消",
                    $"您申请预约的 {s.RoomLabel(bk.Room)}（{bk.Date:yyyy-MM-dd} {State.FormatClock(bk.Start)}-{State.FormatClock(bk.End)}）{mReason}，请另选其他空闲空间。", "bookings", bk.Id.ToString());
            }
            foreach (var b in s.Bookings.Where(b => b.Status == "已通过" && Affected(b.Room, b.Date, b.Start, b.End)).ToList()) {
                s.TryNotifyUser(b.Owner, "booking", "预约教室进入维修", $"您已通过的预约 {s.RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {State.FormatClock(b.Start)}-{State.FormatClock(b.End)}）所在空间正在维修{extra}，届时可能无法使用，请留意或原地改期。", "bookings", b.Id.ToString());
            }
            for (int wi = 0; wi < s.Waitlists.Count; wi++) {
                var w = s.Waitlists[wi];
                if (!Affected(w.Room, w.Date, w.Start, w.End)) continue;
                if (w.Status == "待确认递补") {
                    s.Waitlists[wi] = w with { Status = "候补中", OfferedUntil = "", SkipReason = $"因空间进入维修{extra}暂停递补" };
                    s.RecordBookingEvent("waitlist", w.Id, "preempt_maintenance", "待确认递补", "候补中", currentCaller.Name, currentCaller.Role, "维修暂停递补", now);
                    s.TryNotifyUser(w.Owner, "booking", "候补递补因维修暂停", $"您待确认的 {s.RoomLabel(w.Room)}（{w.Date:yyyy-MM-dd} {State.FormatClock(w.Start)}-{State.FormatClock(w.End)}）进入维修{extra}，已保留排位待完工后重新递补。", "bookings", w.Id.ToString());
                } else if (w.Status == "候补中") {
                    s.TryNotifyUser(w.Owner, "booking", "候补教室进入维修", $"您候补的 {s.RoomLabel(w.Room)}（{w.Date:yyyy-MM-dd} {State.FormatClock(w.Start)}-{State.FormatClock(w.End)}）所在空间正在维修{extra}，维修期间不会递补。", "bookings", w.Id.ToString());
                }
            }
        }

        switch (action) {
            case "accept": {
                EnsureInScope();
                // B4: 自报回避——报修人不可认领自己提交的工单
                Store.Permit(isAdmin || !string.Equals(cur.Owner, currentCaller.Name, StringComparison.OrdinalIgnoreCase), "不能认领自己提交的报修工单，请由其他维修专员处理");
                if (cur.Status != "待处理" || !string.IsNullOrEmpty(cur.AssigneeId)) {
                    var holder = string.IsNullOrEmpty(cur.AssigneeId) ? "他人" : (s.FindUser(cur.AssigneeId)?.RealName ?? cur.AssigneeId);
                    throw new ConflictDataException($"该工单已被「{holder}」接单或状态已变更为「{cur.Status}」");
                }
                s.Repairs[i] = cur with {
                    Status = "已接单",
                    AssigneeId = currentCaller.Name,
                    AcceptedAt = now.ToString("O", CultureInfo.InvariantCulture),
                    Version = cur.Version + 1
                };
                // §8.7 / §8.9 ⑦: 他人接单后，清除其他维修专员的待认领待办
                s.ResolveTodoNotifications("repair", cur.Id.ToString(), now);
                s.RecordRepairEvent(cur.Id, "accept", "待处理", "已接单", currentCaller.Name, currentCaller.Role, "认领接单锁定", now);
                s.NotifyRepairStakeholders(s.Repairs[i], $"报修工单已被接单（{loc}）",
                    $"维修专员 {(string.IsNullOrWhiteSpace(currentCaller.RealName) ? currentCaller.Name : currentCaller.RealName)} 已认领您的报修「{loc} · {cur.Note}」，即将安排处理。", excludeUser: currentCaller.Name);
                s.RecordAudit(currentCaller.Name, currentCaller.Role, "repair.accept", "repair", cur.Id.ToString(), $"认领锁定报修工单「{loc}」");
                resp = new { ok = true, action = "accept", status = "已接单", assigneeId = currentCaller.Name, message = "已成功认领并锁定该工单" };
                break;
            }
            case "start": {
                if (cur.Status == "待处理") {
                    EnsureInScope();
                    Store.Permit(isAdmin || !string.Equals(cur.Owner, currentCaller.Name, StringComparison.OrdinalIgnoreCase), "不能处理自己提交的报修工单");
                    if (!string.IsNullOrEmpty(cur.AssigneeId) && !isAssignee && !isAdmin) {
                        throw new ConflictDataException($"该工单已被「{cur.AssigneeId}」接单锁定");
                    }
                } else {
                    Store.Check(cur.Status is "已接单" or "已挂起" or "已重开", $"当前状态「{cur.Status}」不可开始处理");
                    EnsureAssigneeOrAdmin();
                }
                DateTimeOffset parsedExp;
                if (!string.IsNullOrWhiteSpace(d.ExpectedEnd)) {
                    Store.Check(CampusClock.TryParseExpectedEnd(d.ExpectedEnd, out parsedExp) && parsedExp > now, "预计恢复时间须晚于当前时间");
                } else {
                    parsedExp = now.AddHours(4);
                }
                var impactScope = State.NormalizeImpactScope(d.ImpactScope ?? cur.ImpactScope, cur.Room);
                var prevSt = cur.Status;
                var assignee = string.IsNullOrEmpty(cur.AssigneeId) ? currentCaller.Name : cur.AssigneeId;
                var acceptedAt = string.IsNullOrEmpty(cur.AcceptedAt) ? now.ToString("O", CultureInfo.InvariantCulture) : cur.AcceptedAt;
                s.Repairs[i] = cur with {
                    Status = "处理中",
                    AssigneeId = assignee,
                    AcceptedAt = acceptedAt,
                    StartedAt = string.IsNullOrEmpty(cur.StartedAt) ? now.ToString("O", CultureInfo.InvariantCulture) : cur.StartedAt,
                    ExpectedEnd = parsedExp.ToString("O", CultureInfo.InvariantCulture),
                    ImpactScope = impactScope,
                    Version = cur.Version + 1
                };
                s.ResolveTodoNotifications("repair", cur.Id.ToString(), now);
                s.RecordRepairEvent(cur.Id, "start", prevSt, "处理中", currentCaller.Name, currentCaller.Role,
                    $"开始维修（影响范围：{impactScope}，预计恢复：{parsedExp:yyyy-MM-dd HH:mm}）", now);
                s.NotifyRepairStakeholders(s.Repairs[i], $"报修工单已开始处理（{loc}）",
                    $"工单「{loc} · {cur.Note}」已开始维修，预计恢复时间 {parsedExp:yyyy-MM-dd HH:mm}。", excludeUser: currentCaller.Name);
                s.RecordAudit(currentCaller.Name, currentCaller.Role, "repair.start", "repair", cur.Id.ToString(),
                    $"开始处理报修工单「{loc}」（影响范围：{impactScope}，预计恢复：{parsedExp:yyyy-MM-dd HH:mm}）");
                PreemptBookingsForRepair(impactScope, parsedExp);
                resp = new { ok = true, action = "start", status = "处理中", expectedEnd = s.Repairs[i].ExpectedEnd, impactScope, message = "已开始维修处理" };
                break;
            }
            case "extend": {
                Store.Check(cur.Status is "处理中" or "已挂起" or "已重开", "仅处理中、挂起或重开工单可延期预计恢复时间");
                EnsureAssigneeOrAdmin();
                Store.Check(CampusClock.TryParseExpectedEnd(d.ExpectedEnd, out var nextExp) && nextExp > now, "新的预计恢复时间须晚于当前时间");
                var reason = (d.Reason ?? "").Trim();
                Store.Check(reason.Length is >= 2 and <= 300, "更新预计恢复时间须填写 2 至 300 字延期说明");
                var impactScope = State.NormalizeImpactScope(d.ImpactScope ?? cur.ImpactScope, cur.Room);
                s.Repairs[i] = cur with {
                    ExpectedEnd = nextExp.ToString("O", CultureInfo.InvariantCulture),
                    ImpactScope = impactScope,
                    StatusReason = reason,
                    Version = cur.Version + 1
                };
                s.RecordRepairEvent(cur.Id, "extend", cur.Status, cur.Status, currentCaller.Name, currentCaller.Role,
                    $"延期至 {nextExp:yyyy-MM-dd HH:mm}：{reason}", now);
                s.NotifyRepairStakeholders(s.Repairs[i], $"报修预计恢复时间延期（{loc}）",
                    $"工单「{loc} · {cur.Note}」预计恢复时间更新为 {nextExp:yyyy-MM-dd HH:mm}，原因：{reason}。", excludeUser: currentCaller.Name);
                PreemptBookingsForRepair(impactScope, nextExp);
                resp = new { ok = true, action = "extend", expectedEnd = s.Repairs[i].ExpectedEnd, message = "已更新预计恢复时间并通知相关人员" };
                break;
            }
            case "suspend": {
                Store.Check(cur.Status is "处理中" or "已重开", "仅处理中或重开工单可挂起");
                EnsureAssigneeOrAdmin();
                var reason = (d.Reason ?? "").Trim();
                Store.Check(reason.Length is >= 2 and <= 300, "挂起工单须填写 2 至 300 字原因（如待采购配件）");
                var prevSt = cur.Status;
                s.Repairs[i] = cur with { Status = "已挂起", StatusReason = reason, Version = cur.Version + 1 };
                s.RecordRepairEvent(cur.Id, "suspend", prevSt, "已挂起", currentCaller.Name, currentCaller.Role, reason, now);
                s.NotifyRepairStakeholders(s.Repairs[i], $"报修工单已挂起（{loc}）", $"工单「{loc} · {cur.Note}」暂挂等待：{reason}。", excludeUser: currentCaller.Name);
                resp = new { ok = true, action = "suspend", status = "已挂起", message = "工单已挂起" };
                break;
            }
            case "resume": {
                Store.Check(cur.Status == "已挂起", "仅已挂起工单可恢复处理");
                EnsureAssigneeOrAdmin();
                DateTimeOffset nextExp = now.AddHours(4);
                if (!string.IsNullOrWhiteSpace(d.ExpectedEnd)) {
                    Store.Check(CampusClock.TryParseExpectedEnd(d.ExpectedEnd, out nextExp) && nextExp > now, "预计恢复时间须晚于当前时间");
                }
                s.Repairs[i] = cur with { Status = "处理中", ExpectedEnd = nextExp.ToString("O", CultureInfo.InvariantCulture), StatusReason = "", Version = cur.Version + 1 };
                s.RecordRepairEvent(cur.Id, "resume", "已挂起", "处理中", currentCaller.Name, currentCaller.Role, $"恢复处理，预计恢复 {nextExp:yyyy-MM-dd HH:mm}", now);
                s.NotifyRepairStakeholders(s.Repairs[i], $"报修工单已恢复处理（{loc}）", $"工单「{loc} · {cur.Note}」已恢复维修处理。", excludeUser: currentCaller.Name);
                resp = new { ok = true, action = "resume", status = "处理中", message = "工单已恢复处理" };
                break;
            }
            case "complete": {
                Store.Check(cur.Status is "处理中" or "已重开", "仅处理中或已重开的工单可提交完工");
                EnsureAssigneeOrAdmin();
                var compPhoto = (d.PhotoData ?? "").Trim();
                if (compPhoto.Length > 0) {
                    Store.Check(compPhoto.Length <= 320_000 && RepairPhoto.IsValid(compPhoto), "完工照片须为 JPG/PNG/WebP 格式且不超过 240KB");
                    s.RepairPhotos.Add(new RepairPhotoItem(Guid.NewGuid(), cur.Id.ToString(), "after", currentCaller.Name, compPhoto, now));
                }
                var prevSt = cur.Status;
                var assignee = string.IsNullOrEmpty(cur.AssigneeId) ? currentCaller.Name : cur.AssigneeId;
                s.Repairs[i] = cur with {
                    Status = "待验收",
                    AssigneeId = assignee,
                    CompletedAt = now.ToString("O", CultureInfo.InvariantCulture),
                    ExpectedEnd = "",
                    StatusReason = (d.Reason ?? "").Trim(),
                    Version = cur.Version + 1
                };
                s.ResolveTodoNotifications("repair", cur.Id.ToString(), now);
                s.RecordRepairEvent(cur.Id, "complete", prevSt, "待验收", currentCaller.Name, currentCaller.Role,
                    string.IsNullOrWhiteSpace(d.Reason) ? "提交完工待报修人验收" : d.Reason!.Trim(), now);
                s.Notify(cur.Owner, "repair", $"报修已完工待验收（{loc}）",
                    $"您报修的「{loc} · {cur.Note}」已修复完工，空间已恢复开放；请于 72 小时内前往报修页确认验收（超时将自动确认）。",
                    "repairs", cur.Id.ToString(), refType: "repair", refId: cur.Id.ToString(),
                    dedupKey: $"repair-confirm:{cur.Id}", isTodo: true, priority: "high", actorId: currentCaller.Name, nowOverride: now);
                foreach (var fl in s.RepairFollowers.Where(f => string.Equals(f.RepairId, cur.Id.ToString(), StringComparison.OrdinalIgnoreCase)).ToList()) {
                    if (string.Equals(fl.AccountId, cur.Owner, StringComparison.OrdinalIgnoreCase)) continue;
                    s.Notify(fl.AccountId, "repair", $"关注的报修已完工（{loc}）",
                        $"您关注的报修「{loc} · {cur.Note}」已修复完工，空间已恢复开放。",
                        "repairs", cur.Id.ToString(), refType: "repair", refId: cur.Id.ToString(), actorId: currentCaller.Name, nowOverride: now);
                }
                s.RecordAudit(currentCaller.Name, currentCaller.Role, "repair.complete", "repair", cur.Id.ToString(), $"提交报修工单完工待验收「{loc}」");
                s.SweepAndPromoteAllWaitlists(now);
                resp = new { ok = true, action = "complete", status = "待验收", message = "已提交完工，等待报修人确认验收（空间已恢复开放）" };
                break;
            }
            case "reject": {
                Store.Check(cur.Status is "待处理" or "已接单", "仅待处理或已接单工单可驳回");
                if (cur.Status == "待处理") EnsureInScope();
                else EnsureAssigneeOrAdmin();
                var reason = (d.Reason ?? "").Trim();
                Store.Check(reason.Length is >= 2 and <= 300, "驳回报修工单须填写 2 至 300 字驳回原因");
                var prevSt = cur.Status;
                s.Repairs[i] = cur with { Status = "已驳回", StatusReason = reason, Version = cur.Version + 1 };
                s.ResolveTodoNotifications("repair", cur.Id.ToString(), now);
                s.RecordRepairEvent(cur.Id, "reject", prevSt, "已驳回", currentCaller.Name, currentCaller.Role, reason, now);
                s.NotifyRepairStakeholders(s.Repairs[i], $"报修工单已驳回（{loc}）", $"工单「{loc} · {cur.Note}」已被驳回，原因：{reason}。", excludeUser: currentCaller.Name);
                s.RecordAudit(currentCaller.Name, currentCaller.Role, "repair.reject", "repair", cur.Id.ToString(), $"驳回报修工单「{loc}」：{reason}");
                s.SweepAndPromoteAllWaitlists(now);
                resp = new { ok = true, action = "reject", status = "已驳回", message = "工单已驳回" };
                break;
            }
            case "dispatch": {
                Store.Permit(isAdmin || s.HasPermission(currentCaller, "repair:manage", "global", "", now), "仅系统管理员或全局维修负责人可执行派单");
                Store.Check(cur.Status is "待处理" or "已接单", "仅待处理或已接单工单可派单");
                var target = s.FindUser(d.AssigneeId);
                Store.Check(target != null && target.IsActive, "目标处理人账号不存在或已停用");
                Store.Permit(!string.Equals(target!.Name, cur.Owner, StringComparison.OrdinalIgnoreCase) || target.Role == "admin", "不能将工单指派给报修人本人（自报回避）");
                var prevSt = cur.Status;
                s.Repairs[i] = cur with {
                    Status = "已接单",
                    AssigneeId = target.Name,
                    AcceptedAt = now.ToString("O", CultureInfo.InvariantCulture),
                    Version = cur.Version + 1
                };
                s.ResolveTodoNotifications("repair", cur.Id.ToString(), now);
                s.RecordRepairEvent(cur.Id, "dispatch", prevSt, "已接单", currentCaller.Name, currentCaller.Role, $"派单给 {target.RealName}({target.Name})", now);
                s.TryNotifyUser(target.Name, "repair", $"收到指派报修工单（{loc}）", $"管理员已将「{loc} · {cur.Note}」指派给您处理，请及时开工或说明原因退单。", "repairs", cur.Id.ToString());
                s.TryNotifyUser(cur.Owner, "repair", $"报修工单已指派处理人（{loc}）", $"您的报修「{loc} · {cur.Note}」已指派给 {target.RealName} 处理。", "repairs", cur.Id.ToString());
                s.RecordAudit(currentCaller.Name, currentCaller.Role, "repair.dispatch", "repair", cur.Id.ToString(), $"派单「{loc}」给 {target.Name}");
                resp = new { ok = true, action = "dispatch", assigneeId = target.Name, message = $"已指派给 {target.RealName}" };
                break;
            }
            case "transfer": {
                Store.Check(cur.Status is "已接单" or "处理中" or "已挂起" or "已重开", "当前状态不可转派");
                EnsureAssigneeOrAdmin();
                var target = s.FindUser(d.AssigneeId);
                Store.Check(target != null && target.IsActive, "转派目标处理人不存在或已停用");
                Store.Check(!string.Equals(target!.Name, cur.AssigneeId, StringComparison.OrdinalIgnoreCase), "不能转派给当前处理人本人");
                Store.Permit(!string.Equals(target.Name, cur.Owner, StringComparison.OrdinalIgnoreCase) || target.Role == "admin", "不能转派给报修人本人（自报回避）");
                var reason = (d.Reason ?? "").Trim();
                Store.Check(reason.Length <= 300, "转派说明不能超过 300 字");
                var prevAssignee = cur.AssigneeId;
                s.Repairs[i] = cur with { AssigneeId = target.Name, Version = cur.Version + 1 };
                s.RecordRepairEvent(cur.Id, "transfer", cur.Status, cur.Status, currentCaller.Name, currentCaller.Role,
                    $"转派：{prevAssignee} -> {target.Name}{(reason.Length > 0 ? $"（{reason}）" : "")}", now);
                s.TryNotifyUser(target.Name, "repair", $"收到转派报修工单（{loc}）", $"工单「{loc} · {cur.Note}」已转派给您处理{(reason.Length > 0 ? $"（说明：{reason}）" : "")}。", "repairs", cur.Id.ToString());
                s.TryNotifyUser(cur.Owner, "repair", $"报修处理人已变更（{loc}）", $"您的报修「{loc} · {cur.Note}」已转派给 {target.RealName} 继续处理。", "repairs", cur.Id.ToString());
                s.RecordAudit(currentCaller.Name, currentCaller.Role, "repair.transfer", "repair", cur.Id.ToString(), $"转派报修工单「{loc}」：{prevAssignee} -> {target.Name}");
                resp = new { ok = true, action = "transfer", assigneeId = target.Name, message = $"已转派给 {target.RealName}" };
                break;
            }
            case "return_pool": {
                Store.Check(cur.Status is "已接单" or "处理中" or "已挂起" or "已重开", "当前状态不可退回工单池");
                EnsureAssigneeOrAdmin();
                var reason = (d.Reason ?? "").Trim();
                Store.Check(reason.Length is >= 2 and <= 300, "退单回池须填写 2 至 300 字退单原因");
                var prevSt = cur.Status;
                s.Repairs[i] = cur with {
                    Status = "待处理",
                    AssigneeId = "",
                    AcceptedAt = "",
                    ExpectedEnd = "",
                    StatusReason = reason,
                    Version = cur.Version + 1
                };
                s.ResolveTodoNotifications("repair", cur.Id.ToString(), now);
                s.RecordRepairEvent(cur.Id, "return_pool", prevSt, "待处理", currentCaller.Name, currentCaller.Role, reason, now);
                s.NotifyRepairScopedMaintainers(s.Repairs[i], $"报修工单已退回工单池待认领（{loc}）",
                    $"工单「{loc} · {cur.Note}」已退回工单池（原因：{reason}），请范围内维修专员重新认领。", now, excludeUser: currentCaller.Name);
                s.TryNotifyUser(cur.Owner, "repair", $"报修工单重新分配中（{loc}）", $"您的报修「{loc} · {cur.Note}」已退回工单池重新分配处理人。", "repairs", cur.Id.ToString());
                s.RecordAudit(currentCaller.Name, currentCaller.Role, "repair.return_pool", "repair", cur.Id.ToString(), $"退回工单池「{loc}」：{reason}");
                s.SweepAndPromoteAllWaitlists(now);
                resp = new { ok = true, action = "return_pool", status = "待处理", message = "已退回工单池并重新路由通知" };
                break;
            }
            default:
                throw new InvalidDataException($"不支持的维修管理动作：{action}");
        }
    });
    return Results.Ok(resp ?? new { ok = true });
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

management.MapPost(ApiRoutes.AdminBuildingDelete, (KeyInput f, HttpContext c) => {
    if (f.PreviewOnly == true) {
        return Results.Ok(db.Read(s => {
            var bid = (f.Id ?? "").Trim();
            var b = s.Buildings.FirstOrDefault(x => string.Equals(x.Id, bid, StringComparison.OrdinalIgnoreCase));
            Store.Check(b != null, "建筑不存在");
            var rmCnt = s.Rooms.Count(r => r.Building == b!.Id);
            var openRpCnt = s.Repairs.Count(r => r.Building == b!.Id && !State.IsRepairTerminal(r.Status));
            var historyRpCnt = s.Repairs.Count(r => r.Building == b!.Id);
            var planCnt = s.EvacuationPlans.Count(p => p.BuildingId == b!.Id);
            var blockers = new List<string>();
            if (rmCnt > 0) blockers.Add($"下辖仍有 {rmCnt} 间教室");
            if (openRpCnt > 0) blockers.Add($"仍有 {openRpCnt} 条未完结报修工单");
            return new {
                previewOnly = true,
                id = b!.Id,
                name = b.Name,
                canDelete = blockers.Count == 0,
                blockers,
                impacts = new { rooms = rmCnt, openRepairs = openRpCnt, totalRepairs = historyRpCnt, evacuationPlans = planCnt }
            };
        }));
    }
    db.Change(s => {
        var bid = (f.Id ?? "").Trim();
        var idx = s.Buildings.FindIndex(b => string.Equals(b.Id, bid, StringComparison.OrdinalIgnoreCase));
        Store.Check(idx >= 0, "建筑不存在");
        var actualId = s.Buildings[idx].Id;
        var rmCnt = s.Rooms.Count(r => r.Building == actualId);
        Store.Check(rmCnt == 0, $"无法删除建筑：该建筑下仍有 {rmCnt} 间教室，请先删除关联教室");
        var rpCnt = s.Repairs.Count(r => r.Building == actualId && !State.IsRepairTerminal(r.Status));
        Store.Check(rpCnt == 0, $"无法删除建筑：该建筑仍有 {rpCnt} 条未完成报修工单");
        int removedRepairs = s.Repairs.RemoveAll(r => r.Building == actualId);
        int removedPlans = s.EvacuationPlans.RemoveAll(p => p.BuildingId == actualId);
        var removedBuilding = s.Buildings[idx];
        s.Buildings.RemoveAt(idx);
        s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "building.delete", "building", actualId,
            $"删除建筑「{removedBuilding.Name}」，一并删除已完成报修 {removedRepairs} 条、疏散预案 {removedPlans} 份");
    });
    return Results.Ok(new { ok = true });
});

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

management.MapPost(ApiRoutes.AdminRoomDelete, (KeyInput f, HttpContext c) => {
    if (f.PreviewOnly == true) {
        return Results.Ok(db.Read(s => {
            var now = CampusClock.Now;
            var rm = s.Rooms.FirstOrDefault(r => string.Equals(r.Id, (f.Id ?? "").Trim(), StringComparison.OrdinalIgnoreCase));
            Store.Check(rm != null, "教室不存在");
            var rid = rm!.Id;
            var crsCnt = s.Courses.Count(x => x.Room == rid);
            var activeBkCnt = s.Bookings.Count(b => b.Room == rid && s.IsBookingOccupying(b, now));
            var totalBkCnt = s.Bookings.Count(b => b.Room == rid);
            var openRpCnt = s.Repairs.Count(r => r.Room == rid && !State.IsRepairTerminal(r.Status));
            var activeWlCnt = s.Waitlists.Count(w => w.Room == rid && w.Status is "候补中" or "待确认递补");
            var blockers = new List<string>();
            if (crsCnt > 0) blockers.Add($"排有 {crsCnt} 门课程");
            if (activeBkCnt > 0) blockers.Add($"有 {activeBkCnt} 条待审或已生效预约");
            if (openRpCnt > 0) blockers.Add($"有 {openRpCnt} 条未完结报修工单");
            if (activeWlCnt > 0) blockers.Add($"有 {activeWlCnt} 条活跃候补");
            return new {
                previewOnly = true,
                id = rid,
                name = s.RoomLabel(rid),
                canDelete = blockers.Count == 0,
                blockers,
                impacts = new { courses = crsCnt, activeBookings = activeBkCnt, historicalBookings = totalBkCnt, openRepairs = openRpCnt, activeWaitlists = activeWlCnt }
            };
        }));
    }
    db.Change(s => {
        var idx = s.Rooms.FindIndex(r => string.Equals(r.Id, (f.Id ?? "").Trim(), StringComparison.OrdinalIgnoreCase));
        Store.Check(idx >= 0, "教室不存在");
        var rid = s.Rooms[idx].Id;
        var crsCnt = s.Courses.Count(c => c.Room == rid);
        Store.Check(crsCnt == 0, $"无法删除教室：该教室排有 {crsCnt} 门课程，请先调课或删除关联课程");
        var bkCnt = s.Bookings.Count(b => b.Room == rid && s.IsBookingOccupying(b, CampusClock.Now));
        Store.Check(bkCnt == 0, $"无法删除教室：该教室有 {bkCnt} 条待审或已生效预约，请先取消预约");
        var rpCnt = s.Repairs.Count(r => r.Room == rid && !State.IsRepairTerminal(r.Status));
        Store.Check(rpCnt == 0, $"无法删除教室：该教室有未完成报修工单");
        var wlCnt = s.Waitlists.Count(w => w.Room == rid && w.Status is "候补中" or "待确认递补");
        Store.Check(wlCnt == 0, $"无法删除教室：该教室还有 {wlCnt} 条候补，请先取消");
        // Clean up completed repair logs and historical bookings/waitlists referencing this room so zero orphans remain (F-13)
        s.Repairs.RemoveAll(r => r.Room == rid);
        s.Waitlists.RemoveAll(w => w.Room == rid);
        s.Bookings.RemoveAll(b => b.Room == rid);
        s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "room.delete", "room", rid,
            $"删除教室 {s.RoomLabel(rid)}，并清理其历史预约、候补与已完成报修");
        s.Rooms.RemoveAt(idx);
    });
    return Results.Ok(new { ok = true });
});

app.MapPost(ApiRoutes.AdminCourse, (CourseInput f, HttpContext c) => {
    if (!TryGetPermittedCaller(db, c, "course:write", out var caller)) return Results.Forbid();
    return db.Change(s => {
        var now = CampusClock.Now;
        var currentCaller = s.FindUser(caller!.Name);
        Store.Permit(s.HasPermission(currentCaller, "course:write", "any", "", now), "当前账号无排课权限");
        var targetCls = s.ResolveClassStrict(f.ClassId);
        Store.Permit(s.CanWriteCourseForClass(currentCaller, targetCls.Id, now), "无权跨院系为该班级排课或调课");
        if (!string.IsNullOrWhiteSpace(f.Id)) {
            var existingCourse = s.Courses.FirstOrDefault(x => string.Equals(x.Id, f.Id.Trim(), StringComparison.OrdinalIgnoreCase));
            if (existingCourse != null && !string.Equals(existingCourse.ClassId, targetCls.Id, StringComparison.OrdinalIgnoreCase)) {
                Store.Permit(s.CanWriteCourseForClass(currentCaller, existingCourse.ClassId, now), "无权修改其他院系班级的现有课程");
            }
        }
        var (saved, _, scheduleChanged) = s.UpsertCourse(f, sendIndividualNotifications: true);
        s.RecordAudit(currentCaller!.Name, currentCaller.Role, "course.upsert", "course", saved.Id, $"维护课程《{saved.Name}》（{s.RoomLabel(saved.Room)} {State.WeekdayLabel(saved.Day)} {State.FormatClock(saved.Start)}-{State.FormatClock(saved.End)}）");
        if (scheduleChanged) {
            s.SweepAndPromoteAllWaitlists(now);
        }
    });
}).RequireAuthorization();

app.MapPost(ApiRoutes.AdminCourseDelete, (KeyInput f, HttpContext c) => {
    if (!TryGetPermittedCaller(db, c, "course:write", out var caller)) return Results.Forbid();
    return db.Change(s => {
        var now = CampusClock.Now;
        var currentCaller = s.FindUser(caller!.Name);
        Store.Permit(s.HasPermission(currentCaller, "course:write", "any", "", now), "当前账号无排课权限");
        var cid = (f.Id ?? "").Trim();
        var idx = s.Courses.FindIndex(x => x.Id == cid);
        Store.Check(idx >= 0, "课程不存在");
        var removed = s.Courses[idx];
        Store.Permit(s.CanWriteCourseForClass(currentCaller, removed.ClassId, now), "无权跨院系移除其他院系班级课程");
        s.Courses.RemoveAt(idx);
        var desc = $"原排于 {State.WeekdayLabel(removed.Day)} {State.FormatClock(removed.Start)}-{State.FormatClock(removed.End)}（{s.RoomLabel(removed.Room)}）的《{removed.Name}》已从课表中移除。";
        s.TryNotifyUser(removed.TeacherId, "course", $"课程移除通知：{removed.Name}", desc, "timetable");
        s.TryNotifyClass(removed.ClassId, "course", $"班级课表变更：{removed.Name} 已移除", desc, "timetable");
        s.RecordAudit(currentCaller!.Name, currentCaller.Role, "course.delete", "course", removed.Id, $"移除课程《{removed.Name}》");
        s.SweepAndPromoteAllWaitlists(now);
    });
}).RequireAuthorization();

// Unified Batch Import (Classes -> Rooms -> Courses with explicit-ID upsert, department scope pre-check, pre-import auto snapshot, idempotency, version bump, and audit) (F-8, F-9, F-18, E4, §8.3)
app.MapPost(ApiRoutes.AdminImport, (ImportInput f, HttpContext c) => {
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

    var callerName = c.User.Identity?.Name ?? "";
    var importScope = db.Read(s => {
        var now = CampusClock.Now;
        var caller = s.FindUser(callerName);
        Store.Permit(caller != null && caller.IsActive, "当前账号未启用");
        bool isAdmin = caller!.Role == "admin";
        if (rooms.Length > 0 || f.SemesterStartDate.HasValue) {
            Store.Permit(isAdmin || s.HasPermission(caller, "config:write", "global", "", now),
                "院系管理员仅可导入本院班级与排课数据，教室与学期起点仅限系统管理员操作");
        }
        if (classes.Length > 0) {
            Store.Permit(s.HasPermission(caller, "class:manage", "any", "", now), "当前账号无班级批量导入权限");
        }
        if (courses.Length > 0) {
            Store.Permit(s.HasPermission(caller, "course:write", "any", "", now), "当前账号无课程批量导入权限");
        }

        bool globalClass = s.HasPermission(caller, "class:manage", "global", "", now);
        bool globalCourse = s.HasPermission(caller, "course:write", "global", "", now);
        var forbiddenRows = new List<string>();
        var simulatedClassDept = s.Classes.ToDictionary(cl => cl.Id, cl => cl.DepartmentId, StringComparer.OrdinalIgnoreCase);
        var simulatedClassNameDept = s.Classes
            .GroupBy(cl => cl.Name, StringComparer.OrdinalIgnoreCase)
            .Where(g => g.Count() == 1)
            .ToDictionary(g => g.Key, g => g.First().DepartmentId, StringComparer.OrdinalIgnoreCase);

        if (!globalClass && classes.Length > 0) {
            for (int idx = 0; idx < classes.Length; idx++) {
                var cl = classes[idx];
                var rowNo = idx + 1;
                var deptKey = !string.IsNullOrWhiteSpace(cl.DepartmentId) ? cl.DepartmentId : (cl.DepartmentCode ?? "");
                Department? dept = null;
                try { dept = s.ResolveAssignableDepartmentStrict(deptKey, cl.Department); } catch { }
                if (dept != null) {
                    if (!s.HasPermission(caller, "class:manage", "department", dept.Id, now)) {
                        forbiddenRows.Add($"班级第 {rowNo} 行（{cl.Id} · 属 {dept.Name}）");
                    } else if (!string.IsNullOrWhiteSpace(cl.Id)) {
                        simulatedClassDept[cl.Id.Trim()] = dept.Id;
                        if (!string.IsNullOrWhiteSpace(cl.Name)) simulatedClassNameDept[cl.Name.Trim()] = dept.Id;
                    }
                }
                if (!string.IsNullOrWhiteSpace(cl.Id) && s.Classes.FirstOrDefault(x => string.Equals(x.Id, cl.Id.Trim(), StringComparison.OrdinalIgnoreCase)) is { } existCl) {
                    if (!s.CanManageClass(caller, existCl, now)) {
                        forbiddenRows.Add($"班级第 {rowNo} 行（无权覆盖现有班级 {existCl.Id} · 属 {s.ClassDepartmentName(existCl)}）");
                    }
                }
            }
        } else if (globalClass) {
            foreach (var cl in classes) {
                var deptKey = !string.IsNullOrWhiteSpace(cl.DepartmentId) ? cl.DepartmentId : (cl.DepartmentCode ?? "");
                try {
                    var dept = s.ResolveAssignableDepartmentStrict(deptKey, cl.Department);
                    if (!string.IsNullOrWhiteSpace(cl.Id)) simulatedClassDept[cl.Id.Trim()] = dept.Id;
                    if (!string.IsNullOrWhiteSpace(cl.Name)) simulatedClassNameDept[cl.Name.Trim()] = dept.Id;
                } catch { }
            }
        }

        if (!globalCourse && courses.Length > 0) {
            for (int idx = 0; idx < courses.Length; idx++) {
                var cItem = courses[idx];
                var rowNo = cItem.Row is > 0 ? cItem.Row.Value : idx + 1;
                var rawCid = (cItem.ClassId ?? "").Trim();
                if (!string.IsNullOrEmpty(rawCid)) {
                    string? cDeptId = null;
                    if (!simulatedClassDept.TryGetValue(rawCid, out cDeptId)) {
                        simulatedClassNameDept.TryGetValue(rawCid, out cDeptId);
                    }
                    if (!string.IsNullOrEmpty(cDeptId) && !s.HasPermission(caller, "course:write", "department", cDeptId, now)) {
                        var dName = s.FindDepartment(cDeptId)?.Name ?? State.UnassignedDepartmentName;
                        forbiddenRows.Add($"课程第 {rowNo} 行（《{cItem.Name}》· 班级 {rawCid} 属 {dName}）");
                    }
                }
                if (!string.IsNullOrWhiteSpace(cItem.Id)
                    && s.Courses.FirstOrDefault(x => string.Equals(x.Id, cItem.Id.Trim(), StringComparison.OrdinalIgnoreCase)) is { } existCrs
                    && !s.CanWriteCourseForClass(caller, existCrs.ClassId, now)) {
                    forbiddenRows.Add($"课程第 {rowNo} 行（无权覆盖外院现有课程 {existCrs.Id}）");
                }
            }
        }
        return (CallerRole: caller.Role, ForbiddenRows: forbiddenRows);
    });

    if (importScope.ForbiddenRows.Count > 0) {
        return Results.Json(new {
            error = $"导入已整批拦截：包含 {importScope.ForbiddenRows.Count} 行非本院系范围记录（{string.Join("；", importScope.ForbiddenRows.Take(8))}）",
            forbiddenRows = importScope.ForbiddenRows
        }, statusCode: 403);
    }

    // C12 + C13: 在只读副本上完整 dry-run 试跑，支持差异预览（previewOnly）、全量幽灵课程同步（fullSyncCourses）与整批原子性（atomic）
    bool previewOnly = f.PreviewOnly == true;
    bool atomic = f.Atomic == true;
    bool fullSyncCourses = f.FullSyncCourses == true && courses.Length > 0;

    var dryRun = db.Read(s => {
        var now = CampusClock.Now;
        s.SweepExpiredBookings(now);
        var simResults = new List<ImportItemResult>();
        int simOk = 0, simFail = 0, simSkip = 0, simMut = 0;
        var touchedCourseIds = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var targetClassIds = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        bool semWillChange = f.SemesterStartDate.HasValue
            && s.GetMeta("semester.startDate") != State.AlignMonday(f.SemesterStartDate.Value).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

        for (int idx = 0; idx < classes.Length; idx++) {
            var cl = classes[idx];
            var deptKey = !string.IsNullOrWhiteSpace(cl.DepartmentId) ? cl.DepartmentId : (cl.DepartmentCode ?? "");
            var candidate = new SchoolClass(cl.Id, cl.Name, cl.Grade, cl.Department ?? "", deptKey, cl.HeadTeacherId ?? "", cl.Active == false ? 0 : 1);
            try {
                bool mutated = s.UpsertClass(candidate, isEditOnly: false, allowOverwrite: true);
                simOk++;
                if (mutated) simMut++; else simSkip++;
                simResults.Add(new("class", idx + 1, cl.Id ?? "", true, mutated ? "预计新增/更新班级" : "无变更跳过"));
            } catch (Exception ex) when (ex is InvalidDataException or ConflictDataException) {
                simFail++;
                simResults.Add(new("class", idx + 1, cl.Id ?? "", false, ex.Message));
            }
        }
        for (int idx = 0; idx < rooms.Length; idx++) {
            var r = rooms[idx];
            try {
                bool mutated = s.ImportRoom(r, now);
                simOk++;
                if (mutated) simMut++; else simSkip++;
                simResults.Add(new("room", idx + 1, string.IsNullOrEmpty(r.Id) ? $"{r.Building}-{r.Name}" : r.Id, true, mutated ? "预计新增/更新教室" : "无变更跳过"));
            } catch (Exception ex) when (ex is InvalidDataException or ConflictDataException) {
                simFail++;
                simResults.Add(new("room", idx + 1, string.IsNullOrEmpty(r.Id) ? $"{r.Building}-{r.Name}" : r.Id, false, ex.Message));
            }
        }
        for (int idx = 0; idx < courses.Length; idx++) {
            var cItem = courses[idx];
            try {
                var (saved, wasSkip, _) = s.UpsertCourse(cItem, sendIndividualNotifications: false);
                touchedCourseIds.Add(saved.Id);
                targetClassIds.Add(saved.ClassId);
                simOk++;
                if (wasSkip) simSkip++; else simMut++;
                simResults.Add(new("course", cItem.Row is > 0 ? cItem.Row.Value : idx + 1, saved.Id, true, wasSkip ? "无变更跳过" : "预计新增/更新排课"));
            } catch (Exception ex) when (ex is InvalidDataException or ConflictDataException) {
                simFail++;
                simResults.Add(new("course", cItem.Row is > 0 ? cItem.Row.Value : idx + 1, string.IsNullOrEmpty(cItem.Id) ? $"{cItem.Room}-{cItem.Day}-{cItem.Start}" : cItem.Id, false, ex.Message));
            }
        }

        var ghostCourses = fullSyncCourses && targetClassIds.Count > 0
            ? s.Courses
                .Where(cr => targetClassIds.Contains(cr.ClassId) && !touchedCourseIds.Contains(cr.Id))
                .Select(cr => new { cr.Id, cr.Name, cr.ClassId, className = s.ClassLabel(cr.ClassId), room = s.RoomLabel(cr.Room), day = cr.Day, start = cr.Start, end = cr.End })
                .ToArray()
            : [];
        return (WillMutate: simMut > 0 || semWillChange || ghostCourses.Length > 0, Ok: simOk, Fail: simFail, Skip: simSkip, Mut: simMut, Results: simResults, GhostCourses: ghostCourses);
    });

    if (previewOnly) {
        return Results.Ok(new {
            previewOnly = true,
            willMutate = dryRun.WillMutate,
            succeeded = dryRun.Ok,
            failed = dryRun.Fail,
            skippedDuplicate = dryRun.Skip,
            actualMutations = dryRun.Mut,
            ghostCoursesToDelete = dryRun.GhostCourses,
            results = dryRun.Results
        });
    }

    if (atomic && dryRun.Fail > 0) {
        return Results.Json(new {
            atomicAborted = true,
            succeeded = 0,
            failed = dryRun.Fail,
            results = dryRun.Results,
            error = $"原子导入已中止：共有 {dryRun.Fail} 条记录未通过校验，未写入任何数据也未发送通知"
        }, statusCode: 400);
    }

    bool willMutate = dryRun.WillMutate;
    var autoSnap = willMutate ? db.TryCreateAutoSnapshot("pre-import") : null;
    string? logicalBackup = null;
    if (willMutate && db.SupportsFileSnapshot && autoSnap == null) {
        return Results.Json(new { error = "无法创建导入前的保护快照，已中止导入，请检查磁盘空间后重试" }, statusCode: 500);
    }
    if (willMutate && !db.SupportsFileSnapshot) {
        logicalBackup = db.TryExportLogicalBackup("pre-import");
        if (logicalBackup == null) {
            return Results.Json(new { error = "MySQL 模式下导入前逻辑备份导出失败，已中止导入" }, statusCode: 500);
        }
    }

    int deletedGhostCourses = 0;
    db.Change(s => {
        var now = CampusClock.Now;
        var caller = s.FindUser(callerName);
        Store.Permit(caller != null && caller.IsActive, "当前账号未启用");
        s.SweepExpiredBookings(now);
        var uploadedCourseIds = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var uploadedCourseClasses = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        for (int idx = 0; idx < classes.Length; idx++) {
            var cl = classes[idx];
            try {
                var deptKey = !string.IsNullOrWhiteSpace(cl.DepartmentId) ? cl.DepartmentId : (cl.DepartmentCode ?? "");
                var candidate = new SchoolClass(cl.Id, cl.Name, cl.Grade, cl.Department ?? "", deptKey, cl.HeadTeacherId ?? "", cl.Active == false ? 0 : 1);
                bool mutated = s.UpsertClass(candidate, isEditOnly: false, allowOverwrite: true, actor: caller!.Name);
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
                uploadedCourseIds.Add(saved.Id);
                uploadedCourseClasses.Add(saved.ClassId);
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

        // C12: 全表同步模式清理本次导入覆盖班级中缺失的幽灵课程
        if (fullSyncCourses && uploadedCourseClasses.Count > 0) {
            var ghosts = s.Courses
                .Where(cr => uploadedCourseClasses.Contains(cr.ClassId) && !uploadedCourseIds.Contains(cr.Id))
                .ToList();
            foreach (var g in ghosts) {
                s.Courses.Remove(g);
                deletedGhostCourses++;
                actualMutations++;
                anyCourseScheduleChanged = true;
                mutatedClasses.Add(g.ClassId);
                if (!string.IsNullOrEmpty(g.TeacherId)) mutatedTeachers.Add(g.TeacherId);
                results.Add(new("course_delete", 0, g.Id, true, $"全表同步已清理幽灵课程《{g.Name}》（{s.ClassLabel(g.ClassId)}）"));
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
            var classStudents = s.Users.Where(u => u.Role == "student" && u.IsActive && string.Equals(u.ClassId, cid, StringComparison.OrdinalIgnoreCase)).ToList();
            distributedStudents += classStudents.Count;
            var totalForClass = s.Courses.Count(x => string.Equals(x.ClassId, cid, StringComparison.OrdinalIgnoreCase));
            foreach (var stu in classStudents) {
                s.Notify(stu.Name, "course", "新课表已按名单分发到账",
                    $"{stu.RealName}同学，管理员已更新 {s.ClassLabel(cid)} 课程表（当前共 {totalForClass} 门课程，含起止周次与单双周安排），点击即可查看周课表网格。",
                    "timetable", cid, refType: "course", refId: cid, actorId: caller!.Name, nowOverride: now, aggregateBucket: "course_batch_import");
            }
            var cls = s.Classes.FirstOrDefault(x => string.Equals(x.Id, cid, StringComparison.OrdinalIgnoreCase));
            if (cls != null && !string.IsNullOrEmpty(cls.HeadTeacherId)) {
                s.Notify(cls.HeadTeacherId, "course", "负责班级课表已更新",
                    $"班级 {cls.Name} 已完成最新排课同步（当前共 {totalForClass} 门课程）。",
                    "timetable", cid, refType: "course", refId: cid, actorId: caller!.Name, nowOverride: now, aggregateBucket: "course_batch_import");
            }
        }
        foreach (var tid in mutatedTeachers) {
            var totalForTea = s.Courses.Count(x => string.Equals(x.TeacherId, tid, StringComparison.OrdinalIgnoreCase));
            s.Notify(tid, "course", "授课课表已同步分发",
                $"管理员已完成最新排课导入，您当前共关联 {totalForTea} 门授课任务（含起止周与单双周），请核对授课课表。",
                "timetable", tid, refType: "course", refId: tid, actorId: caller!.Name, nowOverride: now, aggregateBucket: "course_batch_import");
        }

        if (actualMutations > 0 || semesterChanged) {
            s.RecordAudit(caller!.Name, caller.Role, "data.batch_import", "import", $"{actualMutations}",
                $"批量导入变更 {actualMutations} 项（含清理幽灵课 {deletedGhostCourses} 门）、跳过 {skippedDuplicate} 项、失败 {failed} 项（前序保护：{autoSnap ?? logicalBackup ?? "无"}）");
            s.TouchVersion();
        }
    }, bumpVersion: false);

    var payload = new {
        succeeded,
        failed,
        skippedDuplicate,
        actualMutations,
        deletedGhostCourses,
        snapshotName = autoSnap,
        logicalBackupFile = logicalBackup,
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
}).RequireAuthorization();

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

    var result = await ReadOnlyKnowledgeService.QueryAsync(snap, f.Question ?? "", llmCfg, ct, localOnly: f.LocalOnly == true);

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
    Store.Check(!string.IsNullOrWhiteSpace(req.Room) && !string.IsNullOrWhiteSpace(req.Name) && !string.IsNullOrWhiteSpace(req.ClassId),
        "请填写课程名称、教室和班级");
    Store.Slot(req.Start, req.End);
    Store.Check(req.Day is >= 1 and <= 7, "星期须为 1 至 7");
    var (allowed, snap) = db.Read(s => {
        var now = CampusClock.Now;
        var caller = s.FindUser(c.User.Identity?.Name);
        if (caller == null || !caller.IsActive) return (false, (CampusReadOnlySnapshot?)null);
        bool ok = caller.Role == "teacher" || s.CanWriteCourseForClass(caller, req.ClassId, now);
        return (ok, ok ? s.ToReadOnlySnapshot(caller, now) : null);
    });
    if (!allowed || snap == null) return Results.Forbid();
    var analysis = ReadOnlyKnowledgeService.AnalyzeCourseConflicts(snap, req);
    return Results.Ok(analysis);
}).RequireAuthorization();

app.MapGet(ApiRoutes.AiInsights, (HttpContext c) => {
    var (allowed, partial, snap) = db.Read(s => {
        var now = CampusClock.Now;
        var caller = s.FindUser(c.User.Identity?.Name);
        if (caller == null || !caller.IsActive) return (false, true, (CampusReadOnlySnapshot?)null);
        bool hasGlobalAnalytics = s.HasPermission(caller, "analytics:read", "global", "", now);
        bool ok = caller.Role is "admin" or "teacher" or "maintainer"
            || s.HasPermission(caller, "analytics:read", "any", "", now);
        return (ok, !hasGlobalAnalytics, ok ? s.ToReadOnlySnapshot(caller, now) : null);
    });
    if (!allowed || snap == null) return Results.Forbid();
    return Results.Ok(ReadOnlyKnowledgeService.BuildInsights(snap, partialScope: partial));
}).RequireAuthorization();

// ============================================================================
// Stage 4 + Stage 2 Scoped Governance: Analytics, Audit, Fine-Grained Grants & Dual-Admin Actions
// ============================================================================

// E1 + A13 + §8.3: Multi-dimensional Analytics Dashboard & CSV Export (pure aggregation, ZERO booking Purpose/Owner PII, department/class scoped)
static object BuildAnalyticsPayload(State s, Account caller, DateTimeOffset now) {
    bool isGlobal = s.HasPermission(caller, "analytics:read", "global", "", now);
    var (_, allowedDepts) = s.VisibleDepartmentIds(caller, "analytics:read", now);
    var allowedClasses = s.Classes
        .Where(cl => isGlobal || allowedDepts.Contains(cl.DepartmentId) || s.HasPermission(caller, "analytics:read", "class", cl.Id, now))
        .ToList();
    var allowedClassIds = allowedClasses.Select(cl => cl.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);

    var scopedUsers = isGlobal
        ? s.Users
        : s.Users.Where(u => (u.Role == "student" && allowedClassIds.Contains(u.ClassId))
            || (u.Role != "student" && s.GetAccountDepartmentIds(u).Any(allowedDepts.Contains))).ToList();
    var scopedUserNames = scopedUsers.Select(u => u.Name).ToHashSet(StringComparer.OrdinalIgnoreCase);
    var scopedCourses = isGlobal ? s.Courses : s.Courses.Where(cr => allowedClassIds.Contains(cr.ClassId)).ToList();
    var scopedBookings = isGlobal ? s.Bookings : s.Bookings.Where(bk => scopedUserNames.Contains(bk.Owner)).ToList();
    var scopedRepairs = isGlobal ? s.Repairs : s.Repairs.Where(rp => scopedUserNames.Contains(rp.Owner)).ToList();

    var teachingRooms = s.Rooms.Where(s.IsTeachingRoom).ToList();
    int totalRooms = s.Rooms.Count;
    int totalTeachingRooms = teachingRooms.Count;

    var buildingStats = s.Buildings.Select(b => {
        var bRooms = s.Rooms.Where(r => r.Building == b.Id).ToList();
        var bRoomIds = bRooms.Select(r => r.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var bCourses = scopedCourses.Where(c => bRoomIds.Contains(c.Room)).ToList();
        var bBookings = scopedBookings.Where(bk => bRoomIds.Contains(bk.Room)).ToList();
        var bRepairs = scopedRepairs.Where(rp => rp.Building == b.Id).ToList();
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

    int totalBookings = scopedBookings.Count;
    int approvedBookings = scopedBookings.Count(b => b.Status == "已通过");
    int pendingBookings = scopedBookings.Count(b => s.EffectiveBookingStatus(b, now) == "待审核");
    int rejectedBookings = scopedBookings.Count(b => b.Status == "已拒绝");
    int cancelledBookings = scopedBookings.Count(b => b.Status == "已取消");
    int expiredBookings = scopedBookings.Count(b => s.EffectiveBookingStatus(b, now) == "已过期");
    int decidedBookings = approvedBookings + rejectedBookings;
    double approvalRatePct = decidedBookings > 0 ? Math.Round(approvedBookings * 100.0 / decidedBookings, 1) : 100.0;

    int totalRepairs = scopedRepairs.Count;
    int completedRepairs = scopedRepairs.Count(r => r.Status == "已完成");
    int openRepairs = totalRepairs - completedRepairs;
    var ratedRepairs = scopedRepairs.Where(r => r.Rating is >= 1 and <= 5).ToList();
    double avgRating = ratedRepairs.Count > 0 ? Math.Round(ratedRepairs.Average(r => r.Rating), 2) : 0.0;

    var repairByCategory = scopedRepairs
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
        courseCount = scopedCourses.Count(c => c.Day == dow),
        occupiedRooms = scopedCourses.Where(c => c.Day == dow).Select(c => c.Room).Distinct(StringComparer.OrdinalIgnoreCase).Count()
    }).ToArray();

    var scopeDeptNames = isGlobal
        ? new[] { "全校范围" }
        : allowedDepts.Select(id => s.FindDepartment(id)?.Name ?? id).ToArray();

    return new {
        generatedAt = now.ToString("O", CultureInfo.InvariantCulture),
        semesterName = s.SemesterName,
        scope = new {
            isGlobal,
            departmentIds = isGlobal ? Array.Empty<string>() : allowedDepts.ToArray(),
            departmentNames = scopeDeptNames
        },
        summary = new {
            buildings = s.Buildings.Count,
            rooms = totalRooms,
            teachingRooms = totalTeachingRooms,
            classes = allowedClasses.Count,
            courses = scopedCourses.Count,
            users = scopedUsers.Count,
            activeUsers = scopedUsers.Count(u => u.IsActive),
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
    if (!TryGetPermittedCaller(db, c, "analytics:read", out var caller)) return Results.Forbid();
    return Results.Ok(db.Read(s => BuildAnalyticsPayload(s, s.FindUser(caller!.Name)!, CampusClock.Now)));
}).RequireAuthorization();

app.MapGet(ApiRoutes.AdminAnalyticsExport, (HttpContext c) => {
    if (!TryGetPermittedCaller(db, c, "analytics:read", out var caller)) return Results.Forbid();
    var csv = db.Read(s => {
        var now = CampusClock.Now;
        var curCaller = s.FindUser(caller!.Name)!;
        bool isGlobal = s.HasPermission(curCaller, "analytics:read", "global", "", now);
        var (_, allowedDepts) = s.VisibleDepartmentIds(curCaller, "analytics:read", now);
        var allowedClassIds = s.Classes
            .Where(cl => isGlobal || allowedDepts.Contains(cl.DepartmentId) || s.HasPermission(curCaller, "analytics:read", "class", cl.Id, now))
            .Select(cl => cl.Id)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        var scopedUserNames = isGlobal
            ? null
            : s.Users.Where(u => (u.Role == "student" && allowedClassIds.Contains(u.ClassId))
                || (u.Role != "student" && s.GetAccountDepartmentIds(u).Any(allowedDepts.Contains)))
                .Select(u => u.Name)
                .ToHashSet(StringComparer.OrdinalIgnoreCase);
        var scopedCourses = isGlobal ? s.Courses : s.Courses.Where(cr => allowedClassIds.Contains(cr.ClassId)).ToList();
        var scopedBookings = isGlobal ? s.Bookings : s.Bookings.Where(bk => scopedUserNames!.Contains(bk.Owner)).ToList();
        var scopedRepairs = isGlobal ? s.Repairs : s.Repairs.Where(rp => scopedUserNames!.Contains(rp.Owner)).ToList();

        var sb = new StringBuilder();
        sb.Append('\uFEFF');
        static string Esc(string v) => "\"" + State.CsvSafeCell(v ?? "").Replace("\"", "\"\"") + "\"";
        var scopeLabel = isGlobal ? "全校范围" : string.Join("/", allowedDepts.Select(d => s.FindDepartment(d)?.Name ?? d));
        sb.AppendLine($"校园数字孪生运行统计报表,{Esc(s.SemesterName)},范围,{Esc(scopeLabel)},导出时间,{now:yyyy-MM-dd HH:mm:ss}");
        sb.AppendLine();
        sb.AppendLine("建筑编号,建筑名称,用途分类,空间数量,课程门次,预约总数,已通过预约,报修总数,未完成报修,教学周利用率(%)");
        foreach (var b in s.Buildings) {
            var bRooms = s.Rooms.Where(r => r.Building == b.Id).ToList();
            var ids = bRooms.Select(r => r.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
            var bCourses = scopedCourses.Where(x => ids.Contains(x.Room)).ToList();
            var bBooks = scopedBookings.Where(x => ids.Contains(x.Room)).ToList();
            var bReps = scopedRepairs.Where(x => x.Building == b.Id).ToList();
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
        foreach (var g in scopedRepairs.GroupBy(r => string.IsNullOrWhiteSpace(r.Category) ? "其他" : r.Category).OrderByDescending(x => x.Count())) {
            sb.AppendLine(string.Join(",", Esc(g.Key), g.Count(), g.Count(x => x.Status != "已完成"), g.Count(x => x.Status == "已完成"), g.Count(x => x.Urgency == "紧急")));
        }
        return sb.ToString();
    });
    c.Response.Headers.ContentDisposition = "attachment; filename=\"campus-analytics-report.csv\"";
    return Results.Text(csv, "text/csv; charset=utf-8");
}).RequireAuthorization();

// E2 + C18 + §8.3: Audit Log Query (department-scoped filtering & AI raw question / guest IP masking for non-global callers)
app.MapGet(ApiRoutes.AdminAudit, (HttpContext c) => {
    if (!TryGetPermittedCaller(db, c, "audit:read", out var caller)) return Results.Forbid();
    var q = (c.Request.Query["q"].ToString() ?? "").Trim();
    var actionFilter = (c.Request.Query["action"].ToString() ?? "").Trim();
    var actorFilter = (c.Request.Query["actor"].ToString() ?? "").Trim();
    int page = Math.Max(1, int.TryParse(c.Request.Query["page"], out var pg) ? pg : 1);
    int pageSize = Math.Clamp(
        int.TryParse(c.Request.Query["pageSize"], out var ps) ? ps
            : (int.TryParse(c.Request.Query["limit"], out var l) ? l : 60),
        1, 500);
    return Results.Ok(db.Read(s => {
        var now = CampusClock.Now;
        var curCaller = s.FindUser(caller!.Name)!;
        bool isGlobal = s.HasPermission(curCaller, "audit:read", "global", "", now);
        IEnumerable<AuditLogEntry> items = isGlobal
            ? s.AuditLogs
            : s.FilterAuditLogsForScopedCaller(curCaller, now);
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
        var matched = items.OrderByDescending(x => x.Created).ToList();
        var list = matched.Skip((page - 1) * pageSize).Take(pageSize).ToArray();
        return new { isGlobal, total = matched.Count, page, pageSize, hasMore = page * pageSize < matched.Count, count = list.Length, items = list };
    }));
}).RequireAuthorization();

// E3 + C8 + C9 + C10: Fine-Grained PermissionGrant Editor (Single Source of Truth: PermissionGrants only, Users.Permissions never written)
app.MapPost(ApiRoutes.AdminUserPermissions, (UserPermissionsInput f, HttpContext c) => {
    object? customResp = null;
    db.Change(s => {
        var now = CampusClock.Now;
        var caller = s.FindUser(c.User.Identity?.Name);
        Store.Permit(s.HasPermission(caller, "permission:grant", "any", "", now), "当前账号无权限授权或调整权限");
        bool isGlobal = s.HasPermission(caller, "permission:grant", "global", "", now);

        var target = (f.Name ?? "").Trim();
        var idx = s.Users.FindIndex(u => string.Equals(u.Name, target, StringComparison.OrdinalIgnoreCase));
        Store.Check(idx >= 0, $"账号不存在：{target}");
        var cur = s.Users[idx];
        Store.Permit(!string.Equals(cur.Name, caller!.Name, StringComparison.OrdinalIgnoreCase), "安全限制：禁止修改当前登录账号自身的角色或权限，请由其他管理员操作");
        Store.Permit(isGlobal || s.CanManageTargetAccount(caller, cur, "permission:grant", now), "无权跨院系或越级修改该账号权限");

        string nextRole = string.IsNullOrWhiteSpace(f.Role) ? cur.Role : f.Role.Trim();
        Store.Check(nextRole != "disabled", "停用账号已独立为账号状态，请使用「停用/启用账号」操作，无需覆盖原角色");
        Store.Check(State.ValidRoles.Contains(nextRole), $"无效角色：{nextRole}");
        if (!isGlobal) {
            Store.Permit(nextRole is "student" or "teacher", "院系管理员仅可维护本院学生或教师账号的权限");
        }

        var (nextClassId, targetDepts) = s.ValidateRoleAndDepartmentTarget(caller, isGlobal, "permission:grant", cur, nextRole, f.ClassId, f.DepartmentIds, now);
        var normalizedGrants = s.ValidateAndNormalizeGrantInputs(caller, isGlobal, cur, nextRole, f.Grants, f.Permissions, f.Reason, now);

        if (cur.Role == "admin" || nextRole == "admin") {
            Store.Permit(caller.Role == "admin", "仅系统管理员可发起系统管理员角色或权限变更");
            if (s.ActiveAdminCount >= 2) {
                var payload = JsonSerializer.Serialize(new PendingAdminPermissionsPayload(
                    cur.Name,
                    nextRole,
                    nextClassId,
                    f.DepartmentIds != null ? targetDepts : null,
                    normalizedGrants,
                    null,
                    f.ClearManualGrants == true,
                    (f.Reason ?? "").Trim()));
                var pa = s.EnqueuePendingAdminAction(
                    "user.admin_permissions",
                    cur.Name,
                    payload,
                    $"变更管理员「{cur.RealName}（{cur.Name}）」角色或权限授权（目标角色：{nextRole}）",
                    caller.Name,
                    now);
                customResp = new {
                    ok = true,
                    pendingConfirmation = true,
                    pendingActionId = pa.Id,
                    summary = pa.Summary,
                    expiresAt = pa.ExpiresAt.ToString("O", CultureInfo.InvariantCulture),
                    message = "修改系统管理员角色或权限须经第二名系统管理员复核确认，确认通过后立即生效。"
                };
                return;
            }
        }

        bool singleSelf = cur.Role == "admin" || nextRole == "admin";
        var (updatedAcc, retainedManual) = s.ExecuteUserPermissionsUpdate(
            cur.Name,
            nextRole,
            nextClassId,
            f.DepartmentIds != null ? targetDepts : null,
            normalizedGrants,
            hasGrantChanges: f.Grants != null || f.Permissions != null,
            clearManualGrants: f.ClearManualGrants == true,
            actor: caller.Name,
            actorRole: caller.Role,
            reason: (f.Reason ?? "").Trim(),
            now: now,
            singleAdminSelfConfirmed: singleSelf);

        customResp = new {
            ok = true,
            name = updatedAcc.Name,
            role = updatedAcc.Role,
            effectivePermissions = s.EffectivePermissionSummary(updatedAcc, now),
            permissionGrants = s.FormatPermissionGrantsForView(updatedAcc, now),
            retainedManualGrants = retainedManual,
            singleAdminSelfConfirmed = singleSelf,
            warning = singleSelf ? "当前系统仅有 1 名启用中的系统管理员，本次变更已按单管理员自确认执行并记入强审计日志。" : null
        };
    });
    return Results.Ok(customResp ?? new { ok = true });
}).RequireAuthorization();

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
    Store.Check(db.SupportsFileSnapshot, "仅 SQLite 模式支持在线事务快照回滚");
    _ = db.ResolveSnapshotPath(f.Name);

    object? pendingResp = null;
    bool needDual = db.Read(s => s.ActiveAdminCount >= 2);
    if (needDual) {
        db.Change(s => {
            var now = CampusClock.Now;
            if (s.ActiveAdminCount < 2) { s.NoOp = true; return; }
            var payload = JsonSerializer.Serialize(new PendingSnapshotRestorePayload(f.Name));
            var pa = s.EnqueuePendingAdminAction(
                "backup.restore",
                f.Name,
                payload,
                $"从快照「{f.Name}」执行数据库业务回滚（保留当前安全域与审计日志）",
                actor,
                now);
            pendingResp = new {
                ok = true,
                pendingConfirmation = true,
                pendingActionId = pa.Id,
                summary = pa.Summary,
                expiresAt = pa.ExpiresAt.ToString("O", CultureInfo.InvariantCulture),
                message = "数据库快照回滚属于高危操作，已提交双管理员复核申请，待另一名系统管理员确认后立即执行。"
            };
        });
        if (pendingResp != null) return Results.Ok(pendingResp);
    }

    var (safetySnap, ver) = db.RestoreSnapshot(f.Name, actor, singleAdminSelfConfirmed: true);
    return Results.Ok(new {
        ok = true,
        restoredFrom = f.Name,
        preRestoreSnapshot = safetySnap,
        version = ver,
        singleAdminSelfConfirmed = true,
        warning = "当前系统仅有 1 名启用中的系统管理员，本次快照回滚已按单管理员自确认执行并记入强审计日志。",
        message = $"已从快照「{f.Name}」完成事务级回滚，回滚前数据已自动备份至「{safetySnap}」"
    });
});

// C10: Dual-Admin High-Risk Action Confirmation & Cancellation Endpoint
management.MapPost(ApiRoutes.AdminPendingAction, (PendingAdminActionDecisionInput f, HttpContext c) => {
    var actor = c.User.Identity?.Name ?? "";
    var decision = (f.Decision ?? "").Trim().ToLowerInvariant();
    Store.Check(decision is "confirm" or "cancel", "操作类型须为 confirm（复核通过）或 cancel（撤回作废）");
    var note = (f.Reason ?? "").Trim();
    Store.Check(note.Length <= 200, "复核备注不能超过 200 字");

    // Special case: snapshot restore runs Store.RestoreSnapshot outside normal Change()
    var snapshotTarget = db.Read(s => {
        var now = CampusClock.Now;
        var pa = s.PendingAdminActions.FirstOrDefault(x => x.Id == f.Id);
        if (pa == null || decision != "confirm" || pa.ActionKind != "backup.restore") return (string?)null;
        Store.Check(pa.Status == "pending" && pa.ExpiresAt > now, "该双人确认申请已处理或已超过 24 小时自动作废");
        Store.Permit(!string.Equals(pa.RequestedBy, actor, StringComparison.OrdinalIgnoreCase), "高危操作须由另一名系统管理员复核确认，发起人本人不可自审通过");
        var p = JsonSerializer.Deserialize<PendingSnapshotRestorePayload>(pa.PayloadJson);
        Store.Check(p != null && !string.IsNullOrWhiteSpace(p.SnapshotName), "待确认快照参数无效");
        return p!.SnapshotName;
    });

    if (snapshotTarget != null) {
        var (safetySnap, ver) = db.RestoreSnapshot(snapshotTarget, actor, singleAdminSelfConfirmed: false, confirmedPendingActionId: f.Id, confirmedBy: actor);
        return Results.Ok(new {
            ok = true,
            decision = "confirmed",
            actionKind = "backup.restore",
            restoredFrom = snapshotTarget,
            preRestoreSnapshot = safetySnap,
            version = ver,
            message = $"双人复核通过：已从快照「{snapshotTarget}」完成事务级数据回滚（保护快照：{safetySnap}）"
        });
    }

    object? resultPayload = null;
    db.Change(s => {
        var now = CampusClock.Now;
        s.SweepExpiredPendingAdminActions(now);
        var caller = s.FindUser(actor);
        Store.Permit(caller != null && caller.IsActive && caller.Role == "admin", "仅启用中的系统管理员可执行双人复核");
        var idx = s.PendingAdminActions.FindIndex(x => x.Id == f.Id);
        Store.Check(idx >= 0, "双人确认单不存在");
        var pa = s.PendingAdminActions[idx];
        Store.Check(pa.Status == "pending", $"该双人确认单状态已变更为「{pa.Status}」，无法重复操作");

        if (decision == "cancel") {
            s.PendingAdminActions[idx] = pa with {
                Status = "cancelled",
                ConfirmedBy = caller!.Name,
                ResolvedAt = now.ToString("O", CultureInfo.InvariantCulture)
            };
            if (!string.Equals(pa.RequestedBy, caller.Name, StringComparison.OrdinalIgnoreCase)) {
                s.TryNotifyUser(pa.RequestedBy, "system", "高危操作双人确认单已被取消", $"您发起的「{pa.Summary}」已由管理员 {caller.Name} 取消作废{(note.Length > 0 ? $"（说明：{note}）" : "")}。", "workbench", pa.Id.ToString());
            }
            s.RecordAudit(caller.Name, "admin", "admin.pending_cancel", pa.ActionKind, pa.TargetId,
                $"取消双人确认单「{pa.Summary}」（发起人：{pa.RequestedBy}{(note.Length > 0 ? $"，备注：{note}" : "")}）");
            resultPayload = new { ok = true, decision = "cancelled", id = pa.Id, message = "已取消该双人复核申请" };
            return;
        }

        Store.Permit(!string.Equals(pa.RequestedBy, caller!.Name, StringComparison.OrdinalIgnoreCase),
            "高危操作须由另一名系统管理员复核确认，发起人本人不可自审通过");

        var execResult = s.ExecuteConfirmedPendingAdminAction(pa, caller, note, now);
        s.PendingAdminActions[idx] = pa with {
            Status = "confirmed",
            ConfirmedBy = caller.Name,
            ResolvedAt = now.ToString("O", CultureInfo.InvariantCulture)
        };
        s.TryNotifyUser(pa.RequestedBy, "system", "高危操作双人复核已通过生效",
            $"您发起的「{pa.Summary}」已由管理员 {caller.Name} 复核确认并正式生效。", "workbench", pa.Id.ToString());
        resultPayload = execResult;
    });

    return Results.Ok(resultPayload ?? new { ok = true });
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
    string? logicalBackup = null;
    if (db.SupportsFileSnapshot && safetySnap == null) {
        return Results.Json(new { error = "无法创建归档前的保护快照，已中止归档，请检查磁盘空间后重试" }, statusCode: 500);
    }
    if (!db.SupportsFileSnapshot) {
        logicalBackup = db.TryExportLogicalBackup("pre-archive");
        if (logicalBackup == null) {
            return Results.Json(new { error = "MySQL 模式下归档前逻辑备份导出失败，已中止归档" }, statusCode: 500);
        }
    }
    Guid archiveId = Guid.Empty;
    long nextVer = 0;
    string archivedName = "";

    db.Change(s => {
        var now = CampusClock.Now;
        archivedName = s.SemesterName;
        // C17: 真·学期归档保存完整课表、校历、考试周与教学楼利用率汇总，而非裸数字计数
        var summaryObj = new {
            semester = s.SemesterName,
            startDate = s.SemesterStartMonday.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
            totalWeeks = s.TotalWeeks,
            examStartWeek = s.ExamStartWeek,
            buildings = s.Buildings.Count,
            rooms = s.Rooms.Count,
            classes = s.Classes.Count,
            courses = s.Courses.Count,
            bookings = s.Bookings.Count,
            approvedBookings = s.Bookings.Count(b => b.Status == "已通过"),
            repairs = s.Repairs.Count,
            completedRepairs = s.Repairs.Count(r => r.Status == "已完成"),
            preArchiveSnapshot = safetySnap ?? logicalBackup ?? "",
            calendarSnapshot = s.CalendarEvents.Select(e => new { e.Title, startDate = e.StartDate.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), endDate = e.EndDate.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), e.Kind }).ToArray(),
            courseSnapshot = s.Courses.Take(1000).Select(cr => new { cr.Id, cr.Name, cr.Room, cr.ClassId, cr.Teacher, cr.Day, cr.Start, cr.End, cr.StartWeek, cr.EndWeek, cr.WeekType }).ToArray()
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
            // A29: 清空旧学期预约/候补前先通知有未来有效预约或活跃候补的师生，不静默清空
            var affectedOwners = s.Bookings
                .Where(b => s.IsBookingOccupying(b, now))
                .Select(b => b.Owner)
                .Concat(s.Waitlists.Where(w => w.Status is "候补中" or "待确认递补").Select(w => w.Owner))
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();
            foreach (var ao in affectedOwners) {
                s.TryNotifyUser(ao, "booking", "学期归档换期：原学期预约与候补已结算清空",
                    $"管理员已归档旧学期「{archivedName}」并启用新学期，您在旧学期中尚未使用的预约与候补记录已统一结算清空，请按新学期校历重新安排。",
                    "bookings", archiveId.ToString());
            }
            foreach (var bk in s.Bookings) {
                s.ResolveTodoNotifications("booking", bk.Id.ToString(), now);
            }
            foreach (var wl in s.Waitlists) {
                s.ResolveTodoNotifications("waitlist", wl.Id.ToString(), now);
            }
            s.Courses.Clear();
            s.Bookings.Clear();
            s.Waitlists.Clear();
            s.CalendarEvents.Clear();
            s.SetMeta("seed.calendarInitialized", "1");
        } else {
            // A29: 不清空时自动结算旧学期残留的过期待审与历史活跃候补，防止跨学期脏状态滞留
            var nextSemStart = s.SemesterStartMonday;
            for (int bi = 0; bi < s.Bookings.Count; bi++) {
                var bk = s.Bookings[bi];
                if (bk.Status is "待审核" or "需补充说明" && bk.Date < nextSemStart) {
                    var prevSt = bk.Status;
                    s.Bookings[bi] = bk with { Status = "已过期", ReviewReason = $"旧学期「{archivedName}」归档结算" };
                    s.ResolveTodoNotifications("booking", bk.Id.ToString(), now);
                    s.RecordBookingEvent("booking", bk.Id, "archive_settle", prevSt, "已过期", actor, "admin", "旧学期归档自动结算", now);
                    s.TryNotifyUser(bk.Owner, "booking", "旧学期未审预约已归档结算",
                        $"您在旧学期「{archivedName}」申请的 {s.RoomLabel(bk.Room)}（{bk.Date:yyyy-MM-dd}）已随学期归档自动结算关闭。", "bookings", bk.Id.ToString());
                }
            }
            for (int wi = 0; wi < s.Waitlists.Count; wi++) {
                var wl = s.Waitlists[wi];
                if (wl.Status is "候补中" or "待确认递补" && wl.Date < nextSemStart) {
                    var prevSt = wl.Status;
                    s.Waitlists[wi] = wl with { Status = "已过期", OfferedUntil = "", SkipReason = $"旧学期「{archivedName}」归档结算" };
                    s.ResolveTodoNotifications("waitlist", wl.Id.ToString(), now);
                    s.RecordBookingEvent("waitlist", wl.Id, "archive_settle", prevSt, "已过期", actor, "admin", "旧学期归档自动结算", now);
                }
            }
            if (f.NextStartDate.HasValue || f.NextTotalWeeks.HasValue || f.NextExamStartWeek.HasValue) {
                s.AuditCalendarAndSemesterImpact(now, notifyOwners: true);
                s.SweepAndPromoteAllWaitlists(now);
            }
        }
        // 班级的 Grade 存的是入学届（如 2023），学年推进不改变入学届，因此「年级递进」不再改写该字段
        s.RecordAudit(actor, "admin", "semester.archive", "semester", archiveId.ToString(),
            $"归档学期「{archivedName}」（清空课表预约：{f.ClearCurrentSemesterData == true}，前序备份：{safetySnap ?? logicalBackup ?? "无"}）");
        s.TouchVersion();
        nextVer = s.Version;
    }, bumpVersion: false);

    return Results.Ok(new {
        ok = true,
        archiveId,
        archivedSemester = archivedName,
        preArchiveSnapshot = safetySnap ?? logicalBackup,
        version = nextVer,
        gradeNote = f.PromoteStudentGrades == true ? "班级年级字段表示入学届，学年推进不改变入学届，已保持不变" : null
    });
});

// E6: Open Data Sync API Keys & Unified SSO/OIDC Status + Callback Placeholder
static string HashApiKey(string rawKey) =>
    Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(rawKey))).ToLowerInvariant();

management.MapGet(ApiRoutes.AdminApiKeys, () => Results.Ok(db.Read(s => {
    var now = CampusClock.Now;
    return new {
        items = s.ApiKeys.OrderByDescending(k => k.Created).Select(k => new {
            k.Id,
            k.Name,
            k.KeyPrefix,
            k.Scope,
            enabled = k.Enabled == 1,
            k.CreatedBy,
            k.Created,
            k.LastUsed,
            k.ExpiresAt,
            expired = !string.IsNullOrEmpty(k.ExpiresAt) && State.TryParseGrantExpiry(k.ExpiresAt, out var exp) && exp <= now,
            k.AllowedIps,
            k.UseCount
        }).ToArray()
    };
})));

management.MapPost(ApiRoutes.AdminApiKey, (ApiKeyCreateInput f, HttpContext c) => {
    Store.Text(f.Name, max: 64, label: "密钥名称");
    // C26: 默认最小权限 read:facilities，显式勾选才授予 read:all；必填有效期（默认 90 天，最长 365 天），支持 IP 白名单
    var scope = string.IsNullOrWhiteSpace(f.Scope) ? "read:facilities" : f.Scope.Trim();
    Store.Check(scope is "read:all" or "read:schedule" or "read:facilities", "权限范围仅支持 read:facilities、read:schedule 或 read:all");
    int expDays = f.ExpiresDays ?? 90;
    Store.Check(expDays is >= 1 and <= 365, "API 密钥有效期须在 1 至 365 天之间");
    var rawIps = (f.AllowedIps ?? "").Split([',', '，', ';', ' '], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
    var cleanIps = new List<string>();
    foreach (var ipStr in rawIps) {
        Store.Check(IPAddress.TryParse(ipStr, out var parsedIp), $"IP 白名单地址无效：{ipStr}");
        cleanIps.Add(parsedIp!.ToString());
    }
    var allowedIpsStr = string.Join(",", cleanIps.Distinct(StringComparer.OrdinalIgnoreCase));
    var now = CampusClock.Now;
    var expiresAtStr = now.AddDays(expDays).ToString("O", CultureInfo.InvariantCulture);

    var rawKey = "ck_" + Convert.ToHexString(RandomNumberGenerator.GetBytes(20)).ToLowerInvariant();
    var prefix = rawKey[..11] + "…";
    var hash = HashApiKey(rawKey);
    var id = Guid.NewGuid();
    var actor = c.User.Identity?.Name ?? "admin";
    db.Change(s => {
        Store.Check(s.ApiKeys.Count < 30, "最多同时保留 30 个开放同步 API 密钥");
        s.ApiKeys.Add(new(id, f.Name.Trim(), prefix, hash, scope, 1, actor, now, "", expiresAtStr, allowedIpsStr, 0));
        s.RecordAudit(actor, "admin", "apikey.create", "apikey", id.ToString(),
            $"签发开放同步只读密钥「{f.Name.Trim()}」（{prefix}，scope={scope}，有效期 {expDays} 天{(allowedIpsStr.Length > 0 ? $"，IP白名单={allowedIpsStr}" : "")}）");
    });
    return Results.Ok(new {
        id,
        name = f.Name.Trim(),
        keyPrefix = prefix,
        apiKey = rawKey,
        scope,
        expiresAt = expiresAtStr,
        allowedIps = allowedIpsStr,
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
    var clientIp = AuthHelper.ClientIp(c);
    if (!RateGuard.Allow($"opensync:ip:{clientIp}", maxCount: 30, windowSeconds: 60)) {
        return Results.Json(new { error = "请求过于频繁，请稍后再试" }, statusCode: 429);
    }
    var now = CampusClock.Now;
    var hash = HashApiKey(rawKey);
    var hashBytes = Encoding.UTF8.GetBytes(hash);
    var check = db.Read<(int Status, string Error, Guid KeyId, string KeyName, string LastUsed, object? Payload)>(s => {
        var key = s.ApiKeys.FirstOrDefault(k => k.Enabled == 1 && CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(k.KeyHash), hashBytes));
        if (key == null) return (401, "X-API-Key 无效或已吊销", Guid.Empty, "", "", null);
        if (!string.IsNullOrEmpty(key.ExpiresAt) && State.TryParseGrantExpiry(key.ExpiresAt, out var exp) && exp <= now) {
            return (401, "X-API-Key 已过期，请重新签发", key.Id, key.Name, key.LastUsed, null);
        }
        if (!string.IsNullOrWhiteSpace(key.AllowedIps)) {
            var allowSet = key.AllowedIps.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
            if (!allowSet.Any(a => string.Equals(a, clientIp, StringComparison.OrdinalIgnoreCase))) {
                return (403, $"来源 IP（{clientIp}）不在该 API 密钥允许白名单内", key.Id, key.Name, key.LastUsed, null);
            }
        }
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
        return (200, "", key.Id, key.Name, key.LastUsed, (object?)payload);
    });
    if (check.Status != 200 || check.Payload == null) {
        if (check.KeyId != Guid.Empty && check.Status is 401 or 403) {
            db.Change(s => {
                s.RecordAudit($"apikey:{check.KeyName}", "apikey", "apikey.sync_denied", "apikey", check.KeyId.ToString(),
                    $"拒绝开放同步密钥「{check.KeyName}」访问（HTTP {check.Status}，来源 IP：{clientIp}，原因：{check.Error}）");
            }, bumpVersion: false);
        }
        return Results.Json(new { error = check.Error }, statusCode: check.Status);
    }
    bool auditStale = !DateTimeOffset.TryParse(check.LastUsed, CultureInfo.InvariantCulture, DateTimeStyles.None, out var last)
        || now - last >= TimeSpan.FromMinutes(5);
    db.Change(s => {
        var idx = s.ApiKeys.FindIndex(k => k.Id == check.KeyId);
        if (idx >= 0) {
            var nextCnt = s.ApiKeys[idx].UseCount + 1;
            s.ApiKeys[idx] = s.ApiKeys[idx] with {
                LastUsed = now.ToString("O", CultureInfo.InvariantCulture),
                UseCount = nextCnt
            };
            if (auditStale || nextCnt == 1) {
                s.RecordAudit($"apikey:{check.KeyName}", "apikey", "apikey.sync", "apikey", check.KeyId.ToString(),
                    $"外部同步密钥「{check.KeyName}」访问只读快照（来源 IP：{clientIp}，累计调用：{nextCnt} 次）");
            }
        }
    }, bumpVersion: false);
    return Results.Ok(check.Payload);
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

// E7 + A4 + A28: Dynamic Operational Configuration Center (incl. Stage 3 booking bounds, downward transition notice & Encrypted Read-Only LLM Config)
management.MapGet(ApiRoutes.AdminConfig, () => Results.Ok(db.Read(s => {
    var hasStoredKey = !string.IsNullOrWhiteSpace(s.GetMeta("ops.llmApiKeyEnc"));
    var hasEnvKey = s.HasEnvLlmKey;
    return new {
        bookingAdvanceDays = s.BookingAdvanceDays,
        maxPendingBookings = s.MaxPendingBookingQuota,
        pendingExpireHours = s.PendingBookingExpireHours,
        openStartMin = s.OpenStartMinutes,
        openEndMin = s.OpenEndMinutes,
        minBookingMinutes = s.MinBookingMinutes,
        maxBookingMinutes = s.MaxBookingMinutes,
        maxFutureBookings = s.MaxFutureBookingQuota,
        maxWeeklyBookingMinutes = s.MaxWeeklyBookingMinutes,
        maxDailyBookingRooms = s.MaxDailyBookingRooms,
        waitlistConfirmMinutes = s.WaitlistConfirmMinutes,
        noShowThreshold = s.NoShowThreshold,
        noShowCooldownDays = s.NoShowCooldownDays,
        checkinGraceMinutes = s.CheckinGraceMinutes,
        seatAutoApprove = s.SeatAutoApprove,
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
        configuredLatestAppVersion = s.GetMeta("ops.latestAppVersion") ?? "",
        configVersion = s.OpsConfigVersion
    };
})));

management.MapPost(ApiRoutes.AdminConfig, (OpsConfigInput f, HttpContext c) => {
    var transitionNotes = new List<string>();
    long nextVer = 0;
    int nextConfigVer = 1;
    db.Change(s => {
        var now = CampusClock.Now;
        var today = CampusClock.Today;
        // C19: 运营规则配置乐观锁校验，防止多管理员并发覆盖
        if (f.ExpectedConfigVersion.HasValue && f.ExpectedConfigVersion.Value != s.OpsConfigVersion) {
            throw new ConflictDataException($"运营规则已被其他管理员修改（当前配置版本 v{s.OpsConfigVersion}），请刷新后重新提交");
        }
        int prevAdvance = s.BookingAdvanceDays;
        int prevPending = s.MaxPendingBookingQuota;
        int prevFuture = s.MaxFutureBookingQuota;
        int prevOpenStart = s.OpenStartMinutes;
        int prevOpenEnd = s.OpenEndMinutes;
        int prevMaxDur = s.MaxBookingMinutes;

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
        if (f.OpenStartMin.HasValue || f.OpenEndMin.HasValue) {
            int nextStart = f.OpenStartMin ?? s.OpenStartMinutes;
            int nextEnd = f.OpenEndMin ?? s.OpenEndMinutes;
            Store.Check(nextStart is >= 360 and <= 1260 && nextEnd is >= 540 and <= 1440 && nextEnd - nextStart >= 60,
                "开放时间须在 06:00-24:00 之间且结束时间晚于开始时间至少 60 分钟");
            s.SetMeta("ops.openStartMin", nextStart.ToString(CultureInfo.InvariantCulture));
            s.SetMeta("ops.openEndMin", nextEnd.ToString(CultureInfo.InvariantCulture));
        }
        if (f.MinBookingMinutes.HasValue || f.MaxBookingMinutes.HasValue) {
            int nextMin = f.MinBookingMinutes ?? s.MinBookingMinutes;
            int nextMax = f.MaxBookingMinutes ?? s.MaxBookingMinutes;
            Store.Check(nextMin is >= 15 and <= 240 && nextMax is >= 30 and <= 720 && nextMax >= nextMin,
                "单次预约时长下限须 15-240 分钟、上限须 30-720 分钟且上限不小于下限");
            s.SetMeta("ops.minBookingMinutes", nextMin.ToString(CultureInfo.InvariantCulture));
            s.SetMeta("ops.maxBookingMinutes", nextMax.ToString(CultureInfo.InvariantCulture));
        }
        if (f.MaxFutureBookings.HasValue) {
            Store.Check(f.MaxFutureBookings.Value is >= 1 and <= 100, "单人未来有效预约总条数上限须在 1 至 100 之间");
            s.SetMeta("ops.maxFutureBookings", f.MaxFutureBookings.Value.ToString(CultureInfo.InvariantCulture));
        }
        if (f.MaxWeeklyBookingMinutes.HasValue) {
            Store.Check(f.MaxWeeklyBookingMinutes.Value is >= 60 and <= 5000, "单人每周预约总时长上限须在 60 至 5000 分钟之间");
            s.SetMeta("ops.maxWeeklyBookingMinutes", f.MaxWeeklyBookingMinutes.Value.ToString(CultureInfo.InvariantCulture));
        }
        if (f.MaxDailyBookingRooms.HasValue) {
            Store.Check(f.MaxDailyBookingRooms.Value is >= 1 and <= 20, "单人单日最多预约不同房间数须在 1 至 20 之间");
            s.SetMeta("ops.maxDailyBookingRooms", f.MaxDailyBookingRooms.Value.ToString(CultureInfo.InvariantCulture));
        }
        if (f.WaitlistConfirmMinutes.HasValue) {
            Store.Check(f.WaitlistConfirmMinutes.Value is >= 5 and <= 360, "候补递补确认窗口须在 5 至 360 分钟之间");
            s.SetMeta("ops.waitlistConfirmMinutes", f.WaitlistConfirmMinutes.Value.ToString(CultureInfo.InvariantCulture));
        }
        if (f.NoShowThreshold.HasValue) {
            Store.Check(f.NoShowThreshold.Value is >= 1 and <= 10, "30 天爽约冷却触发次数须在 1 至 10 次之间");
            s.SetMeta("ops.noShowThreshold", f.NoShowThreshold.Value.ToString(CultureInfo.InvariantCulture));
        }
        if (f.NoShowCooldownDays.HasValue) {
            Store.Check(f.NoShowCooldownDays.Value is >= 1 and <= 60, "爽约冷却天数须在 1 至 60 天之间");
            s.SetMeta("ops.noShowCooldownDays", f.NoShowCooldownDays.Value.ToString(CultureInfo.InvariantCulture));
        }
        if (f.SeatAutoApprove.HasValue) {
            s.SetMeta("ops.seatAutoApprove", f.SeatAutoApprove.Value ? "1" : "0");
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

        // A28: 运营阈值收紧时显式统计存量未来有效预约影响（遵循平滑过渡原则：不追溯作废已通过存量，仅对新提交生效）
        var futureActive = s.Bookings.Where(b => b.Date >= today && s.IsBookingOccupying(b, now)).ToList();
        if (s.BookingAdvanceDays < prevAdvance) {
            int overAdvance = futureActive.Count(b => b.Date > today.AddDays(s.BookingAdvanceDays));
            if (overAdvance > 0) transitionNotes.Add($"提前天数收窄至 {s.BookingAdvanceDays} 天：现有 {overAdvance} 条更远期预约保留有效，新提交将按新上限执行");
        }
        if (s.OpenStartMinutes > prevOpenStart || s.OpenEndMinutes < prevOpenEnd || s.MaxBookingMinutes < prevMaxDur) {
            int overWindow = futureActive.Count(b => b.Start < s.OpenStartMinutes || b.End > s.OpenEndMinutes || (b.End - b.Start) > s.MaxBookingMinutes);
            if (overWindow > 0) transitionNotes.Add($"开放时段/时长收紧：现有 {overWindow} 条存量预约按祖父条款保留有效，新预约将受新规则约束");
        }
        if (s.MaxPendingBookingQuota < prevPending || s.MaxFutureBookingQuota < prevFuture) {
            int overQuotaUsers = futureActive.GroupBy(b => b.Owner, StringComparer.OrdinalIgnoreCase)
                .Count(g => g.Count() > s.MaxFutureBookingQuota || g.Count(x => s.EffectiveBookingStatus(x, now) == "待审核") > s.MaxPendingBookingQuota);
            if (overQuotaUsers > 0) transitionNotes.Add($"配额收紧：当前有 {overQuotaUsers} 名用户存量预约超过新上限，其已有预约不受影响，需消耗至上限以下方可新增");
        }

        nextConfigVer = s.OpsConfigVersion + 1;
        s.SetMeta("ops.configVersion", nextConfigVer.ToString(CultureInfo.InvariantCulture));
        s.RecordAudit(c.User.Identity?.Name ?? "admin", "admin", "config.update", "ops_config", "global",
            $"更新运营规则配置 v{nextConfigVer}（开放{State.FormatClock(s.OpenStartMinutes)}-{State.FormatClock(s.OpenEndMinutes)}、单次{s.MinBookingMinutes}-{s.MaxBookingMinutes}m、提前{s.BookingAdvanceDays}天、待审{s.MaxPendingBookingQuota}/总有效{s.MaxFutureBookingQuota}/周{s.MaxWeeklyBookingMinutes}m、按座免审={s.SeatAutoApprove}、App版本={s.LatestAppVersion}{(transitionNotes.Count > 0 ? $"；过渡提示：{string.Join("；", transitionNotes)}" : "")}）");
        s.TouchVersion();
        nextVer = s.Version;
    }, bumpVersion: false);
    return Results.Ok(new { ok = true, version = nextVer, configVersion = nextConfigVer, transitionNotice = string.Join("；", transitionNotes), transitionNotes });
});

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
record CancelBookingInput(Guid Id, bool? CancelSeries = false, string? Reason = null);
record KeyInput(string Id, bool? PreviewOnly = false);
record AdminUserDeleteInput(string Id, string? ConfirmName = null, bool? PreviewOnly = false);
record RoleChange(string Name, string Role, string? ClassId = null, string[]? DepartmentIds = null, bool? ClearManualGrants = false);
record UserStatusInput(string Name, string Status, string? Reason = null, bool? PreviewOnly = false, string? ClassId = null, string? Code = null);
record AdminResetPasswordInput(string Name, string? NewPassword = null, string? VerificationMethod = null, string? Reason = null, bool? ReissueInitial = false);
record AdminCreateUserInput(string Name, string Password, string Role, string RealName, string Code, string? ClassId, string? Phone, string[]? DepartmentIds = null);
record StudentRoster(string Code, string RealName, string ClassId, string ImportedBy, DateTimeOffset Created);
record StudentRosterRowInput(string? Code, string? RealName, string? ClassId, int? Row = null);
record StudentRosterManageInput(StudentRosterRowInput[]? Items = null, string? DeleteCode = null);
record RegistrationReview(
    string AccountId,
    string DeclaredCode,
    string DeclaredClassId,
    string RegisterSource,
    int IsDispute,
    string DisputedAccountId,
    string Status,
    string ReviewedBy,
    string ReviewedAt,
    string ReviewReason,
    DateTimeOffset Created);
record CredentialIssue(
    Guid Id,
    string AccountId,
    string Kind,
    string IssuedBy,
    DateTimeOffset IssuedAt,
    DateTimeOffset ExpiresAt,
    string ExportedAt,
    string ActivatedAt,
    string RevokedAt,
    string VerificationMethod,
    string Reason);
record UserSession(
    string Id,
    string AccountId,
    string DeviceLabel,
    string IpAddress,
    DateTimeOffset CreatedAt,
    DateTimeOffset LastSeenAt,
    DateTimeOffset ExpiresAt,
    string RevokedAt);
record LogoutInput(bool? AllDevices = false, string? SessionId = null);
record ProfileChangeRequest(
    Guid Id,
    string AccountId,
    string RequestedRealName,
    string Reason,
    string Status,
    string ReviewedBy,
    string ReviewedAt,
    string ReviewNote,
    DateTimeOffset Created);
record AdminUserProfileInput(
    string? Name = null,
    string? RealName = null,
    string? Code = null,
    string? Phone = null,
    string? ClassId = null,
    string[]? DepartmentIds = null,
    string? Reason = null,
    Guid? RequestId = null,
    bool? Approve = null,
    string? ReviewNote = null);
record BatchUserRow(string? Name, string? RealName, string? Role, string? Code, string? ClassId, string? Phone, string? Password = null, int? Row = null, string? DepartmentId = null, string? DepartmentCode = null);
record BatchUsersInput(BatchUserRow[]? Users, bool? PreviewOnly = false, bool? UpdateExisting = false);
record BatchUserResult(int Row, string Name, string RealName, string Role, string InitialPassword, bool Ok, string Error);
record Credentials(string Name, string Password, string? CaptchaId = null, string? CaptchaCode = null);
record Department(string Id, string Code, string Name, int Active = 1, int SortOrder = 100) {
    public bool IsUnassigned => string.Equals(Code, State.UnassignedDepartmentCode, StringComparison.OrdinalIgnoreCase)
        || string.Equals(Id, State.UnassignedDepartmentId, StringComparison.OrdinalIgnoreCase);
}
record DepartmentInput(string? Id = null, string? Code = null, string? Name = null, bool? Active = null, int? SortOrder = null, bool? IsEdit = false, bool? PreviewOnly = false);
record AccountDepartment(string Id, string AccountId, string DepartmentId);
record PermissionDefinition(string Key, string Label, string[] AllowedScopes, bool AdminOnly = false);
record PermissionGrant(
    string Id,
    string AccountId,
    string Permission,
    string ScopeType,
    string ScopeId,
    string ExpiresAt,
    int Deny,
    string Source,
    string GrantedBy,
    string Reason,
    DateTimeOffset Created);
record PendingAdminAction(
    Guid Id,
    string ActionKind,
    string TargetId,
    string PayloadJson,
    string Summary,
    string RequestedBy,
    DateTimeOffset Created,
    DateTimeOffset ExpiresAt,
    string Status,
    string ConfirmedBy,
    string ResolvedAt);
record GrantChangeInput(
    string Permission,
    string? ScopeType = "global",
    string? ScopeId = "",
    string? ExpiresAt = "",
    bool? Deny = false,
    string? Reason = "");
record PendingAdminActionDecisionInput(Guid Id, string Decision, string? Reason = null);
sealed record PendingCreateAdminPayload(string Name, string RealName, string Code, string Phone, string Salt, string Hash);
sealed record PendingRoleAdminPayload(string Name, string NextRole, string NextClassId, string[] DepartmentIds, bool ClearManualGrants);
sealed record PendingDisableAdminPayload(string Name, string Reason, string TargetStatus = "disabled");
sealed record PendingResetAdminPwdPayload(string Name, bool Generated, string Salt, string Hash, string VerificationMethod, string Reason);
sealed record PendingPhysicalDeletePayload(string Name);
sealed record PendingSnapshotRestorePayload(string SnapshotName);
sealed record PendingAdminPermissionsPayload(string Name, string NextRole, string NextClassId, string[]? DepartmentIds, GrantChangeInput[]? Grants, string? LegacyPermissions, bool ClearManualGrants, string Reason);
record Building(string Id, string Name, string Kind, int Floors, double X, double Z);
record BuildingInput(string Id, string Name, string Kind, int Floors, double? X = null, double? Z = null, bool? IsNew = false);
record Room(string Id, string Building, int Floor, string Name, int Capacity, string Kind, string Equipment, string BookingMode = "");
record SchoolClass(string Id, string Name, string Grade, string Department, string DepartmentId = "", string HeadTeacherId = "", int Active = 1);
record ClassInput(string Id, string Name, string Grade, string? Department = null, bool? IsEdit = null, string? DepartmentId = null, string? HeadTeacherId = null, bool? Active = null, bool? PreviewOnly = false, string? DepartmentCode = null);
record Course(string Id, string Room, int Day, int Start, int End, string Name, string ClassId, string TeacherId, string Teacher, int StartWeek, int EndWeek, int WeekType);
record CourseInput(string? Id, string Room, int Day, int Start, int End, string Name, string ClassId, string? TeacherId = null, string? Teacher = null, int? StartWeek = null, int? EndWeek = null, int? WeekType = null, string? WeekParity = null, int? Row = null);
record AnnouncementTarget(string TargetType, string[] TargetIds);
record Announcement(
    Guid Id,
    string Title,
    string Body,
    string Author,
    DateTimeOffset Created,
    int Pinned,
    string AuthorId,
    string TargetScope = "all",
    string TargetValue = "",
    string PublishAt = "",
    string ExpiresAt = "",
    string TargetsJson = "",
    string Status = "published",
    int AudienceCount = 0,
    string NotifiedAt = "",
    string PinScope = "global",
    string PinExpiresAt = "",
    int RequireConfirm = 0,
    int Version = 1);
record AnnouncementAudience(string Id, string AnnouncementId, string AccountId, DateTimeOffset Created);
record AnnouncementRead(string Id, string AnnouncementId, string AccountId, DateTimeOffset ReadAt, string ConfirmedAt = "");
record NotificationPreference(
    string Id,
    string AccountId,
    string Category,
    int InAppEnabled = 1,
    int PushEnabled = 0,
    int EmailEnabled = 0,
    string QuietStart = "",
    string QuietEnd = "");
sealed record AnnouncementAudiencePreview(int Total, int Students, int HeadTeachers, int Staff, bool ExcludedAuthor, string[] ZeroTargets, string Warning);
record CalendarEvent(Guid Id, string Title, DateOnly StartDate, DateOnly EndDate, string Kind);
record CalendarEventInput(Guid? Id, string Title, DateOnly StartDate, DateOnly EndDate, string? Kind = "holiday");
record SemesterInput(string Name, DateOnly StartDate, int TotalWeeks, int? ExamStartWeek = null);
record ImportInput(Room[]? Rooms, CourseInput[]? Courses, ClassInput[]? Classes, DateOnly? SemesterStartDate = null, bool? PreviewOnly = false, bool? Atomic = false, bool? FullSyncCourses = false);
record ImportItemResult(string Type, int Row, string Key, bool Ok, string Message);
record BookingInput(string Room, DateOnly Date, int Start, int End, string Purpose, int? RepeatWeeks = null, int? AttendeeCount = null, bool? AllowPartial = false, bool? AdminOverride = false, string? OverrideReason = null);
record BookingUpdateInput(Guid Id, string? Action = null, string? Room = null, DateOnly? Date = null, int? Start = null, int? End = null, string? Purpose = null, int? AttendeeCount = null, bool? AdminOverride = false, string? OverrideReason = null);
record BookingTemplateInput(string? Action = "upsert", string? Id = null, string? Title = null, string? RoomId = null, int? Start = null, int? End = null, string? Purpose = null, int? AttendeeCount = null);
record WaitlistConfirmInput(Guid Id, string? Decision = "confirm");
record Booking(Guid Id, string Room, DateOnly Date, int Start, int End, string Purpose, string Owner, string Status, DateTimeOffset Created, string SeriesId, int AttendeeCount = 1, string ReviewReason = "", string ReviewedBy = "", string ReviewedAt = "", string CheckedInAt = "");
record WaitlistEntry(Guid Id, string Room, DateOnly Date, int Start, int End, string Purpose, string Owner, string Status, DateTimeOffset Created, int AttendeeCount = 1, string OfferedUntil = "", string SkipReason = "");
record BookingEvent(Guid Id, string TargetKind, string TargetId, string EventType, string FromStatus, string ToStatus, string Actor, string ActorRole, string Reason, int IsOverride, DateTimeOffset Created);
record BookingTemplate(string Id, string Owner, string Title, string RoomId, int Start, int End, string Purpose, int AttendeeCount, DateTimeOffset UpdatedAt);
readonly record struct RoomAvailabilityResult(bool Available, string Mode, int Capacity, int PeakOccupiedSeats, int RemainingSeats, string Code, string Reason, bool CanWaitlist);
record RepairInput(string Building, string? Room, string Note, string? Category = "其他", string? Urgency = "一般", string? PhotoData = "", bool? AllowDuplicate = false);
record Repair(
    Guid Id,
    string Building,
    string Room,
    string Note,
    string Owner,
    DateTimeOffset Created,
    string Status,
    string ExpectedEnd,
    string Category = "其他",
    string Urgency = "一般",
    string PhotoData = "",
    int Rating = 0,
    string Feedback = "",
    string AssigneeId = "",
    string AcceptedAt = "",
    string StartedAt = "",
    string CompletedAt = "",
    string ConfirmedAt = "",
    string ConfirmedBy = "",
    string ImpactScope = "room",
    string StatusReason = "",
    string RatingSource = "",
    string RatingReply = "",
    string RatingReplyBy = "",
    string RatingReplyAt = "",
    int Version = 1);
record RepairEvent(Guid Id, string RepairId, string EventType, string FromStatus, string ToStatus, string Actor, string ActorRole, string Note, DateTimeOffset Created);
record RepairMessage(Guid Id, string RepairId, string Author, string AuthorRole, string Body, DateTimeOffset Created);
record RepairFollower(string Id, string RepairId, string AccountId, DateTimeOffset Created);
record RepairPhotoItem(Guid Id, string RepairId, string Kind, string Uploader, string PhotoData, DateTimeOffset Created);
record RepairActionInput(Guid Id, string Action, string? Body = null, string? Reason = null, string? PhotoData = null, string? PhotoKind = null);
record RepairRateInput(Guid Id, int Rating = 0, string? Feedback = "", string? Action = "rate", string? Reply = null, string? Reason = null);
record Decision(Guid Id, string Status, string? Reason = null, bool? ApplySeries = false, bool? AdminOverride = false);
record BatchDecision(List<Guid>? Ids, string Status, string? Reason = null);
record RepairDecision(Guid Id, string Status = "", string? ExpectedEnd = null, string? Action = null, string? ImpactScope = null, string? Reason = null, string? AssigneeId = null, string? PhotoData = null, int? ExpectedVersion = null);
record RegisterInput(string Name, string Password, string? Role, string RealName, string Code, string? ClassId, string? Phone, string? CaptchaId = null, string? CaptchaCode = null);
record ProfileInput(string? RealName, string? Phone, string? CurrentPassword = null, string? Reason = null);
record PasswordChange(string? OldPassword, string? NewPassword, string? ConfirmPassword = null);
record AnnounceInput(
    string Title,
    string Body,
    int? Pinned = 0,
    string? TargetScope = "allLoggedIn",
    string? TargetValue = "",
    string? PublishAt = "",
    string? ExpiresAt = "",
    AnnouncementTarget[]? Targets = null,
    string? PinScope = null,
    string? PinExpiresAt = null,
    bool? RequireConfirm = false,
    bool? ConfirmPublic = false,
    bool? ConfirmSmallAudience = false,
    bool? IsDraft = false);
record AnnounceUpdateInput(
    Guid Id,
    string? Title = null,
    string? Body = null,
    int? Pinned = null,
    string? TargetScope = null,
    string? TargetValue = null,
    string? PublishAt = null,
    string? ExpiresAt = null,
    AnnouncementTarget[]? Targets = null,
    string? PinScope = null,
    string? PinExpiresAt = null,
    bool? RequireConfirm = null,
    string? ChangeNote = null,
    bool? ConfirmPublic = false,
    bool? ConfirmSmallAudience = false,
    string? Status = null);
record AnnounceActionInput(
    string Action,
    Guid? Id = null,
    string? TargetScope = null,
    string? TargetValue = null,
    AnnouncementTarget[]? Targets = null,
    string? Reason = null);
record EvacuationPlan(Guid Id, string Name, string IncidentType, string BuildingId, string AssemblyPoint, double BlockRadius, string Note, string CreatedBy, DateTimeOffset Created);
record EvacuationPlanInput(Guid? Id, string Name, string? IncidentType, string BuildingId, string AssemblyPoint, double BlockRadius, string? Note = "");
record NotificationItem(
    Guid Id,
    string Recipient,
    string Kind,
    string Title,
    string Body,
    string TargetPage,
    string TargetId,
    int IsRead,
    DateTimeOffset Created,
    string RefType = "",
    string RefId = "",
    string DedupKey = "",
    int IsTodo = 0,
    string ResolvedAt = "",
    string ReadAt = "",
    string ExpiresAt = "",
    string Priority = "normal");
record NotificationReadInput(Guid? Id = null, bool? All = null);
record NotificationPreferenceInput(
    string Category,
    bool? InAppEnabled = null,
    bool? PushEnabled = null,
    bool? EmailEnabled = null,
    string? QuietStart = null,
    string? QuietEnd = null);
record NotificationPreferencesBatchInput(
    NotificationPreferenceInput[]? Preferences = null,
    string? Category = null,
    bool? InAppEnabled = null,
    bool? PushEnabled = null,
    bool? EmailEnabled = null,
    string? QuietStart = null,
    string? QuietEnd = null);
record MetaItem(string Key, string Value);
record AuditLogEntry(Guid Id, string Actor, string ActorRole, string Action, string TargetType, string TargetId, string Summary, string BeforeJson, string AfterJson, DateTimeOffset Created);
record SemesterArchive(Guid Id, string SemesterName, DateOnly StartDate, int TotalWeeks, int CourseCount, int BookingCount, int RepairCount, string SummaryJson, string ArchivedBy, DateTimeOffset Created);
record ApiKeyEntry(Guid Id, string Name, string KeyPrefix, string KeyHash, string Scope, int Enabled, string CreatedBy, DateTimeOffset Created, string LastUsed, string ExpiresAt = "", string AllowedIps = "", int UseCount = 0);

// Stage 4 AI & Enterprise Input DTOs
record AiQueryInput(string Question, bool? LocalOnly = false);
record UserPermissionsInput(
    string Name,
    string? Role = null,
    string? Permissions = null,
    string? ClassId = null,
    string[]? DepartmentIds = null,
    GrantChangeInput[]? Grants = null,
    bool? ClearManualGrants = false,
    string? Reason = null);
record BackupCreateInput(string? Label = null);
record BackupRestoreInput(string Name);
record SemesterArchiveInput(string? NextSemesterName = null, DateOnly? NextStartDate = null, int? NextTotalWeeks = null, int? NextExamStartWeek = null, bool? ClearCurrentSemesterData = false, bool? PromoteStudentGrades = false, bool Confirm = false);
record ApiKeyCreateInput(string Name, string? Scope = "read:facilities", int? ExpiresDays = 90, string? AllowedIps = "");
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
    string? LatestAppVersion = null,
    int? OpenStartMin = null,
    int? OpenEndMin = null,
    int? MinBookingMinutes = null,
    int? MaxBookingMinutes = null,
    int? MaxFutureBookings = null,
    int? MaxWeeklyBookingMinutes = null,
    int? MaxDailyBookingRooms = null,
    int? WaitlistConfirmMinutes = null,
    int? NoShowThreshold = null,
    int? NoShowCooldownDays = null,
    bool? SeatAutoApprove = null,
    int? ExpectedConfigVersion = null);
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

    sealed record WeatherCore(string Source, string Condition, string Label, double? TempC, int WmoCode, string FetchedAt, bool IsOffline = false);

    static object WithPhase(WeatherCore w, WeatherLocation loc, DateTimeOffset now) => new {
        city = loc.City,
        source = w.Source,
        condition = w.Condition,
        label = w.Label,
        tempC = w.TempC,
        wmoCode = w.WmoCode,
        dayPhase = CurrentDayPhase(now),
        fetchedAt = w.FetchedAt,
        isOffline = w.IsOffline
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

            // C25: 离线且无上次实时读数时，不伪造“晴朗 22°C”，诚实返回离线无温度状态
            cached = new WeatherCore("offline", "unknown", "气象暂不可用（离线）", null, -1, now.ToString("O", CultureInfo.InvariantCulture), IsOffline: true);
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

    public static ClaimsPrincipal BuildPrincipal(Account u, string sessionId = "") {
        var claims = new List<Claim> {
            new(ClaimTypes.Name, u.Name),
            new(ClaimTypes.Role, u.Role),
            new("sv", u.SessionVersion.ToString(CultureInfo.InvariantCulture))
        };
        if (!string.IsNullOrEmpty(sessionId)) {
            claims.Add(new("sid", sessionId));
        }
        return new(new ClaimsIdentity(claims, "campus"));
    }

    public static int SessionDaysForRole(string? role) =>
        string.Equals(role, "admin", StringComparison.OrdinalIgnoreCase)
            ? Math.Min(SessionDays, 7)
            : SessionDays;

    public static string DescribeDevice(HttpContext c) {
        var ua = (c.Request.Headers.UserAgent.ToString() ?? "").Trim();
        if (ua.Length == 0) return "未知终端";
        string os = ua.Contains("Android", StringComparison.OrdinalIgnoreCase) ? "Android"
            : (ua.Contains("iPhone", StringComparison.OrdinalIgnoreCase) || ua.Contains("iPad", StringComparison.OrdinalIgnoreCase) || ua.Contains("iOS", StringComparison.OrdinalIgnoreCase)) ? "iOS"
            : ua.Contains("Mac OS", StringComparison.OrdinalIgnoreCase) || ua.Contains("Macintosh", StringComparison.OrdinalIgnoreCase) ? "macOS"
            : ua.Contains("Windows", StringComparison.OrdinalIgnoreCase) ? "Windows"
            : ua.Contains("Linux", StringComparison.OrdinalIgnoreCase) ? "Linux"
            : "客户端";
        string client = ua.Contains("Dart", StringComparison.OrdinalIgnoreCase) || ua.Contains("Flutter", StringComparison.OrdinalIgnoreCase) ? "Campus App"
            : ua.Contains("Edg/", StringComparison.OrdinalIgnoreCase) ? "Edge 浏览器"
            : ua.Contains("Chrome/", StringComparison.OrdinalIgnoreCase) ? "Chrome 浏览器"
            : ua.Contains("Safari/", StringComparison.OrdinalIgnoreCase) ? "Safari 浏览器"
            : ua.Contains("Firefox/", StringComparison.OrdinalIgnoreCase) ? "Firefox 浏览器"
            : "Web 终端";
        return $"{os} · {client}";
    }

    public static Task SignIn(HttpContext c, Account u, string sessionId = "") {
        var days = SessionDaysForRole(u.Role);
        return c.SignInAsync(
            "campus",
            BuildPrincipal(u, sessionId),
            new AuthenticationProperties {
                IsPersistent = true,
                AllowRefresh = true,
                ExpiresUtc = CampusClock.UtcNow.AddDays(days)
            });
    }
}

static class OneTimeExportStore {
    // 每个管理员只挤掉自己更早的导出，避免他人连续导入把尚未领取的初始密码挤出缓存
    const int MaxItems = 500;
    const int MaxItemsPerOwner = 5;
    sealed record ExportEntry(string Owner, string Csv, string[] AccountIds, DateTimeOffset Exp, long Seq);
    static readonly ConcurrentDictionary<string, ExportEntry> entries = new();
    static long seq = 0;

    public static string Store(string owner, string csv, TimeSpan ttl, string[]? accountIds = null) {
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
        entries[token] = new ExportEntry(owner, csv, accountIds ?? [], now.Add(ttl), Interlocked.Increment(ref seq));
        return token;
    }

    public static (string Csv, string[] AccountIds)? ConsumeWithAccounts(string token, string owner) {
        if (string.IsNullOrWhiteSpace(token)) return null;
        if (!entries.TryGetValue(token.Trim().ToLowerInvariant(), out var item)) return null;
        if (!string.Equals(item.Owner, owner, StringComparison.OrdinalIgnoreCase)) return null;
        if (!entries.TryRemove(token.Trim().ToLowerInvariant(), out var removed)) return null;
        if (removed.Exp < CampusClock.UtcNow) return null;
        return (removed.Csv, removed.AccountIds);
    }

    public static string? Consume(string token, string owner) => ConsumeWithAccounts(token, owner)?.Csv;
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

    // §2.1 + §2.5: 统一权限注册表（7 项存量权限 + 11 项新增细粒度权限；所有权限的唯一元数据真源）
    public static readonly PermissionDefinition[] PermissionRegistry = [
        new("course:write", "排课与调课管理", ["global", "department", "class"]),
        new("booking:approve", "教室预约审核", ["global", "department", "class", "building"]),
        new("repair:manage", "报修工单处理", ["global", "repairCategory", "building"]),
        new("announce:write", "定向公告发布", ["global", "department", "class"]),
        new("announce:all", "全校师生广播公告", ["global"]),
        new("announce:public", "访客公开公告发布", ["global"]),
        new("announce:pin", "公告置顶管理", ["global", "department", "class"]),
        new("audit:read", "操作审计查阅", ["global", "department"]),
        new("analytics:read", "运行统计报表", ["global", "department", "class"]),
        new("evac:run", "应急疏散推演", ["global", "department", "building", "class"]),
        new("class:manage", "班级建制与班主任任命", ["global", "department", "class"]),
        new("account:manage", "账号开通与资料维护", ["global", "department"]),
        new("account:review", "注册身份核验审核", ["global", "department"]),
        new("account:import", "师生账号批量导入", ["global", "department"]),
        new("account:reset-password", "账号密码重置", ["global", "department"]),
        new("account:disable", "账号停用与恢复", ["global", "department"]),
        new("permission:grant", "权限委派与禁用", ["global", "department"]),
        new("config:write", "全局配置与院系建制", ["global"], AdminOnly: true)
    ];

    public static readonly IReadOnlyDictionary<string, PermissionDefinition> PermissionRegistryByKey =
        PermissionRegistry.ToDictionary(x => x.Key, x => x, StringComparer.OrdinalIgnoreCase);

    public static readonly string[] LegacyValidPermissions = [
        "course:write", "booking:approve", "repair:manage", "announce:write",
        "audit:read", "analytics:read", "evac:run"
    ];

    public static readonly string[] ValidPermissions = PermissionRegistry.Select(x => x.Key).ToArray();

    public static readonly string[] DeptAdminPresetPermissions = [
        "course:write", "booking:approve", "announce:write", "announce:pin",
        "analytics:read", "audit:read", "evac:run",
        "class:manage", "account:manage", "account:review",
        "account:import", "account:reset-password", "account:disable", "permission:grant"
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
    public List<PermissionGrant> PermissionGrants { get; set; } = [];
    public List<PendingAdminAction> PendingAdminActions { get; set; } = [];
    public List<StudentRoster> StudentRosters { get; set; } = [];
    public List<RegistrationReview> RegistrationReviews { get; set; } = [];
    public List<CredentialIssue> CredentialIssues { get; set; } = [];
    public List<UserSession> UserSessions { get; set; } = [];
    public List<ProfileChangeRequest> ProfileChangeRequests { get; set; } = [];
    public List<Building> Buildings { get; set; } = [];
    public List<Room> Rooms { get; set; } = [];
    public List<Course> Courses { get; set; } = [];
    public List<Booking> Bookings { get; set; } = [];
    public List<BookingEvent> BookingEvents { get; set; } = [];
    public List<BookingTemplate> BookingTemplates { get; set; } = [];
    public List<WaitlistEntry> Waitlists { get; set; } = [];
    public List<Repair> Repairs { get; set; } = [];
    public List<RepairEvent> RepairEvents { get; set; } = [];
    public List<RepairMessage> RepairMessages { get; set; } = [];
    public List<RepairFollower> RepairFollowers { get; set; } = [];
    public List<RepairPhotoItem> RepairPhotos { get; set; } = [];
    public List<SchoolClass> Classes { get; set; } = [];
    public List<Announcement> Announcements { get; set; } = [];
    public List<AnnouncementAudience> AnnouncementAudiences { get; set; } = [];
    public List<AnnouncementRead> AnnouncementReads { get; set; } = [];
    public List<CalendarEvent> CalendarEvents { get; set; } = [];
    public List<NotificationItem> Notifications { get; set; } = [];
    public List<NotificationPreference> NotificationPreferences { get; set; } = [];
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
    public int OpsConfigVersion =>
        int.TryParse(GetMeta("ops.configVersion"), out var v) && v >= 1 ? v : 1;

    public int AiQueryRatePerMin =>
        int.TryParse(GetMeta("ops.aiRatePerMin"), out var v) ? Math.Clamp(v, 5, 120) : 20;
    public int InitialCredentialTtlHours =>
        int.TryParse(GetMeta("ops.initialCredentialTtlHours"), out var v) ? Math.Clamp(v, 1, 720) : 168;
    public int ResetCredentialTtlHours =>
        int.TryParse(GetMeta("ops.resetCredentialTtlHours"), out var v) ? Math.Clamp(v, 1, 168) : 24;
    public bool RequireNameChangeReview =>
        !string.Equals(GetMeta("ops.requireNameChangeReview"), "0", StringComparison.OrdinalIgnoreCase)
        && !string.Equals(GetMeta("ops.requireNameChangeReview"), "false", StringComparison.OrdinalIgnoreCase);

    // Stage 3 (A1-A30) 预约容量模型与运营参数（Meta 为唯一持久化真源）
    public int OpenStartMinutes =>
        int.TryParse(GetMeta("ops.openStartMin"), out var v) ? Math.Clamp(v, 360, 1260) : 480;
    public int OpenEndMinutes =>
        int.TryParse(GetMeta("ops.openEndMin"), out var v) ? Math.Clamp(v, Math.Max(OpenStartMinutes + 60, 540), 1440) : 1350;
    public int MinBookingMinutes =>
        int.TryParse(GetMeta("ops.minBookingMinutes"), out var v) ? Math.Clamp(v, 15, 240) : 30;
    public int MaxBookingMinutes =>
        int.TryParse(GetMeta("ops.maxBookingMinutes"), out var v) ? Math.Clamp(v, Math.Max(MinBookingMinutes, 30), 720) : 240;
    public int MaxFutureBookingQuota =>
        int.TryParse(GetMeta("ops.maxFutureBookings"), out var v) ? Math.Clamp(v, 1, 100) : 12;
    public int MaxWeeklyBookingMinutes =>
        int.TryParse(GetMeta("ops.maxWeeklyBookingMinutes"), out var v) ? Math.Clamp(v, 60, 5000) : 1200;
    public int MaxDailyBookingRooms =>
        int.TryParse(GetMeta("ops.maxDailyBookingRooms"), out var v) ? Math.Clamp(v, 1, 20) : 3;
    public int WaitlistConfirmMinutes =>
        int.TryParse(GetMeta("ops.waitlistConfirmMinutes"), out var v) ? Math.Clamp(v, 5, 360) : 30;
    public int NoShowThreshold =>
        int.TryParse(GetMeta("ops.noShowThreshold"), out var v) ? Math.Clamp(v, 1, 10) : 2;
    public int NoShowCooldownDays =>
        int.TryParse(GetMeta("ops.noShowCooldownDays"), out var v) ? Math.Clamp(v, 1, 60) : 7;
    public int CheckinGraceMinutes =>
        int.TryParse(GetMeta("ops.checkinGraceMinutes"), out var v) ? Math.Clamp(v, 10, 120) : 30;
    public bool SeatAutoApprove =>
        !string.Equals(GetMeta("ops.seatAutoApprove"), "0", StringComparison.OrdinalIgnoreCase)
        && !string.Equals(GetMeta("ops.seatAutoApprove"), "false", StringComparison.OrdinalIgnoreCase);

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

    // 仅用于 Stage 2 迁移前后有效权限一致性比对，以及未跑迁移的纯内存旧单测夹具回退（已迁移数据库恒以 PermissionGrants 为唯一真源）
    public static string[] LegacyEffectivePermissions(Account? u) {
        if (u == null || !u.IsActive) return [];
        if (u.Role == "admin") return ["*", .. LegacyValidPermissions];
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

    public static string[] EffectivePermissions(Account? u) => LegacyEffectivePermissions(u);

    public bool UsesGrantAuthority =>
        PermissionGrants.Count > 0 || GetMeta("migration.stage2GrantsApplied") == "1";

    public static bool TryParseGrantExpiry(string? raw, out DateTimeOffset exp) {
        exp = default;
        if (string.IsNullOrWhiteSpace(raw)) return false;
        if (CampusClock.TryParseExpectedEnd(raw, out exp)) return true;
        if (DateTimeOffset.TryParse(raw.Trim(), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var parsed)) {
            exp = parsed.ToOffset(CampusClock.ZoneOffset);
            return true;
        }
        return false;
    }

    public static bool IsGrantExpired(PermissionGrant g, DateTimeOffset now) {
        if (string.IsNullOrWhiteSpace(g.ExpiresAt)) return false;
        if (!TryParseGrantExpiry(g.ExpiresAt, out var exp)) return true;
        return exp <= now;
    }

    bool IsGrantTargetEntityActive(PermissionGrant g) {
        var st = (g.ScopeType ?? "global").Trim().ToLowerInvariant();
        if (st == "global") return true;
        if (st == "department") {
            var d = FindDepartment(g.ScopeId);
            return d != null && d.Active == 1 && !d.IsUnassigned;
        }
        if (st == "class") {
            var cl = Classes.FirstOrDefault(c => string.Equals(c.Id, g.ScopeId, StringComparison.OrdinalIgnoreCase));
            return cl != null && cl.Active == 1;
        }
        if (st == "building") {
            return Buildings.Any(b => string.Equals(b.Id, g.ScopeId, StringComparison.OrdinalIgnoreCase));
        }
        if (st == "repaircategory") {
            return !string.IsNullOrWhiteSpace(g.ScopeId);
        }
        return false;
    }

    bool GrantCoversScope(string grantScopeType, string grantScopeId, string targetScopeType, string targetScopeId, bool isDeny) {
        var gst = string.IsNullOrWhiteSpace(grantScopeType) ? "global" : grantScopeType.Trim().ToLowerInvariant();
        var gsid = (grantScopeId ?? "").Trim();
        var tst = string.IsNullOrWhiteSpace(targetScopeType) ? "global" : targetScopeType.Trim().ToLowerInvariant();
        var tsid = (targetScopeId ?? "").Trim();

        if (tst == "any") {
            // Deny 仅在 global 时直接封禁整个权限入口；细粒度 Deny（如仅封某一班）在具体作用域拦截
            return isDeny ? gst == "global" : true;
        }
        if (gst == "global") return true;
        if (gst == "department") {
            if (tst == "department") {
                return !string.IsNullOrEmpty(tsid) && string.Equals(gsid, tsid, StringComparison.OrdinalIgnoreCase);
            }
            if (tst == "class" && !string.IsNullOrEmpty(tsid)) {
                var cl = Classes.FirstOrDefault(c => string.Equals(c.Id, tsid, StringComparison.OrdinalIgnoreCase));
                return cl != null && (isDeny || cl.Active == 1) && string.Equals(cl.DepartmentId, gsid, StringComparison.OrdinalIgnoreCase);
            }
            return false;
        }
        if (gst is "class" or "building" or "repaircategory") {
            return gst == tst && !string.IsNullOrEmpty(tsid) && string.Equals(gsid, tsid, StringComparison.OrdinalIgnoreCase);
        }
        return false;
    }

    /// H2 / §2.6: 全系统唯一四参数权限判定入口（Deny 优先于一切 Allow 与班主任动态能力；到期自动失效；空范围 fail-closed）。
    public bool HasPermission(Account? u, string permission, string scopeType = "global", string scopeId = "", DateTimeOffset? nowOverride = null) {
        if (u == null || !u.IsActive || string.IsNullOrWhiteSpace(permission)) return false;
        var perm = permission.Trim().ToLowerInvariant();
        var st = string.IsNullOrWhiteSpace(scopeType) ? "global" : scopeType.Trim().ToLowerInvariant();
        var sid = (scopeId ?? "").Trim();
        var now = nowOverride ?? CampusClock.Now;

        if (!UsesGrantAuthority) {
            if (u.Role == "admin") return true;
            return LegacyEffectivePermissions(u).Contains(perm, StringComparer.OrdinalIgnoreCase);
        }

        // fail-closed: 目标实体本身为未分配院系或已停用院系/班级时，仅 global 可覆盖（不向 department 放行）
        bool targetRequiresGlobalOnly = false;
        if (st == "department") {
            var td = FindDepartment(sid);
            if (td == null || td.Active != 1 || td.IsUnassigned) targetRequiresGlobalOnly = true;
        } else if (st == "class") {
            var tcl = Classes.FirstOrDefault(c => string.Equals(c.Id, sid, StringComparison.OrdinalIgnoreCase));
            if (tcl == null || tcl.Active != 1) targetRequiresGlobalOnly = true;
        }

        var userGrants = PermissionGrants
            .Where(g => string.Equals(g.AccountId, u.Name, StringComparison.OrdinalIgnoreCase)
                && string.Equals(g.Permission, perm, StringComparison.OrdinalIgnoreCase)
                && !IsGrantExpired(g, now))
            .ToList();

        // 1. 显式拒绝 Deny 优先于一切 Allow（包含角色预设、手动授权及班主任动态能力）
        foreach (var g in userGrants) {
            if (g.Deny != 0 && GrantCoversScope(g.ScopeType, g.ScopeId, st, sid, isDeny: true)) {
                return false;
            }
        }

        // 2. 有效正向授权 Allow
        foreach (var g in userGrants) {
            if (g.Deny != 0 || !IsGrantTargetEntityActive(g)) continue;
            if (targetRequiresGlobalOnly && !string.Equals(g.ScopeType, "global", StringComparison.OrdinalIgnoreCase)) continue;
            if (GrantCoversScope(g.ScopeType, g.ScopeId, st, sid, isDeny: false)) {
                // 若查询 "any" 菜单显隐，排除已被细粒度 Deny 全覆盖的单范围授权
                if (st == "any" && !string.Equals(g.ScopeType, "global", StringComparison.OrdinalIgnoreCase)) {
                    bool coveredBySpecificDeny = userGrants.Any(dg => dg.Deny != 0 && GrantCoversScope(dg.ScopeType, dg.ScopeId, g.ScopeType, g.ScopeId, isDeny: true));
                    if (coveredBySpecificDeny) continue;
                }
                return true;
            }
        }

        // 3. 班主任与授课教师动态班级能力（不落冗余授权行，换人/调课即时生效，且排在 Deny 检查之后）
        if (u.Role == "teacher" && !targetRequiresGlobalOnly) {
            if (perm == "announce:write") {
                if (st == "class" && !string.IsNullOrEmpty(sid)) {
                    if (IsHeadTeacherOf(u, sid)) return true;
                    bool teachesActiveClass = Classes.Any(cl => cl.Active == 1 && string.Equals(cl.Id, sid, StringComparison.OrdinalIgnoreCase))
                        && Courses.Any(cr => string.Equals(cr.TeacherId, u.Name, StringComparison.OrdinalIgnoreCase) && string.Equals(cr.ClassId, sid, StringComparison.OrdinalIgnoreCase));
                    if (teachesActiveClass) return true;
                } else if (st == "any") {
                    var dynamicClasses = Classes
                        .Where(cl => cl.Active == 1 && (IsHeadTeacherOf(u, cl.Id)
                            || Courses.Any(cr => string.Equals(cr.TeacherId, u.Name, StringComparison.OrdinalIgnoreCase) && string.Equals(cr.ClassId, cl.Id, StringComparison.OrdinalIgnoreCase))))
                        .Select(cl => cl.Id);
                    foreach (var cid in dynamicClasses) {
                        bool deniedOnClass = userGrants.Any(dg => dg.Deny != 0 && GrantCoversScope(dg.ScopeType, dg.ScopeId, "class", cid, isDeny: true));
                        if (!deniedOnClass) return true;
                    }
                }
            } else if (perm == "analytics:read") {
                if (st == "class" && !string.IsNullOrEmpty(sid) && IsHeadTeacherOf(u, sid)) {
                    return true;
                }
                if (st == "any") {
                    foreach (var cl in Classes.Where(cl => IsHeadTeacherOf(u, cl.Id))) {
                        bool deniedOnClass = userGrants.Any(dg => dg.Deny != 0 && GrantCoversScope(dg.ScopeType, dg.ScopeId, "class", cl.Id, isDeny: true));
                        if (!deniedOnClass) return true;
                    }
                }
            }
        }

        return false;
    }

    /// 角色预设物化同步（仅重算该账号 Source="preset" 行，保留 Source="manual"/"import" 与 Deny 行不丢失）。
    public void SyncPresetPermissionGrants(Account u, DateTimeOffset now) {
        SetMeta("migration.stage2GrantsApplied", "1");
        PermissionGrants.RemoveAll(g =>
            string.Equals(g.AccountId, u.Name, StringComparison.OrdinalIgnoreCase)
            && string.Equals(g.Source, "preset", StringComparison.OrdinalIgnoreCase));

        void AddPreset(string perm, string scopeType, string scopeId, string reason) {
            var id = $"preset:{u.Name.Trim().ToLowerInvariant()}:{perm}:{scopeType}:{(string.IsNullOrEmpty(scopeId) ? "all" : scopeId.Trim().ToLowerInvariant())}";
            if (PermissionGrants.Any(g => string.Equals(g.Id, id, StringComparison.OrdinalIgnoreCase))) return;
            PermissionGrants.Add(new PermissionGrant(
                id,
                u.Name,
                perm,
                scopeType,
                scopeId,
                "",
                0,
                "preset",
                "system",
                reason,
                now));
        }

        var depts = GetAccountDepartmentIds(u);
        switch (u.Role) {
            case "admin":
                foreach (var def in PermissionRegistry) {
                    AddPreset(def.Key, "global", "", "系统管理员角色预设");
                }
                break;
            case "dept_admin":
                // fail-closed: 未分配任何具体在用院系的 dept_admin 生成 0 条授权，保持只读待分配状态
                foreach (var did in depts) {
                    foreach (var perm in DeptAdminPresetPermissions) {
                        AddPreset(perm, "department", did, "院系管理员本院职责预设");
                    }
                }
                break;
            case "maintainer":
                // D3 / §8.4: 若该维修专员已配置具体工种(repairCategory)或楼栋(building)手动范围，则不再叠加 global 预设，实现严格范围收窄
                bool hasScopedRepairGrant = PermissionGrants.Any(g =>
                    string.Equals(g.AccountId, u.Name, StringComparison.OrdinalIgnoreCase)
                    && string.Equals(g.Permission, "repair:manage", StringComparison.OrdinalIgnoreCase)
                    && g.Deny == 0
                    && !string.Equals(g.Source, "preset", StringComparison.OrdinalIgnoreCase)
                    && g.ScopeType is "repairCategory" or "building");
                if (!hasScopedRepairGrant) {
                    AddPreset("repair:manage", "global", "", "维修专员角色预设（待按工种/楼栋收窄）");
                }
                break;
            case "observer":
                // C18: 已按设计移除 audit:read 预设，仅保留统计概览只读权限
                if (depts.Length > 0) {
                    foreach (var did in depts) {
                        AddPreset("analytics:read", "department", did, "只读观察员院系预设");
                    }
                } else {
                    AddPreset("analytics:read", "global", "", "只读观察员全校统计预设");
                }
                break;
            case "teacher":
                // 教师班级公告由班主任/任课关系动态推导；疏散推演按所属院系或预设物化（支持通过 Deny 显式关闭）
                if (depts.Length > 0) {
                    foreach (var did in depts) {
                        AddPreset("evac:run", "department", did, "教师应急疏散推演预设");
                    }
                } else {
                    AddPreset("evac:run", "global", "", "教师应急疏散推演预设");
                }
                break;
            case "student":
                break;
        }
    }

    public PermissionGrant UpsertManualPermissionGrant(
        string accountName,
        string permission,
        string scopeType,
        string scopeId,
        string expiresAt,
        bool deny,
        string grantedBy,
        string reason,
        DateTimeOffset now) {
        SetMeta("migration.stage2GrantsApplied", "1");
        var perm = permission.Trim().ToLowerInvariant();
        var st = string.IsNullOrWhiteSpace(scopeType) ? "global" : scopeType.Trim().ToLowerInvariant();
        var sid = st == "global" ? "" : (scopeId ?? "").Trim();
        int denyInt = deny ? 1 : 0;
        PermissionGrants.RemoveAll(g =>
            string.Equals(g.AccountId, accountName, StringComparison.OrdinalIgnoreCase)
            && !string.Equals(g.Source, "preset", StringComparison.OrdinalIgnoreCase)
            && string.Equals(g.Permission, perm, StringComparison.OrdinalIgnoreCase)
            && string.Equals(g.ScopeType, st, StringComparison.OrdinalIgnoreCase)
            && string.Equals(g.ScopeId, sid, StringComparison.OrdinalIgnoreCase));
        var kindTag = deny ? "deny" : "manual";
        var id = $"{kindTag}:{accountName.Trim().ToLowerInvariant()}:{perm}:{st}:{(string.IsNullOrEmpty(sid) ? "all" : sid.ToLowerInvariant())}";
        PermissionGrants.RemoveAll(g => string.Equals(g.Id, id, StringComparison.OrdinalIgnoreCase));
        var created = new PermissionGrant(id, accountName, perm, st, sid, expiresAt ?? "", denyInt, "manual", grantedBy, reason, now);
        PermissionGrants.Add(created);
        return created;
    }

    public string[] EffectivePermissionSummary(Account? u, DateTimeOffset? nowOverride = null) {
        if (u == null || !u.IsActive) return [];
        var now = nowOverride ?? CampusClock.Now;
        if (!UsesGrantAuthority) return LegacyEffectivePermissions(u);
        var list = new List<string>();
        if (u.Role == "admin") list.Add("*");
        foreach (var def in PermissionRegistry) {
            if (HasPermission(u, def.Key, "any", "", now)) {
                list.Add(def.Key);
            }
        }
        return list.ToArray();
    }

    public string FormatScopeLabel(string scopeType, string scopeId) {
        var st = (scopeType ?? "global").Trim().ToLowerInvariant();
        return st switch {
            "global" => "全校范围",
            "department" => $"院系：{FindDepartment(scopeId)?.Name ?? scopeId}",
            "class" => $"班级：{ClassLabel(scopeId)}",
            "building" => $"建筑：{BuildingLabel(scopeId)}",
            "repaircategory" => $"工种：{scopeId}",
            _ => $"{st}:{scopeId}"
        };
    }

    public static object[] FormatPermissionRegistryForView() =>
        PermissionRegistry
            .Select(d => (object)new {
                key = d.Key,
                label = d.Label,
                allowedScopes = d.AllowedScopes,
                adminOnly = d.AdminOnly
            })
            .ToArray();

    public object[] FormatPermissionGrantsForView(Account u, DateTimeOffset now) {
        var items = PermissionGrants
            .Where(g => string.Equals(g.AccountId, u.Name, StringComparison.OrdinalIgnoreCase))
            .OrderByDescending(g => g.Deny)
            .ThenBy(g => g.Source == "preset" ? 0 : 1)
            .ThenBy(g => g.Permission, StringComparer.OrdinalIgnoreCase)
            .Select(g => {
                bool expired = IsGrantExpired(g, now);
                bool expiringSoon = !expired && TryParseGrantExpiry(g.ExpiresAt, out var exp) && exp <= now.AddDays(3);
                bool scopeInactive = g.Deny == 0 && !IsGrantTargetEntityActive(g);
                var label = PermissionRegistryByKey.TryGetValue(g.Permission, out var def) ? def.Label : g.Permission;
                return (object)new {
                    id = g.Id,
                    permission = g.Permission,
                    permissionLabel = label,
                    scopeType = g.ScopeType,
                    scopeId = g.ScopeId,
                    scopeLabel = FormatScopeLabel(g.ScopeType, g.ScopeId),
                    expiresAt = g.ExpiresAt,
                    deny = g.Deny != 0,
                    source = g.Source,
                    grantedBy = g.GrantedBy,
                    reason = g.Reason,
                    created = g.Created,
                    expired,
                    expiringSoon,
                    active = !expired && !scopeInactive
                };
            })
            .ToList();

        if (u.Role == "teacher" && u.IsActive) {
            foreach (var cl in Classes.Where(c => IsHeadTeacherOf(u, c.Id))) {
                bool denied = !HasPermission(u, "announce:write", "class", cl.Id, now);
                items.Add(new {
                    id = $"dynamic:ht:{u.Name}:{cl.Id}",
                    permission = "announce:write",
                    permissionLabel = "定向公告发布（班主任动态推导）",
                    scopeType = "class",
                    scopeId = cl.Id,
                    scopeLabel = $"班主任班级：{cl.Name}",
                    expiresAt = "",
                    deny = false,
                    source = "dynamic_head_teacher",
                    grantedBy = "SchoolClass.HeadTeacherId",
                    reason = denied ? "已被显式禁用（Deny）覆盖拦截" : "由班主任任命自动生效，卸任即移交",
                    created = now,
                    expired = false,
                    expiringSoon = false,
                    active = !denied
                });
            }
        }
        return items.ToArray();
    }

    public (bool IsGlobal, HashSet<string> DepartmentIds) VisibleDepartmentIds(Account? u, string permission, DateTimeOffset? nowOverride = null) {
        var now = nowOverride ?? CampusClock.Now;
        var set = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        if (u == null || !u.IsActive) return (false, set);
        if (HasPermission(u, permission, "global", "", now)) {
            foreach (var d in Departments.Where(d => !d.IsUnassigned && d.Active == 1)) set.Add(d.Id);
            return (true, set);
        }
        foreach (var d in Departments.Where(d => !d.IsUnassigned && d.Active == 1)) {
            if (HasPermission(u, permission, "department", d.Id, now)) set.Add(d.Id);
        }
        return (false, set);
    }

    public bool CanWriteCourseForClass(Account? u, string? classId, DateTimeOffset? nowOverride = null) {
        if (u == null || !u.IsActive || string.IsNullOrWhiteSpace(classId)) return false;
        var now = nowOverride ?? CampusClock.Now;
        var cls = ResolveClass(classId);
        if (cls == null) return HasPermission(u, "course:write", "global", "", now);
        return HasPermission(u, "course:write", "class", cls.Id, now);
    }

    public bool CanManageClass(Account? u, SchoolClass cl, DateTimeOffset? nowOverride = null) {
        if (u == null || !u.IsActive) return false;
        var now = nowOverride ?? CampusClock.Now;
        if (HasPermission(u, "class:manage", "global", "", now)) return true;
        if (!string.IsNullOrEmpty(cl.DepartmentId) && HasPermission(u, "class:manage", "department", cl.DepartmentId, now)) return true;
        return cl.Active == 1 && HasPermission(u, "class:manage", "class", cl.Id, now);
    }

    bool CanApproveBookingScopeOnly(Account? u, Booking b, DateTimeOffset now) {
        if (u == null || !u.IsActive) return false;
        if (HasPermission(u, "booking:approve", "global", "", now)) return true;
        var room = Rooms.FirstOrDefault(r => string.Equals(r.Id, b.Room, StringComparison.OrdinalIgnoreCase));
        if (room != null && HasPermission(u, "booking:approve", "building", room.Building, now)) return true;
        var applicant = FindUser(b.Owner);
        if (applicant == null) return false;
        if (applicant.Role == "student") {
            return !string.IsNullOrEmpty(applicant.ClassId)
                && HasPermission(u, "booking:approve", "class", applicant.ClassId, now);
        }
        var appDepts = GetAccountDepartmentIds(applicant);
        return appDepts.Length > 0 && appDepts.Any(d => HasPermission(u, "booking:approve", "department", d, now));
    }

    /// A10 + §2.6 + §8.3: 审核权限与范围判定（含全员自审禁令：审核人不得审核本人预约）。
    public bool CanApproveBooking(Account? u, Booking b, DateTimeOffset? nowOverride = null) {
        if (u == null || !u.IsActive) return false;
        if (string.Equals(b.Owner, u.Name, StringComparison.OrdinalIgnoreCase)) return false;
        return CanApproveBookingScopeOnly(u, b, nowOverride ?? CampusClock.Now);
    }

    public bool CanViewBookingDetail(Account? u, Booking b, DateTimeOffset? nowOverride = null) {
        if (u == null || !u.IsActive) return false;
        if (string.Equals(b.Owner, u.Name, StringComparison.OrdinalIgnoreCase)) return true;
        return CanApproveBookingScopeOnly(u, b, nowOverride ?? CampusClock.Now);
    }

    public bool CanViewWaitlistDetail(Account? u, WaitlistEntry w, DateTimeOffset? nowOverride = null) {
        if (u == null || !u.IsActive) return false;
        if (string.Equals(w.Owner, u.Name, StringComparison.OrdinalIgnoreCase)) return true;
        var pseudoBooking = new Booking(w.Id, w.Room, w.Date, w.Start, w.End, w.Purpose, w.Owner, "待审核", w.Created, "");
        return CanApproveBookingScopeOnly(u, pseudoBooking, nowOverride ?? CampusClock.Now);
    }

    /// §2.6 + §8.7: 按 CanApproveBooking 反查最贴合范围的审核人组（class > department/building > global；无院系范围审核人时自动回退 global）。
    public void NotifyBookingReviewers(Booking b, string title, string body, DateTimeOffset now) {
        if (!UsesGrantAuthority) {
            TryNotifyPermission("booking:approve", "booking", title, body, "bookings", b.Id.ToString(), excludeUser: b.Owner);
            return;
        }
        var eligible = Users.Where(u => u.IsActive && CanApproveBooking(u, b, now)).ToList();
        if (eligible.Count == 0) return;

        var applicant = FindUser(b.Owner);
        var classTier = new List<Account>();
        var deptOrBuildingTier = new List<Account>();
        var globalTier = new List<Account>();
        var room = Rooms.FirstOrDefault(r => string.Equals(r.Id, b.Room, StringComparison.OrdinalIgnoreCase));
        var appDepts = applicant != null ? GetAccountDepartmentIds(applicant) : [];

        foreach (var r in eligible) {
            var activeGrants = PermissionGrants
                .Where(g => string.Equals(g.AccountId, r.Name, StringComparison.OrdinalIgnoreCase)
                    && string.Equals(g.Permission, "booking:approve", StringComparison.OrdinalIgnoreCase)
                    && g.Deny == 0
                    && !IsGrantExpired(g, now)
                    && IsGrantTargetEntityActive(g))
                .ToList();
            if (applicant?.Role == "student" && !string.IsNullOrEmpty(applicant.ClassId)
                && activeGrants.Any(g => string.Equals(g.ScopeType, "class", StringComparison.OrdinalIgnoreCase) && string.Equals(g.ScopeId, applicant.ClassId, StringComparison.OrdinalIgnoreCase))) {
                classTier.Add(r);
            } else if (activeGrants.Any(g =>
                (string.Equals(g.ScopeType, "department", StringComparison.OrdinalIgnoreCase) && appDepts.Contains(g.ScopeId, StringComparer.OrdinalIgnoreCase))
                || (room != null && string.Equals(g.ScopeType, "building", StringComparison.OrdinalIgnoreCase) && string.Equals(g.ScopeId, room.Building, StringComparison.OrdinalIgnoreCase)))) {
                deptOrBuildingTier.Add(r);
            } else {
                globalTier.Add(r);
            }
        }

        var targets = classTier.Count > 0 ? classTier
            : deptOrBuildingTier.Count > 0 ? deptOrBuildingTier
            : globalTier;
        foreach (var r in targets) {
            Notify(r.Name, "booking", title, body, "bookings", b.Id.ToString(),
                refType: "booking", refId: b.Id.ToString(),
                dedupKey: $"booking-review:{b.Id}:{r.Name.ToLowerInvariant()}",
                isTodo: true, priority: "normal", actorId: b.Owner, nowOverride: now);
        }
    }

    public bool CanManageTargetAccount(Account? caller, Account target, string permission, DateTimeOffset? nowOverride = null) {
        if (caller == null || !caller.IsActive) return false;
        var now = nowOverride ?? CampusClock.Now;
        if (HasPermission(caller, permission, "global", "", now)) return true;
        if (target.Role is "admin" or "dept_admin") return false;
        if (target.Role == "student") {
            return !string.IsNullOrEmpty(target.ClassId)
                && HasPermission(caller, permission, "class", target.ClassId, now);
        }
        var targetDepts = GetAccountDepartmentIds(target);
        return targetDepts.Length > 0 && targetDepts.All(d => HasPermission(caller, permission, "department", d, now));
    }

    public bool CanManageExistingAnnouncementScope(Account? u, Announcement ann, DateTimeOffset now) {
        if (u == null || !u.IsActive) return false;
        if (u.Role == "admin") return true;
        var targets = EffectiveAnnouncementTargets(ann);
        if (targets.Count == 0) return false;
        foreach (var t in targets) {
            var kind = NormalizeAnnouncementTargetType(t.TargetType);
            switch (kind) {
                case "public":
                    if (!HasPermission(u, "announce:public", "global", "", now)) return false;
                    break;
                case "allLoggedIn":
                case "grade":
                case "role":
                    if (!HasPermission(u, "announce:all", "global", "", now)) return false;
                    break;
                case "department":
                    if (t.TargetIds.Length == 0 || !t.TargetIds.All(did => HasPermission(u, "announce:write", "department", did, now))) return false;
                    break;
                case "class":
                    if (t.TargetIds.Length == 0 || u.Role is not ("admin" or "dept_admin")
                        || !t.TargetIds.All(cid => HasPermission(u, "announce:write", "class", cid, now))) return false;
                    break;
                default:
                    return false;
            }
        }
        return true;
    }

    public bool CanRunEvacuationForBuilding(Account? u, string buildingId, DateTimeOffset now) {
        if (u == null || !u.IsActive) return false;
        if (HasPermission(u, "evac:run", "global", "", now)) return true;
        if (!string.IsNullOrEmpty(buildingId) && HasPermission(u, "evac:run", "building", buildingId, now)) return true;
        var (_, depts) = VisibleDepartmentIds(u, "evac:run", now);
        return depts.Count > 0;
    }

    public bool CanViewEvacuationPlan(Account? u, EvacuationPlan p, DateTimeOffset now) {
        if (u == null || !u.IsActive) return false;
        if (HasPermission(u, "evac:run", "global", "", now)) return true;
        if (!string.IsNullOrEmpty(p.CreatedBy) && string.Equals(p.CreatedBy, u.Name, StringComparison.OrdinalIgnoreCase)) return true;
        if (HasPermission(u, "evac:run", "building", p.BuildingId, now)) return true;
        var (_, myDepts) = VisibleDepartmentIds(u, "evac:run", now);
        if (myDepts.Count == 0) return false;
        var creator = FindUser(p.CreatedBy);
        if (creator == null) return false;
        return creator.Role == "admin" || GetAccountDepartmentIds(creator).Any(myDepts.Contains);
    }

    public bool CanManageEvacuationPlan(Account? u, EvacuationPlan p, DateTimeOffset now) {
        if (u == null || !u.IsActive) return false;
        if (u.Role == "admin" || HasPermission(u, "evac:run", "global", "", now)) return true;
        if (!string.IsNullOrEmpty(p.CreatedBy) && string.Equals(p.CreatedBy, u.Name, StringComparison.OrdinalIgnoreCase)) {
            // C11: 预案创建人只要未被全局 Deny 封禁或仍可管理本人预案，允许维护/清理；若已被显式禁用 evac:run，拒绝新建/修改
            return HasPermission(u, "evac:run", "any", "", now);
        }
        var (_, myDepts) = VisibleDepartmentIds(u, "evac:run", now);
        if (myDepts.Count == 0 || u.Role != "dept_admin") return false;
        var creator = FindUser(p.CreatedBy);
        return creator != null && creator.Role != "admin" && GetAccountDepartmentIds(creator).Any(myDepts.Contains);
    }

    public IEnumerable<AuditLogEntry> FilterAuditLogsForScopedCaller(Account caller, DateTimeOffset now) {
        var (_, allowedDepts) = VisibleDepartmentIds(caller, "audit:read", now);
        if (allowedDepts.Count == 0) return [];
        var allowedClasses = Classes.Where(cl => allowedDepts.Contains(cl.DepartmentId)).Select(cl => cl.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var scopedUsers = Users
            .Where(u => (u.Role == "student" && allowedClasses.Contains(u.ClassId))
                || (u.Role != "student" && GetAccountDepartmentIds(u).Any(allowedDepts.Contains)))
            .Select(u => u.Name)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        var scopedCourses = Courses.Where(cr => allowedClasses.Contains(cr.ClassId)).Select(cr => cr.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var scopedBookings = Bookings.Where(bk => scopedUsers.Contains(bk.Owner)).Select(bk => bk.Id.ToString()).ToHashSet(StringComparer.OrdinalIgnoreCase);

        var list = new List<AuditLogEntry>();
        foreach (var entry in AuditLogs) {
            // C18: AI 提问原文与访客 IP 仅系统管理员可见，院系级审计不暴露访客行并脱敏提问原文
            if (entry.Actor.StartsWith("guest:", StringComparison.OrdinalIgnoreCase)) continue;
            bool inScope = scopedUsers.Contains(entry.Actor)
                || (entry.TargetType == "user" && scopedUsers.Contains(entry.TargetId))
                || (entry.TargetType == "class" && allowedClasses.Contains(entry.TargetId))
                || (entry.TargetType == "department" && allowedDepts.Contains(entry.TargetId))
                || (entry.TargetType == "course" && scopedCourses.Contains(entry.TargetId))
                || (entry.TargetType == "booking" && scopedBookings.Contains(entry.TargetId));
            if (!inScope) continue;
            if (entry.Action.StartsWith("ai.query", StringComparison.OrdinalIgnoreCase)) {
                list.Add(entry with { Summary = $"[AI问答脱敏记录] 意图={entry.TargetId}" });
            } else {
                list.Add(entry);
            }
        }
        return list;
    }

    public int ActiveAdminCount =>
        Users.Count(u => u.Role == "admin" && u.IsActive);

    public PendingAdminAction EnqueuePendingAdminAction(string actionKind, string targetId, string payloadJson, string summary, string requestedBy, DateTimeOffset now) {
        SweepExpiredPendingAdminActions(now);
        // 同一目标同类型未决单避免重复堆积：作废旧单后生成新单
        for (int i = 0; i < PendingAdminActions.Count; i++) {
            var old = PendingAdminActions[i];
            if (old.Status == "pending"
                && string.Equals(old.ActionKind, actionKind, StringComparison.OrdinalIgnoreCase)
                && string.Equals(old.TargetId, targetId, StringComparison.OrdinalIgnoreCase)) {
                PendingAdminActions[i] = old with { Status = "cancelled", ConfirmedBy = requestedBy, ResolvedAt = now.ToString("O", CultureInfo.InvariantCulture) };
            }
        }
        var pa = new PendingAdminAction(
            Guid.NewGuid(),
            actionKind,
            targetId,
            payloadJson,
            summary,
            requestedBy,
            now,
            now.AddHours(24),
            "pending",
            "",
            "");
        PendingAdminActions.Add(pa);
        foreach (var admin in Users.Where(u => u.Role == "admin" && u.IsActive && !string.Equals(u.Name, requestedBy, StringComparison.OrdinalIgnoreCase)).ToList()) {
            TryNotifyUser(admin.Name, "system", "高危操作待双人复核确认",
                $"管理员 {requestedBy} 发起了高危操作：{summary}（24 小时内有效），请前往管理工作台复核确认。",
                "workbench", pa.Id.ToString());
        }
        RecordAudit(requestedBy, "admin", "admin.pending_create", actionKind, targetId,
            $"发起双管理员复核申请：{summary}（单号 {pa.Id}，有效期至 {pa.ExpiresAt:yyyy-MM-dd HH:mm}）");
        return pa;
    }

    public int SweepExpiredPendingAdminActions(DateTimeOffset now) {
        int expired = 0;
        for (int i = 0; i < PendingAdminActions.Count; i++) {
            var pa = PendingAdminActions[i];
            if (pa.Status == "pending" && pa.ExpiresAt <= now) {
                PendingAdminActions[i] = pa with { Status = "expired", ResolvedAt = now.ToString("O", CultureInfo.InvariantCulture) };
                expired++;
                TryNotifyUser(pa.RequestedBy, "system", "高危操作双人确认单已超时作废",
                    $"您发起的「{pa.Summary}」超过 24 小时未获第二名管理员确认，已自动作废。", "workbench", pa.Id.ToString());
            }
        }
        return expired;
    }

    public object[] FormatPendingAdminActionsForView(DateTimeOffset now) =>
        PendingAdminActions
            .OrderByDescending(p => p.Created)
            .Take(50)
            .Select(p => {
                var effStatus = p.Status == "pending" && p.ExpiresAt <= now ? "expired" : p.Status;
                return (object)new {
                    id = p.Id,
                    actionKind = p.ActionKind,
                    targetId = p.TargetId,
                    summary = p.Summary,
                    requestedBy = p.RequestedBy,
                    created = p.Created,
                    expiresAt = p.ExpiresAt,
                    status = effStatus,
                    confirmedBy = p.ConfirmedBy,
                    resolvedAt = p.ResolvedAt
                };
            })
            .ToArray();

    public Account ValidatePhysicalUserDelete(string target, string actor, DateTimeOffset now) {
        var idx = Users.FindIndex(u => string.Equals(u.Name, target, StringComparison.OrdinalIgnoreCase));
        Store.Check(idx >= 0, "要删除的用户不存在");
        var user = Users[idx];
        Store.Check(!string.Equals(user.Name, actor, StringComparison.OrdinalIgnoreCase), "不能删除当前正在登录的管理员自身账号");
        if (user.Role == "admin") {
            Store.Check(Users.Count(u => u.Role == "admin" && u.IsActive && !string.Equals(u.Name, user.Name, StringComparison.OrdinalIgnoreCase)) >= 1,
                "系统至少需保留一名启用中的管理员，无法删除最后一名管理员");
        }
        int taughtCount = Courses.Count(x => string.Equals(x.TeacherId, user.Name, StringComparison.OrdinalIgnoreCase));
        int bookCount = Bookings.Count(b => string.Equals(b.Owner, user.Name, StringComparison.OrdinalIgnoreCase));
        int waitCount = Waitlists.Count(w => string.Equals(w.Owner, user.Name, StringComparison.OrdinalIgnoreCase));
        int repairCount = Repairs.Count(r => string.Equals(r.Owner, user.Name, StringComparison.OrdinalIgnoreCase));
        int annCount = Announcements.Count(a =>
            string.Equals(a.AuthorId, user.Name, StringComparison.OrdinalIgnoreCase)
            || (string.IsNullOrEmpty(a.AuthorId) && string.Equals(a.Author, user.Name, StringComparison.OrdinalIgnoreCase)));
        int totalHistory = taughtCount + bookCount + waitCount + repairCount + annCount;
        Store.Check(
            totalHistory == 0,
            $"无法物理删除：该账号已产生 {totalHistory} 条业务历史记录（课程 {taughtCount} / 预约 {bookCount} / 候补 {waitCount} / 报修 {repairCount} / 公告 {annCount}）。物理删除仅限误建且无任何业务记录的测试号，请改用「归档注销（archived）」保留统计与历史匿名引用");
        return user;
    }

    public void ExecutePhysicalUserDelete(string target, string actorLabel, bool singleAdminSelfConfirmed) {
        var user = ValidatePhysicalUserDelete(target, actorLabel, CampusClock.Now);
        var idx = Users.FindIndex(u => string.Equals(u.Name, user.Name, StringComparison.OrdinalIgnoreCase));
        for (int k = 0; k < EvacuationPlans.Count; k++) {
            if (string.Equals(EvacuationPlans[k].CreatedBy, user.Name, StringComparison.OrdinalIgnoreCase)) {
                EvacuationPlans[k] = EvacuationPlans[k] with { CreatedBy = "" };
            }
        }
        for (int k = 0; k < Classes.Count; k++) {
            if (string.Equals(Classes[k].HeadTeacherId, user.Name, StringComparison.OrdinalIgnoreCase)) {
                Classes[k] = Classes[k] with { HeadTeacherId = "" };
            }
        }
        ClearStaffDepartments(user.Name);
        PermissionGrants.RemoveAll(g => string.Equals(g.AccountId, user.Name, StringComparison.OrdinalIgnoreCase));
        RegistrationReviews.RemoveAll(r => string.Equals(r.AccountId, user.Name, StringComparison.OrdinalIgnoreCase));
        CredentialIssues.RemoveAll(ci => string.Equals(ci.AccountId, user.Name, StringComparison.OrdinalIgnoreCase));
        UserSessions.RemoveAll(us => string.Equals(us.AccountId, user.Name, StringComparison.OrdinalIgnoreCase));
        ProfileChangeRequests.RemoveAll(pr => string.Equals(pr.AccountId, user.Name, StringComparison.OrdinalIgnoreCase));
        Notifications.RemoveAll(n => string.Equals(n.Recipient, user.Name, StringComparison.OrdinalIgnoreCase));
        Users.RemoveAt(idx);
        var prefix = singleAdminSelfConfirmed ? "[单管理员强审计自确认] " : "";
        RecordAudit(actorLabel, "admin", "user.delete", "user", user.Name,
            $"{prefix}物理删除无业务历史记录的账号「{user.RealName}({user.Name})」（角色 {user.Role}）");
    }

    public object BuildUserDeletePreview(Account user, DateTimeOffset now) {
        int taughtCourses = Courses.Count(x => string.Equals(x.TeacherId, user.Name, StringComparison.OrdinalIgnoreCase));
        int totalBookings = Bookings.Count(b => string.Equals(b.Owner, user.Name, StringComparison.OrdinalIgnoreCase));
        int activeBookings = Bookings.Count(b => string.Equals(b.Owner, user.Name, StringComparison.OrdinalIgnoreCase) && IsBookingOccupying(b, now));
        int totalWaitlists = Waitlists.Count(w => string.Equals(w.Owner, user.Name, StringComparison.OrdinalIgnoreCase));
        int activeWaitlists = Waitlists.Count(w => string.Equals(w.Owner, user.Name, StringComparison.OrdinalIgnoreCase) && w.Status == "候补中");
        int totalRepairs = Repairs.Count(r => string.Equals(r.Owner, user.Name, StringComparison.OrdinalIgnoreCase));
        int openRepairs = Repairs.Count(r => string.Equals(r.Owner, user.Name, StringComparison.OrdinalIgnoreCase) && r.Status != "已完成");
        int authoredAnnouncements = Announcements.Count(a =>
            string.Equals(a.AuthorId, user.Name, StringComparison.OrdinalIgnoreCase)
            || (string.IsNullOrEmpty(a.AuthorId) && string.Equals(a.Author, user.Name, StringComparison.OrdinalIgnoreCase)));
        var headTeacherClasses = Classes
            .Where(cl => string.Equals(cl.HeadTeacherId, user.Name, StringComparison.OrdinalIgnoreCase))
            .Select(cl => cl.Name)
            .ToArray();
        int totalBusinessRecords = taughtCourses + totalBookings + totalWaitlists + totalRepairs + authoredAnnouncements;
        return new {
            preview = true,
            name = user.Name,
            realName = user.RealName,
            role = user.Role,
            status = user.EffectiveStatus,
            taughtCourses,
            totalBookings,
            activeBookings,
            totalWaitlists,
            activeWaitlists,
            totalRepairs,
            openRepairs,
            authoredAnnouncements,
            headTeacherClasses,
            totalBusinessRecords,
            canPhysicalDelete = totalBusinessRecords == 0
        };
    }

    // C2 / C4: 临时激活凭证唯一生命周期台账（明文绝不落库，仅记录签发/导出/激活/吊销与到期时间）
    public CredentialIssue IssueTemporaryCredential(
        string accountName,
        string kind,
        string issuedBy,
        int ttlHours,
        string verificationMethod,
        string reason,
        DateTimeOffset now) {
        RevokeOpenCredentials(accountName, now);
        var issue = new CredentialIssue(
            Guid.NewGuid(),
            accountName,
            kind,
            issuedBy,
            now,
            now.AddHours(Math.Max(1, ttlHours)),
            "",
            "",
            "",
            verificationMethod,
            reason);
        CredentialIssues.Add(issue);
        return issue;
    }

    public CredentialIssue? LatestOpenCredential(string accountName) =>
        CredentialIssues
            .Where(ci => string.Equals(ci.AccountId, accountName, StringComparison.OrdinalIgnoreCase)
                && string.IsNullOrEmpty(ci.ActivatedAt)
                && string.IsNullOrEmpty(ci.RevokedAt))
            .OrderByDescending(ci => ci.IssuedAt)
            .FirstOrDefault();

    public bool IsActiveCredentialExpired(string accountName, DateTimeOffset now) {
        var open = LatestOpenCredential(accountName);
        return open != null && open.ExpiresAt <= now;
    }

    public void MarkCredentialActivated(string accountName, DateTimeOffset now) {
        var iso = now.ToString("O", CultureInfo.InvariantCulture);
        for (int i = 0; i < CredentialIssues.Count; i++) {
            var ci = CredentialIssues[i];
            if (string.Equals(ci.AccountId, accountName, StringComparison.OrdinalIgnoreCase)
                && string.IsNullOrEmpty(ci.ActivatedAt)
                && string.IsNullOrEmpty(ci.RevokedAt)) {
                CredentialIssues[i] = ci with { ActivatedAt = iso };
            }
        }
    }

    public void RevokeOpenCredentials(string accountName, DateTimeOffset now) {
        var iso = now.ToString("O", CultureInfo.InvariantCulture);
        for (int i = 0; i < CredentialIssues.Count; i++) {
            var ci = CredentialIssues[i];
            if (string.Equals(ci.AccountId, accountName, StringComparison.OrdinalIgnoreCase)
                && string.IsNullOrEmpty(ci.ActivatedAt)
                && string.IsNullOrEmpty(ci.RevokedAt)) {
                CredentialIssues[i] = ci with { RevokedAt = iso };
            }
        }
    }

    public object? FormatCredentialStatusForView(Account u, DateTimeOffset now) {
        var latest = CredentialIssues
            .Where(ci => string.Equals(ci.AccountId, u.Name, StringComparison.OrdinalIgnoreCase))
            .OrderByDescending(ci => ci.IssuedAt)
            .FirstOrDefault();
        if (latest == null) return null;
        bool open = string.IsNullOrEmpty(latest.ActivatedAt) && string.IsNullOrEmpty(latest.RevokedAt);
        return new {
            id = latest.Id,
            kind = latest.Kind,
            issuedBy = latest.IssuedBy,
            issuedAt = latest.IssuedAt,
            expiresAt = latest.ExpiresAt,
            exportedAt = latest.ExportedAt,
            activatedAt = latest.ActivatedAt,
            revokedAt = latest.RevokedAt,
            expired = u.MustChangePassword == 1 && open && latest.ExpiresAt <= now
        };
    }

    // C3: 多端可枚举设备会话管理
    public UserSession CreateSessionRecord(Account u, string deviceLabel, string ip, DateTimeOffset now, string? fixedId = null) {
        // 清理该账号已吊销或过期满 30 天的历史会话记录，避免无限膨胀
        UserSessions.RemoveAll(s =>
            string.Equals(s.AccountId, u.Name, StringComparison.OrdinalIgnoreCase)
            && ((!string.IsNullOrEmpty(s.RevokedAt) && s.LastSeenAt <= now.AddDays(-30)) || s.ExpiresAt <= now.AddDays(-30)));
        var activeForUser = UserSessions
            .Where(s => string.Equals(s.AccountId, u.Name, StringComparison.OrdinalIgnoreCase) && string.IsNullOrEmpty(s.RevokedAt) && s.ExpiresAt > now)
            .OrderBy(s => s.LastSeenAt)
            .ToList();
        if (activeForUser.Count >= 20) {
            var evictIds = activeForUser.Take(activeForUser.Count - 19).Select(x => x.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
            var iso = now.ToString("O", CultureInfo.InvariantCulture);
            for (int i = 0; i < UserSessions.Count; i++) {
                if (evictIds.Contains(UserSessions[i].Id)) UserSessions[i] = UserSessions[i] with { RevokedAt = iso };
            }
        }
        var sid = !string.IsNullOrWhiteSpace(fixedId)
            ? fixedId.Trim().ToLowerInvariant()
            : Convert.ToHexString(RandomNumberGenerator.GetBytes(16)).ToLowerInvariant();
        UserSessions.RemoveAll(s => string.Equals(s.Id, sid, StringComparison.OrdinalIgnoreCase));
        var created = new UserSession(
            sid,
            u.Name,
            string.IsNullOrWhiteSpace(deviceLabel) ? "未知终端" : deviceLabel.Trim(),
            string.IsNullOrWhiteSpace(ip) ? "unknown" : ip.Trim(),
            now,
            now,
            now.AddDays(AuthHelper.SessionDaysForRole(u.Role)),
            "");
        UserSessions.Add(created);
        UnversionedMutations++;
        return created;
    }

    public int RevokeAccountSessions(string accountName, DateTimeOffset now, string? exceptSessionId = null) {
        int count = 0;
        var iso = now.ToString("O", CultureInfo.InvariantCulture);
        for (int i = 0; i < UserSessions.Count; i++) {
            var s = UserSessions[i];
            if (!string.Equals(s.AccountId, accountName, StringComparison.OrdinalIgnoreCase)) continue;
            if (!string.IsNullOrEmpty(s.RevokedAt)) continue;
            if (!string.IsNullOrEmpty(exceptSessionId) && string.Equals(s.Id, exceptSessionId, StringComparison.OrdinalIgnoreCase)) continue;
            UserSessions[i] = s with { RevokedAt = iso };
            count++;
        }
        if (count > 0) UnversionedMutations++;
        return count;
    }

    public bool RevokeSingleSession(string accountName, string sessionId, DateTimeOffset now) {
        var idx = UserSessions.FindIndex(s =>
            string.Equals(s.Id, sessionId, StringComparison.OrdinalIgnoreCase)
            && string.Equals(s.AccountId, accountName, StringComparison.OrdinalIgnoreCase));
        if (idx < 0) return false;
        if (!string.IsNullOrEmpty(UserSessions[idx].RevokedAt)) return true;
        UserSessions[idx] = UserSessions[idx] with { RevokedAt = now.ToString("O", CultureInfo.InvariantCulture) };
        UnversionedMutations++;
        return true;
    }

    public object[] FormatActiveSessionsForView(string accountName, string? currentSid, DateTimeOffset now) =>
        UserSessions
            .Where(s => string.Equals(s.AccountId, accountName, StringComparison.OrdinalIgnoreCase)
                && string.IsNullOrEmpty(s.RevokedAt)
                && s.ExpiresAt > now)
            .OrderByDescending(s => !string.IsNullOrEmpty(currentSid) && string.Equals(s.Id, currentSid, StringComparison.OrdinalIgnoreCase))
            .ThenByDescending(s => s.LastSeenAt)
            .Select(s => (object)new {
                id = s.Id,
                deviceLabel = s.DeviceLabel,
                ipAddress = s.IpAddress,
                createdAt = s.CreatedAt,
                lastSeenAt = s.LastSeenAt,
                expiresAt = s.ExpiresAt,
                isCurrent = !string.IsNullOrEmpty(currentSid) && string.Equals(s.Id, currentSid, StringComparison.OrdinalIgnoreCase)
            })
            .ToArray();

    // C1: 学号认领归属单一派生自 Users.Code（不在 StudentRosters 双写 ClaimedBy，彻底杜绝纠错/归档后数据分叉）
    public string FindAccountClaimingCode(string? code) {
        if (string.IsNullOrWhiteSpace(code)) return "";
        return Users.FirstOrDefault(u =>
            u.EffectiveStatus is not ("rejected" or "archived")
            && string.Equals(u.Code, code.Trim(), StringComparison.OrdinalIgnoreCase))?.Name ?? "";
    }

    public bool CanReviewRegistration(Account? caller, RegistrationReview rev, DateTimeOffset now) {
        if (caller == null || !caller.IsActive) return false;
        if (HasPermission(caller, "account:review", "global", "", now)) return true;
        if (rev.IsDispute != 0 && !string.IsNullOrEmpty(rev.DisputedAccountId)) {
            var disputedOwner = FindUser(rev.DisputedAccountId);
            if (disputedOwner != null && !CanManageTargetAccount(caller, disputedOwner, "account:review", now)) {
                return false;
            }
        }
        return !string.IsNullOrEmpty(rev.DeclaredClassId)
            && HasPermission(caller, "account:review", "class", rev.DeclaredClassId, now);
    }

    public void NotifyRegistrationReviewers(Account pendingUser, RegistrationReview rev, SchoolClass declaredCls, DateTimeOffset now) {
        var disputeTag = rev.IsDispute != 0 ? $"（学号 {rev.DeclaredCode} 已存在占用冲突申诉）" : "";
        var title = rev.IsDispute != 0 ? "学生注册学号冲突待核验" : "新学生自助注册待核验";
        var body = $"申请人「{pendingUser.RealName}（账号 {pendingUser.Name}）」申报学号 {rev.DeclaredCode}、班级 {declaredCls.Name}{disputeTag}，请前往工作台核验审批。";

        var deptTier = Users.Where(u =>
            u.IsActive
            && u.Role != "admin"
            && CanReviewRegistration(u, rev, now)).ToList();
        var targets = deptTier.Count > 0 && rev.IsDispute == 0
            ? deptTier
            : Users.Where(u => u.IsActive && HasPermission(u, "account:review", "global", "", now)).ToList();
        foreach (var reviewer in targets) {
            TryNotifyUser(reviewer.Name, "system", title, body, "workbench", pendingUser.Name);
        }
        if (!string.IsNullOrEmpty(declaredCls.HeadTeacherId)) {
            var ht = FindUser(declaredCls.HeadTeacherId);
            if (ht != null && ht.IsActive) {
                TryNotifyUser(ht.Name, "system", "本班新生注册待核验提醒",
                    $"学生「{pendingUser.RealName}（申报学号 {rev.DeclaredCode}）」申请加入您负责的班级 {declaredCls.Name}{disputeTag}，管理员核验时可能与您确认。",
                    "timetable", declaredCls.Id);
            }
        }
    }

    // C7: 改名同步与资料纠错审核范围（班主任可确认本班学生改名，院系管理员可审本院，系统管理员审全校）
    public void ApplyUserRealNameProjection(string accountName, string nextRealName) {
        for (int k = 0; k < Courses.Count; k++) {
            if (string.Equals(Courses[k].TeacherId, accountName, StringComparison.OrdinalIgnoreCase)) {
                Courses[k] = Courses[k] with { Teacher = nextRealName };
            }
        }
        for (int k = 0; k < Announcements.Count; k++) {
            if (string.Equals(Announcements[k].AuthorId, accountName, StringComparison.OrdinalIgnoreCase)) {
                Announcements[k] = Announcements[k] with { Author = nextRealName };
            }
        }
    }

    public bool CanReviewProfileChange(Account? caller, Account target, DateTimeOffset now) {
        if (caller == null || !caller.IsActive) return false;
        if (HasPermission(caller, "account:review", "global", "", now) || HasPermission(caller, "account:manage", "global", "", now)) return true;
        if (target.Role == "student" && !string.IsNullOrEmpty(target.ClassId) && IsHeadTeacherOf(caller, target.ClassId)) return true;
        return CanManageTargetAccount(caller, target, "account:review", now)
            || CanManageTargetAccount(caller, target, "account:manage", now);
    }

    public void ApproveOrRejectRegistration(
        string targetName,
        bool approve,
        string? overrideClassId,
        string? overrideCode,
        string reason,
        Account caller,
        DateTimeOffset now) {
        var uIdx = Users.FindIndex(u => string.Equals(u.Name, targetName, StringComparison.OrdinalIgnoreCase));
        Store.Check(uIdx >= 0, $"待审核账号不存在：{targetName}");
        var cur = Users[uIdx];
        Store.Check(cur.EffectiveStatus == "pending", $"账号「{cur.Name}」当前状态为 {cur.EffectiveStatus}，无需重复审核");
        var rIdx = RegistrationReviews.FindIndex(r => string.Equals(r.AccountId, cur.Name, StringComparison.OrdinalIgnoreCase));
        var rev = rIdx >= 0
            ? RegistrationReviews[rIdx]
            : new RegistrationReview(cur.Name, cur.Code, cur.ClassId, "self", 0, "", "pending", "", "", "", now);
        Store.Permit(CanReviewRegistration(caller, rev, now), "无权跨院系审核该学生注册申请");

        if (!approve) {
            Users[uIdx] = cur with {
                Code = "",
                ClassId = "",
                Status = "rejected",
                DisableReason = reason,
                DisabledAt = now.ToString("O", CultureInfo.InvariantCulture),
                SessionVersion = cur.SessionVersion + 1
            };
            RevokeAccountSessions(cur.Name, now);
            var rejectedRev = rev with {
                Status = "rejected",
                ReviewedBy = caller.Name,
                ReviewedAt = now.ToString("O", CultureInfo.InvariantCulture),
                ReviewReason = reason
            };
            if (rIdx >= 0) RegistrationReviews[rIdx] = rejectedRev;
            else RegistrationReviews.Add(rejectedRev);
            RecordAudit(caller.Name, caller.Role, "user.register_reject", "user", cur.Name,
                $"驳回学生注册申请「{cur.RealName}({cur.Name})」（申报学号 {rev.DeclaredCode}，原因：{(string.IsNullOrEmpty(reason) ? "身份核验未通过" : reason)}）");
            return;
        }

        var finalCode = !string.IsNullOrWhiteSpace(overrideCode) ? overrideCode.Trim() : rev.DeclaredCode.Trim();
        Store.Check(finalCode.Length is >= 2 and <= 64, "核验通过的学生账号必须具备有效学号");
        var conflictOwner = Users.FirstOrDefault(u =>
            !string.Equals(u.Name, cur.Name, StringComparison.OrdinalIgnoreCase)
            && string.Equals(u.Code, finalCode, StringComparison.OrdinalIgnoreCase));
        if (conflictOwner != null) {
            throw new ConflictDataException($"学号「{finalCode}」当前仍被账号「{conflictOwner.RealName}（{conflictOwner.Name}）」占用；请先核实并对原账号做资料纠错或归档，或驳回本次申请");
        }
        var rawCid = !string.IsNullOrWhiteSpace(overrideClassId) ? overrideClassId.Trim() : rev.DeclaredClassId.Trim();
        var cls = ResolveClassStrict(rawCid);
        Store.Check(cls.Active == 1, $"目标班级已停用：{cls.Name}");
        if (!HasPermission(caller, "account:review", "global", "", now)) {
            Store.Permit(HasPermission(caller, "account:review", "class", cls.Id, now), "无权将注册学生核准至非本院系班级");
        }

        var activated = cur with {
            Code = finalCode,
            ClassId = cls.Id,
            Status = "active",
            DisableReason = "",
            DisabledAt = "",
            SessionVersion = cur.SessionVersion + 1
        };
        Users[uIdx] = activated;
        ClearStaffDepartments(activated.Name);
        SyncPresetPermissionGrants(activated, now);
        var approvedRev = rev with {
            DeclaredCode = finalCode,
            DeclaredClassId = cls.Id,
            Status = "approved",
            ReviewedBy = caller.Name,
            ReviewedAt = now.ToString("O", CultureInfo.InvariantCulture),
            ReviewReason = reason
        };
        if (rIdx >= 0) RegistrationReviews[rIdx] = approvedRev;
        else RegistrationReviews.Add(approvedRev);

        var classCourseCount = Courses.Count(x => string.Equals(x.ClassId, cls.Id, StringComparison.OrdinalIgnoreCase));
        TryNotifyUser(activated.Name, "system", "注册身份核验已通过",
            $"您的学生账号已通过核验并绑定 {cls.Name}（学号 {finalCode}），系统已自动分发本班 {classCourseCount} 门课程至个人周课表。",
            "timetable", cls.Id);
        RecordAudit(caller.Name, caller.Role, "user.register_approve", "user", activated.Name,
            $"核准开通学生注册申请「{activated.RealName}({activated.Name})」（学号 {finalCode}，班级 {cls.Name}）");
    }

    public void ExecuteAccountStatusChange(string target, string nextStatus, string reason, string actor, string actorRole, DateTimeOffset now, bool singleAdminSelfConfirmed) {
        var idx = Users.FindIndex(u => string.Equals(u.Name, target, StringComparison.OrdinalIgnoreCase));
        Store.Check(idx >= 0, $"账号不存在：{target}");
        var cur = Users[idx];
        var prevStatus = cur.EffectiveStatus;
        var normalizedRole = cur.Role == "disabled"
            ? (Courses.Any(cr => string.Equals(cr.TeacherId, cur.Name, StringComparison.OrdinalIgnoreCase)) ? "teacher" : "student")
            : cur.Role;
        var prefix = singleAdminSelfConfirmed ? "[单管理员强审计自确认] " : "";

        if (nextStatus == "archived") {
            Store.Check(prevStatus != "archived", "该账号已处于归档注销状态");
            if (normalizedRole == "admin" && cur.IsActive) {
                Store.Check(
                    Users.Any(u => u.Role == "admin" && u.IsActive && !string.Equals(u.Name, cur.Name, StringComparison.OrdinalIgnoreCase)),
                    "系统至少需保留一名启用中的系统管理员，无法归档注销最后一名管理员");
            }
            var oldRealName = cur.RealName;
            var oldCode = cur.Code;
            var (deadSalt, deadHash) = Account.ComputePasswordHash(Store.GenerateStrongPassword());
            Users[idx] = cur with {
                Role = normalizedRole,
                RealName = "已归档用户",
                Code = "",
                ClassId = "",
                Phone = "",
                Salt = deadSalt,
                Hash = deadHash,
                MustChangePassword = 1,
                Permissions = "",
                Status = "archived",
                DisableReason = string.IsNullOrEmpty(reason) ? "账号归档注销（个人信息已匿名化）" : reason,
                DisabledAt = now.ToString("O", CultureInfo.InvariantCulture),
                SessionVersion = cur.SessionVersion + 1
            };
            ReleaseDisabledUser(cur.Name, now);
            RevokeAccountSessions(cur.Name, now);
            RevokeOpenCredentials(cur.Name, now);
            ClearStaffDepartments(cur.Name);
            PermissionGrants.RemoveAll(g => string.Equals(g.AccountId, cur.Name, StringComparison.OrdinalIgnoreCase));
            ProfileChangeRequests.RemoveAll(pr => string.Equals(pr.AccountId, cur.Name, StringComparison.OrdinalIgnoreCase) && pr.Status == "pending");
            var releasedHeadClasses = new List<string>();
            for (int k = 0; k < Classes.Count; k++) {
                if (string.Equals(Classes[k].HeadTeacherId, cur.Name, StringComparison.OrdinalIgnoreCase)) {
                    releasedHeadClasses.Add(Classes[k].Name);
                    Classes[k] = Classes[k] with { HeadTeacherId = "" };
                }
            }
            for (int k = 0; k < Announcements.Count; k++) {
                var ann = Announcements[k];
                if (string.Equals(ann.AuthorId, cur.Name, StringComparison.OrdinalIgnoreCase)) {
                    Announcements[k] = ann with { Author = "已归档用户（已注销）", AuthorId = "" };
                }
            }
            for (int k = 0; k < Courses.Count; k++) {
                if (string.Equals(Courses[k].TeacherId, cur.Name, StringComparison.OrdinalIgnoreCase)) {
                    Courses[k] = Courses[k] with { Teacher = "已归档教师" };
                }
            }
            if (releasedHeadClasses.Count > 0) {
                TryNotifyRole("admin", "system", "归档教师班主任职务待重新指派",
                    $"账号「{cur.Name}」已归档注销，原负责班级（{string.Join("、", releasedHeadClasses)}）班主任已置空，请及时重新指派。", "timetable", cur.Name, excludeUser: actor);
            }
            RecordAudit(actor, actorRole, "user.archive", "user", cur.Name,
                $"{prefix}归档注销账号「{cur.Name}」（原角色 {normalizedRole}，原姓名快照「{oldRealName}」，原学工号「{oldCode}」已释放并完成个人信息匿名化，历史业务记录完整保留）",
                $"{{\"status\":\"{prevStatus}\",\"realName\":\"{oldRealName}\",\"code\":\"{oldCode}\"}}",
                "{\"status\":\"archived\",\"realName\":\"已归档用户\",\"code\":\"\"}");
        } else if (nextStatus == "disabled") {
            if (normalizedRole == "admin") {
                Store.Check(
                    Users.Any(u => u.Role == "admin" && u.IsActive && !string.Equals(u.Name, cur.Name, StringComparison.OrdinalIgnoreCase)),
                    "系统至少需保留一名启用中的系统管理员，无法停用最后一名管理员");
            }
            if (prevStatus == "disabled" && cur.DisableReason == reason && cur.Role == normalizedRole) {
                NoOp = true;
                return;
            }
            if (cur.IsActive) {
                TryNotifyUser(cur.Name, "system", "校园账号已被停用",
                    $"您的账号已由管理员设为停用状态（{FormatPublicDisableCategory(reason)}），如有疑问请联系管理员。", "profile", cur.Name);
            }
            Users[idx] = cur with {
                Role = normalizedRole,
                Status = "disabled",
                DisableReason = reason,
                DisabledAt = now.ToString("O", CultureInfo.InvariantCulture),
                SessionVersion = cur.SessionVersion + 1
            };
            ReleaseDisabledUser(cur.Name, now);
            RevokeAccountSessions(cur.Name, now);
            var headClasses = Classes.Where(cl => string.Equals(cl.HeadTeacherId, cur.Name, StringComparison.OrdinalIgnoreCase)).ToList();
            if (headClasses.Count > 0) {
                var classNames = string.Join("、", headClasses.Select(cl => cl.Name));
                TryNotifyRole("admin", "system", "停用教师存在待交接班主任班级",
                    $"已停用教师「{cur.RealName}({cur.Name})」，其仍关联班主任班级：{classNames}，请及时前往班级管理完成班主任交接。", "timetable", cur.Name, excludeUser: actor);
            }
            RecordAudit(actor, actorRole, "user.status_disable", "user", cur.Name,
                $"{prefix}停用账号「{cur.RealName}({cur.Name})」（保留角色 {normalizedRole}、班级 {cur.ClassId}、院系与授权不变；原因：{reason}）",
                $"{{\"status\":\"{prevStatus}\"}}", "{\"status\":\"disabled\"}");
        } else {
            Store.Check(prevStatus != "archived", "已归档注销的账号个人信息已匿名化，不可直接恢复启用");
            if (prevStatus == "active" && cur.Role == normalizedRole) {
                NoOp = true;
                return;
            }
            if (normalizedRole == "student") {
                Store.Check(
                    !string.IsNullOrEmpty(cur.ClassId) && Classes.Any(cl => string.Equals(cl.Id, cur.ClassId, StringComparison.OrdinalIgnoreCase)),
                    "该学生账号尚未绑定有效班级，请先在角色与班级设置中指定班级后再启用");
            }
            Users[idx] = cur with {
                Role = normalizedRole,
                Status = "active",
                DisableReason = "",
                DisabledAt = "",
                SessionVersion = cur.SessionVersion + 1
            };
            TryNotifyUser(cur.Name, "system", "校园账号已恢复启用", "管理员已恢复启用您的校园账号，原有角色、班级与权限保持不变。", "timetable", cur.Name);
            RecordAudit(actor, actorRole, "user.status_enable", "user", cur.Name,
                $"{prefix}恢复启用账号「{cur.RealName}({cur.Name})」（原角色 {normalizedRole}、班级 {cur.ClassId} 原样恢复）",
                $"{{\"status\":\"{prevStatus}\"}}", "{\"status\":\"active\"}");
        }
    }

    public (string NextClassId, string[] TargetDepts) ValidateRoleAndDepartmentTarget(
        Account caller,
        bool isGlobal,
        string permission,
        Account cur,
        string nextRole,
        string? rawClassId,
        string[]? rawDeptIds,
        DateTimeOffset now) {
        Store.Check(
            nextRole == "admin" || Users.Any(u => u.Role == "admin" && u.IsActive && !string.Equals(u.Name, cur.Name, StringComparison.OrdinalIgnoreCase)),
            "系统至少需保留一名启用中的管理员");

        if (cur.Role == "teacher" && nextRole != "teacher") {
            var taught = Courses.Count(x => string.Equals(x.TeacherId, cur.Name, StringComparison.OrdinalIgnoreCase));
            Store.Check(taught == 0, $"无法变更角色：教师「{cur.RealName}({cur.Name})」名下仍有 {taught} 门课程，请先改派任课教师或调整课表");
            var htClasses = Classes.Where(cl => string.Equals(cl.HeadTeacherId, cur.Name, StringComparison.OrdinalIgnoreCase)).ToList();
            Store.Check(htClasses.Count == 0, $"无法变更角色：教师「{cur.RealName}({cur.Name})」仍担任班级（{string.Join("、", htClasses.Select(cl => cl.Name))}）的班主任，请先解除或交接任命");
        }

        if (nextRole == "student" && rawDeptIds is { Length: > 0 }) {
            throw new InvalidDataException("学生所属院系由所在班级自动派生，请通过调整班级修改院系");
        }

        string nextClassId = "";
        if (nextRole == "student") {
            var requestedCid = !string.IsNullOrWhiteSpace(rawClassId) ? rawClassId.Trim()
                : cur.Role == "student" ? cur.ClassId : "";
            var cls = ResolveClassStrict(requestedCid);
            Store.Check(cls != null && cls.Active == 1, "变更为学生角色时必须绑定有效的所属班级");
            if (!isGlobal) {
                Store.Permit(HasPermission(caller, permission, "class", cls!.Id, now), "无权将学生调整至非本院系班级");
            }
            nextClassId = cls!.Id;
        }

        string[] targetDepts = [];
        if (nextRole != "student" && rawDeptIds != null) {
            targetDepts = ResolveAssignableDepartmentIdsStrict(rawDeptIds);
            if (!isGlobal) {
                Store.Permit(targetDepts.Length > 0 && targetDepts.All(d => HasPermission(caller, permission, "department", d, now)),
                    "院系管理员仅可为教职工分配本院系范围");
            }
        }
        return (nextClassId, targetDepts);
    }

    public string[] ExecuteRoleAndDepartmentChange(
        string targetName,
        string nextRole,
        string nextClassId,
        string[]? explicitDeptIds,
        bool clearManualGrants,
        string actor,
        string actorRole,
        DateTimeOffset now,
        bool singleAdminSelfConfirmed) {
        var i = Users.FindIndex(u => string.Equals(u.Name, targetName, StringComparison.OrdinalIgnoreCase));
        Store.Check(i >= 0, "账号不存在");
        var cur = Users[i];

        bool deptsChanged = false;
        if (nextRole == "student") {
            deptsChanged = ClearStaffDepartments(cur.Name);
        } else if (explicitDeptIds != null) {
            deptsChanged = SetStaffDepartments(cur.Name, explicitDeptIds);
        }

        bool manualCleared = false;
        if (clearManualGrants) {
            manualCleared = PermissionGrants.RemoveAll(g =>
                string.Equals(g.AccountId, cur.Name, StringComparison.OrdinalIgnoreCase)
                && !string.Equals(g.Source, "preset", StringComparison.OrdinalIgnoreCase)) > 0;
        }

        bool roleChanged = !string.Equals(cur.Role, nextRole, StringComparison.OrdinalIgnoreCase);
        if (!roleChanged && string.Equals(cur.ClassId, nextClassId, StringComparison.OrdinalIgnoreCase) && !deptsChanged && !manualCleared) {
            NoOp = true;
            return [];
        }

        var oldClassId = cur.ClassId;
        var updated = cur with {
            Role = nextRole,
            ClassId = nextClassId,
            Permissions = "",
            SessionVersion = (roleChanged || deptsChanged || manualCleared) ? cur.SessionVersion + 1 : cur.SessionVersion
        };
        Users[i] = updated;
        SyncPresetPermissionGrants(updated, now);

        if (nextRole == "student" && !string.Equals(oldClassId, nextClassId, StringComparison.OrdinalIgnoreCase)) {
            NotifyStudentClassTransfer(updated, oldClassId, nextClassId);
        }

        var retainedManual = PermissionGrants
            .Where(g => string.Equals(g.AccountId, updated.Name, StringComparison.OrdinalIgnoreCase)
                && !string.Equals(g.Source, "preset", StringComparison.OrdinalIgnoreCase))
            .Select(g => $"{(g.Deny != 0 ? "DENY:" : "")}{g.Permission}@{g.ScopeType}({g.ScopeId})")
            .ToArray();

        var prefix = singleAdminSelfConfirmed ? "[单管理员强审计自确认] " : "";
        RecordAudit(actor, actorRole, "user.role_change", "user", updated.Name,
            $"{prefix}更新账户「{updated.Name}」角色/归属：{cur.Role} -> {nextRole}，classId={nextClassId}，保留自定义授权={retainedManual.Length}项",
            $"{{\"role\":\"{cur.Role}\",\"classId\":\"{oldClassId}\"}}",
            $"{{\"role\":\"{nextRole}\",\"classId\":\"{nextClassId}\"}}");
        return retainedManual;
    }

    public GrantChangeInput[]? ValidateAndNormalizeGrantInputs(
        Account caller,
        bool isGlobalCaller,
        Account target,
        string nextRole,
        GrantChangeInput[]? rawGrants,
        string? legacyCsvPermissions,
        string? fallbackReason,
        DateTimeOffset now) {
        if (rawGrants == null && legacyCsvPermissions == null) return null;

        var existingManual = PermissionGrants
            .Where(g => string.Equals(g.AccountId, target.Name, StringComparison.OrdinalIgnoreCase)
                && !string.Equals(g.Source, "preset", StringComparison.OrdinalIgnoreCase))
            .ToList();

        List<GrantChangeInput> inputs;
        if (rawGrants != null) {
            inputs = rawGrants.ToList();
        } else {
            // 兼容旧扁平逗号串入参：自动转换为当前操作者作用域下的结构化手动授权行，绝不再写入 Users.Permissions
            var tokens = (legacyCsvPermissions ?? "")
                .Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                .Select(x => x.ToLowerInvariant())
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToArray();
            inputs = [];
            var (_, callerDepts) = VisibleDepartmentIds(caller, "permission:grant", now);
            foreach (var tok in tokens) {
                Store.Check(PermissionRegistryByKey.TryGetValue(tok, out var pDef), $"无效权限标识：{tok}");
                if (isGlobalCaller || !pDef!.AllowedScopes.Contains("department")) {
                    inputs.Add(new GrantChangeInput(tok, "global", "", "", false, string.IsNullOrWhiteSpace(fallbackReason) ? "管理员自定义授权" : fallbackReason));
                } else {
                    foreach (var d in callerDepts) {
                        inputs.Add(new GrantChangeInput(tok, "department", d, "", false, string.IsNullOrWhiteSpace(fallbackReason) ? "院系管理员委派授权" : fallbackReason));
                    }
                }
            }
        }

        var normalized = new List<GrantChangeInput>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var item in inputs) {
            var perm = (item.Permission ?? "").Trim().ToLowerInvariant();
            Store.Check(PermissionRegistryByKey.TryGetValue(perm, out var def), $"无效权限标识：{perm}");
            if (def!.AdminOnly && nextRole != "admin" && item.Deny != true) {
                throw new ForbiddenAccessException($"权限「{def.Label}（{perm}）」为系统管理员专属全局权限，不可下放给非系统管理员");
            }
            var st = string.IsNullOrWhiteSpace(item.ScopeType) ? "global" : item.ScopeType.Trim().ToLowerInvariant();
            var canonicalScope = def.AllowedScopes.FirstOrDefault(s => string.Equals(s, st, StringComparison.OrdinalIgnoreCase));
            Store.Check(canonicalScope != null, $"权限「{perm}」不支持范围类型「{st}」（支持：{string.Join("/", def.AllowedScopes)}）");

            string sid = "";
            switch (canonicalScope) {
                case "global":
                    sid = "";
                    break;
                case "department":
                    sid = ResolveAssignableDepartmentStrict(item.ScopeId).Id;
                    break;
                case "class":
                    var cls = ResolveClassStrict(item.ScopeId);
                    Store.Check(cls.Active == 1, $"目标班级已停用：{cls.Name}");
                    sid = cls.Id;
                    break;
                case "building":
                    var bid = (item.ScopeId ?? "").Trim();
                    var bld = Buildings.FirstOrDefault(b => string.Equals(b.Id, bid, StringComparison.OrdinalIgnoreCase));
                    Store.Check(bld != null, $"目标建筑不存在：{bid}");
                    sid = bld!.Id;
                    break;
                case "repairCategory":
                    Store.Text(item.ScopeId, max: 32, label: "维修工种分类范围");
                    sid = item.ScopeId!.Trim();
                    break;
            }

            // C8 / C10: 委派子集原则——操作者只能授予或禁用自身权限范围覆盖内的权限
            if (caller.Role != "admin") {
                Store.Permit(HasPermission(caller, perm, canonicalScope!, sid, now),
                    $"无权授予或变更超出自身授权范围的权限：{perm} @ {canonicalScope}({sid})");
            }

            string expIso = "";
            if (!string.IsNullOrWhiteSpace(item.ExpiresAt)) {
                Store.Check(TryParseGrantExpiry(item.ExpiresAt, out var expDt), "权限到期时间格式无效，请使用 yyyy-MM-dd HH:mm");
                var prevSame = existingManual.FirstOrDefault(g =>
                    string.Equals(g.Permission, perm, StringComparison.OrdinalIgnoreCase)
                    && string.Equals(g.ScopeType, canonicalScope, StringComparison.OrdinalIgnoreCase)
                    && string.Equals(g.ScopeId, sid, StringComparison.OrdinalIgnoreCase));
                if (prevSame == null || prevSame.ExpiresAt != item.ExpiresAt.Trim()) {
                    Store.Check(expDt > now, "临时授权到期时间必须晚于当前时间");
                }
                expIso = expDt.ToString("O", CultureInfo.InvariantCulture);
            }

            bool isDeny = item.Deny == true;
            var prevMatch = existingManual.FirstOrDefault(g =>
                string.Equals(g.Permission, perm, StringComparison.OrdinalIgnoreCase)
                && string.Equals(g.ScopeType, canonicalScope, StringComparison.OrdinalIgnoreCase)
                && string.Equals(g.ScopeId, sid, StringComparison.OrdinalIgnoreCase)
                && (g.Deny != 0) == isDeny);
            var reason = !string.IsNullOrWhiteSpace(item.Reason) ? item.Reason.Trim()
                : !string.IsNullOrWhiteSpace(fallbackReason) ? fallbackReason.Trim()
                : (prevMatch?.Reason ?? "");
            if (prevMatch == null && rawGrants != null) {
                Store.Check(reason.Length is >= 2 and <= 300, $"新增手动授权或禁用预设「{perm}」须填写 2 至 300 字原因说明");
            } else {
                if (reason.Length == 0) reason = isDeny ? "管理员禁用角色预设权限" : "管理员手动授权";
                Store.Check(reason.Length <= 300, "授权原因不能超过 300 字");
            }

            var dedupKey = $"{perm}|{canonicalScope}|{sid}";
            if (!seen.Add(dedupKey)) {
                throw new InvalidDataException($"同一权限与同一作用范围存在重复配置项：{perm} @ {canonicalScope}({sid})");
            }
            normalized.Add(new GrantChangeInput(perm, canonicalScope, sid, expIso, isDeny, reason));
        }
        return normalized.ToArray();
    }

    public (Account Updated, string[] RetainedManual) ExecuteUserPermissionsUpdate(
        string targetName,
        string nextRole,
        string nextClassId,
        string[]? explicitDeptIds,
        GrantChangeInput[]? normalizedGrants,
        bool hasGrantChanges,
        bool clearManualGrants,
        string actor,
        string actorRole,
        string reason,
        DateTimeOffset now,
        bool singleAdminSelfConfirmed) {
        var idx = Users.FindIndex(u => string.Equals(u.Name, targetName, StringComparison.OrdinalIgnoreCase));
        Store.Check(idx >= 0, $"账号不存在：{targetName}");
        var cur = Users[idx];
        var caller = FindUser(actor);
        bool isGlobalActor = caller == null || caller.Role == "admin" || HasPermission(caller, "permission:grant", "global", "", now);

        var beforeSummary = string.Join(",", EffectivePermissionSummary(cur, now));
        bool deptsChanged = false;
        if (nextRole == "student") {
            deptsChanged = ClearStaffDepartments(cur.Name);
        } else if (explicitDeptIds != null) {
            deptsChanged = SetStaffDepartments(cur.Name, explicitDeptIds);
        }

        var oldCid = cur.ClassId;
        var updated = cur with {
            Role = nextRole,
            ClassId = nextClassId,
            Permissions = ""
        };
        Users[idx] = updated;
        SyncPresetPermissionGrants(updated, now);

        bool grantsMutated = false;
        if (clearManualGrants) {
            grantsMutated |= PermissionGrants.RemoveAll(g =>
                string.Equals(g.AccountId, cur.Name, StringComparison.OrdinalIgnoreCase)
                && !string.Equals(g.Source, "preset", StringComparison.OrdinalIgnoreCase)) > 0;
        }

        if (hasGrantChanges && normalizedGrants != null) {
            var oldManual = PermissionGrants
                .Where(g => string.Equals(g.AccountId, cur.Name, StringComparison.OrdinalIgnoreCase)
                    && !string.Equals(g.Source, "preset", StringComparison.OrdinalIgnoreCase))
                .ToList();

            // 非全局委派人仅替换自己有权覆盖范围内的手动授权行，不误删其他院系管理员授予的平行行
            var keptOutOfScope = isGlobalActor || caller == null
                ? new List<PermissionGrant>()
                : oldManual.Where(g => !HasPermission(caller, g.Permission, g.ScopeType, g.ScopeId, now)).ToList();

            var presetSet = PermissionGrants
                .Where(g => string.Equals(g.AccountId, cur.Name, StringComparison.OrdinalIgnoreCase)
                    && string.Equals(g.Source, "preset", StringComparison.OrdinalIgnoreCase)
                    && g.Deny == 0)
                .Select(g => $"{g.Permission}|{g.ScopeType}|{g.ScopeId}".ToLowerInvariant())
                .ToHashSet(StringComparer.OrdinalIgnoreCase);

            var rebuiltManual = new List<PermissionGrant>(keptOutOfScope);
            foreach (var ng in normalizedGrants) {
                var perm = ng.Permission.Trim().ToLowerInvariant();
                var st = ng.ScopeType ?? "global";
                var sid = ng.ScopeId ?? "";
                bool isDeny = ng.Deny == true;
                // 若与当前角色预设完全同范围且无到期时间、非 Deny，则无需叠加冗余 manual 行（保证单一真源）
                if (!isDeny && string.IsNullOrEmpty(ng.ExpiresAt) && presetSet.Contains($"{perm}|{st}|{sid}".ToLowerInvariant())) {
                    continue;
                }
                var prev = oldManual.FirstOrDefault(g =>
                    string.Equals(g.Permission, perm, StringComparison.OrdinalIgnoreCase)
                    && string.Equals(g.ScopeType, st, StringComparison.OrdinalIgnoreCase)
                    && string.Equals(g.ScopeId, sid, StringComparison.OrdinalIgnoreCase)
                    && (g.Deny != 0) == isDeny);
                var kindTag = isDeny ? "deny" : "manual";
                var gid = $"{kindTag}:{cur.Name.Trim().ToLowerInvariant()}:{perm}:{st}:{(string.IsNullOrEmpty(sid) ? "all" : sid.ToLowerInvariant())}";
                rebuiltManual.Add(new PermissionGrant(
                    gid,
                    cur.Name,
                    perm,
                    st,
                    sid,
                    ng.ExpiresAt ?? "",
                    isDeny ? 1 : 0,
                    "manual",
                    prev != null && prev.ExpiresAt == (ng.ExpiresAt ?? "") ? prev.GrantedBy : actor,
                    ng.Reason ?? reason,
                    prev?.Created ?? now));
            }

            static string GrantSig(PermissionGrant g) => $"{g.Id}|{g.ExpiresAt}|{g.Deny}|{g.Reason}";
            bool sameManual = oldManual.Select(GrantSig).OrderBy(x => x, StringComparer.Ordinal)
                .SequenceEqual(rebuiltManual.Select(GrantSig).OrderBy(x => x, StringComparer.Ordinal));
            if (!sameManual) {
                PermissionGrants.RemoveAll(g =>
                    string.Equals(g.AccountId, cur.Name, StringComparison.OrdinalIgnoreCase)
                    && !string.Equals(g.Source, "preset", StringComparison.OrdinalIgnoreCase));
                PermissionGrants.AddRange(rebuiltManual);
                grantsMutated = true;
            }
        }

        bool roleChanged = !string.Equals(cur.Role, nextRole, StringComparison.OrdinalIgnoreCase);
        bool classChanged = !string.Equals(oldCid, nextClassId, StringComparison.OrdinalIgnoreCase);
        if (!roleChanged && !deptsChanged && !grantsMutated && !classChanged) {
            NoOp = true;
            return (updated, []);
        }

        if (roleChanged || deptsChanged || grantsMutated) {
            updated = updated with { SessionVersion = cur.SessionVersion + 1 };
            Users[idx] = updated;
        }
        if (nextRole == "student" && classChanged) {
            NotifyStudentClassTransfer(updated, oldCid, nextClassId);
        }
        if (grantsMutated || roleChanged) {
            TryNotifyUser(updated.Name, "system", "账号角色或权限范围已更新",
                $"管理员已更新您的角色或权限范围（当前角色：{updated.Role}），相关功能菜单与数据范围已即时同步。", "profile", updated.Name);
        }

        var afterSummary = string.Join(",", EffectivePermissionSummary(updated, now));
        var retainedManual = PermissionGrants
            .Where(g => string.Equals(g.AccountId, updated.Name, StringComparison.OrdinalIgnoreCase)
                && !string.Equals(g.Source, "preset", StringComparison.OrdinalIgnoreCase))
            .Select(g => $"{(g.Deny != 0 ? "DENY:" : "")}{g.Permission}@{g.ScopeType}({g.ScopeId})")
            .ToArray();

        var prefix = singleAdminSelfConfirmed ? "[单管理员强审计自确认] " : "";
        RecordAudit(
            actor, actorRole, "user.permissions", "user", updated.Name,
            $"{prefix}更新账户「{updated.Name}」角色/授权：role={nextRole}, effective=[{afterSummary}], manualCount={retainedManual.Length}{(string.IsNullOrEmpty(reason) ? "" : $"，原因：{reason}")}",
            $"{{\"role\":\"{cur.Role}\",\"effective\":\"{beforeSummary}\"}}",
            $"{{\"role\":\"{nextRole}\",\"effective\":\"{afterSummary}\"}}");
        return (updated, retainedManual);
    }

    public object ExecuteConfirmedPendingAdminAction(PendingAdminAction pa, Account confirmer, string note, DateTimeOffset now) {
        var dualActor = $"{pa.RequestedBy}+{confirmer.Name}";
        switch (pa.ActionKind) {
            case "user.create_admin": {
                var p = JsonSerializer.Deserialize<PendingCreateAdminPayload>(pa.PayloadJson)
                    ?? throw new InvalidDataException("待确认管理员建号载荷无效");
                Store.Check(FindUser(p.Name) == null, $"账号名称已被占用：{p.Name}");
                Store.Check(!Users.Any(u => string.Equals(u.Code, p.Code, StringComparison.OrdinalIgnoreCase)), $"工号已被占用：{p.Code}");
                var acc = new Account(p.Name, "admin", p.RealName, p.Code, "", p.Phone, p.Salt, p.Hash, 1, 1, "", "active", "", "");
                Users.Add(acc);
                SyncPresetPermissionGrants(acc, now);
                IssueTemporaryCredential(acc.Name, "initial", dualActor, InitialCredentialTtlHours, "双人复核建号", "新建系统管理员初始激活凭证", now);
                TryNotifyUser(acc.Name, "system", "系统管理员账户已双人复核开通",
                    $"管理员 {pa.RequestedBy} 发起、{confirmer.Name} 复核通过，已为您开通系统管理员账户，首次登录请修改密码。", "workbench", acc.Name);
                RecordAudit(confirmer.Name, "admin", "user.create_admin_confirmed", "user", acc.Name,
                    $"[双人复核生效 发起:{pa.RequestedBy} / 确认:{confirmer.Name}] 开通系统管理员账号「{acc.RealName}（{acc.Name}）」{(note.Length > 0 ? $"（备注：{note}）" : "")}");
                return new { ok = true, decision = "confirmed", actionKind = pa.ActionKind, name = acc.Name, message = $"双人复核通过：系统管理员「{acc.Name}」已正式开通" };
            }
            case "user.role_admin": {
                var p = JsonSerializer.Deserialize<PendingRoleAdminPayload>(pa.PayloadJson)
                    ?? throw new InvalidDataException("待确认角色变更载荷无效");
                var cur = FindUser(p.Name);
                Store.Check(cur != null, $"目标账号不存在：{p.Name}");
                _ = ValidateRoleAndDepartmentTarget(confirmer, true, "account:manage", cur!, p.NextRole, p.NextClassId, p.DepartmentIds, now);
                var retained = ExecuteRoleAndDepartmentChange(p.Name, p.NextRole, p.NextClassId, p.DepartmentIds, p.ClearManualGrants, dualActor, "admin", now, singleAdminSelfConfirmed: false);
                RecordAudit(confirmer.Name, "admin", "admin.pending_confirm", pa.ActionKind, p.Name,
                    $"[双人复核生效 发起:{pa.RequestedBy} / 确认:{confirmer.Name}] 账号「{p.Name}」角色变更为 {p.NextRole}");
                return new { ok = true, decision = "confirmed", actionKind = pa.ActionKind, name = p.Name, retainedManualGrants = retained, message = $"双人复核通过：账号「{p.Name}」角色已更新为 {p.NextRole}" };
            }
            case "user.disable_admin": {
                var p = JsonSerializer.Deserialize<PendingDisableAdminPayload>(pa.PayloadJson)
                    ?? throw new InvalidDataException("待确认停用管理员载荷无效");
                var targetSt = string.Equals(p.TargetStatus, "archived", StringComparison.OrdinalIgnoreCase) ? "archived" : "disabled";
                ExecuteAccountStatusChange(p.Name, targetSt, p.Reason, dualActor, "admin", now, singleAdminSelfConfirmed: false);
                RecordAudit(confirmer.Name, "admin", "admin.pending_confirm", pa.ActionKind, p.Name,
                    $"[双人复核生效 发起:{pa.RequestedBy} / 确认:{confirmer.Name}] {(targetSt == "archived" ? "归档注销" : "停用")}系统管理员「{p.Name}」");
                return new { ok = true, decision = "confirmed", actionKind = pa.ActionKind, name = p.Name, message = $"双人复核通过：系统管理员「{p.Name}」已{(targetSt == "archived" ? "归档注销" : "停用")}并吊销会话" };
            }
            case "user.reset_admin_password": {
                var p = JsonSerializer.Deserialize<PendingResetAdminPwdPayload>(pa.PayloadJson)
                    ?? throw new InvalidDataException("待确认重置密码载荷无效");
                var idx = Users.FindIndex(u => string.Equals(u.Name, p.Name, StringComparison.OrdinalIgnoreCase));
                Store.Check(idx >= 0 && Users[idx].IsActive, "目标管理员不存在或已停用");
                var cur = Users[idx];
                string tempPwd = "";
                string salt = p.Salt;
                string hash = p.Hash;
                if (p.Generated) {
                    tempPwd = Store.GenerateStrongPassword();
                    (salt, hash) = Account.ComputePasswordHash(tempPwd);
                }
                Users[idx] = cur with {
                    Salt = salt,
                    Hash = hash,
                    MustChangePassword = 1,
                    SessionVersion = cur.SessionVersion + 1
                };
                RevokeAccountSessions(cur.Name, now);
                var cred = IssueTemporaryCredential(cur.Name, "reset", dualActor, ResetCredentialTtlHours, p.VerificationMethod, p.Reason, now);
                TryNotifyUser(cur.Name, "system", "管理员密码已经双人复核重置",
                    $"系统管理员 {pa.RequestedBy} 发起、{confirmer.Name} 复核确认，已重置您的登录密码并吊销旧会话。", "profile", cur.Name);
                RecordAudit(confirmer.Name, "admin", "user.reset_admin_password_confirmed", "user", cur.Name,
                    $"[双人复核生效 发起:{pa.RequestedBy} / 确认:{confirmer.Name}] 重置系统管理员「{cur.Name}」密码（核验：{p.VerificationMethod}，凭证有效期至 {cred.ExpiresAt:yyyy-MM-dd HH:mm}）");
                return new {
                    ok = true,
                    decision = "confirmed",
                    actionKind = pa.ActionKind,
                    name = cur.Name,
                    realName = cur.RealName,
                    temporaryPassword = tempPwd,
                    credentialExpiresAt = cred.ExpiresAt.ToString("O", CultureInfo.InvariantCulture),
                    mustChangePassword = true,
                    message = p.Generated
                        ? $"双人复核通过：已重置管理员「{cur.Name}」密码，请安全交付本次生成的一次性临时密码（24 小时内有效）"
                        : $"双人复核通过：已按发起时指定的密码重置管理员「{cur.Name}」（24 小时内激活有效）"
                };
            }
            case "user.physical_delete": {
                var p = JsonSerializer.Deserialize<PendingPhysicalDeletePayload>(pa.PayloadJson)
                    ?? throw new InvalidDataException("待确认物理删除载荷无效");
                ExecutePhysicalUserDelete(p.Name, dualActor, singleAdminSelfConfirmed: false);
                return new { ok = true, decision = "confirmed", actionKind = pa.ActionKind, name = p.Name, message = $"双人复核通过：账号「{p.Name}」已物理删除" };
            }
            case "user.admin_permissions": {
                var p = JsonSerializer.Deserialize<PendingAdminPermissionsPayload>(pa.PayloadJson)
                    ?? throw new InvalidDataException("待确认管理员权限变更载荷无效");
                var cur = FindUser(p.Name);
                Store.Check(cur != null, $"目标账号不存在：{p.Name}");
                _ = ValidateRoleAndDepartmentTarget(confirmer, true, "permission:grant", cur!, p.NextRole, p.NextClassId, p.DepartmentIds, now);
                var (_, retained) = ExecuteUserPermissionsUpdate(
                    p.Name, p.NextRole, p.NextClassId, p.DepartmentIds, p.Grants,
                    hasGrantChanges: p.Grants != null, clearManualGrants: p.ClearManualGrants,
                    actor: dualActor, actorRole: "admin", reason: p.Reason, now: now, singleAdminSelfConfirmed: false);
                return new { ok = true, decision = "confirmed", actionKind = pa.ActionKind, name = p.Name, retainedManualGrants = retained, message = $"双人复核通过：管理员「{p.Name}」角色/授权变更已生效" };
            }
            default:
                throw new InvalidDataException($"未知的双人确认动作类型：{pa.ActionKind}");
        }
    }

    public int SweepExpiringPermissionGrants(DateTimeOffset now) {
        int notified = 0;
        foreach (var g in PermissionGrants.Where(x => x.Deny == 0 && !string.IsNullOrWhiteSpace(x.ExpiresAt)).ToList()) {
            if (!TryParseGrantExpiry(g.ExpiresAt, out var exp)) continue;
            if (exp <= now || exp > now.AddDays(3)) continue;
            var label = PermissionRegistryByKey.TryGetValue(g.Permission, out var def) ? def.Label : g.Permission;
            var title = $"临时权限即将到期提醒：{label}";
            var body = $"权限「{label}（{FormatScopeLabel(g.ScopeType, g.ScopeId)}）」将于 {exp:yyyy-MM-dd HH:mm} 到期自动失效，如需续期请联系管理员。";
            int before = Notifications.Count;
            TryNotifyUserOnce(g.AccountId, "system", title, body, "profile", g.Id);
            if (!string.IsNullOrWhiteSpace(g.GrantedBy) && g.GrantedBy is not ("system" or "migration")
                && !string.Equals(g.GrantedBy, g.AccountId, StringComparison.OrdinalIgnoreCase)) {
                TryNotifyUserOnce(g.GrantedBy, "system", $"您授予的临时权限即将到期：{g.AccountId}",
                    $"您授予账号 {g.AccountId} 的「{label}（{FormatScopeLabel(g.ScopeType, g.ScopeId)}）」将于 {exp:yyyy-MM-dd HH:mm} 到期。", "workbench", g.Id);
            }
            if (Notifications.Count > before) notified++;
        }
        return notified;
    }

    public object BuildStage2GovernanceSummary(DateTimeOffset now) {
        var nonAdminGlobalHolders = PermissionGrants
            .Where(g => g.Deny == 0
                && string.Equals(g.ScopeType, "global", StringComparison.OrdinalIgnoreCase)
                && !IsGrantExpired(g, now))
            .Select(g => (Grant: g, User: FindUser(g.AccountId)))
            .Where(x => x.User != null && x.User.Role != "admin")
            .GroupBy(x => x.User!.Name, StringComparer.OrdinalIgnoreCase)
            .Select(grp => {
                var u = grp.First().User!;
                return new {
                    name = u.Name,
                    realName = u.RealName,
                    role = u.Role,
                    status = u.EffectiveStatus,
                    globalPermissions = grp.Select(x => x.Grant.Permission).Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(x => x).ToArray()
                };
            })
            .ToArray();

        var unassignedDeptAdmins = Users
            .Where(u => u.Role == "dept_admin" && GetAccountDepartmentIds(u).Length == 0)
            .Select(u => new { name = u.Name, realName = u.RealName, status = u.EffectiveStatus })
            .ToArray();

        var expiringGrants = PermissionGrants
            .Where(g => g.Deny == 0 && !string.IsNullOrWhiteSpace(g.ExpiresAt) && TryParseGrantExpiry(g.ExpiresAt, out var exp) && exp > now && exp <= now.AddDays(7))
            .Select(g => new { accountId = g.AccountId, permission = g.Permission, scopeLabel = FormatScopeLabel(g.ScopeType, g.ScopeId), expiresAt = g.ExpiresAt })
            .ToArray();

        return new {
            activeAdminCount = ActiveAdminCount,
            dualAdminEnforced = ActiveAdminCount >= 2,
            totalGrantRows = PermissionGrants.Count,
            denyGrantCount = PermissionGrants.Count(g => g.Deny != 0),
            nonAdminGlobalHolderCount = nonAdminGlobalHolders.Length,
            nonAdminGlobalHolders,
            unassignedDeptAdminCount = unassignedDeptAdmins.Length,
            unassignedDeptAdmins,
            expiringGrants,
            pendingAdminActionCount = PendingAdminActions.Count(p => p.Status == "pending" && p.ExpiresAt > now),
            paritySummary = GetMeta("migration.stage2ParitySummary") ?? "已核对一致"
        };
    }

    public static bool HasPermission(Account? u, string permission) {
        if (u == null || !u.IsActive) return false;
        if (u.Role == "admin") return true;
        return LegacyEffectivePermissions(u).Contains(permission, StringComparer.OrdinalIgnoreCase);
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

    // 管理员与全局 analytics:read 可看全校班级人数；院系级 analytics:read / evac:run 看本院班级人数；其余教师拿本人授课或班主任班级人数
    public static Dictionary<string, int> ClassSizesFor(State s, Account? u) {
        var sizes = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        if (u == null || !u.IsActive) return sizes;
        var now = CampusClock.Now;
        bool full = u.Role == "admin" || s.HasPermission(u, "analytics:read", "global", "", now);
        if (!full
            && !s.HasPermission(u, "analytics:read", "any", "", now)
            && !s.HasPermission(u, "evac:run", "any", "", now)
            && !s.Classes.Any(cl => s.IsHeadTeacherOf(u, cl.Id))
            && !(u.Role == "teacher" && s.Courses.Any(cr => string.Equals(cr.TeacherId, u.Name, StringComparison.OrdinalIgnoreCase)))) {
            return sizes;
        }
        var allowed = full
            ? null
            : s.Courses
                .Where(x => string.Equals(x.TeacherId, u.Name, StringComparison.OrdinalIgnoreCase) && !string.IsNullOrEmpty(x.ClassId))
                .Select(x => x.ClassId)
                .Concat(s.Classes.Where(cl =>
                    s.IsHeadTeacherOf(u, cl.Id)
                    || s.HasPermission(u, "analytics:read", "class", cl.Id, now)
                    || s.HasPermission(u, "evac:run", "class", cl.Id, now)).Select(cl => cl.Id))
                .ToHashSet(StringComparer.OrdinalIgnoreCase);
        foreach (var g in s.Users
            .Where(x => x.Role == "student" && x.IsActive && !string.IsNullOrEmpty(x.ClassId))
            .GroupBy(x => x.ClassId, StringComparer.OrdinalIgnoreCase)) {
            if (allowed == null || allowed.Contains(g.Key)) sizes[g.Key] = g.Count();
        }
        return sizes;
    }

    // C18: 分层审计保留策略——高危安全与管理审计独立高额保留(5000)，避免被普通 AI 查询冲掉
    public const int MaxSecurityAuditLogs = 5000;
    public const int MaxBusinessAuditLogs = 3000;
    public const int MaxAiAuditLogs = 1500;
    public const int MaxAuditLogs = 6500;
    public const int MaxAiQueryRatePerMin = 120;

    public static bool IsHighRiskAuditAction(string action) =>
        action.StartsWith("user.", StringComparison.OrdinalIgnoreCase)
        || action.StartsWith("role.", StringComparison.OrdinalIgnoreCase)
        || action.StartsWith("permission.", StringComparison.OrdinalIgnoreCase)
        || action.StartsWith("backup.", StringComparison.OrdinalIgnoreCase)
        || action.StartsWith("apikey.", StringComparison.OrdinalIgnoreCase)
        || action.StartsWith("semester.", StringComparison.OrdinalIgnoreCase)
        || action.StartsWith("admin.pending", StringComparison.OrdinalIgnoreCase)
        || action.StartsWith("migration.", StringComparison.OrdinalIgnoreCase)
        || action.StartsWith("config.", StringComparison.OrdinalIgnoreCase)
        || action.StartsWith("department.", StringComparison.OrdinalIgnoreCase);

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
        if (action.StartsWith("ai.query", StringComparison.OrdinalIgnoreCase)) {
            var aiRows = AuditLogs.Where(x => x.Action.StartsWith("ai.query", StringComparison.OrdinalIgnoreCase)).OrderByDescending(x => x.Created).ToList();
            if (aiRows.Count > MaxAiAuditLogs) {
                var evictAi = aiRows.Skip(MaxAiAuditLogs).Select(x => x.Id).ToHashSet();
                AuditLogs.RemoveAll(x => evictAi.Contains(x.Id));
            }
        }
        if (AuditLogs.Count > MaxAuditLogs) {
            var bizRows = AuditLogs.Where(x => !x.Action.StartsWith("ai.query", StringComparison.OrdinalIgnoreCase) && !IsHighRiskAuditAction(x.Action)).OrderByDescending(x => x.Created).ToList();
            if (bizRows.Count > MaxBusinessAuditLogs) {
                var evictBiz = bizRows.Skip(MaxBusinessAuditLogs).Select(x => x.Id).ToHashSet();
                AuditLogs.RemoveAll(x => evictBiz.Contains(x.Id));
            }
            var secRows = AuditLogs.Where(x => IsHighRiskAuditAction(x.Action)).OrderByDescending(x => x.Created).ToList();
            if (secRows.Count > MaxSecurityAuditLogs) {
                var evictSec = secRows.Skip(MaxSecurityAuditLogs).Select(x => x.Id).ToHashSet();
                AuditLogs.RemoveAll(x => evictSec.Contains(x.Id));
            }
        }
    }

    // T-AI1 / T-AI2 / A13: Strictly sanitized, immutable read-only projection for ReadOnlyKnowledgeService.
    // NEVER projects Salt, Hash, Phone, SessionVersion, ApiKeys, PhotoData, or out-of-scope Booking Purpose/Owner PII.
    public CampusReadOnlySnapshot ToReadOnlySnapshot(Account? caller, DateTimeOffset now) {
        bool signed = caller != null && caller.IsActive;
        bool hasGlobalBookingView = signed && HasPermission(caller, "booking:approve", "global", "", now);
        bool canReadRepairs = signed && HasPermission(caller, "repair:manage", "any", "", now);
        string userGrade = signed && !string.IsNullOrEmpty(caller!.ClassId)
            ? (Classes.FirstOrDefault(cl => string.Equals(cl.Id, caller.ClassId, StringComparison.OrdinalIgnoreCase))?.Grade ?? "")
            : "";

        var roBuildings = Buildings.Select(b => new RoBuilding(b.Id, b.Name, b.Kind, b.Floors, b.X, b.Z)).ToList();
        var roRooms = Rooms.Select(r => new RoRoom(r.Id, r.Building, r.Floor, r.Name, r.Capacity, r.Kind, r.Equipment, EffectiveRoomBookingMode(r))).ToList();
        var roClasses = Classes.Select(c => new RoClass(c.Id, c.Name, c.Grade, ClassDepartmentName(c))).ToList();
        var teacherAccounts = Users.Where(x => x.Role == "teacher").ToList();
        // C22: 未登录访客不下发教师清单或课程教师姓名，防止通过公开快照重构教师个人课表
        var roTeachers = signed
            ? teacherAccounts
                .Select(x => new RoTeacher(x.Name, string.IsNullOrWhiteSpace(x.RealName) ? x.Name : x.RealName, ""))
                .ToList()
            : new List<RoTeacher>();
        var roCourses = Courses
            .Select(c => new RoCourse(c.Id, c.Room, c.Day, c.Start, c.End, c.Name, c.ClassId, signed ? c.TeacherId : "", signed ? c.Teacher : "", c.StartWeek, c.EndWeek, c.WeekType))
            .ToList();
        var roBookings = signed
            ? Bookings
                .Where(b => CanViewBookingDetail(caller, b, now) || IsBookingOccupying(b, now))
                .Select(b => {
                    bool detailAllowed = CanViewBookingDetail(caller, b, now);
                    return new RoBooking(
                        b.Id, b.Room, b.Date, b.Start, b.End,
                        detailAllowed ? b.Purpose : "已预约时段",
                        detailAllowed ? b.Owner : "",
                        EffectiveBookingStatus(b, now), b.Created, Math.Max(1, b.AttendeeCount));
                })
                .ToList()
            : Bookings
                .Where(b => IsBookingOccupying(b, now))
                .Select(b => new RoBooking(b.Id, b.Room, b.Date, b.Start, b.End, "已预约时段", "", EffectiveBookingStatus(b, now), b.Created, Math.Max(1, b.AttendeeCount)))
                .ToList();
        var activeWaitlistOffers = Waitlists
            .Where(w => IsWaitlistOfferActive(w, now))
            .Select(w => new RoBooking(w.Id, w.Room, w.Date, w.Start, w.End, "候补确认占用", "", "待确认递补", w.Created, Math.Max(1, w.AttendeeCount)))
            .ToList();
        if (activeWaitlistOffers.Count > 0) roBookings.AddRange(activeWaitlistOffers);
        var roRepairs = Repairs
            .Where(r => canReadRepairs
                || (signed && string.Equals(r.Owner, caller!.Name, StringComparison.OrdinalIgnoreCase))
                || IsRepairCurrentlyOrFutureActive(r, now))
            .Select(r => new RoRepair(
                r.Id, r.Building, r.Room,
                (canReadRepairs || (signed && string.Equals(r.Owner, caller!.Name, StringComparison.OrdinalIgnoreCase))) ? r.Note : "设施维护中",
                (canReadRepairs || (signed && string.Equals(r.Owner, caller!.Name, StringComparison.OrdinalIgnoreCase))) ? r.Owner : "",
                r.Created, r.Status, r.ExpectedEnd, r.Category, r.Urgency, r.Rating,
                NormalizeImpactScope(r.ImpactScope, r.Room)))
            .ToList();
        var roAnnouncements = Announcements
            .Where(a => EffectiveAnnouncementStatus(a, now) == "published"
                && CanViewAnnouncement(signed ? caller : null, a, now))
            .Select(a => new RoAnnouncement(a.Id, a.Title, a.Body, a.Author, a.Created, a.Pinned, a.TargetScope, a.TargetValue))
            .ToList();
        var roCalendar = CalendarEvents.Select(e => new RoCalendarEvent(e.Id, e.Title, e.StartDate, e.EndDate, e.Kind)).ToList();

        return new CampusReadOnlySnapshot(
            SemesterName, SemesterStartMonday, TotalWeeks, ExamStartWeek, now,
            signed ? caller!.Name : "guest",
            signed ? caller!.Role : "guest",
            signed ? caller!.ClassId : "",
            hasGlobalBookingView,
            canReadRepairs,
            roBuildings, roRooms, roClasses, roTeachers, roCourses, roBookings, roRepairs, roAnnouncements, roCalendar,
            BookingAdvanceDays, OpenStartMinutes, OpenEndMinutes);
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

    /// H1 + A5: 房间预约容量模式唯一规范化口径（Rooms.BookingMode 为持久化真源，未迁移内存样本按 Kind 推导）。
    public static string NormalizeRoomBookingMode(string? mode, string kind, bool isBookable) {
        if (!isBookable) return "";
        var m = (mode ?? "").Trim().ToLowerInvariant();
        if (m is "seat" or "exclusive") return m;
        return kind is "图书馆" or "自习室" ? "seat" : "exclusive";
    }

    public string EffectiveRoomBookingMode(Room r) =>
        NormalizeRoomBookingMode(r.BookingMode, r.Kind, IsBookableRoom(r));

    /// A21: 考试周仅收归「独占型教学教室（教室/多媒体教室/研讨室）」作考场；按座预约的图书馆与全部自习室保持开放！
    public bool IsExamReservedRoom(Room r) =>
        IsBookableRoom(r) && EffectiveRoomBookingMode(r) == "exclusive" && IsTeachingRoom(r);

    /// A26: 剥离系统自动拼接的周期/候补后缀，防止「再次预约」反复叠加后缀污染用途文案。
    public static string StripBookingSystemSuffix(string? raw) {
        var text = (raw ?? "").Trim();
        if (text.Length == 0) return "";
        while (true) {
            var next = System.Text.RegularExpressions.Regex.Replace(
                text,
                @"(（(周期第\d+/\d+周|候补自动递补|候补确认递补|已改期|已补充重提)）)\s*$",
                "").Trim();
            if (next == text) return text;
            text = next;
        }
    }

    public void RecordBookingEvent(string targetKind, Guid targetId, string eventType, string fromStatus, string toStatus,
        string actor, string actorRole, string reason, DateTimeOffset now, bool isOverride = false) {
        BookingEvents.Add(new BookingEvent(
            Guid.NewGuid(),
            targetKind,
            targetId.ToString(),
            eventType,
            fromStatus ?? "",
            toStatus ?? "",
            actor,
            actorRole ?? "",
            (reason ?? "").Length > 480 ? reason![..480] : (reason ?? ""),
            isOverride ? 1 : 0,
            now));
        if (BookingEvents.Count > 5000) {
            BookingEvents.RemoveRange(0, BookingEvents.Count - 5000);
        }
    }

    /// 房间改动后不再开放预约：与删教室同一口径，仍有待审或已生效预约就拒绝；候补随之失效并通知候补人。
    public void RetireRoomBookability(string rid, DateTimeOffset now) {
        var bkCnt = Bookings.Count(b => b.Room == rid && IsBookingOccupying(b, now));
        Store.Check(bkCnt == 0, $"修改后 {RoomLabel(rid)} 将不再开放预约，但仍有 {bkCnt} 条待审或已生效预约，请先取消预约");
        for (int i = 0; i < Waitlists.Count; i++) {
            var w = Waitlists[i];
            if (w.Room != rid || w.Status is not ("候补中" or "待确认递补")) continue;
            var prevSt = w.Status;
            Waitlists[i] = w with { Status = "已失效", OfferedUntil = "", SkipReason = "房间已不再开放预约" };
            RecordBookingEvent("waitlist", w.Id, "retire_room", prevSt, "已失效", "system", "system", "房间调整为不开放预约", now);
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
    public string DepartmentLabel(string id) => Departments.FirstOrDefault(d => string.Equals(d.Id, id, StringComparison.OrdinalIgnoreCase))?.Name ?? id;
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

    // --- Stage 5 (§8.6 / B14-B20): 公告多目标受众合一、置顶分池与已读回执 ---
    public const int MaxGlobalPinnedAnnouncements = 5;
    public const int MaxDepartmentPinnedAnnouncements = 3;
    public const int MaxClassPinnedAnnouncements = 2;
    public const int DefaultPinDays = 7;
    public const int MaxPinDays = 30;
    public static readonly string[] NotificationCategories = ["announce", "booking", "repair", "course", "system"];
    static readonly JsonSerializerOptions AnnJsonOpts = new() { PropertyNameCaseInsensitive = true };

    public static string NormalizeAnnouncementTargetType(string? raw) {
        var s = (raw ?? "").Trim().ToLowerInvariant();
        return s switch {
            "" or "all" or "allloggedin" => "allLoggedIn",
            "public" => "public",
            "department" => "department",
            "grade" => "grade",
            "class" => "class",
            "role" => "role",
            _ => ""
        };
    }

    public static string SerializeAnnouncementTargets(IReadOnlyList<AnnouncementTarget> targets) =>
        JsonSerializer.Serialize(targets, new JsonSerializerOptions { PropertyNamingPolicy = JsonNamingPolicy.CamelCase });

    public static IReadOnlyList<AnnouncementTarget> EffectiveAnnouncementTargets(Announcement ann) {
        if (!string.IsNullOrWhiteSpace(ann.TargetsJson)) {
            try {
                var parsed = JsonSerializer.Deserialize<List<AnnouncementTarget>>(ann.TargetsJson, AnnJsonOpts);
                if (parsed != null && parsed.Count > 0) {
                    var normalized = new List<AnnouncementTarget>(parsed.Count);
                    foreach (var t in parsed) {
                        var kind = NormalizeAnnouncementTargetType(t.TargetType);
                        if (string.IsNullOrEmpty(kind)) continue;
                        var ids = kind is "public" or "allLoggedIn"
                            ? Array.Empty<string>()
                            : (t.TargetIds ?? []).Where(x => !string.IsNullOrWhiteSpace(x)).Select(x => x.Trim()).Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
                        normalized.Add(new AnnouncementTarget(kind, ids));
                    }
                    if (normalized.Count > 0) return normalized;
                }
            } catch { /* fall back to legacy columns */ }
        }
        var legacyKind = NormalizeAnnouncementTargetType(ann.TargetScope);
        if (string.IsNullOrEmpty(legacyKind)) return [];
        var legacyIds = legacyKind is "public" or "allLoggedIn" || string.IsNullOrWhiteSpace(ann.TargetValue)
            ? Array.Empty<string>()
            : [ann.TargetValue.Trim()];
        return [new AnnouncementTarget(legacyKind, legacyIds)];
    }

    public static string DefaultPinScopeForTargets(IReadOnlyList<AnnouncementTarget> targets) {
        if (targets.Count == 1) {
            var t = targets[0];
            if (t.TargetType == "department" && t.TargetIds.Length == 1) return $"department:{t.TargetIds[0]}";
            if (t.TargetType == "class" && t.TargetIds.Length == 1) return $"class:{t.TargetIds[0]}";
        }
        return "global";
    }

    public static int PinPoolLimit(string? pinScope) {
        var ps = (pinScope ?? "global").Trim().ToLowerInvariant();
        if (ps.StartsWith("class:")) return MaxClassPinnedAnnouncements;
        if (ps.StartsWith("department:")) return MaxDepartmentPinnedAnnouncements;
        return MaxGlobalPinnedAnnouncements;
    }

    public static (string ScopeType, string ScopeId) ParsePinScope(string? pinScope) {
        var ps = (pinScope ?? "global").Trim();
        var idx = ps.IndexOf(':');
        if (idx <= 0) return ("global", "");
        var kind = ps[..idx].Trim().ToLowerInvariant();
        var id = ps[(idx + 1)..].Trim();
        return kind is "department" or "class" && id.Length > 0 ? (kind, id) : ("global", "");
    }

    public string EffectiveAnnouncementStatus(Announcement a, DateTimeOffset now) {
        var st = (a.Status ?? "").Trim().ToLowerInvariant();
        if (st is "draft" or "offline" or "deleted") return st;
        if (CampusClock.TryParseExpectedEnd(a.PublishAt, out var pubDt) && pubDt > now) return "scheduled";
        if (CampusClock.TryParseExpectedEnd(a.ExpiresAt, out var expDt) && expDt <= now) return "offline";
        return "published";
    }

    public static string AnnouncementScheduleStatus(Announcement a, DateTimeOffset now) {
        var st = (a.Status ?? "").Trim().ToLowerInvariant();
        if (st == "draft") return "草稿";
        if (st is "offline" or "deleted") return "已下架";
        if (CampusClock.TryParseExpectedEnd(a.PublishAt, out var pubDt) && pubDt > now) return "待发布";
        if (CampusClock.TryParseExpectedEnd(a.ExpiresAt, out var expDt) && expDt <= now) return "已下架";
        return "已发布";
    }

    /// §8.6 唯一受众目标匹配规则（供 CanViewAnnouncement 与 ResolveAnnouncementAudience 共用，禁止两套口径）。
    public bool MatchesAnnouncementTargets(Account? account, IReadOnlyList<AnnouncementTarget> targets, DateTimeOffset? nowOverride = null) {
        if (targets.Count == 0) return false;
        bool hasPublic = targets.Any(t => string.Equals(t.TargetType, "public", StringComparison.OrdinalIgnoreCase));
        if (account == null) return hasPublic;
        if (!account.IsActive) return hasPublic;
        if (hasPublic) return true;

        foreach (var t in targets) {
            var kind = NormalizeAnnouncementTargetType(t.TargetType);
            switch (kind) {
                case "allLoggedIn":
                    return true;
                case "role":
                    if (t.TargetIds.Any(r => string.Equals(r, account.Role, StringComparison.OrdinalIgnoreCase))) return true;
                    break;
                case "class":
                    if (account.Role == "student" && !string.IsNullOrEmpty(account.ClassId)
                        && t.TargetIds.Any(cid => string.Equals(cid, account.ClassId, StringComparison.OrdinalIgnoreCase))) {
                        return true;
                    }
                    if (t.TargetIds.Any(cid => IsHeadTeacherOf(account, cid))) return true;
                    break;
                case "grade": {
                    if (t.TargetIds.Length == 0) break;
                    if (account.Role == "student" && !string.IsNullOrEmpty(account.ClassId)) {
                        var cls = Classes.FirstOrDefault(c => c.Active == 1 && string.Equals(c.Id, account.ClassId, StringComparison.OrdinalIgnoreCase));
                        if (cls != null && t.TargetIds.Any(g => string.Equals(g, cls.Grade, StringComparison.OrdinalIgnoreCase))) return true;
                    }
                    if (Classes.Any(c => c.Active == 1
                        && t.TargetIds.Any(g => string.Equals(g, c.Grade, StringComparison.OrdinalIgnoreCase))
                        && IsHeadTeacherOf(account, c.Id))) {
                        return true;
                    }
                    break;
                }
                case "department": {
                    if (t.TargetIds.Length == 0) break;
                    var myDepts = GetAccountDepartmentIds(account);
                    if (myDepts.Any(d => t.TargetIds.Contains(d, StringComparer.OrdinalIgnoreCase))) return true;
                    if (Classes.Any(c => c.Active == 1
                        && t.TargetIds.Contains(c.DepartmentId, StringComparer.OrdinalIgnoreCase)
                        && IsHeadTeacherOf(account, c.Id))) {
                        return true;
                    }
                    break;
                }
            }
        }
        return false;
    }

    /// §8.6 唯一公告可见性判定：删除「非学生一律可见」旧逻辑，未登录仅看 public，无关教职工/维修员/观察员一律拦截。
    public bool CanViewAnnouncement(Account? account, Announcement ann, DateTimeOffset? nowOverride = null) {
        var now = nowOverride ?? CampusClock.Now;
        var status = EffectiveAnnouncementStatus(ann, now);
        if (status == "deleted") return false;
        if (account != null && account.IsActive) {
            if (account.Role == "admin") return true;
            if (!string.IsNullOrEmpty(ann.AuthorId) && string.Equals(ann.AuthorId, account.Name, StringComparison.OrdinalIgnoreCase)) return true;
            if (CanManageExistingAnnouncementScope(account, ann, now)) return true;
        }
        if (status != "published") return false;
        return MatchesAnnouncementTargets(account, EffectiveAnnouncementTargets(ann), now);
    }

    /// §8.6 唯一受众集合解析：与 CanViewAnnouncement 共用 MatchesAnnouncementTargets，确保预览人数 == 受众快照 == 实际发送人数。
    public List<Account> ResolveAnnouncementAudience(IReadOnlyList<AnnouncementTarget> targets, string? excludeAccountId = null, DateTimeOffset? nowOverride = null) {
        var now = nowOverride ?? CampusClock.Now;
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var result = new List<Account>();
        foreach (var u in Users) {
            if (!u.IsActive) continue;
            if (!string.IsNullOrEmpty(excludeAccountId) && string.Equals(u.Name, excludeAccountId, StringComparison.OrdinalIgnoreCase)) continue;
            if (!MatchesAnnouncementTargets(u, targets, now)) continue;
            if (seen.Add(u.Name)) result.Add(u);
        }
        return result;
    }

    public AnnouncementAudiencePreview PreviewAnnouncementAudience(IReadOnlyList<AnnouncementTarget> targets, string? authorId, DateTimeOffset now) {
        var recipients = ResolveAnnouncementAudience(targets, excludeAccountId: authorId, nowOverride: now);
        var headTeacherIds = Classes
            .Where(c => c.Active == 1 && !string.IsNullOrEmpty(c.HeadTeacherId))
            .Select(c => c.HeadTeacherId)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        int students = recipients.Count(u => u.Role == "student");
        int headTeachers = recipients.Count(u => u.Role != "student" && headTeacherIds.Contains(u.Name));
        int staff = recipients.Count - students - headTeachers;
        var author = FindUser(authorId);
        bool excludedAuthor = author != null && author.IsActive && MatchesAnnouncementTargets(author, targets, now);

        var zeroTargets = new List<string>();
        foreach (var t in targets) {
            var kind = NormalizeAnnouncementTargetType(t.TargetType);
            if (kind == "public") continue; // 公开访客公告允许向未登录访客展示
            if (kind == "allLoggedIn") {
                if (ResolveAnnouncementAudience([t], excludeAccountId: null, nowOverride: now).Count == 0) {
                    zeroTargets.Add("全校登录师生");
                }
                continue;
            }
            foreach (var id in t.TargetIds) {
                var single = new AnnouncementTarget(kind, [id]);
                if (ResolveAnnouncementAudience([single], excludeAccountId: null, nowOverride: now).Count == 0) {
                    var label = kind switch {
                        "department" => $"院系:{DepartmentLabel(id)}",
                        "class" => $"班级:{ClassLabel(id)}",
                        "grade" => $"年级:{id}级",
                        "role" => $"角色:{id}",
                        _ => $"{kind}:{id}"
                    };
                    zeroTargets.Add(label);
                }
            }
        }
        string warning = "";
        if (targets.Any(t => string.Equals(t.TargetType, "public", StringComparison.OrdinalIgnoreCase))) {
            warning = "包含公开访客目标：未登录用户也可直接浏览此公告，请确认不含校内敏感信息。";
        } else if (recipients.Count is > 0 and <= 2) {
            warning = $"预计通知受众仅 {recipients.Count} 人，请确认目标范围是否选择准确。";
        }
        return new AnnouncementAudiencePreview(recipients.Count, students, headTeachers, staff, excludedAuthor, zeroTargets.ToArray(), warning);
    }

    public int CountActivePinsInPool(string pinScope, DateTimeOffset now, Guid? excludeAnnId = null) {
        var normPool = string.IsNullOrWhiteSpace(pinScope) ? "global" : pinScope.Trim();
        return Announcements.Count(a =>
            (!excludeAnnId.HasValue || a.Id != excludeAnnId.Value)
            && a.Pinned == 1
            && EffectiveAnnouncementStatus(a, now) is "published" or "scheduled"
            && string.Equals(string.IsNullOrWhiteSpace(a.PinScope) ? "global" : a.PinScope, normPool, StringComparison.OrdinalIgnoreCase));
    }

    public int NotifyAnnouncement(Announcement ann, DateTimeOffset? nowOverride = null) {
        var now = nowOverride ?? CampusClock.Now;
        var targets = EffectiveAnnouncementTargets(ann);
        var recipients = ResolveAnnouncementAudience(targets, excludeAccountId: ann.AuthorId, nowOverride: now);
        var aidStr = ann.Id.ToString();

        // 写入发布时受众快照（单源持久化，不重复写）
        var existingAud = AnnouncementAudiences
            .Where(x => string.Equals(x.AnnouncementId, aidStr, StringComparison.OrdinalIgnoreCase))
            .Select(x => x.AccountId)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        foreach (var u in recipients) {
            if (existingAud.Add(u.Name)) {
                AnnouncementAudiences.Add(new AnnouncementAudience($"{aidStr}:{u.Name.ToLowerInvariant()}", aidStr, u.Name, now));
            }
        }
        var idx = Announcements.FindIndex(a => a.Id == ann.Id);
        if (idx >= 0) {
            Announcements[idx] = Announcements[idx] with {
                AudienceCount = existingAud.Count,
                NotifiedAt = string.IsNullOrEmpty(Announcements[idx].NotifiedAt) ? now.ToString("O", CultureInfo.InvariantCulture) : Announcements[idx].NotifiedAt
            };
        }

        var prefix = ann.Pinned == 1 ? "【重要置顶】" : "校园公告：";
        var summary = ann.Body.Length > 120 ? ann.Body[..120] + "…" : ann.Body;
        var priority = ann.Pinned == 1 || ann.RequireConfirm == 1 ? "critical" : "normal";
        int sent = 0;
        foreach (var u in recipients) {
            var created = Notify(
                u.Name,
                "announce",
                $"{prefix}{ann.Title}",
                summary,
                "announcements",
                aidStr,
                refType: "announcement",
                refId: aidStr,
                dedupKey: $"ann-pub:{aidStr}:{u.Name.ToLowerInvariant()}",
                isTodo: ann.RequireConfirm == 1,
                priority: priority,
                actorId: ann.AuthorId,
                nowOverride: now);
            if (created != null) sent++;
        }
        return sent;
    }

    /// B19: 编辑公告通知——3 参调用保持仅补发新增受众兼容；业务接口传入 notifyExisting=true + changeNote 时同步通知原受众并附变更说明。
    public void NotifyAnnouncementEdit(Announcement old, Announcement next, DateTimeOffset now, bool notifyExisting = false, string changeNote = "", string? actorId = null) {
        if (EffectiveAnnouncementStatus(next, now) != "published") return;
        var id = next.Id.ToString();
        var nextTargets = EffectiveAnnouncementTargets(next);
        var nextRecipients = ResolveAnnouncementAudience(nextTargets, excludeAccountId: actorId ?? next.AuthorId, nowOverride: now);
        var oldNotified = Notifications
            .Where(n => n.Kind == "announce" && (n.TargetId == id || n.RefId == id))
            .Select(n => n.Recipient)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        if (EffectiveAnnouncementStatus(old, now) == "published") {
            foreach (var u in ResolveAnnouncementAudience(EffectiveAnnouncementTargets(old), excludeAccountId: old.AuthorId, nowOverride: now)) {
                oldNotified.Add(u.Name);
            }
        }

        // 更新受众快照并补齐新增受众
        var existingAud = AnnouncementAudiences
            .Where(x => string.Equals(x.AnnouncementId, id, StringComparison.OrdinalIgnoreCase))
            .Select(x => x.AccountId)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        foreach (var u in nextRecipients) {
            if (existingAud.Add(u.Name)) {
                AnnouncementAudiences.Add(new AnnouncementAudience($"{id}:{u.Name.ToLowerInvariant()}", id, u.Name, now));
            }
        }
        var idx = Announcements.FindIndex(a => a.Id == next.Id);
        if (idx >= 0) {
            Announcements[idx] = Announcements[idx] with { AudienceCount = existingAud.Count };
        }

        var prefix = next.Pinned == 1 ? "【重要置顶】" : "校园公告：";
        var summary = next.Body.Length > 120 ? next.Body[..120] + "…" : next.Body;
        var priority = next.Pinned == 1 || next.RequireConfirm == 1 ? "critical" : "normal";
        var cleanNote = (changeNote ?? "").Trim();
        var ver = Math.Max(1, next.Version);

        foreach (var u in nextRecipients) {
            bool isExistingAudience = oldNotified.Contains(u.Name);
            if (!isExistingAudience) {
                Notify(u.Name, "announce", $"{prefix}{next.Title}", summary, "announcements", id,
                    refType: "announcement", refId: id,
                    dedupKey: $"ann-pub:{id}:{u.Name.ToLowerInvariant()}",
                    isTodo: next.RequireConfirm == 1, priority: priority, actorId: actorId ?? next.AuthorId, nowOverride: now);
            } else if (notifyExisting) {
                var editBody = cleanNote.Length > 0 ? $"变更说明：{cleanNote}｜{summary}" : summary;
                Notify(u.Name, "announce", $"【公告更新】{next.Title}", editBody, "announcements", id,
                    refType: "announcement", refId: id,
                    dedupKey: $"ann-edit:{id}:v{ver}:{u.Name.ToLowerInvariant()}",
                    isTodo: next.RequireConfirm == 1, priority: priority, actorId: actorId ?? next.AuthorId, nowOverride: now);
            }
        }
    }

    /// B20: 定时公告到点重新解析受众并复核非零；显式 Status="scheduled" 的新定时公告即使停机超 1 天也不漏发，旧无状态老数据仍保持 1 天防洪保护。
    public int NotifyDueScheduledAnnouncements(DateTimeOffset now) {
        int sent = 0;
        for (int i = 0; i < Announcements.Count; i++) {
            var ann = Announcements[i];
            if (!string.IsNullOrEmpty(ann.NotifiedAt)) continue;
            if (!CampusClock.TryParseExpectedEnd(ann.PublishAt, out var pubDt) || pubDt > now) continue;
            bool isExplicitScheduled = string.Equals(ann.Status, "scheduled", StringComparison.OrdinalIgnoreCase);
            if (!isExplicitScheduled && now - pubDt > TimeSpan.FromDays(1)) continue;
            if (EffectiveAnnouncementStatus(ann, now) != "published") continue;
            var id = ann.Id.ToString();
            if (Notifications.Any(n => n.Kind == "announce" && (n.TargetId == id || n.RefId == id))) continue;

            var targets = EffectiveAnnouncementTargets(ann);
            bool hasPublic = targets.Any(t => string.Equals(t.TargetType, "public", StringComparison.OrdinalIgnoreCase));
            var audience = ResolveAnnouncementAudience(targets, excludeAccountId: ann.AuthorId, nowOverride: now);
            if (!hasPublic && audience.Count == 0 && isExplicitScheduled) {
                Announcements[i] = ann with {
                    Status = "offline",
                    Pinned = 0,
                    NotifiedAt = now.ToString("O", CultureInfo.InvariantCulture),
                    AudienceCount = 0
                };
                if (!string.IsNullOrEmpty(ann.AuthorId)) {
                    Notify(ann.AuthorId, "system", "定时公告因受众为空未发布",
                        $"您设定的定时公告《{ann.Title}》到点复核目标受众为 0 人，系统已拦截发布并转为下架状态，请调整受众后重新发布。",
                        "announcements", id, refType: "announcement", refId: id,
                        dedupKey: $"ann-sched-zero:{id}", isTodo: true, priority: "high", nowOverride: now);
                }
                sent++;
                continue;
            }

            // 到点时对应置顶池已满，按普通公告发布并通知作者
            var pinPool = string.IsNullOrWhiteSpace(ann.PinScope) ? DefaultPinScopeForTargets(targets) : ann.PinScope;
            if (ann.Pinned == 1 && CountActivePinsInPool(pinPool, now, excludeAnnId: ann.Id) >= PinPoolLimit(pinPool)) {
                ann = ann with { Pinned = 0, PinExpiresAt = "" };
                Announcements[i] = ann;
                sent++;
            }
            if (isExplicitScheduled) {
                ann = ann with { Status = "published" };
                Announcements[i] = ann;
            }
            int before = Notifications.Count;
            NotifyAnnouncement(ann, now);
            if (Notifications.Count > before) sent++;
        }
        return sent;
    }

    public int SweepExpiredAnnouncementPins(DateTimeOffset now) {
        int cleared = 0;
        for (int i = 0; i < Announcements.Count; i++) {
            var a = Announcements[i];
            if (a.Pinned != 1 || string.IsNullOrWhiteSpace(a.PinExpiresAt)) continue;
            if (CampusClock.TryParseExpectedEnd(a.PinExpiresAt, out var expDt) && expDt <= now) {
                Announcements[i] = a with { Pinned = 0, PinExpiresAt = "" };
                cleared++;
                if (!string.IsNullOrEmpty(a.AuthorId)) {
                    Notify(a.AuthorId, "announce", "公告置顶已到期自动取消",
                        $"您发布的公告《{a.Title}》置顶有效期已满，系统已自动取消置顶并转为普通展示。",
                        "announcements", a.Id.ToString(), refType: "announcement", refId: a.Id.ToString(),
                        dedupKey: $"ann-pin-exp:{a.Id}", priority: "normal", nowOverride: now);
                }
            }
        }
        return cleared;
    }

    public bool AnnouncementMatchesUserScoped(string scope, string targetValue, Account? user, string userGrade) {
        var targets = EffectiveAnnouncementTargets(new Announcement(Guid.Empty, "", "", "", default, 0, "", scope, targetValue));
        return MatchesAnnouncementTargets(user, targets);
    }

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
        int autoCancelledPending = 0;

        for (int i = 0; i < Bookings.Count; i++) {
            var b = Bookings[i];
            if (b.Date < today || !IsBookingOccupying(b, now)) continue;
            var effStatus = EffectiveBookingStatus(b, now);
            bool isPendingLike = effStatus is "待审核" or "需补充说明";
            var clash = Courses.FirstOrDefault(c => c.Room == b.Room && IsCourseActiveOnDate(c, b.Date) && c.Start < b.End && c.End > b.Start);
            if (clash != null) {
                courseBookingOverlaps++;
                if (isPendingLike) {
                    var reason = $"因学期或校历调整后与课程《{clash.Name}》冲突已自动取消";
                    Bookings[i] = b with { Status = "因校历取消", ReviewReason = reason };
                    RecordBookingEvent("booking", b.Id, "preempt_calendar", effStatus, "因校历取消", "system", "system", reason, now);
                    autoCancelledPending++;
                    UnversionedMutations++;
                    if (notifyOwners) {
                        TryNotifyUserOnce(b.Owner, "booking", "待审预约因课表校历调整已自动取消",
                            $"您申请的 {RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {FormatClock(b.Start)}-{FormatClock(b.End)}）{reason}，请另选空闲时段重新预约。",
                            "bookings", b.Id.ToString());
                    }
                    continue;
                }
                if (notifyOwners) {
                    TryNotifyUserOnce(
                        b.Owner,
                        "booking",
                        "预约与调整后的课程冲突",
                        $"您已通过的 {RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {FormatClock(b.Start)}-{FormatClock(b.End)}）与调整后的课程《{clash.Name}》（{FormatClock(clash.Start)}-{FormatClock(clash.End)}）时段重叠，请联系管理员协调或改期。",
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
            if (owner?.Role != "admin" && roomMap.TryGetValue(b.Room, out var rm) && IsExamReservedRoom(rm) && exm != null) {
                examBookingConflicts++;
                if (isPendingLike) {
                    var reason = $"因落入考试周「{exm.Title}」（教学教室统一用于考场）已自动取消";
                    Bookings[i] = b with { Status = "因校历取消", ReviewReason = reason };
                    RecordBookingEvent("booking", b.Id, "preempt_calendar", effStatus, "因校历取消", "system", "system", reason, now);
                    autoCancelledPending++;
                    UnversionedMutations++;
                    if (notifyOwners) {
                        TryNotifyUserOnce(b.Owner, "booking", $"待审预约因考试周调整已自动取消：{exm.Title}",
                            $"您申请的教学楼教室 {RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {FormatClock(b.Start)}-{FormatClock(b.End)}）{reason}，考试周期间图书馆与自习室座位仍正常开放。",
                            "bookings", b.Id.ToString());
                    }
                    continue;
                }
                if (notifyOwners) {
                    TryNotifyUserOnce(
                        b.Owner,
                        "booking",
                        $"校历考试周冲突提醒：{exm.Title}",
                        $"您已通过的教学楼教室预约 {RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {FormatClock(b.Start)}-{FormatClock(b.End)}）落入考试周「{exm.Title}」，请配合管理员协调改期或取消。",
                        "bookings",
                        b.Id.ToString());
                }
            }
        }
        // 同步清理与调整后课程或考试周冲突的候补
        for (int i = 0; i < Waitlists.Count; i++) {
            var w = Waitlists[i];
            if (w.Date < today || w.Status is not ("候补中" or "待确认递补")) continue;
            var owner = FindUser(w.Owner);
            bool courseHit = Courses.Any(c => c.Room == w.Room && IsCourseActiveOnDate(c, w.Date) && c.Start < w.End && c.End > w.Start);
            bool examHit = owner?.Role != "admin" && roomMap.TryGetValue(w.Room, out var wrm) && IsExamReservedRoom(wrm) && ExamOn(w.Date) != null;
            if (!courseHit && !examHit) continue;
            var reason = courseHit ? "校历调整后该时段已有排课" : "校历调整后该时段落入考试周考场占用";
            var prevSt = w.Status;
            Waitlists[i] = w with { Status = "已失效", OfferedUntil = "", SkipReason = reason };
            RecordBookingEvent("waitlist", w.Id, "preempt_calendar", prevSt, "已失效", "system", "system", reason, now);
            UnversionedMutations++;
            if (notifyOwners) {
                TryNotifyUserOnce(w.Owner, "booking", "候补因校历调整已失效",
                    $"您候补的 {RoomLabel(w.Room)}（{w.Date:yyyy-MM-dd} {FormatClock(w.Start)}-{FormatClock(w.End)}）因{reason}已自动失效。",
                    "bookings", w.Id.ToString());
            }
        }
        if (autoCancelledPending > 0) {
            warnings.Add($"已自动退回 {autoCancelledPending} 条与新课表/考试周冲突的待审核预约并通知申请人");
        }
        if (courseBookingOverlaps > 0) {
            warnings.Add($"检测到 {courseBookingOverlaps} 条未来有效预约与调整后的课程排期产生时段重叠，请管理员前往预约列表核查协调");
        }
        if (holidayBookingConflicts > 0) {
            warnings.Add($"检测到 {holidayBookingConflicts} 条未来有效预约落入法定停课假期区间，已提醒预约人核查确认");
        }
        if (examBookingConflicts > 0) {
            warnings.Add($"检测到 {examBookingConflicts} 条非管理员独占教学教室预约落入考试周区间，请管理员核查是否需要取消或改期");
        }
        return warnings;
    }

    // --- Stage 5 (§8.7 / B21-B25): 统一通知生成入口 Notify(...)、偏好与免打扰、去重聚合、待办自动消红点与90天清理 ---
    public NotificationPreference GetNotificationPreference(string accountId, string category) {
        var cat = (category ?? "system").Trim().ToLowerInvariant();
        if (!NotificationCategories.Contains(cat)) cat = "system";
        var existing = NotificationPreferences.FirstOrDefault(p =>
            string.Equals(p.AccountId, accountId, StringComparison.OrdinalIgnoreCase)
            && string.Equals(p.Category, cat, StringComparison.OrdinalIgnoreCase));
        return existing ?? new NotificationPreference(
            $"{accountId.ToLowerInvariant()}:{cat}",
            accountId,
            cat,
            InAppEnabled: 1,
            PushEnabled: 0,
            EmailEnabled: 0,
            QuietStart: "",
            QuietEnd: "");
    }

    public static bool TryParseClockMinute(string? hhmm, out int minutes) {
        minutes = 0;
        if (string.IsNullOrWhiteSpace(hhmm)) return false;
        var parts = hhmm.Trim().Split(':');
        if (parts.Length != 2) return false;
        if (!int.TryParse(parts[0], out var h) || !int.TryParse(parts[1], out var m)) return false;
        if (h is < 0 or > 23 || m is < 0 or > 59) return false;
        minutes = h * 60 + m;
        return true;
    }

    public static bool IsInQuietHours(NotificationPreference pref, DateTimeOffset now) {
        if (!TryParseClockMinute(pref.QuietStart, out var start) || !TryParseClockMinute(pref.QuietEnd, out var end) || start == end) {
            return false;
        }
        var local = now.ToOffset(CampusClock.ZoneOffset);
        int cur = local.Hour * 60 + local.Minute;
        return start < end ? (cur >= start && cur < end) : (cur >= start || cur < end);
    }

    /// §8.7 + B24: 评估站内落库与推送通道；critical 不可被偏好或免打扰屏蔽，免打扰内站内照常落库。
    public (bool StoreInApp, bool WouldPush, bool DelayedByQuietHours) EvaluateNotificationChannels(
        string accountId, string category, string priority, DateTimeOffset now) {
        bool isCritical = string.Equals(priority, "critical", StringComparison.OrdinalIgnoreCase);
        var pref = GetNotificationPreference(accountId, category);
        bool inQuiet = IsInQuietHours(pref, now);
        bool storeInApp = isCritical || pref.InAppEnabled != 0;
        bool wouldPush = isCritical || (pref.PushEnabled != 0 && !inQuiet);
        bool delayed = !isCritical && pref.PushEnabled != 0 && inQuiet;
        return (storeInApp, wouldPush, delayed);
    }

    /// §8.7 唯一通知生成入口：统一自通知排除、偏好与免打扰检查、去重、10分钟普通单聚合，且永不截断删除未读/未解决通知（B23）。
    public NotificationItem? Notify(
        string recipient,
        string kind,
        string title,
        string body,
        string targetPage,
        string targetId = "",
        string refType = "",
        string refId = "",
        string dedupKey = "",
        bool isTodo = false,
        string priority = "normal",
        string? actorId = null,
        DateTimeOffset? nowOverride = null,
        string aggregateBucket = "") {
        try {
            if (string.IsNullOrWhiteSpace(recipient)) return null;
            if (!string.IsNullOrEmpty(actorId) && string.Equals(recipient, actorId, StringComparison.OrdinalIgnoreCase)) return null;
            var user = FindUser(recipient);
            if (user == null || !user.IsActive) return null;
            var now = nowOverride ?? CampusClock.Now;
            var normKind = NotificationCategories.Contains(kind) ? kind : "system";
            var normPriority = string.IsNullOrWhiteSpace(priority) ? "normal" : priority.Trim().ToLowerInvariant();
            if (normPriority is not ("normal" or "high" or "critical")) normPriority = "normal";

            var (storeInApp, _, _) = EvaluateNotificationChannels(user.Name, normKind, normPriority, now);
            if (!storeInApp) return null;

            var cleanRefType = string.IsNullOrWhiteSpace(refType) ? normKind : refType.Trim().ToLowerInvariant();
            var cleanRefId = string.IsNullOrWhiteSpace(refId) ? targetId : refId.Trim();
            var cleanDedup = (dedupKey ?? "").Trim();
            if (cleanDedup.Length > 150) cleanDedup = cleanDedup[..150];

            // B25: 同一 DedupKey 未解决前不重复生成
            if (cleanDedup.Length > 0 && Notifications.Any(n =>
                string.Equals(n.Recipient, user.Name, StringComparison.OrdinalIgnoreCase)
                && string.Equals(n.DedupKey, cleanDedup, StringComparison.OrdinalIgnoreCase)
                && string.IsNullOrEmpty(n.ResolvedAt))) {
                return null;
            }

            var cleanTitle = title.Length > 280 ? title[..280] : title;
            var cleanBody = body.Length > 900 ? body[..900] : body;

            // §8.7 / §8.9 ⑤: 普通单 10 分钟窗口聚合；critical 立即单独到达
            if (!string.IsNullOrWhiteSpace(aggregateBucket) && normPriority != "critical") {
                var aggPrefix = $"agg:{aggregateBucket.Trim()}:";
                var existingIdx = Notifications.FindLastIndex(n =>
                    string.Equals(n.Recipient, user.Name, StringComparison.OrdinalIgnoreCase)
                    && n.IsRead == 0
                    && string.IsNullOrEmpty(n.ResolvedAt)
                    && n.DedupKey.StartsWith(aggPrefix, StringComparison.OrdinalIgnoreCase)
                    && now - n.Created <= TimeSpan.FromMinutes(10)
                    && now >= n.Created);
                if (existingIdx >= 0) {
                    var prev = Notifications[existingIdx];
                    int prevCnt = int.TryParse(prev.DedupKey[aggPrefix.Length..], out var parsedCnt) && parsedCnt > 0 ? parsedCnt : 1;
                    int nextCnt = prevCnt + 1;
                    var aggTitle = normKind == "repair"
                        ? $"待认领设施报修工单（10分钟内聚合 {nextCnt} 条）"
                        : normKind == "course"
                            ? $"课表批量更新汇总（10分钟内聚合 {nextCnt} 条）"
                            : $"{cleanTitle}（共 {nextCnt} 条）";
                    var aggBody = $"{prev.Body}；新增：{cleanBody}";
                    if (aggBody.Length > 900) aggBody = aggBody[..900];
                    var updated = prev with {
                        Title = aggTitle.Length > 280 ? aggTitle[..280] : aggTitle,
                        Body = aggBody,
                        DedupKey = $"{aggPrefix}{nextCnt}",
                        Created = now,
                        IsTodo = prev.IsTodo == 1 || isTodo ? 1 : 0
                    };
                    Notifications[existingIdx] = updated;
                    return updated;
                }
                cleanDedup = $"{aggPrefix}1";
            }

            var item = new NotificationItem(
                Guid.NewGuid(),
                user.Name,
                normKind,
                cleanTitle,
                cleanBody,
                targetPage,
                targetId,
                0,
                now,
                cleanRefType,
                cleanRefId,
                cleanDedup,
                isTodo ? 1 : 0,
                "",
                "",
                "",
                normPriority);
            Notifications.Add(item);
            return item;
        } catch (Exception ex) {
            Console.Error.WriteLine($"[通知异常] 生成通知失败 ({recipient}): {ex.Message}");
            return null;
        }
    }

    /// B22 / §8.7: 同事务自动消红点（待办解决、他人接单后清除其他专员待认领待办、公告下架改文案并消角标）。
    public int ResolveTodoNotifications(
        string refType,
        string refId,
        DateTimeOffset now,
        string? onlyRecipient = null,
        string? exceptRecipient = null,
        bool includeNonTodo = false,
        string? updateTitleTo = null,
        string? updateBodyTo = null) {
        if (string.IsNullOrWhiteSpace(refId)) return 0;
        var normType = (refType ?? "").Trim().ToLowerInvariant();
        var normId = refId.Trim();
        var resolvedStr = now.ToString("O", CultureInfo.InvariantCulture);
        int count = 0;
        for (int i = 0; i < Notifications.Count; i++) {
            var n = Notifications[i];
            if (!string.IsNullOrEmpty(n.ResolvedAt)) continue;
            if (!includeNonTodo && n.IsTodo == 0) continue;
            if (!string.IsNullOrEmpty(onlyRecipient) && !string.Equals(n.Recipient, onlyRecipient, StringComparison.OrdinalIgnoreCase)) continue;
            if (!string.IsNullOrEmpty(exceptRecipient) && string.Equals(n.Recipient, exceptRecipient, StringComparison.OrdinalIgnoreCase)) continue;
            bool matchId = string.Equals(n.RefId, normId, StringComparison.OrdinalIgnoreCase)
                || string.Equals(n.TargetId, normId, StringComparison.OrdinalIgnoreCase);
            if (!matchId) continue;
            bool matchType = string.IsNullOrEmpty(normType)
                || string.Equals(n.RefType, normType, StringComparison.OrdinalIgnoreCase)
                || (normType == "announcement" && n.Kind == "announce")
                || (normType is "booking" or "waitlist" && n.Kind == "booking")
                || (normType == "repair" && n.Kind == "repair");
            if (!matchType) continue;
            Notifications[i] = n with {
                ResolvedAt = resolvedStr,
                Title = updateTitleTo ?? n.Title,
                Body = updateBodyTo ?? n.Body
            };
            count++;
        }
        return count;
    }

    /// B23 / §8.9 ⑧: 取消每人100条硬上限；只清理「已读 + 已解决(或非待办) + 超90天」的历史通知，未读或未解决永不自动删除。
    public int SweepNotifications(DateTimeOffset now) {
        var cutoff = now.AddDays(-90);
        int removed = Notifications.RemoveAll(n =>
            n.IsRead == 1
            && (n.IsTodo == 0 || !string.IsNullOrEmpty(n.ResolvedAt))
            && n.Created < cutoff);
        return removed;
    }

    public static bool IsNotificationActiveUnread(
        NotificationItem n,
        IReadOnlyDictionary<Guid, Booking> bookings,
        IReadOnlyDictionary<Guid, WaitlistEntry> waitlists,
        DateTimeOffset now) =>
        n.IsRead == 0 && string.IsNullOrEmpty(n.ResolvedAt) && !NotificationExpired(n, bookings, waitlists, now);

    public static bool IsNotificationActiveTodo(
        NotificationItem n,
        IReadOnlyDictionary<Guid, Booking> bookings,
        IReadOnlyDictionary<Guid, WaitlistEntry> waitlists,
        DateTimeOffset now) =>
        n.IsTodo == 1 && string.IsNullOrEmpty(n.ResolvedAt) && !NotificationExpired(n, bookings, waitlists, now);

    /// 同一收件人、同一对象、同一标题只提醒一次（校历反复编辑时不重复打扰）。
    public void TryNotifyUserOnce(string recipient, string kind, string title, string body, string targetPage, string targetId) {
        if (Notifications.Any(n => n.TargetId == targetId && n.Title == title
            && string.Equals(n.Recipient, recipient, StringComparison.OrdinalIgnoreCase))) return;
        TryNotifyUser(recipient, kind, title, body, targetPage, targetId);
    }

    public void TryNotifyUser(string recipient, string kind, string title, string body, string targetPage, string targetId = "") {
        var refType = kind switch {
            "announce" => "announcement",
            "repair" => "repair",
            "booking" => "booking",
            "course" => "course",
            _ => "system"
        };
        Notify(recipient, kind, title, body, targetPage, targetId, refType: refType, refId: targetId);
    }

    public void TryNotifyRole(string role, string kind, string title, string body, string targetPage, string targetId = "", string? excludeUser = null) {
        foreach (var u in Users.Where(u => u.Role == role && !string.Equals(u.Name, excludeUser, StringComparison.OrdinalIgnoreCase)).ToList()) {
            TryNotifyUser(u.Name, kind, title, body, targetPage, targetId);
        }
    }

    // 管理员与被授予该权限的账号都能处理这类待办，每人只通知一次
    public void TryNotifyPermission(string permission, string kind, string title, string body, string targetPage, string targetId = "", string? excludeUser = null) {
        var now = CampusClock.Now;
        foreach (var u in Users.Where(u => HasPermission(u, permission, "any", "", now) && !string.Equals(u.Name, excludeUser, StringComparison.OrdinalIgnoreCase)).ToList()) {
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

    public static DateTimeOffset SlotTimestamp(DateOnly date, int minutes) =>
        new DateTimeOffset(date.Year, date.Month, date.Day, 0, 0, 0, CampusClock.ZoneOffset).AddMinutes(minutes);

    /// A1 + A2: 与开场距离耦合的动态待审有效期（临近开场<2h最快30分钟释放、2~24h取半程下限2h、>24h取配置上限）。
    public DateTimeOffset ComputePendingBookingDeadline(Booking b) {
        var slotStart = SlotTimestamp(b.Date, b.Start);
        var slotEnd = SlotTimestamp(b.Date, b.End);
        var dist = slotStart - b.Created;
        var maxTtl = PendingBookingTtl;
        TimeSpan ttl;
        if (dist <= TimeSpan.Zero) {
            return slotEnd;
        } else if (dist <= TimeSpan.FromHours(2)) {
            ttl = TimeSpan.FromMinutes(Math.Min(30.0, Math.Max(15.0, dist.TotalMinutes * 0.6)));
        } else if (dist <= TimeSpan.FromHours(24)) {
            ttl = TimeSpan.FromMinutes(Math.Min(maxTtl.TotalMinutes, Math.Max(120.0, dist.TotalMinutes * 0.5)));
        } else {
            ttl = maxTtl;
        }
        var deadline = b.Created.Add(ttl);
        if (dist >= TimeSpan.FromHours(1)) {
            var preStartCutoff = slotStart.AddMinutes(-15);
            if (deadline > preStartCutoff) deadline = preStartCutoff;
        }
        if (deadline > slotEnd) deadline = slotEnd;
        return deadline;
    }

    public bool IsWaitlistOfferActive(WaitlistEntry w, DateTimeOffset now) {
        if (w.Status != "待确认递补") return false;
        if (SlotPassed(w.Date, w.Start, now)) return false;
        if (TryParseGrantExpiry(w.OfferedUntil, out var until)) {
            return until > now;
        }
        return false;
    }

    public string EffectiveBookingStatus(Booking b, DateTimeOffset now) {
        if (b.Status is not ("待审核" or "需补充说明")) return b.Status;
        var today = DateOnly.FromDateTime(now.ToOffset(CampusClock.ZoneOffset).DateTime);
        var nowMin = now.ToOffset(CampusClock.ZoneOffset).Hour * 60 + now.ToOffset(CampusClock.ZoneOffset).Minute;
        if (b.Date < today || (b.Date == today && b.End <= nowMin)) {
            return "已过期";
        }
        var deadline = ComputePendingBookingDeadline(b);
        if (now > deadline) {
            return "已过期";
        }
        return b.Status;
    }

    /// 他人在重叠时段仍在候补或待确认递补：空出的时段先归候补队列，直接预约不能插队。
    public bool HasOtherQueuedWaitlist(string room, DateOnly date, int start, int end, string owner) =>
        Waitlists.Any(w => w.Status is "候补中" or "待确认递补" && w.Room == room && w.Date == date && w.Start < end && w.End > start
            && !string.Equals(w.Owner, owner, StringComparison.OrdinalIgnoreCase));

    public bool IsBookingOccupying(Booking b, DateTimeOffset now) =>
        !BookingEnded(b, now) && EffectiveBookingStatus(b, now) is "待审核" or "已通过" or "需补充说明";

    /// H3 + A4 + A5 + A8 + A21: 全系统唯一房间可用性演算引擎（供提交、改期、审批、候补、找房与只读投影统一复用）。
    public RoomAvailabilityResult EvaluateRoomAvailability(
        Room? room,
        DateOnly date,
        int start,
        int end,
        DateTimeOffset now,
        int requestedSeats = 1,
        Guid? skipBookingId = null,
        Guid? skipWaitlistId = null,
        bool enforceTimeAndHorizonRules = false,
        bool allowAdminOverride = false,
        bool enforceExamRule = false) {
        if (room == null) {
            return new(false, "", 0, 0, 0, "invalid_room", "教室不存在", false);
        }
        if (!IsBookableRoom(room)) {
            return new(false, "", room.Capacity, room.Capacity, 0, "not_bookable", "只有教学楼内的教室、自习室、研讨室和图书馆开放预约", false);
        }
        var mode = EffectiveRoomBookingMode(room);
        int reqSeats = mode == "seat" ? 1 : Math.Max(1, requestedSeats);
        if (requestedSeats < 1 || requestedSeats > room.Capacity) {
            return new(false, mode, room.Capacity, 0, room.Capacity, "capacity_exceeded",
                mode == "seat" ? "按座预约每人每次仅可预约 1 个座位" : $"预计人数须在 1 至房间容量上限 {room.Capacity} 人之间", false);
        }

        var localNow = now.ToOffset(CampusClock.ZoneOffset);
        var today = DateOnly.FromDateTime(localNow.DateTime);
        var nowMin = localNow.Hour * 60 + localNow.Minute;

        if (enforceTimeAndHorizonRules) {
            if (start < 0 || end > 1440 || start >= end) {
                return new(false, mode, room.Capacity, 0, room.Capacity, "outside_hours", "时段起止时间无效", false);
            }
            if (!allowAdminOverride) {
                if (start < OpenStartMinutes || end > OpenEndMinutes) {
                    return new(false, mode, room.Capacity, 0, room.Capacity, "outside_hours",
                        $"预约时段须在开放时间 {FormatClock(OpenStartMinutes)}-{FormatClock(OpenEndMinutes)} 内", false);
                }
                int dur = end - start;
                if (dur < MinBookingMinutes || dur > MaxBookingMinutes) {
                    return new(false, mode, room.Capacity, 0, room.Capacity, "duration_bounds",
                        $"单次预约时长须在 {MinBookingMinutes} 至 {MaxBookingMinutes} 分钟之间", false);
                }
            }
            if (date < today || (date == today && start <= nowMin)) {
                return new(false, mode, room.Capacity, 0, room.Capacity, "past_slot", "不能预约今天已开始或已过去的时段", false);
            }
            if (!allowAdminOverride) {
                var maxDate = today.AddDays(BookingAdvanceDays);
                if (date > maxDate) {
                    return new(false, mode, room.Capacity, 0, room.Capacity, "horizon",
                        $"仅支持提前预约未来 {BookingAdvanceDays} 天内的时段（最晚 {maxDate:yyyy-MM-dd}）", false);
                }
                if (Meta.Any(m => m.Key == "semester.startDate")) {
                    var semEnd = SemesterStartMonday.AddDays(TotalWeeks * 7 - 1);
                    if (today <= semEnd && date > semEnd) {
                        return new(false, mode, room.Capacity, 0, room.Capacity, "horizon",
                            $"不支持跨学期预约（当前学期截至 {semEnd:yyyy-MM-dd}）", false);
                    }
                }
                if (mode == "exclusive" && HolidayOn(date) is { } hol) {
                    return new(false, mode, room.Capacity, 0, room.Capacity, "holiday",
                        $"日期 {date:yyyy-MM-dd} 为法定停课假期「{hol.Title}」，教学教室暂不开放包场预约（图书馆/自习室仍可按座预约）", false);
                }
            }
        }

        if (enforceExamRule && !allowAdminOverride && ExamOn(date) is { } exam && IsExamReservedRoom(room)) {
            return new(false, mode, room.Capacity, room.Capacity, 0, "exam_reserved",
                $"处于考试周（{exam.Title}），独占教学教室已统一用于考场安排（图书馆与自习室座位照常开放）", false);
        }

        if (IsRoomInMaintenanceOverlap(room.Id, date, start, end, now)) {
            return new(false, mode, room.Capacity, room.Capacity, 0, "maintenance", "该时段教室处于维修维护中", true);
        }
        if (Courses.Any(c => c.Room == room.Id && IsCourseActiveOnDate(c, date) && c.Start < end && c.End > start)) {
            return new(false, mode, room.Capacity, room.Capacity, 0, "course", "该时段已被教学课表占用", false);
        }

        // Sweep-line peak concurrent occupancy over [start, end)
        var deltas = new List<(int Minute, int Delta)>();
        bool hasAnyOccupying = false;
        foreach (var b in Bookings) {
            if (b.Id == skipBookingId || b.Room != room.Id || b.Date != date) continue;
            if (b.Start >= end || b.End <= start) continue;
            if (!IsBookingOccupying(b, now)) continue;
            hasAnyOccupying = true;
            int wStart = Math.Max(start, b.Start);
            int wEnd = Math.Min(end, b.End);
            int seats = mode == "seat" ? Math.Max(1, b.AttendeeCount) : room.Capacity;
            deltas.Add((wStart, seats));
            deltas.Add((wEnd, -seats));
        }
        foreach (var w in Waitlists) {
            if (w.Id == skipWaitlistId || w.Room != room.Id || w.Date != date) continue;
            if (w.Start >= end || w.End <= start) continue;
            if (!IsWaitlistOfferActive(w, now)) continue;
            hasAnyOccupying = true;
            int wStart = Math.Max(start, w.Start);
            int wEnd = Math.Min(end, w.End);
            int seats = mode == "seat" ? Math.Max(1, w.AttendeeCount) : room.Capacity;
            deltas.Add((wStart, seats));
            deltas.Add((wEnd, -seats));
        }

        int peak = 0;
        if (mode == "exclusive") {
            peak = hasAnyOccupying ? room.Capacity : 0;
        } else if (deltas.Count > 0) {
            // Release events (-seats) before acquire events (+seats) at the exact same minute boundary
            deltas.Sort((a, b) => a.Minute != b.Minute ? a.Minute.CompareTo(b.Minute) : a.Delta.CompareTo(b.Delta));
            int cur = 0;
            foreach (var (_, delta) in deltas) {
                cur += delta;
                if (cur > peak) peak = cur;
            }
        }
        int remaining = Math.Max(0, room.Capacity - peak);

        if (mode == "exclusive") {
            if (hasAnyOccupying) {
                return new(false, mode, room.Capacity, room.Capacity, 0, "occupied", "该时段已被其他预约占用", true);
            }
            return new(true, mode, room.Capacity, 0, room.Capacity, "ok", "可包场预约", false);
        }

        if (remaining < reqSeats) {
            return new(false, mode, room.Capacity, peak, 0, "insufficient_seats",
                $"该时段 {RoomLabel(room.Id)} 座位已满（{peak}/{room.Capacity} 座已占），可加入候补队列", true);
        }
        return new(true, mode, room.Capacity, peak, remaining, "ok", $"按座可约（剩余 {remaining}/{room.Capacity} 座）", false);
    }

    public RoomAvailabilityResult EvaluateRoomAvailability(string roomId, DateOnly date, int start, int end, DateTimeOffset now,
        int requestedSeats = 1, Guid? skipBookingId = null, Guid? skipWaitlistId = null, bool enforceTimeAndHorizonRules = false, bool allowAdminOverride = false, bool enforceExamRule = false) =>
        EvaluateRoomAvailability(Rooms.FirstOrDefault(r => r.Id == roomId), date, start, end, now, requestedSeats, skipBookingId, skipWaitlistId, enforceTimeAndHorizonRules, allowAdminOverride, enforceExamRule);

    /// A7: 统计近 30 天爽约次数与冷却截止日（单一真源直接从 Bookings 聚合，不落冗余列）。
    public (int NoShowCount, DateOnly? CooldownUntil) GetUserNoShowStatus(string owner, DateTimeOffset now) {
        var today = DateOnly.FromDateTime(now.ToOffset(CampusClock.ZoneOffset).DateTime);
        var windowStart = today.AddDays(-30);
        var recent = Bookings
            .Where(b => string.Equals(b.Owner, owner, StringComparison.OrdinalIgnoreCase)
                && b.Status == "未签到爽约"
                && b.Date >= windowStart)
            .OrderByDescending(b => b.Date)
            .ToList();
        if (recent.Count < NoShowThreshold) return (recent.Count, null);
        var until = recent[0].Date.AddDays(NoShowCooldownDays);
        return (recent.Count, today < until ? until : null);
    }

    /// A3 + A7 + A9: 多维预约配额、本人跨房重叠与爽约冷却统一校验（返回 null 表示通过）。
    public string? ValidateUserBookingQuotas(
        Account user,
        IReadOnlyList<(string Room, DateOnly Date, int Start, int End, bool WillAutoApprove)> planned,
        DateTimeOffset now,
        Guid? skipBookingId = null,
        bool allowAdminOverride = false,
        bool isPeriodicSeries = false) {
        if (allowAdminOverride && user.Role == "admin") return null;

        var (noShowCount, cooldownUntil) = GetUserNoShowStatus(user.Name, now);
        if (cooldownUntil.HasValue) {
            return $"您近 30 天内有 {noShowCount} 次未签到爽约记录，预约权限已进入冷却期至 {cooldownUntil.Value:yyyy-MM-dd}，期间暂停提交新预约与候补";
        }

        var myOccupying = Bookings
            .Where(b => b.Id != skipBookingId
                && string.Equals(b.Owner, user.Name, StringComparison.OrdinalIgnoreCase)
                && IsBookingOccupying(b, now))
            .ToList();

        // 1. 待审核配额（A9：周期预约按 1 组待审单元计，避免 1 条周期预约吃满配额）
        int addingPendingUnits = planned.Any(p => !p.WillAutoApprove)
            ? (isPeriodicSeries ? 1 : planned.Count(p => !p.WillAutoApprove))
            : 0;
        if (addingPendingUnits > 0) {
            var existingPending = myOccupying.Where(b => EffectiveBookingStatus(b, now) is "待审核" or "需补充说明").ToList();
            int existingSeriesUnits = existingPending.Where(b => !string.IsNullOrEmpty(b.SeriesId)).Select(b => b.SeriesId).Distinct(StringComparer.OrdinalIgnoreCase).Count();
            int existingSingleUnits = existingPending.Count(b => string.IsNullOrEmpty(b.SeriesId));
            int currentPendingUnits = existingSeriesUnits + existingSingleUnits;
            if (currentPendingUnits + addingPendingUnits > MaxPendingBookingQuota) {
                return $"当前已有 {currentPendingUnits} 项待审核预约，本次申请将超出待审核配额上限（最多同时 {MaxPendingBookingQuota} 项待审）";
            }
        }

        // 2. 未来有效预约总条数上限（待审核 + 已通过）
        if (myOccupying.Count + planned.Count > MaxFutureBookingQuota) {
            return $"当前已有 {myOccupying.Count} 条未来有效预约，本次申请 {planned.Count} 条将超出每人最多 {MaxFutureBookingQuota} 条有效预约上限";
        }

        // 3. 本人同时段跨房重叠禁令
        foreach (var p in planned) {
            var overlap = myOccupying.FirstOrDefault(b => b.Date == p.Date && b.Start < p.End && b.End > p.Start);
            if (overlap != null) {
                return $"您在 {p.Date:yyyy-MM-dd} {FormatClock(overlap.Start)}-{FormatClock(overlap.End)} 已有 {RoomLabel(overlap.Room)} 的预约，同一时段不可跨房间重复预约";
            }
        }

        // 4. 单日不同房间数上限
        foreach (var grp in planned.GroupBy(p => p.Date)) {
            var rooms = myOccupying.Where(b => b.Date == grp.Key).Select(b => b.Room).ToHashSet(StringComparer.OrdinalIgnoreCase);
            foreach (var p in grp) rooms.Add(p.Room);
            if (rooms.Count > MaxDailyBookingRooms) {
                return $"您在 {grp.Key:yyyy-MM-dd} 预约的不同房间数将达到 {rooms.Count} 间，超出单日最多 {MaxDailyBookingRooms} 间的上限";
            }
        }

        // 5. 每自然周总预约时长上限
        foreach (var grp in planned.GroupBy(p => AlignMonday(p.Date))) {
            var weekStart = grp.Key;
            var weekEnd = weekStart.AddDays(6);
            int existingMinutes = myOccupying
                .Where(b => b.Date >= weekStart && b.Date <= weekEnd)
                .Sum(b => Math.Max(0, b.End - b.Start));
            int addingMinutes = grp.Sum(p => Math.Max(0, p.End - p.Start));
            if (existingMinutes + addingMinutes > MaxWeeklyBookingMinutes) {
                return $"您在本周（{weekStart:MM-dd} 至 {weekEnd:MM-dd}）累计预约时长将达 {existingMinutes + addingMinutes} 分钟，超出每周上限 {MaxWeeklyBookingMinutes} 分钟";
            }
        }

        return null;
    }

    /// A20: 本人课表冲突提示（非阻断提醒，帮助师生避免预约与自己上课/授课撞车）。
    public string[] DetectPersonalScheduleConflicts(Account? user, DateOnly date, int start, int end) {
        if (user == null || !user.IsActive) return [];
        var hits = new List<string>();
        if (user.Role == "student" && !string.IsNullOrWhiteSpace(user.ClassId)) {
            foreach (var c in Courses.Where(c => string.Equals(c.ClassId, user.ClassId, StringComparison.OrdinalIgnoreCase)
                && IsCourseActiveOnDate(c, date) && c.Start < end && c.End > start)) {
                hits.Add($"与您班级课程《{c.Name}》（{date:yyyy-MM-dd} {FormatClock(c.Start)}-{FormatClock(c.End)} · {RoomLabel(c.Room)}）时段重叠");
            }
        } else if (user.Role == "teacher") {
            foreach (var c in Courses.Where(c => string.Equals(c.TeacherId, user.Name, StringComparison.OrdinalIgnoreCase)
                && IsCourseActiveOnDate(c, date) && c.Start < end && c.End > start)) {
                hits.Add($"与您授课课程《{c.Name}》（{date:yyyy-MM-dd} {FormatClock(c.Start)}-{FormatClock(c.End)} · {RoomLabel(c.Room)}）时段重叠");
            }
        }
        return hits.Distinct().ToArray();
    }

    /// A16: 派生候补在对应房间与日期中的当前排队序号（单一真源，绝不冗余落库）。
    public (int Rank, int Total) GetWaitlistQueuePosition(WaitlistEntry target, DateTimeOffset now) {
        if (target.Status is not ("候补中" or "待确认递补")) return (0, 0);
        var queue = Waitlists
            .Where(w => w.Room == target.Room && w.Date == target.Date
                && w.Start < target.End && w.End > target.Start
                && (w.Status == "候补中" || IsWaitlistOfferActive(w, now)))
            .OrderBy(w => w.Status == "待确认递补" ? 0 : 1)
            .ThenBy(w => w.Created)
            .ToList();
        int idx = queue.FindIndex(w => w.Id == target.Id);
        return idx >= 0 ? (idx + 1, queue.Count) : (0, queue.Count);
    }

    /// 预约类通知在对应预约已结束、已被处理（审批人视角）或已不存在时转入历史，不再计入未读。
    public static bool NotificationExpired(NotificationItem n, IReadOnlyDictionary<Guid, Booking> bookings,
        IReadOnlyDictionary<Guid, WaitlistEntry> waitlists, DateTimeOffset now) {
        if (n.Kind != "booking" || !Guid.TryParse(n.TargetId, out var id)) return false;
        if (bookings.TryGetValue(id, out var b)) {
            if (BookingEnded(b, now)) return true;
            return !string.Equals(n.Recipient, b.Owner, StringComparison.OrdinalIgnoreCase) && b.Status is not ("待审核" or "需补充说明");
        }
        if (waitlists.TryGetValue(id, out var w)) {
            return w.Status is not ("候补中" or "待确认递补") || SlotPassed(w.Date, w.Start, now);
        }
        return true;
    }

    public static bool BookingEnded(Booking b, DateTimeOffset now) => SlotPassed(b.Date, b.End, now);

    static bool SlotPassed(DateOnly date, int minute, DateTimeOffset now) {
        var local = now.ToOffset(CampusClock.ZoneOffset);
        var today = DateOnly.FromDateTime(local.DateTime);
        return date < today || (date == today && minute <= local.Hour * 60 + local.Minute);
    }

    /// 单条与批量审批共用（A10/A11/A12）：支持通过、拒绝、退回补充说明及撤销已通过预约；越权抛 403，业务不满足抛 400。
    public void ReviewPendingBooking(Guid id, string status, Account caller, DateTimeOffset now,
        string? reason = null, bool requireReason = false, bool adminOverride = false) {
        var i = Bookings.FindIndex(b => b.Id == id);
        Store.Check(i >= 0, "预约记录不存在");
        var b = Bookings[i];
        var effStatus = EffectiveBookingStatus(b, now);
        var cleanReason = (reason ?? "").Trim();
        Store.Check(cleanReason.Length <= 300, "审核或撤销理由不能超过 300 字");

        // A10: 自审禁令对全体审核人生效
        Store.Check(!string.Equals(b.Owner, caller.Name, StringComparison.OrdinalIgnoreCase), "不能审核或撤销自己提交的预约，请由其他审核人处理");
        Store.Permit(CanApproveBooking(caller, b, now), "无权跨院系或超范围处理该预约申请");

        if (status == "已撤销") {
            // A12: 审核人可撤销尚未结束的已通过预约，必填原因并通知申请人 + 释放候补
            Store.Check(effStatus == "已通过" && !BookingEnded(b, now), "仅尚未结束的已通过预约支持撤销");
            Store.Check(!requireReason || cleanReason.Length >= 2, "撤销已通过预约须填写不少于 2 字的原因说明");
            Bookings[i] = b with {
                Status = "已撤销",
                ReviewReason = cleanReason,
                ReviewedBy = caller.Name,
                ReviewedAt = now.ToString("O", CultureInfo.InvariantCulture)
            };
            RecordBookingEvent("booking", b.Id, "revoke", "已通过", "已撤销", caller.Name, caller.Role, cleanReason, now);
            TryNotifyUser(b.Owner, "booking", "已通过的预约已被审核人撤销",
                $"您预约的 {RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {FormatClock(b.Start)}-{FormatClock(b.End)}）已被审核人撤销{(cleanReason.Length > 0 ? $"，原因：{cleanReason}" : "")}。",
                "bookings", b.Id.ToString());
            RecordAudit(caller.Name, caller.Role, "booking.revoke", "booking", b.Id.ToString(),
                $"撤销已通过预约 {RoomLabel(b.Room)} ({b.Date:yyyy-MM-dd})，原因：{cleanReason}", "{\"status\":\"已通过\"}", "{\"status\":\"已撤销\"}");
            PromoteWaitlistForRoomDate(b.Room, b.Date, now);
            return;
        }

        Store.Check(effStatus is "待审核" or "需补充说明" && status is "已通过" or "已拒绝" or "需补充说明", "申请状态已变化或已过期");
        if (requireReason && status is "已拒绝" or "需补充说明") {
            Store.Check(cleanReason.Length >= 2, $"{(status == "已拒绝" ? "拒绝预约" : "退回补充说明")}须填写不少于 2 字的原因说明");
        }

        if (status == "已通过") {
            var ownerAcc = FindUser(b.Owner);
            Store.Check(ownerAcc != null && ownerAcc.IsActive, "申请人账号已停用或不存在，无法通过");
            var roomObj = Rooms.FirstOrDefault(r => r.Id == b.Room);
            Store.Check(roomObj != null && IsBookableRoom(roomObj), "该房间已不开放预约，无法通过");
            bool overrideFlag = adminOverride && caller.Role == "admin";
            var avail = EvaluateRoomAvailability(roomObj, b.Date, b.Start, b.End, now,
                requestedSeats: Math.Max(1, b.AttendeeCount),
                skipBookingId: b.Id,
                enforceTimeAndHorizonRules: false,
                allowAdminOverride: overrideFlag || ownerAcc!.Role == "admin",
                enforceExamRule: true);
            Store.Check(avail.Available, avail.Code == "exam_reserved" ? avail.Reason : $"时段存在冲突，无法通过：{avail.Reason}");
        }

        Bookings[i] = b with {
            Status = status,
            ReviewReason = cleanReason,
            ReviewedBy = caller.Name,
            ReviewedAt = now.ToString("O", CultureInfo.InvariantCulture)
        };
        var evType = status switch {
            "已通过" => "approve",
            "已拒绝" => "reject",
            _ => "return_for_info"
        };
        RecordBookingEvent("booking", b.Id, evType, effStatus, status, caller.Name, caller.Role, cleanReason, now, isOverride: adminOverride && caller.Role == "admin");
        ResolveTodoNotifications("booking", b.Id.ToString(), now);
        var reasonSuffix = cleanReason.Length > 0 ? $"（说明：{cleanReason}）" : "";
        var titleText = status == "需补充说明" ? "预约申请需补充说明" : $"预约审核结果：{status}";
        var bodyText = status == "需补充说明"
            ? $"您预约的 {RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {FormatClock(b.Start)}-{FormatClock(b.End)}）被退回补充说明{reasonSuffix}，请修改用途或人数后重新提交。"
            : $"您预约的 {RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {FormatClock(b.Start)}-{FormatClock(b.End)}）已审核为「{status}」{reasonSuffix}。";
        TryNotifyUser(b.Owner, "booking", titleText, bodyText, "bookings", b.Id.ToString());
        RecordAudit(caller.Name, caller.Role, "booking.review", "booking", b.Id.ToString(),
            $"审核预约 {RoomLabel(b.Room)} ({b.Date:yyyy-MM-dd})：{status}{reasonSuffix}", $"{{\"status\":\"{effStatus}\"}}", $"{{\"status\":\"{status}\"}}");
        if (status == "已拒绝") {
            PromoteWaitlistForRoomDate(b.Room, b.Date, now);
        }
    }

    public int SweepExpiredBookings(DateTimeOffset now) {
        var localNow = now.ToOffset(CampusClock.ZoneOffset);
        var today = DateOnly.FromDateTime(localNow.DateTime);
        var nowMin = localNow.Hour * 60 + localNow.Minute;
        int mutations = 0;

        // 1. 过期未审 / 未补充预约（A1 + A2 动态 TTL）
        for (int i = 0; i < Bookings.Count; i++) {
            var b = Bookings[i];
            if (b.Status is "待审核" or "需补充说明" && EffectiveBookingStatus(b, now) == "已过期") {
                var prevSt = b.Status;
                Bookings[i] = b with { Status = "已过期", ReviewReason = string.IsNullOrEmpty(b.ReviewReason) ? "超过动态审核/补充有效期自动过期释放" : b.ReviewReason };
                ResolveTodoNotifications("booking", b.Id.ToString(), now);
                RecordBookingEvent("booking", b.Id, "expire", prevSt, "已过期", "system", "system", "动态有效期届满自动释放", now);
                mutations++;
                TryNotifyUser(b.Owner, "booking", "预约申请已过期",
                    $"您预约的 {RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {FormatClock(b.Start)}-{FormatClock(b.End)}）未在有效期内审核，已自动过期。",
                    "bookings", b.Id.ToString());
            }
        }

        // 2. A7 签到超时爽约判定 & A27 开始前 30 分钟提醒
        for (int i = 0; i < Bookings.Count; i++) {
            var b = Bookings[i];
            if (b.Status != "已通过") continue;
            var slotStart = SlotTimestamp(b.Date, b.Start);
            var slotEnd = SlotTimestamp(b.Date, b.End);
            // 开始前 30 分钟提醒（每人每条预约仅提醒一次）
            if (now >= slotStart.AddMinutes(-30) && now < slotStart) {
                int beforeN = Notifications.Count;
                TryNotifyUserOnce(b.Owner, "booking", "预约即将开始（请按时签到）",
                    $"您预约的 {RoomLabel(b.Room)} 将于 {FormatClock(b.Start)} 开始（{b.Date:yyyy-MM-dd} {FormatClock(b.Start)}-{FormatClock(b.End)}），请提前或开场 {CheckinGraceMinutes} 分钟内完成签到，未签到将记为爽约并释放剩余时段。",
                    "bookings", b.Id.ToString());
                if (Notifications.Count > beforeN) mutations++;
            }
            // 未签到爽约自动释放（仅对开场前已生效且未签到的当前周期预约生效；历史存量通过 CheckedInAt="migrated" 豁免）
            if (string.IsNullOrEmpty(b.CheckedInAt) && b.Created < slotStart) {
                var graceCutoff = slotStart.AddMinutes(Math.Min(CheckinGraceMinutes, Math.Max(10, b.End - b.Start)));
                if (now >= graceCutoff && now <= slotEnd.AddDays(1)) {
                    Bookings[i] = b with { Status = "未签到爽约", ReviewReason = $"开场超过 {CheckinGraceMinutes} 分钟未签到，系统已自动释放时段" };
                    RecordBookingEvent("booking", b.Id, "noshow", "已通过", "未签到爽约", "system", "system",
                        $"开场后 {CheckinGraceMinutes} 分钟未签到自动释放", now);
                    mutations++;
                    var (nsCnt, cdUntil) = GetUserNoShowStatus(b.Owner, now);
                    var cdNote = cdUntil.HasValue ? $" 您近 30 天已累计 {nsCnt} 次爽约，账号已进入冷却期至 {cdUntil.Value:yyyy-MM-dd}。" : $" 近 30 天累计 {nsCnt}/{NoShowThreshold} 次爽约。";
                    TryNotifyUser(b.Owner, "booking", "预约未签到已自动释放（记爽约）",
                        $"您预约的 {RoomLabel(b.Room)}（{b.Date:yyyy-MM-dd} {FormatClock(b.Start)}-{FormatClock(b.End)}）开场超时未签到，时段已自动释放给其他同学。{cdNote}",
                        "bookings", b.Id.ToString());
                }
            }
        }

        // 3. A14 候补待确认递补超时自动顺延 & 过时候补过期
        for (int i = 0; i < Waitlists.Count; i++) {
            var w = Waitlists[i];
            if (w.Status == "待确认递补" && !IsWaitlistOfferActive(w, now)) {
                Waitlists[i] = w with { Status = "已过期", OfferedUntil = "", SkipReason = "递补确认窗口超时未确认，已自动顺延下一位" };
                ResolveTodoNotifications("waitlist", w.Id.ToString(), now);
                RecordBookingEvent("waitlist", w.Id, "waitlist_offer_expired", "待确认递补", "已过期", "system", "system", "超过确认窗口未确认", now);
                mutations++;
                TryNotifyUser(w.Owner, "booking", "候补递补确认已超时",
                    $"您候补的 {RoomLabel(w.Room)}（{w.Date:yyyy-MM-dd} {FormatClock(w.Start)}-{FormatClock(w.End)}）未在确认窗口内接受递补，系统已自动顺延给下一位候补人。",
                    "bookings", w.Id.ToString());
                continue;
            }
            if (w.Status == "候补中" && (w.Date < today || (w.Date == today && w.Start <= nowMin))) {
                Waitlists[i] = w with { Status = "已过期" };
                RecordBookingEvent("waitlist", w.Id, "waitlist_expire", "候补中", "已过期", "system", "system", "超过预约开始时间", now);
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

        // Sweep all active waitlists so freed slots from expired bookings, no-shows, timed-out offers, OR expired maintenance repairs are promoted
        mutations += SweepRepairs(now);
        mutations += SweepAndPromoteAllWaitlists(now);
        mutations += SweepExpiredAnnouncementPins(now);
        mutations += NotifyDueScheduledAnnouncements(now);
        mutations += SweepExpiringPermissionGrants(now);
        mutations += SweepExpiredPendingAdminActions(now);
        mutations += SweepNotifications(now);
        UnversionedMutations += mutations;
        return mutations;
    }

    // --- Stage 4 (D3 / B1-B13): 维修专员范围路由、9态状态机、锁单、分级可见与评价闭环 ---
    public static readonly string[] StandardRepairCategories = [
        "多媒体设备", "照明电气", "门窗桌椅", "网络通信", "空调暖通", "给排水", "其他"
    ];

    public static string RepairStatusCode(string status) => status switch {
        "待处理" => "pending",
        "已接单" => "accepted",
        "处理中" => "inProgress",
        "已挂起" => "suspended",
        "待验收" => "completed",
        "已完成" => "confirmed",
        "已驳回" => "rejected",
        "已取消" => "cancelled",
        "已重开" => "reopened",
        _ => "pending"
    };

    public static bool IsRepairTerminal(string status) =>
        status is "已完成" or "已驳回" or "已取消";

    public static bool IsRepairBlockingStatus(string status) =>
        status is "已接单" or "处理中" or "已挂起" or "已重开";

    public static string NormalizeImpactScope(string? raw, string room) {
        var s = (raw ?? "").Trim().ToLowerInvariant();
        if (s is "none" or "room" or "building") {
            return s == "room" && string.IsNullOrEmpty(room) ? "building" : s;
        }
        return string.IsNullOrEmpty(room) ? "building" : "room";
    }

    /// D3 / §8.4: 维修专员按工种(repairCategory) ∪ 楼栋(building) 判定范围；空范围 fail-closed。
    public bool CanManageRepair(Account? u, Repair r, DateTimeOffset? nowOverride = null) {
        if (u == null || !u.IsActive) return false;
        var now = nowOverride ?? CampusClock.Now;
        if (HasPermission(u, "repair:manage", "global", "", now)) return true;
        if (!string.IsNullOrWhiteSpace(r.Category) && HasPermission(u, "repair:manage", "repairCategory", r.Category, now)) return true;
        if (!string.IsNullOrWhiteSpace(r.Building) && HasPermission(u, "repair:manage", "building", r.Building, now)) return true;
        return false;
    }

    public bool IsRepairFollower(string accountName, Guid repairId) =>
        RepairFollowers.Any(f => string.Equals(f.RepairId, repairId.ToString(), StringComparison.OrdinalIgnoreCase)
            && string.Equals(f.AccountId, accountName, StringComparison.OrdinalIgnoreCase));

    public bool CanViewRepair(Account? u, Repair r, DateTimeOffset? nowOverride = null) {
        if (u == null || !u.IsActive) return false;
        if (u.Role == "admin") return true;
        if (string.Equals(r.Owner, u.Name, StringComparison.OrdinalIgnoreCase)) return true;
        if (!string.IsNullOrEmpty(r.AssigneeId) && string.Equals(r.AssigneeId, u.Name, StringComparison.OrdinalIgnoreCase)) return true;
        if (IsRepairFollower(u.Name, r.Id)) return true;
        return CanManageRepair(u, r, nowOverride);
    }

    /// B7: 报修人手机号分级可见——仅本人、当前锁定处理人及管理员在终态 7 天内可见，接单前与其他维修专员均不可见。
    public bool CanSeeRepairReporterPhone(Account? u, Repair r, DateTimeOffset now) {
        if (u == null || !u.IsActive) return false;
        if (string.Equals(r.Owner, u.Name, StringComparison.OrdinalIgnoreCase)) return true;
        bool isAssignee = !string.IsNullOrEmpty(r.AssigneeId) && string.Equals(r.AssigneeId, u.Name, StringComparison.OrdinalIgnoreCase);
        if (!isAssignee && u.Role != "admin") return false;
        if (IsRepairTerminal(r.Status)) {
            if (TryParseGrantExpiry(r.ConfirmedAt, out var confAt) && now > confAt.AddDays(7)) {
                return false;
            }
            if (string.IsNullOrEmpty(r.ConfirmedAt) && now > r.Created.AddDays(7)) {
                return false;
            }
        }
        return true;
    }

    public void RecordRepairEvent(Guid repairId, string eventType, string fromStatus, string toStatus,
        string actor, string actorRole, string note, DateTimeOffset now) {
        RepairEvents.Add(new RepairEvent(
            Guid.NewGuid(),
            repairId.ToString(),
            eventType,
            fromStatus ?? "",
            toStatus ?? "",
            actor,
            actorRole ?? "",
            (note ?? "").Length > 480 ? note![..480] : (note ?? ""),
            now));
        if (RepairEvents.Count > 5000) {
            RepairEvents.RemoveRange(0, RepairEvents.Count - 5000);
        }
    }

    /// §8.7 + D3: 报修按工种 ∪ 楼栋精准路由通知，绝不向范围外维修专员广播；普通单10分钟内聚合、critical立即单独到达；无人命中时升级通知管理员并标【未路由】。
    public int NotifyRepairScopedMaintainers(Repair r, string title, string body, DateTimeOffset now, string? excludeUser = null) {
        bool isCritical = string.Equals(r.Urgency, "紧急", StringComparison.OrdinalIgnoreCase);
        var priority = isCritical ? "critical" : "normal";
        var bucket = isCritical ? "" : "repair_new_pool";
        var matched = Users
            .Where(u => u.IsActive
                && u.Role != "admin"
                && !string.Equals(u.Name, excludeUser, StringComparison.OrdinalIgnoreCase)
                && !string.Equals(u.Name, r.Owner, StringComparison.OrdinalIgnoreCase)
                && CanManageRepair(u, r, now))
            .ToList();
        if (matched.Count > 0) {
            foreach (var m in matched) {
                Notify(m.Name, "repair", title, body, "repairs", r.Id.ToString(),
                    refType: "repair", refId: r.Id.ToString(),
                    isTodo: true, priority: priority, actorId: excludeUser ?? r.Owner,
                    nowOverride: now, aggregateBucket: bucket);
            }
            return matched.Count;
        }
        int adminCount = 0;
        foreach (var adm in Users.Where(u => u.IsActive && u.Role == "admin" && !string.Equals(u.Name, excludeUser, StringComparison.OrdinalIgnoreCase)).ToList()) {
            Notify(adm.Name, "repair", $"【未路由】{title}", $"{body}（当前无匹配该工种或楼栋的维修专员，请指派处理人）", "repairs", r.Id.ToString(),
                refType: "repair", refId: r.Id.ToString(),
                isTodo: true, priority: isCritical ? "critical" : "high", actorId: excludeUser, nowOverride: now);
            adminCount++;
        }
        return adminCount;
    }

    public void NotifyRepairStakeholders(Repair r, string title, string body, string? excludeUser = null) {
        var targets = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        if (!string.IsNullOrEmpty(r.Owner)) targets.Add(r.Owner);
        if (!string.IsNullOrEmpty(r.AssigneeId)) targets.Add(r.AssigneeId);
        foreach (var fl in RepairFollowers.Where(f => string.Equals(f.RepairId, r.Id.ToString(), StringComparison.OrdinalIgnoreCase))) {
            targets.Add(fl.AccountId);
        }
        foreach (var t in targets) {
            if (!string.IsNullOrEmpty(excludeUser) && string.Equals(t, excludeUser, StringComparison.OrdinalIgnoreCase)) continue;
            TryNotifyUser(t, "repair", title, body, "repairs", r.Id.ToString());
        }
    }

    public string[] RepairAllowedActions(Account? u, Repair r, DateTimeOffset now) {
        if (u == null || !u.IsActive || u.Role == "observer") return [];
        var list = new List<string>();
        bool isAdmin = u.Role == "admin";
        bool isOwner = string.Equals(r.Owner, u.Name, StringComparison.OrdinalIgnoreCase);
        bool isAssignee = !string.IsNullOrEmpty(r.AssigneeId) && string.Equals(r.AssigneeId, u.Name, StringComparison.OrdinalIgnoreCase);
        bool inScope = CanManageRepair(u, r, now);

        if (r.Status == "待处理") {
            if (inScope && (!isOwner || isAdmin)) list.Add("accept");
            if (isAdmin) list.Add("dispatch");
            if (inScope) list.Add("reject");
            if (isOwner || isAdmin) list.Add("cancel");
        } else if (r.Status == "已接单") {
            if (isAssignee || isAdmin) {
                list.Add("start");
                list.Add("return_pool");
                list.Add("transfer");
            }
            if (isAdmin) list.Add("dispatch");
            if (isAssignee || isAdmin) list.Add("reject");
            if (isOwner || isAdmin) list.Add("cancel");
        } else if (r.Status is "处理中" or "已重开") {
            if (isAssignee || isAdmin) {
                list.Add("complete");
                list.Add("extend");
                list.Add("suspend");
                list.Add("transfer");
                list.Add("return_pool");
            }
        } else if (r.Status == "已挂起") {
            if (isAssignee || isAdmin) {
                list.Add("resume");
                list.Add("extend");
                list.Add("transfer");
                list.Add("return_pool");
            }
        } else if (r.Status == "待验收") {
            if (isOwner || isAdmin) {
                list.Add("confirm");
                list.Add("reopen");
            }
        } else if (r.Status == "已完成") {
            bool within7d = !TryParseGrantExpiry(r.ConfirmedAt, out var cAt) || now <= cAt.AddDays(7);
            if ((isOwner || isAdmin) && within7d) list.Add("reopen");
            if (isOwner && (r.Rating == 0 || within7d)) list.Add("rate");
            if ((isAssignee || isAdmin) && r.Rating > 0 && string.IsNullOrEmpty(r.RatingReply)) list.Add("replyRating");
            if (isAdmin && r.Rating > 0) list.Add("voidRating");
        }

        if (!IsRepairTerminal(r.Status) && (isOwner || isAssignee || isAdmin || IsRepairFollower(u.Name, r.Id))) {
            list.Add("message");
            list.Add("photo");
        }
        return list.Distinct().ToArray();
    }

    public int SweepRepairs(DateTimeOffset now) {
        int mutations = 0;
        for (int i = 0; i < Repairs.Count; i++) {
            var r = Repairs[i];
            // B3: 待验收超 72 小时自动确认验收 -> 已完成
            if (r.Status == "待验收" && TryParseGrantExpiry(r.CompletedAt, out var compAt) && now >= compAt.AddHours(72)) {
                Repairs[i] = r with {
                    Status = "已完成",
                    ConfirmedAt = now.ToString("O", CultureInfo.InvariantCulture),
                    ConfirmedBy = "system(72h自动确认)",
                    Version = r.Version + 1
                };
                ResolveTodoNotifications("repair", r.Id.ToString(), now);
                RecordRepairEvent(r.Id, "auto_confirm", "待验收", "已完成", "system", "system", "报修人 72 小时未操作，系统自动确认验收", now);
                NotifyRepairStakeholders(Repairs[i], "报修工单已自动确认验收",
                    $"工单「{(string.IsNullOrEmpty(r.Room) ? BuildingLabel(r.Building) : RoomLabel(r.Room))} · {r.Note}」完工已满 72 小时，系统已自动确认验收，欢迎报修人提交满意度评价。");
                mutations++;
                continue;
            }
            // B8: 处理中超期不静默解封，提醒处理人并在超期 4 小时后升级通知管理员
            if (r.Status is "处理中" or "已重开" && CampusClock.TryParseExpectedEnd(r.ExpectedEnd, out var exp) && now > exp) {
                var loc = string.IsNullOrEmpty(r.Room) ? BuildingLabel(r.Building) : RoomLabel(r.Room);
                if (!string.IsNullOrEmpty(r.AssigneeId)) {
                    int b4 = Notifications.Count;
                    TryNotifyUserOnce(r.AssigneeId, "repair", "维修工单已超预计恢复时间（请更新延期或完工）",
                        $"您处理的工单「{loc} · {r.Note}」已超过预计恢复时间（{exp:yyyy-MM-dd HH:mm}），空间封锁不会静默解除，请尽快更新延期或提交完工。", "repairs", r.Id.ToString());
                    if (Notifications.Count > b4) mutations++;
                }
                if (now >= exp.AddHours(4)) {
                    foreach (var adm in Users.Where(u => u.IsActive && u.Role == "admin").ToList()) {
                        int b4 = Notifications.Count;
                        TryNotifyUserOnce(adm.Name, "repair", "【超期升级】维修工单超期超过 4 小时",
                            $"工单「{loc} · {r.Note}」（处理人：{(string.IsNullOrEmpty(r.AssigneeId) ? "未指派" : r.AssigneeId)}）已超期超过 4 小时，请关注协调或转派。", "repairs", r.Id.ToString());
                        if (Notifications.Count > b4) mutations++;
                    }
                }
            }
        }
        return mutations;
    }

    public object[] BuildMaintainerStats(DateTimeOffset now) {
        var maintainers = Users
            .Where(u => u.Role == "maintainer" || Repairs.Any(r => string.Equals(r.AssigneeId, u.Name, StringComparison.OrdinalIgnoreCase)))
            .DistinctBy(u => u.Name, StringComparer.OrdinalIgnoreCase)
            .ToList();
        return maintainers.Select(m => {
            var mine = Repairs.Where(r => string.Equals(r.AssigneeId, m.Name, StringComparison.OrdinalIgnoreCase)).ToList();
            var completed = mine.Where(r => r.Status is "待验收" or "已完成").ToList();
            var rated = completed.Where(r => r.Rating > 0 && r.RatingSource != "voided").ToList();
            var durations = completed
                .Where(r => TryParseGrantExpiry(r.AcceptedAt, out _) && TryParseGrantExpiry(r.CompletedAt, out _))
                .Select(r => {
                    TryParseGrantExpiry(r.AcceptedAt, out var a);
                    TryParseGrantExpiry(r.CompletedAt, out var c);
                    return Math.Max(0.1, (c - a).TotalHours);
                }).ToList();
            int returnCount = RepairEvents.Count(ev => ev.EventType == "return_pool" && string.Equals(ev.Actor, m.Name, StringComparison.OrdinalIgnoreCase));
            int overdueCount = mine.Count(r => r.Status is "处理中" or "已重开" && CampusClock.TryParseExpectedEnd(r.ExpectedEnd, out var exp) && now > exp);
            return (object)new {
                accountId = m.Name,
                realName = string.IsNullOrWhiteSpace(m.RealName) ? m.Name : m.RealName,
                activeCount = mine.Count(r => !IsRepairTerminal(r.Status) && r.Status != "待验收"),
                completedCount = completed.Count,
                avgHours = durations.Count > 0 ? Math.Round(durations.Average(), 1) : 0.0,
                avgRating = rated.Count > 0 ? Math.Round(rated.Average(r => r.Rating), 2) : 0.0,
                ratedCount = rated.Count,
                returnCount,
                overdueCount
            };
        }).OrderByDescending(x => ((dynamic)x).completedCount).ToArray();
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
                Bookings[i] = b with { Status = "已取消", ReviewReason = "账号已停用自动释放" };
                RecordBookingEvent("booking", b.Id, "cancel_disabled", b.Status, "已取消", "system", "system", "账号停用自动释放", now);
                UnversionedMutations++;
            }
        }
        for (int i = 0; i < Waitlists.Count; i++) {
            var w = Waitlists[i];
            if (string.Equals(w.Owner, name, StringComparison.OrdinalIgnoreCase) && w.Status is "候补中" or "待确认递补") {
                Waitlists[i] = w with { Status = "已取消", OfferedUntil = "" };
                RecordBookingEvent("waitlist", w.Id, "cancel_disabled", w.Status, "已取消", "system", "system", "账号停用自动取消候补", now);
                UnversionedMutations++;
            }
        }
        SweepAndPromoteAllWaitlists(now);
    }

    public int SweepAndPromoteAllWaitlists(DateTimeOffset now) {
        var activeKeys = Waitlists
            .Where(w => w.Status is "候补中" or "待确认递补")
            .Select(w => (w.Room, w.Date))
            .Distinct()
            .ToList();
        int totalPromoted = 0;
        foreach (var (rm, dt) in activeKeys) {
            totalPromoted += PromoteWaitlistForRoomDate(rm, dt, now);
        }
        return totalPromoted;
    }

    /// A14 + A15 + A16: 候补递补确认窗口 + 非阻塞透明顺延（队首超配额/本人冲突时不冻结时段，保留其排位并将空位发给下一位合格候补）。
    public int PromoteWaitlistForRoomDate(string room, DateOnly date, DateTimeOffset now) {
        var localNow = now.ToOffset(CampusClock.ZoneOffset);
        var today = DateOnly.FromDateTime(localNow.DateTime);
        var nowMin = localNow.Hour * 60 + localNow.Minute;
        var roomObj = Rooms.FirstOrDefault(r => r.Id == room);
        int offered = 0;

        // 先回收已超时的待确认递补
        for (int i = 0; i < Waitlists.Count; i++) {
            var w = Waitlists[i];
            if (w.Room == room && w.Date == date && w.Status == "待确认递补" && !IsWaitlistOfferActive(w, now)) {
                Waitlists[i] = w with { Status = "已过期", OfferedUntil = "", SkipReason = "递补确认超时已自动顺延" };
                RecordBookingEvent("waitlist", w.Id, "waitlist_offer_expired", "待确认递补", "已过期", "system", "system", "递补确认窗口超时", now);
                UnversionedMutations++;
                TryNotifyUser(w.Owner, "booking", "候补递补确认已超时",
                    $"您候补的 {RoomLabel(w.Room)}（{w.Date:yyyy-MM-dd} {FormatClock(w.Start)}-{FormatClock(w.End)}）未在规定时间内确认，已自动顺延给下一位候补人。",
                    "bookings", w.Id.ToString());
            }
        }

        var candidates = Waitlists
            .Select((w, idx) => (w, idx))
            .Where(x => x.w.Status == "候补中" && x.w.Room == room && x.w.Date == date)
            .OrderBy(x => x.w.Created)
            .ToList();

        foreach (var (w, idx) in candidates) {
            // 1. Expire started waitlists
            if (w.Date < today || (w.Date == today && w.Start <= nowMin)) {
                Waitlists[idx] = w with { Status = "已过期", OfferedUntil = "" };
                RecordBookingEvent("waitlist", w.Id, "waitlist_expire", "候补中", "已过期", "system", "system", "超过开始时间", now);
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
                Waitlists[idx] = w with { Status = "已失效", OfferedUntil = "", SkipReason = "房间不可预约或账号已停用" };
                RecordBookingEvent("waitlist", w.Id, "waitlist_invalid", "候补中", "已失效", "system", "system", "房间或账号失效", now);
                UnversionedMutations++;
                continue;
            }

            var reqSeats = Math.Max(1, w.AttendeeCount);
            var mode = EffectiveRoomBookingMode(roomObj);
            var avail = EvaluateRoomAvailability(roomObj, w.Date, w.Start, w.End, now,
                requestedSeats: reqSeats,
                skipWaitlistId: w.Id,
                enforceTimeAndHorizonRules: false,
                allowAdminOverride: ownerAcc.Role == "admin",
                enforceExamRule: true);
            if (!avail.Available) {
                continue;
            }

            // 3. A15 + A16: 队首如超配额、处于冷却期或本人同时间已有其他房间预约，不冻结时段，透明记录跳过原因并继续考察下一位
            bool autoApproveSeat = mode == "seat" && SeatAutoApprove;
            var quotaErr = ValidateUserBookingQuotas(
                ownerAcc,
                [(w.Room, w.Date, w.Start, w.End, autoApproveSeat)],
                now);
            if (quotaErr != null) {
                var skipText = $"已透明顺延下一位（保留您当前排位）：{quotaErr}";
                if (w.SkipReason != skipText) {
                    Waitlists[idx] = w with { SkipReason = skipText };
                    RecordBookingEvent("waitlist", w.Id, "waitlist_skip", "候补中", "候补中", "system", "system", quotaErr, now);
                    UnversionedMutations++;
                    TryNotifyUserOnce(
                        w.Owner,
                        "booking",
                        "候补空位已透明顺延（保留排位）",
                        $"{RoomLabel(w.Room)}（{w.Date:yyyy-MM-dd} {FormatClock(w.Start)}-{FormatClock(w.End)}）刚释放空位，但因「{quotaErr}」暂无法向您发出递补，系统已保留您的排位并将本次空位顺延给下一位候补人。",
                        "bookings",
                        w.Id.ToString());
                }
                continue;
            }

            // 4. A14: 发出带确认窗口的「待确认递补」邀约（锁位但不制造未经本人确认的双重等待）
            var slotStart = SlotTimestamp(w.Date, w.Start);
            var minutesUntilStart = (slotStart - now).TotalMinutes;
            double offerMinutes = Math.Min(WaitlistConfirmMinutes, Math.Max(5.0, minutesUntilStart - 5.0));
            if (minutesUntilStart <= 5.0) offerMinutes = Math.Max(1.0, minutesUntilStart);
            var offerUntil = now.AddMinutes(offerMinutes);
            Waitlists[idx] = w with {
                Status = "待确认递补",
                OfferedUntil = offerUntil.ToString("O", CultureInfo.InvariantCulture),
                SkipReason = ""
            };
            RecordBookingEvent("waitlist", w.Id, "waitlist_offer", "候补中", "待确认递补", "system", "system",
                $"释放空位发出递补确认邀约，截止 {offerUntil:yyyy-MM-dd HH:mm}", now);
            offered++;
            UnversionedMutations++;
            Notify(
                w.Owner,
                "booking",
                "候补已空出，请限时确认接受递补",
                $"您候补的 {RoomLabel(w.Room)}（{w.Date:yyyy-MM-dd} {FormatClock(w.Start)}-{FormatClock(w.End)}）已释放空位！请在 {offerUntil:HH:mm} 前前往「预约管理」点击「确认接受递补」{(autoApproveSeat ? "（确认后立即自动生效）" : "（确认后快速生成预约）")}，超时将自动顺延下一位。",
                "bookings",
                w.Id.ToString(),
                refType: "waitlist",
                refId: w.Id.ToString(),
                dedupKey: $"wl-offer:{w.Id}",
                isTodo: true,
                priority: "high",
                nowOverride: now);
        }
        return offered;
    }

    /// A14 + A16: 候补人确认接受或主动放弃「待确认递补」（确认后直接按房间策略转正/提交，并自动取消本人同时间其他房间的重叠候补）。
    public (Booking? CreatedBooking, int AutoCancelledOverlapWaitlists) ConfirmWaitlistOffer(Guid waitlistId, string decision, Account caller, DateTimeOffset now) {
        var idx = Waitlists.FindIndex(w => w.Id == waitlistId);
        Store.Check(idx >= 0, "候补记录不存在");
        var w = Waitlists[idx];
        Store.Permit(caller.Role == "admin" || string.Equals(w.Owner, caller.Name, StringComparison.OrdinalIgnoreCase), "无权操作他人的候补记录");
        Store.Check(w.Status == "待确认递补", $"该候补当前状态为「{w.Status}」，无需确认");
        if (!IsWaitlistOfferActive(w, now)) {
            Waitlists[idx] = w with { Status = "已过期", OfferedUntil = "", SkipReason = "递补确认窗口已超时" };
            RecordBookingEvent("waitlist", w.Id, "waitlist_offer_expired", "待确认递补", "已过期", "system", "system", "确认时已超窗口", now);
            PromoteWaitlistForRoomDate(w.Room, w.Date, now);
            throw new InvalidDataException("递补确认窗口已超时，名额已顺延给下一位候补人");
        }

        var dec = (decision ?? "confirm").Trim().ToLowerInvariant();
        Store.Check(dec is "confirm" or "decline", "决定类型须为 confirm（确认接受）或 decline（主动放弃）");
        if (dec == "decline") {
            Waitlists[idx] = w with { Status = "已取消", OfferedUntil = "", SkipReason = "候补人主动放弃本次递补" };
            ResolveTodoNotifications("waitlist", w.Id.ToString(), now);
            RecordBookingEvent("waitlist", w.Id, "waitlist_decline", "待确认递补", "已取消", caller.Name, caller.Role, "主动放弃递补", now);
            RecordAudit(caller.Name, caller.Role, "waitlist.decline", "waitlist", w.Id.ToString(), $"放弃递补 {RoomLabel(w.Room)} ({w.Date:yyyy-MM-dd})");
            PromoteWaitlistForRoomDate(w.Room, w.Date, now);
            return (null, 0);
        }

        var ownerAcc = FindUser(w.Owner);
        Store.Check(ownerAcc != null && ownerAcc.IsActive, "候补人账号已停用，无法确认递补");
        var roomObj = Rooms.FirstOrDefault(r => r.Id == w.Room);
        Store.Check(roomObj != null && IsBookableRoom(roomObj), "目标房间已不开放预约");
        var mode = EffectiveRoomBookingMode(roomObj!);
        var reqSeats = Math.Max(1, w.AttendeeCount);
        var avail = EvaluateRoomAvailability(roomObj, w.Date, w.Start, w.End, now,
            requestedSeats: reqSeats,
            skipWaitlistId: w.Id,
            enforceTimeAndHorizonRules: false,
            allowAdminOverride: ownerAcc!.Role == "admin",
            enforceExamRule: true);
        Store.Check(avail.Available, $"当前时段可用性已变化：{avail.Reason}");

        // A14: 候补递补确认后，按座模式直接已通过；独占教室直接快速转正为「已通过」（避免递补后再次经历漫长审核等待！）
        bool directApprove = mode == "seat" ? SeatAutoApprove : true;
        var quotaErr = ValidateUserBookingQuotas(ownerAcc, [(w.Room, w.Date, w.Start, w.End, directApprove)], now);
        Store.Check(quotaErr == null, quotaErr ?? "预约配额校验未通过");

        var newBookingId = Guid.NewGuid();
        var finalStatus = directApprove ? "已通过" : "待审核";
        var cleanPurpose = StripBookingSystemSuffix(w.Purpose);
        var created = new Booking(
            newBookingId, w.Room, w.Date, w.Start, w.End,
            cleanPurpose, w.Owner, finalStatus, now, "",
            reqSeats,
            directApprove ? "候补确认后快速自动生效" : "",
            directApprove ? "system" : "",
            directApprove ? now.ToString("O", CultureInfo.InvariantCulture) : "",
            "");
        Bookings.Add(created);
        Waitlists[idx] = w with { Status = "已递补", OfferedUntil = "", SkipReason = "" };
        ResolveTodoNotifications("waitlist", w.Id.ToString(), now);
        RecordBookingEvent("waitlist", w.Id, "waitlist_confirm", "待确认递补", "已递补", caller.Name, caller.Role, $"确认接受递补，生成预约 {newBookingId}", now);
        RecordBookingEvent("booking", newBookingId, directApprove ? "auto_approve" : "create", "", finalStatus, caller.Name, caller.Role, "由候补确认递补生成", now);

        // A16: 自动取消本人同日期、重叠时段在其他房间的候补，避免一人多占
        int autoCancelled = 0;
        var affectedOtherRooms = new HashSet<(string Room, DateOnly Date)>();
        for (int k = 0; k < Waitlists.Count; k++) {
            var other = Waitlists[k];
            if (other.Id == w.Id || !string.Equals(other.Owner, w.Owner, StringComparison.OrdinalIgnoreCase)) continue;
            if (other.Date == w.Date && other.Start < w.End && other.End > w.Start && other.Status is "候补中" or "待确认递补") {
                var prevSt = other.Status;
                Waitlists[k] = other with { Status = "已取消", OfferedUntil = "", SkipReason = "同时间其他房间候补已确认生效，自动取消" };
                RecordBookingEvent("waitlist", other.Id, "auto_cancel_overlap", prevSt, "已取消", "system", "system", "本人同时段其他候补已确认", now);
                affectedOtherRooms.Add((other.Room, other.Date));
                autoCancelled++;
            }
        }
        foreach (var (rm, dt) in affectedOtherRooms) {
            PromoteWaitlistForRoomDate(rm, dt, now);
        }

        TryNotifyUser(w.Owner, "booking", directApprove ? "候补递补已确认生效" : "候补递补已提交待审",
            $"您确认接受的 {RoomLabel(w.Room)}（{w.Date:yyyy-MM-dd} {FormatClock(w.Start)}-{FormatClock(w.End)}）已{(directApprove ? "正式生效，请按时签到使用" : "进入审核流程")}{(autoCancelled > 0 ? $"；同时已自动取消您同时段的 {autoCancelled} 条其他房间候补" : "")}。",
            "bookings", newBookingId.ToString());
        if (!directApprove) {
            NotifyBookingReviewers(created, "候补确认预约待审核",
                $"{w.Owner} 确认候补 {RoomLabel(w.Room)}（{w.Date:yyyy-MM-dd} {FormatClock(w.Start)}-{FormatClock(w.End)}），请及时审核。", now);
        }
        RecordAudit(caller.Name, caller.Role, "waitlist.confirm", "booking", newBookingId.ToString(),
            $"确认候补递补 {RoomLabel(w.Room)} ({w.Date:yyyy-MM-dd} {FormatClock(w.Start)}-{FormatClock(w.End)}) -> {finalStatus}");
        return (created, autoCancelled);
    }

    public bool IsRepairCurrentlyOrFutureActive(Repair r, DateTimeOffset now) {
        if (!IsRepairBlockingStatus(r.Status)) return false;
        if (string.Equals(r.ImpactScope, "none", StringComparison.OrdinalIgnoreCase)) return false;
        // B8: 超期工单不静默解除封锁，直至维修专员完工进入「待验收」或取消/驳回
        return true;
    }

    public bool IsRoomInMaintenanceOverlap(string room, DateOnly date, int start, int end, DateTimeOffset now) {
        var slotStart = SlotTimestamp(date, start);
        var slotEnd = SlotTimestamp(date, end);
        return Repairs.Any(r => {
            if (!IsRepairBlockingStatus(r.Status)) return false;
            var scope = NormalizeImpactScope(r.ImpactScope, r.Room);
            if (scope == "none") return false;
            bool matchRoom = scope == "building"
                ? Rooms.Any(x => x.Id == room && x.Building == r.Building)
                : (r.Room == room || (r.Room == "" && Rooms.Any(x => x.Id == room && x.Building == r.Building)));
            if (!matchRoom) return false;
            if (CampusClock.TryParseExpectedEnd(r.ExpectedEnd, out var exp)) {
                // 未超期按 [now, exp) 封锁；已超期不静默解封，持续封锁当前/未来时段直至完工
                if (exp > now) return slotEnd > now && slotStart < exp;
                return slotEnd > now;
            }
            return slotEnd > now;
        });
    }

    public bool IsRoomInMaintenanceAt(string room, DateOnly date, int start, DateTimeOffset now) =>
        IsRoomInMaintenanceOverlap(room, date, start, start + 1, now);

    /// H3: 统一委托至唯一可用性引擎 EvaluateRoomAvailability（彻底消灭多处平行判断）。
    public bool Conflict(string room, DateOnly date, int start, int end, DateTimeOffset now, Guid? skip = null) =>
        !EvaluateRoomAvailability(room, date, start, end, now, requestedSeats: 1, skipBookingId: skip).Available;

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
            var now = CampusClock.Now;
            var classStudents = Users
                .Where(u => u.Role == "student" && string.Equals(u.ClassId, normalized.Id, StringComparison.OrdinalIgnoreCase))
                .Select(u => u.Name)
                .ToHashSet(StringComparer.OrdinalIgnoreCase);
            var transferredPending = Bookings
                .Where(b => classStudents.Contains(b.Owner) && EffectiveBookingStatus(b, now) == "待审核")
                .ToList();
            if (transferredPending.Count > 0) {
                NotifyBookingReviewers(transferredPending[0], "班级转入本院待审预约交接提醒",
                    $"班级「{normalized.Name}」转入「{newDeptName}」，该班当前有 {transferredPending.Count} 条学生预约申请待审核。", now);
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
        bool targetBookable = BookableRoomKinds.Contains(kindTrim) && Buildings.Any(b => b.Id == r.Building && b.Kind == "教学");
        var modeTrim = NormalizeRoomBookingMode(r.BookingMode, kindTrim, targetBookable);

        if (id != "") {
            Store.Check(id.Length is >= 2 and <= 64, "教室 ID 需 2 至 64 字");
            var existingIdx = Rooms.FindIndex(x => string.Equals(x.Id, id, StringComparison.OrdinalIgnoreCase));
            var canonicalId = existingIdx >= 0 ? Rooms[existingIdx].Id : id;
            var dup = Rooms.FirstOrDefault(x =>
                !string.Equals(x.Id, canonicalId, StringComparison.OrdinalIgnoreCase)
                && x.Building == r.Building
                && string.Equals(x.Name, nameTrim, StringComparison.OrdinalIgnoreCase));
            Store.Check(dup == null, $"同一建筑下教室编号重复：{nameTrim}");
            var normalized = new Room(canonicalId, r.Building, r.Floor, nameTrim, r.Capacity, kindTrim, eqTrim, modeTrim);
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
            var updated = new Room(duplicate.Id, r.Building, r.Floor, nameTrim, r.Capacity, kindTrim, eqTrim, modeTrim);
            if (Rooms[dupIdx] == updated) return false;
            Rooms[dupIdx] = updated;
            return true;
        }
        Rooms.Add(new Room(Guid.NewGuid().ToString(), r.Building, r.Floor, nameTrim, r.Capacity, kindTrim, eqTrim, modeTrim));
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

    public (Course Saved, bool WasIdempotentSkip, bool ScheduleChanged) UpsertCourse(CourseInput f, bool sendIndividualNotifications, DateTimeOffset? nowOverride = null) {
        var now = nowOverride ?? CampusClock.Now;
        var today = DateOnly.FromDateTime(now.ToOffset(CampusClock.ZoneOffset).DateTime);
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
        // A18: 排课优先级高于待审预约——仅已通过预约需先协调撤销，待审核/需补充预约与候补在排课落库后自动退回并通知申请人！
        Store.Check(
            !Bookings.Any(x => x.Room == roomId && x.Date >= today && x.Start < f.End && x.End > f.Start
                && EffectiveBookingStatus(x, now) == "已通过" && !BookingEnded(x, now)
                && IsCourseActiveOnDate(candidateForBookingCheck, x.Date)),
            "教室时段冲突：该教室在对应教学周日期已有已通过生效预约，请先撤销或改期后再排课");

        // 2. Same teacher conflict (week-aware & odd/even-aware!)
        Store.Check(
            !Courses.Any(x => x.Id != excludeId && string.Equals(x.TeacherId, teacherId, StringComparison.OrdinalIgnoreCase) && x.Day == f.Day && x.Start < f.End && x.End > f.Start && WeeksOverlap(startWeek, endWeek, weekType, x.StartWeek, x.EndWeek, x.WeekType)),
            $"任课教师冲突：{teacherDisplay}（{teacherId}）在该周次与时段已有授课安排");

        // 3. Same class conflict (week-aware & odd/even-aware!)
        Store.Check(
            !Courses.Any(x => x.Id != excludeId && string.Equals(x.ClassId, classId, StringComparison.OrdinalIgnoreCase) && x.Day == f.Day && x.Start < f.End && x.End > f.Start && WeeksOverlap(startWeek, endWeek, weekType, x.StartWeek, x.EndWeek, x.WeekType)),
            $"班级课表冲突：{cls.Name}（{classId}）在该周次与时段已有其他课程");

        // A18: 校验全部通过后，自动退回与本课程时段重叠的待审核/需补充预约与候补，避免待审预约挡排课
        for (int bi = 0; bi < Bookings.Count; bi++) {
            var bk = Bookings[bi];
            if (bk.Room != roomId || bk.Date < today || bk.Start >= f.End || bk.End <= f.Start) continue;
            var bSt = EffectiveBookingStatus(bk, now);
            if (bSt is not ("待审核" or "需补充说明")) continue;
            if (!IsCourseActiveOnDate(candidateForBookingCheck, bk.Date)) continue;
            var preemptReason = $"因教学排课《{nameTrim}》优先占用已自动退回";
            Bookings[bi] = bk with { Status = "因排课取消", ReviewReason = preemptReason };
            RecordBookingEvent("booking", bk.Id, "preempt_course", bSt, "因排课取消", "system", "system", preemptReason, now);
            TryNotifyUser(bk.Owner, "booking", "待审预约因教学排课优先已自动退回",
                $"您申请的 {RoomLabel(bk.Room)}（{bk.Date:yyyy-MM-dd} {FormatClock(bk.Start)}-{FormatClock(bk.End)}）{preemptReason}，请另选空闲教室或时段。",
                "bookings", bk.Id.ToString());
        }
        for (int wi = 0; wi < Waitlists.Count; wi++) {
            var wl = Waitlists[wi];
            if (wl.Room != roomId || wl.Date < today || wl.Start >= f.End || wl.End <= f.Start) continue;
            if (wl.Status is not ("候补中" or "待确认递补")) continue;
            if (!IsCourseActiveOnDate(candidateForBookingCheck, wl.Date)) continue;
            var prevSt = wl.Status;
            Waitlists[wi] = wl with { Status = "已失效", OfferedUntil = "", SkipReason = $"因教学排课《{nameTrim}》占用已失效" };
            RecordBookingEvent("waitlist", wl.Id, "preempt_course", prevSt, "已失效", "system", "system", $"因教学排课《{nameTrim}》占用", now);
            TryNotifyUser(wl.Owner, "booking", "候补因教学排课已失效",
                $"您候补的 {RoomLabel(wl.Room)}（{wl.Date:yyyy-MM-dd} {FormatClock(wl.Start)}-{FormatClock(wl.End)}）因新增课程《{nameTrim}》占用已自动失效。",
                "bookings", wl.Id.ToString());
        }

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
        BackupBeforeStage2Migration();
        BackupBeforeStage3Migration();
        BackupBeforeStage4Migration();
        BackupBeforeStage5Migration();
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

    /// Stage 5 公告多目标受众与统一通知中心迁移前自动快照及逻辑备份（§5.1 / §8.8 / H5）。
    void BackupBeforeStage5Migration() {
        var pending = db.Transaction(false, () => {
            var st = Load();
            return st.Users.Count > 0 && st.GetMeta("migration.stage5AnnouncementApplied") != "1" ? st : null;
        });
        if (pending == null) return;
        var snap = TryCreateAutoSnapshot("pre-stage5-announce");
        Console.WriteLine(snap != null
            ? $"[迁移] Stage 5 公告与通知中心迁移前已自动快照：{snap}"
            : "[迁移] 当前为 MySQL 模式，正在导出 Stage 5 迁移前公告与通知逻辑备份 JSON");
        try {
            var backupPayload = new {
                createdAt = CampusClock.Now.ToString("O", CultureInfo.InvariantCulture),
                announcements = pending.Announcements,
                notifications = pending.Notifications
            };
            var path = Path.Combine(snapshotsDir, $"stage5-pre-announce-{CampusClock.Now:yyyyMMdd-HHmmss}.json");
            File.WriteAllText(path, JsonSerializer.Serialize(backupPayload, new JsonSerializerOptions { WriteIndented = true }));
        } catch (Exception ex) {
            Console.Error.WriteLine($"[迁移警告] 写出 Stage 5 逻辑备份失败：{ex.Message}");
        }
    }

    /// Stage 4 报修工单 9 态状态机与处理人字段迁移前自动快照及逻辑备份（§5.1 / H5）。
    void BackupBeforeStage4Migration() {
        var pending = db.Transaction(false, () => {
            var st = Load();
            return st.Users.Count > 0 && st.GetMeta("migration.stage4RepairWorkflowApplied") != "1" ? st : null;
        });
        if (pending == null) return;
        var snap = TryCreateAutoSnapshot("pre-stage4-repair");
        Console.WriteLine(snap != null
            ? $"[迁移] Stage 4 报修闭环迁移前已自动快照：{snap}"
            : "[迁移] 当前为 MySQL 模式，正在导出 Stage 4 迁移前报修工单逻辑备份 JSON");
        try {
            var backupPayload = new {
                createdAt = CampusClock.Now.ToString("O", CultureInfo.InvariantCulture),
                repairs = pending.Repairs.Select(r => r with { PhotoData = "" })
            };
            var path = Path.Combine(snapshotsDir, $"stage4-pre-repair-{CampusClock.Now:yyyyMMdd-HHmmss}.json");
            File.WriteAllText(path, JsonSerializer.Serialize(backupPayload, new JsonSerializerOptions { WriteIndented = true }));
        } catch (Exception ex) {
            Console.Error.WriteLine($"[迁移警告] 写出 Stage 4 逻辑备份失败：{ex.Message}");
        }
    }

    /// Stage 3 预约容量模型与扩展字段迁移前自动落快照及 JSON 逻辑备份（同时保护 SQLite 与 MySQL，§5.1 / H5）。
    void BackupBeforeStage3Migration() {
        var pending = db.Transaction(false, () => {
            var st = Load();
            return st.Users.Count > 0 && st.GetMeta("migration.stage3BookingModelApplied") != "1" ? st : null;
        });
        if (pending == null) return;
        var snap = TryCreateAutoSnapshot("pre-stage3-booking");
        Console.WriteLine(snap != null
            ? $"[迁移] Stage 3 预约容量模型迁移前已自动快照：{snap}"
            : "[迁移] 当前为 MySQL 模式，正在导出 Stage 3 迁移前房间/预约/候补逻辑备份 JSON");
        try {
            var backupPayload = new {
                createdAt = CampusClock.Now.ToString("O", CultureInfo.InvariantCulture),
                rooms = pending.Rooms,
                bookings = pending.Bookings,
                waitlists = pending.Waitlists
            };
            var path = Path.Combine(snapshotsDir, $"stage3-pre-booking-{CampusClock.Now:yyyyMMdd-HHmmss}.json");
            File.WriteAllText(path, JsonSerializer.Serialize(backupPayload, new JsonSerializerOptions { WriteIndented = true }));
        } catch (Exception ex) {
            Console.Error.WriteLine($"[迁移警告] 写出 Stage 3 逻辑备份失败：{ex.Message}");
        }
    }

    /// Stage 2 权限授权物化与 Users.Permissions 退役前自动落快照及 JSON 逻辑备份（同时保护 SQLite 与 MySQL，§5.1 / §8.8）。
    void BackupBeforeStage2Migration() {
        var pending = db.Transaction(false, () => {
            var st = Load();
            return st.Users.Count > 0 && st.GetMeta("migration.stage2GrantsApplied") != "1" ? st : null;
        });
        if (pending == null) return;
        var snap = TryCreateAutoSnapshot("pre-stage2-rbac");
        Console.WriteLine(snap != null
            ? $"[迁移] Stage 2 权限授权物化迁移前已自动快照：{snap}"
            : "[迁移] 当前为 MySQL 模式，正在导出 Stage 2 迁移前账号权限逻辑备份 JSON");
        try {
            var backupPayload = new {
                createdAt = CampusClock.Now.ToString("O", CultureInfo.InvariantCulture),
                accountDepartments = pending.AccountDepartments,
                users = pending.Users.Select(u => new { u.Name, u.Role, u.RealName, u.ClassId, u.Permissions, u.Status })
            };
            var path = Path.Combine(snapshotsDir, $"stage2-pre-rbac-{CampusClock.Now:yyyyMMdd-HHmmss}.json");
            File.WriteAllText(path, JsonSerializer.Serialize(backupPayload, new JsonSerializerOptions { WriteIndented = true }));
        } catch (Exception ex) {
            Console.Error.WriteLine($"[迁移警告] 写出 Stage 2 逻辑备份失败：{ex.Message}");
        }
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

        var seedNow = CampusClock.Now;
        foreach (var u in state.Users) {
            state.SyncPresetPermissionGrants(u, seedNow);
        }
        state.SetMeta("migration.stage2GrantsApplied", "1");
        MigrateStage3BookingModel(state);
        MigrateStage4RepairWorkflow(state);
        MigrateStage5AnnouncementsAndNotifications(state);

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
        if (MigrateStage2PermissionGrants(state)) {
            changed = true;
        }
        if (MigrateStage3BookingModel(state)) {
            changed = true;
        }
        if (MigrateStage4RepairWorkflow(state)) {
            changed = true;
        }
        if (MigrateStage5AnnouncementsAndNotifications(state)) {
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

    /// Stage 2 (§2.5 / §8.8 / H1): 将角色预设 ∪ 历史自定义 Users.Permissions 物化至唯一真源 PermissionGrants 表，做有效权限比对后清空 Users.Permissions 杜绝双源分叉。
    public static bool MigrateStage2PermissionGrants(State state) {
        var now = CampusClock.Now;
        bool firstRun = state.GetMeta("migration.stage2GrantsApplied") != "1";
        bool hasResidualCsvPerms = state.Users.Any(u => !string.IsNullOrWhiteSpace(u.Permissions));
        if (!firstRun && !hasResidualCsvPerms) return false;

        var legacyByUser = state.Users.ToDictionary(
            u => u.Name,
            u => State.LegacyEffectivePermissions(u).Where(p => p != "*").ToHashSet(StringComparer.OrdinalIgnoreCase),
            StringComparer.OrdinalIgnoreCase);

        for (int i = 0; i < state.Users.Count; i++) {
            var u = state.Users[i];
            var csvPerms = (u.Permissions ?? "")
                .Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                .Select(x => x.ToLowerInvariant())
                .Where(x => State.PermissionRegistryByKey.ContainsKey(x))
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToArray();

            if (firstRun || !state.PermissionGrants.Any(g => string.Equals(g.AccountId, u.Name, StringComparison.OrdinalIgnoreCase) && g.Source == "preset")) {
                state.SyncPresetPermissionGrants(u, now);
            }

            if (csvPerms.Length > 0 && u.Role != "admin") {
                foreach (var perm in csvPerms) {
                    var def = State.PermissionRegistryByKey[perm];
                    if (def.AdminOnly) continue;
                    // 若当前预设已覆盖全校或本院，无需重复写冗余行；否则按平滑迁移规则先以 manual@global 物化并进入治理核对报告
                    if (!state.HasPermission(u, perm, "any", "", now)) {
                        state.UpsertManualPermissionGrant(u.Name, perm, "global", "", "", deny: false, "migration", "Stage 2 历史自定义权限平滑迁移（待管理员确认范围）", now);
                    }
                }
            }

            // 单一事实来源（H1）：物化完成后清空 Users.Permissions，后续只读只写 PermissionGrants
            if (!string.IsNullOrEmpty(u.Permissions)) {
                state.Users[i] = u with { Permissions = "" };
            }
        }

        state.SetMeta("migration.stage2GrantsApplied", "1");

        if (firstRun) {
            int exactMatches = 0;
            var intentionalDiffs = new List<string>();
            foreach (var u in state.Users) {
                var before = legacyByUser[u.Name];
                var after = state.EffectivePermissionSummary(u, now)
                    .Where(p => p != "*" && State.LegacyValidPermissions.Contains(p, StringComparer.OrdinalIgnoreCase))
                    .ToHashSet(StringComparer.OrdinalIgnoreCase);
                if (before.SetEquals(after)) {
                    exactMatches++;
                } else {
                    var removed = before.Except(after, StringComparer.OrdinalIgnoreCase).ToArray();
                    var added = after.Except(before, StringComparer.OrdinalIgnoreCase).ToArray();
                    intentionalDiffs.Add($"{u.Name}({u.Role}):-[{string.Join(",", removed)}]+[{string.Join(",", added)}]");
                }
            }
            var parityReport = $"核对总账号={state.Users.Count}，存量7权限完全一致={exactMatches}，按设计预期收窄/范围化={intentionalDiffs.Count}"
                + (intentionalDiffs.Count > 0 ? $"（{string.Join("；", intentionalDiffs.Take(8))}）" : "");
            state.SetMeta("migration.stage2ParitySummary", parityReport);
            state.RecordAudit("system", "admin", "migration.stage2_permission_grants", "system", "stage2",
                $"完成 Stage 2 PermissionGrants 单一真源迁移与 Users.Permissions 退役：{parityReport}");
        }
        return true;
    }

    /// Stage 3 (A1-A30 / H1 / §5.8): 回填 Rooms.BookingMode 唯一真源（图书馆/自习室->seat，教室/研讨室->exclusive），豁免存量已结束预约不追溯爽约，并生成存量冲突核对摘要。
    public static bool MigrateStage3BookingModel(State state) {
        var now = CampusClock.Now;
        bool firstRun = state.GetMeta("migration.stage3BookingModelApplied") != "1";
        bool changed = false;
        int seatRooms = 0, exclusiveRooms = 0, backfilledRooms = 0;

        for (int i = 0; i < state.Rooms.Count; i++) {
            var r = state.Rooms[i];
            var targetMode = state.EffectiveRoomBookingMode(r);
            if (targetMode == "seat") seatRooms++;
            else if (targetMode == "exclusive") exclusiveRooms++;
            if (r.BookingMode != targetMode) {
                state.Rooms[i] = r with { BookingMode = targetMode };
                backfilledRooms++;
                changed = true;
            }
        }

        // §5.8 新规则默认不追溯存量：将 Stage 3 启用前已通过的历史预约标记 CheckedInAt="migrated" 避免误判爽约
        int exemptedLegacyBookings = 0;
        var legacyConflicts = new List<string>();
        var today = DateOnly.FromDateTime(now.ToOffset(CampusClock.ZoneOffset).DateTime);
        for (int i = 0; i < state.Bookings.Count; i++) {
            var b = state.Bookings[i];
            var next = b;
            if (next.AttendeeCount < 1) {
                next = next with { AttendeeCount = 1 };
            }
            if (firstRun && next.Status == "已通过" && string.IsNullOrEmpty(next.CheckedInAt)) {
                next = next with { CheckedInAt = "migrated" };
                exemptedLegacyBookings++;
            }
            if (firstRun && next.Date >= today && next.Status == "已通过") {
                var rm = state.Rooms.FirstOrDefault(r => r.Id == next.Room);
                if (rm != null) {
                    if (next.Start < state.OpenStartMinutes || next.End > state.OpenEndMinutes) {
                        legacyConflicts.Add($"{state.RoomLabel(next.Room)} {next.Date:yyyy-MM-dd} {State.FormatClock(next.Start)}-{State.FormatClock(next.End)}（超出开放时段，已保留存量）");
                    } else if ((next.End - next.Start) > state.MaxBookingMinutes) {
                        legacyConflicts.Add($"{state.RoomLabel(next.Room)} {next.Date:yyyy-MM-dd}（单次时长 {next.End - next.Start} 分钟超出上限，已保留存量）");
                    }
                }
            }
            if (next != b) {
                state.Bookings[i] = next;
                changed = true;
            }
        }
        for (int i = 0; i < state.Waitlists.Count; i++) {
            if (state.Waitlists[i].AttendeeCount < 1) {
                state.Waitlists[i] = state.Waitlists[i] with { AttendeeCount = 1 };
                changed = true;
            }
        }

        if (firstRun) {
            state.SetMeta("migration.stage3BookingModelApplied", "1");
            var summary = $"按座空间={seatRooms}间，包场独占空间={exclusiveRooms}间，回填房间={backfilledRooms}间，存量已通过免追溯爽约={exemptedLegacyBookings}条，存量未来预约与新规则差异={legacyConflicts.Count}条"
                + (legacyConflicts.Count > 0 ? $"（{string.Join("；", legacyConflicts.Take(5))}）" : "");
            state.SetMeta("migration.stage3Summary", summary);
            state.RecordAudit("system", "admin", "migration.stage3_booking_model", "system", "stage3",
                $"完成 Stage 3 预约容量模型与状态机迁移：{summary}");
            changed = true;
        }
        return changed;
    }

    /// Stage 4 (D3 / B1-B13 / §8.8): 存量报修工单影响范围、评价来源与未指派清单化回填（绝不静默自动认领存量工单）。
    public static bool MigrateStage4RepairWorkflow(State state) {
        bool firstRun = state.GetMeta("migration.stage4RepairWorkflowApplied") != "1";
        bool changed = false;
        int unmappedCategoryCount = 0;
        int unassignedOpenCount = 0;

        for (int i = 0; i < state.Repairs.Count; i++) {
            var r = state.Repairs[i];
            var next = r;
            var scope = State.NormalizeImpactScope(r.ImpactScope, r.Room);
            if (next.ImpactScope != scope) next = next with { ImpactScope = scope };
            if (next.Version < 1) next = next with { Version = 1 };
            if (next.Rating > 0 && string.IsNullOrEmpty(next.RatingSource)) {
                next = next with { RatingSource = "reporter" };
            }
            if (!State.StandardRepairCategories.Contains(next.Category)) {
                unmappedCategoryCount++;
            }
            if (!State.IsRepairTerminal(next.Status) && string.IsNullOrEmpty(next.AssigneeId)) {
                unassignedOpenCount++;
            }
            if (next != r) {
                state.Repairs[i] = next;
                changed = true;
            }
        }
        if (firstRun) {
            state.SetMeta("migration.stage4RepairWorkflowApplied", "1");
            var summary = $"存量工单={state.Repairs.Count}条，待人工指派/认领未完结工单={unassignedOpenCount}条，非标准分类={unmappedCategoryCount}条";
            state.SetMeta("migration.stage4Summary", summary);
            state.RecordAudit("system", "admin", "migration.stage4_repair_workflow", "system", "stage4",
                $"完成 Stage 4 报修认领锁定与九态状态机迁移：{summary}");
            changed = true;
        }
        return changed;
    }

    /// Stage 5 (§8.6-§8.8 / B14-B25): 存量 all 公告迁为 allLoggedIn（收紧访客可见）、补建 TargetsJson 与受众快照、回填历史通知 RefType/ResolvedAt。
    public static bool MigrateStage5AnnouncementsAndNotifications(State state) {
        bool firstRun = state.GetMeta("migration.stage5AnnouncementApplied") != "1";
        bool changed = false;
        var now = CampusClock.Now;
        int migratedAllToLoggedIn = 0;
        int snapshotsBuilt = 0;
        int needsFixGrades = 0;
        int resolvedLegacyNotifs = 0;

        var validGrades = state.Classes
            .Where(c => c.Active == 1 && !string.IsNullOrWhiteSpace(c.Grade))
            .Select(c => c.Grade.Trim())
            .ToHashSet(StringComparer.OrdinalIgnoreCase);

        for (int i = 0; i < state.Announcements.Count; i++) {
            var a = state.Announcements[i];
            var next = a;

            if (string.IsNullOrWhiteSpace(next.TargetsJson)) {
                var rawScope = (next.TargetScope ?? "all").Trim().ToLowerInvariant();
                if (rawScope is "" or "all") {
                    rawScope = "allLoggedIn";
                    migratedAllToLoggedIn++;
                } else if (rawScope == "allloggedin") {
                    rawScope = "allLoggedIn";
                }
                var tIds = rawScope is "public" or "allLoggedIn" || string.IsNullOrWhiteSpace(next.TargetValue)
                    ? Array.Empty<string>()
                    : [next.TargetValue.Trim()];
                if (rawScope == "grade" && tIds.Length > 0 && !validGrades.Contains(tIds[0])) {
                    needsFixGrades++;
                    if (firstRun && !string.IsNullOrEmpty(next.AuthorId)) {
                        state.Notify(next.AuthorId, "system", "历史年级公告目标待修正",
                            $"您发布的公告《{next.Title}》目标年级「{tIds[0]}」未匹配当前在册班级年级，系统已保持收紧状态（不扩大可见范围），请前往公告页重新选择有效年级。",
                            "announcements", next.Id.ToString(), refType: "announcement", refId: next.Id.ToString(),
                            dedupKey: $"ann-grade-fix:{next.Id}", isTodo: true, nowOverride: now);
                    }
                }
                var targets = new[] { new AnnouncementTarget(rawScope, tIds) };
                next = next with {
                    TargetScope = rawScope,
                    TargetsJson = State.SerializeAnnouncementTargets(targets)
                };
            }

            if (string.IsNullOrWhiteSpace(next.Status) || next.Status == "published") {
                var derived = state.EffectiveAnnouncementStatus(next, now);
                if (next.Status != derived) next = next with { Status = derived };
            }

            if (string.IsNullOrWhiteSpace(next.PinScope)) {
                var effTargets = State.EffectiveAnnouncementTargets(next);
                next = next with { PinScope = State.DefaultPinScopeForTargets(effTargets) };
            }
            if (next.Pinned == 1 && string.IsNullOrWhiteSpace(next.PinExpiresAt)) {
                next = next with { PinExpiresAt = next.Created.AddDays(State.MaxPinDays).ToString("O", CultureInfo.InvariantCulture) };
            }
            if (next.Version < 1) next = next with { Version = 1 };

            var effStatus = state.EffectiveAnnouncementStatus(next, now);
            if (effStatus == "published" && string.IsNullOrWhiteSpace(next.NotifiedAt)) {
                next = next with { NotifiedAt = next.Created.ToString("O", CultureInfo.InvariantCulture) };
            }

            var aidStr = next.Id.ToString();
            if (effStatus == "published" && !state.AnnouncementAudiences.Any(x => string.Equals(x.AnnouncementId, aidStr, StringComparison.OrdinalIgnoreCase))) {
                var aud = state.ResolveAnnouncementAudience(State.EffectiveAnnouncementTargets(next), excludeAccountId: next.AuthorId, nowOverride: now);
                foreach (var u in aud) {
                    state.AnnouncementAudiences.Add(new AnnouncementAudience($"{aidStr}:{u.Name.ToLowerInvariant()}", aidStr, u.Name, now));
                }
                next = next with { AudienceCount = aud.Count };
                snapshotsBuilt++;
            }

            if (next != a) {
                state.Announcements[i] = next;
                changed = true;
            }
        }

        // Backfill RefType/RefId and ResolvedAt for existing notifications whose entities are already terminal/ended
        var bookingById = state.Bookings.DistinctBy(b => b.Id).ToDictionary(b => b.Id);
        var waitlistById = state.Waitlists.DistinctBy(w => w.Id).ToDictionary(w => w.Id);
        var repairById = state.Repairs.DistinctBy(r => r.Id).ToDictionary(r => r.Id);
        var annById = state.Announcements.DistinctBy(a => a.Id).ToDictionary(a => a.Id);

        for (int i = 0; i < state.Notifications.Count; i++) {
            var n = state.Notifications[i];
            var next = n;
            if (string.IsNullOrEmpty(next.RefType)) {
                var rt = next.Kind switch {
                    "announce" => "announcement",
                    "repair" => "repair",
                    "booking" => Guid.TryParse(next.TargetId, out var wid) && waitlistById.ContainsKey(wid) ? "waitlist" : "booking",
                    "course" => "course",
                    _ => "system"
                };
                next = next with { RefType = rt, RefId = string.IsNullOrEmpty(next.RefId) ? next.TargetId : next.RefId };
            }
            if (string.IsNullOrEmpty(next.Priority)) next = next with { Priority = "normal" };
            if (next.IsRead == 1 && string.IsNullOrEmpty(next.ReadAt)) {
                next = next with { ReadAt = next.Created.ToString("O", CultureInfo.InvariantCulture) };
            }
            if (string.IsNullOrEmpty(next.ResolvedAt)) {
                bool shouldResolve = false;
                if (State.NotificationExpired(next, bookingById, waitlistById, now)) {
                    shouldResolve = true;
                } else if (next.RefType == "repair" && Guid.TryParse(next.RefId, out var rid)) {
                    if (!repairById.TryGetValue(rid, out var rep) || State.IsRepairTerminal(rep.Status)) {
                        shouldResolve = true;
                    }
                } else if (next.RefType == "announcement" && Guid.TryParse(next.RefId, out var aid)) {
                    if (!annById.TryGetValue(aid, out var an) || state.EffectiveAnnouncementStatus(an, now) is "offline" or "deleted") {
                        shouldResolve = true;
                    }
                }
                if (shouldResolve) {
                    next = next with { ResolvedAt = now.ToString("O", CultureInfo.InvariantCulture) };
                    resolvedLegacyNotifs++;
                }
            }
            if (next != n) {
                state.Notifications[i] = next;
                changed = true;
            }
        }

        if (firstRun) {
            state.SetMeta("migration.stage5AnnouncementApplied", "1");
            var summary = $"存量全校公告转allLoggedIn={migratedAllToLoggedIn}条，补建受众快照={snapshotsBuilt}条，异常年级待修正={needsFixGrades}条，历史通知自动结清={resolvedLegacyNotifs}条";
            state.SetMeta("migration.stage5Summary", summary);
            state.RecordAudit("system", "admin", "migration.stage5_announce_notify", "system", "stage5",
                $"完成 Stage 5 公告受众合一与统一通知中心迁移：{summary}");
            changed = true;
        }
        return changed;
    }

    static State LoadFrom(ICampusDatabase source) => new() {
        Departments = source.Rows<Department>("Departments"),
        Users = source.Rows<Account>("Users"),
        AccountDepartments = source.Rows<AccountDepartment>("AccountDepartments"),
        PermissionGrants = source.Rows<PermissionGrant>("PermissionGrants"),
        PendingAdminActions = source.Rows<PendingAdminAction>("PendingAdminActions"),
        StudentRosters = source.Rows<StudentRoster>("StudentRosters"),
        RegistrationReviews = source.Rows<RegistrationReview>("RegistrationReviews"),
        CredentialIssues = source.Rows<CredentialIssue>("CredentialIssues"),
        UserSessions = source.Rows<UserSession>("UserSessions"),
        ProfileChangeRequests = source.Rows<ProfileChangeRequest>("ProfileChangeRequests"),
        Buildings = source.Rows<Building>("Buildings"),
        Rooms = source.Rows<Room>("Rooms"),
        Courses = source.Rows<Course>("Courses"),
        Bookings = source.Rows<Booking>("Bookings"),
        BookingEvents = source.Rows<BookingEvent>("BookingEvents"),
        BookingTemplates = source.Rows<BookingTemplate>("BookingTemplates"),
        Waitlists = source.Rows<WaitlistEntry>("Waitlists"),
        Repairs = source.Rows<Repair>("Repairs"),
        RepairEvents = source.Rows<RepairEvent>("RepairEvents"),
        RepairMessages = source.Rows<RepairMessage>("RepairMessages"),
        RepairFollowers = source.Rows<RepairFollower>("RepairFollowers"),
        RepairPhotos = source.Rows<RepairPhotoItem>("RepairPhotos"),
        Classes = source.Rows<SchoolClass>("Classes"),
        Announcements = source.Rows<Announcement>("Announcements"),
        AnnouncementAudiences = source.Rows<AnnouncementAudience>("AnnouncementAudiences"),
        AnnouncementReads = source.Rows<AnnouncementRead>("AnnouncementReads"),
        CalendarEvents = source.Rows<CalendarEvent>("CalendarEvents"),
        Notifications = source.Rows<NotificationItem>("Notifications"),
        NotificationPreferences = source.Rows<NotificationPreference>("NotificationPreferences"),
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
        PermissionGrants = [.. old.PermissionGrants],
        PendingAdminActions = [.. old.PendingAdminActions],
        StudentRosters = [.. old.StudentRosters],
        RegistrationReviews = [.. old.RegistrationReviews],
        CredentialIssues = [.. old.CredentialIssues],
        UserSessions = [.. old.UserSessions],
        ProfileChangeRequests = [.. old.ProfileChangeRequests],
        Buildings = [.. old.Buildings],
        Rooms = [.. old.Rooms],
        Courses = [.. old.Courses],
        Bookings = [.. old.Bookings],
        BookingEvents = [.. old.BookingEvents],
        BookingTemplates = [.. old.BookingTemplates],
        Waitlists = [.. old.Waitlists],
        Repairs = [.. old.Repairs],
        RepairEvents = [.. old.RepairEvents],
        RepairMessages = [.. old.RepairMessages],
        RepairFollowers = [.. old.RepairFollowers],
        RepairPhotos = [.. old.RepairPhotos],
        Classes = [.. old.Classes],
        Announcements = [.. old.Announcements],
        AnnouncementAudiences = [.. old.AnnouncementAudiences],
        AnnouncementReads = [.. old.AnnouncementReads],
        CalendarEvents = [.. old.CalendarEvents],
        Notifications = [.. old.Notifications],
        NotificationPreferences = [.. old.NotificationPreferences],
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

        var oldNotifPrefs = PruneDeleted("NotificationPreferences", old.NotificationPreferences, current.NotificationPreferences, x => x.Id);
        var oldNotifs = PruneDeleted("Notifications", old.Notifications, current.Notifications, x => x.Id);
        var oldEvacs = PruneDeleted("EvacuationPlans", old.EvacuationPlans, current.EvacuationPlans, x => x.Id);
        var oldWaits = PruneDeleted("Waitlists", old.Waitlists, current.Waitlists, x => x.Id);
        var oldBookingTemplates = PruneDeleted("BookingTemplates", old.BookingTemplates, current.BookingTemplates, x => x.Id);
        var oldBookingEvents = PruneDeleted("BookingEvents", old.BookingEvents, current.BookingEvents, x => x.Id);
        var oldBooks = PruneDeleted("Bookings", old.Bookings, current.Bookings, x => x.Id);
        var oldRepairPhotos = PruneDeleted("RepairPhotos", old.RepairPhotos, current.RepairPhotos, x => x.Id);
        var oldRepairFollowers = PruneDeleted("RepairFollowers", old.RepairFollowers, current.RepairFollowers, x => x.Id);
        var oldRepairMessages = PruneDeleted("RepairMessages", old.RepairMessages, current.RepairMessages, x => x.Id);
        var oldRepairEvents = PruneDeleted("RepairEvents", old.RepairEvents, current.RepairEvents, x => x.Id);
        var oldRepairs = PruneDeleted("Repairs", old.Repairs, current.Repairs, x => x.Id);
        var oldCourses = PruneDeleted("Courses", old.Courses, current.Courses, x => x.Id);
        var oldAnnReads = PruneDeleted("AnnouncementReads", old.AnnouncementReads, current.AnnouncementReads, x => x.Id);
        var oldAnnAuds = PruneDeleted("AnnouncementAudiences", old.AnnouncementAudiences, current.AnnouncementAudiences, x => x.Id);
        var oldAnns = PruneDeleted("Announcements", old.Announcements, current.Announcements, x => x.Id);
        var oldRooms = PruneDeleted("Rooms", old.Rooms, current.Rooms, x => x.Id);
        var oldAudits = PruneDeleted("AuditLogs", old.AuditLogs, current.AuditLogs, x => x.Id);
        var oldArchives = PruneDeleted("SemesterArchives", old.SemesterArchives, current.SemesterArchives, x => x.Id);
        var oldApiKeys = PruneDeleted("ApiKeys", old.ApiKeys, current.ApiKeys, x => x.Id);
        var oldProfileReqs = PruneDeleted("ProfileChangeRequests", old.ProfileChangeRequests, current.ProfileChangeRequests, x => x.Id);
        var oldUserSessions = PruneDeleted("UserSessions", old.UserSessions, current.UserSessions, x => x.Id);
        var oldCredIssues = PruneDeleted("CredentialIssues", old.CredentialIssues, current.CredentialIssues, x => x.Id);
        var oldRegReviews = PruneDeleted("RegistrationReviews", old.RegistrationReviews, current.RegistrationReviews, x => x.AccountId);
        var oldRosters = PruneDeleted("StudentRosters", old.StudentRosters, current.StudentRosters, x => x.Code);
        var oldPendingActions = PruneDeleted("PendingAdminActions", old.PendingAdminActions, current.PendingAdminActions, x => x.Id);
        var oldPermGrants = PruneDeleted("PermissionGrants", old.PermissionGrants, current.PermissionGrants, x => x.Id);
        var oldAccDepts = PruneDeleted("AccountDepartments", old.AccountDepartments, current.AccountDepartments, x => x.Id);
        var oldUsers = PruneDeleted("Users", old.Users, current.Users, x => x.Name);
        var oldDepts = PruneDeleted("Departments", old.Departments, current.Departments, x => x.Id);

        // Phase 2: Top-down upserts & remaining syncs so parent foreign keys always exist before child inserts
        db.Sync("Departments", oldDepts, current.Departments);
        db.Sync("Users", oldUsers, current.Users);
        db.Sync("AccountDepartments", oldAccDepts, current.AccountDepartments);
        db.Sync("PermissionGrants", oldPermGrants, current.PermissionGrants);
        db.Sync("PendingAdminActions", oldPendingActions, current.PendingAdminActions);
        db.Sync("StudentRosters", oldRosters, current.StudentRosters);
        db.Sync("RegistrationReviews", oldRegReviews, current.RegistrationReviews);
        db.Sync("CredentialIssues", oldCredIssues, current.CredentialIssues);
        db.Sync("UserSessions", oldUserSessions, current.UserSessions);
        db.Sync("ProfileChangeRequests", oldProfileReqs, current.ProfileChangeRequests);
        db.Sync("Classes", old.Classes, current.Classes);
        db.Sync("Buildings", old.Buildings, current.Buildings);
        db.Sync("Rooms", oldRooms, current.Rooms);
        db.Sync("Courses", oldCourses, current.Courses);
        db.Sync("Bookings", oldBooks, current.Bookings);
        db.Sync("BookingEvents", oldBookingEvents, current.BookingEvents);
        db.Sync("BookingTemplates", oldBookingTemplates, current.BookingTemplates);
        db.Sync("Waitlists", oldWaits, current.Waitlists);
        db.Sync("Repairs", oldRepairs, current.Repairs);
        db.Sync("RepairEvents", oldRepairEvents, current.RepairEvents);
        db.Sync("RepairMessages", oldRepairMessages, current.RepairMessages);
        db.Sync("RepairFollowers", oldRepairFollowers, current.RepairFollowers);
        db.Sync("RepairPhotos", oldRepairPhotos, current.RepairPhotos);
        db.Sync("Announcements", oldAnns, current.Announcements);
        db.Sync("AnnouncementAudiences", oldAnnAuds, current.AnnouncementAudiences);
        db.Sync("AnnouncementReads", oldAnnReads, current.AnnouncementReads);
        db.Sync("CalendarEvents", old.CalendarEvents, current.CalendarEvents);
        db.Sync("Notifications", oldNotifs, current.Notifications);
        db.Sync("NotificationPreferences", oldNotifPrefs, current.NotificationPreferences);
        db.Sync("EvacuationPlans", oldEvacs, current.EvacuationPlans);
        db.Sync("AuditLogs", oldAudits, current.AuditLogs);
        db.Sync("SemesterArchives", oldArchives, current.SemesterArchives);
        db.Sync("ApiKeys", oldApiKeys, current.ApiKeys);
        db.Sync("Meta", old.Meta, current.Meta);
    }

    sealed record SnapshotMetaEntry(string Kind, string Label, string CreatedAt);

    Dictionary<string, SnapshotMetaEntry> ReadSnapshotMetaUnlocked() {
        var metaPath = Path.Combine(snapshotsDir, "snapshot-meta.json");
        if (!File.Exists(metaPath)) return new(StringComparer.OrdinalIgnoreCase);
        try {
            var map = JsonSerializer.Deserialize<Dictionary<string, SnapshotMetaEntry>>(File.ReadAllText(metaPath));
            return map != null ? new(map, StringComparer.OrdinalIgnoreCase) : new(StringComparer.OrdinalIgnoreCase);
        } catch {
            return new(StringComparer.OrdinalIgnoreCase);
        }
    }

    void WriteSnapshotMetaUnlocked(Dictionary<string, SnapshotMetaEntry> map) {
        try {
            var metaPath = Path.Combine(snapshotsDir, "snapshot-meta.json");
            File.WriteAllText(metaPath, JsonSerializer.Serialize(map, new JsonSerializerOptions { WriteIndented = true }));
        } catch { }
    }

    // E4 + C16: WAL-safe atomic SQLite snapshot creation with explicit metadata sidecar (no filename-only retention)
    public (string Name, long SizeBytes, DateTimeOffset Created) CreateSnapshot(string? rawLabel, string? keepName = null, bool isAuto = false) {
        Check(db.SupportsFileSnapshot, "当前数据库模式（MySQL）请使用 mysqldump / 云数据库快照能力；SQLite 模式支持一键在线热快照");
        var cleanLabel = new string((rawLabel ?? "manual").Trim().ToLowerInvariant()
            .Select(ch => ch is (>= 'a' and <= 'z') or (>= '0' and <= '9') or '-' or '_' ? ch : '-')
            .ToArray()).Trim('-');
        if (cleanLabel.Length == 0) cleanLabel = "manual";
        if (cleanLabel.Length > 24) cleanLabel = cleanLabel[..24];
        bool autoFlag = isAuto || cleanLabel.StartsWith("pre-", StringComparison.OrdinalIgnoreCase);
        var now = CampusClock.Now;
        var stamp = now.ToString("yyyyMMdd-HHmmss-fff", CultureInfo.InvariantCulture);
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
            var meta = ReadSnapshotMetaUnlocked();
            meta[fileName] = new SnapshotMetaEntry(autoFlag ? "auto" : "manual", cleanLabel, now.ToString("O", CultureInfo.InvariantCulture));
            // 自动快照和手动快照各留最新 30 份：按元数据 kind 分类，不靠文件名猜测
            var existing = new DirectoryInfo(snapshotsDir).GetFiles("*.db").OrderByDescending(f => f.LastWriteTimeUtc).ToList();
            bool IsAutoFile(FileInfo f) => meta.TryGetValue(f.Name, out var m)
                ? string.Equals(m.Kind, "auto", StringComparison.OrdinalIgnoreCase)
                : f.Name.Contains("-pre-", StringComparison.OrdinalIgnoreCase);
            foreach (var group in existing.GroupBy(IsAutoFile)) {
                foreach (var oldFile in group.Skip(30)) {
                    if (keepName != null && string.Equals(oldFile.Name, keepName, StringComparison.OrdinalIgnoreCase)) continue;
                    try { oldFile.Delete(); meta.Remove(oldFile.Name); } catch { }
                }
            }
            WriteSnapshotMetaUnlocked(meta);
        }
        var info = new FileInfo(fullPath);
        return (fileName, info.Exists ? info.Length : 0, now);
    }

    public string? TryCreateAutoSnapshot(string label) {
        if (!db.SupportsFileSnapshot) return null;
        try {
            return CreateSnapshot(label, isAuto: true).Name;
        } catch (Exception ex) {
            Console.Error.WriteLine($"[自动快照警告] 创建 {label} 快照失败：{ex.Message}");
            return null;
        }
    }

    /// C16: MySQL 模式高危写操作（批量导入/学期归档）前导出逻辑备份 JSON 保护文件。
    public string? TryExportLogicalBackup(string label) {
        try {
            var st = db.Transaction(false, Load);
            var cleanLabel = new string((label ?? "backup").Trim().ToLowerInvariant()
                .Select(ch => ch is (>= 'a' and <= 'z') or (>= '0' and <= '9') or '-' or '_' ? ch : '-')
                .ToArray()).Trim('-');
            if (cleanLabel.Length == 0) cleanLabel = "backup";
            Directory.CreateDirectory(snapshotsDir);
            var fileName = $"mysql-{CampusClock.Now:yyyyMMdd-HHmmss-fff}-{cleanLabel}.json";
            var path = Path.Combine(snapshotsDir, fileName);
            var payload = new {
                createdAt = CampusClock.Now.ToString("O", CultureInfo.InvariantCulture),
                label = cleanLabel,
                departments = st.Departments,
                classes = st.Classes,
                buildings = st.Buildings,
                rooms = st.Rooms,
                courses = st.Courses,
                bookings = st.Bookings,
                waitlists = st.Waitlists,
                calendarEvents = st.CalendarEvents,
                announcements = st.Announcements,
                repairs = st.Repairs.Select(r => r with { PhotoData = "" })
            };
            File.WriteAllText(path, JsonSerializer.Serialize(payload, new JsonSerializerOptions { WriteIndented = true }));
            return fileName;
        } catch (Exception ex) {
            Console.Error.WriteLine($"[逻辑备份失败] MySQL 导出 {label} 失败：{ex.Message}");
            return null;
        }
    }

    public object[] ListSnapshots() {
        if (!Directory.Exists(snapshotsDir)) return [];
        Dictionary<string, SnapshotMetaEntry> meta;
        lock (gate) { meta = ReadSnapshotMetaUnlocked(); }
        return new DirectoryInfo(snapshotsDir)
            .GetFiles("*.db")
            .OrderByDescending(f => f.LastWriteTimeUtc)
            .Take(60)
            .Select(f => {
                meta.TryGetValue(f.Name, out var m);
                var kind = m?.Kind ?? (f.Name.Contains("-pre-", StringComparison.OrdinalIgnoreCase) ? "auto" : "manual");
                return (object)new {
                    name = f.Name,
                    kind,
                    label = m?.Label ?? "",
                    sizeBytes = f.Length,
                    createdAt = new DateTimeOffset(f.LastWriteTimeUtc, TimeSpan.Zero).ToOffset(CampusClock.ZoneOffset).ToString("O", CultureInfo.InvariantCulture)
                };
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

        // 权限授权与双人确认单属于安全域（C15）：沿用当前状态，绝不因快照回滚复活已收回的权限或作废中的复核单
        var restoredBuildingIds = restored.Buildings.Select(b => b.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var currentActiveAccountNames = currentByKey.Keys.ToHashSet(StringComparer.OrdinalIgnoreCase);
        restored.PermissionGrants = current.PermissionGrants
            .Where(g => currentActiveAccountNames.Contains(g.AccountId)
                && (g.Deny != 0
                    || g.ScopeType == "global"
                    || (g.ScopeType == "department" && restoredDeptIds.Contains(g.ScopeId))
                    || (g.ScopeType == "class" && restoredClassIds.Contains(g.ScopeId))
                    || (g.ScopeType == "building" && restoredBuildingIds.Contains(g.ScopeId))
                    || g.ScopeType == "repairCategory"))
            .ToList();
        restored.PendingAdminActions = [.. current.PendingAdminActions];
        restored.StudentRosters = current.StudentRosters
            .Where(sr => restoredClassIds.Contains(sr.ClassId))
            .ToList();
        restored.RegistrationReviews = [.. current.RegistrationReviews];
        restored.CredentialIssues = [.. current.CredentialIssues];
        restored.ProfileChangeRequests = [.. current.ProfileChangeRequests];
        // F-72 + C15: 快照恢复统一递增 SessionVersion 并吊销全部活跃设备会话，绝不复活旧会话
        var revokeIso = now.ToString("O", CultureInfo.InvariantCulture);
        restored.UserSessions = current.UserSessions
            .Select(s => string.IsNullOrEmpty(s.RevokedAt) ? s with { RevokedAt = revokeIso } : s)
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

        // 开放同步密钥与非业务安全配置（LLM 密钥、最新客户端版本号、Stage 2 权限迁移状态）沿用当前状态
        restored.ApiKeys = [.. current.ApiKeys];
        static bool IsPreservedOpsMeta(string key) =>
            key is "ops.llmApiKeyEnc" or "ops.llmApiKeyCleared" or "ops.latestAppVersion"
                or "migration.stage2GrantsApplied" or "migration.stage2ParitySummary";
        restored.Meta.RemoveAll(m => IsPreservedOpsMeta(m.Key));
        restored.Meta.AddRange(current.Meta.Where(m => IsPreservedOpsMeta(m.Key)));

        // 审计日志只增不抹：保留快照创建至回滚期间产生的全部审计记录
        restored.AuditLogs = current.AuditLogs
            .Concat(restored.AuditLogs)
            .DistinctBy(a => a.Id)
            .OrderBy(a => a.Created)
            .ToList();
    }

    public (string PreRestoreSnapshot, long Version) RestoreSnapshot(
        string name,
        string actor,
        bool singleAdminSelfConfirmed = false,
        Guid? confirmedPendingActionId = null,
        string? confirmedBy = null) {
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
                var now = CampusClock.Now;
                var current = Load();
                ApplySnapshotSecurityDomain(current, restored, now);
                string auditPrefix = singleAdminSelfConfirmed ? "[单管理员强审计自确认] " : "";
                if (confirmedPendingActionId.HasValue) {
                    var pIdx = restored.PendingAdminActions.FindIndex(p => p.Id == confirmedPendingActionId.Value);
                    if (pIdx >= 0) {
                        var pa = restored.PendingAdminActions[pIdx];
                        restored.PendingAdminActions[pIdx] = pa with {
                            Status = "confirmed",
                            ConfirmedBy = confirmedBy ?? actor,
                            ResolvedAt = now.ToString("O", CultureInfo.InvariantCulture)
                        };
                        auditPrefix = $"[双人复核生效 发起:{pa.RequestedBy} / 确认:{confirmedBy ?? actor}] ";
                    }
                }
                restored.RecordAudit(actor, "admin", "backup.restore", "snapshot", name,
                    $"{auditPrefix}管理员从快照「{name}」执行事务级数据回滚（回滚前自动保护快照：{safetySnap}），保留当前账号安全域、权限授权与审计日志并吊销全部用户会话");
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

    public string IssueLoginSession(Account u, HttpContext ctx) {
        var device = AuthHelper.DescribeDevice(ctx);
        var ip = AuthHelper.ClientIp(ctx);
        string sid = "";
        Change(s => {
            var created = s.CreateSessionRecord(u, device, ip, CampusClock.Now);
            sid = created.Id;
        }, bumpVersion: false);
        return sid;
    }

    public (Account? User, bool Valid, string EffectiveSid, bool NeedsCookieRenew) ValidateRequestSession(
        HttpContext ctx,
        string name,
        string svClaim,
        string? sidClaim) {
        var key = (name ?? "").Trim();
        if (key.Length == 0) return (null, false, "", false);
        var now = CampusClock.Now;

        Account? u = null;
        UserSession? hitSession = null;
        lock (gate) {
            db.Transaction(false, () => {
                u = db.Rows<Account>("Users").FirstOrDefault(x => string.Equals(x.Name, key, StringComparison.OrdinalIgnoreCase));
                if (u != null && !string.IsNullOrWhiteSpace(sidClaim)) {
                    hitSession = db.Rows<UserSession>("UserSessions")
                        .FirstOrDefault(x => string.Equals(x.Id, sidClaim.Trim(), StringComparison.OrdinalIgnoreCase)
                            && string.Equals(x.AccountId, u.Name, StringComparison.OrdinalIgnoreCase));
                }
                return true;
            });
        }

        ctx.Items["campus.user:" + key.ToLowerInvariant()] = u;
        if (u == null || u.SessionVersion.ToString(CultureInfo.InvariantCulture) != svClaim) {
            return (u, false, "", false);
        }
        var effStatus = u.EffectiveStatus;
        if (!u.IsActive && effStatus != "pending") {
            return (u, false, "", false);
        }

        // 1. 存量无 sid Cookie 兼容迁移（§2.2 C3：首次请求自动建会话行并换发带 sid 的 Cookie，不强制全员重登录）
        if (string.IsNullOrWhiteSpace(sidClaim)) {
            var migratedSid = IssueLoginSession(u, ctx);
            return (u, true, migratedSid, true);
        }

        // 2. 已签发 sid 的多端会话校验：单端吊销或到期立即 401
        if (hitSession == null || !string.IsNullOrEmpty(hitSession.RevokedAt) || hitSession.ExpiresAt <= now) {
            return (u, false, "", false);
        }

        bool touchNeeded = now - hitSession.LastSeenAt >= TimeSpan.FromMinutes(10);
        if (touchNeeded) {
            var ip = AuthHelper.ClientIp(ctx);
            var targetId = hitSession.Id;
            var role = u.Role;
            Change(s => {
                var idx = s.UserSessions.FindIndex(x => string.Equals(x.Id, targetId, StringComparison.OrdinalIgnoreCase));
                if (idx >= 0 && string.IsNullOrEmpty(s.UserSessions[idx].RevokedAt)) {
                    s.UserSessions[idx] = s.UserSessions[idx] with {
                        IpAddress = ip,
                        LastSeenAt = now,
                        ExpiresAt = now.AddDays(AuthHelper.SessionDaysForRole(role))
                    };
                    s.UnversionedMutations++;
                }
            }, bumpVersion: false);
        }

        return (u, true, hitSession.Id, touchNeeded);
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

    public static void Permit(bool ok, string msg) {
        if (!ok) throw new ForbiddenAccessException(msg);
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

    static readonly HashSet<string> CommonWeakPasswords = new(StringComparer.OrdinalIgnoreCase) {
        "12345678", "12345678a", "a1234567", "a12345678", "abc12345", "abcd1234", "abcdef12",
        "password1", "password12", "password123", "qwerty12", "qwerty123", "qazwsx12",
        "admin123", "admin1234", "admin12345", "admin123456", "pass1234", "pass12345",
        "1111111a", "0000000a", "8888888a", "6666666a"
    };

    public static string? ValidateStrongPassword(
        string? password,
        string role = "student",
        string? accountName = null,
        string? code = null,
        string label = "密码") {
        var pwd = password ?? "";
        int minLen = string.Equals(role, "admin", StringComparison.OrdinalIgnoreCase) ? 10 : 8;
        if (pwd.Length < minLen || pwd.Length > 128) {
            return $"{label}长度须为 {minLen} 至 128 位";
        }
        if (!HasLetterAndDigit(pwd)) {
            return $"{label}须同时包含英文字母和数字";
        }
        if (!string.IsNullOrWhiteSpace(accountName) && string.Equals(pwd, accountName.Trim(), StringComparison.OrdinalIgnoreCase)) {
            return $"{label}不能与登录账号相同";
        }
        if (!string.IsNullOrWhiteSpace(code) && string.Equals(pwd, code.Trim(), StringComparison.OrdinalIgnoreCase)) {
            return $"{label}不能与学号或工号相同";
        }
        if (CommonWeakPasswords.Contains(pwd)) {
            return $"{label}过于简单（属于常见弱口令），请更换更复杂的字母数字组合";
        }
        return null;
    }

    public static void StrongPassword(
        string? password,
        string role = "student",
        string? accountName = null,
        string? code = null,
        string label = "密码") {
        var err = ValidateStrongPassword(password, role, accountName, code, label);
        Check(err == null, err ?? $"{label}不符合强度要求");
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
