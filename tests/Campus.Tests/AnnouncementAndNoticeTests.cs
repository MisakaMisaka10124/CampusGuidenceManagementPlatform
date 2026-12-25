using Xunit;

public class AnnouncementAndNoticeTests {
    static readonly DateTimeOffset Now = new(2026, 3, 10, 9, 0, 0, TimeSpan.FromHours(8));

    static Account U(string name, string role, string classId = "") =>
        new(name, role, name, name + "-code", classId, "", "s", "h", 0, 0);

    [Theory]
    [InlineData("dept_admin")]
    [InlineData("maintainer")]
    [InlineData("observer")]
    [InlineData("teacher")]
    public void StaffSeeTargetedAnnouncements(string role) {
        Assert.True(State.AnnouncementMatchesUser("class", "c1", U("x", role), ""));
        Assert.True(State.AnnouncementMatchesUser("grade", "2024", U("x", role), ""));
    }

    [Fact]
    public void UnknownScopeIsHiddenAndStudentsAreFiltered() {
        Assert.False(State.AnnouncementMatchesUser("dept", "cs", U("admin", "admin"), ""));
        Assert.True(State.AnnouncementMatchesUser("class", "c1", U("s1", "student", "c1"), ""));
        Assert.False(State.AnnouncementMatchesUser("class", "c1", U("s2", "student", "c2"), ""));
        Assert.False(State.AnnouncementMatchesUser("class", "已删除:c1", U("s1", "student", "c1"), ""));
    }

    [Fact]
    public void ScheduledAnnouncementNotifiesOnceWhenDue() {
        var s = new State();
        s.Users.AddRange([U("admin", "admin"), U("s1", "student")]);
        var pub = Now.AddMinutes(-5).ToString("yyyy-MM-dd HH:mm");
        s.Announcements.Add(new Announcement(Guid.NewGuid(), "停水通知", "明天停水", "管理员", Now.AddHours(-2), 0, "admin", "all", "", pub, ""));

        Assert.Equal(1, s.NotifyDueScheduledAnnouncements(Now));
        Assert.Contains(s.Notifications, n => n.Recipient == "s1" && n.Kind == "announce");
        Assert.Equal(0, s.NotifyDueScheduledAnnouncements(Now));
    }

    [Fact]
    public void OldScheduledAnnouncementsAreNotRenotified() {
        var s = new State();
        s.Users.Add(U("s1", "student"));
        var pub = Now.AddDays(-3).ToString("yyyy-MM-dd HH:mm");
        s.Announcements.Add(new Announcement(Guid.NewGuid(), "旧公告", "正文", "管理员", Now.AddDays(-4), 0, "admin", "all", "", pub, ""));
        Assert.Equal(0, s.NotifyDueScheduledAnnouncements(Now));
        Assert.Empty(s.Notifications);
    }

    [Fact]
    public void NotifyOnceSkipsDuplicates() {
        var s = new State();
        s.Users.Add(U("bob", "student"));
        s.TryNotifyUserOnce("bob", "booking", "假期提醒", "正文", "bookings", "b1");
        s.TryNotifyUserOnce("bob", "booking", "假期提醒", "正文", "bookings", "b1");
        s.TryNotifyUserOnce("bob", "booking", "假期提醒", "正文", "bookings", "b2");
        Assert.Equal(2, s.Notifications.Count);
    }
}
