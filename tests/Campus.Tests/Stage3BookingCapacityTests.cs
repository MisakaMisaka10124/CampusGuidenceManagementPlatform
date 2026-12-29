using Xunit;

public class Stage3BookingCapacityTests {
    static readonly DateTimeOffset Now = new(2026, 3, 10, 9, 0, 0, TimeSpan.FromHours(8));
    static readonly DateOnly Today = DateOnly.FromDateTime(Now.DateTime);

    static State BuildFixture() {
        var s = new State();
        s.SetMeta("semester.name", "2025-2026学年第二学期");
        s.SetMeta("semester.startDate", "2026-03-02");
        s.SetMeta("semester.totalWeeks", "20");
        s.SetMeta("semester.examStartWeek", "17");

        s.Buildings.AddRange([
            new Building("main", "A座教学楼", "教学", 10, 0, 0),
            new Building("east", "B座教学楼", "教学", 7, 10, 0),
            new Building("west", "C座教学楼", "教学", 7, -10, 0),
        ]);
        s.Rooms.AddRange([
            new Room("main101", "main", 1, "101-103", 72, "教室", "投影仪、白板", "exclusive"),
            new Room("west201", "west", 2, "201 研讨室", 12, "研讨室", "显示屏、白板", "exclusive"),
            new Room("west101", "west", 1, "101 图书馆", 200, "图书馆", "阅览座位", "seat"),
            new Room("east601", "east", 6, "601 自习室", 120, "自习室", "自习桌椅", "seat"),
        ]);
        s.Departments.Add(new Department("dept_cs", "CS", "计算机学院", 1, 10));
        s.Classes.Add(new SchoolClass("cs2401", "计科2401", "2024", "", "dept_cs", "", 1));
        s.Users.AddRange([
            new Account("admin", "admin", "系统管理员", "A001", "", "", "s", "h", 1, 0),
            new Account("t1", "teacher", "张老师", "T001", "", "", "s", "h", 1, 0),
            new Account("s1", "student", "张三", "S001", "cs2401", "", "s", "h", 1, 0),
            new Account("s2", "student", "李四", "S002", "cs2401", "", "s", "h", 1, 0),
            new Account("s3", "student", "王五", "S003", "cs2401", "", "s", "h", 1, 0),
        ]);
        return s;
    }

    [Fact]
    public void SeatModeTracksPeakConcurrencyAndExclusiveModeBlocksSecondUser() {
        var s = BuildFixture();
        var d = Today.AddDays(1);

        // A5: 图书馆按座模式（200座），3 条不同重叠区间预约按扫线法计算峰值占用
        s.Bookings.Add(new Booking(Guid.NewGuid(), "west101", d, 600, 720, "自习1", "s1", "已通过", Now, "", AttendeeCount: 80));
        s.Bookings.Add(new Booking(Guid.NewGuid(), "west101", d, 660, 780, "自习2", "s2", "已通过", Now, "", AttendeeCount: 120));

        // 10:00-11:00 只与第 1 条重叠 -> 已占 80，剩 120 座
        var rEarly = s.EvaluateRoomAvailability("west101", d, 600, 660, Now);
        Assert.True(rEarly.Available);
        Assert.Equal("seat", rEarly.Mode);
        Assert.Equal(80, rEarly.PeakOccupiedSeats);
        Assert.Equal(120, rEarly.RemainingSeats);

        // 11:00-12:00 两条同时重叠 -> 峰值 200 座满员，不可直约但可候补
        var rFull = s.EvaluateRoomAvailability("west101", d, 660, 720, Now);
        Assert.False(rFull.Available);
        Assert.Equal(200, rFull.PeakOccupiedSeats);
        Assert.Equal(0, rFull.RemainingSeats);
        Assert.Equal("insufficient_seats", rFull.Code);
        Assert.True(rFull.CanWaitlist);

        // A5: 独占教室 1 人预约即整房占用
        s.Bookings.Add(new Booking(Guid.NewGuid(), "main101", d, 600, 720, "小组演练", "s1", "待审核", Now, "", AttendeeCount: 5));
        var rExcl = s.EvaluateRoomAvailability("main101", d, 660, 720, Now);
        Assert.False(rExcl.Available);
        Assert.Equal("exclusive", rExcl.Mode);
        Assert.Equal("occupied", rExcl.Code);
        Assert.True(rExcl.CanWaitlist);
    }

