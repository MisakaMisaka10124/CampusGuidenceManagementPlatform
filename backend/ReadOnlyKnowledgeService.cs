using System.Globalization;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

// Physically isolated, strictly READ-ONLY Knowledge & Analytics Projection Service.
// Holds ZERO reference to Store, ICampusDatabase, or any write/mutation capability.
// Sensitive user fields (Salt, Hash, Phone, SessionVersion, ApiKeys, PhotoData) are
// NEVER projected into CampusReadOnlySnapshot.

sealed record RoBuilding(string Id, string Name, string Kind, int Floors, double X, double Z);
sealed record RoRoom(string Id, string Building, int Floor, string Name, int Capacity, string Kind, string Equipment, string BookingMode = "");
sealed record RoClass(string Id, string Name, string Grade, string Department);
sealed record RoCourse(string Id, string Room, int Day, int Start, int End, string Name, string ClassId, string TeacherId, string Teacher, int StartWeek, int EndWeek, int WeekType);
sealed record RoBooking(Guid Id, string Room, DateOnly Date, int Start, int End, string Purpose, string Owner, string Status, DateTimeOffset Created, int AttendeeCount = 1);
sealed record RoRepair(Guid Id, string Building, string Room, string Note, string Owner, DateTimeOffset Created, string Status, string ExpectedEnd, string Category, string Urgency, int Rating, string ImpactScope = "");
sealed record RoAnnouncement(Guid Id, string Title, string Body, string Author, DateTimeOffset Created, int Pinned, string TargetScope, string TargetValue);
sealed record RoCalendarEvent(Guid Id, string Title, DateOnly StartDate, DateOnly EndDate, string Kind);
sealed record RoTeacher(string Id, string RealName, string Code);

sealed record CampusReadOnlySnapshot(
    string SemesterName,
    DateOnly SemesterStart,
    int TotalWeeks,
    int ExamStartWeek,
    DateTimeOffset CampusNow,
    string CallerName,
    string CallerRole,
    string CallerClassId,
    bool CanReadAllBookings,
    bool CanReadAllRepairs,
    IReadOnlyList<RoBuilding> Buildings,
    IReadOnlyList<RoRoom> Rooms,
    IReadOnlyList<RoClass> Classes,
    IReadOnlyList<RoTeacher> Teachers,
    IReadOnlyList<RoCourse> Courses,
    IReadOnlyList<RoBooking> Bookings,
    IReadOnlyList<RoRepair> Repairs,
    IReadOnlyList<RoAnnouncement> Announcements,
    IReadOnlyList<RoCalendarEvent> CalendarEvents,
    int BookingAdvanceDays = 180,
    int OpenStartMinutes = 480,
    int OpenEndMinutes = 1350
);

sealed record LlmRuntimeConfig(bool Enabled, string Endpoint, string Model, string ApiKey);

sealed record AiStructuredItem(
    string Kind,
    string Id,
    string Title,
    string Subtitle,
    string BuildingId,
    string RoomId,
    double Score,
    string[] Reasons,
    string QueryDate = "",
    int QueryStart = 0,
    int QueryEnd = 0,
    string BookingMode = "",
    int RemainingSeats = 0,
    bool WaitlistOnly = false
);

sealed record AiQueryResult(
    string Answer,
    string Mode,
    bool Degraded,
    string DegradeReason,
    string Intent,
    bool Blocked,
    AiStructuredItem[] Items,
    string[] Citations,
    long ElapsedMs,
    string AnswerSource = "rule-engine",
    bool OutboundLlmUsed = false,
    string OutboundDisclosure = "",
    bool Validated = true
);

sealed record RoomRecommendRequest(
    string? Date,
    int? Start,
    int? End,
    int? MinSeats,
    bool NeedProjector,
    bool NeedBoard,
    string? FromBuildingId,
    string? EquipmentKeyword,
    int? Limit,
    bool IncludeWaitlist = false
);

sealed record CourseConflictRequest(
    string? CourseId,
    string Room,
    int Day,
    int Start,
    int End,
    string Name,
    string ClassId,
    string? TeacherId,
    string? Teacher,
    int? StartWeek,
    int? EndWeek,
    int? WeekType,
    string? RequiredEquipment,
    int? MinCapacity
);

sealed record CourseConflictItem(string Type, string Severity, string Detail, string ConflictingId);

sealed record RescheduleProposal(
    string Label,
    string Strategy,
    string Room,
    string RoomLabel,
    string BuildingId,
    int Day,
    int Start,
    int End,
    string Reason,
    int StartWeek,
    int EndWeek
);

sealed record CourseConflictAnalysis(
    bool HasConflict,
    CourseConflictItem[] Conflicts,
    RescheduleProposal[] Proposals
);

static partial class ReadOnlyKnowledgeService {
    static readonly HttpClient LlmHttp = new(new SocketsHttpHandler { AllowAutoRedirect = false, ConnectCallback = NetworkConfig.ConnectPublicOnlyAsync }) {
        Timeout = TimeSpan.FromMilliseconds(4500),
        MaxResponseContentBufferSize = MaxLlmResponseBytes
    };
    const int MaxLlmResponseBytes = 256 * 1024;

    static readonly (int Start, int End, string Label)[] StandardPeriods = [
        (480, 575, "第1-2节 (08:00-09:35)"),
        (600, 695, "第3-4节 (10:00-11:35)"),
        (840, 935, "第5-6节 (14:00-15:35)"),
        (960, 1055, "第7-8节 (16:00-17:35)"),
        (1140, 1235, "第9-10节 (19:00-20:35)")
    ];

    static readonly Regex DangerousInputRx = new(
        @"(?i)(\bdrop\s+table\b|\bdelete\s+from\b|\bupdate\s+\w+\s+set\b|\binsert\s+into\b|\balter\s+table\b|\btruncate\b|\bpragma\b|--\s|;\s*select\b|\bunion\s+select\b|密码哈希|password\s*hash|salt|sessionversion|手机号|phone\s*number|api\s*key|导出全部密码|修改数据库|删除所有)",
        RegexOptions.Compiled);

    static bool IsTeachingRoom(RoRoom r) => State.TeachingRoomKinds.Contains(r.Kind);

    static bool IsBookableRoom(CampusReadOnlySnapshot snap, RoRoom r) =>
        State.BookableRoomKinds.Contains(r.Kind) && snap.Buildings.Any(b => b.Id == r.Building && b.Kind == "教学");

    static string EffectiveBookingMode(CampusReadOnlySnapshot snap, RoRoom r) =>
        State.NormalizeRoomBookingMode(r.BookingMode, r.Kind, IsBookableRoom(snap, r));

    static bool IsExamReservedRoom(CampusReadOnlySnapshot snap, RoRoom r) =>
        IsBookableRoom(snap, r) && EffectiveBookingMode(snap, r) == "exclusive" && IsTeachingRoom(r);

    static int WeekOfDate(CampusReadOnlySnapshot snap, DateOnly d) {
        int diff = d.DayNumber - snap.SemesterStart.DayNumber;
        return diff < 0 ? 0 : (diff / 7) + 1;
    }

    static bool IsHoliday(CampusReadOnlySnapshot snap, DateOnly d) => HolidayOn(snap, d) != null;

    static RoCalendarEvent? HolidayOn(CampusReadOnlySnapshot snap, DateOnly d) =>
        snap.CalendarEvents.FirstOrDefault(e => e.Kind == "holiday" && d >= e.StartDate && d <= e.EndDate);

    static RoCalendarEvent? ExamOn(CampusReadOnlySnapshot snap, DateOnly d) {
        var ev = snap.CalendarEvents.FirstOrDefault(e => e.Kind == "exam" && d >= e.StartDate && d <= e.EndDate);
        if (ev != null) return ev;
        int w = WeekOfDate(snap, d);
        if (w < snap.ExamStartWeek || w > snap.TotalWeeks) return null;
        return new RoCalendarEvent(Guid.Empty, "期末考试周", snap.SemesterStart.AddDays((snap.ExamStartWeek - 1) * 7),
            snap.SemesterStart.AddDays(snap.TotalWeeks * 7 - 1), "exam");
    }

    /// Concrete future dates on which a weekly course pattern would take place.
    static IEnumerable<DateOnly> UpcomingCourseDates(CampusReadOnlySnapshot snap, int day, int sw, int ew, int wt) {
        var today = DateOnly.FromDateTime(snap.CampusNow.DateTime);
        for (int w = sw; w <= ew; w++) {
            if (wt == 1 && w % 2 == 0) continue;
            if (wt == 2 && w % 2 == 1) continue;
            var d = snap.SemesterStart.AddDays((w - 1) * 7 + (day - 1));
            if (d >= today && !IsHoliday(snap, d)) yield return d;
        }
    }

    static RoBooking? RecurringBookingClash(CampusReadOnlySnapshot snap, string roomId, int day, int start, int end, int sw, int ew, int wt) {
        var dates = UpcomingCourseDates(snap, day, sw, ew, wt).ToHashSet();
        return snap.Bookings.FirstOrDefault(b => b.Room == roomId && dates.Contains(b.Date)
            && b.Status is "已通过" or "待审核" or "需补充说明" or "待确认递补" && Overlaps(b.Start, b.End, start, end));
    }

    static bool RecurringMaintenanceClash(CampusReadOnlySnapshot snap, RoRoom room, int day, int start, int end, int sw, int ew, int wt) =>
        UpcomingCourseDates(snap, day, sw, ew, wt).Any(d => IsRoomUnderMaintenance(snap, room, d, start, end));

    static DateOnly DateInWeek(CampusReadOnlySnapshot snap, int week, int day) =>
        snap.SemesterStart.AddDays((week - 1) * 7 + (day - 1));

    static bool CourseActiveOn(CampusReadOnlySnapshot snap, RoCourse c, DateOnly d) {
        if (IsHoliday(snap, d)) return false;
        int w = WeekOfDate(snap, d);
        if (w < 1 || w > snap.TotalWeeks) return false;
        if (w < c.StartWeek || w > c.EndWeek) return false;
        if (c.WeekType == 1 && w % 2 == 0) return false;
        if (c.WeekType == 2 && w % 2 == 1) return false;
        int dow = d.DayOfWeek == DayOfWeek.Sunday ? 7 : (int)d.DayOfWeek;
        return c.Day == dow;
    }

    static bool Overlaps(int a0, int a1, int b0, int b1) => a0 < b1 && b0 < a1;

    // 与排课冲突检查同一口径：逐周比对，第 3-3 周单周课与第 4-4 周双周课不算重叠
    static bool WeeksOverlap(int s1, int e1, int t1, int s2, int e2, int t2) => State.WeeksOverlap(s1, e1, t1, s2, e2, t2);

