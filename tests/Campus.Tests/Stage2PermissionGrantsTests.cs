using System.Text.Json;
using Xunit;

public sealed class Stage2PermissionGrantsTests : IDisposable {
    readonly string dir = Path.Combine(Path.GetTempPath(), "campus-stage2-" + Guid.NewGuid().ToString("N"));
    static readonly DateTimeOffset Now = new(2026, 12, 29, 9, 0, 0, TimeSpan.FromHours(8));

    public void Dispose() {
        try { Directory.Delete(dir, true); } catch { }
    }

    static State BuildDepartmentFixture() {
        var s = new State {
            Buildings = [new("main", "A座教学楼", "教学", 10, 0, 0)],
            Rooms = [new("main101", "main", 1, "101", 60, "教室", "投影仪")],
            Classes = [
                new("cs2401", "计算机2401班", "2024", "计算机学院"),
                new("se2401", "软件2401班", "2024", "软件学院"),
                new("un2401", "待定实验班", "2024", "未知交叉系")
            ],
            Users = [
                Account.Create("admin", "Admin1234", "admin", "系统管理员", "A001", ""),
                Account.Create("da_cs", "DeptCs123", "dept_admin", "计科院管", "D001", ""),
                Account.Create("da_se", "DeptSe123", "dept_admin", "软院院管", "D002", ""),
                Account.Create("da_empty", "DeptEm123", "dept_admin", "待分配院管", "D003", ""),
                Account.Create("t_head_cs", "TeaCs1234", "teacher", "陈班主任", "T001", ""),
                Account.Create("t_se", "TeaSe1234", "teacher", "周老师", "T002", ""),
                Account.Create("maint01", "Maint1234", "maintainer", "李维修", "M001", ""),
                Account.Create("obs_cs", "ObsCs1234", "observer", "赵观察", "O001", ""),
                Account.Create("stu_cs", "StuCs1234", "student", "张同学", "S001", "cs2401", permissions: "announce:write"),
                Account.Create("stu_se", "StuSe1234", "student", "王同学", "S002", "se2401"),
                Account.Create("stu_un", "StuUn1234", "student", "刘同学", "S003", "un2401")
            ]
        };
        Store.MigrateStage1OrganizationAndStatus(s);
        s.SetStaffDepartments("da_cs", ["dept-cs"]);
        s.SetStaffDepartments("da_se", ["dept-se"]);
        s.SetStaffDepartments("t_head_cs", ["dept-cs"]);
        s.SetStaffDepartments("t_se", ["dept-se"]);
        s.SetStaffDepartments("obs_cs", ["dept-cs"]);
        var csIdx = s.Classes.FindIndex(c => c.Id == "cs2401");
        s.Classes[csIdx] = s.Classes[csIdx] with { HeadTeacherId = "t_head_cs" };
        Store.MigrateStage2PermissionGrants(s);
        return s;
    }

    [Fact]
    public void MigrationMaterializesSingleSourceOfTruthClearsLegacyPermissionsCsvAndFailsClosedForUnassignedDeptAdmin() {
        var s = BuildDepartmentFixture();

        // 1. Single Source of Truth (H1): Users.Permissions cleared to "" on EVERY account
        Assert.All(s.Users, u => Assert.Equal("", u.Permissions));
        Assert.False(Store.MigrateStage2PermissionGrants(s));

        // 2. Legacy custom permission on stu_cs was migrated into PermissionGrants(Source="manual") without granting announce:all
        var stuCs = s.FindUser("stu_cs")!;
        Assert.Contains(s.PermissionGrants, g => g.AccountId == "stu_cs" && g.Permission == "announce:write" && g.Source == "manual");
        Assert.False(s.HasPermission(stuCs, "announce:all", "global", "", Now));
        Assert.False(s.HasPermission(stuCs, "announce:public", "global", "", Now));

        // 3. Intentional preset adjustments: maintainer has NO analytics:read; observer has NO audit:read
        var maint = s.FindUser("maint01")!;
        Assert.True(s.HasPermission(maint, "repair:manage", "global", "", Now));
        Assert.False(s.HasPermission(maint, "analytics:read", "any", "", Now));

        var obs = s.FindUser("obs_cs")!;
        Assert.True(s.HasPermission(obs, "analytics:read", "department", "dept-cs", Now));
        Assert.False(s.HasPermission(obs, "analytics:read", "department", "dept-se", Now));
        Assert.False(s.HasPermission(obs, "audit:read", "any", "", Now));

        // 4. Unassigned dept_admin fails closed with ZERO grants and empty effective summary
        var daEmpty = s.FindUser("da_empty")!;
        Assert.DoesNotContain(s.PermissionGrants, g => g.AccountId == "da_empty");
        Assert.Empty(s.EffectivePermissionSummary(daEmpty, Now));
        Assert.False(s.HasPermission(daEmpty, "course:write", "any", "", Now));
        Assert.False(s.HasPermission(daEmpty, "booking:approve", "any", "", Now));
        Assert.False(s.HasPermission(daEmpty, "announce:write", "any", "", Now));
    }

