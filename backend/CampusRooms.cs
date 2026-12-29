/// A、B、C 三座教学楼的真实房间表。
/// 门牌规则：相邻的两个奇数门或两个偶数门合成一间，名称写成「101-103」，id 取建筑 id 加第一个门牌号。
static class CampusRooms {
    public const string MigrationKey = "migration.teachingRoomsV2";
    public const string NotebookLabsMigrationKey = "migration.notebookLabsAsClassroom";

    public static readonly Dictionary<string, int> Floors = new(StringComparer.Ordinal) {
        ["main"] = 10,
        ["east"] = 7,
        ["west"] = 7
    };

    static readonly string[] DemoSubjects = ["高等数学", "大学英语", "大学物理", "设计基础", "数据结构", "操作系统", "计算机网络", "软件工程"];
    static readonly int[] DemoSlotHours = [8, 10, 12, 14, 16];

    public static IReadOnlyList<Room> All { get; } = Build();

    static List<Room> Build() {
        var rooms = new List<Room>();

        // A 座
        Floor(rooms, "main", 1, 124, "办公室", [("101-103", "教室"), ("102-104", "教室")]);
        Floor(rooms, "main", 2, 228, "教室", [("209-211", "心理咨询室")]);
        Floor(rooms, "main", 3, 332, "教室", []);
        Floor(rooms, "main", 4, 434, "教室", []);
        Floor(rooms, "main", 5, 524, "教室", [
            ("505", "设计软件实验室"), ("508", "全屋定制实验室"), ("511", "综合材料实验室"),
            ("513", "材料构造与施工工艺实验室"), ("515", "数字输出实验室"), ("517", "陶艺室")
        ]);
        Floor(rooms, "main", 6, 0, null, [
            ("601-603", "图书资料室"), ("605-607", "策划创意实验室"), ("606", "学生会办公室"),
            ("608-610", "案例研讨实验室（一）"), ("609", "新媒体营销推广实验室"), ("611", "网络与新媒体教研室"),
            ("612", "案例研讨实验室（二）"), ("613", "物流基础实验室"), ("614-616", "财务大数据分析实验室"),
            ("615", "财务管理教研室"), ("617", "创新创业实验室（一）"), ("619", "辅导员办公室"),
            ("621-623", "财务共享实验室")
        ]);
        Floor(rooms, "main", 7, 0, null, [
            ("708-710", "大数据可视化分析实验室"), ("709-711", "物流虚拟仿真实验室"), ("712", "物流管理教研室"),
            ("713", "互联网经营模拟实验室"), ("715", "电子商务教研室"), ("716", "院长办公室"),
            ("717-719", "智慧物流实验室"), ("718-720", "创新创业实验室（二）"), ("724-726", "多媒体演示实验室")
        ]);
        Floor(rooms, "main", 8, 0, null, [
            ("801", "朝喜文创校企合作实验室"), ("804", "数字媒体设计实验室"), ("805", "广告设计制作中心"),
            ("806", "录音棚"), ("808", "UI设计实验室"), ("816", "包装设计实验室")
        ]);
        Floor(rooms, "main", 9, 924, "办公室", []);
        Floor(rooms, "main", 10, 0, null, [
            ("1001", "室内检测实验室"), ("1002", "无障碍空间设计实验室"), ("1003", "室内设计实验室"),
            ("1006", "智慧生活体验中心"), ("1007", "集群渲染实验室"), ("1008", "3D打印实验室"),
            ("1010", "雕刻实验室"), ("1011", "景观设计实验室"), ("1015", "综合设计实验室"),
            ("1019", "非遗文创创新实验室"), ("1021", "模型制作实验室")
        ]);

        // B 座（软件学院）
        Floor(rooms, "east", 1, 0, null, [
            ("101", "未来技术中心"), ("103", "团总支学生会"), ("104", "消防控制室"), ("105", "教研室办公室"),
            ("107", "研讨室"), ("106-108", "配电室"), ("109-111", "大数据可视化实验室"), ("110-112", "教室"),
            ("113-115", "武装保卫处"), ("114-116", "大数据应用开发实验室"), ("118-120", "总务资料室"), ("122", "监控室")
        ]);
        Floor(rooms, "east", 2, 0, null, [
            ("201", "耗材库"), ("203", "体系结构与集成电路设计实验室"), ("202-204", "智能计算系统实验室"),
            ("205-207", "嵌入式系统实验室"), ("206-208", "图像识别与机器视觉实验室"), ("209", "虚拟现实研发实验室"),
            ("210-212", "机器人与人工智能实验室"), ("211-213", "机房（一）"), ("214", "教研室办公室"),
            ("215-217", "媒体版式设计实验室"), ("216", "虚拟现实教学教研室办公室"), ("218", "虚拟现实教学实验室（一）"),
            ("219-221", "摄影摄像实验室"), ("220-222", "虚拟现实应用机房"), ("223", "数据直播实验室"),
            ("224-226", "虚拟现实教学实验室（二）"), ("228-230", "全媒体演播室"), ("232-234", "微课录播室"),
            ("236-238", "IMAC苹果机房")
        ]);
        Floor(rooms, "east", 3, 0, null, [
            ("301-303", "笔记本实验室H（一）"), ("302-304", "笔记本实验室H（二）"), ("305-307", "笔记本实验室H（三）"),
            ("308", "服务器机房"), ("309", "电力室"), ("310", "更衣室"), ("311", "软件学院办公室"),
            ("312-314", "会议室"), ("313-315", "试卷库"), ("316-318", "院长办公室"), ("317-319", "辅导员办公室（一）"),
            ("320-322", "党员之家"), ("323", "党总支书记办公室"), ("324-326", "辅导员办公室（二）"),
            ("328-330", "笔记本实验室H（十一）")
        ]);
        Floor(rooms, "east", 4, 0, null, [
            ("401-403", "大数据分析与可视化实验室"), ("402-404", "网络综合实验室H"), ("405-407", "软件开发实验室（一）"),
            ("406-408", "网络基础实验室"), ("409-411", "嵌入式与物联网实验室"), ("410-412", "智能机器人实验室"),
            ("413", "网络安全联合实验室"), ("414", "项目研讨室"), ("415", "主任办公室"), ("416", "更衣室"),
            ("417-419", "笔记本实验室H（九）"), ("418", "教研室办公室"), ("421", "笔记本实验室H（十）"),
            ("422-424", "笔记本实验室H（五）"), ("423", "教师党支部书记工作室"), ("426-428", "笔记本实验室H（六）"),
            ("430-432", "笔记本实验室H（七）"), ("434-436", "笔记本实验室H（八）")
        ]);
        Floor(rooms, "east", 5, 0, null, [
            ("501-503", "智能大数据可视化实验室"), ("502-504", "智能系统应用软件实验室"), ("505-507", "智能无人系统实验室"),
            ("506-508", "校园信息化软件研发中心"), ("509-511", "游戏开发实验室"), ("510", "服务器机房"),
            ("512", "软件智能化算法实验室"), ("513", "会议室"), ("514", "综合编程与图形算法实验室"),
            ("515", "AIGC实验室"), ("516", "软件开发实验室（二）"), ("517-519", "软件开发实验室（三）"),
            ("518-520", "数字孪生虚拟仿真创新实验室"), ("521", "软件工程教研室主任办公室"), ("522-524", "虚拟现实实验室"),
            ("523", "更衣室"), ("525-527", "软件工程教研室办公室"), ("526-528", "软件开发实验室（四）"),
            ("530-532", "软件开发实验室（五）"), ("534-536", "软件开发实验室（六）")
        ]);
        rooms.Add(Make("east", 6, "601", "自习室", "自习室", 120));
        rooms.Add(Make("east", 7, "701", "自习室", "自习室", 120));

        // C 座
        rooms.Add(Make("west", 1, "101", "图书馆", "图书馆", 200));
        var westSecond = new List<(string, string)>();
        for (int door = 201; door <= 219; door += 2) westSecond.Add(($"{door}", "研讨室"));
        westSecond.AddRange([
            ("221-223", "人工智能实验室"), ("225-227", "计算机组成原理实验室"), ("229-231", "数字电路实验室"),
            ("233-235", "通信原理实验室"), ("202-204", "传感器与检测实验室"), ("206-208", "自动控制原理实验室"),
            ("210-212", "电工电子实验室"), ("214", "教研室办公室"), ("216", "教研室办公室"),
            ("218-220", "智能硬件实验室"), ("222-224", "机器人实验室"), ("226-228", "光电技术实验室"),
            ("230-232", "通信网络实验室"), ("234-236", "移动开发实验室")
        ]);
        Floor(rooms, "west", 2, 0, null, [.. westSecond]);
        Floor(rooms, "west", 3, 0, null, [
            ("301", "研讨室"), ("302-304", "电子技术实验室"), ("303", "无人机感知与飞控实验室"), ("305", "科创实验室"),
            ("306-308", "AI驱动多智能体应用实验室"), ("307", "工程创意加工实验室"), ("309-311", "信号处理实验室"),
            ("310-312", "EDA技术实验室"), ("313-315", "机器智能实验室"), ("314-316", "物联网与项目管理实验室"),
            ("317", "耗材库"), ("319-321", "工业智能实验室"), ("320-322", "智能信息处理实验室"),
            ("324-326", "单片机应用实验室"), ("328-330", "电力电子与电气传动实验室"), ("332-334", "可编程控制器实验室")
        ]);
        Floor(rooms, "west", 4, 436, "教室", []);
        Floor(rooms, "west", 5, 536, "教室", []);
        rooms.Add(Make("west", 6, "601", "自习室", "自习室", 150));
        rooms.Add(Make("west", 7, "701", "自习室", "自习室", 150));

        return rooms;
    }