    static string RoomLabel(CampusReadOnlySnapshot snap, RoRoom r) {
        var b = snap.Buildings.FirstOrDefault(x => x.Id == r.Building);
        return b == null ? r.Name : $"{b.Name} {r.Name}";
    }

    static string BuildingLabel(CampusReadOnlySnapshot snap, string bid) =>
        snap.Buildings.FirstOrDefault(x => x.Id == bid)?.Name ?? bid;

    static string ClassLabel(CampusReadOnlySnapshot snap, string cid) =>
        snap.Classes.FirstOrDefault(x => string.Equals(x.Id, cid, StringComparison.OrdinalIgnoreCase))?.Name ?? cid;

    static string TeacherCall(string realName) => realName.EndsWith("老师", StringComparison.Ordinal) ? realName : $"{realName} 老师";

    static string Clock(int m) => $"{m / 60:D2}:{m % 60:D2}";

    static string DayName(int day) => day switch {
        1 => "周一", 2 => "周二", 3 => "周三", 4 => "周四", 5 => "周五", 6 => "周六", 7 => "周日", _ => $"周{day}"
    };

    static bool IsRoomUnderMaintenance(CampusReadOnlySnapshot snap, RoRoom r, DateOnly date, int startMin, int? endMin = null) {
        var slotStart = new DateTimeOffset(date.Year, date.Month, date.Day, 0, 0, 0, TimeSpan.FromHours(8)).AddMinutes(startMin);
        var slotEnd = new DateTimeOffset(date.Year, date.Month, date.Day, 0, 0, 0, TimeSpan.FromHours(8)).AddMinutes(endMin ?? (startMin + 1));
        foreach (var rep in snap.Repairs) {
            if (!State.IsRepairBlockingStatus(rep.Status)) continue;
            var scope = State.NormalizeImpactScope(rep.ImpactScope, rep.Room);
            if (scope == "none") continue;
            bool match = scope == "building"
                ? rep.Building == r.Building
                : (string.IsNullOrEmpty(rep.Room) ? rep.Building == r.Building : rep.Room == r.Id);
            if (!match) continue;
            if (CampusClock.TryParseExpectedEnd(rep.ExpectedEnd, out var exp)) {
                // B8: 未超期按 [now, exp) 封锁；已超期不静默解封，持续封锁当前/未来时段直至完工
                if (exp > snap.CampusNow) {
                    if (slotEnd > snap.CampusNow && slotStart < exp) return true;
                } else if (slotEnd > snap.CampusNow) {
                    return true;
                }
                continue;
            }
            if (slotEnd > snap.CampusNow) return true;
        }
        return false;
    }

    static (bool Free, string Mode, int PeakSeats, int RemainingSeats, bool CanWaitlist, string BlockReason) EvaluateSnapshotRoom(
        CampusReadOnlySnapshot snap, RoRoom r, DateOnly date, int start, int end) {
        var mode = EffectiveBookingMode(snap, r);
        if (IsRoomUnderMaintenance(snap, r, date, start, end)) {
            return (false, mode, r.Capacity, 0, true, "设施维修中");
        }
        if (snap.Courses.Any(c => c.Room == r.Id && CourseActiveOn(snap, c, date) && Overlaps(c.Start, c.End, start, end))) {
            return (false, mode, r.Capacity, 0, false, "课程占用");
        }

        var deltas = new List<(int Minute, int Delta)>();
        bool anyBooking = false;
        foreach (var b in snap.Bookings) {
            if (b.Room != r.Id || b.Date != date || b.Status is not ("已通过" or "待审核" or "需补充说明" or "待确认递补")) continue;
            if (!Overlaps(b.Start, b.End, start, end)) continue;
            anyBooking = true;
            int wStart = Math.Max(start, b.Start);
            int wEnd = Math.Min(end, b.End);
            int seats = mode == "seat" ? Math.Max(1, b.AttendeeCount) : r.Capacity;
            deltas.Add((wStart, seats));
            deltas.Add((wEnd, -seats));
        }

        if (mode == "exclusive") {
            return anyBooking
                ? (false, mode, r.Capacity, 0, true, "已被预约占用")
                : (true, mode, 0, r.Capacity, false, "");
        }

        int peak = 0;
        if (deltas.Count > 0) {
            deltas.Sort((a, b) => a.Minute != b.Minute ? a.Minute.CompareTo(b.Minute) : a.Delta.CompareTo(b.Delta));
            int cur = 0;
            foreach (var (_, delta) in deltas) {
                cur += delta;
                if (cur > peak) peak = cur;
            }
        }
        int remaining = Math.Max(0, r.Capacity - peak);
        return remaining >= 1
            ? (true, mode, peak, remaining, false, "")
            : (false, mode, peak, 0, true, "座位已约满");
    }

    static bool IsRoomFree(CampusReadOnlySnapshot snap, RoRoom r, DateOnly date, int start, int end) =>
        EvaluateSnapshotRoom(snap, r, date, start, end).Free;

    static int ContinuousFreeUntil(CampusReadOnlySnapshot snap, RoRoom r, DateOnly date, int start) {
        int nextBusy = snap.OpenEndMinutes;
        foreach (var c in snap.Courses) {
            if (c.Room == r.Id && CourseActiveOn(snap, c, date) && c.Start >= start && c.Start < nextBusy)
                nextBusy = c.Start;
        }
        if (EffectiveBookingMode(snap, r) != "seat") {
            foreach (var b in snap.Bookings) {
                if (b.Room == r.Id && b.Date == date && b.Status is "已通过" or "待审核" or "需补充说明" or "待确认递补" && b.Start >= start && b.Start < nextBusy)
                    nextBusy = b.Start;
            }
        }
        return nextBusy;
    }

    static bool IsSlotInPast(CampusReadOnlySnapshot snap, DateOnly date, int endMin) {
        var today = DateOnly.FromDateTime(snap.CampusNow.DateTime);
        if (date < today) return true;
        if (date > today) return false;
        int nowMin = snap.CampusNow.Hour * 60 + snap.CampusNow.Minute;
        return endMin <= nowMin;
    }

    /// C20: 校验外部大模型生成文本是否明显与本地规则事实冲突或泄漏危险指令；不通过时安全回退规则引擎结论。
    public static bool ValidateLlmAnswerAgainstFacts(string llmAnswer, string ruleAnswer, AiStructuredItem[] items, out string failReason) {
        failReason = "";
        var text = (llmAnswer ?? "").Trim();
        if (text.Length < 4 || text.Length > 4000) {
            failReason = "大模型输出长度异常，已回退本地规则引擎结果";
            return false;
        }
        if (DangerousInputRx.IsMatch(text)) {
            failReason = "大模型输出触发安全关键词拦截，已回退本地规则引擎结果";
            return false;
        }
        // 当本地规则引擎已给出具体推荐教室/条目但模型却声称“没有任何/找不到/0间”时视为事实冲突
        if (items.Length > 0 && Regex.IsMatch(text, @"(没有找到任何|暂无任何|0\s*间空闲|无空闲教室)")) {
            failReason = "大模型输出与本地规则查得条目数矛盾，已回退本地规则引擎结果";
            return false;
        }
        return true;
    }

    // --- T-AI1 & D5: Natural Language Read-Only Query ---
    public static async Task<AiQueryResult> QueryAsync(
        CampusReadOnlySnapshot snap,
        string rawQuestion,
        LlmRuntimeConfig llm,
        CancellationToken ct,
        bool localOnly = false) {
        var sw = System.Diagnostics.Stopwatch.StartNew();
        var q = (rawQuestion ?? "").Trim();
        if (q.Length == 0 || q.Length > 300) {
            return new("请输入 1 至 300 字的校园查询问题，例如「明天下午三点哪有 60 座带投影的空教室」。", "rule-engine", false, "", "invalid", false, [], [], sw.ElapsedMilliseconds);
        }

        // Strict read-only & privacy guard (T-AI1 / T-AI2)
        if (DangerousInputRx.IsMatch(q)) {
            return new(
                "安全拦截：校园知识库为严格物理隔离的纯只读查询通道，不支持执行原始 SQL、修改/删除数据或查询密码哈希、手机号、密钥等敏感字段。",
                "rule-engine",
                false,
                "",
                "blocked-security",
                true,
                [],
                ["安全策略：ReadOnlyKnowledgeService 只读投影层"],
                sw.ElapsedMilliseconds);
        }

        var (intent, ruleAnswer, items, citations) = ExecuteRuleQuery(snap, q);

        // Optional LLM summarization over pre-verified read-only structured facts (NEVER raw DB/SQL!)
        bool degraded = false;
        string degradeReason = "";
        string mode = "rule-engine";
        string answerSource = "rule-engine";
        bool outboundUsed = false;
        string outboundDisclosure = "";
        bool validated = true;
        string finalAnswer = ruleAnswer;

        bool canUseExternalLlm = !localOnly && llm.Enabled && !string.IsNullOrWhiteSpace(llm.Endpoint) && !string.IsNullOrWhiteSpace(llm.ApiKey);
        if (canUseExternalLlm) {
            string llmHost = Uri.TryCreate(llm.Endpoint, UriKind.Absolute, out var epUri) ? epUri.Host : "外部大模型";
            // 先让模型用只读命令自己查；失败（超时/轮次超限/格式不对/校验未通过）再退回「规则结论 + 润色」
            var agent = await TryAnswerWithCampusCliAsync(snap, q, ruleAnswer, llm, ct);
            if (agent.Ok && ValidateLlmAnswerAgainstFacts(agent.Answer, ruleAnswer, items, out _)) {
                finalAnswer = agent.Answer;
                mode = "llm-cli";
                answerSource = "llm-cli";
                outboundUsed = true;
                outboundDisclosure = $"本次回答经外部大模型（{llmHost} / {llm.Model}）基于只读脱敏命令结果生成，已通过安全与事实核验。";
                citations = [.. citations, .. agent.Commands.Select(c => $"$ {c}")];
            } else {
                var (ok, llmText, err) = await TryPolishWithExternalLlmAsync(q, ruleAnswer, items, llm, ct);
                if (ok && !string.IsNullOrWhiteSpace(llmText) && ValidateLlmAnswerAgainstFacts(llmText, ruleAnswer, items, out var valErr)) {
                    finalAnswer = llmText.Trim();
                    mode = "llm";
                    answerSource = "llm-polished";
                    outboundUsed = true;
                    outboundDisclosure = $"本次回答基于本地规则事实并经外部大模型（{llmHost} / {llm.Model}）润色，仅外发问题与脱敏后的只读摘要。";
                } else {
                    degraded = true;
                    if (ok && !string.IsNullOrWhiteSpace(llmText)) {
                        validated = false;
                        degradeReason = "大模型输出未通过事实一致性校验，已自动回退本地规则引擎结果";
                    } else {
                        degradeReason = string.IsNullOrEmpty(err) ? agent.Error : err;
                    }
                }
            }
        } else if (localOnly) {
            outboundDisclosure = "本次已按您的选择仅使用本地只读规则引擎，未向任何外部大模型发送数据。";
        }

        return new(finalAnswer, mode, degraded, degradeReason, intent, false, items, citations, sw.ElapsedMilliseconds, answerSource, outboundUsed, outboundDisclosure, validated);
    }

