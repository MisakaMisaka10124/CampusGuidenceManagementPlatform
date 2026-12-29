using Xunit;

public sealed class Stage1OrgAndStatusTests : IDisposable {
    readonly string dir = Path.Combine(Path.GetTempPath(), "campus-stage1-" + Guid.NewGuid().ToString("N"));
    static readonly DateTimeOffset Now = new(2026, 12, 28, 12, 0, 0, TimeSpan.FromHours(8));

    public void Dispose() {
        try { Directory.Delete(dir, true); } catch { }
    }

    [Fact]
    public void MigrationNormalizesExactDepartmentsPlacesUnknownInUnassignedAndClearsRedundantClassText() {
        var s = new State {
            Classes = [
                new("cs2401", "计算机2401班", "2024", " 计算机学院 "),
                new("mystery01", "未来实验班", "2025", "量子魔法系"),
                new("empty01", "待定班", "2025", "")
            ],
            Courses = [
                new("c1", "r1", 1, 480, 570, "高数", "cs2401", "t_disabled", "李老师", 1, 16, 0)
            ],
            Users = [
                Account.Create("admin", "Admin1234", "admin", "管理员", "A01", ""),
                Account.Create("t_disabled", "Tea12345", "disabled", "李老师", "T99", ""),
                Account.Create("s_disabled", "Stu12345", "disabled", "赵同学", "S99", "cs2401"),
                Account.Create("stu_cs", "Stu12345", "student", "张同学", "S01", "cs2401"),
                Account.Create("stu_unassigned", "Stu12345", "student", "王同学", "S02", "mystery01")
            ]
        };
        // Even if dirty AccountDepartments existed for a student, migration clears it for Single Source of Truth
        s.AccountDepartments.Add(new("stu_cs:dept-se", "stu_cs", "dept-se"));

        bool changed = Store.MigrateStage1OrganizationAndStatus(s);
        Assert.True(changed);

        // 1. Exact standard department matched; legacy free-text cleared to "" (Single Source of Truth = DepartmentId)
        var csClass = Assert.Single(s.Classes, c => c.Id == "cs2401");
        Assert.Equal("dept-cs", csClass.DepartmentId);
        Assert.Equal("", csClass.Department);
        Assert.Equal("计算机学院", s.ClassDepartmentName(csClass));

        // 2. Unknown / empty free-text placed in UNASSIGNED without silent guessing
        var mysteryClass = Assert.Single(s.Classes, c => c.Id == "mystery01");
        Assert.Equal(State.UnassignedDepartmentId, mysteryClass.DepartmentId);
        Assert.Equal("", mysteryClass.Department);
        Assert.Equal(State.UnassignedDepartmentName, s.ClassDepartmentName(mysteryClass));

        var emptyClass = Assert.Single(s.Classes, c => c.Id == "empty01");
        Assert.Equal(State.UnassignedDepartmentId, emptyClass.DepartmentId);

        // 3. Student department derives dynamically from ClassId -> DepartmentId with ZERO rows in AccountDepartments
        Assert.Empty(s.AccountDepartments);
        Assert.Equal(["dept-cs"], s.GetAccountDepartmentIds(s.FindUser("stu_cs")));
        // Fail-closed: student in UNASSIGNED class has empty department scope (never full school)
        Assert.Empty(s.GetAccountDepartmentIds(s.FindUser("stu_unassigned")));

        // 4. Renaming Department in Departments table immediately updates derived ClassDepartmentName everywhere
        var csIdx = s.Departments.FindIndex(d => d.Id == "dept-cs");
        s.Departments[csIdx] = s.Departments[csIdx] with { Name = "计算机科学与技术学院" };
        Assert.Equal("计算机科学与技术学院", s.ClassDepartmentName(csClass));

        // 5. Legacy Role="disabled" migrated to Status="disabled" while preserving teacher/student role
        var tDis = s.FindUser("t_disabled")!;
        Assert.Equal("teacher", tDis.Role);
        Assert.Equal("disabled", tDis.Status);
        Assert.False(tDis.IsActive);

        var sDis = s.FindUser("s_disabled")!;
        Assert.Equal("student", sDis.Role);
        Assert.Equal("disabled", sDis.Status);
        Assert.Equal("cs2401", sDis.ClassId);
        Assert.False(sDis.IsActive);

        // 6. Idempotent on second run
        Assert.False(Store.MigrateStage1OrganizationAndStatus(s));
    }