    [Fact]
    public void ExamWeekKeepsLibraryAndStudyRoomsOpenWhileReservingExclusiveClassrooms() {
        var s = BuildFixture();
        var examDate = new DateOnly(2026, 6, 23); // 第 17 周（考试周）

        // A21: 图书馆与自习室在考试周均开放按座预约
        Assert.True(s.EvaluateRoomAvailability("west101", examDate, 600, 660, Now, enforceExamRule: true).Available);
        Assert.True(s.EvaluateRoomAvailability("east601", examDate, 600, 660, Now, enforceExamRule: true).Available);

        // 独占教室与研讨室考试周收归考场
        var clsRes = s.EvaluateRoomAvailability("main101", examDate, 600, 660, Now, enforceExamRule: true);
        Assert.False(clsRes.Available);
        Assert.Equal("exam_reserved", clsRes.Code);

        var semRes = s.EvaluateRoomAvailability("west201", examDate, 600, 660, Now, enforceExamRule: true);
        Assert.False(semRes.Available);
        Assert.Equal("exam_reserved", semRes.Code);

        // ReadOnlyKnowledgeService 口径一致（H3）
        var snap = s.ToReadOnlySnapshot(s.FindUser("s1"), Now);
        var recs = ReadOnlyKnowledgeService.RecommendRooms(snap, new RoomRecommendRequest("2026-06-23", 600, 660, 0, false, false, null, null, 10));
        Assert.Equal(["east601", "west101"], recs.Select(r => r.RoomId).OrderBy(x => x).ToArray());
        Assert.All(recs, r => Assert.Equal("2026-06-23", r.QueryDate));
        Assert.All(recs, r => Assert.Equal(600, r.QueryStart));
    }

    [Fact]
    public void OpenHoursDurationHolidayAndCrossSemesterRulesEnforced() {
        var s = BuildFixture();
        var d = Today.AddDays(1);

        // A4: 开放时间外与时长越界拒绝
        Assert.Equal("outside_hours", s.EvaluateRoomAvailability("main101", d, 420, 480, Now, enforceTimeAndHorizonRules: true).Code);
        Assert.Equal("duration_bounds", s.EvaluateRoomAvailability("main101", d, 600, 615, Now, enforceTimeAndHorizonRules: true).Code);
        Assert.Equal("duration_bounds", s.EvaluateRoomAvailability("main101", d, 600, 900, Now, enforceTimeAndHorizonRules: true).Code);

        // A8: 跨学期与假期
        var nextSem = new DateOnly(2026, 8, 1);
        Assert.Equal("horizon", s.EvaluateRoomAvailability("main101", nextSem, 600, 660, Now, enforceTimeAndHorizonRules: true).Code);

        s.CalendarEvents.Add(new CalendarEvent(Guid.NewGuid(), "五一假期", d, d, "holiday"));
        Assert.Equal("holiday", s.EvaluateRoomAvailability("main101", d, 600, 660, Now, enforceTimeAndHorizonRules: true).Code);
        Assert.True(s.EvaluateRoomAvailability("east601", d, 600, 660, Now, enforceTimeAndHorizonRules: true).Available);
    }

    [Fact]
    public void DynamicPendingTtlCouplesToSlotDistance() {
        var s = BuildFixture();

        // < 2h 开场 -> 不超过 30 分钟
        var nearB = new Booking(Guid.NewGuid(), "main101", Today, 600, 660, "临近预约", "s1", "待审核", Now, ""); // 1h 后开场
        var nearDeadline = s.ComputePendingBookingDeadline(nearB);
        Assert.True((nearDeadline - Now).TotalMinutes <= 30.1);

        // 6h 开场 -> 约 3h（50%）
        var midB = new Booking(Guid.NewGuid(), "main101", Today, 900, 960, "下午预约", "s1", "待审核", Now, ""); // 6h 后开场
        var midDeadline = s.ComputePendingBookingDeadline(midB);
        Assert.InRange((midDeadline - Now).TotalMinutes, 179.0, 181.0);

        // > 24h 开场 -> 24h 上限
        var farB = new Booking(Guid.NewGuid(), "main101", Today.AddDays(3), 600, 660, "远期预约", "s1", "待审核", Now, "");
        var farDeadline = s.ComputePendingBookingDeadline(farB);
        Assert.InRange((farDeadline - Now).TotalHours, 23.9, 24.1);
    }

