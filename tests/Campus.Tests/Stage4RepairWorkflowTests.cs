using Xunit;

public class Stage4RepairWorkflowTests {
    static readonly DateTimeOffset Now = new(2026, 3, 10, 10, 0, 0, TimeSpan.FromHours(8));
    static readonly DateOnly Today = DateOnly.FromDateTime(Now.DateTime);

    static State BuildFixture() {
        var s = new State();
        s.SetMeta("migration.stage2GrantsApplied", "1");
        s.Buildings.AddRange([
            new Building("main", "A座教学楼", "教学", 10, 0, 0),
            new Building("east", "B座教学楼", "教学", 7, 10, 0),
            new Building("west", "C座教学楼", "教学", 7, -10, 0),
        ]);
        s.Rooms.AddRange([
            new Room("main101", "main", 1, "101", 60, "教室", "投影", "exclusive"),
            new Room("main102", "main", 1, "102", 60, "教室", "投影", "exclusive"),
            new Room("east101", "east", 1, "101", 60, "教室", "投影", "exclusive"),
        ]);
        s.Users.AddRange([
            new Account("admin", "admin", "系统管理员", "A001", "", "13800000001", "s", "h", 1, 0),
            new Account("m_media", "maintainer", "电教张师傅", "M001", "", "13800000002", "s", "h", 1, 0),
            new Account("m_east", "maintainer", "B座李师傅", "M002", "", "13800000003", "s", "h", 1, 0),
            new Account("stu1", "student", "王同学", "S001", "", "13911112222", "s", "h", 1, 0),
        ]);
        s.SyncPresetPermissionGrants(s.FindUser("admin")!, Now);
        // D3: 分别为两位维修专员配置工种范围(多媒体设备)与楼栋范围(east)，并验证不再落 global 预设
        s.PermissionGrants.Add(new PermissionGrant("m1", "m_media", "repair:manage", "repairCategory", "多媒体设备", "", 0, "manual", "admin", "电教工种", Now));
        s.PermissionGrants.Add(new PermissionGrant("m2", "m_east", "repair:manage", "building", "east", "", 0, "manual", "admin", "B座驻楼", Now));
        s.SyncPresetPermissionGrants(s.FindUser("m_media")!, Now);
        s.SyncPresetPermissionGrants(s.FindUser("m_east")!, Now);
        return s;
    }

    [Fact]
    public void MaintainerScopeUnionAndScopedNotificationRoutingWork() {
        var s = BuildFixture();
        var mMedia = s.FindUser("m_media")!;
        var mEast = s.FindUser("m_east")!;

        var mediaInMain = new Repair(Guid.NewGuid(), "main", "main101", "投影无信号", "stu1", Now, "待处理", "", "多媒体设备", "加急");
        var lightInEast = new Repair(Guid.NewGuid(), "east", "east101", "灯管闪烁", "stu1", Now, "待处理", "", "照明电气", "一般");
        var waterInWest = new Repair(Guid.NewGuid(), "west", "", "走廊漏水", "stu1", Now, "待处理", "", "给排水", "紧急");

        // D3: 工种 ∪ 楼栋精确隔离
        Assert.True(s.CanManageRepair(mMedia, mediaInMain, Now));
        Assert.False(s.CanManageRepair(mEast, mediaInMain, Now));
        Assert.False(s.CanManageRepair(mMedia, lightInEast, Now));
        Assert.True(s.CanManageRepair(mEast, lightInEast, Now));
        Assert.False(s.CanManageRepair(mMedia, waterInWest, Now));
        Assert.False(s.CanManageRepair(mEast, waterInWest, Now));

        // §8.7: 新单只通知命中范围内的专员；无匹配时升级通知 admin 并标【未路由】
        s.NotifyRepairScopedMaintainers(mediaInMain, "新单-多媒体", "内容", Now);
        Assert.Contains(s.Notifications, n => n.Recipient == "m_media" && n.TargetId == mediaInMain.Id.ToString());
        Assert.DoesNotContain(s.Notifications, n => n.Recipient == "m_east" && n.TargetId == mediaInMain.Id.ToString());

        s.NotifyRepairScopedMaintainers(waterInWest, "新单-漏水", "内容", Now);
        Assert.Contains(s.Notifications, n => n.Recipient == "admin" && n.Title.Contains("【未路由】") && n.TargetId == waterInWest.Id.ToString());
    }

    [Fact]
    public void SelfRepairAvoidanceAndLockingEnforcedInAllowedActions() {
        var s = BuildFixture();
        var mMedia = s.FindUser("m_media")!;
        var mEast = s.FindUser("m_east")!;

        // B4: 维修专员自己提交的报修不可认领
        var selfTicket = new Repair(Guid.NewGuid(), "main", "main101", "自报投影故障", "m_media", Now, "待处理", "", "多媒体设备", "一般");
        Assert.DoesNotContain("accept", s.RepairAllowedActions(mMedia, selfTicket, Now));

        // B5: 已由 m_media 认领锁定的工单，其他维修专员不可开工/完工/退单
        var lockedTicket = new Repair(Guid.NewGuid(), "east", "east101", "B座多媒体故障", "stu1", Now, "已接单", "", "多媒体设备", "一般", AssigneeId: "m_media");
        Assert.Contains("start", s.RepairAllowedActions(mMedia, lockedTicket, Now));
        Assert.DoesNotContain("start", s.RepairAllowedActions(mEast, lockedTicket, Now));
        Assert.DoesNotContain("complete", s.RepairAllowedActions(mEast, lockedTicket, Now));
    }