    [Fact]
    public void DisablingAndReEnablingAccountPreservesRoleClassPermissionsAndDepartmentsAndAllowsTeachersWithCourses() {
        Directory.CreateDirectory(dir);
        var cfg = new Microsoft.Extensions.Configuration.ConfigurationBuilder().Build();
        using var store = new Store(dir, cfg);

        // Assign teacher01 custom permission via PermissionGrants (Single Source of Truth), multiple departments, and ensure teacher01 has courses + head teacher class
        store.Change(s => {
            var idx = s.Users.FindIndex(u => u.Name == "teacher01");
            s.UpsertManualPermissionGrant("teacher01", "booking:approve", "global", "", "", false, "admin", "测试授权", Now);
            s.SetStaffDepartments("teacher01", ["dept-cs", "dept-se"]);
            s.SyncPresetPermissionGrants(s.Users[idx], Now);
            Assert.Contains(s.Courses, c => c.TeacherId == "teacher01");
            Assert.True(s.IsHeadTeacherOf(s.Users[idx], "cs2301"));
        });

        // Disable teacher01 WITHOUT removing courses or head-teacher assignment
        store.Change(s => {
            var idx = s.Users.FindIndex(u => u.Name == "teacher01");
            var cur = s.Users[idx];
            s.Users[idx] = cur with { Status = "disabled", DisableReason = "学术休假", DisabledAt = Now.ToString("O") };
            s.ReleaseDisabledUser(cur.Name, Now);
        });

        store.Read(s => {
            var u = s.FindUser("teacher01")!;
            Assert.False(u.IsActive);
            Assert.Equal("teacher", u.Role);
            Assert.Equal("disabled", u.EffectiveStatus);
            Assert.Equal("", u.Permissions);
            Assert.Contains(s.PermissionGrants, g => g.AccountId == "teacher01" && g.Permission == "booking:approve" && g.Source == "manual");
            Assert.Empty(s.EffectivePermissionSummary(u, Now));
            Assert.False(s.IsHeadTeacherOf(u, "cs2301"));
            Assert.Equal(["dept-cs", "dept-se"], s.GetAccountDepartmentIds(u));
            // Courses and HeadTeacherId remain intact
            Assert.Contains(s.Courses, c => c.TeacherId == "teacher01");
            Assert.Equal("teacher01", s.Classes.First(c => c.Id == "cs2301").HeadTeacherId);
            return true;
        });

        // Re-enable teacher01 -> Role, PermissionGrants, Departments, and HeadTeacher capability immediately restored
        store.Change(s => {
            var idx = s.Users.FindIndex(u => u.Name == "teacher01");
            s.Users[idx] = s.Users[idx] with { Status = "active", DisableReason = "", DisabledAt = "" };
        });

        store.Read(s => {
            var u = s.FindUser("teacher01")!;
            Assert.True(u.IsActive);
            Assert.Equal("teacher", u.Role);
            Assert.Contains("booking:approve", s.EffectivePermissionSummary(u, Now));
            Assert.True(s.IsHeadTeacherOf(u, "cs2301"));
            return true;
        });
    }

    [Fact]
    public void HeadTeacherReceivesClassAnnouncementsAndStudentDepartmentFollowsClassReassignmentAutomatically() {
        var s = new State();
        Store.MigrateStage1OrganizationAndStatus(s);
        var teaHead = Account.Create("t_head", "Pass12345", "teacher", "班主任陈老师", "T100", "", "13800138100");
        var teaOther = Account.Create("t_other", "Pass12345", "teacher", "任课周老师", "T101", "", "13800138101");
        var stu = Account.Create("stu01", "Pass12345", "student", "林同学", "S100", "cs2401", "13900139100");
        s.Users.AddRange([teaHead, teaOther, stu]);
        s.UpsertClass(new SchoolClass("cs2401", "计算机2401班", "2024", "", "dept-cs", "t_head", 1), isEditOnly: false);

        // 1. Head teacher without courses in cs2401 is recognized; other teacher is not
        Assert.True(s.IsHeadTeacherOf(teaHead, "cs2401"));
        Assert.False(s.IsHeadTeacherOf(teaOther, "cs2401"));

        // 2. Class announcement notifies both student AND head teacher (not unrelated teacher)
        var ann = new Announcement(Guid.NewGuid(), "班会通知", "周五下午开班会", "管理员", Now, 0, "admin", "class", "cs2401");
        s.Announcements.Add(ann);
        s.NotifyAnnouncement(ann);
        Assert.Contains(s.Notifications, n => n.Recipient == "stu01" && n.TargetId == ann.Id.ToString());
        Assert.Contains(s.Notifications, n => n.Recipient == "t_head" && n.TargetId == ann.Id.ToString());
        Assert.DoesNotContain(s.Notifications, n => n.Recipient == "t_other" && n.TargetId == ann.Id.ToString());

        // 3. Reassigning class cs2401 from dept-cs to dept-ai automatically updates student's derived department (Single Source of Truth!)
        Assert.Equal(["dept-cs"], s.GetAccountDepartmentIds(stu));
        s.UpsertClass(new SchoolClass("cs2401", "计算机2401班", "2024", "", "dept-ai", "t_head", 1), isEditOnly: true);
        Assert.Equal(["dept-ai"], s.GetAccountDepartmentIds(stu));
        Assert.Empty(s.AccountDepartments);

        // 4. UpsertClass matches by departmentCode (e.g. "SE") and rejects unknown/UNASSIGNED departments without silently dumping into UNASSIGNED
        Assert.True(s.UpsertClass(new SchoolClass("se2501", "软件2501班", "2025", "", "SE", "", 1), isEditOnly: false));
        Assert.Equal("dept-se", s.Classes.First(c => c.Id == "se2501").DepartmentId);
        Assert.Throws<InvalidDataException>(() =>
            s.UpsertClass(new SchoolClass("bad2501", "未知2501班", "2025", "不存在的学院", "", "", 1), isEditOnly: false));
        Assert.Throws<InvalidDataException>(() =>
            s.UpsertClass(new SchoolClass("bad2502", "兜底2502班", "2025", "", "UNASSIGNED", "", 1), isEditOnly: false));
    }
}