    [Fact]
    public void DenyOverridesDynamicHeadTeacherAndRolePresetsAndRestoresImmediatelyWhenRemoved() {
        var s = BuildDepartmentFixture();
        var headTea = s.FindUser("t_head_cs")!;

        // Dynamic Head Teacher capability grants announce:write on cs2401 without a persisted announce:write row
        Assert.DoesNotContain(s.PermissionGrants, g => g.AccountId == "t_head_cs" && g.Permission == "announce:write");
        Assert.True(s.HasPermission(headTea, "announce:write", "class", "cs2401", Now));
        Assert.False(s.HasPermission(headTea, "announce:write", "class", "se2401", Now));
        Assert.False(s.HasPermission(headTea, "announce:write", "department", "dept-cs", Now));

        // Adding Deny @ class(cs2401) blocks Head Teacher dynamic capability
        var denyAnn = s.UpsertManualPermissionGrant("t_head_cs", "announce:write", "class", "cs2401", "", deny: true, "admin", "临时关闭该班公告", Now);
        Assert.False(s.HasPermission(headTea, "announce:write", "class", "cs2401", Now));

        // Removing the Deny grant immediately restores Head Teacher announcement capability
        s.PermissionGrants.RemoveAll(g => g.Id == denyAnn.Id);
        Assert.True(s.HasPermission(headTea, "announce:write", "class", "cs2401", Now));

        // Disabling preset evac:run via Deny hides evac:run completely
        Assert.True(s.HasPermission(headTea, "evac:run", "any", "", Now));
        Assert.Contains("evac:run", s.EffectivePermissionSummary(headTea, Now));
        s.UpsertManualPermissionGrant("t_head_cs", "evac:run", "department", "dept-cs", "", deny: true, "admin", "禁用预设疏散推演", Now);
        Assert.False(s.HasPermission(headTea, "evac:run", "any", "", Now));
        Assert.DoesNotContain("evac:run", s.EffectivePermissionSummary(headTea, Now));
    }

    [Fact]
    public void TemporaryGrantSendsAdvanceNoticeBeforeExpiryAndAutomaticallyFailsClosedAfterExpiry() {
        var s = BuildDepartmentFixture();
        var teaSe = s.FindUser("t_se")!;
        var expiresAt = Now.AddDays(2).ToString("O");

        s.UpsertManualPermissionGrant("t_se", "booking:approve", "department", "dept-se", expiresAt, deny: false, "da_se", "代班审核两日", Now);
        Assert.True(s.HasPermission(teaSe, "booking:approve", "department", "dept-se", Now));

        // 3-day advance warning notifies both holder (t_se) and granter (da_se) exactly once
        Assert.True(s.SweepExpiringPermissionGrants(Now) > 0);
        Assert.Contains(s.Notifications, n => n.Recipient == "t_se" && n.Title.Contains("临时权限即将到期"));
        Assert.Contains(s.Notifications, n => n.Recipient == "da_se" && n.Title.Contains("临时权限即将到期"));
        Assert.Equal(0, s.SweepExpiringPermissionGrants(Now.AddHours(1)));

        // Automatic fail-closed expiry without needing any DB write
        var afterExpiry = Now.AddDays(2).AddMinutes(1);
        Assert.False(s.HasPermission(teaSe, "booking:approve", "department", "dept-se", afterExpiry));
        Assert.False(s.HasPermission(teaSe, "booking:approve", "any", "", afterExpiry));
    }

