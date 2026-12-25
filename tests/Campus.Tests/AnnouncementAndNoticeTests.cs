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
    public void ScheduledPinIsDroppedWhenPinSlotsAreFull() {
        var s = new State();
        s.Users.Add(U("s1", "student"));
        for (int i = 0; i < State.MaxPinnedAnnouncements; i++) {
            s.Announcements.Add(new Announcement(Guid.NewGuid(), $"置顶{i}", "正文", "管理员", Now.AddDays(-1), 1, "admin"));
        }
        var pub = Now.AddMinutes(-5).ToString("yyyy-MM-dd HH:mm");
        var id = Guid.NewGuid();
        s.Announcements.Add(new Announcement(id, "定时置顶", "正文", "管理员", Now.AddHours(-2), 1, "admin", "all", "", pub, ""));

        Assert.True(s.NotifyDueScheduledAnnouncements(Now) > 0);
        Assert.Equal(0, s.Announcements.Single(a => a.Id == id).Pinned);
        Assert.Contains(s.Notifications, n => n.Recipient == "s1" && n.Title.StartsWith("校园公告："));
    }

    [Fact]
    public void EditedAnnouncementNotifiesOnlyNewAudience() {
        var s = new State();
        s.Classes.AddRange([new SchoolClass("c1", "一班", "2024", "cs"), new SchoolClass("c2", "二班", "2024", "cs")]);
        s.Users.AddRange([U("s1", "student", "c1"), U("s2", "student", "c2")]);
        var old = new Announcement(Guid.NewGuid(), "通知", "正文", "管理员", Now.AddHours(-1), 0, "admin", "class", "c1");
        s.NotifyAnnouncement(old);
        Assert.Single(s.Notifications);

        s.NotifyAnnouncementEdit(old, old with { Body = "正文（改错字）" }, Now);
        Assert.Single(s.Notifications);

        s.NotifyAnnouncementEdit(old, old with { TargetScope = "grade", TargetValue = "2024" }, Now);
        Assert.Equal(["s1", "s2"], s.Notifications.Select(n => n.Recipient).OrderBy(x => x).ToArray());
    }

    [Fact]
    public void SemesterAuditNotifiesOwnerOfCourseClash() {
        var s = new State();
        s.SetMeta("semester.startDate", "2026-03-02");
        s.Buildings.Add(new Building("b1", "第一教学楼", "教学", 3, 0, 0));
        s.Rooms.Add(new Room("b1101", "b1", 1, "101", 60, "教室", "投影"));
        s.Users.Add(U("s1", "student", "c1"));
        s.Courses.Add(new Course("k1", "b1101", 3, 570, 690, "高数", "c1", "t1", "老师", 1, 18, 0));
        var id = Guid.NewGuid();
        s.Bookings.Add(new Booking(id, "b1101", new DateOnly(2026, 3, 11), 600, 660, "自习", "s1", "已通过", Now, ""));

        var warnings = s.AuditCalendarAndSemesterImpact(Now, notifyOwners: true);
        Assert.NotEmpty(warnings);
        Assert.Contains(s.Notifications, n => n.Recipient == "s1" && n.TargetId == id.ToString() && n.Title.Contains("课程冲突"));
    }

    [Fact]
    public void RemovingHolidayAuditNotifiesOwnerOfResumedCourseClash() {
        var s = new State();
        s.SetMeta("semester.startDate", "2026-03-02");
        s.Buildings.Add(new Building("b1", "第一教学楼", "教学", 3, 0, 0));
        s.Rooms.Add(new Room("b1101", "b1", 1, "101", 60, "教室", "投影"));
        s.Users.Add(U("s1", "student", "c1"));
        s.Courses.Add(new Course("k1", "b1101", 3, 570, 690, "高数", "c1", "t1", "老师", 1, 18, 0));
        var holiday = new CalendarEvent(Guid.NewGuid(), "停课", new DateOnly(2026, 3, 11), new DateOnly(2026, 3, 11), "holiday");
        s.CalendarEvents.Add(holiday);
        var id = Guid.NewGuid();
        s.Bookings.Add(new Booking(id, "b1101", new DateOnly(2026, 3, 11), 600, 660, "自习", "s1", "已通过", Now, ""));
        s.AuditCalendarAndSemesterImpact(Now, notifyOwners: true);
        Assert.DoesNotContain(s.Notifications, n => n.Title.Contains("课程冲突"));

        s.CalendarEvents.Remove(holiday);
        Assert.NotEmpty(s.AuditCalendarAndSemesterImpact(Now, notifyOwners: true));
        Assert.Contains(s.Notifications, n => n.Recipient == "s1" && n.TargetId == id.ToString() && n.Title.Contains("课程冲突"));
    }

    [Fact]
    public void NonAdminReviewerCannotReviewOwnBooking() {
        var s = new State();
        var reviewer = U("t1", "teacher") with { Permissions = "booking:approve" };
        s.Users.Add(reviewer);
        var id = Guid.NewGuid();
        s.Bookings.Add(new Booking(id, "r1", DateOnly.FromDateTime(Now.DateTime).AddDays(1), 600, 660, "研讨", "t1", "待审核", Now, ""));
        Assert.Throws<InvalidDataException>(() => s.ReviewPendingBooking(id, "已拒绝", reviewer, Now));
        Assert.Equal("待审核", s.Bookings.Single().Status);
    }

    [Fact]
    public void PermissionNotifyReachesAdminsAndGrantedUsersOnce() {
        var s = new State();
        s.Users.AddRange([U("admin", "admin"), U("t1", "teacher") with { Permissions = "booking:approve" }, U("t2", "teacher"), U("s1", "student")]);
        s.TryNotifyPermission("booking:approve", "booking", "待审核", "正文", "bookings", "1", excludeUser: "s1");
        Assert.Equal(["admin", "t1"], s.Notifications.Select(n => n.Recipient).OrderBy(x => x).ToArray());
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

public class RepairPhotoTests {
    [Fact]
    public void PhotoMustMatchDeclaredType() {
        var png = Convert.ToBase64String([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 1, 2]);
        var jpg = Convert.ToBase64String([0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10, 0x4A, 0x46, 0x49, 0x46, 0, 1, 2]);
        Assert.True(RepairPhoto.IsValid("data:image/png;base64," + png));
        Assert.True(RepairPhoto.IsValid("data:image/jpeg;base64," + jpg));
        Assert.False(RepairPhoto.IsValid("data:image/jpeg;base64," + png));
        Assert.False(RepairPhoto.IsValid("data:image/png;base64,not-base64!!"));
        Assert.False(RepairPhoto.IsValid("data:image/png;base64," + Convert.ToBase64String("hello world, not an image"u8.ToArray())));
    }
}

public class CampusTimeParseTests {
    [Theory]
    [InlineData("2026-03-10 09:30", 9, 30)]
    [InlineData("2026-03-10T09:30:00", 9, 30)]
    [InlineData("2026-03-10T09:30:00.0000000+08:00", 9, 30)]
    [InlineData("2026-03-10T01:30:00Z", 9, 30)]
    public void AcceptsExplicitFormats(string raw, int hour, int minute) {
        Assert.True(CampusClock.TryParseExpectedEnd(raw, out var t));
        Assert.Equal(TimeSpan.FromHours(8), t.Offset);
        Assert.Equal((2026, 3, 10, hour, minute), (t.Year, t.Month, t.Day, t.Hour, t.Minute));
    }

    [Theory]
    [InlineData("2026-03-10")]
    [InlineData("03/10/2026 09:30")]
    [InlineData("10 Mar 2026 9:30")]
    [InlineData("2026-3-1 9:30")]
    public void RejectsAmbiguousFormats(string raw) {
        Assert.False(CampusClock.TryParseExpectedEnd(raw, out _));
    }
}

public class DirtyDateTests {
    [Fact]
    public void UnparsableDatesBecomeFarPastNotToday() {
        Assert.Equal(DateOnly.MinValue, RecordMapping<object>.ParseValue("2026/13/40", typeof(DateOnly)));
        Assert.Equal(DateTimeOffset.MinValue, RecordMapping<object>.ParseValue("garbage", typeof(DateTimeOffset)));
        Assert.Equal(new DateOnly(2026, 3, 10), RecordMapping<object>.ParseValue("2026-03-10", typeof(DateOnly)));
    }
}
