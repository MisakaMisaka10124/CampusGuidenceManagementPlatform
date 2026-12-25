using System.Globalization;
using System.Text;

// 「校园命令行」：给大模型用的只读查询命令（X-10）。
// 这不是 shell：不启动任何进程、不拼 SQL、不读文件，只在 CampusReadOnlySnapshot 上做内存查询；
// 快照已按调用者权限裁剪（访客看不到教师账号、他人预约用途等），命令不会越过快照能看到的范围。
static partial class ReadOnlyKnowledgeService {
    internal const int CliMaxOutputChars = 1500;
    const int CliMaxCommandLength = 200;

    internal const string CliManual = """
可用只读命令（每行一条，以「$ 」开头；日期 YYYY-MM-DD 或 today/tomorrow，时间 HH:MM）：
$ help
$ calendar [--date D]                         某天的教学周、考试周、假期与校历事件
$ rooms free --date D --start HH:MM --end HH:MM [--seats N] [--projector] [--board] [--equip 关键词] [--building 建筑名称]（只列该楼）
$ room schedule <教室ID或名称> [--date D]       某教室当天的课程、预约与维修
$ teacher schedule <教师姓名或账号> [--date D]   不带日期时列出整学期周课表
$ class schedule <班级ID或名称> [--date D]
$ building info <建筑ID或名称>                  楼层、教室数与教学周利用率
$ bookings mine                               当前账号自己的预约
$ repairs list [--building 建筑名称]             处理中/待处理的报修（按权限可见范围）
$ announcements [--limit N]
$ stats utilization [--building 建筑名称]         教学周利用率（与分析报表同一公式）
""";

    static readonly Dictionary<string, (string[] Subs, string[] Options, string[] Flags)> CliGrammar = new() {
        ["help"] = ([], [], []),
        ["calendar"] = ([], ["date"], []),
        ["rooms"] = (["free"], ["date", "start", "end", "seats", "equip", "building"], ["projector", "board"]),
        ["room"] = (["schedule"], ["date"], []),
        ["teacher"] = (["schedule"], ["date"], []),
        ["class"] = (["schedule"], ["date"], []),
        ["building"] = (["info"], [], []),
        ["bookings"] = (["mine"], [], []),
        ["repairs"] = (["list"], ["building"], []),
        ["announcements"] = ([], ["limit"], []),
        ["stats"] = (["utilization"], ["building"], []),
    };

    static bool CliAllowedChar(char ch) =>
        char.IsLetterOrDigit(ch) || ch is ' ' or '-' or ':' or '.' or '_' or '/' or '#' or '·' or '"'
            or '(' or ')' or '（' or '）' or '、';

    /// 解析一行命令；任何不在白名单里的字符、未知命令或参数都直接报错，不做「尽量理解」。
    internal static bool TryParseCli(string line, out string error, out (string Verb, string? Sub, List<string> Args, Dictionary<string, string?> Options) parsed) {
        parsed = default;
        error = "";
        var text = (line ?? "").Trim();
        if (text.StartsWith('$')) text = text[1..].Trim();
        if (text.Length == 0) { error = "空命令"; return false; }
        if (text.Length > CliMaxCommandLength) { error = "命令过长"; return false; }
        var bad = text.FirstOrDefault(ch => !CliAllowedChar(ch));
        if (bad != default) { error = $"不支持的字符「{bad}」：这里不是 shell，只能使用 help 列出的只读命令"; return false; }

        var tokens = new List<string>();
        var sb = new StringBuilder();
        bool quoted = false;
        foreach (var ch in text) {
            if (ch == '"') { quoted = !quoted; continue; }
            if (ch == ' ' && !quoted) {
                if (sb.Length > 0) { tokens.Add(sb.ToString()); sb.Clear(); }
                continue;
            }
            sb.Append(ch);
        }
        if (quoted) { error = "引号未闭合"; return false; }
        if (sb.Length > 0) tokens.Add(sb.ToString());
        if (tokens.Count == 0) { error = "空命令"; return false; }

        var verb = tokens[0].ToLowerInvariant();
        if (!CliGrammar.TryGetValue(verb, out var g)) { error = $"未知命令「{tokens[0]}」，可用 help 查看"; return false; }
        int i = 1;
        string? sub = null;
        if (g.Subs.Length > 0) {
            if (tokens.Count < 2 || !g.Subs.Contains(tokens[1].ToLowerInvariant())) {
                error = $"{verb} 需要子命令：{string.Join(" / ", g.Subs)}";
                return false;
            }
            sub = tokens[1].ToLowerInvariant();
            i = 2;
        }
        var args = new List<string>();
        var opts = new Dictionary<string, string?>(StringComparer.OrdinalIgnoreCase);
        for (; i < tokens.Count; i++) {
            var t = tokens[i];
            if (t.StartsWith("--", StringComparison.Ordinal)) {
                var name = t[2..].ToLowerInvariant();
                if (g.Flags.Contains(name)) { opts[name] = null; continue; }
                if (!g.Options.Contains(name)) { error = $"{verb} 不支持参数 --{name}"; return false; }
                if (i + 1 >= tokens.Count || tokens[i + 1].StartsWith("--", StringComparison.Ordinal)) {
                    error = $"--{name} 缺少取值";
                    return false;
                }
                opts[name] = tokens[++i];
            } else {
                args.Add(t);
            }
        }
        parsed = (verb, sub, args, opts);
        return true;
    }

