using Xunit;

public class CampusRoomsTests {
    static readonly DateTimeOffset Now = new(2026, 3, 10, 9, 0, 0, TimeSpan.FromHours(8));

    static (int, int, int) Weeks(int seq) => (1, 18, 0);

    static State LegacyState() {
        var s = new State();
        s.Buildings.AddRange([
            new Building("main", "A座教学楼", "教学", 8, 0, 0),
            new Building("east", "B座教学楼", "教学", 5, 0, 0),
            new Building("west", "C座教学楼", "教学", 5, 0, 0),
            new Building("arts", "艺体中心", "文体", 3, 0, 0)
        ]);
        s.Rooms.AddRange([
            new Room("main101", "main", 1, "101", 36, "多媒体教室", "白板"),
            new Room("east203", "east", 2, "203", 48, "研讨室", "白板"),
            new Room("arts101", "arts", 1, "101", 36, "多媒体教室", "白板")
        ]);
        for (int i = 1; i <= 6; i++) s.Classes.Add(new SchoolClass($"c{i}", $"班级{i}", "2024", "学院"));
        for (int i = 1; i <= 6; i++) s.Users.Add(new Account($"teacher{i:00}", "teacher", $"老师{i}", $"T{i}", "", "", "s", "h", 0, 0));
        s.Courses.Add(new Course("main101-1", "main101", 1, 480, 570, "高等数学", "c1", "teacher01", "老师1", 1, 18, 0));
        s.Courses.Add(new Course("arts101-1", "arts101", 1, 480, 570, "设计基础", "c2", "teacher02", "老师2", 1, 18, 0));
        s.Bookings.Add(new Booking(Guid.NewGuid(), "east203", DateOnly.FromDateTime(Now.DateTime).AddDays(1), 600, 660, "自习", "bob", "已通过", Now, ""));
        return s;
    }

    [Fact]
    public void RetiringBookabilityBlocksOnBookingsAndInvalidatesWaitlists() {
        var s = LegacyState();
        Assert.Throws<InvalidDataException>(() => s.RetireRoomBookability("east203", Now));

        var wid = Guid.NewGuid();
        s.Users.Add(new Account("bob", "student", "Bob", "S1", "c1", "", "s", "h", 0, 0));
        s.Waitlists.Add(new WaitlistEntry(wid, "main101", DateOnly.FromDateTime(Now.DateTime).AddDays(2), 600, 660, "自习", "bob", "候补中", Now));
        s.RetireRoomBookability("main101", Now);
        Assert.Equal("已失效", s.Waitlists.Single(w => w.Id == wid).Status);
        Assert.Contains(s.Notifications, n => n.Recipient == "bob" && n.TargetId == wid.ToString());
    }

    [Fact]
    public void ImportingRoomAsUnbookableRollsBackWhenOccupiedAndRetiresWaitlists() {
        var s = LegacyState();
        var before = s.Rooms.Single(r => r.Id == "east203");
        Assert.Throws<InvalidDataException>(() => s.ImportRoom(before with { Kind = "实验室" }, Now));
        Assert.Equal(before, s.Rooms.Single(r => r.Id == "east203"));
        // 导入前试跑与正式导入同走 ImportRoom：被拦下的行不计为变更，不会白建快照
        bool any = false;
        try { any |= s.ImportRoom(before with { Kind = "实验室" }, Now); } catch (InvalidDataException) { }
        Assert.False(any);

        var wid = Guid.NewGuid();
        s.Users.Add(new Account("bob", "student", "Bob", "S1", "c1", "", "s", "h", 0, 0));
        s.Waitlists.Add(new WaitlistEntry(wid, "main101", DateOnly.FromDateTime(Now.DateTime).AddDays(2), 600, 660, "自习", "bob", "候补中", Now));
        var main = s.Rooms.Single(r => r.Id == "main101");
        Assert.True(s.ImportRoom(main with { Kind = "实验室" }, Now));
        Assert.Equal("实验室", s.Rooms.Single(r => r.Id == "main101").Kind);
        Assert.Equal("已失效", s.Waitlists.Single(w => w.Id == wid).Status);
    }

    [Fact]
    public void RoomTableHasUniqueIdsWithinFloorLimits() {
        var all = CampusRooms.All;
        Assert.Equal(all.Count, all.Select(r => r.Id).Distinct(StringComparer.OrdinalIgnoreCase).Count());
        Assert.All(all, r => Assert.InRange(r.Floor, 1, CampusRooms.Floors[r.Building]));
        Assert.All(all, r => Assert.True(r.Capacity > 0));
    }

    [Fact]
    public void RoomTableMatchesKnownDoors() {
        Room R(string id) => CampusRooms.All.Single(r => r.Id == id);
        Assert.Equal(("101-103", "教室", 72), (R("main101").Name, R("main101").Kind, R("main101").Capacity));
        Assert.Equal("办公室", R("main105").Kind);
        Assert.Equal("心理咨询室", R("main209").Kind);
        Assert.Equal("实验室", R("main505").Kind);
        Assert.Equal("教室", R("main501").Kind);
        Assert.Equal("实验室", R("main1001").Kind);
        Assert.Equal(("自习室", 120), (R("east601").Kind, R("east601").Capacity));
        Assert.Equal(("图书馆", 200), (R("west101").Kind, R("west101").Capacity));
        Assert.Equal(10, CampusRooms.All.Count(r => r.Building == "west" && r.Floor == 2 && r.Kind == "研讨室"));
        Assert.Equal(("自习室", 150), (R("west701").Kind, R("west701").Capacity));
        Assert.Contains(CampusRooms.All, r => r.Id == "west433" && r.Name == "433-435");
    }

