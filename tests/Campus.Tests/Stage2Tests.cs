using Xunit;

public sealed class DisabledUserReleaseTests {
    static readonly DateTimeOffset Now = new(2026, 3, 10, 9, 0, 0, TimeSpan.FromHours(8));

    static Booking B(string owner, int dayOffset, string status = "已通过") =>
        new(Guid.NewGuid(), "r1", DateOnly.FromDateTime(Now.DateTime).AddDays(dayOffset), 600, 660, "自习", owner, status, Now, "");

    static WaitlistEntry W(string owner, string status = "候补中") =>
        new(Guid.NewGuid(), "r1", DateOnly.FromDateTime(Now.DateTime).AddDays(2), 600, 660, "自习", owner, status, Now);

    [Fact]
    public void DisablingUserCancelsFutureBookingsAndWaitlistsOnly() {
        var s = new State();
        s.Bookings.AddRange([B("bob", 2), B("bob", -3), B("alice", 2)]);
        s.Waitlists.AddRange([W("bob"), W("alice")]);

        s.ReleaseDisabledUser("BOB", Now);

        Assert.Equal("已取消", s.Bookings[0].Status);
        Assert.Equal("已通过", s.Bookings[1].Status); // 已过去的日期不动
        Assert.Equal("已通过", s.Bookings[2].Status);
        Assert.Equal("已取消", s.Waitlists[0].Status);
        Assert.NotEqual("已取消", s.Waitlists[1].Status); // 别人的候补不受影响（空出的时段还可能被递补）
        Assert.True(s.UnversionedMutations > 0);
    }
}

public class PasswordGeneratorTests {
    [Fact]
    public void GeneratedPasswordNeverStartsWithSpreadsheetFormulaPrefix() {
        for (int i = 0; i < 3000; i++) {
            var p = Store.GenerateStrongPassword();
            Assert.Equal(12, p.Length);
            Assert.DoesNotContain(p[0], "=+-@");
        }
    }
}

public class ClockHonestyTests {
    [Fact]
    public void FreshProcessIsNotReportedAsCalibrated() {
        // 测试进程里没人做过校准：不能因为「有时钟」就冒充已校准
        Assert.False(CampusClock.IsCalibrated);
    }
}

public sealed class SqliteSyncCaseVariantTests : IDisposable {
    readonly string dir = Path.Combine(Path.GetTempPath(), "campus-sync-" + Guid.NewGuid().ToString("N"));

    public void Dispose() {
        try { Directory.Delete(dir, true); } catch { }
    }

    static Account U(string name, string real) => new(name, "student", real, real + "-code", "", "", "s", "h", 0, 0);

    [Fact]
    public void LiveCaseVariantsSurviveAndStaleOnesAreRemoved() {
        Directory.CreateDirectory(dir);
        var db = new SqliteDatabase(Path.Combine(dir, "t.db"));
        db.EnsureSchema();
        var bob = U("Bob", "one");
        var bobLower = U("bob", "two");

        db.Transaction(true, () => { db.Sync("Users", [], [bob, bobLower]); return true; });
        var before = db.Transaction(false, () => db.Rows<Account>("Users"));
        Assert.Equal(2, before.Count);

        // 两个变体在 after 里都还在：只改其中一个，另一个不能被当作陈旧变体删掉
        db.Transaction(true, () => { db.Sync("Users", before, [bob with { RealName = "changed" }, bobLower]); return true; });
        var after = db.Transaction(false, () => db.Rows<Account>("Users"));
        Assert.Equal(2, after.Count);
        Assert.Contains(after, a => a.Name == "Bob" && a.RealName == "changed");
        Assert.Contains(after, a => a.Name == "bob" && a.RealName == "two");

        // after 只保留一个变体时，另一个才是陈旧的
        db.Transaction(true, () => { db.Sync("Users", after, [bobLower]); return true; });
        var last = db.Transaction(false, () => db.Rows<Account>("Users"));
        Assert.Single(last);
        Assert.Equal("bob", last[0].Name);
    }
}
