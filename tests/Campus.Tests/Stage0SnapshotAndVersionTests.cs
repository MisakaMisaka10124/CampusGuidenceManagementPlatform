using Xunit;

public sealed class Stage0SnapshotAndVersionTests : IDisposable {
    readonly string dir = Path.Combine(Path.GetTempPath(), "campus-stage0-" + Guid.NewGuid().ToString("N"));
    static readonly DateTimeOffset Now = new(2026, 12, 28, 10, 0, 0, TimeSpan.FromHours(8));

    public void Dispose() {
        try { Directory.Delete(dir, true); } catch { }
    }

    [Theory]
    [InlineData("1.2.1", "1.2.1")]
    [InlineData("v1.2.3", "1.2.3")]
    [InlineData("V2.10.0", "2.10.0")]
    [InlineData("  1.0.9  ", "1.0.9")]
    public void NormalizeReleaseSemVerAcceptsValidThreePartVersions(string raw, string expected) {
        Assert.Equal(expected, State.NormalizeReleaseSemVer(raw));
    }

    [Theory]
    [InlineData("")]
    [InlineData("   ")]
    [InlineData("1.2")]
    [InlineData("1.2.3.4")]
    [InlineData("1.2.3-beta.1")]
    [InlineData("1.2.3+123")]
    [InlineData("01.2.3")]
    [InlineData("1.2.x")]
    [InlineData("https://evil.example/a.apk")]
    public void NormalizeReleaseSemVerRejectsPreReleaseAndMalformedInputs(string raw) {
        Assert.Null(State.NormalizeReleaseSemVer(raw));
    }

    [Fact]
    public void LatestAppVersionPrefersValidMetaOverDefault() {
        var s = new State();
        Assert.NotNull(State.NormalizeReleaseSemVer(s.LatestAppVersion));

        s.SetMeta("ops.latestAppVersion", "1.3.0");
        Assert.Equal("1.3.0", s.LatestAppVersion);

        // Pre-release strings in Meta are never pushed as formal releases
        s.SetMeta("ops.latestAppVersion", "1.4.0-beta.1");
        Assert.NotEqual("1.4.0-beta.1", s.LatestAppVersion);
    }

    [Fact]
    public void SnapshotSecurityDomainPreservesPasswordsDisablesPermissionsNewUsersAndAuditLogs() {
        var adminOld = Account.Create("admin", "AdminOld123", "admin", "管理员", "A001", "");
        var aliceOld = Account.Create("alice", "AliceOld123", "student", "爱丽丝", "S001", "cs2401", permissions: "announce:write");
        var bobOld = Account.Create("bob", "BobOld123", "teacher", "鲍勃", "T001", "", permissions: "booking:approve");
        var deletedOld = Account.Create("charlie", "CharlieOld123", "student", "查理", "S999", "cs2401");

        var snapAudit = new AuditLogEntry(Guid.NewGuid(), "admin", "admin", "course.create", "course", "c1", "旧快照审计", "", "", Now.AddHours(-5));

        var restored = new State {
            Classes = [new("cs2401", "计科2401", "2024", "计算机学院")],
            Users = [adminOld, aliceOld, bobOld, deletedOld],
            Bookings = [
                new(Guid.NewGuid(), "r1", DateOnly.FromDateTime(Now.DateTime).AddDays(2), 600, 660, "自习", "bob", "已通过", Now.AddHours(-6), ""),
                new(Guid.NewGuid(), "r2", DateOnly.FromDateTime(Now.DateTime).AddDays(2), 600, 660, "研讨", "charlie", "待审核", Now.AddHours(-6), "")
            ],
            AuditLogs = [snapAudit]
        };
        restored.SetMeta("ops.latestAppVersion", "1.1.0");

        // After the snapshot was taken:
        // 1) alice changed her password and had announce:write revoked
        var aliceNow = Account.Create("alice", "AliceNew999", "student", "爱丽丝", "S001", "cs2401", sessionVersion: 4, permissions: "");
        // 2) bob was disabled
        var bobNow = bobOld with { Role = "disabled", Permissions = "", SessionVersion = 3 };
        // 3) charlie was deleted, and a brand new student dave took student code S999 in a post-snapshot class cs2501
        var daveNow = Account.Create("dave", "DavePass123", "student", "戴夫", "S999", "cs2501", sessionVersion: 2);
        // 4) intermediate security audit logs were written
        var midAudit = new AuditLogEntry(Guid.NewGuid(), "admin", "admin", "user.disable", "user", "bob", "停用鲍勃账号", "", "", Now.AddHours(-1));

        var current = new State {
            Classes = [new("cs2401", "计科2401", "2024", "计算机学院"), new("cs2501", "计科2501", "2025", "计算机学院")],
            Users = [adminOld with { SessionVersion = 2 }, aliceNow, bobNow, daveNow],
            AuditLogs = [snapAudit, midAudit]
        };
        current.SetMeta("ops.latestAppVersion", "1.2.2");

        Store.ApplySnapshotSecurityDomain(current, restored, Now);

        // 1. Alice keeps her new password, empty permissions, and bumped sessionVersion
        var aliceAfter = Assert.Single(restored.Users, u => u.Name == "alice");
        Assert.True(aliceAfter.Verify("AliceNew999"));
        Assert.False(aliceAfter.Verify("AliceOld123"));
        Assert.Equal("", aliceAfter.Permissions);
        Assert.Equal(5, aliceAfter.SessionVersion);

        // 2. Bob stays disabled and his future booking in the snapshot is cancelled
        var bobAfter = Assert.Single(restored.Users, u => u.Name == "bob");
        Assert.Equal("disabled", bobAfter.Role);
        Assert.Equal("", bobAfter.Permissions);
        Assert.Equal("已取消", Assert.Single(restored.Bookings, b => b.Owner == "bob").Status);

        // 3. Deleted user Charlie cannot log in with old password, is disabled via Status (preserving Role), holds no future booking, and yielded code S999 to Dave
        var charlieAfter = Assert.Single(restored.Users, u => u.Name == "charlie");
        Assert.Equal("student", charlieAfter.Role);
        Assert.Equal("disabled", charlieAfter.Status);
        Assert.False(charlieAfter.IsActive);
        Assert.False(charlieAfter.Verify("CharlieOld123"));
        Assert.NotEqual("S999", charlieAfter.Code);
        Assert.Equal("已取消", Assert.Single(restored.Bookings, b => b.Owner == "charlie").Status);

        // 4. Post-snapshot user Dave survives with S999 and non-existent class cs2501 safely cleared
        var daveAfter = Assert.Single(restored.Users, u => u.Name == "dave");
        Assert.True(daveAfter.Verify("DavePass123"));
        Assert.Equal("S999", daveAfter.Code);
        Assert.Equal("", daveAfter.ClassId);
        Assert.Equal(3, daveAfter.SessionVersion);

        // 5. Intermediate audit log is preserved (not wiped) and latestAppVersion meta stays at current 1.2.2
        Assert.Contains(restored.AuditLogs, a => a.Id == snapAudit.Id);
        Assert.Contains(restored.AuditLogs, a => a.Id == midAudit.Id);
        Assert.Equal("1.2.2", restored.LatestAppVersion);
    }