    [Fact]
    public void MigrationRunsOnceAndKeepsLaterAdminEdits() {
        var s = LegacyState();
        Assert.True(CampusRooms.ApplyMigration(s, Weeks));

        Assert.DoesNotContain(s.Rooms, r => r.Id == "east203" && r.Kind == "研讨室");
        Assert.Contains(s.Rooms, r => r.Id == "arts101");
        Assert.Contains(s.Courses, c => c.Id == "arts101-1");
        Assert.Empty(s.Bookings);
        Assert.Equal(10, s.Buildings.Single(b => b.Id == "main").Floors);

        s.Rooms.Add(new Room("main9999", "main", 9, "管理员新增", 10, "教室", "白板"));
        Assert.False(CampusRooms.ApplyMigration(s, Weeks));
        Assert.Contains(s.Rooms, r => r.Id == "main9999");
    }

    [Fact]
    public void RegeneratedCoursesPointToClassroomsWithoutDoubleBooking() {
        var s = LegacyState();
        CampusRooms.ApplyMigration(s, Weeks);

        var roomIds = s.Rooms.Select(r => r.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
        Assert.All(s.Courses, c => Assert.Contains(c.Room, roomIds));
        Assert.Contains(s.Courses, c => c.Room.StartsWith("main", StringComparison.Ordinal));
        Assert.All(s.Courses.Where(c => !c.Room.StartsWith("arts", StringComparison.Ordinal)),
            c => Assert.Equal("教室", s.Rooms.Single(r => r.Id == c.Room).Kind));

        foreach (var key in new Func<Course, string>[] { c => c.ClassId, c => c.TeacherId }) {
            foreach (var g in s.Courses.GroupBy(c => (key(c), c.Day))) {
                var list = g.OrderBy(c => c.Start).ToList();
                for (int i = 1; i < list.Count; i++) Assert.True(list[i].Start >= list[i - 1].End, $"{g.Key} 时段重叠");
            }
        }
    }

    [Fact]
    public void NonBookableRoomIsRejectedAfterMigration() {
        var s = LegacyState();
        CampusRooms.ApplyMigration(s, Weeks);
        Assert.False(s.IsBookableRoom(s.Rooms.Single(r => r.Id == "main1001")));
        Assert.False(s.IsBookableRoom(s.Rooms.Single(r => r.Id == "arts101")));
        Assert.False(s.IsBookableRoom(s.Rooms.Single(r => r.Id == "east104")));
        Assert.False(s.IsBookableRoom(s.Rooms.Single(r => r.Id == "east105")));
        Assert.True(s.IsBookableRoom(s.Rooms.Single(r => r.Id == "west101")));
        Assert.True(s.IsBookableRoom(s.Rooms.Single(r => r.Id == "west201")));
        Assert.True(s.IsBookableRoom(s.Rooms.Single(r => r.Id == "east601")));
        Assert.True(s.IsBookableRoom(s.Rooms.Single(r => r.Id == "east301")));
    }

    [Fact]
    public void NotebookLabsAreClassroomsButNamedLabsAreNot() {
        var notebook = CampusRooms.All.Where(r => r.Name.Contains("笔记本实验室")).ToList();
        Assert.Equal(10, notebook.Count);
        Assert.All(notebook, r => Assert.Equal("教室", r.Kind));
        Assert.Equal("实验室", CampusRooms.Classify("大数据可视化实验室"));
        Assert.Equal("设备间", CampusRooms.Classify("消防控制室"));
    }

    [Fact]
    public void NotebookLabsMigrationRunsOnceAndKeepsBookings() {
        var s = LegacyState();
        CampusRooms.ApplyMigration(s, Weeks);
        int i = s.Rooms.FindIndex(r => r.Id == "east301");
        s.Rooms[i] = s.Rooms[i] with { Kind = "实验室", Equipment = "实验设备" };
        s.Rooms.Add(new Room("east9001", "east", 9, "9001 软件开发实验室", 40, "实验室", "实验设备"));
        int coursesBefore = s.Courses.Count;

        Assert.True(CampusRooms.ApplyNotebookLabsMigration(s));
        Assert.Equal("教室", s.Rooms.Single(r => r.Id == "east301").Kind);
        Assert.Equal("实验室", s.Rooms.Single(r => r.Id == "east9001").Kind);
        Assert.Equal(coursesBefore, s.Courses.Count);

        s.Rooms[i] = s.Rooms[i] with { Kind = "实验室" };
        Assert.False(CampusRooms.ApplyNotebookLabsMigration(s));
        Assert.Equal("实验室", s.Rooms.Single(r => r.Id == "east301").Kind);
    }
}