    [Fact]
    public void QuotasEnforceOverlapPeriodicUnitAndNoShowCooldown() {
        var s = BuildFixture();
        var s1 = s.FindUser("s1")!;
        var d = Today.AddDays(2);

        // A3: 同时段跨房重叠禁令
        s.Bookings.Add(new Booking(Guid.NewGuid(), "main101", d, 600, 660, "已有预约", "s1", "已通过", Now, ""));
        var overlapErr = s.ValidateUserBookingQuotas(s1, [("west201", d, 630, 690, false)], Now);
        Assert.NotNull(overlapErr);
        Assert.Contains("不可跨房间重复预约", overlapErr);

        // A9: 周期预约按 1 组待审单元计算，不会吃满 8 条待审配额
        s.SetMeta("ops.maxPendingBookings", "2");
        s.Bookings.Add(new Booking(Guid.NewGuid(), "main101", d.AddDays(1), 600, 660, "周期1", "s2", "待审核", Now, "ser-1"));
        s.Bookings.Add(new Booking(Guid.NewGuid(), "main101", d.AddDays(8), 600, 660, "周期2", "s2", "待审核", Now, "ser-1"));
        var s2 = s.FindUser("s2")!;
        // 已有 1 组周期待审（虽然有 2 条记录），再提交 1 组仍允许（1 + 1 <= 2）
        Assert.Null(s.ValidateUserBookingQuotas(s2, [("west201", d.AddDays(2), 600, 660, false), ("west201", d.AddDays(9), 600, 660, false)], Now, isPeriodicSeries: true));

        // A7: 30 天内 2 次爽约触发 7 天冷却期
        s.Bookings.Add(new Booking(Guid.NewGuid(), "west101", Today.AddDays(-2), 600, 660, "爽约1", "s3", "未签到爽约", Now.AddDays(-3), ""));
        s.Bookings.Add(new Booking(Guid.NewGuid(), "west101", Today.AddDays(-1), 600, 660, "爽约2", "s3", "未签到爽约", Now.AddDays(-2), ""));
        var s3 = s.FindUser("s3")!;
        var cdErr = s.ValidateUserBookingQuotas(s3, [("west101", d, 600, 660, true)], Now);
        Assert.NotNull(cdErr);
        Assert.Contains("冷却期", cdErr);
    }

    [Fact]
    public void ReviewRequiresReasonForRejectReturnAndRevokeAndPromotesWaitlist() {
        var s = BuildFixture();
        var admin = s.FindUser("admin")!;
        var d = Today.AddDays(1);
        var bk = new Booking(Guid.NewGuid(), "main101", d, 600, 660, "排练", "s1", "待审核", Now, "");
        s.Bookings.Add(bk);

        // A11: 拒绝与退回补充在 requireReason=true 时必填理由
        Assert.Throws<InvalidDataException>(() => s.ReviewPendingBooking(bk.Id, "需补充说明", admin, Now, reason: "", requireReason: true));
        s.ReviewPendingBooking(bk.Id, "需补充说明", admin, Now, reason: "请补充指导教师信息", requireReason: true);
        Assert.Equal("需补充说明", s.Bookings[0].Status);
        Assert.Equal("请补充指导教师信息", s.Bookings[0].ReviewReason);

        // 通过后可由审核人撤销（A12），并立即触发候补递补
        s.ReviewPendingBooking(bk.Id, "已通过", admin, Now, requireReason: true);
        Assert.Equal("已通过", s.Bookings[0].Status);

        var wl = new WaitlistEntry(Guid.NewGuid(), "main101", d, 600, 660, "候补研讨", "s2", "候补中", Now.AddMinutes(1));
        s.Waitlists.Add(wl);

        Assert.Throws<InvalidDataException>(() => s.ReviewPendingBooking(bk.Id, "已撤销", admin, Now, reason: "", requireReason: true));
        s.ReviewPendingBooking(bk.Id, "已撤销", admin, Now, reason: "临时校级活动征用", requireReason: true);
        Assert.Equal("已撤销", s.Bookings[0].Status);
        Assert.Equal("待确认递补", s.Waitlists[0].Status);
        Assert.NotEmpty(s.Waitlists[0].OfferedUntil);
    }

