using Xunit;

public sealed class CampusCliTests {
    static readonly DateTimeOffset Now = new(2026, 3, 10, 9, 0, 0, TimeSpan.FromHours(8));

    static State Base() {
        var s = new State();
        s.SetMeta("semester.startDate", "2026-03-02");
        s.SetMeta("semester.totalWeeks", "20");
        s.SetMeta("semester.examStartWeek", "17");
        s.Buildings.Add(new Building("b1", "第一教学楼", "教学", 3, 0, 0));
        s.Rooms.AddRange([
            new Room("b1101", "b1", 1, "101", 60, "教室", "投影"),
            new Room("b1102", "b1", 1, "102", 40, "教室", "白板"),
        ]);
        s.Bookings.Add(new Booking(Guid.NewGuid(), "b1101", new DateOnly(2026, 3, 11), 600, 660, "社团例会", "alice", "已通过", Now, ""));
        return s;
    }

    static Account User(string name) => new(name, "student", name, name + "-code", "", "", "s", "h", 0, 0);

    [Theory]
    [InlineData("rooms free; rm -rf /")]
    [InlineData("calendar | cat")]
    [InlineData("help && whoami")]
    [InlineData("room schedule $(id)")]
    [InlineData("room schedule `id`")]
    [InlineData("bookings mine > out.txt")]
    [InlineData("select * from Users")]
    [InlineData("rooms free --date 2026-03-11 --start 10:00 --end 11:00 --sql 1")]
    [InlineData("$ \"\"")]
    [InlineData("\"\" \"\"")]
    public void ShellSyntaxAndUnknownInputAreRejected(string line) {
        Assert.StartsWith("error:", ReadOnlyKnowledgeService.ExecuteCli(Base().ToReadOnlySnapshot(null, Now), line));
    }

    [Fact]
    public void RoomsFreeMatchesRecommendRooms() {
        var snap = Base().ToReadOnlySnapshot(null, Now);
        var outText = ReadOnlyKnowledgeService.ExecuteCli(snap, "$ rooms free --date 2026-03-11 --start 10:00 --end 11:00 --projector");
        var expected = ReadOnlyKnowledgeService.RecommendRooms(snap,
            new RoomRecommendRequest("2026-03-11", 600, 660, 0, true, false, null, null, 10));
        Assert.Empty(expected);
        Assert.Contains("没有符合条件", outText);
        var later = ReadOnlyKnowledgeService.ExecuteCli(snap, "rooms free --date 2026-03-11 --start 14:00 --end 15:00 --projector");
        Assert.Contains("b1101", later);
    }

    [Fact]
    public void RoomsFreeBuildingOptionFilters() {
        var s = Base();
        s.Buildings.Add(new Building("b2", "第二教学楼", "教学", 3, 50, 0));
        s.Rooms.Add(new Room("b2201", "b2", 2, "201", 60, "教室", "投影"));
        var snap = s.ToReadOnlySnapshot(null, Now);
        var outText = ReadOnlyKnowledgeService.ExecuteCli(snap, "rooms free --date 2026-03-11 --start 14:00 --end 15:00 --building b2");
        Assert.Contains("b2201", outText);
        Assert.DoesNotContain("b1101", outText);
        Assert.DoesNotContain("b1102", outText);

        var byName = ReadOnlyKnowledgeService.ExecuteCli(snap, "rooms free --date 2026-03-11 --start 14:00 --end 15:00 --building 第二教学楼");
        Assert.Equal(outText, byName);
        var byShortName = ReadOnlyKnowledgeService.ExecuteCli(snap, "rooms free --date 2026-03-11 --start 14:00 --end 15:00 --building 第二");
        Assert.Equal(outText, byShortName);
        Assert.StartsWith("error:", ReadOnlyKnowledgeService.ExecuteCli(snap, "rooms free --date 2026-03-11 --start 14:00 --end 15:00 --building 第三"));
    }

    [Fact]
    public void RoomNamesWithBracketsAreAccepted() {
        var s = Base();
        s.Rooms.Add(new Room("b1201", "b1", 2, "201 软件开发实验室（二）", 40, "实验室", "计算机"));
        var r = ReadOnlyKnowledgeService.ExecuteCli(s.ToReadOnlySnapshot(null, Now), "room schedule \"软件开发实验室（二）\"");
        Assert.DoesNotContain("error:", r);
        Assert.Contains("b1201", r);
    }