    /// 先写入照片里列出的房间，再把到 maxDoor 为止剩下的门牌按奇偶两两合并，用 filler 类型补齐。
    static void Floor(List<Room> rooms, string building, int floor, int maxDoor, string? filler, (string Doors, string Name)[] named) {
        var used = new HashSet<int>();
        foreach (var (doors, name) in named) {
            var parts = doors.Split('-').Select(int.Parse).ToArray();
            foreach (var d in parts) used.Add(d);
            rooms.Add(Make(building, floor, doors, name, Classify(name), DefaultCapacity(Classify(name), parts.Length)));
        }
        if (filler == null) return;
        int baseNo = floor * 100;
        for (int parity = 1; parity <= 2; parity++) {
            var free = new List<int>();
            for (int d = baseNo + parity; d <= maxDoor; d += 2) {
                if (!used.Contains(d)) free.Add(d);
            }
            for (int i = 0; i < free.Count; i++) {
                bool pair = i + 1 < free.Count && free[i + 1] == free[i] + 2;
                var label = pair ? $"{free[i]}-{free[i + 1]}" : $"{free[i]}";
                rooms.Add(Make(building, floor, label, filler, filler, DefaultCapacity(filler, pair ? 2 : 1)));
                if (pair) i++;
            }
        }
    }