    [Fact]
    public void ImpactScopeGranularityOverdueBlockingAnd72hAutoConfirmWork() {
        var s = BuildFixture();
        var d = Today.AddDays(1);

        // B9: none 不封锁；room 仅封锁本教室；building 封锁整栋楼
        var rNone = new Repair(Guid.NewGuid(), "main", "main101", "门牌松动", "stu1", Now, "处理中", Now.AddHours(4).ToString("O"), "门窗桌椅", "一般", ImpactScope: "none");
        s.Repairs.Add(rNone);
        Assert.False(s.IsRoomInMaintenanceOverlap("main101", Today, 660, 720, Now));

        s.Repairs[0] = rNone with { ImpactScope = "room" };
        Assert.True(s.IsRoomInMaintenanceOverlap("main101", Today, 660, 720, Now));
        Assert.False(s.IsRoomInMaintenanceOverlap("main102", Today, 660, 720, Now));

        s.Repairs[0] = rNone with { ImpactScope = "building" };
        Assert.True(s.IsRoomInMaintenanceOverlap("main102", Today, 660, 720, Now));

        // B8: 超期不静默解封，且超 4 小时升级通知管理员
        var overdueRepair = new Repair(Guid.NewGuid(), "east", "east101", "主配电检修", "stu1", Now.AddHours(-10), "处理中", Now.AddHours(-5).ToString("O"), "照明电气", "紧急", AssigneeId: "m_east", ImpactScope: "room");
        s.Repairs.Add(overdueRepair);
        Assert.True(s.IsRoomInMaintenanceOverlap("east101", d, 600, 660, Now));
        s.SweepRepairs(Now);
        Assert.Contains(s.Notifications, n => n.Recipient == "m_east" && n.Title.Contains("超预计恢复时间"));
        Assert.Contains(s.Notifications, n => n.Recipient == "admin" && n.Title.Contains("【超期升级】"));

        // B3: 待验收满 72 小时自动确认验收 -> 已完成
        var waitingConfirm = new Repair(Guid.NewGuid(), "main", "main102", "桌椅修复", "stu1", Now.AddDays(-4), "待验收", "", "门窗桌椅", "一般", AssigneeId: "m_media", CompletedAt: Now.AddHours(-73).ToString("O"));
        s.Repairs.Add(waitingConfirm);
        s.SweepRepairs(Now);
        Assert.Equal("已完成", s.Repairs[^1].Status);
        Assert.Contains("72h", s.Repairs[^1].ConfirmedBy);
    }

    [Fact]
    public void PhoneVisibilityGradingAndReporterOnlyRatingActionsEnforced() {
        var s = BuildFixture();
        var admin = s.FindUser("admin")!;
        var mMedia = s.FindUser("m_media")!;
        var mEast = s.FindUser("m_east")!;
        var stu1 = s.FindUser("stu1")!;

        // B7: 接单前维修专员不可见手机号；认领后仅锁定处理人与管理员可见；终态 7 天后重新隐藏
        var unclaimed = new Repair(Guid.NewGuid(), "main", "main101", "麦克风故障", "stu1", Now, "待处理", "", "多媒体设备", "一般");
        Assert.False(s.CanSeeRepairReporterPhone(mMedia, unclaimed, Now));
        Assert.True(s.CanSeeRepairReporterPhone(stu1, unclaimed, Now));

        var claimed = unclaimed with { Status = "处理中", AssigneeId = "m_media" };
        Assert.True(s.CanSeeRepairReporterPhone(mMedia, claimed, Now));
        Assert.False(s.CanSeeRepairReporterPhone(mEast, claimed, Now));

        var oldConfirmed = claimed with { Status = "已完成", ConfirmedAt = Now.AddDays(-8).ToString("O") };
        Assert.False(s.CanSeeRepairReporterPhone(mMedia, oldConfirmed, Now));
        Assert.False(s.CanSeeRepairReporterPhone(admin, oldConfirmed, Now));

        // B1: 已完成工单仅报修人可评，管理员不可代评（仅可作废），处理人可回应
        var freshDone = claimed with { Status = "已完成", ConfirmedAt = Now.ToString("O"), Rating = 4 };
        Assert.Contains("rate", s.RepairAllowedActions(stu1, freshDone, Now));
        Assert.DoesNotContain("rate", s.RepairAllowedActions(admin, freshDone, Now));
        Assert.Contains("voidRating", s.RepairAllowedActions(admin, freshDone, Now));
        Assert.Contains("replyRating", s.RepairAllowedActions(mMedia, freshDone, Now));

        // Stage 4 迁移幂等且不静默认领存量工单
        s.Repairs.Add(unclaimed);
        Assert.True(Store.MigrateStage4RepairWorkflow(s));
        Assert.Equal("", s.Repairs[0].AssigneeId);
        Assert.False(Store.MigrateStage4RepairWorkflow(s));
    }
}