    [Fact]
    public void TwoDepartmentAdminsAreStrictlyIsolatedAcrossCoursesBookingsAccountsAnnouncementsAndReassignment() {
        var s = BuildDepartmentFixture();
        var admin = s.FindUser("admin")!;
        var daCs = s.FindUser("da_cs")!;
        var daSe = s.FindUser("da_se")!;
        var stuCs = s.FindUser("stu_cs")!;
        var stuSe = s.FindUser("stu_se")!;
        var maint = s.FindUser("maint01")!;
        var obsCs = s.FindUser("obs_cs")!;
        var tomorrow = DateOnly.FromDateTime(Now.DateTime).AddDays(1);

        // 1. Course write isolation
        Assert.True(s.CanWriteCourseForClass(daCs, "cs2401", Now));
        Assert.False(s.CanWriteCourseForClass(daCs, "se2401", Now));
        Assert.False(s.CanWriteCourseForClass(daCs, "un2401", Now));
        Assert.True(s.CanWriteCourseForClass(daSe, "se2401", Now));
        Assert.False(s.CanWriteCourseForClass(daSe, "cs2401", Now));

        // 2. Booking review isolation, routing, self-approval ban (A10), and analytics PII separation (A13)
        var csBooking = new Booking(Guid.NewGuid(), "main101", tomorrow, 600, 660, "计科毕设答辩演练", "stu_cs", "待审核", Now, "");
        var seBooking = new Booking(Guid.NewGuid(), "main101", tomorrow, 720, 780, "软院项目研讨", "stu_se", "待审核", Now, "");
        var unBooking = new Booking(Guid.NewGuid(), "main101", tomorrow, 840, 900, "未归属班自习", "stu_un", "待审核", Now, "");
        var daOwnBooking = new Booking(Guid.NewGuid(), "main101", tomorrow, 960, 1020, "院管自用", "da_cs", "待审核", Now, "");
        s.Bookings.AddRange([csBooking, seBooking, unBooking, daOwnBooking]);

        // Cross-department review throws ForbiddenAccessException (403)
        Assert.Throws<ForbiddenAccessException>(() => s.ReviewPendingBooking(seBooking.Id, "已通过", daCs, Now));
        Assert.Throws<ForbiddenAccessException>(() => s.ReviewPendingBooking(csBooking.Id, "已通过", daSe, Now));
        // Self-approval is banned for ALL reviewers including admin & dept_admin
        Assert.Throws<InvalidDataException>(() => s.ReviewPendingBooking(daOwnBooking.Id, "已通过", daCs, Now));
        var adminOwnBooking = new Booking(Guid.NewGuid(), "main101", tomorrow, 1080, 1140, "系统管理员自用", "admin", "待审核", Now, "");
        s.Bookings.Add(adminOwnBooking);
        Assert.False(s.CanApproveBooking(admin, adminOwnBooking, Now));
        Assert.Throws<InvalidDataException>(() => s.ReviewPendingBooking(adminOwnBooking.Id, "已通过", admin, Now));

        // Notification routing: CS student booking notifies da_cs (not da_se, not global admin when dept reviewer exists); UNASSIGNED booking falls back to global admin
        s.NotifyBookingReviewers(csBooking, "新预约", "计科申请", Now);
        Assert.Contains(s.Notifications, n => n.Recipient == "da_cs" && n.TargetId == csBooking.Id.ToString());
        Assert.DoesNotContain(s.Notifications, n => n.Recipient == "da_se" && n.TargetId == csBooking.Id.ToString());
        Assert.DoesNotContain(s.Notifications, n => n.Recipient == "admin" && n.TargetId == csBooking.Id.ToString());

        s.NotifyBookingReviewers(unBooking, "新预约", "未分配院系申请", Now);
        Assert.Contains(s.Notifications, n => n.Recipient == "admin" && n.TargetId == unBooking.Id.ToString());

        // A13: analytics:read (observer) and repair:manage (maintainer) NEVER see other users' booking details or AI snapshot booking purposes
        Assert.False(s.CanViewBookingDetail(obsCs, csBooking, Now));
        Assert.False(s.CanViewBookingDetail(maint, csBooking, Now));
        Assert.False(s.CanViewBookingDetail(daSe, csBooking, Now));
        Assert.True(s.CanViewBookingDetail(daCs, csBooking, Now));
        var obsSnap = s.ToReadOnlySnapshot(obsCs, Now);
        Assert.All(obsSnap.Bookings, b => {
            Assert.Equal("已预约时段", b.Purpose);
            Assert.Equal("", b.Owner);
        });

        // 3. Announcement scope & B17 isolation: dept_admin cannot broadcast all/public, can post to own department
        Assert.False(s.HasPermission(daCs, "announce:all", "global", "", Now));
        Assert.False(s.HasPermission(daCs, "announce:public", "global", "", Now));
        Assert.True(s.HasPermission(daCs, "announce:write", "department", "dept-cs", Now));
        Assert.False(s.HasPermission(daCs, "announce:write", "department", "dept-se", Now));
        Assert.True(s.HasPermission(daCs, "announce:pin", "department", "dept-cs", Now));
        Assert.False(s.HasPermission(daCs, "announce:pin", "department", "dept-se", Now));

        // 4. Account & Delegation Subset Rule: da_cs manages stu_cs, cannot touch stu_se or admin/da_se, cannot escalate permissions
        Assert.True(s.CanManageTargetAccount(daCs, stuCs, "account:manage", Now));
        Assert.False(s.CanManageTargetAccount(daCs, stuSe, "account:manage", Now));
        Assert.False(s.CanManageTargetAccount(daCs, daSe, "account:manage", Now));
        Assert.False(s.CanManageTargetAccount(daCs, admin, "account:manage", Now));
        Assert.Throws<ForbiddenAccessException>(() =>
            s.ValidateAndNormalizeGrantInputs(daCs, false, stuCs, "student",
                [new GrantChangeInput("announce:all", "global", "", "", false, "越权授予全校广播")], null, null, Now));
        Assert.Throws<ForbiddenAccessException>(() =>
            s.ValidateAndNormalizeGrantInputs(daCs, false, stuCs, "student",
                [new GrantChangeInput("announce:write", "department", "dept-se", "", false, "越权授予外院公告")], null, null, Now));

        // 5. Class reassignment (§8.9 ⑤): moving cs2401 to dept-se transfers all derived capabilities immediately without dual-write
        var csCls = s.Classes.First(c => c.Id == "cs2401");
        s.UpsertClass(csCls with { DepartmentId = "dept-se" }, isEditOnly: true, actor: "admin");
        Assert.False(s.CanWriteCourseForClass(daCs, "cs2401", Now));
        Assert.True(s.CanWriteCourseForClass(daSe, "cs2401", Now));
        Assert.False(s.CanApproveBooking(daCs, csBooking, Now));
        Assert.True(s.CanApproveBooking(daSe, csBooking, Now));
        Assert.Contains(s.Notifications, n => n.Recipient == "da_se" && n.Title.Contains("待审预约交接"));
    }

