using Xunit;

public class KnowledgeServiceTests {
    // 2026-03-02 是周一，作为第 1 周；第 17 周起是考试周（2026-06-22 起）
    static readonly DateTimeOffset Now = new(2026, 3, 10, 9, 0, 0, TimeSpan.FromHours(8));

    static Account Teacher(string name, string real) =>
        new(name, "teacher", real, name + "-code", "", "", "s", "h", 0, 0);

    static State Base() {
        var s = new State();
        s.SetMeta("semester.startDate", "2026-03-02");
        s.SetMeta("semester.totalWeeks", "20");
        s.SetMeta("semester.examStartWeek", "17");
        s.Buildings.AddRange([
            new Building("b1", "第一教学楼", "教学", 3, 0, 0),
            new Building("b2", "第二教学楼", "教学", 3, 10, 10)
        ]);
        s.Rooms.AddRange([
            new Room("b1101", "b1", 1, "101", 60, "教室", "投影"),
            new Room("b2101", "b2", 1, "101", 60, "教室", "投影")
        ]);
        return s;
    }

    static Task<AiQueryResult> Ask(State s, string q, Account? caller = null) =>
        ReadOnlyKnowledgeService.QueryAsync(s.ToReadOnlySnapshot(caller, Now), q, new LlmRuntimeConfig(false, "", "", ""), default);

    [Fact]
    public async Task SameSurnameTeachersAreAskedBackNotPickedSilently() {
        var s = Base();
        s.Users.AddRange([Teacher("wang1", "王一"), Teacher("wang2", "王二")]);
        var admin = new Account("root", "admin", "管理员", "a", "", "", "s", "h", 0, 0);
        var r = await Ask(s, "王老师周四在哪上课", admin);
        Assert.Equal("teacher-ambiguous", r.Intent);
        Assert.Equal(2, r.Items.Length);
    }

    [Fact]
    public async Task CompoundSurnameIsRecognised() {
        var s = Base();
        s.Users.AddRange([Teacher("ou1", "欧阳明"), Teacher("wang1", "阳光")]);
        var admin = new Account("root", "admin", "管理员", "a", "", "", "s", "h", 0, 0);
        var r = await Ask(s, "欧阳老师这周有什么课", admin);
        Assert.Equal("teacher-schedule", r.Intent);
    }

    [Fact]
    public async Task WeekScopedScheduleSkipsHolidayAndNextWeekFiltersClass() {
        var s = Base();
        s.Users.Add(Teacher("ou1", "欧阳明"));
        s.Classes.Add(new SchoolClass("c1", "软件一班", "2024", "cs"));
        s.CalendarEvents.Add(new CalendarEvent(Guid.NewGuid(), "校庆", new DateOnly(2026, 3, 10), new DateOnly(2026, 3, 10), "holiday"));
        s.Courses.AddRange([
            new Course("k1", "b1101", 2, 480, 570, "周二课", "c1", "ou1", "欧阳明", 1, 18, 0),
            new Course("k2", "b1101", 3, 480, 570, "周三课", "c1", "ou1", "欧阳明", 1, 18, 0),
            new Course("k3", "b1101", 4, 480, 570, "单周课", "c1", "ou1", "欧阳明", 1, 18, 1)
        ]);
        var admin = new Account("root", "admin", "管理员", "a", "", "", "s", "h", 0, 0);

        var t = await Ask(s, "欧阳老师这周有什么课", admin);
        Assert.Equal(["k2"], t.Items.Select(i => i.Id).ToArray());

        var c = await Ask(s, "软件一班下周有什么课", admin);
        Assert.Equal(["k1", "k2", "k3"], c.Items.Select(i => i.Id).ToArray());
    }

    [Fact]
    public async Task AccountIdPrefixDoesNotCauseFalseAmbiguity() {
        var s = Base();
        s.Users.AddRange([Teacher("t1", "赵甲"), Teacher("t12", "钱乙")]);
        var admin = new Account("root", "admin", "管理员", "a", "", "", "s", "h", 0, 0);
        var r = await Ask(s, "t12 的课表", admin);
        Assert.Equal("teacher-schedule", r.Intent);
    }

    [Fact]
    public async Task SameNameRoomsInDifferentBuildingsAreAskedBack() {
        var s = Base();
        var r = await Ask(s, "101今天有什么课");
        Assert.Equal("room-ambiguous", r.Intent);
        Assert.Equal(2, r.Items.Length);
    }

    [Fact]
    public async Task RoomScheduleDoesNotCallHolidayRoomFree() {
        var s = Base();
        s.CalendarEvents.Add(new CalendarEvent(Guid.NewGuid(), "清明节", new DateOnly(2026, 3, 10), new DateOnly(2026, 3, 10), "holiday"));
        var r = await Ask(s, "第一教学楼101今天有什么课");
        Assert.Equal("room-schedule", r.Intent);
        Assert.DoesNotContain("全天空闲", string.Join("", r.Items.SelectMany(i => i.Reasons)));
        Assert.Contains("假期", r.Answer);
    }

    [Fact]
    public async Task RoomScheduleMentionsMaintenance() {
        var s = Base();
        s.Repairs.Add(new Repair(Guid.NewGuid(), "b1", "b1101", "空调坏了", "x", Now, "处理中", ""));
        var r = await Ask(s, "第一教学楼101今天有什么课");
        Assert.Equal("room-schedule", r.Intent);
        Assert.Contains("维修", r.Answer);
    }