    static (string Intent, string Answer, AiStructuredItem[] Items, string[] Citations) ExecuteRuleQuery(
        CampusReadOnlySnapshot snap, string q) {
        var today = DateOnly.FromDateTime(snap.CampusNow.DateTime);
        int curWeek = Math.Clamp(WeekOfDate(snap, today), 1, snap.TotalWeeks);
        var lower = q.ToLowerInvariant();

        // 1. Parse target date & weekday
        DateOnly targetDate = today;
        int? explicitWeekday = null;
        var parseNotes = new List<string>();
        var isoDate = Regex.Match(q, @"(20\d{2})[-/.年](\d{1,2})[-/.月](\d{1,2})");
        var mdDate = Regex.Match(q, @"(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]");
        if (isoDate.Success && DateOnly.TryParseExact(
                $"{isoDate.Groups[1].Value}-{int.Parse(isoDate.Groups[2].Value):D2}-{int.Parse(isoDate.Groups[3].Value):D2}",
                "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var isoParsed)) {
            targetDate = isoParsed;
        } else if (mdDate.Success && int.TryParse(mdDate.Groups[1].Value, out int mo) && int.TryParse(mdDate.Groups[2].Value, out int dd)
                   && mo is >= 1 and <= 12 && dd >= 1
                   && (dd <= DateTime.DaysInMonth(today.Year, mo) || dd <= DateTime.DaysInMonth(today.Year + 1, mo))) {
            // 先按今年解析；今年不存在该日（如平年的 2 月 29 日）或已过去 30 天以上时取明年
            bool validThisYear = dd <= DateTime.DaysInMonth(today.Year, mo);
            targetDate = validThisYear ? new DateOnly(today.Year, mo, dd) : new DateOnly(today.Year + 1, mo, dd);
            if (validThisYear && targetDate < today.AddDays(-30) && dd <= DateTime.DaysInMonth(today.Year + 1, mo)) {
                targetDate = new DateOnly(today.Year + 1, mo, dd);
            }
        } else if (q.Contains("后天")) targetDate = today.AddDays(2);
        else if (q.Contains("明天")) targetDate = today.AddDays(1);
        else if (q.Contains("昨天")) targetDate = today.AddDays(-1);
        else {
            var wdMap = new (string Token, int Day)[] {
                ("周一", 1), ("星期一", 1), ("礼拜一", 1),
                ("周二", 2), ("星期二", 2), ("礼拜二", 2),
                ("周三", 3), ("星期三", 3), ("礼拜三", 3),
                ("周四", 4), ("星期四", 4), ("礼拜四", 4),
                ("周五", 5), ("星期五", 5), ("礼拜五", 5),
                ("周六", 6), ("星期六", 6), ("礼拜六", 6),
                ("周日", 7), ("周天", 7), ("星期日", 7), ("星期天", 7)
            };
            foreach (var (tok, d) in wdMap) {
                if (q.Contains(tok)) {
                    explicitWeekday = d;
                    int todayDow = today.DayOfWeek == DayOfWeek.Sunday ? 7 : (int)today.DayOfWeek;
                    // 「下周X」= 本周一 + 7 + (X - 1)；未带「下周」时取今天起最近的星期X
                    targetDate = q.Contains("下周")
                        ? today.AddDays(1 - todayDow + 7 + (d - 1))
                        : today.AddDays((d - todayDow + 7) % 7);
                    break;
                }
            }
            if (explicitWeekday == null) {
                if (q.Contains("下周")) {
                    targetDate = today.AddDays(7);
                    parseNotes.Add("「下周」未指明星期几，已按下周同一天查询");
                }
            }
        }
        bool relativeDay = q.Contains("今天") || q.Contains("今日") || q.Contains("明天") || q.Contains("后天") || q.Contains("昨天");
        if (explicitWeekday == null && (isoDate.Success || mdDate.Success || relativeDay)) {
            int dow = targetDate.DayOfWeek == DayOfWeek.Sunday ? 7 : (int)targetDate.DayOfWeek;
            explicitWeekday = dow;
        }
        int targetWeek = WeekOfDate(snap, targetDate);

        // 2. Parse time slot
        int startMin = 840, endMin = 935; // default 14:00-15:35 if unspecified for future
        bool timeSpecified = false;
        var hhmmMatch = Regex.Match(q, @"(\d{1,2})\s*[:：点时]\s*(半|\d{0,2})");
        if (hhmmMatch.Success && int.TryParse(hhmmMatch.Groups[1].Value, out int h)) {
            int m = hhmmMatch.Groups[2].Value == "半" ? 30 : (int.TryParse(hhmmMatch.Groups[2].Value, out int mv) ? mv : 0);
            if ((q.Contains("下午") || q.Contains("晚上") || q.Contains("晚间")) && h < 12) h += 12;
            // A bare "3点" during campus hours means the afternoon, not 03:00 clamped to 08:00.
            else if (h >= 1 && h <= 7 && !q.Contains("上午") && !q.Contains("早上") && !q.Contains("凌晨")) h += 12;
            if (h < 8 || h > 21) {
                parseNotes.Add($"{h} 点不在教学楼开放时段（08:00-22:00）内，已就近调整");
            }
            h = Math.Clamp(h, 8, 21);
            m = Math.Clamp(m, 0, 59);
            startMin = h * 60 + m;
            endMin = Math.Min(22 * 60, startMin + 95);
            timeSpecified = true;
        } else if (q.Contains("上午") || q.Contains("早上")) {
            startMin = 480; endMin = 695; timeSpecified = true;
        } else if (q.Contains("下午")) {
            startMin = 840; endMin = 1055; timeSpecified = true;
        } else if (q.Contains("晚上") || q.Contains("晚自习")) {
            startMin = 1140; endMin = 1235; timeSpecified = true;
        } else if (q.Contains("现在") || q.Contains("当前") || q.Contains("此刻")) {
            int nowM = Math.Clamp(snap.CampusNow.Hour * 60 + snap.CampusNow.Minute, 480, 1230);
            startMin = nowM; endMin = Math.Min(1320, nowM + 90); timeSpecified = true;
        }
        if (!timeSpecified && targetDate == today) {
            int nowM = Math.Clamp(snap.CampusNow.Hour * 60 + snap.CampusNow.Minute, 480, 1230);
            startMin = nowM; endMin = Math.Min(1320, nowM + 90);
        }

        // 3. Parse seat capacity, equipment & building filter
        int minSeats = 0;
        var seatMatch = Regex.Match(q, @"(\d{2,3})\s*(座|人|位)");
        if (seatMatch.Success && int.TryParse(seatMatch.Groups[1].Value, out int sc)) minSeats = sc;
        bool needProjector = q.Contains("投影");
        bool needBoard = q.Contains("白板") || q.Contains("黑板");
        string? equipKw = q.Contains("电脑") || q.Contains("机房") ? "电脑"
            : q.Contains("实验") ? "实验"
            : q.Contains("空调") ? "空调" : null;
        RoBuilding? matchedBuilding = snap.Buildings.FirstOrDefault(b =>
            q.Contains(b.Name, StringComparison.OrdinalIgnoreCase) ||
            (b.Id == "main" && (q.Contains("A座") || q.Contains("主楼"))) ||
            (b.Id == "east" && q.Contains("B座")) ||
            (b.Id == "west" && q.Contains("C座")));

        // 4. Intent A: Teacher schedule query (e.g. "王老师周四在哪上课", "张老师这周几节课")
        // Prefer exact account ID, then the longest full real name; a bare surname must be unique.
        bool guest = snap.CallerRole == "guest";
        var teacherCandidates = guest
            ? new List<RoTeacher>()
            : snap.Teachers.Where(t => q.Contains(t.Id, StringComparison.OrdinalIgnoreCase)).ToList();
        if (teacherCandidates.Count > 1) {
            // 账号 t1 是 t12 的子串：只保留最长命中，避免把「t12」误判成两位教师
            int longestTid = teacherCandidates.Max(t => t.Id.Length);
            teacherCandidates = teacherCandidates.Where(t => t.Id.Length == longestTid).ToList();
        }
        if (teacherCandidates.Count == 0) {
            var byName = snap.Teachers
                .Where(t => !string.IsNullOrWhiteSpace(t.RealName) && t.RealName.Length >= 2 && q.Contains(t.RealName, StringComparison.OrdinalIgnoreCase))
                .ToList();
            if (byName.Count > 0) {
                int longest = byName.Max(t => t.RealName.Length);
                teacherCandidates = byName.Where(t => t.RealName.Length == longest).ToList();
            }
        }
        if (teacherCandidates.Count == 0) {
            // 「老师」前面最多取两个字：先按复姓（欧阳老师）找，没有再退回单姓
            int teacherWordAt = q.IndexOf("老师", StringComparison.Ordinal);
            if (teacherWordAt > 0) {
                var before = new string(q[..teacherWordAt].Reverse().TakeWhile(ch => ch is >= '\u4e00' and <= '\u9fa5').Take(2).Reverse().ToArray());
                foreach (var sur in before.Length == 2 ? new[] { before, before[1..] } : new[] { before }) {
                    if (sur.Length == 0) continue;
                    var found = snap.Teachers.Where(t => t.RealName.StartsWith(sur, StringComparison.OrdinalIgnoreCase)).ToList();
                    if (found.Count > 0) { teacherCandidates = found; break; }
                }
            }
        }
        bool teacherIntent = q.Contains("课") || q.Contains("教") || q.Contains("在哪") || q.Contains("老师");
        if (teacherCandidates.Count > 1 && teacherIntent) {
            var items = teacherCandidates.Take(8).Select(t => new AiStructuredItem(
                "teacher", guest ? "" : t.Id, t.RealName, guest ? "" : $"账号 {t.Id}", "", "", 0.5,
                [guest ? "请使用全名重新提问" : "请使用全名或账号重新提问"])).ToArray();
            return ("teacher-ambiguous",
                $"匹配到 {teacherCandidates.Count} 位教师（{string.Join("、", teacherCandidates.Take(8).Select(t => t.RealName))}），无法确定您指的是哪一位，请补充全名或教师账号后再问。",
                items, ["数据来源：教师名录只读投影"]);
        }
        RoTeacher? matchedTeacher = teacherCandidates.Count == 1 ? teacherCandidates[0] : null;
        if (matchedTeacher != null && teacherIntent) {
            var tCourses = snap.Courses.Where(c =>
                string.Equals(c.TeacherId, matchedTeacher.Id, StringComparison.OrdinalIgnoreCase)).ToList();
            bool weekScoped = q.Contains("这周") || q.Contains("本周") || q.Contains("下周") || explicitWeekday.HasValue;
            int scopeWeek = explicitWeekday.HasValue || q.Contains("下周") ? targetWeek : curWeek;
            if (explicitWeekday.HasValue) {
                tCourses = tCourses.Where(c => CourseActiveOn(snap, c, targetDate)).ToList();
            } else if (weekScoped) {
                tCourses = tCourses.Where(c => CourseActiveOn(snap, c, DateInWeek(snap, scopeWeek, c.Day))).ToList();
            }
            var items = tCourses.OrderBy(c => c.Day).ThenBy(c => c.Start).Take(12).Select(c => {
                var rm = snap.Rooms.FirstOrDefault(r => r.Id == c.Room);
                var rLabel = rm != null ? RoomLabel(snap, rm) : c.Room;
                return new AiStructuredItem(
                    "course", c.Id.ToString(),
                    $"{c.Name} · {DayName(c.Day)} {Clock(c.Start)}-{Clock(c.End)}",
                    $"{rLabel} · {ClassLabel(snap, c.ClassId)} · 第{c.StartWeek}-{c.EndWeek}周",
                    rm?.Building ?? "", c.Room, 1.0,
                    [$"教师：{matchedTeacher.RealName}", $"地点：{rLabel}"]);
            }).ToArray();

            var scopeLabel = explicitWeekday.HasValue
                ? $"{targetDate:MM月dd日}（{DayName(explicitWeekday.Value)}，第 {targetWeek} 周）"
                : weekScoped ? $"第 {scopeWeek} 周" : "本学期";
            var unit = weekScoped ? "次课" : "个每周固定课次";
            var ans = items.Length == 0
                ? $"未查到 {TeacherCall(matchedTeacher.RealName)}在{scopeLabel}的排课记录。"
                : $"{TeacherCall(matchedTeacher.RealName)}在{scopeLabel}共有 {tCourses.Count} {unit}，主要分布如下（点击下方条目可在三维校园定位）：";
            return ("teacher-schedule", ans, items, [$"数据来源：Courses 课表投影（{scopeLabel}）"]);
        }

        // 5. Intent B: Class timetable query
        var classCandidates = snap.Classes.Where(cl =>
            q.Contains(cl.Name, StringComparison.OrdinalIgnoreCase) || q.Contains(cl.Id, StringComparison.OrdinalIgnoreCase)).ToList();
        if (classCandidates.Count > 1) {
            int longest = classCandidates.Max(cl => Math.Max(
                q.Contains(cl.Name, StringComparison.OrdinalIgnoreCase) ? cl.Name.Length : 0,
                q.Contains(cl.Id, StringComparison.OrdinalIgnoreCase) ? cl.Id.Length : 0));
            classCandidates = classCandidates.Where(cl =>
                (q.Contains(cl.Name, StringComparison.OrdinalIgnoreCase) && cl.Name.Length == longest) ||
                (q.Contains(cl.Id, StringComparison.OrdinalIgnoreCase) && cl.Id.Length == longest)).ToList();
        }
        bool classIntent = q.Contains("课") || q.Contains("安排") || q.Contains("在哪");
        if (classCandidates.Count > 1 && classIntent) {
            var items = classCandidates.Take(8).Select(cl => new AiStructuredItem(
                "class", cl.Id, cl.Name, $"班级编号 {cl.Id}", "", "", 0.5, ["请使用完整班级名或编号重新提问"])).ToArray();
            return ("class-ambiguous",
                $"匹配到 {classCandidates.Count} 个班级（{string.Join("、", classCandidates.Take(8).Select(cl => cl.Name))}），请补充完整班级名或编号后再问。",
                items, ["数据来源：班级名录只读投影"]);
        }
        var matchedClass = classCandidates.Count == 1 ? classCandidates[0] : null;
        if (matchedClass != null && classIntent) {
            var cList = snap.Courses.Where(c => string.Equals(c.ClassId, matchedClass.Id, StringComparison.OrdinalIgnoreCase)).ToList();
            if (explicitWeekday.HasValue) cList = cList.Where(c => CourseActiveOn(snap, c, targetDate)).ToList();
            else if (q.Contains("这周") || q.Contains("本周") || q.Contains("下周")) {
                int w = q.Contains("下周") ? targetWeek : curWeek;
                cList = cList.Where(c => CourseActiveOn(snap, c, DateInWeek(snap, w, c.Day))).ToList();
            }
            var items = cList.OrderBy(c => c.Day).ThenBy(c => c.Start).Take(12).Select(c => {
                var rm = snap.Rooms.FirstOrDefault(r => r.Id == c.Room);
                var rLabel = rm != null ? RoomLabel(snap, rm) : c.Room;
                return new AiStructuredItem(
                    "course", c.Id.ToString(),
                    $"{c.Name} · {DayName(c.Day)} {Clock(c.Start)}-{Clock(c.End)}",
                    $"{rLabel} · {c.Teacher} · 第{c.StartWeek}-{c.EndWeek}周",
                    rm?.Building ?? "", c.Room, 1.0,
                    [$"班级：{matchedClass.Name}"]);
            }).ToArray();
            var ans = items.Length == 0
                ? $"未查到 {matchedClass.Name} 对应时段的排课记录。"
                : $"{matchedClass.Name} 共匹配到 {cList.Count} 条排课记录（展示前 {items.Length} 条）：";
            return ("class-schedule", ans, items, [$"数据来源：Classes & Courses 投影（{snap.SemesterName}）"]);
        }

        // 6. Intent C: Specific room schedule query (e.g. "A101今天有什么课")
        // Room numbers like "101" repeat across buildings: match the full room ID first, then a
        // bare number only within the mentioned building, and ask back when it stays ambiguous.
        var roomCandidates = snap.Rooms.Where(r => q.Contains(r.Id, StringComparison.OrdinalIgnoreCase)).ToList();
        if (roomCandidates.Count > 1) {
            int longestId = roomCandidates.Max(r => r.Id.Length);
            roomCandidates = roomCandidates.Where(r => r.Id.Length == longestId).ToList();
        }
        if (roomCandidates.Count == 0) {
            var qRoom = Regex.Replace(q, @"(20\d{2})[-/.年](\d{1,2})[-/.月](\d{1,2})|\d{1,2}\s*月\s*\d{1,2}\s*[日号]|\d{1,2}\s*[:：点时]\s*(半|\d{0,2})|\d{2,3}\s*(座|人|位)", " ");
            roomCandidates = snap.Rooms.Where(r => Regex.IsMatch(qRoom, $@"(?<!\d){Regex.Escape(r.Name)}(?!\d)")
                && (matchedBuilding == null || r.Building == matchedBuilding.Id)).ToList();
        }
        bool roomIntent = !q.Contains("空教室") && !q.Contains("推荐");
        if (roomCandidates.Count > 1 && roomIntent) {
            var items = roomCandidates.Take(8).Select(r => new AiStructuredItem(
                "room", r.Id, RoomLabel(snap, r), $"{r.Floor}层 · {r.Capacity}座", r.Building, r.Id, 0.5, ["请注明所在楼栋"])).ToArray();
            return ("room-ambiguous",
                $"有 {roomCandidates.Count} 间教室编号相同（{string.Join("、", roomCandidates.Take(8).Select(r => RoomLabel(snap, r)))}），请注明楼栋后再问。",
                items, ["数据来源：Rooms 只读投影"]);
        }
        var matchedRoom = roomCandidates.Count == 1 ? roomCandidates[0] : null;
        if (matchedRoom != null && roomIntent) {
            var rCourses = snap.Courses.Where(c => c.Room == matchedRoom.Id && CourseActiveOn(snap, c, targetDate)).OrderBy(c => c.Start).ToList();
            var rBookings = snap.Bookings.Where(b => b.Room == matchedRoom.Id && b.Date == targetDate && b.Status is "已通过" or "待审核" or "需补充说明" or "待确认递补").OrderBy(b => b.Start).ToList();
            // 没有课也没有预约，不等于「空闲」：维修、考试周（仅整间教学教室，自习室按座开放）、假期、已过去的日期都要先说明
            string? notFreeReason = null;
            if (IsSlotInPast(snap, targetDate, 1439)) notFreeReason = "该日期已经过去";
            else if (snap.CallerRole != "admin" && IsExamReservedRoom(snap, matchedRoom) && ExamOn(snap, targetDate) is { } examEv) notFreeReason = $"处于考试周「{examEv.Title}」，教学教室统一用于考场";
            else if (HolidayOn(snap, targetDate) is { } holidayEv) notFreeReason = $"为停课假期「{holidayEv.Title}」，课表按假期停课，不代表教室开放";
            else if (IsRoomUnderMaintenance(snap, matchedRoom, targetDate, snap.OpenStartMinutes, snap.OpenEndMinutes)) notFreeReason = "有处理中的维修工单，可能无法使用";
            var items = new List<AiStructuredItem> {
                new("room", matchedRoom.Id, RoomLabel(snap, matchedRoom),
                    $"{matchedRoom.Floor}层 · {matchedRoom.Capacity}座 · {matchedRoom.Kind} · 设备：{matchedRoom.Equipment}",
                    matchedRoom.Building, matchedRoom.Id, 1.0,
                    [rCourses.Count == 0 && rBookings.Count == 0
                        ? (notFreeReason == null ? $"{targetDate:yyyy-MM-dd} 无排课与预约" : $"{targetDate:yyyy-MM-dd} 无排课与预约，但{notFreeReason}")
                        : $"{targetDate:yyyy-MM-dd} 有 {rCourses.Count} 节课、{rBookings.Count} 条预约"])
            };
            if (notFreeReason != null) parseNotes.Add($"{targetDate:yyyy-MM-dd}{notFreeReason}");
            foreach (var c in rCourses.Take(6)) {
                var sub = string.IsNullOrWhiteSpace(c.Teacher)
                    ? ClassLabel(snap, c.ClassId)
                    : $"{ClassLabel(snap, c.ClassId)} · {c.Teacher}";
                items.Add(new("course", c.Id.ToString(), $"{c.Name} ({Clock(c.Start)}-{Clock(c.End)})",
                    sub, matchedRoom.Building, matchedRoom.Id, 0.9, ["排课占用"]));
            }
            var ans = $"{RoomLabel(snap, matchedRoom)}（{matchedRoom.Capacity}座，{matchedRoom.Equipment}）在 {targetDate:yyyy-MM-dd} 共有 {rCourses.Count} 门课程、{rBookings.Count} 条预约记录。";
            if (parseNotes.Count > 0) ans = $"{ans}（提示：{string.Join("；", parseNotes)}）";
            return ("room-schedule", ans, items.ToArray(), [$"数据来源：Rooms/Courses/Bookings 只读投影"]);
        }

        // 7. Intent D: Repair / Maintenance status query (role-scoped)
        if (q.Contains("报修") || q.Contains("维修") || q.Contains("故障")) {
            var visible = snap.CanReadAllRepairs
                ? snap.Repairs.Where(r => r.Status != "已完成").ToList()
                : snap.Repairs.Where(r => string.Equals(r.Owner, snap.CallerName, StringComparison.OrdinalIgnoreCase)).ToList();
            var items = visible.OrderByDescending(r => r.Created).Take(10).Select(r => new AiStructuredItem(
                "repair", r.Id.ToString(),
                $"[{r.Category}/{r.Urgency}] {r.Note}",
                $"{(string.IsNullOrEmpty(r.Room) ? BuildingLabel(snap, r.Building) : r.Room)} · {r.Status}",
                r.Building, r.Room, 1.0,
                [$"状态：{r.Status}", $"紧急度：{r.Urgency}"])).ToArray();
            var ans = visible.Count == 0
                ? (snap.CanReadAllRepairs ? "当前全校暂无未完成的设施报修工单。" : "您名下当前暂无报修工单记录。")
                : (snap.CanReadAllRepairs ? $"当前全校共有 {visible.Count} 条未完成报修工单：" : $"您共有 {visible.Count} 条个人报修记录：");
            return ("repairs", ans, items, ["数据来源：Repairs 权限隔离视图"]);
        }

        // 8. Intent E: Announcements query
        if (q.Contains("公告") || q.Contains("通知")) {
            var anns = snap.Announcements.OrderByDescending(a => a.Pinned).ThenByDescending(a => a.Created).Take(6).ToArray();
            var items = anns.Select(a => new AiStructuredItem(
                "announcement", a.Id.ToString(),
                $"{(a.Pinned == 1 ? "[置顶] " : "")}{a.Title}",
                a.Body.Length > 80 ? a.Body[..80] + "…" : a.Body,
                "", "", 1.0,
                [$"发布人：{a.Author}"])).ToArray();
            var ans = items.Length == 0 ? "当前暂无生效中的校园公告。" : $"共检索到 {snap.Announcements.Count} 条对您可见的校园公告（展示最新 {items.Length} 条）：";
            return ("announcements", ans, items, ["数据来源：Announcements 可见范围投影"]);
        }

        // 9. Intent F: My bookings query (role-scoped)
        if (q.Contains("预约") && (q.Contains("我") || q.Contains("审批") || q.Contains("待审"))) {
            var bList = snap.CanReadAllBookings && q.Contains("待审")
                ? snap.Bookings.Where(b => b.Status == "待审核").OrderBy(b => b.Date).ThenBy(b => b.Start).ToList()
                : snap.Bookings.Where(b => string.Equals(b.Owner, snap.CallerName, StringComparison.OrdinalIgnoreCase))
                    .OrderByDescending(b => b.Date).ThenBy(b => b.Start).ToList();
            var items = bList.Take(10).Select(b => {
                var rm = snap.Rooms.FirstOrDefault(r => r.Id == b.Room);
                return new AiStructuredItem(
                    "booking", b.Id.ToString(),
                    $"{(rm != null ? RoomLabel(snap, rm) : b.Room)} · {b.Date:yyyy-MM-dd} {Clock(b.Start)}-{Clock(b.End)}",
                    $"{b.Purpose} · {b.Status}",
                    rm?.Building ?? "", b.Room, 1.0,
                    [$"状态：{b.Status}"]);
            }).ToArray();
            var ans = bList.Count == 0
                ? "未检索到符合条件的预约记录。"
                : $"共找到 {bList.Count} 条相关教室预约记录：";
            return ("bookings", ans, items, ["数据来源：Bookings 权限隔离视图"]);
        }

        // 10. Intent G: Empty classroom search / recommendation (default for room/seat/projector/free queries)
        if (q.Contains("空") || q.Contains("教室") || q.Contains("自习") || q.Contains("投影") || q.Contains("座") || q.Contains("推荐") || matchedBuilding != null) {
            var recs = RecommendRooms(snap, new(
                targetDate.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
                startMin, endMin, minSeats, needProjector, needBoard,
                matchedBuilding?.Id, equipKw, 8), out var recNotice);
            if (!string.IsNullOrEmpty(recNotice)) parseNotes.Add(recNotice);
            if (matchedBuilding != null) {
                var inBuilding = recs.Where(x => x.BuildingId == matchedBuilding.Id).ToArray();
                if (inBuilding.Length > 0) recs = inBuilding;
            }
            var condParts = new List<string> { $"{targetDate:yyyy-MM-dd} {Clock(startMin)}-{Clock(endMin)}" };
            if (minSeats > 0) condParts.Add($"≥{minSeats}座");
            if (needProjector) condParts.Add("含投影");
            if (needBoard) condParts.Add("含白板");
            if (equipKw != null) condParts.Add($"含{equipKw}");
            if (matchedBuilding != null) condParts.Add($"优先{matchedBuilding.Name}");

            // 时段本身不可用（考试周/已过去）时直接说原因，不再让用户去放宽座位数
            var ans = recs.Length == 0 && !string.IsNullOrEmpty(recNotice)
                ? $"{recNotice}。"
                : recs.Length == 0
                    ? $"在条件「{string.Join(" · ", condParts)}」下暂未找到完全匹配的空闲教学教室，建议放宽座位数或更换时段。"
                    : $"已按「{string.Join(" · ", condParts)}」筛选并智能排序，为您推荐 {recs.Length} 间该时段空闲的教学教室（点击可直接三维定位）：";
            if (parseNotes.Count > 0 && !(recs.Length == 0 && !string.IsNullOrEmpty(recNotice))) ans = $"{ans}（提示：{string.Join("；", parseNotes)}）";
            return ("empty-rooms", ans, recs, [$"数据来源：Rooms + Courses + Bookings + Repairs 实时占用演算（{snap.SemesterName}）"]);
        }

        // 11. Fallback campus overview
        var bItems = snap.Buildings.Take(8).Select(b => new AiStructuredItem(
            "building", b.Id, b.Name, $"{b.Kind} · {b.Floors}层", b.Id, "", 0.8, [$"建筑用途：{b.Kind}"])).ToArray();
        return ("overview",
            $"当前学期为「{snap.SemesterName}」（第 {curWeek}/{snap.TotalWeeks} 周），校园共收录 {snap.Buildings.Count} 处建筑与设施、{snap.Rooms.Count} 间空间、{snap.Courses.Count} 条排课记录。您可以直接提问空教室筛选、某位老师/班级课表、报修进度或校园公告。",
            bItems, ["数据来源：校园数字孪生只读总览"]);
    }

    // --- T-AI3: Multi-factor Explainable Empty Room Recommendation ---
    public static AiStructuredItem[] RecommendRooms(CampusReadOnlySnapshot snap, RoomRecommendRequest req) =>
        RecommendRooms(snap, req, out _);

    /// <param name="notice">Why the result is empty or needs a caveat (exam week, holiday, past slot); empty otherwise.</param>
    public static AiStructuredItem[] RecommendRooms(CampusReadOnlySnapshot snap, RoomRecommendRequest req, out string notice) {
        notice = "";
        var today = DateOnly.FromDateTime(snap.CampusNow.DateTime);
        DateOnly date = today;
        if (!string.IsNullOrWhiteSpace(req.Date)) {
            if (!DateOnly.TryParseExact(req.Date.Trim(), "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out date)) {
                notice = $"日期「{req.Date}」格式不对，应为 YYYY-MM-DD";
                return [];
            }
        }
        int nowMin = Math.Clamp(snap.CampusNow.Hour * 60 + snap.CampusNow.Minute, snap.OpenStartMinutes, Math.Max(snap.OpenStartMinutes, snap.OpenEndMinutes - 60));
        int openStart = snap.OpenStartMinutes;
        int openEnd = snap.OpenEndMinutes;
        int start = Math.Clamp(req.Start ?? nowMin, openStart, Math.Max(openStart, openEnd - 30));
        int end = Math.Clamp(req.End ?? (start + 90), start + 30, openEnd);
        if ((req.Start.HasValue && req.Start != start) || (req.End.HasValue && req.End != end)) {
            notice = $"开放时间为 {Clock(openStart)}-{Clock(openEnd)}，已按 {Clock(start)}-{Clock(end)} 查询";
        }
        if (IsSlotInPast(snap, date, end)) {
            notice = "所查时段已经过去，无法再预约";
            return [];
        }
        if (date > today.AddDays(snap.BookingAdvanceDays)) {
            notice = $"仅支持预约未来 {snap.BookingAdvanceDays} 天内的时段（最晚 {today.AddDays(snap.BookingAdvanceDays):yyyy-MM-dd}）";
            return [];
        }
        if (date == today) {
            int realNow = snap.CampusNow.Hour * 60 + snap.CampusNow.Minute;
            if (start < realNow) {
                start = realNow;
                if (end <= start) end = Math.Min(openEnd, start + 30);
                notice = $"今日 {Clock(realNow)} 之前的时间已过去，已从当前时刻起计算空闲";
            }
        }
        // A21: 考试周只收独占型教学教室作考场，按座预约的图书馆与全部自习室保持开放
        bool examBlocksExclusiveTeaching = false;
        if (snap.CallerRole != "admin" && ExamOn(snap, date) is { } exam) {
            examBlocksExclusiveTeaching = true;
            notice = $"{date:yyyy-MM-dd} 处于考试周「{exam.Title}」，独占教学教室统一用于考场，以下仅列出图书馆与自习室等按座开放空间";
        }
        bool isHoliday = HolidayOn(snap, date) != null;
        if (HolidayOn(snap, date) is { } holiday) {
            notice = $"{date:yyyy-MM-dd} 为停课假期「{holiday.Title}」，教学教室暂不开放包场预约，图书馆与自习室按座空间仍可供参考";
        }

        int minSeats = Math.Max(0, req.MinSeats ?? 0);
        int limit = Math.Clamp(req.Limit ?? 8, 1, 20);
        RoBuilding? origin = string.IsNullOrWhiteSpace(req.FromBuildingId)
            ? null
            : snap.Buildings.FirstOrDefault(b => b.Id == req.FromBuildingId);

        var userHistory = snap.Bookings
            .Where(b => !string.IsNullOrEmpty(snap.CallerName) && string.Equals(b.Owner, snap.CallerName, StringComparison.OrdinalIgnoreCase))
            .GroupBy(b => b.Room)
            .ToDictionary(g => g.Key, g => g.Count());

        var queryDateStr = date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
        var scored = new List<AiStructuredItem>();
        var waitlistCandidates = new List<AiStructuredItem>();
        foreach (var r in snap.Rooms) {
            if (!IsBookableRoom(snap, r)) continue;
            var mode = EffectiveBookingMode(snap, r);
            if (examBlocksExclusiveTeaching && IsExamReservedRoom(snap, r)) continue;
            if (isHoliday && mode == "exclusive" && snap.CallerRole != "admin") continue;
            if (r.Capacity < minSeats) continue;
            if (req.NeedProjector && !r.Equipment.Contains("投影", StringComparison.OrdinalIgnoreCase)) continue;
            if (req.NeedBoard && !r.Equipment.Contains("白板", StringComparison.OrdinalIgnoreCase) && !r.Equipment.Contains("黑板", StringComparison.OrdinalIgnoreCase)) continue;
            if (!string.IsNullOrWhiteSpace(req.EquipmentKeyword) && !r.Equipment.Contains(req.EquipmentKeyword, StringComparison.OrdinalIgnoreCase)) continue;

            var eval = EvaluateSnapshotRoom(snap, r, date, start, end);
            if (!eval.Free) {
                if (eval.CanWaitlist) {
                    waitlistCandidates.Add(new(
                        "room", r.Id, RoomLabel(snap, r),
                        $"{r.Floor}层 · {r.Capacity}座 · {(mode == "seat" ? "按座已满" : "包场已占")} · {r.Equipment}",
                        r.Building, r.Id, 45.0,
                        [$"当前{eval.BlockReason}，可一键加入候补队列"],
                        queryDateStr, start, end, mode, 0, WaitlistOnly: true));
                }
                continue;
            }

            double score = 60.0;
            var reasons = new List<string>();
            if (mode == "seat") {
                reasons.Add($"按座预约 · 剩余 {eval.RemainingSeats}/{r.Capacity} 座");
                double freeRatio = (double)eval.RemainingSeats / Math.Max(1, r.Capacity);
                score += Math.Round(freeRatio * 10.0, 1);
            } else {
                reasons.Add("包场独占可用");
            }

            // 1. A22: 适度奖励连续空闲，避免永远把整天无人问津的大房排在最前
            int freeUntil = ContinuousFreeUntil(snap, r, date, start);
            int freeDuration = Math.Max(end - start, freeUntil - start);
            double durBonus = Math.Min(10.0, freeDuration / 30.0);
            score += durBonus;
            reasons.Add($"连续空闲至 {Clock(freeUntil)}");

            // 2. A24: 均衡容量契合度（避免无条件偏好超大房）
            if (minSeats > 0) {
                double ratio = (double)r.Capacity / Math.Max(1, minSeats);
                if (ratio <= 1.45) { score += 16.0; reasons.Add($"容量精准契合（{r.Capacity}座）"); }
                else if (ratio <= 2.2) { score += 10.0; reasons.Add($"容量适中（{r.Capacity}座）"); }
                else { score += 2.0; }
            } else if (mode == "exclusive") {
                // 未指定座位数时偏好中小容量常用教室，避免浪费百人大教室
                score += r.Capacity <= 72 ? 6.0 : 2.0;
            }

            // 3. Distance proximity from origin building
            if (origin != null) {
                var rb = snap.Buildings.FirstOrDefault(b => b.Id == r.Building);
                if (rb != null) {
                    double dist = Math.Sqrt(Math.Pow(rb.X - origin.X, 2) + Math.Pow(rb.Z - origin.Z, 2));
                    if (rb.Id == origin.Id) {
                        score += 16.0;
                        reasons.Add($"位于目标建筑 {origin.Name}");
                    } else {
                        double nearBonus = Math.Max(0, 12.0 - dist / 45.0);
                        score += nearBonus;
                        reasons.Add($"距{origin.Name}约 {Math.Round(dist)}m");
                    }
                }
            }

            // 4. Equipment richness & moderate history affinity (A24: cap history boost so it doesn't dominate fit)
            if (r.Equipment.Contains("投影")) { score += 3.0; }
            if (userHistory.TryGetValue(r.Id, out int histCount) && histCount > 0) {
                score += Math.Min(5.0, histCount * 1.5);
                reasons.Add($"您曾预约过 {histCount} 次");
            }

            scored.Add(new(
                "room", r.Id, RoomLabel(snap, r),
                $"{r.Floor}层 · {r.Capacity}座 · {(mode == "seat" ? $"按座剩{eval.RemainingSeats}座" : r.Kind)} · {r.Equipment}",
                r.Building, r.Id, Math.Round(score, 1), reasons.ToArray(),
                queryDateStr, start, end, mode, eval.RemainingSeats, WaitlistOnly: false));
        }

        if (scored.Count == 0 && waitlistCandidates.Count > 0) {
            if (req.IncludeWaitlist) {
                if (string.IsNullOrEmpty(notice)) {
                    notice = $"当前时段暂无直接空闲空间，已为您列出 {Math.Min(limit, waitlistCandidates.Count)} 间可加入候补队列的空间";
                }
                return waitlistCandidates.OrderBy(x => x.Title).Take(limit).ToArray();
            }
            if (string.IsNullOrEmpty(notice)) {
                notice = $"当前时段暂无直接空闲空间，有 {waitlistCandidates.Count} 间满足条件的房间可加入候补队列（如 {string.Join("、", waitlistCandidates.Take(3).Select(x => x.Title))}）";
            }
        }

        return scored.OrderByDescending(x => x.Score).ThenBy(x => x.Title).Take(limit).ToArray();
    }

    // --- D1 & T-AI4: 4-Way Course Conflict Detection & Zero-Conflict Reschedule Proposals ---
    public static CourseConflictAnalysis AnalyzeCourseConflicts(CampusReadOnlySnapshot snap, CourseConflictRequest req) {
        var conflicts = new List<CourseConflictItem>();
        int sw = Math.Clamp(req.StartWeek ?? 1, 1, snap.TotalWeeks);
        int ew = Math.Clamp(req.EndWeek ?? snap.TotalWeeks, sw, snap.TotalWeeks);
        int wt = Math.Clamp(req.WeekType ?? 0, 0, 2);
        var targetRoom = snap.Rooms.FirstOrDefault(r => r.Id == req.Room);
        var reqEquip = (req.RequiredEquipment ?? "").Trim();
        if (string.IsNullOrEmpty(reqEquip)) {
            // Infer implicit equipment requirements from course name
            if (req.Name.Contains("实验") || req.Name.Contains("实训")) reqEquip = "实验";
            else if (req.Name.Contains("上机") || req.Name.Contains("程序设计") || req.Name.Contains("编程")) reqEquip = "投影";
        }
        var equipTokens = reqEquip.Split([',', '，', '/', ' '], StringSplitOptions.RemoveEmptyEntries);

        // 1. Equipment & capacity conflict (4th conflict category!)
        if (targetRoom == null) {
            conflicts.Add(new("设备/教室", "high", $"教室编码不存在：{req.Room}", req.Room));
        } else {
            if (!IsTeachingRoom(targetRoom)) {
                conflicts.Add(new("设备/教室", "high", $"{RoomLabel(snap, targetRoom)} 属于非教学空间（{targetRoom.Kind}），不可排课", targetRoom.Id));
            }
            if (req.MinCapacity.HasValue && req.MinCapacity.Value > 0 && targetRoom.Capacity < req.MinCapacity.Value) {
                conflicts.Add(new("设备/容量", "high", $"{RoomLabel(snap, targetRoom)} 容量 {targetRoom.Capacity} 座，小于课程需求 {req.MinCapacity.Value} 座", targetRoom.Id));
            }
            if (equipTokens.Length > 0) {
                var missing = equipTokens.Where(tok => !targetRoom.Equipment.Contains(tok, StringComparison.OrdinalIgnoreCase)).ToArray();
                if (missing.Length > 0) {
                    conflicts.Add(new("设备", "medium", $"{RoomLabel(snap, targetRoom)} 缺少课程所需设备：{string.Join("、", missing)}（当前配置：{targetRoom.Equipment}）", targetRoom.Id));
                }
            }
        }

        // 2-4. Room / Teacher / Class overlap conflicts (respecting StartWeek..EndWeek & Odd/Even WeekType)
        foreach (var c in snap.Courses) {
            if (!string.IsNullOrWhiteSpace(req.CourseId) && string.Equals(c.Id, req.CourseId, StringComparison.OrdinalIgnoreCase)) continue;
            if (c.Day != req.Day || !Overlaps(c.Start, c.End, req.Start, req.End)) continue;
            if (!WeeksOverlap(sw, ew, wt, c.StartWeek, c.EndWeek, c.WeekType)) continue;

            if (c.Room == req.Room) {
                conflicts.Add(new("教室", "high", $"教室时段重叠：与「{c.Name}」（{ClassLabel(snap, c.ClassId)}，{Clock(c.Start)}-{Clock(c.End)}）冲突", c.Id.ToString()));
            }
            bool sameTeacher = (!string.IsNullOrWhiteSpace(req.TeacherId) && string.Equals(c.TeacherId, req.TeacherId, StringComparison.OrdinalIgnoreCase))
                || (string.IsNullOrWhiteSpace(req.TeacherId) && !string.IsNullOrWhiteSpace(req.Teacher) && string.Equals(c.Teacher, req.Teacher, StringComparison.OrdinalIgnoreCase));
            if (sameTeacher) {
                conflicts.Add(new("教师", "high", $"教师时段冲突：{c.Teacher} 在同一时间已安排「{c.Name}」（{c.Room}）", c.Id.ToString()));
            }
            if (!string.IsNullOrWhiteSpace(req.ClassId) && string.Equals(c.ClassId, req.ClassId, StringComparison.OrdinalIgnoreCase)) {
                conflicts.Add(new("班级", "high", $"班级时段冲突：{ClassLabel(snap, c.ClassId)} 同一时间已有「{c.Name}」", c.Id.ToString()));
            }
        }

        // 周次延伸到考试周：教学教室考试周统一用于考场（只在调用方明确给了结束周时提示，默认学期末不算）
        if (req.EndWeek.HasValue && snap.ExamStartWeek <= snap.TotalWeeks && ew >= snap.ExamStartWeek) {
            conflicts.Add(new("考试周", "medium", $"结束周为第 {ew} 周，已进入考试周（第 {snap.ExamStartWeek} 周起），教学教室考试周统一用于考场", req.Room));
        }

        // 5-6. Dated bookings and in-progress maintenance on the weeks this course would actually run
        if (targetRoom != null) {
            if (RecurringBookingClash(snap, targetRoom.Id, req.Day, req.Start, req.End, sw, ew, wt) is { } bk) {
                conflicts.Add(new("预约", "medium", $"教室在 {bk.Date:yyyy-MM-dd} {Clock(bk.Start)}-{Clock(bk.End)} 已有{bk.Status}预约", bk.Id.ToString()));
            }
            if (RecurringMaintenanceClash(snap, targetRoom, req.Day, req.Start, req.End, sw, ew, wt)) {
                conflicts.Add(new("维护", "medium", $"{RoomLabel(snap, targetRoom)} 存在处理中的维修工单，排课周次内可能无法使用", targetRoom.Id));
            }
        }

        // 替代方案只排到考试周前一周：教学教室考试周统一用于考场
        bool examConfigured = snap.ExamStartWeek <= snap.TotalWeeks;
        bool spansExam = examConfigured && sw < snap.ExamStartWeek && ew >= snap.ExamStartWeek;
        bool insideExam = examConfigured && sw >= snap.ExamStartWeek;
        int altEw = spansExam ? snap.ExamStartWeek - 1 : ew;
        var examNote = spansExam ? $"；周次截至第 {altEw} 周，考试周（第 {snap.ExamStartWeek} 周起）不排课"
            : insideExam ? $"；注意：所选周次在考试周内（第 {snap.ExamStartWeek} 周起），教学教室届时统一用于考场"
            : "";
        // 与落库校验同一口径：收窄后的周次里没有匹配的单/双周就给不出可采纳的方案
        bool altHasWeeks = WeeksOverlap(sw, altEw, wt, sw, altEw, wt);
        if (!altHasWeeks) {
            conflicts.Add(new("周次", "medium", $"{(spansExam ? "考试周前的" : "")}第 {sw}-{altEw} 周内没有{(wt == 1 ? "单周" : "双周")}教学周，无法给出替代方案，请调整起止周或单双周", ""));
        }

        bool IsCandidateFree(RoRoom candRoom, int candDay, int candStart, int candEnd) {
            if (!IsTeachingRoom(candRoom)) return false;
            if (req.MinCapacity.HasValue && candRoom.Capacity < req.MinCapacity.Value) return false;
            if (equipTokens.Any(tok => !candRoom.Equipment.Contains(tok, StringComparison.OrdinalIgnoreCase))) return false;
            if (RecurringBookingClash(snap, candRoom.Id, candDay, candStart, candEnd, sw, altEw, wt) != null) return false;
            if (RecurringMaintenanceClash(snap, candRoom, candDay, candStart, candEnd, sw, altEw, wt)) return false;
            foreach (var c in snap.Courses) {
                if (!string.IsNullOrWhiteSpace(req.CourseId) && string.Equals(c.Id, req.CourseId, StringComparison.OrdinalIgnoreCase)) continue;
                if (c.Day != candDay || !Overlaps(c.Start, c.End, candStart, candEnd)) continue;
                if (!WeeksOverlap(sw, altEw, wt, c.StartWeek, c.EndWeek, c.WeekType)) continue;
                if (c.Room == candRoom.Id) return false;
                bool sameTeacher = (!string.IsNullOrWhiteSpace(req.TeacherId) && string.Equals(c.TeacherId, req.TeacherId, StringComparison.OrdinalIgnoreCase))
                    || (string.IsNullOrWhiteSpace(req.TeacherId) && !string.IsNullOrWhiteSpace(req.Teacher) && string.Equals(c.Teacher, req.Teacher, StringComparison.OrdinalIgnoreCase));
                if (sameTeacher) return false;
                if (!string.IsNullOrWhiteSpace(req.ClassId) && string.Equals(c.ClassId, req.ClassId, StringComparison.OrdinalIgnoreCase)) return false;
            }
            return true;
        }

        // Generate up to 3 zero-conflict reschedule proposals (never auto-mutates DB!)
        var proposals = new List<RescheduleProposal>();
        bool hasTeacherOrClassConflict = conflicts.Any(x => x.Type is "教师" or "班级");

        // Strategy 1: Alternative Room in same time slot (if teacher & class are free)
        if (altHasWeeks && !hasTeacherOrClassConflict) {
            var altRooms = snap.Rooms
                .Where(r => r.Id != req.Room && IsCandidateFree(r, req.Day, req.Start, req.End))
                .OrderByDescending(r => targetRoom != null && r.Building == targetRoom.Building ? 1 : 0)
                .ThenBy(r => Math.Abs(r.Capacity - (req.MinCapacity ?? targetRoom?.Capacity ?? 50)))
                .Take(2);
            foreach (var ar in altRooms) {
                proposals.Add(new(
                    $"方案 {proposals.Count + 1}（换教室）", "swap-room",
                    ar.Id, RoomLabel(snap, ar), ar.Building, req.Day, req.Start, req.End,
                    $"保持 {DayName(req.Day)} {Clock(req.Start)}-{Clock(req.End)} 不变，改至 {RoomLabel(snap, ar)}（{ar.Capacity}座，{ar.Equipment}），按当前数据教室/教师/班级/设备/预约/维护均无冲突{examNote}", sw, altEw));
            }
        }

        // Strategy 2: Alternative standard period in same room (or compatible room)
        var roomForSlot = (targetRoom != null && IsTeachingRoom(targetRoom))
            ? targetRoom
            : snap.Rooms.FirstOrDefault(r => IsTeachingRoom(r) && (!req.MinCapacity.HasValue || r.Capacity >= req.MinCapacity.Value));
        if (altHasWeeks && roomForSlot != null) {
            for (int dOffset = 0; dOffset < 7 && proposals.Count < 3; dOffset++) {
                int candDay = ((req.Day - 1 + dOffset) % 7) + 1;
                foreach (var (ps, pe, plabel) in StandardPeriods) {
                    if (proposals.Count >= 3) break;
                    if (candDay == req.Day && Overlaps(ps, pe, req.Start, req.End)) continue;
                    if (IsCandidateFree(roomForSlot, candDay, ps, pe)) {
                        proposals.Add(new(
                            $"方案 {proposals.Count + 1}（换时段）", "swap-slot",
                            roomForSlot.Id, RoomLabel(snap, roomForSlot), roomForSlot.Building, candDay, ps, pe,
                            $"在 {RoomLabel(snap, roomForSlot)} 调整至 {DayName(candDay)} {plabel}，按当前数据教室/教师/班级/设备/预约/维护均无冲突{examNote}", sw, altEw));
                    }
                }
            }
        }

        return new(conflicts.Count > 0, conflicts.ToArray(), proposals.Take(3).ToArray());
    }

    // --- D4 Anomaly Alerts + D6 Semester Utilization Optimization + T-AI5 Insights ---
    /// <param name="partialScope">调用者没有 analytics:read 时快照已按权限裁剪，结果需标明只含其可见数据。</param>
    public static object BuildInsights(CampusReadOnlySnapshot snap, bool partialScope = false) {
        var today = DateOnly.FromDateTime(snap.CampusNow.DateTime);
        var teachingRooms = snap.Rooms.Where(IsTeachingRoom).ToList();
        var alerts = new List<object>();
        var optimizations = new List<object>();

        // 1. D4: Zero-usage teaching rooms across the entire semester
        var usedRoomIds = new HashSet<string>(snap.Courses.Select(c => c.Room), StringComparer.OrdinalIgnoreCase);
        foreach (var b in snap.Bookings.Where(x => x.Status == "已通过")) usedRoomIds.Add(b.Room);
        var zeroUsageRooms = teachingRooms.Where(r => !usedRoomIds.Contains(r.Id)).ToList();
        if (zeroUsageRooms.Count > 0) {
            alerts.Add(new {
                id = "zero-usage-rooms",
                severity = "medium",
                category = "空间闲置预警",
                title = $"发现 {zeroUsageRooms.Count} 间教学教室本学期零排课零预约",
                detail = $"例如：{string.Join("、", zeroUsageRooms.Take(4).Select(r => RoomLabel(snap, r)))}",
                buildingId = zeroUsageRooms[0].Building,
                roomId = zeroUsageRooms[0].Id
            });
            optimizations.Add(new {
                category = "低利用率空间开放自习",
                title = $"建议将 {Math.Min(zeroUsageRooms.Count, 8)} 间长期零使用教室设为全天候自习室",
                detail = $"优先开放 {string.Join("、", zeroUsageRooms.Take(4).Select(r => RoomLabel(snap, r)))}，可新增约 {zeroUsageRooms.Take(8).Sum(r => r.Capacity)} 个自习席位。",
                dataSource = "基于本学期 Courses 与 Bookings 真实记录统计"
            });
        }

        // 2. D4: Peak-period vacancy alert (< 15% free rooms on any weekday standard period)
        int worstPeriodFree = int.MaxValue;
        string worstLabel = "";
        int peakDay = 1;
        // 按本周实际在上的课统计：跳过不在周次范围、单双周不符和停课假期的课
        var weekMonday = today.AddDays(1 - (today.DayOfWeek == DayOfWeek.Sunday ? 7 : (int)today.DayOfWeek));
        for (int dow = 1; dow <= 5; dow++) {
            var dayDate = weekMonday.AddDays(dow - 1);
            foreach (var (ps, pe, plabel) in StandardPeriods.Take(4)) {
                int busyCount = teachingRooms.Count(r =>
                    snap.Courses.Any(c => c.Room == r.Id && CourseActiveOn(snap, c, dayDate) && Overlaps(c.Start, c.End, ps, pe)));
                int freeCount = teachingRooms.Count - busyCount;
                if (freeCount < worstPeriodFree) {
                    worstPeriodFree = freeCount;
                    worstLabel = $"{DayName(dow)} {plabel}";
                    peakDay = dow;
                }
            }
        }
        double minFreeRatio = teachingRooms.Count > 0 ? (double)worstPeriodFree / teachingRooms.Count : 1.0;
        if (minFreeRatio < 0.25) {
            alerts.Add(new {
                id = "peak-congestion",
                severity = minFreeRatio < 0.15 ? "high" : "medium",
                category = "高峰空房告急",
                title = $"{worstLabel} 空闲教学教室仅剩 {worstPeriodFree}/{teachingRooms.Count} 间（{Math.Round(minFreeRatio * 100, 1)}%）",
                detail = "建议对高峰时段错峰排课或临时启用文体/多功能教室分流。",
                buildingId = "main",
                roomId = ""
            });
            optimizations.Add(new {
                category = "高峰时段增开与错峰调课",
                title = $"{worstLabel} 教学负荷达到峰值（占用率 {Math.Round((1 - minFreeRatio) * 100, 1)}%）",
                detail = $"建议将 {DayName(peakDay)} 高峰期的选修课或大班课向晚间或周五低谷时段迁移，缓解预约排队压力。",
                dataSource = "基于本学期全校周课表负载聚合"
            });
        }

        // 3. D4: Overdue repairs (> 48h unresolved or urgent unresolved)
        var overdueRepairs = snap.Repairs.Where(r =>
            r.Status != "已完成" && (r.Urgency == "紧急" || (snap.CampusNow - r.Created).TotalHours >= 48)).ToList();
        if (overdueRepairs.Count > 0) {
            alerts.Add(new {
                id = "overdue-repairs",
                severity = "high",
                category = "工单超期/紧急预警",
                title = $"有 {overdueRepairs.Count} 条设施报修处于紧急或超 48 小时未完结状态",
                detail = $"请优先跟进：{string.Join("；", overdueRepairs.Take(3).Select(r => $"[{r.Category}/{r.Urgency}] {r.Note}"))}",
                buildingId = overdueRepairs[0].Building,
                roomId = overdueRepairs[0].Room
            });
        }

        // 4. D4: Pending booking backlog
        var pendingBookings = snap.Bookings.Where(b => b.Status == "待审核").ToList();
        if (pendingBookings.Count >= 3) {
            alerts.Add(new {
                id = "pending-bookings",
                severity = "low",
                category = "预约审核积压",
                title = $"当前有 {pendingBookings.Count} 条教室预约等待管理员审核",
                detail = "待审核预约将临时占用时段并在超时后自动释放，建议及时审批。",
                buildingId = "",
                roomId = ""
            });
        }

        // 5. D6 & T-AI5: Building utilization breakdown + Course-estimated traffic forecast (clearly labeled!)
        var buildingUtil = snap.Buildings
            .Where(b => teachingRooms.Any(r => r.Building == b.Id))
            .Select(b => {
                var bRooms = teachingRooms.Where(r => r.Building == b.Id).ToList();
                var rIds = new HashSet<string>(bRooms.Select(r => r.Id));
                int courseSlots = snap.Courses.Count(c => rIds.Contains(c.Room));
                int approvedBookings = snap.Bookings.Count(bk => rIds.Contains(bk.Room) && bk.Status == "已通过");
                // 与分析报表同一公式（TeachingUtilization）：只按教学教室的周课时计，预约不计入
                double utilPct = TeachingUtilization.Pct(bRooms.Count, TeachingUtilization.WeeklyMinutes(
                    snap.Courses.Where(c => rIds.Contains(c.Room)).Select(c => (c.Day, c.Start, c.End, c.WeekType))));
                int todayCourses = snap.Courses.Count(c => rIds.Contains(c.Room) && CourseActiveOn(snap, c, today));
                int estimatedPeakStudents = todayCourses * 42; // 42 students/class average estimate
                return new {
                    buildingId = b.Id,
                    buildingName = b.Name,
                    teachingRooms = bRooms.Count,
                    courseCount = courseSlots,
                    approvedBookings,
                    utilizationPct = utilPct,
                    estimatedDailyVisits = estimatedPeakStudents
                };
            })
            .OrderByDescending(x => x.utilizationPct)
            .ToArray();

        // 6. T-AI5: Repair category dispatch suggestions
        var repairDispatch = snap.Repairs
            .Where(r => r.Status != "已完成")
            .GroupBy(r => r.Category)
            .Select(g => new {
                category = g.Key,
                openCount = g.Count(),
                urgentCount = g.Count(x => x.Urgency is "紧急" or "加急"),
                suggestedTeam = g.Key switch {
                    "多媒体设备" or "网络通信" => "信息中心/电教运维组",
                    "照明电气" or "空调暖通" => "后勤水电暖通组",
                    "给排水" => "后勤管网抢修组",
                    _ => "物业综合维修班"
                }
            })
            .OrderByDescending(x => x.urgentCount).ThenByDescending(x => x.openCount)
            .ToArray();

        if (optimizations.Count == 0) {
            optimizations.Add(new {
                category = "资源均衡运行",
                title = "当前全校教学空间排课与预约负载分布较为均衡",
                detail = "建议结合每周预约峰值持续观察热点教学楼的晚间自习开放策略。",
                dataSource = "基于本学期全量课表与预约实时评估"
            });
        }

        return new {
            generatedAt = snap.CampusNow.ToString("O", CultureInfo.InvariantCulture),
            semester = snap.SemesterName,
            estimationNotice = partialScope ? "只统计你有权查看的预约和报修" : "",
            alerts,
            optimizations,
            buildingUtilization = buildingUtil,
            repairDispatch
        };
    }

    static async Task<(bool Ok, string Text, string Error)> TryPolishWithExternalLlmAsync(
        string question,
        string ruleSummary,
        AiStructuredItem[] items,
        LlmRuntimeConfig cfg,
        CancellationToken ct) {
        try {
            var factsBuilder = new StringBuilder();
            factsBuilder.AppendLine($"规则引擎初步结论：{ruleSummary}");
            foreach (var it in items.Take(8)) {
                factsBuilder.AppendLine($"- [{it.Kind}] {it.Title} | {it.Subtitle} | 依据：{string.Join("；", it.Reasons)}");
            }

            var sysPrompt = "你是校园数字孪生平台的只读智能查询助手。严格仅基于下方已验证的结构化只读事实作答，禁止编造不存在的教室/课程/时间，禁止输出任何 SQL 或修改数据库的建议，回答简洁清晰（不超过 220 字）。建筑和房间只写名称，不要出现内部编号、字段名或检索过程，也不要写「提示」「注意」一类的说明。";
            var userPrompt = $"用户提问：{question}\n\n已验证只读事实：\n{factsBuilder}";
            IReadOnlyList<LlmMessage> msgs = [new("system", sysPrompt), new("user", userPrompt)];
            return LlmCallOverride != null ? await LlmCallOverride(msgs, cfg, ct) : await SendChatAsync(msgs, cfg, 320, ct);
        } catch (OperationCanceledException) {
            return (false, "", "外部大模型响应超时（>4.5s），已降级为本地规则引擎");
        }
    }

    /// 发一次对话请求；兼容 OpenAI（/v1/chat/completions）与 Gemini（:generateContent）。
    /// 调用方的 ct 被取消时抛出 OperationCanceledException，其余失败返回 (false, "", 原因)。
    static async Task<(bool Ok, string Text, string Error)> SendChatAsync(
        IReadOnlyList<LlmMessage> messages, LlmRuntimeConfig cfg, int maxTokens, CancellationToken ct) {
        try {
            var endpoint = cfg.Endpoint.Trim();
            using var req = new HttpRequestMessage(HttpMethod.Post, endpoint);
            if (endpoint.Contains("generativelanguage.googleapis.com", StringComparison.OrdinalIgnoreCase)) {
                req.Headers.Add("x-goog-api-key", cfg.ApiKey);
                // Gemini 没有 system 角色：并入第一条 user；assistant 对应 model
                var sys = string.Join("\n\n", messages.Where(m => m.Role == "system").Select(m => m.Content));
                var turns = messages.Where(m => m.Role != "system").ToList();
                var contents = turns.Select((m, i) => new {
                    role = m.Role == "assistant" ? "model" : "user",
                    parts = new[] { new { text = i == 0 && sys.Length > 0 ? $"{sys}\n\n{m.Content}" : m.Content } }
                }).ToArray();
                var generationConfig = new { temperature = 0.2, maxOutputTokens = maxTokens };
                req.Content = new StringContent(JsonSerializer.Serialize(new { contents, generationConfig }), Encoding.UTF8, "application/json");
            } else {
                req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", cfg.ApiKey);
                var body = new {
                    model = string.IsNullOrWhiteSpace(cfg.Model) ? "gpt-4o-mini" : cfg.Model,
                    temperature = 0.2,
                    max_tokens = maxTokens,
                    messages = messages.Select(m => new { role = m.Role, content = m.Content }).ToArray()
                };
                req.Content = new StringContent(JsonSerializer.Serialize(body), Encoding.UTF8, "application/json");
            }

            using var resp = await LlmHttp.SendAsync(req, HttpCompletionOption.ResponseContentRead, ct);
            if (!resp.IsSuccessStatusCode) {
                return (false, "", $"外部大模型返回 HTTP {(int)resp.StatusCode}，已降级为本地规则引擎");
            }
            var raw = await resp.Content.ReadAsByteArrayAsync(ct);
            using var doc = JsonDocument.Parse(raw);
            var root = doc.RootElement;

            // Parse OpenAI format
            if (root.TryGetProperty("choices", out var choices) && choices.ValueKind == JsonValueKind.Array && choices.GetArrayLength() > 0
                && choices[0].TryGetProperty("message", out var message)
                && message.TryGetProperty("content", out var content) && content.ValueKind == JsonValueKind.String) {
                var msg = content.GetString() ?? "";
                if (!string.IsNullOrWhiteSpace(msg)) return (true, msg, "");
            }
            // Parse Gemini format
            if (root.TryGetProperty("candidates", out var cands) && cands.ValueKind == JsonValueKind.Array && cands.GetArrayLength() > 0
                && cands[0].TryGetProperty("content", out var gContent)
                && gContent.TryGetProperty("parts", out var parts) && parts.ValueKind == JsonValueKind.Array) {
                // 长回答会被拆成多段 parts，要全部拼起来
                var text = string.Concat(parts.EnumerateArray()
                    .Where(p => p.ValueKind == JsonValueKind.Object && p.TryGetProperty("text", out var t) && t.ValueKind == JsonValueKind.String)
                    .Select(p => p.GetProperty("text").GetString()));
                if (!string.IsNullOrWhiteSpace(text)) return (true, text, "");
            }
            return (false, "", "外部大模型返回格式无法解析，已降级为本地规则引擎");
        } catch (OperationCanceledException) when (ct.IsCancellationRequested) {
            throw;
        } catch (TaskCanceledException) {
            return (false, "", "外部大模型响应超时（>4.5s），已降级为本地规则引擎");
        } catch (HttpRequestException ex) when (ex.Message.Contains("buffer", StringComparison.OrdinalIgnoreCase)) {
            return (false, "", "外部大模型响应体超过 256KB 上限，已降级为本地规则引擎");
        } catch {
            return (false, "", "外部大模型连接失败，已降级为本地规则引擎");
        }
    }
}
