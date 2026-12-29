using Xunit;

public class Stage5AnnouncementAndNotificationTests {
    static readonly DateTimeOffset Now = new(2026, 3, 10, 23, 0, 0, TimeSpan.FromHours(8));

    static State BuildFixture() {
        var s = new State();
        s.SetMeta("migration.stage2GrantsApplied", "1");
        s.Departments.AddRange([
            new Department("dept_cs", "CS", "计算机学院", 1, 1),
            new Department("dept_math", "MATH", "数理学院", 1, 2),
        ]);
        s.Classes.AddRange([
            new SchoolClass("cs2401", "计科2401", "2024", "计算机学院", "dept_cs", "t_head", 1),
            new SchoolClass("math2401", "数学2401", "2024", "数理学院", "dept_math", "t_math", 1),
            new SchoolClass("cs2501_empty", "计科2501空班", "2025", "计算机学院", "dept_cs", "", 1),
        ]);
        s.Buildings.AddRange([
            new Building("main", "A座教学楼", "教学", 10, 0, 0),
            new Building("east", "B座教学楼", "教学", 7, 10, 0),
        ]);
        s.Rooms.AddRange([
            new Room("main101", "main", 1, "101", 60, "教室", "投影", "exclusive"),
            new Room("east101", "east", 1, "101", 60, "教室", "投影", "exclusive"),
        ]);
        s.Users.AddRange([
            new Account("admin", "admin", "系统管理员", "A001", "", "", "s", "h", 1, 0),
            new Account("da_cs", "dept_admin", "计科院管", "DA01", "", "", "s", "h", 1, 0),
            new Account("da_math", "dept_admin", "数理院管", "DA02", "", "", "s", "h", 1, 0),
            new Account("t_head", "teacher", "计科班主任", "T001", "", "", "s", "h", 1, 0),
            new Account("t_math", "teacher", "数理老师", "T002", "", "", "s", "h", 1, 0),
            new Account("m_media", "maintainer", "电教张师傅", "M001", "", "", "s", "h", 1, 0),
            new Account("m_other", "maintainer", "B座李师傅", "M002", "", "", "s", "h", 1, 0),
            new Account("obs1", "observer", "督导观察员", "O001", "", "", "s", "h", 1, 0),
            new Account("stu_cs1", "student", "张同学", "S001", "cs2401", "", "s", "h", 1, 0),
            new Account("stu_cs2", "student", "李同学", "S002", "cs2401", "", "s", "h", 1, 0),
            new Account("stu_math1", "student", "王同学", "S003", "math2401", "", "s", "h", 1, 0),
        ]);
        s.AccountDepartments.AddRange([
            new AccountDepartment("da_cs:dept_cs", "da_cs", "dept_cs"),
            new AccountDepartment("da_math:dept_math", "da_math", "dept_math"),
            new AccountDepartment("t_head:dept_cs", "t_head", "dept_cs"),
            new AccountDepartment("t_math:dept_math", "t_math", "dept_math"),
        ]);
        foreach (var u in s.Users) {
            s.SyncPresetPermissionGrants(u, Now);
        }
        // D3: 维修专员范围隔离
        s.PermissionGrants.Add(new PermissionGrant("mg1", "m_media", "repair:manage", "repairCategory", "多媒体设备", "", 0, "manual", "admin", "电教", Now));
        s.PermissionGrants.Add(new PermissionGrant("mg2", "m_other", "repair:manage", "building", "east", "", 0, "manual", "admin", "B座", Now));
        s.SyncPresetPermissionGrants(s.FindUser("m_media")!, Now);
        s.SyncPresetPermissionGrants(s.FindUser("m_other")!, Now);
        return s;
    }

