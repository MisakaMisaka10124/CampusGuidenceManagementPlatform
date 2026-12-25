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
        s.Users.Add(new Account("carol", "student", "卡罗尔", "c-code", "", "", "s", "h", 0, 0));
        s.Buildings.Add(new Building("main", "A座教学楼", "教学", 10, 0, 0));
        s.Rooms.AddRange([
            new Room("r1", "main", 1, "101", 60, "教室", "投影"),
            new Room("r2", "main", 1, "102", 60, "教室", "投影"),
            new Room("r3", "main", 1, "103", 60, "教室", "投影"),
            new Room("office", "main", 1, "办公室", 10, "办公室", "无"),
        ]);
        return s;
    }

    static WaitlistEntry W(string owner, int start, int end, int ageMinutes, string room = "r1") =>
        new(Guid.NewGuid(), room, Today.AddDays(1), start, end, "自习", owner, "候补中", Now.AddMinutes(-ageMinutes));

    [Fact]
    public void EndedApprovedBookingNoLongerOccupies() {
        var s = NewState();
        Assert.False(s.IsBookingOccupying(B(0, 480, 540, status: "已通过"), Now));
        Assert.False(s.IsBookingOccupying(B(-1, 600, 660, status: "已通过"), Now));
        Assert.True(s.IsBookingOccupying(B(0, 500, 560, status: "已通过"), Now));
    }

    [Fact]
    public void ApprovalAndPromotionRequireBookableRoom() {
        var s = NewState();
        var b = B(1, 600, 660, room: "office");
        s.Bookings.Add(b);
        Assert.Throws<InvalidDataException>(() => s.ReviewPendingBooking(b.Id, "已通过", Admin, Now));

        var w = W("bob", 600, 660, 5, room: "office");
        s.Waitlists.Add(w);
        s.PromoteWaitlistForRoomDate("office", w.Date, Now);
        Assert.Equal("已失效", s.Waitlists.Single().Status);
    }

    [Fact]
    public void DirectBookingCannotJumpWaitlistQueue() {
        var s = NewState();
        s.Waitlists.Add(W("bob", 600, 660, 5));
        Assert.True(s.HasOtherQueuedWaitlist("r1", Today.AddDays(1), 630, 690, "carol"));
        Assert.False(s.HasOtherQueuedWaitlist("r1", Today.AddDays(1), 630, 690, "bob"));
        Assert.False(s.HasOtherQueuedWaitlist("r1", Today.AddDays(1), 660, 720, "carol"));
        Assert.False(s.HasOtherQueuedWaitlist("r2", Today.AddDays(1), 600, 660, "carol"));
    }

    [Fact]
    public void PendingExpiryNotifiesOwner() {
        var s = NewState();
        s.Bookings.Add(B(-1, 600, 660));
        s.SweepExpiredBookings(Now);
        Assert.Equal("已过期", s.Bookings[0].Status);
        Assert.Contains(s.Notifications, n => n.Recipient == "bob" && n.Title == "预约申请已过期");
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