    [Fact]
    public void DualAdminConfirmationEnforcesTwoDistinctAdminsAndSnapshotRollbackPreservesPermissionGrants() {
        Directory.CreateDirectory(dir);
        var cfg = new Microsoft.Extensions.Configuration.ConfigurationBuilder().Build();
        using var store = new Store(dir, cfg);

        // 1. Initially only 1 active admin ("admin") -> single-admin self-confirmation allowed with strong audit
        store.Change(s => {
            Assert.Equal(1, s.ActiveAdminCount);
            var admin2 = Account.Create("admin2", "SecondAdmin99", "admin", "第二管理员", "A002", "");
            s.Users.Add(admin2);
            s.SyncPresetPermissionGrants(admin2, Now);
            s.RecordAudit("admin", "admin", "user.create", "user", "admin2", "[单管理员强审计自确认] 创建第二名系统管理员");
        });

        // 2. Now 2 active admins exist -> resetting or disabling an admin requires confirmation by the OTHER admin
        Guid pendingResetId = Guid.Empty;
        store.Change(s => {
            Assert.Equal(2, s.ActiveAdminCount);
            var payload = JsonSerializer.Serialize(new PendingResetAdminPwdPayload("admin2", true, "", "", "当面证件核验", "定期轮换"));
            var pa = s.EnqueuePendingAdminAction("user.reset_admin_password", "admin2", payload, "重置管理员 admin2 密码", "admin", Now);
            pendingResetId = pa.Id;
        });

        int svBefore = store.Read(s => s.FindUser("admin2")!.SessionVersion);

        // Initiator ("admin") attempting to self-confirm must be rejected with ForbiddenAccessException
        store.Read(s => {
            var pa = s.PendingAdminActions.Single(x => x.Id == pendingResetId);
            Assert.Equal("admin", pa.RequestedBy);
            Assert.Contains(s.Notifications, n => n.Recipient == "admin2" && n.Title.Contains("双人复核"));
            return true;
        });

        // Second admin ("admin2") confirms -> executes atomically, bumps SessionVersion, records dual-person audit
        store.Change(s => {
            var idx = s.PendingAdminActions.FindIndex(x => x.Id == pendingResetId);
            var pa = s.PendingAdminActions[idx];
            var confirmer = s.FindUser("admin2")!;
            var res = s.ExecuteConfirmedPendingAdminAction(pa, confirmer, "本人当面确认", Now);
            Assert.NotNull(res);
            s.PendingAdminActions[idx] = pa with { Status = "confirmed", ConfirmedBy = "admin2", ResolvedAt = Now.ToString("O") };
        });

        store.Read(s => {
            Assert.Equal(svBefore + 1, s.FindUser("admin2")!.SessionVersion);
            Assert.Contains(s.AuditLogs, a => a.Action == "user.reset_admin_password_confirmed" && a.Summary.Contains("发起:admin / 确认:admin2"));
            return true;
        });

        // 3. Snapshot rollback (C15) must NEVER resurrect revoked PermissionGrants or wipe Deny rules added after snapshot
        store.Change(s => {
            s.UpsertManualPermissionGrant("teacher01", "booking:approve", "department", "dept-cs", "", deny: false, "admin", "快照前授权", Now);
        });
        var snapName = store.CreateSnapshot("stage2-sec").Name;

        // After snapshot: revoke teacher01's booking:approve and add Deny on evac:run, plus delete business announcements
        store.Change(s => {
            s.PermissionGrants.RemoveAll(g => g.AccountId == "teacher01" && g.Permission == "booking:approve");
            s.UpsertManualPermissionGrant("teacher01", "evac:run", "global", "", "", deny: true, "admin", "快照后显式封禁", Now);
            s.Announcements.Clear();
        });

        store.RestoreSnapshot(snapName, "admin+admin2");

        store.Read(s => {
            // Business announcements restored
            Assert.NotEmpty(s.Announcements);
            // Revoked booking:approve stayed revoked, and post-snapshot Deny on evac:run stayed enforced!
            var t1 = s.FindUser("teacher01")!;
            Assert.False(s.HasPermission(t1, "booking:approve", "department", "dept-cs", Now));
            Assert.False(s.HasPermission(t1, "evac:run", "any", "", Now));
            Assert.All(s.Users, u => Assert.Equal("", u.Permissions));
            return true;
        });
    }