    [Fact]
    public void Criterion1And2_ClassAnnouncementIsolatesUnrelatedStaffAndMatchesPreviewVisibleSent() {
        var s = BuildFixture();
        var targets = new[] { new AnnouncementTarget("class", ["cs2401"]) };
        var ann = new Announcement(
            Guid.NewGuid(), "计科2401班会通知", "周五晚 7 点开班会", "系统管理员", Now, 0, "admin",
            "class", "cs2401", "", "", State.SerializeAnnouncementTargets(targets), "published");
        s.Announcements.Add(ann);

        // §8.9 ①: 维修专员 / 观察员 / 外院教师 / 外院管理员 / 外班学生 均不可见
        Assert.False(s.CanViewAnnouncement(s.FindUser("m_media"), ann, Now));
        Assert.False(s.CanViewAnnouncement(s.FindUser("obs1"), ann, Now));
        Assert.False(s.CanViewAnnouncement(s.FindUser("t_math"), ann, Now));
        Assert.False(s.CanViewAnnouncement(s.FindUser("da_math"), ann, Now));
        Assert.False(s.CanViewAnnouncement(s.FindUser("stu_math1"), ann, Now));
        Assert.False(s.CanViewAnnouncement(null, ann, Now));

        // §8.9 ②: 本班学生 + 本班班主任可见，且 预览人数 == 受众匹配人数 == 实际发送人数 == 3
        Assert.True(s.CanViewAnnouncement(s.FindUser("stu_cs1"), ann, Now));
        Assert.True(s.CanViewAnnouncement(s.FindUser("stu_cs2"), ann, Now));
        Assert.True(s.CanViewAnnouncement(s.FindUser("t_head"), ann, Now));
        Assert.True(s.CanViewAnnouncement(s.FindUser("da_cs"), ann, Now)); // 本院院管恒可见

        var preview = s.PreviewAnnouncementAudience(targets, "admin", Now);
        Assert.Equal(3, preview.Total);
        Assert.Equal(2, preview.Students);
        Assert.Equal(1, preview.HeadTeachers);
        Assert.Empty(preview.ZeroTargets);

        int sent = s.NotifyAnnouncement(ann, Now);
        Assert.Equal(preview.Total, sent);
        var sentRecipients = s.Notifications
            .Where(n => n.RefId == ann.Id.ToString())
            .Select(n => n.Recipient)
            .OrderBy(x => x)
            .ToArray();
        Assert.Equal(["stu_cs1", "stu_cs2", "t_head"], sentRecipients);
        Assert.Equal(3, s.AnnouncementAudiences.Count(a => a.AnnouncementId == ann.Id.ToString()));
    }

    [Fact]
    public void Criterion3And4_GuestSeesOnlyPublicAfterMigrationAndZeroAudienceBlocked() {
        var s = BuildFixture();
        var legacyAll = new Announcement(Guid.NewGuid(), "存量全校内部通知", "仅登录师生可见", "管理员", Now.AddDays(-2), 0, "admin", "all", "");
        var publicAnn = new Announcement(Guid.NewGuid(), "校园开放日公告", "欢迎访客参观", "管理员", Now.AddDays(-1), 0, "admin", "public", "");
        s.Announcements.AddRange([legacyAll, publicAnn]);

        // §8.8(4) + §8.9 ③: 迁移将存量 all 转为 allLoggedIn，访客不可见旧内部公告、只见 public
        Assert.True(Store.MigrateStage5AnnouncementsAndNotifications(s));
        var migratedLegacy = s.Announcements.Single(a => a.Id == legacyAll.Id);
        Assert.Equal("allLoggedIn", migratedLegacy.TargetScope);
        Assert.False(s.CanViewAnnouncement(null, migratedLegacy, Now));
        Assert.True(s.CanViewAnnouncement(s.FindUser("stu_cs1"), migratedLegacy, Now));
        Assert.True(s.CanViewAnnouncement(null, s.Announcements.Single(a => a.Id == publicAnn.Id), Now));

        // 幂等性验证
        Assert.False(Store.MigrateStage5AnnouncementsAndNotifications(s));

        // §8.9 ④: 零受众目标（空班级 cs2501_empty）在预览中标出 ZeroTargets 并拦截发布
        var emptyPreview = s.PreviewAnnouncementAudience([new AnnouncementTarget("class", ["cs2501_empty"])], "admin", Now);
        Assert.Equal(0, emptyPreview.Total);
        Assert.NotEmpty(emptyPreview.ZeroTargets);

        // B20: 定时公告到点复核受众为 0 时自动拦截并通知作者
        var schedId = Guid.NewGuid();
        s.Announcements.Add(new Announcement(
            schedId, "空班定时通知", "内容", "管理员", Now.AddDays(-2), 0, "admin",
            "class", "cs2501_empty", Now.AddHours(-30).ToString("O"), "",
            State.SerializeAnnouncementTargets([new AnnouncementTarget("class", ["cs2501_empty"])]),
            "scheduled"));
        Assert.True(s.NotifyDueScheduledAnnouncements(Now) > 0);
        Assert.Equal("offline", s.Announcements.Single(a => a.Id == schedId).Status);
        Assert.Contains(s.Notifications, n => n.Recipient == "admin" && n.Title.Contains("受众为空"));
    }