    /// 执行一条命令并返回文本结果（已截断）；出错时以「error:」开头。
    internal static string ExecuteCli(CampusReadOnlySnapshot snap, string line) {
        if (!TryParseCli(line, out var err, out var cmd)) return $"error: {err}";
        string output;
        try {
            output = RunCli(snap, cmd.Verb, cmd.Sub, cmd.Args, cmd.Options);
        } catch (CliError e) {
            output = $"error: {e.Message}";
        } catch (Exception e) when (e is not OperationCanceledException) {
            output = "error: 命令执行失败";
        }
        return output.Length > CliMaxOutputChars ? output[..CliMaxOutputChars] + "\n…（输出已截断）" : output;
    }

    sealed class CliError(string message) : Exception(message);

    static DateOnly CliDate(CampusReadOnlySnapshot snap, Dictionary<string, string?> o) {
        var today = DateOnly.FromDateTime(snap.CampusNow.DateTime);
        if (!o.TryGetValue("date", out var v) || string.IsNullOrEmpty(v)) return today;
        if (v.Equals("today", StringComparison.OrdinalIgnoreCase)) return today;
        if (v.Equals("tomorrow", StringComparison.OrdinalIgnoreCase)) return today.AddDays(1);
        if (DateOnly.TryParseExact(v, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var d)) return d;
        throw new CliError($"日期「{v}」格式应为 YYYY-MM-DD");
    }

    static int CliTime(Dictionary<string, string?> o, string key) {
        if (!o.TryGetValue(key, out var v) || string.IsNullOrEmpty(v)) throw new CliError($"缺少 --{key} HH:MM");
        if (TimeOnly.TryParseExact(v, ["H:mm", "HH:mm"], CultureInfo.InvariantCulture, DateTimeStyles.None, out var t)) return t.Hour * 60 + t.Minute;
        throw new CliError($"时间「{v}」格式应为 HH:MM");
    }

    static int CliInt(Dictionary<string, string?> o, string key, int fallback, int min, int max) {
        if (!o.TryGetValue(key, out var v) || string.IsNullOrEmpty(v)) return fallback;
        if (!int.TryParse(v, NumberStyles.Integer, CultureInfo.InvariantCulture, out var n)) throw new CliError($"--{key} 应为整数");
        return Math.Clamp(n, min, max);
    }

    /// --building 同时接受建筑 ID 和名称（「A座」「A座教学楼」都解析到同一栋），模型不必知道内部 ID。
    static string? CliBuildingId(CampusReadOnlySnapshot snap, Dictionary<string, string?> o) {
        if (!o.TryGetValue("building", out var raw) || string.IsNullOrWhiteSpace(raw)) return null;
        return CliResolve(snap.Buildings, raw.Trim(), x => x.Id, x => x.Name, "建筑").Id;
    }

