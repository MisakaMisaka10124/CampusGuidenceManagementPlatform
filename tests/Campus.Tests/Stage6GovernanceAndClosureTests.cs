using Microsoft.Extensions.Configuration;
using Xunit;

public class Stage6GovernanceAndClosureTests {
    static readonly DateTimeOffset Now = new(2026, 3, 10, 10, 0, 0, TimeSpan.FromHours(8));

    [Fact]
    public void C18_TieredAuditRetentionProtectsSecurityAuditsFromAiQueryFlood() {
        var s = new State();
        // 先写入 10 条高危安全审计
        for (int i = 0; i < 10; i++) {
            s.RecordAudit("admin", "admin", "user.disable", "user", $"u{i}", $"停用账号 u{i}");
        }
        // 再写入大量 AI 查询审计，超出总容量触发分层淘汰
        for (int i = 0; i < State.MaxAuditLogs + 200; i++) {
            s.RecordAudit("guest:1.2.3.4", "guest", "ai.query", "ai", "rooms", $"查询 #{i}");
        }
        // 高危安全审计必须 100% 保留，AI 审计按独立限额截断
        Assert.Equal(10, s.AuditLogs.Count(x => x.Action == "user.disable"));
        Assert.True(s.AuditLogs.Count(x => x.Action == "ai.query") <= State.MaxAiAuditLogs);
    }

    [Fact]
    public async Task C20AndC21_AiAnswerValidationRejectsContradictionsAndLocalOnlyDiscloses() {
        var s = new State();
        s.SetMeta("semester.startDate", "2026-03-02");
        s.Buildings.Add(new Building("main", "A座教学楼", "教学", 10, 0, 0));
        s.Rooms.Add(new Room("main101", "main", 1, "101", 60, "教室", "投影", "exclusive"));
        var snap = s.ToReadOnlySnapshot(null, Now);

        // C20: 规则引擎查到条目但大模型自相矛盾声称“0间空闲”或含危险 SQL 时校验拦截
        var items = new[] { new AiStructuredItem("room", "main101", "A座 101", "60座", "main", "main101", 95, ["空闲"]) };
        Assert.False(ReadOnlyKnowledgeService.ValidateLlmAnswerAgainstFacts("没有找到任何空闲教室", "找到 1 间", items, out var reason1));
        Assert.Contains("矛盾", reason1);
        Assert.False(ReadOnlyKnowledgeService.ValidateLlmAnswerAgainstFacts("DROP TABLE Users;", "找到 1 间", items, out var reason2));
        Assert.Contains("安全", reason2);
        Assert.True(ReadOnlyKnowledgeService.ValidateLlmAnswerAgainstFacts("为您查到 A座 101 教室当前空闲，共 60 座。", "找到 1 间", items, out _));

        // C21: localOnly=true 时即使配置了外部 LLM 也不外发，并带本地披露说明
        var cfg = new LlmRuntimeConfig(true, "https://api.example.com/v1/chat/completions", "gpt-test", "sk-dummy");
        var res = await ReadOnlyKnowledgeService.QueryAsync(snap, "A座今天下午有空教室吗", cfg, default, localOnly: true);
        Assert.Equal("rule-engine", res.AnswerSource);
        Assert.False(res.OutboundLlmUsed);
        Assert.Contains("未向任何外部大模型发送数据", res.OutboundDisclosure);
    }

    [Fact]
    public void C22_GuestReadOnlySnapshotStripsAllTeacherIdentities() {
        var s = new State();
        s.Buildings.Add(new Building("main", "A座教学楼", "教学", 10, 0, 0));
        s.Rooms.Add(new Room("main101", "main", 1, "101", 60, "教室", "投影", "exclusive"));
        s.Classes.Add(new SchoolClass("cs2401", "计科2401", "2024", "计算机学院"));
        s.Users.Add(new Account("t01", "teacher", "张教授", "T001", "", "", "s", "h", 1, 0));
        s.Users.Add(new Account("s01", "student", "王同学", "S001", "cs2401", "", "s", "h", 1, 0));
        s.Courses.Add(new Course("c1", "main101", 1, 480, 575, "数据结构", "cs2401", "t01", "张教授", 1, 16, 0));

        // 访客快照不暴露任何教师清单或课程教师姓名
        var guestSnap = s.ToReadOnlySnapshot(null, Now);
        Assert.Empty(guestSnap.Teachers);
        Assert.All(guestSnap.Courses, c => {
            Assert.Equal("", c.TeacherId);
            Assert.Equal("", c.Teacher);
        });

        // 登录用户快照正常保留教师与课表关联
        var signedSnap = s.ToReadOnlySnapshot(s.FindUser("s01"), Now);
        Assert.Single(signedSnap.Teachers);
        Assert.Equal("张教授", signedSnap.Courses[0].Teacher);
    }

    [Fact]
    public void C19AndC26_OpsConfigVersionIncrementsAndApiKeyMetadataDefaults() {
        var s = new State();
        Assert.Equal(1, s.OpsConfigVersion);
        s.SetMeta("ops.configVersion", "3");
        Assert.Equal(3, s.OpsConfigVersion);

        // C26: ApiKeyCreateInput 默认最小权限为 read:facilities 且默认 90 天有效期
        var defaultReq = new ApiKeyCreateInput("BI同步");
        Assert.Equal("read:facilities", defaultReq.Scope);
        Assert.Equal(90, defaultReq.ExpiresDays);

        // C16: Snapshot 逻辑备份在目录中可正常落盘
        var tmpDir = Path.Combine(Path.GetTempPath(), $"campus-stage6-test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);
        try {
            using var store = new Store(tmpDir, new ConfigurationBuilder().Build());
            var snap = store.CreateSnapshot("manual-test");
            Assert.EndsWith(".db", snap.Name);
            var list = store.ListSnapshots();
            Assert.NotEmpty(list);
            var logical = store.TryExportLogicalBackup("pre-archive");
            Assert.NotNull(logical);
            Assert.True(File.Exists(Path.Combine(tmpDir, "snapshots", logical!)));
        } finally {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }
}