    [Fact]
    public void Criterion5And6_RepairAggregationCriticalImmediateAndBookingScopedRouting() {
        var s = BuildFixture();

        // §8.9 ⑤: 普通报修 10 分钟内聚合，紧急(critical)报修立即单独到达，范围外专员收不到
        var r1 = new Repair(Guid.NewGuid(), "main", "main101", "投影灯泡暗", "stu_cs1", Now, "待处理", "", "多媒体设备", "一般");
        var r2 = new Repair(Guid.NewGuid(), "main", "main101", "音响无声", "stu_cs2", Now.AddMinutes(3), "待处理", "", "多媒体设备", "一般");
        var rCrit = new Repair(Guid.NewGuid(), "main", "main101", "功放冒烟", "stu_cs1", Now.AddMinutes(4), "待处理", "", "多媒体设备", "紧急");
        s.NotifyRepairScopedMaintainers(r1, "新单1", "投影灯泡暗", Now);
        s.NotifyRepairScopedMaintainers(r2, "新单2", "音响无声", Now.AddMinutes(3));
        s.NotifyRepairScopedMaintainers(rCrit, "【紧急】新单3", "功放冒烟", Now.AddMinutes(4));

        var mediaNotifs = s.Notifications.Where(n => n.Recipient == "m_media").ToList();
        Assert.Equal(2, mediaNotifs.Count); // 2 条普通单聚合成 1 条 + 1 条紧急单独立到达
        Assert.Contains(mediaNotifs, n => n.Title.Contains("聚合 2 条") && n.IsTodo == 1);
        Assert.Contains(mediaNotifs, n => n.Priority == "critical" && n.RefId == rCrit.Id.ToString());
        Assert.DoesNotContain(s.Notifications, n => n.Recipient == "m_other");

        // §8.9 ⑥: 待审预约仅通知本院审核组，他院院系管理员收不到
        var bk = new Booking(Guid.NewGuid(), "main101", new DateOnly(2026, 3, 12), 600, 660, "小组讨论", "stu_cs1", "待审核", Now, "");
        s.Bookings.Add(bk);
        s.NotifyBookingReviewers(bk, "新教室预约待审核", "计科同学预约 main101", Now);
        Assert.Contains(s.Notifications, n => n.Recipient == "da_cs" && n.RefId == bk.Id.ToString() && n.IsTodo == 1);
        Assert.DoesNotContain(s.Notifications, n => n.Recipient == "da_math" && n.RefId == bk.Id.ToString());
    }

    [Fact]
    public void Criterion7And8_TodoAutoResolutionRetractClearsBadgeAnd150UnreadPreserved() {
        var s = BuildFixture();
        var bookingMap = new Dictionary<Guid, Booking>();
        var waitlistMap = new Dictionary<Guid, WaitlistEntry>();

        // §8.9 ⑦: 他人接单后其他维修专员待认领待办自动消失；公告撤回后未读通知不再计角标
        var r = new Repair(Guid.NewGuid(), "east", "east101", "投影无画面", "stu_cs1", Now, "待处理", "", "多媒体设备", "紧急");
        s.Repairs.Add(r);
        s.NotifyRepairScopedMaintainers(r, "新紧急单", "投影无画面", Now);
        // m_media (工种命中) 与 m_other (楼栋命中) 都收到待办
        Assert.Equal(1, s.Notifications.Count(n => n.Recipient == "m_media" && State.IsNotificationActiveTodo(n, bookingMap, waitlistMap, Now)));
        Assert.Equal(1, s.Notifications.Count(n => n.Recipient == "m_other" && State.IsNotificationActiveTodo(n, bookingMap, waitlistMap, Now)));

        // m_media 接单 -> 同事务清除所有待认领待办
        s.ResolveTodoNotifications("repair", r.Id.ToString(), Now.AddMinutes(1));
        Assert.Equal(0, s.Notifications.Count(n => n.Recipient == "m_other" && State.IsNotificationActiveTodo(n, bookingMap, waitlistMap, Now)));

        // 公告撤回 -> 未读通知改文案为「该公告已撤回」且不再计入未读角标
        var ann = new Announcement(Guid.NewGuid(), "临时停课通知", "下午停课", "管理员", Now, 0, "admin", "class", "cs2401",
            TargetsJson: State.SerializeAnnouncementTargets([new AnnouncementTarget("class", ["cs2401"])]));
        s.Announcements.Add(ann);
        s.NotifyAnnouncement(ann, Now);
        Assert.Equal(1, s.Notifications.Count(n => n.Recipient == "stu_cs1" && State.IsNotificationActiveUnread(n, bookingMap, waitlistMap, Now)));
        s.ResolveTodoNotifications("announcement", ann.Id.ToString(), Now.AddMinutes(2), includeNonTodo: true,
            updateTitleTo: "该公告已撤回", updateBodyTo: "公告已下架撤回");
        Assert.Equal(0, s.Notifications.Count(n => n.Recipient == "stu_cs1" && State.IsNotificationActiveUnread(n, bookingMap, waitlistMap, Now)));
        Assert.Contains(s.Notifications, n => n.Recipient == "stu_cs1" && n.Title == "该公告已撤回");

        // §8.9 ⑧: 制造 150 条未读通知全部保留；已读超 90 天清理、未读超 90 天保留
        for (int i = 0; i < 150; i++) {
            s.Notify("stu_cs2", "system", $"未读通知 #{i}", "正文", "timetable", $"item-{i}", nowOverride: Now.AddDays(-100));
        }
        // 再放一条已读且超 90 天的历史通知
        var oldRead = s.Notify("stu_cs2", "system", "历史已读", "正文", "timetable", "old-read", nowOverride: Now.AddDays(-120))!;
        var rIdx = s.Notifications.FindIndex(n => n.Id == oldRead.Id);
        s.Notifications[rIdx] = oldRead with { IsRead = 1, ReadAt = Now.AddDays(-119).ToString("O") };

        Assert.Equal(151, s.Notifications.Count(n => n.Recipient == "stu_cs2" && n.Kind == "system"));
        int cleaned = s.SweepNotifications(Now);
        Assert.Equal(1, cleaned);
        Assert.Equal(150, s.Notifications.Count(n => n.Recipient == "stu_cs2" && n.Kind == "system"));
    }