    static Room Make(string building, int floor, string doors, string name, string kind, int capacity) {
        var first = doors.Split('-')[0];
        var display = name == kind && kind is "教室" or "办公室" ? doors : $"{doors} {name}";
        return new Room(building + first, building, floor, display, capacity, kind, DefaultEquipment(kind), DefaultBookingMode(kind));
    }

    public static string DefaultBookingMode(string kind) => kind switch {
        "图书馆" or "自习室" => "seat",
        "教室" or "多媒体教室" or "研讨室" => "exclusive",
        _ => ""
    };

    public static string Classify(string name) {
        if (name == "教室" || name.Contains("笔记本实验室")) return "教室";
        if (name.Contains("心理咨询")) return "心理咨询室";
        if (name.Contains("图书馆")) return "图书馆";
        if (name.Contains("自习")) return "自习室";
        if (name.EndsWith("研讨室", StringComparison.Ordinal)) return "研讨室";
        if (name.Contains("服务器机房") || name.Contains("配电") || name.Contains("消防控制") || name.Contains("监控室")
            || name.Contains("电力室") || name.Contains("耗材库") || name.Contains("试卷库") || name.Contains("更衣室")) return "设备间";
        if (name.Contains("机房")) return "机房";
        if (name.Contains("会议室")) return "会议室";
        if (name.Contains("办公室") || name.Contains("教研室") || name.Contains("学生会") || name.Contains("保卫处")
            || name.Contains("党员之家") || name.Contains("工作室") || name.Contains("资料室")) return "办公室";
        return "实验室";
    }

    static int DefaultCapacity(string kind, int doorCount) => kind switch {
        "教室" => doorCount > 1 ? 72 : 48,
        "研讨室" => 12,
        "自习室" => 120,
        "实验室" or "机房" => doorCount > 1 ? 60 : 40,
        "会议室" => 30,
        "办公室" or "心理咨询室" => 6,
        _ => 2
    };

    static string DefaultEquipment(string kind) => kind switch {
        "教室" => "投影仪、白板",
        "研讨室" => "显示屏、白板",
        "自习室" => "自习桌椅",
        "实验室" => "实验设备",
        "机房" => "计算机",
        "图书馆" => "阅览座位",
        "会议室" => "投影仪",
        _ => "无"
    };