    [Fact]
    public void BookingsAreScopedToCaller() {
        var s = Base();
        Assert.Contains("访客", ReadOnlyKnowledgeService.ExecuteCli(s.ToReadOnlySnapshot(null, Now), "bookings mine"));
        Assert.Contains("没有预约", ReadOnlyKnowledgeService.ExecuteCli(s.ToReadOnlySnapshot(User("bob"), Now), "bookings mine"));
        Assert.Contains("社团例会", ReadOnlyKnowledgeService.ExecuteCli(s.ToReadOnlySnapshot(User("alice"), Now), "bookings mine"));
        // 他人看教室占用时只看到「已预约时段」，看不到用途
        var room = ReadOnlyKnowledgeService.ExecuteCli(s.ToReadOnlySnapshot(User("bob"), Now), "room schedule b1101 --date 2026-03-11");
        Assert.DoesNotContain("社团例会", room);
    }

    [Fact]
    public void GuestCannotQueryTeacherSchedules() {
        Assert.StartsWith("error:", ReadOnlyKnowledgeService.ExecuteCli(Base().ToReadOnlySnapshot(null, Now), "teacher schedule 王"));
    }

    [Fact]
    public void AmbiguousNamesListCandidates() {
        var r = ReadOnlyKnowledgeService.ExecuteCli(Base().ToReadOnlySnapshot(null, Now), "room schedule 10");
        Assert.Contains("匹配到多个", r);
    }

    [Fact]
    public void OutputIsTruncated() {
        var s = Base();
        for (int i = 0; i < 200; i++) s.Rooms.Add(new Room($"x{i}", "b1", 2, $"房间名称很长很长很长{i}", 30, "教室", "投影"));
        var r = ReadOnlyKnowledgeService.ExecuteCli(s.ToReadOnlySnapshot(null, Now), "building info b1");
        Assert.True(r.Length <= ReadOnlyKnowledgeService.CliMaxOutputChars + 20);
    }

    [Fact]
    public void ExtractsOnlyDollarLines() {
        var cmds = ReadOnlyKnowledgeService.ExtractCliCommands("我先查一下\n$ calendar\n`$ bookings mine`\n普通文字 $ 不算");
        Assert.Equal(["calendar", "bookings mine"], cmds);
    }

    [Fact]
    public async Task AgentLoopRunsCommandsThenAnswers() {
        var calls = new List<IReadOnlyList<ReadOnlyKnowledgeService.LlmMessage>>();
        ReadOnlyKnowledgeService.LlmCallOverride = (msgs, _, _) => {
            calls.Add([.. msgs]);
            return Task.FromResult(calls.Count == 1
                ? (true, "$ calendar --date 2026-03-11", "")
                : (true, "3 月 11 日是第 2 周周三。", ""));
        };
        try {
            var r = await ReadOnlyKnowledgeService.QueryAsync(Base().ToReadOnlySnapshot(null, Now), "3月11日是第几周",
                new LlmRuntimeConfig(true, "https://example.invalid/v1/chat/completions", "m", "k"), default);
            Assert.Equal("llm-cli", r.Mode);
            Assert.Equal("3 月 11 日是第 2 周周三。", r.Answer);
            Assert.Contains("$ calendar --date 2026-03-11", r.Citations);
            Assert.Contains("第 2 周", calls[1][^1].Content);
        } finally {
            ReadOnlyKnowledgeService.LlmCallOverride = null;
        }
    }

    [Fact]
    public async Task AgentThatNeverAnswersFallsBackToRuleEngine() {
        ReadOnlyKnowledgeService.LlmCallOverride = (msgs, _, _) =>
            Task.FromResult(msgs[0].Content.Contains("只读命令") ? (true, "$ help", "") : (false, "", "润色失败"));
        try {
            var r = await ReadOnlyKnowledgeService.QueryAsync(Base().ToReadOnlySnapshot(null, Now), "明天有空教室吗",
                new LlmRuntimeConfig(true, "https://example.invalid/v1/chat/completions", "m", "k"), default);
            Assert.Equal("rule-engine", r.Mode);
            Assert.True(r.Degraded);
        } finally {
            ReadOnlyKnowledgeService.LlmCallOverride = null;
        }
    }
}