    [Fact]
    public void WaitlistNonBlockingSkipAndConfirmAutoCancelsOverlaps() {
        var s = BuildFixture();
        var d = Today.AddDays(1);

        // A15: 队首 s1 在同时段已有其他房间预约 -> 不应冻结时段，应保留 s1 排位并记录 SkipReason，直接向 s2 发出待确认递补
        s.Bookings.Add(new Booking(Guid.NewGuid(), "west201", d, 600, 660, "s1别处预约", "s1", "已通过", Now, ""));
        var w1 = new WaitlistEntry(Guid.NewGuid(), "main101", d, 600, 660, "s1候补", "s1", "候补中", Now.AddMinutes(-10));
        var w2 = new WaitlistEntry(Guid.NewGuid(), "main101", d, 600, 660, "s2候补", "s2", "候补中", Now.AddMinutes(-5));
        // s2 同时在 west101 同时间段也有候补，确认 w2 后应自动取消（A16）
        var w2Other = new WaitlistEntry(Guid.NewGuid(), "west101", d, 600, 660, "s2备选候补", "s2", "候补中", Now.AddMinutes(-4));
        s.Waitlists.AddRange([w1, w2, w2Other]);

        int offered = s.PromoteWaitlistForRoomDate("main101", d, Now);
        Assert.Equal(1, offered);
        Assert.Equal("候补中", s.Waitlists[0].Status);
        Assert.Contains("透明顺延", s.Waitlists[0].SkipReason);
        Assert.Equal("待确认递补", s.Waitlists[1].Status);

        // A14 + A16: s2 确认接受递补 -> 直接转正生效，且同时段其他房间候补 w2Other 自动取消
        var (created, autoCancelled) = s.ConfirmWaitlistOffer(w2.Id, "confirm", s.FindUser("s2")!, Now);
        Assert.NotNull(created);
        Assert.Equal("已通过", created!.Status);
        Assert.Equal(1, autoCancelled);
        Assert.Equal("已递补", s.Waitlists[1].Status);
        Assert.Equal("已取消", s.Waitlists[2].Status);
    }

    [Fact]
    public void CourseSchedulingPreemptsPendingBookingWithoutBlocking() {
        var s = BuildFixture();
        // 2026-03-11 是第 2 周周三 (Day=3)
        var wed = new DateOnly(2026, 3, 11);
        var pending = new Booking(Guid.NewGuid(), "main101", wed, 600, 690, "学生待审占用", "s1", "待审核", Now, "");
        s.Bookings.Add(pending);

        // A18: 新增周三 10:00-11:30 课程不应被待审核预约拦住，而是自动将其退回为「因排课取消」
        var (saved, _, _) = s.UpsertCourse(
            new CourseInput(null, "main101", 3, 600, 690, "编译原理", "cs2401", "t1", "张老师", 1, 16, 0),
            sendIndividualNotifications: true,
            nowOverride: Now);
        Assert.Equal("编译原理", saved.Name);
        Assert.Equal("因排课取消", s.Bookings[0].Status);
        Assert.Contains(s.Notifications, n => n.Recipient == "s1" && n.Title.Contains("教学排课"));
    }

    [Fact]
    public void PersonalScheduleWarningSuffixStripAndMigrationAreConsistent() {
        var s = BuildFixture();
        s.Courses.Add(new Course("c1", "main101", 3, 600, 690, "操作系统", "cs2401", "t1", "张老师", 1, 16, 0));
        var wed = new DateOnly(2026, 3, 11);

        // A20: 学生与授课教师都能收到本人课表冲突提醒
        Assert.NotEmpty(s.DetectPersonalScheduleConflicts(s.FindUser("s1"), wed, 630, 720));
        Assert.NotEmpty(s.DetectPersonalScheduleConflicts(s.FindUser("t1"), wed, 630, 720));

        // A26: 再次预约剥离多层系统后缀
        Assert.Equal("课题讨论", State.StripBookingSystemSuffix("课题讨论（周期第1/4周）（候补自动递补）"));

        // Stage 3 迁移：回填 Room.BookingMode 并豁免存量已通过预约不追溯爽约
        var legacy = new State();
        legacy.Buildings.Add(new Building("west", "C座教学楼", "教学", 7, 0, 0));
        legacy.Rooms.Add(new Room("west101", "west", 1, "101 图书馆", 200, "图书馆", "阅览座位", ""));
        legacy.Bookings.Add(new Booking(Guid.NewGuid(), "west101", Today.AddDays(-1), 600, 660, "历史预约", "s1", "已通过", Now.AddDays(-2), ""));
        Assert.True(Store.MigrateStage3BookingModel(legacy));
        Assert.Equal("seat", legacy.Rooms[0].BookingMode);
        Assert.Equal("migrated", legacy.Bookings[0].CheckedInAt);
        Assert.False(Store.MigrateStage3BookingModel(legacy)); // 幂等
    }
}
