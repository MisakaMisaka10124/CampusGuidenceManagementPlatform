using Xunit;

public class BookingReviewTests {
    static readonly DateTimeOffset Now = new(2026, 3, 10, 9, 0, 0, TimeSpan.FromHours(8));
    static readonly DateOnly Today = DateOnly.FromDateTime(Now.DateTime);
    static readonly Account Admin = new("admin", "admin", "管理员", "a-code", "", "", "s", "h", 0, 0);

    static Booking B(int dayOffset, int start, int end, string status = "待审核", string room = "r1") =>
        new(Guid.NewGuid(), room, Today.AddDays(dayOffset), start, end, "自习", "bob", status, Now, "");

    static State NewState() {
        var s = new State();
        s.Users.Add(Admin);
        s.Users.Add(new Account("bob", "student", "鲍勃", "b-code", "", "", "s", "h", 0, 0));
        return s;
    }

    [Fact]
    public void BookingEndedComparesDateAndEndMinute() {
        Assert.True(State.BookingEnded(B(-1, 600, 660), Now));
        Assert.True(State.BookingEnded(B(0, 480, 540), Now));
        Assert.False(State.BookingEnded(B(0, 500, 560), Now));
        Assert.False(State.BookingEnded(B(1, 480, 540), Now));
    }

    [Fact]
    public void BatchReviewApprovesValidItemsAndReportsTheRest() {
        var s = NewState();
        var ok1 = B(1, 600, 660, room: "r1");
        var ok2 = B(1, 600, 660, room: "r2");
        var done = B(1, 700, 760, status: "已通过", room: "r3");
        s.Bookings.AddRange([ok1, ok2, done]);

        var failures = new List<Guid>();
        foreach (var id in new[] { ok1.Id, ok2.Id, done.Id }) {
            try {
                s.ReviewPendingBooking(id, "已通过", Admin, Now);
            } catch (InvalidDataException) {
                failures.Add(id);
            }
        }

        Assert.Equal([done.Id], failures);
        Assert.All(s.Bookings, b => Assert.Equal("已通过", b.Status));
        Assert.Equal(2, s.Notifications.Count(n => n.Recipient == "bob"));
    }

    [Fact]
    public void ConflictingApprovalLeavesBookingUntouched() {
        var s = NewState();
        var approved = B(1, 600, 660, status: "已通过");
        var clash = B(1, 630, 690);
        s.Bookings.AddRange([approved, clash]);

        Assert.Throws<InvalidDataException>(() => s.ReviewPendingBooking(clash.Id, "已通过", Admin, Now));
        Assert.Equal("待审核", s.Bookings[1].Status);
        Assert.Empty(s.Notifications);
    }

    static NotificationItem N(string recipient, Guid target) =>
        new(Guid.NewGuid(), recipient, "booking", "t", "b", "bookings", target.ToString(), 0, Now);

    [Fact]
    public void BookingNotificationsMoveToHistoryWhenHandledOrEnded() {
        var pending = B(1, 600, 660);
        var approved = B(1, 600, 660, status: "已通过");
        var past = B(-1, 600, 660, status: "已通过");
        var bookings = new[] { pending, approved, past }.ToDictionary(b => b.Id);
        var waitlists = new Dictionary<Guid, WaitlistEntry>();

        Assert.False(State.NotificationExpired(N("admin", pending.Id), bookings, waitlists, Now));
        Assert.True(State.NotificationExpired(N("admin", approved.Id), bookings, waitlists, Now));
        Assert.False(State.NotificationExpired(N("bob", approved.Id), bookings, waitlists, Now));
        Assert.True(State.NotificationExpired(N("bob", past.Id), bookings, waitlists, Now));
        Assert.True(State.NotificationExpired(N("bob", Guid.NewGuid()), bookings, waitlists, Now));
    }

    [Fact]
    public void OnlyTeachingBuildingClassroomsAreBookable() {
        var s = new State();
        s.Buildings.AddRange([
            new Building("main", "A座教学楼", "教学", 10, 0, 0),
            new Building("home", "一公寓", "生活", 6, 0, 0),
            new Building("arts", "艺体中心", "文体", 3, 0, 0)
        ]);
        Assert.True(s.IsBookableRoom(new Room("main101", "main", 1, "101-103", 72, "教室", "投影仪、白板")));
        Assert.True(s.IsBookableRoom(new Room("main201", "main", 2, "201", 12, "研讨室", "白板")));
        Assert.False(s.IsBookableRoom(new Room("main1001", "main", 10, "1001", 40, "实验室", "")));
        Assert.False(s.IsBookableRoom(new Room("home101", "home", 1, "101", 20, "房间", "无")));
        Assert.False(s.IsBookableRoom(new Room("arts101", "arts", 1, "101", 48, "多媒体教室", "白板")));
        Assert.True(s.IsTeachingRoom(new Room("arts101", "arts", 1, "101", 48, "多媒体教室", "白板")));
    }
}