    static string CliArg(List<string> args, string what) {
        if (args.Count == 0) throw new CliError($"缺少{what}");
        return string.Join(" ", args);
    }

    /// 按 ID 精确匹配，否则按名称包含匹配；多个命中时列出候选让模型换更精确的写法。
    static T CliResolve<T>(IEnumerable<T> all, string key, Func<T, string> id, Func<T, string> name, string what) {
        var list = all.ToList();
        var exact = list.Where(x => string.Equals(id(x), key, StringComparison.OrdinalIgnoreCase)).ToList();
        if (exact.Count == 1) return exact[0];
        var byName = list.Where(x => string.Equals(name(x), key, StringComparison.OrdinalIgnoreCase)).ToList();
        if (byName.Count == 1) return byName[0];
        var partial = list.Where(x => name(x).Contains(key, StringComparison.OrdinalIgnoreCase)).ToList();
        if (partial.Count == 1) return partial[0];
        if (partial.Count == 0) throw new CliError($"没有找到{what}「{key}」");
        throw new CliError($"「{key}」匹配到多个{what}：{string.Join("、", partial.Take(8).Select(x => $"{name(x)}({id(x)})"))}，请用 ID");
    }

    static string CourseLine(CampusReadOnlySnapshot snap, RoCourse c, bool withDay) {
        var room = snap.Rooms.FirstOrDefault(r => r.Id == c.Room);
        var weeks = c.WeekType switch { 1 => "单周", 2 => "双周", _ => "每周" };
        return $"{(withDay ? DayName(c.Day) + " " : "")}{Clock(c.Start)}-{Clock(c.End)} {c.Name} | {(room == null ? c.Room : RoomLabel(snap, room))} | {ClassLabel(snap, c.ClassId)} | {c.Teacher} | 第{c.StartWeek}-{c.EndWeek}周{weeks}";
    }