    [Fact]
    public void Criterion9AndPinPools_PreferencesQuietHoursCriticalOverrideAndSelfExclusion() {
        var s = BuildFixture();

        // §8.9 ⑨: 关公告推送 + 设免打扰(22:00-07:00，当前 Now=23:00)；普通不推、critical 穿透、站内仍落库、自通知排除
        s.NotificationPreferences.Add(new NotificationPreference(
            "stu_cs1:announce", "stu_cs1", "announce", InAppEnabled: 1, PushEnabled: 0, EmailEnabled: 0, QuietStart: "22:00", QuietEnd: "07:00"));
        var normalEval = s.EvaluateNotificationChannels("stu_cs1", "announce", "normal", Now);
        Assert.True(normalEval.StoreInApp);
        Assert.False(normalEval.WouldPush);

        var criticalEval = s.EvaluateNotificationChannels("stu_cs1", "announce", "critical", Now);
        Assert.True(criticalEval.StoreInApp);
        Assert.True(criticalEval.WouldPush);
        Assert.False(criticalEval.DelayedByQuietHours);

        // 免打扰内开启普通推送 -> 延迟合并、站内照常落库
        s.NotificationPreferences.Add(new NotificationPreference(
            "stu_cs2:booking", "stu_cs2", "booking", InAppEnabled: 1, PushEnabled: 1, EmailEnabled: 0, QuietStart: "22:00", QuietEnd: "07:00"));
        var quietEval = s.EvaluateNotificationChannels("stu_cs2", "booking", "normal", Now);
        Assert.True(quietEval.StoreInApp);
        Assert.False(quietEval.WouldPush);
        Assert.True(quietEval.DelayedByQuietHours);

        // 自通知排除
        var selfNotif = s.Notify("m_media", "repair", "自操作", "内容", "repairs", "r1", actorId: "m_media", nowOverride: Now);
        Assert.Null(selfNotif);

        // B17: 置顶分池上限（global=5 / department=3 / class=2）与到期自动取消置顶
        Assert.Equal(5, State.PinPoolLimit("global"));
        Assert.Equal(3, State.PinPoolLimit("department:dept_cs"));
        Assert.Equal(2, State.PinPoolLimit("class:cs2401"));

        var expPin = new Announcement(Guid.NewGuid(), "已过期置顶", "正文", "管理员", Now.AddDays(-8), 1, "admin",
            "class", "cs2401", "", "", State.SerializeAnnouncementTargets([new AnnouncementTarget("class", ["cs2401"])]),
            "published", 3, Now.AddDays(-8).ToString("O"), "class:cs2401", Now.AddHours(-1).ToString("O"));
        s.Announcements.Add(expPin);
        Assert.Equal(1, s.SweepExpiredAnnouncementPins(Now));
        Assert.Equal(0, s.Announcements.Single(a => a.Id == expPin.Id).Pinned);
    }
}