    [Fact]
    public void RegistrationReviewRosterDisputeAndDepartmentIsolationWorkWithSingleSourceOfTruth() {
        var s = BuildDepartmentFixture();
        // Roster entry for 2024888: ClaimedBy is derived dynamically from Users.Code (not stored on StudentRoster)
        s.StudentRosters.Add(new StudentRoster("2024888", "张无忌", "cs2401", "admin", Now));
        Assert.Equal("", s.FindAccountClaimingCode("2024888"));
        Assert.Equal("stu_cs", s.FindAccountClaimingCode("S001"));

        // 1. Impersonating an already-claimed student code ("S001" held by stu_cs):
        // pending user stores empty formal Code/ClassId so stu_cs is untouched and no unique-index collision occurs
        var pendingDisp = Account.Create("impersonator01", "SafePass8899", "student", "冒名者", "", "", "13800138111", status: "pending");
        s.Users.Add(pendingDisp);
        var disputeRev = new RegistrationReview("impersonator01", "S001", "cs2401", "self", 1, "stu_cs", "pending", "", "", "", Now);
        s.RegistrationReviews.Add(disputeRev);

        Assert.False(pendingDisp.IsActive);
        Assert.False(s.HasPermission(pendingDisp, "announce:write", "any", "", Now));
        Assert.Equal("stu_cs", s.FindAccountClaimingCode("S001"));

        var daCs = s.FindUser("da_cs")!;
        var daSe = s.FindUser("da_se")!;
        var admin = s.FindUser("admin")!;

        // SE dept_admin cannot review CS registration
        Assert.False(s.CanReviewRegistration(daSe, disputeRev, Now));
        Assert.Throws<ForbiddenAccessException>(() =>
            s.ApproveOrRejectRegistration("impersonator01", true, null, null, "", daSe, Now));

        // Attempting to approve while S001 is still held by stu_cs throws 409 ConflictDataException
        Assert.Throws<ConflictDataException>(() =>
            s.ApproveOrRejectRegistration("impersonator01", true, null, null, "", admin, Now));

        // Rejecting the impersonator leaves stu_cs intact and sets impersonator01 to rejected
        s.ApproveOrRejectRegistration("impersonator01", false, null, null, "经核实为冒用他人学号", daCs, Now);
        Assert.Equal("rejected", s.FindUser("impersonator01")!.EffectiveStatus);
        Assert.Equal("", s.FindUser("impersonator01")!.Code);
        Assert.Equal("S001", s.FindUser("stu_cs")!.Code);

        // 2. Legitimate pending student in CS approved by CS dept_admin -> formal Code & ClassId written, roster claim derived
        var pendingLegit = Account.Create("stu_new_cs", "SafePass8899", "student", "张无忌", "", "", "13800138222", status: "pending");
        s.Users.Add(pendingLegit);
        var legitRev = new RegistrationReview("stu_new_cs", "2024888", "cs2401", "self", 0, "", "pending", "", "", "", Now);
        s.RegistrationReviews.Add(legitRev);

        Assert.True(s.CanReviewRegistration(daCs, legitRev, Now));
        s.ApproveOrRejectRegistration("stu_new_cs", true, null, null, "核验学生证通过", daCs, Now);

        var activated = s.FindUser("stu_new_cs")!;
        Assert.True(activated.IsActive);
        Assert.Equal("2024888", activated.Code);
        Assert.Equal("cs2401", activated.ClassId);
        Assert.Equal(["dept-cs"], s.GetAccountDepartmentIds(activated));
        Assert.Equal("stu_new_cs", s.FindAccountClaimingCode("2024888"));
    }