    static string RunCli(CampusReadOnlySnapshot snap, string verb, string? sub, List<string> args, Dictionary<string, string?> o) {
        var sb = new StringBuilder();
        switch (verb) {
            case "help":
                return CliManual;

            case "calendar": {
                var d = CliDate(snap, o);
                int w = WeekOfDate(snap, d);
                sb.AppendLine($"{d:yyyy-MM-dd} {DayName(d.DayOfWeek == DayOfWeek.Sunday ? 7 : (int)d.DayOfWeek)}，学期「{snap.SemesterName}」第 {w} 周（共 {snap.TotalWeeks} 周，第 {snap.ExamStartWeek} 周起为考试周）");
                if (w < 1 || w > snap.TotalWeeks) sb.AppendLine("不在学期教学周内");
                if (HolidayOn(snap, d) is { } h) sb.AppendLine($"假期：{h.Title}（{h.StartDate:yyyy-MM-dd} 至 {h.EndDate:yyyy-MM-dd}）");
                if (ExamOn(snap, d) is { } ex) sb.AppendLine($"考试周：{ex.Title}");
                foreach (var e in snap.CalendarEvents.Where(e => d >= e.StartDate && d <= e.EndDate && e.Kind is not "holiday" and not "exam"))
                    sb.AppendLine($"校历事件：{e.Title}（{e.Kind}）");
                return sb.ToString().TrimEnd();
            }

            case "rooms": {
                var d = CliDate(snap, o);
                int start = CliTime(o, "start"), end = CliTime(o, "end");
                if (end <= start) throw new CliError("--end 必须晚于 --start");
                o.TryGetValue("equip", out var equip);
                var bid = CliBuildingId(snap, o);
                var scope = string.IsNullOrEmpty(bid)
                    ? snap
                    : snap with { Rooms = snap.Rooms.Where(r => string.Equals(r.Building, bid, StringComparison.OrdinalIgnoreCase)).ToList() };
                var items = RecommendRooms(scope, new RoomRecommendRequest(
                    d.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), start, end,
                    CliInt(o, "seats", 0, 0, 500), o.ContainsKey("projector"), o.ContainsKey("board"),
                    bid, equip, 10), out var notice);
                if (notice.Length > 0) sb.AppendLine($"提示：{notice}");
                if (items.Length == 0) sb.AppendLine("没有符合条件的空闲教学教室");
                foreach (var it in items) sb.AppendLine($"{it.Title}（{it.RoomId}）| {it.Subtitle} | {string.Join("；", it.Reasons)}");
                return sb.ToString().TrimEnd();
            }

            case "room": {
                var room = CliResolve(snap.Rooms, CliArg(args, "教室"), r => r.Id, r => RoomLabel(snap, r), "教室");
                var d = CliDate(snap, o);
                sb.AppendLine($"{RoomLabel(snap, room)}（{room.Id}）{room.Capacity}座 {room.Kind} {room.Equipment}，{d:yyyy-MM-dd}：");
                if (HolidayOn(snap, d) is { } h) sb.AppendLine($"当天为假期「{h.Title}」，不排课");
                if (IsRoomUnderMaintenance(snap, room, d, 480)) sb.AppendLine("当天有处理中的维修，可能不可用");
                var courses = snap.Courses.Where(c => c.Room == room.Id && CourseActiveOn(snap, c, d)).OrderBy(c => c.Start).ToList();
                var bookings = snap.Bookings.Where(b => b.Room == room.Id && b.Date == d && b.Status is "已通过" or "待审核").OrderBy(b => b.Start).ToList();
                foreach (var c in courses) sb.AppendLine("课程 " + CourseLine(snap, c, false));
                foreach (var b in bookings) sb.AppendLine($"预约 {Clock(b.Start)}-{Clock(b.End)} {b.Purpose}（{b.Status}）");
                if (courses.Count == 0 && bookings.Count == 0) sb.AppendLine("没有课程或预约占用");
                return sb.ToString().TrimEnd();
            }

            case "teacher": {
                if (snap.CallerRole == "guest") throw new CliError("访客不能查询教师课表，请先登录");
                var t = CliResolve(snap.Teachers, CliArg(args, "教师"), x => x.Id, x => x.RealName, "教师");
                var mine = snap.Courses.Where(c => string.Equals(c.TeacherId, t.Id, StringComparison.OrdinalIgnoreCase));
                return CliSchedule(snap, $"{TeacherCall(t.RealName)}", mine, o);
            }

            case "class": {
                var cl = CliResolve(snap.Classes, CliArg(args, "班级"), x => x.Id, x => x.Name, "班级");
                var mine = snap.Courses.Where(c => string.Equals(c.ClassId, cl.Id, StringComparison.OrdinalIgnoreCase));
                return CliSchedule(snap, cl.Name, mine, o);
            }

            case "building": {
                var b = CliResolve(snap.Buildings, CliArg(args, "建筑"), x => x.Id, x => x.Name, "建筑");
                var rooms = snap.Rooms.Where(r => r.Building == b.Id).ToList();
                var teaching = rooms.Where(IsTeachingRoom).ToList();
                sb.AppendLine($"{b.Name}（{b.Id}）{b.Kind}，{b.Floors} 层，{rooms.Count} 间房，其中教学教室 {teaching.Count} 间");
                if (teaching.Count > 0) sb.AppendLine($"教学周利用率 {BuildingUtilization(snap, teaching)}%");
                foreach (var r in rooms.Take(20)) sb.AppendLine($"{r.Name}（{r.Id}）{r.Floor}层 {r.Capacity}座 {r.Kind}");
                return sb.ToString().TrimEnd();
            }

            case "bookings": {
                if (string.IsNullOrEmpty(snap.CallerName) || snap.CallerRole == "guest") return "访客没有个人预约，请先登录";
                var mine = snap.Bookings.Where(b => string.Equals(b.Owner, snap.CallerName, StringComparison.OrdinalIgnoreCase))
                    .OrderByDescending(b => b.Date).Take(15).ToList();
                if (mine.Count == 0) return "当前账号没有预约记录";
                foreach (var b in mine) {
                    var room = snap.Rooms.FirstOrDefault(r => r.Id == b.Room);
                    sb.AppendLine($"{b.Date:yyyy-MM-dd} {Clock(b.Start)}-{Clock(b.End)} {(room == null ? b.Room : RoomLabel(snap, room))} {b.Purpose}（{b.Status}）");
                }
                return sb.ToString().TrimEnd();
            }

            case "repairs": {
                var bid = CliBuildingId(snap, o);
                var list = snap.Repairs.Where(r => r.Status != "已完成" && (string.IsNullOrEmpty(bid) || r.Building == bid))
                    .OrderByDescending(r => r.Created).Take(15).ToList();
                if (list.Count == 0) return "没有可见的未完成报修";
                foreach (var r in list)
                    sb.AppendLine($"{BuildingLabel(snap, r.Building)} {r.Room} | {r.Category} {r.Urgency} | {r.Status} | {r.Note}");
                return sb.ToString().TrimEnd();
            }

            case "announcements": {
                int limit = CliInt(o, "limit", 5, 1, 10);
                var list = snap.Announcements.OrderByDescending(a => a.Pinned).ThenByDescending(a => a.Created).Take(limit).ToList();
                if (list.Count == 0) return "没有可见公告";
                foreach (var a in list) {
                    var body = a.Body.Length > 120 ? a.Body[..120] + "…" : a.Body;
                    sb.AppendLine($"{a.Created:yyyy-MM-dd}{(a.Pinned > 0 ? " [置顶]" : "")} {a.Title}：{body}");
                }
                return sb.ToString().TrimEnd();
            }

            case "stats": {
                var bid = CliBuildingId(snap, o);
                var buildings = snap.Buildings.Where(b => string.IsNullOrEmpty(bid) || b.Id == bid).ToList();
                if (buildings.Count == 0) throw new CliError($"没有找到建筑「{bid}」");
                foreach (var b in buildings) {
                    var teaching = snap.Rooms.Where(r => r.Building == b.Id && IsTeachingRoom(r)).ToList();
                    if (teaching.Count == 0) continue;
                    sb.AppendLine($"{b.Name}（{b.Id}）教学教室 {teaching.Count} 间，教学周利用率 {BuildingUtilization(snap, teaching)}%");
                }
                if (sb.Length == 0) return "所选范围没有教学教室";
                sb.AppendLine("口径：周一至周五课程分钟数 / (教学教室数 × 5 天 × 480 分钟)，单双周课按半周计");
                return sb.ToString().TrimEnd();
            }
        }
        throw new CliError($"未知命令「{verb}」");
    }

    static double BuildingUtilization(CampusReadOnlySnapshot snap, List<RoRoom> teachingRooms) {
        var ids = teachingRooms.Select(r => r.Id).ToHashSet();
        return TeachingUtilization.Pct(teachingRooms.Count, TeachingUtilization.WeeklyMinutes(
            snap.Courses.Where(c => ids.Contains(c.Room)).Select(c => (c.Day, c.Start, c.End, c.WeekType))));
    }

    static string CliSchedule(CampusReadOnlySnapshot snap, string who, IEnumerable<RoCourse> courses, Dictionary<string, string?> o) {
        var sb = new StringBuilder();
        if (o.ContainsKey("date")) {
            var d = CliDate(snap, o);
            var day = courses.Where(c => CourseActiveOn(snap, c, d)).OrderBy(c => c.Start).ToList();
            sb.AppendLine($"{who} {d:yyyy-MM-dd}（第 {WeekOfDate(snap, d)} 周）：");
            if (HolidayOn(snap, d) is { } h) sb.AppendLine($"当天为假期「{h.Title}」，停课");
            if (day.Count == 0) sb.AppendLine("当天没有课");
            foreach (var c in day) sb.AppendLine(CourseLine(snap, c, false));
        } else {
            var all = courses.OrderBy(c => c.Day).ThenBy(c => c.Start).ToList();
            sb.AppendLine($"{who} 本学期周课表（{all.Count} 门次）：");
            foreach (var c in all.Take(30)) sb.AppendLine(CourseLine(snap, c, true));
        }
        return sb.ToString().TrimEnd();
    }

    // ---------------- 大模型多轮协议 ----------------

    internal sealed record LlmMessage(string Role, string Content);

    /// 测试注入点：替换真实 HTTP 调用。
    internal static Func<IReadOnlyList<LlmMessage>, LlmRuntimeConfig, CancellationToken, Task<(bool Ok, string Text, string Error)>>? LlmCallOverride;

    const int CliMaxRounds = 3;
    const int CliMaxCommandsPerRound = 3;
    static readonly TimeSpan CliTotalBudget = TimeSpan.FromSeconds(12);

    internal static List<string> ExtractCliCommands(string reply) =>
        (reply ?? "").Split('\n')
            .Select(l => l.Trim().Trim('`').Trim())
            .Where(l => l.StartsWith("$ ", StringComparison.Ordinal))
            .Select(l => l[2..].Trim())
            .Where(l => l.Length > 0)
            .ToList();

    /// 让模型通过只读命令自行查数据再作答；返回执行过的命令供前端展示与审计。
    internal static async Task<(bool Ok, string Answer, List<string> Commands, string Error)> TryAnswerWithCampusCliAsync(
        CampusReadOnlySnapshot snap, string question, string ruleHint, LlmRuntimeConfig cfg, CancellationToken ct) {
        using var budget = CancellationTokenSource.CreateLinkedTokenSource(ct);
        budget.CancelAfter(CliTotalBudget);
        var today = DateOnly.FromDateTime(snap.CampusNow.DateTime);
        var sys = $"""
你是校园数字孪生平台的只读查询助手。你不能直接访问数据库，只能通过下面的只读命令查询数据。
需要数据时，只输出命令行（每行以「$ 」开头，一次最多 {CliMaxCommandsPerRound} 条），不要输出其他内容；系统会把结果发回给你。
拿到足够信息后，直接用中文给出最终回答（不超过 300 字，不要再包含以「$ 」开头的行），只依据命令输出作答，查不到就如实说明，不得编造。
最终回答面向普通师生：建筑和房间只写名称（如「A座教学楼 201-203」），不要出现括号里的内部编号、命令、参数名或查询过程，也不要写「提示」「注意」一类的说明。
当前校园时间：{snap.CampusNow:yyyy-MM-dd HH:mm}（{DayName(today.DayOfWeek == DayOfWeek.Sunday ? 7 : (int)today.DayOfWeek)}），当前用户角色：{snap.CallerRole}。
{CliManual}
""";
        var messages = new List<LlmMessage> {
            new("system", sys),
            new("user", $"用户提问：{question}\n\n（参考：本地规则引擎的初步结论是「{ruleHint}」，可能不准确，请以命令查询结果为准。）")
        };
        var executed = new List<string>();
        try {
            for (int round = 0; round <= CliMaxRounds; round++) {
                var (ok, reply, err) = await CallLlmAsync(messages, cfg, budget.Token);
                if (!ok) return (false, "", executed, err);
                var cmds = ExtractCliCommands(reply);
                if (cmds.Count == 0) {
                    var answer = reply.Trim();
                    return answer.Length == 0 ? (false, "", executed, "外部大模型没有给出回答") : (true, answer, executed, "");
                }
                if (round == CliMaxRounds) break;
                var results = new StringBuilder("命令输出：\n");
                foreach (var c in cmds.Take(CliMaxCommandsPerRound)) {
                    executed.Add(c);
                    results.AppendLine($"$ {c}").AppendLine(ExecuteCli(snap, c)).AppendLine();
                }
                if (cmds.Count > CliMaxCommandsPerRound) results.AppendLine($"（只执行了前 {CliMaxCommandsPerRound} 条命令）");
                if (round == CliMaxRounds - 1) results.AppendLine("这是最后一轮查询，请直接给出最终回答，不要再输出命令。");
                messages.Add(new("assistant", reply));
                messages.Add(new("user", results.ToString()));
            }
            return (false, "", executed, "外部大模型查询轮次超限，已降级为本地规则引擎");
        } catch (OperationCanceledException) when (!ct.IsCancellationRequested) {
            return (false, "", executed, "外部大模型多轮查询超过 12 秒，已降级为本地规则引擎");
        }
    }

    static Task<(bool Ok, string Text, string Error)> CallLlmAsync(IReadOnlyList<LlmMessage> messages, LlmRuntimeConfig cfg, CancellationToken ct) =>
        LlmCallOverride != null ? LlmCallOverride(messages, cfg, ct) : SendChatAsync(messages, cfg, 600, ct);
}