    /// 在给定教室上生成演示课表：每间每个工作日一节，班级和教师在同一时段不重复，也避开已有课程。
    public static void GenerateDemoCourses(State s, IReadOnlyList<Room> rooms, Func<int, (int StartWeek, int EndWeek, int WeekType)> weekPattern) {
        var classes = s.Classes.Select(c => c.Id).ToList();
        var teachers = s.Users.Where(u => u.Role == "teacher").OrderBy(u => u.Name, StringComparer.Ordinal).ToList();
        if (classes.Count == 0 || teachers.Count == 0) return;

        var busy = new Dictionary<(string Who, int Day), List<(int Start, int End)>>();
        bool IsFree(string who, int day, int start, int end) =>
            !busy.TryGetValue((who, day), out var list) || list.All(x => x.End <= start || x.Start >= end);
        void Mark(string who, int day, int start, int end) {
            if (!busy.TryGetValue((who, day), out var list)) busy[(who, day)] = list = [];
            list.Add((start, end));
        }
        foreach (var c in s.Courses) {
            Mark("c:" + c.ClassId, c.Day, c.Start, c.End);
            Mark("t:" + c.TeacherId.ToLowerInvariant(), c.Day, c.Start, c.End);
        }

        var existingIds = s.Courses.Select(c => c.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
        int seq = 0;
        for (int idx = 0; idx < rooms.Count; idx++) {
            var room = rooms[idx];
            for (int day = 1; day <= 5; day++) {
                var id = $"{room.Id}-{day}";
                if (existingIds.Contains(id)) continue;
                int slot = (room.Floor + idx + day) % DemoSlotHours.Length;
                int start = DemoSlotHours[slot] * 60, end = start + 90;
                string? cls = null;
                for (int k = 0; k < classes.Count && cls == null; k++) {
                    var cand = classes[(idx * 7 + day * 3 + k) % classes.Count];
                    if (IsFree("c:" + cand, day, start, end)) cls = cand;
                }
                Account? tea = null;
                for (int k = 0; k < teachers.Count && tea == null; k++) {
                    var cand = teachers[(idx * 5 + day * 11 + k) % teachers.Count];
                    if (IsFree("t:" + cand.Name.ToLowerInvariant(), day, start, end)) tea = cand;
                }
                if (cls == null || tea == null) continue;
                Mark("c:" + cls, day, start, end);
                Mark("t:" + tea.Name.ToLowerInvariant(), day, start, end);
                var (sw, ew, wt) = weekPattern(seq++);
                var subject = DemoSubjects[(room.Floor + idx + day - 1) % DemoSubjects.Length];
                s.Courses.Add(new Course(id, room.Id, day, start, end, subject, cls, tea.Name, tea.RealName, sw, ew, wt));
                existingIds.Add(id);
            }
        }
    }

    /// 一次性重建三座教学楼的房间：删掉旧房间及挂在上面的课程、预约、候补和报修，写入新房间并重新生成演示课表。
    /// 执行过一次后不再运行，之后管理员对房间的修改不会被覆盖。
    public static bool ApplyMigration(State s, Func<int, (int StartWeek, int EndWeek, int WeekType)> weekPattern) {
        if (s.GetMeta(MigrationKey) == "1") return false;
        s.SetMeta(MigrationKey, "1");

        var targets = Floors.Keys.Where(id => s.Buildings.Any(b => b.Id == id)).ToHashSet(StringComparer.Ordinal);
        var oldRoomIds = s.Rooms.Where(r => targets.Contains(r.Building)).Select(r => r.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
        s.Courses.RemoveAll(c => oldRoomIds.Contains(c.Room));
        s.Bookings.RemoveAll(b => oldRoomIds.Contains(b.Room));
        s.Waitlists.RemoveAll(w => oldRoomIds.Contains(w.Room));
        s.Repairs.RemoveAll(r => oldRoomIds.Contains(r.Room));
        s.Rooms.RemoveAll(r => targets.Contains(r.Building));

        var added = All.Where(r => targets.Contains(r.Building)).ToList();
        s.Rooms.AddRange(added);
        for (int i = 0; i < s.Buildings.Count; i++) {
            var b = s.Buildings[i];
            if (targets.Contains(b.Id)) s.Buildings[i] = b with { Floors = Floors[b.Id] };
        }
        GenerateDemoCourses(s, added.Where(r => r.Kind == "教室").ToList(), weekPattern);
        return true;
    }

    /// 笔记本实验室实际按教室使用：只改已存房间的类型和默认设备，不动课程与预约。执行一次后不再运行。
    public static bool ApplyNotebookLabsMigration(State s) {
        if (s.GetMeta(NotebookLabsMigrationKey) == "1") return false;
        s.SetMeta(NotebookLabsMigrationKey, "1");
        for (int i = 0; i < s.Rooms.Count; i++) {
            var r = s.Rooms[i];
            if (r.Kind == "实验室" && r.Name.Contains("笔记本实验室", StringComparison.Ordinal)) {
                s.Rooms[i] = r with { Kind = "教室", Equipment = DefaultEquipment("教室"), BookingMode = DefaultBookingMode("教室") };
            }
        }
        return true;
    }
}