    [Fact]
    public void ConflictAnalysisFlagsExamWeekWhenEndWeekIsExplicit() {
        var s = Base();
        var snap = s.ToReadOnlySnapshot(null, Now);
        var a = ReadOnlyKnowledgeService.AnalyzeCourseConflicts(snap,
            new CourseConflictRequest(null, "b1101", 1, 600, 690, "数学", "", null, null, 1, 18, 0, null, null));
        Assert.Contains(a.Conflicts, c => c.Type == "考试周");
        Assert.NotEmpty(a.Proposals);
        Assert.All(a.Proposals, p => Assert.Contains("周次截至第 16 周", p.Reason));
        Assert.All(a.Proposals, p => Assert.Equal((1, 16), (p.StartWeek, p.EndWeek)));

        var noEnd = ReadOnlyKnowledgeService.AnalyzeCourseConflicts(snap,
            new CourseConflictRequest(null, "b1101", 1, 600, 690, "数学", "", null, null, 1, null, 0, null, null));
        Assert.NotEmpty(noEnd.Proposals);
        Assert.All(noEnd.Proposals, p => Assert.Contains("周次截至第 16 周", p.Reason));
        Assert.All(noEnd.Proposals, p => Assert.Equal(16, p.EndWeek));

        var inside = ReadOnlyKnowledgeService.AnalyzeCourseConflicts(snap,
            new CourseConflictRequest(null, "b1101", 1, 600, 690, "数学", "", null, null, 17, 18, 0, null, null));
        Assert.NotEmpty(inside.Proposals);
        Assert.All(inside.Proposals, p => Assert.Contains("所选周次在考试周内", p.Reason));

        var noOdd = ReadOnlyKnowledgeService.AnalyzeCourseConflicts(snap,
            new CourseConflictRequest(null, "b1101", 1, 600, 690, "数学", "", null, null, 16, 18, 1, null, null));
        Assert.Empty(noOdd.Proposals);
        Assert.Contains(noOdd.Conflicts, c => c.Type == "周次" && c.Detail.Contains("没有单周"));
    }
    [Fact]
    public void ExamWeekRecommendKeepsLibrary() {
        var s = Base();
        s.Rooms.Add(new Room("lib1", "b1", 2, "阅览室", 120, "图书馆", "投影"));
        var snap = s.ToReadOnlySnapshot(null, Now);
        var items = ReadOnlyKnowledgeService.RecommendRooms(snap, new RoomRecommendRequest("2026-06-23", 600, 660, 0, false, false, null, null, 10), out var notice);
        Assert.Equal(["lib1"], items.Select(i => i.RoomId).ToArray());
        Assert.Contains("考试周", notice);
    }

    [Fact]
    public void RecommendRejectsDatesBeyondAdvanceLimit() {
        var s = Base();
        s.SetMeta("ops.bookingAdvanceDays", "7");
        var snap = s.ToReadOnlySnapshot(null, Now);
        Assert.Empty(ReadOnlyKnowledgeService.RecommendRooms(snap, new RoomRecommendRequest("2026-03-20", 600, 660, 0, false, false, null, null, 10), out var notice));
        Assert.Contains("2026-03-17", notice);
        Assert.NotEmpty(ReadOnlyKnowledgeService.RecommendRooms(snap, new RoomRecommendRequest("2026-03-17", 600, 660, 0, false, false, null, null, 10)));
    }

    [Fact]
    public void RecommendSkipsNonBookableRoomsAndRejectsBadDate() {
        var s = Base();
        s.Buildings.Add(new Building("arts", "艺体中心", "文体", 3, 20, 20));
        s.Rooms.AddRange([
            new Room("arts101", "arts", 1, "101", 80, "多媒体教室", "投影"),
            new Room("b1102", "b1", 1, "办公室", 10, "办公室", "投影")
        ]);
        var snap = s.ToReadOnlySnapshot(null, Now);
        var items = ReadOnlyKnowledgeService.RecommendRooms(snap, new RoomRecommendRequest("2026-03-11", 600, 660, 0, false, false, null, null, 10));
        Assert.Equal(["b1101", "b2101"], items.Select(i => i.RoomId).OrderBy(x => x).ToArray());

        Assert.Empty(ReadOnlyKnowledgeService.RecommendRooms(snap, new RoomRecommendRequest("2026/03/11", 600, 660, 0, false, false, null, null, 10), out var notice));
        Assert.Contains("格式不对", notice);

        ReadOnlyKnowledgeService.RecommendRooms(snap, new RoomRecommendRequest("2026-03-11", 300, 400, 0, false, false, null, null, 10), out var clamped);
        Assert.Contains("已按", clamped);
    }

    [Fact]
    public void InsightsPeakIgnoresCoursesOutsideCurrentWeek() {
        var s = Base();
        // 当前是第 2 周（双周）：只在第 1 周或只在单周上的课不应算进高峰
        for (int d = 1; d <= 5; d++) {
            s.Courses.Add(new Course($"c{d}", "b1101", d, 480, 570, "单周课", "cls", "t", "t", 1, 20, 1));
            s.Courses.Add(new Course($"e{d}", "b2101", d, 480, 570, "第一周课", "cls", "t", "t", 1, 1, 0));
        }
        var json = System.Text.Json.JsonSerializer.Serialize(ReadOnlyKnowledgeService.BuildInsights(s.ToReadOnlySnapshot(null, Now)));
        Assert.DoesNotContain("peak-congestion", json);

        var relaxed = new System.Text.Json.JsonSerializerOptions { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping };
        var partial = System.Text.Json.JsonSerializer.Serialize(ReadOnlyKnowledgeService.BuildInsights(s.ToReadOnlySnapshot(null, Now), partialScope: true), relaxed);
        Assert.Contains("只统计你有权查看", partial);
    }
}