    [Fact]
    public void EndToEndSqliteRestorePreservesSecurityDomainAndWritesUniqueCodesCleanly() {
        Directory.CreateDirectory(dir);
        var cfg = new Microsoft.Extensions.Configuration.ConfigurationBuilder().Build();
        using var store = new Store(dir, cfg);
        string snapName = "";

        store.Change(s => {
            s.Users.Add(Account.Create("stu1", "OldPass123", "student", "张同学", "20260001", "cs-2026-1"));
            s.Users.Add(Account.Create("gone1", "GonePass123", "student", "李同学", "20260002", "cs-2026-1"));
            s.SetMeta("ops.latestAppVersion", "1.2.1");
        });
        snapName = store.CreateSnapshot("stage0-test").Name;

        // Mutate business data (delete a building/announcement or add course) AND mutate security state
        Guid intermediateAuditId = Guid.Empty;
        store.Change(s => {
            // Change stu1 password & disable
            var idx = s.Users.FindIndex(u => u.Name == "stu1");
            var (salt, hash) = Account.ComputePasswordHash("NewPass456");
            s.Users[idx] = s.Users[idx] with { Salt = salt, Hash = hash, Role = "disabled" };
            // Delete gone1 and create newstu with the same code 20260002
            s.Users.RemoveAll(u => u.Name == "gone1");
            s.Users.Add(Account.Create("newstu", "FreshPass789", "student", "王同学", "20260002", "cs-2026-1"));
            s.SetMeta("ops.latestAppVersion", "1.2.5");
            s.RecordAudit("admin", "admin", "security.rotate", "user", "stu1", "快照后停用并轮换密码");
            intermediateAuditId = s.AuditLogs[^1].Id;
            // Mutate business data that SHOULD be rolled back
            s.Announcements.Clear();
        });

        Assert.Equal(0, store.Read(s => s.Announcements.Count));

        store.RestoreSnapshot(snapName, "admin");

        store.Read(s => {
            // Business data rolled back
            Assert.True(s.Announcements.Count > 0);
            // Security state & intermediate audit preserved
            var stu1 = Assert.Single(s.Users, u => u.Name == "stu1");
            Assert.Equal("disabled", stu1.Role);
            Assert.True(stu1.Verify("NewPass456"));
            Assert.False(stu1.Verify("OldPass123"));

            var newstu = Assert.Single(s.Users, u => u.Name == "newstu");
            Assert.True(newstu.Verify("FreshPass789"));
            Assert.Equal("20260002", newstu.Code);

            Assert.Contains(s.AuditLogs, a => a.Id == intermediateAuditId);
            Assert.Contains(s.AuditLogs, a => a.Action == "backup.restore");
            Assert.Equal("1.2.5", s.LatestAppVersion);
            return true;
        });
    }
}