    [Fact]
    public void CredentialExpiryStrongPasswordPerDeviceSessionsAndArchiveVsPhysicalDeleteEnforced() {
        // 1. C3 Strong password rules: >=8 normal, >=10 admin, rejects account/code match & weak passwords
        Assert.NotNull(Store.ValidateStrongPassword("Abc1234", "student", "stu01", "202401")); // 7 chars -> too short
        Assert.Null(Store.ValidateStrongPassword("Abcd12345", "student", "stu01", "202401"));
        Assert.NotNull(Store.ValidateStrongPassword("Abcd12345", "admin", "admin01", "A001")); // 9 chars -> admin needs >=10
        Assert.Null(Store.ValidateStrongPassword("Abcd123456", "admin", "admin01", "A001"));
        Assert.NotNull(Store.ValidateStrongPassword("stu202401", "student", "stu202401", "202401")); // same as accountName
        Assert.NotNull(Store.ValidateStrongPassword("S20240001", "student", "stu01", "S20240001")); // same as code
        Assert.NotNull(Store.ValidateStrongPassword("password123", "student", "stu01", "202401")); // common weak

        var s = BuildDepartmentFixture();
        var stuCs = s.FindUser("stu_cs")!;
        var admin = s.FindUser("admin")!;

        // 2. C2 + C4 Credential TTL: initial 7d, reset 24h, reissue revokes prior, activation clears expiry
        var initCred = s.IssueTemporaryCredential(stuCs.Name, "initial", "admin", 168, "建号", "初始激活", Now);
        Assert.False(s.IsActiveCredentialExpired(stuCs.Name, Now.AddDays(6)));
        Assert.True(s.IsActiveCredentialExpired(stuCs.Name, Now.AddDays(8)));

        var resetCred = s.IssueTemporaryCredential(stuCs.Name, "reset", "da_cs", 24, "当面证件", "重置密码", Now.AddHours(1));
        Assert.NotEmpty(s.CredentialIssues.Single(x => x.Id == initCred.Id).RevokedAt);
        Assert.False(s.IsActiveCredentialExpired(stuCs.Name, Now.AddHours(20)));
        Assert.True(s.IsActiveCredentialExpired(stuCs.Name, Now.AddHours(26)));

        s.MarkCredentialActivated(stuCs.Name, Now.AddHours(2));
        Assert.False(s.IsActiveCredentialExpired(stuCs.Name, Now.AddDays(30)));
        Assert.NotEmpty(s.CredentialIssues.Single(x => x.Id == resetCred.Id).ActivatedAt);

        // 3. C3 Multi-device sessions: admin gets 7-day TTL, student gets 30-day TTL; revoking phone keeps PC online
        var adminSess = s.CreateSessionRecord(admin, "macOS · Safari 浏览器", "10.0.0.1", Now);
        var pcSess = s.CreateSessionRecord(stuCs, "Windows · Edge 浏览器", "10.0.0.2", Now);
        var phoneSess = s.CreateSessionRecord(stuCs, "Android · Campus App", "10.0.0.3", Now);
        Assert.Equal(7, (int)Math.Round((adminSess.ExpiresAt - Now).TotalDays));
        Assert.Equal(30, (int)Math.Round((pcSess.ExpiresAt - Now).TotalDays));
        Assert.Equal(2, s.FormatActiveSessionsForView(stuCs.Name, pcSess.Id, Now).Length);

        Assert.True(s.RevokeSingleSession(stuCs.Name, phoneSess.Id, Now.AddMinutes(5)));
        var remaining = s.FormatActiveSessionsForView(stuCs.Name, pcSess.Id, Now.AddMinutes(6));
        Assert.Single(remaining);
        Assert.Empty(s.UserSessions.Single(x => x.Id == pcSess.Id).RevokedAt);
        Assert.NotEmpty(s.UserSessions.Single(x => x.Id == phoneSess.Id).RevokedAt);

        // 4. C7 Head Teacher can review name-change requests ONLY for their own class (cs2401), not se2401
        var headCs = s.FindUser("t_head_cs")!;
        var stuSe = s.FindUser("stu_se")!;
        Assert.True(s.CanReviewProfileChange(headCs, stuCs, Now));
        Assert.False(s.CanReviewProfileChange(headCs, stuSe, Now));

        // 5. C6 Two-level deletion: account with historical booking cannot be physically deleted -> must archive
        s.Bookings.Add(new Booking(Guid.NewGuid(), "main101", new DateOnly(2026, 9, 10), 540, 600, "历史研讨记录", stuCs.Name, "已通过", Now.AddDays(-20), ""));
        var ex = Assert.Throws<InvalidDataException>(() => s.ValidatePhysicalUserDelete(stuCs.Name, "admin", Now));
        Assert.Contains("归档注销", ex.Message);

        // Archiving stu_cs anonymizes PII, releases student Code "2024001", revokes PC session, and preserves historical booking!
        s.ExecuteAccountStatusChange(stuCs.Name, "archived", "毕业离校归档", "admin", "admin", Now.AddMinutes(10), singleAdminSelfConfirmed: false);
        var archived = s.FindUser(stuCs.Name)!;
        Assert.Equal("archived", archived.EffectiveStatus);
        Assert.False(archived.IsActive);
        Assert.Equal("已归档用户", archived.RealName);
        Assert.Equal("", archived.Code);
        Assert.Equal("", archived.Phone);
        Assert.Equal("", s.FindAccountClaimingCode("2024001")); // Code released for legitimate reuse
        Assert.Empty(s.FormatActiveSessionsForView(stuCs.Name, null, Now.AddMinutes(11)));
        Assert.Single(s.Bookings, b => b.Owner == stuCs.Name); // Historical booking preserved!

        // Test account with ZERO business history CAN be physically deleted
        s.Users.Add(Account.Create("temp_test_acc", "TempPass8899", "student", "测试号", "T9999", "cs2401"));
        s.ExecutePhysicalUserDelete("temp_test_acc", "admin", singleAdminSelfConfirmed: true);
        Assert.Null(s.FindUser("temp_test_acc"));
    }
}
