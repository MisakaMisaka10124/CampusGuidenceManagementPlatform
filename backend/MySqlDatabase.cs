using System.Data;
using MySqlConnector;

// Compile-time MySQL backend (enabled when DatabaseProvider=MySql in backend/database.props).
// Uses MySqlDataSource connection pooling per transaction so idle connections never drop with 500.
sealed class MySqlDatabase : ICampusDatabase {
    readonly MySqlDataSource dataSource;
    // 实例级的当前连接/事务：所有调用都经 Store.gate 串行进入，不能在锁外并发使用本类
    MySqlConnection? activeConn;
    MySqlTransaction? activeTx;

    public MySqlDatabase(string connectionString) {
        if (string.IsNullOrWhiteSpace(connectionString))
            throw new InvalidOperationException("未配置 MySQL 连接字符串（请通过环境变量 CAMPUS_MYSQL_CONNECTION 注入）");
        EnsureDatabaseExists(connectionString);
        dataSource = new MySqlDataSourceBuilder(connectionString).Build();
    }

    /// First start against a fresh MySQL server: create the database named in the connection
    /// string (utf8mb4) so nobody has to run CREATE DATABASE by hand. Tables follow in EnsureSchema.
    static void EnsureDatabaseExists(string connectionString) {
        var csb = new MySqlConnectionStringBuilder(connectionString);
        var dbName = csb.Database;
        if (string.IsNullOrWhiteSpace(dbName)) {
            throw new InvalidOperationException("CAMPUS_MYSQL_CONNECTION 中缺少 Database=库名");
        }
        try {
            using var probe = new MySqlConnection(connectionString);
            probe.Open();
            return;
        } catch (MySqlException ex) when (ex.ErrorCode == MySqlErrorCode.UnknownDatabase) {
            // fall through and create it
        }
        csb.Database = "";
        using var conn = new MySqlConnection(csb.ConnectionString);
        conn.Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = $"CREATE DATABASE IF NOT EXISTS `{dbName.Replace("`", "``")}` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci";
        cmd.ExecuteNonQuery();
        Console.WriteLine($"[数据库] MySQL 库「{dbName}」不存在，已自动创建（utf8mb4）");
    }

    public void Dispose() {
        activeTx?.Dispose();
        activeConn?.Dispose();
        dataSource.Dispose();
    }

    bool HasColumn(string table, string column) {
        using var cmd = RequireConnection().CreateCommand();
        cmd.Transaction = activeTx;
        cmd.CommandText = "SELECT COUNT(*) FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = @t AND COLUMN_NAME = @c";
        cmd.Parameters.AddWithValue("@t", table);
        cmd.Parameters.AddWithValue("@c", column);
        return Convert.ToInt32(cmd.ExecuteScalar()) > 0;
    }

    void DedupeUserCodes() {
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var dups = new List<(string Name, string Code)>();
        using (var cmd = RequireConnection().CreateCommand()) {
            cmd.Transaction = activeTx;
            cmd.CommandText = "SELECT Name, Code FROM Users ORDER BY Name";
            using var reader = cmd.ExecuteReader();
            while (reader.Read()) {
                var code = (reader.GetString(1) ?? "").Trim();
                if (code.Length > 0 && !seen.Add(code)) dups.Add((reader.GetString(0), code));
            }
        }
        foreach (var (name, code) in dups) Execute("UPDATE Users SET Code=@p0 WHERE Name=@p1", $"{code}_{name}", name);
    }

    bool HasIndex(string table, string index) {
        using var cmd = RequireConnection().CreateCommand();
        cmd.Transaction = activeTx;
        cmd.CommandText = "SELECT COUNT(*) FROM INFORMATION_SCHEMA.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = @t AND INDEX_NAME = @i";
        cmd.Parameters.AddWithValue("@t", table);
        cmd.Parameters.AddWithValue("@i", index);
        return Convert.ToInt32(cmd.ExecuteScalar()) > 0;
    }

    static readonly string[] OrderedTables = [
        "Departments", "Users", "AccountDepartments", "PermissionGrants", "PendingAdminActions",
        "StudentRosters", "RegistrationReviews", "CredentialIssues", "UserSessions", "ProfileChangeRequests",
        "Buildings", "Rooms", "Classes", "Courses", "Bookings", "BookingEvents", "BookingTemplates",
        "Repairs", "RepairEvents", "RepairMessages", "RepairFollowers", "RepairPhotos",
        "Announcements", "AnnouncementAudiences", "AnnouncementReads",
        "EvacuationPlans", "CalendarEvents", "Waitlists", "Notifications", "NotificationPreferences",
        "AuditLogs", "SemesterArchives", "ApiKeys", "Meta"
    ];

    MySqlConnection RequireConnection() =>
        activeConn ?? throw new InvalidOperationException("数据库操作必须在事务内执行");

    public void EnsureSchema() {
        Transaction(true, () => {
            Execute("""
                CREATE TABLE IF NOT EXISTS Departments (
                    Id VARCHAR(64) PRIMARY KEY,
                    Code VARCHAR(64) NOT NULL,
                    Name VARCHAR(300) NOT NULL,
                    Active INT NOT NULL DEFAULT 1,
                    SortOrder INT NOT NULL DEFAULT 100,
                    UNIQUE KEY UQ_Departments_Code (Code)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS AccountDepartments (
                    Id VARCHAR(140) PRIMARY KEY,
                    AccountId VARCHAR(64) NOT NULL,
                    DepartmentId VARCHAR(64) NOT NULL,
                    KEY IDX_AccountDepartments_Account (AccountId)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS PermissionGrants (
                    Id VARCHAR(160) PRIMARY KEY,
                    AccountId VARCHAR(64) NOT NULL,
                    Permission VARCHAR(64) NOT NULL,
                    ScopeType VARCHAR(32) NOT NULL DEFAULT 'global',
                    ScopeId VARCHAR(64) NOT NULL DEFAULT '',
                    ExpiresAt VARCHAR(64) NOT NULL DEFAULT '',
                    Deny INT NOT NULL DEFAULT 0,
                    Source VARCHAR(32) NOT NULL DEFAULT 'preset',
                    GrantedBy VARCHAR(64) NOT NULL DEFAULT 'system',
                    Reason VARCHAR(300) NOT NULL DEFAULT '',
                    Created VARCHAR(64) NOT NULL,
                    KEY IDX_PermissionGrants_Account (AccountId, Permission)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS PendingAdminActions (
                    Id VARCHAR(64) PRIMARY KEY,
                    ActionKind VARCHAR(64) NOT NULL,
                    TargetId VARCHAR(128) NOT NULL,
                    PayloadJson MEDIUMTEXT,
                    Summary VARCHAR(500) NOT NULL,
                    RequestedBy VARCHAR(64) NOT NULL,
                    Created VARCHAR(64) NOT NULL,
                    ExpiresAt VARCHAR(64) NOT NULL,
                    Status VARCHAR(32) NOT NULL DEFAULT 'pending',
                    ConfirmedBy VARCHAR(64) NOT NULL DEFAULT '',
                    ResolvedAt VARCHAR(64) NOT NULL DEFAULT ''
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS StudentRosters (
                    Code VARCHAR(64) PRIMARY KEY,
                    RealName VARCHAR(300) NOT NULL,
                    ClassId VARCHAR(64) NOT NULL,
                    ImportedBy VARCHAR(64) NOT NULL,
                    Created VARCHAR(64) NOT NULL
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS RegistrationReviews (
                    AccountId VARCHAR(64) PRIMARY KEY,
                    DeclaredCode VARCHAR(64) NOT NULL,
                    DeclaredClassId VARCHAR(64) NOT NULL,
                    RegisterSource VARCHAR(32) NOT NULL DEFAULT 'self',
                    IsDispute INT NOT NULL DEFAULT 0,
                    DisputedAccountId VARCHAR(64) NOT NULL DEFAULT '',
                    Status VARCHAR(32) NOT NULL DEFAULT 'pending',
                    ReviewedBy VARCHAR(64) NOT NULL DEFAULT '',
                    ReviewedAt VARCHAR(64) NOT NULL DEFAULT '',
                    ReviewReason VARCHAR(300) NOT NULL DEFAULT '',
                    Created VARCHAR(64) NOT NULL
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS CredentialIssues (
                    Id VARCHAR(64) PRIMARY KEY,
                    AccountId VARCHAR(64) NOT NULL,
                    Kind VARCHAR(32) NOT NULL,
                    IssuedBy VARCHAR(64) NOT NULL,
                    IssuedAt VARCHAR(64) NOT NULL,
                    ExpiresAt VARCHAR(64) NOT NULL,
                    ExportedAt VARCHAR(64) NOT NULL DEFAULT '',
                    ActivatedAt VARCHAR(64) NOT NULL DEFAULT '',
                    RevokedAt VARCHAR(64) NOT NULL DEFAULT '',
                    VerificationMethod VARCHAR(100) NOT NULL DEFAULT '',
                    Reason VARCHAR(300) NOT NULL DEFAULT '',
                    KEY IDX_CredentialIssues_Account (AccountId)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS UserSessions (
                    Id VARCHAR(64) PRIMARY KEY,
                    AccountId VARCHAR(64) NOT NULL,
                    DeviceLabel VARCHAR(200) NOT NULL,
                    IpAddress VARCHAR(64) NOT NULL,
                    CreatedAt VARCHAR(64) NOT NULL,
                    LastSeenAt VARCHAR(64) NOT NULL,
                    ExpiresAt VARCHAR(64) NOT NULL,
                    RevokedAt VARCHAR(64) NOT NULL DEFAULT '',
                    KEY IDX_UserSessions_Account (AccountId)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS ProfileChangeRequests (
                    Id VARCHAR(64) PRIMARY KEY,
                    AccountId VARCHAR(64) NOT NULL,
                    RequestedRealName VARCHAR(300) NOT NULL,
                    Reason VARCHAR(300) NOT NULL DEFAULT '',
                    Status VARCHAR(32) NOT NULL DEFAULT 'pending',
                    ReviewedBy VARCHAR(64) NOT NULL DEFAULT '',
                    ReviewedAt VARCHAR(64) NOT NULL DEFAULT '',
                    ReviewNote VARCHAR(300) NOT NULL DEFAULT '',
                    Created VARCHAR(64) NOT NULL,
                    KEY IDX_ProfileChangeRequests_Account (AccountId)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS Users (
                    Name VARCHAR(64) PRIMARY KEY,
                    Role VARCHAR(32) NOT NULL,
                    RealName VARCHAR(300) NOT NULL,
                    Code VARCHAR(64) NOT NULL,
                    ClassId VARCHAR(64) NOT NULL,
                    Phone VARCHAR(32) NOT NULL DEFAULT '',
                    Salt VARCHAR(128) NOT NULL,
                    Hash VARCHAR(128) NOT NULL,
                    SessionVersion INT NOT NULL DEFAULT 1,
                    MustChangePassword INT NOT NULL DEFAULT 0,
                    Permissions VARCHAR(500) NOT NULL DEFAULT '',
                    Status VARCHAR(32) NOT NULL DEFAULT 'active',
                    DisableReason VARCHAR(300) NOT NULL DEFAULT '',
                    DisabledAt VARCHAR(64) NOT NULL DEFAULT '',
                    CodeKey VARCHAR(64) GENERATED ALWAYS AS (NULLIF(Code, '')) VIRTUAL,
                    UNIQUE KEY UQ_Users_CodeKey (CodeKey)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            // 与 SQLite 的部分唯一索引一致：空学号/工号不参与唯一约束
            if (!HasColumn("Users", "CodeKey")) {
                Execute("ALTER TABLE Users ADD COLUMN CodeKey VARCHAR(64) GENERATED ALWAYS AS (NULLIF(Code, '')) VIRTUAL");
            }
            if (HasIndex("Users", "UQ_Users_Code")) Execute("ALTER TABLE Users DROP INDEX UQ_Users_Code");
            if (!HasIndex("Users", "UQ_Users_CodeKey")) {
                // 与 SQLite 一致：旧库里重复的学号先改名去重，否则加唯一键会直接让启动失败
                DedupeUserCodes();
                Execute("ALTER TABLE Users ADD UNIQUE KEY UQ_Users_CodeKey (CodeKey)");
            }
            if (!HasColumn("Users", "Phone")) Execute("ALTER TABLE Users ADD COLUMN Phone VARCHAR(32) NOT NULL DEFAULT ''");
            if (!HasColumn("Users", "SessionVersion")) Execute("ALTER TABLE Users ADD COLUMN SessionVersion INT NOT NULL DEFAULT 1");
            if (!HasColumn("Users", "MustChangePassword")) Execute("ALTER TABLE Users ADD COLUMN MustChangePassword INT NOT NULL DEFAULT 0");
            if (!HasColumn("Users", "Permissions")) Execute("ALTER TABLE Users ADD COLUMN Permissions VARCHAR(500) NOT NULL DEFAULT ''");
            if (!HasColumn("Users", "Status")) Execute("ALTER TABLE Users ADD COLUMN Status VARCHAR(32) NOT NULL DEFAULT 'active'");
            if (!HasColumn("Users", "DisableReason")) Execute("ALTER TABLE Users ADD COLUMN DisableReason VARCHAR(300) NOT NULL DEFAULT ''");
            if (!HasColumn("Users", "DisabledAt")) Execute("ALTER TABLE Users ADD COLUMN DisabledAt VARCHAR(64) NOT NULL DEFAULT ''");

            Execute("""
                CREATE TABLE IF NOT EXISTS Buildings (
                    Id VARCHAR(64) PRIMARY KEY,
                    Name VARCHAR(300) NOT NULL,
                    Kind VARCHAR(300) NOT NULL,
                    Floors INT NOT NULL,
                    X DOUBLE NOT NULL,
                    Z DOUBLE NOT NULL
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS Rooms (
                    Id VARCHAR(64) PRIMARY KEY,
                    Building VARCHAR(64) NOT NULL,
                    Floor INT NOT NULL,
                    Name VARCHAR(300) NOT NULL,
                    Capacity INT NOT NULL,
                    Kind VARCHAR(300) NOT NULL,
                    Equipment VARCHAR(300) NOT NULL,
                    BookingMode VARCHAR(32) NOT NULL DEFAULT '',
                    UNIQUE KEY UQ_Building_Room (Building, Name),
                    CONSTRAINT FK_Rooms_Buildings FOREIGN KEY (Building) REFERENCES Buildings(Id)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            if (!HasColumn("Rooms", "BookingMode")) Execute("ALTER TABLE Rooms ADD COLUMN BookingMode VARCHAR(32) NOT NULL DEFAULT ''");
            Execute("""
                CREATE TABLE IF NOT EXISTS Classes (
                    Id VARCHAR(64) PRIMARY KEY,
                    Name VARCHAR(300) NOT NULL,
                    Grade VARCHAR(300) NOT NULL,
                    Department VARCHAR(300) NOT NULL,
                    DepartmentId VARCHAR(64) NOT NULL DEFAULT '',
                    HeadTeacherId VARCHAR(64) NOT NULL DEFAULT '',
                    Active INT NOT NULL DEFAULT 1
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            if (!HasColumn("Classes", "DepartmentId")) Execute("ALTER TABLE Classes ADD COLUMN DepartmentId VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Classes", "HeadTeacherId")) Execute("ALTER TABLE Classes ADD COLUMN HeadTeacherId VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Classes", "Active")) Execute("ALTER TABLE Classes ADD COLUMN Active INT NOT NULL DEFAULT 1");
            Execute("""
                CREATE TABLE IF NOT EXISTS Courses (
                    Id VARCHAR(64) PRIMARY KEY,
                    Room VARCHAR(64) NOT NULL,
                    Day INT NOT NULL,
                    Start INT NOT NULL,
                    End INT NOT NULL,
                    Name VARCHAR(300) NOT NULL,
                    ClassId VARCHAR(64) NOT NULL,
                    TeacherId VARCHAR(64) NOT NULL DEFAULT '',
                    Teacher VARCHAR(300) NOT NULL,
                    StartWeek INT NOT NULL DEFAULT 1,
                    EndWeek INT NOT NULL DEFAULT 18,
                    WeekType INT NOT NULL DEFAULT 0,
                    KEY IDX_CourseSlots (Room, Day, Start, End),
                    CONSTRAINT FK_Courses_Rooms FOREIGN KEY (Room) REFERENCES Rooms(Id)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            if (!HasColumn("Courses", "TeacherId")) Execute("ALTER TABLE Courses ADD COLUMN TeacherId VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Courses", "StartWeek")) Execute("ALTER TABLE Courses ADD COLUMN StartWeek INT NOT NULL DEFAULT 1");
            if (!HasColumn("Courses", "EndWeek")) Execute("ALTER TABLE Courses ADD COLUMN EndWeek INT NOT NULL DEFAULT 18");
            if (!HasColumn("Courses", "WeekType")) Execute("ALTER TABLE Courses ADD COLUMN WeekType INT NOT NULL DEFAULT 0");

            Execute("""
                CREATE TABLE IF NOT EXISTS Bookings (
                    Id VARCHAR(64) PRIMARY KEY,
                    Room VARCHAR(64) NOT NULL,
                    Date VARCHAR(16) NOT NULL,
                    Start INT NOT NULL,
                    End INT NOT NULL,
                    Purpose VARCHAR(300) NOT NULL,
                    Owner VARCHAR(64) NOT NULL,
                    Status VARCHAR(32) NOT NULL,
                    Created VARCHAR(64) NOT NULL DEFAULT '2026-01-01T00:00:00+08:00',
                    SeriesId VARCHAR(64) NOT NULL DEFAULT '',
                    AttendeeCount INT NOT NULL DEFAULT 1,
                    ReviewReason VARCHAR(300) NOT NULL DEFAULT '',
                    ReviewedBy VARCHAR(64) NOT NULL DEFAULT '',
                    ReviewedAt VARCHAR(64) NOT NULL DEFAULT '',
                    CheckedInAt VARCHAR(64) NOT NULL DEFAULT '',
                    KEY IDX_BookingSlots (Room, Date, Start, End),
                    KEY IDX_Bookings_Series (SeriesId),
                    CONSTRAINT FK_Bookings_Rooms FOREIGN KEY (Room) REFERENCES Rooms(Id),
                    CONSTRAINT FK_Bookings_Users FOREIGN KEY (Owner) REFERENCES Users(Name)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            if (!HasColumn("Bookings", "Created")) Execute("ALTER TABLE Bookings ADD COLUMN Created VARCHAR(64) NOT NULL DEFAULT '2026-01-01T00:00:00+08:00'");
            if (!HasColumn("Bookings", "SeriesId")) Execute("ALTER TABLE Bookings ADD COLUMN SeriesId VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Bookings", "AttendeeCount")) Execute("ALTER TABLE Bookings ADD COLUMN AttendeeCount INT NOT NULL DEFAULT 1");
            if (!HasColumn("Bookings", "ReviewReason")) Execute("ALTER TABLE Bookings ADD COLUMN ReviewReason VARCHAR(300) NOT NULL DEFAULT ''");
            if (!HasColumn("Bookings", "ReviewedBy")) Execute("ALTER TABLE Bookings ADD COLUMN ReviewedBy VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Bookings", "ReviewedAt")) Execute("ALTER TABLE Bookings ADD COLUMN ReviewedAt VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Bookings", "CheckedInAt")) Execute("ALTER TABLE Bookings ADD COLUMN CheckedInAt VARCHAR(64) NOT NULL DEFAULT ''");

            Execute("""
                CREATE TABLE IF NOT EXISTS Repairs (
                    Id VARCHAR(64) PRIMARY KEY,
                    Building VARCHAR(64) NOT NULL,
                    Room VARCHAR(64) NOT NULL,
                    Note VARCHAR(300) NOT NULL,
                    Owner VARCHAR(64) NOT NULL,
                    Created VARCHAR(64) NOT NULL,
                    Status VARCHAR(32) NOT NULL,
                    ExpectedEnd VARCHAR(64) NOT NULL DEFAULT '',
                    Category VARCHAR(64) NOT NULL DEFAULT '其他',
                    Urgency VARCHAR(32) NOT NULL DEFAULT '一般',
                    PhotoData MEDIUMTEXT,
                    Rating INT NOT NULL DEFAULT 0,
                    Feedback VARCHAR(500) NOT NULL DEFAULT '',
                    AssigneeId VARCHAR(64) NOT NULL DEFAULT '',
                    AcceptedAt VARCHAR(64) NOT NULL DEFAULT '',
                    StartedAt VARCHAR(64) NOT NULL DEFAULT '',
                    CompletedAt VARCHAR(64) NOT NULL DEFAULT '',
                    ConfirmedAt VARCHAR(64) NOT NULL DEFAULT '',
                    ConfirmedBy VARCHAR(64) NOT NULL DEFAULT '',
                    ImpactScope VARCHAR(32) NOT NULL DEFAULT 'room',
                    StatusReason VARCHAR(300) NOT NULL DEFAULT '',
                    RatingSource VARCHAR(32) NOT NULL DEFAULT '',
                    RatingReply VARCHAR(500) NOT NULL DEFAULT '',
                    RatingReplyBy VARCHAR(64) NOT NULL DEFAULT '',
                    RatingReplyAt VARCHAR(64) NOT NULL DEFAULT '',
                    Version INT NOT NULL DEFAULT 1,
                    CONSTRAINT FK_Repairs_Buildings FOREIGN KEY (Building) REFERENCES Buildings(Id),
                    CONSTRAINT FK_Repairs_Users FOREIGN KEY (Owner) REFERENCES Users(Name)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            if (!HasColumn("Repairs", "ExpectedEnd")) Execute("ALTER TABLE Repairs ADD COLUMN ExpectedEnd VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "Category")) Execute("ALTER TABLE Repairs ADD COLUMN Category VARCHAR(64) NOT NULL DEFAULT '其他'");
            if (!HasColumn("Repairs", "Urgency")) Execute("ALTER TABLE Repairs ADD COLUMN Urgency VARCHAR(32) NOT NULL DEFAULT '一般'");
            if (!HasColumn("Repairs", "PhotoData")) Execute("ALTER TABLE Repairs ADD COLUMN PhotoData MEDIUMTEXT");
            if (!HasColumn("Repairs", "Rating")) Execute("ALTER TABLE Repairs ADD COLUMN Rating INT NOT NULL DEFAULT 0");
            if (!HasColumn("Repairs", "Feedback")) Execute("ALTER TABLE Repairs ADD COLUMN Feedback VARCHAR(500) NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "AssigneeId")) Execute("ALTER TABLE Repairs ADD COLUMN AssigneeId VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "AcceptedAt")) Execute("ALTER TABLE Repairs ADD COLUMN AcceptedAt VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "StartedAt")) Execute("ALTER TABLE Repairs ADD COLUMN StartedAt VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "CompletedAt")) Execute("ALTER TABLE Repairs ADD COLUMN CompletedAt VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "ConfirmedAt")) Execute("ALTER TABLE Repairs ADD COLUMN ConfirmedAt VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "ConfirmedBy")) Execute("ALTER TABLE Repairs ADD COLUMN ConfirmedBy VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "ImpactScope")) Execute("ALTER TABLE Repairs ADD COLUMN ImpactScope VARCHAR(32) NOT NULL DEFAULT 'room'");
            if (!HasColumn("Repairs", "StatusReason")) Execute("ALTER TABLE Repairs ADD COLUMN StatusReason VARCHAR(300) NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "RatingSource")) Execute("ALTER TABLE Repairs ADD COLUMN RatingSource VARCHAR(32) NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "RatingReply")) Execute("ALTER TABLE Repairs ADD COLUMN RatingReply VARCHAR(500) NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "RatingReplyBy")) Execute("ALTER TABLE Repairs ADD COLUMN RatingReplyBy VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "RatingReplyAt")) Execute("ALTER TABLE Repairs ADD COLUMN RatingReplyAt VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "Version")) Execute("ALTER TABLE Repairs ADD COLUMN Version INT NOT NULL DEFAULT 1");

            Execute("""
                CREATE TABLE IF NOT EXISTS RepairEvents (
                    Id VARCHAR(64) PRIMARY KEY,
                    RepairId VARCHAR(64) NOT NULL,
                    EventType VARCHAR(64) NOT NULL,
                    FromStatus VARCHAR(32) NOT NULL DEFAULT '',
                    ToStatus VARCHAR(32) NOT NULL DEFAULT '',
                    Actor VARCHAR(64) NOT NULL,
                    ActorRole VARCHAR(32) NOT NULL DEFAULT '',
                    Note VARCHAR(500) NOT NULL DEFAULT '',
                    Created VARCHAR(64) NOT NULL,
                    KEY IDX_RepairEvents_Repair (RepairId, Created)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS RepairMessages (
                    Id VARCHAR(64) PRIMARY KEY,
                    RepairId VARCHAR(64) NOT NULL,
                    Author VARCHAR(64) NOT NULL,
                    AuthorRole VARCHAR(32) NOT NULL DEFAULT '',
                    Body VARCHAR(500) NOT NULL,
                    Created VARCHAR(64) NOT NULL,
                    KEY IDX_RepairMessages_Repair (RepairId, Created)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS RepairFollowers (
                    Id VARCHAR(64) PRIMARY KEY,
                    RepairId VARCHAR(64) NOT NULL,
                    AccountId VARCHAR(64) NOT NULL,
                    Created VARCHAR(64) NOT NULL,
                    KEY IDX_RepairFollowers_Repair (RepairId)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS RepairPhotos (
                    Id VARCHAR(64) PRIMARY KEY,
                    RepairId VARCHAR(64) NOT NULL,
                    Kind VARCHAR(32) NOT NULL DEFAULT 'after',
                    Uploader VARCHAR(64) NOT NULL,
                    PhotoData MEDIUMTEXT NOT NULL,
                    Created VARCHAR(64) NOT NULL,
                    KEY IDX_RepairPhotos_Repair (RepairId)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);

            Execute("""
                CREATE TABLE IF NOT EXISTS Announcements (
                    Id VARCHAR(64) PRIMARY KEY,
                    Title VARCHAR(300) NOT NULL,
                    Body TEXT NOT NULL,
                    Author VARCHAR(64) NOT NULL,
                    Created VARCHAR(64) NOT NULL,
                    Pinned INT NOT NULL DEFAULT 0,
                    AuthorId VARCHAR(64) NOT NULL DEFAULT '',
                    TargetScope VARCHAR(32) NOT NULL DEFAULT 'all',
                    TargetValue VARCHAR(128) NOT NULL DEFAULT '',
                    PublishAt VARCHAR(64) NOT NULL DEFAULT '',
                    ExpiresAt VARCHAR(64) NOT NULL DEFAULT '',
                    TargetsJson MEDIUMTEXT,
                    Status VARCHAR(32) NOT NULL DEFAULT 'published',
                    AudienceCount INT NOT NULL DEFAULT 0,
                    NotifiedAt VARCHAR(64) NOT NULL DEFAULT '',
                    PinScope VARCHAR(64) NOT NULL DEFAULT 'global',
                    PinExpiresAt VARCHAR(64) NOT NULL DEFAULT '',
                    RequireConfirm INT NOT NULL DEFAULT 0,
                    Version INT NOT NULL DEFAULT 1
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            if (!HasColumn("Announcements", "Pinned")) Execute("ALTER TABLE Announcements ADD COLUMN Pinned INT NOT NULL DEFAULT 0");
            if (!HasColumn("Announcements", "AuthorId")) Execute("ALTER TABLE Announcements ADD COLUMN AuthorId VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Announcements", "TargetScope")) Execute("ALTER TABLE Announcements ADD COLUMN TargetScope VARCHAR(32) NOT NULL DEFAULT 'all'");
            if (!HasColumn("Announcements", "TargetValue")) Execute("ALTER TABLE Announcements ADD COLUMN TargetValue VARCHAR(128) NOT NULL DEFAULT ''");
            if (!HasColumn("Announcements", "PublishAt")) Execute("ALTER TABLE Announcements ADD COLUMN PublishAt VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Announcements", "ExpiresAt")) Execute("ALTER TABLE Announcements ADD COLUMN ExpiresAt VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Announcements", "TargetsJson")) Execute("ALTER TABLE Announcements ADD COLUMN TargetsJson MEDIUMTEXT");
            if (!HasColumn("Announcements", "Status")) Execute("ALTER TABLE Announcements ADD COLUMN Status VARCHAR(32) NOT NULL DEFAULT 'published'");
            if (!HasColumn("Announcements", "AudienceCount")) Execute("ALTER TABLE Announcements ADD COLUMN AudienceCount INT NOT NULL DEFAULT 0");
            if (!HasColumn("Announcements", "NotifiedAt")) Execute("ALTER TABLE Announcements ADD COLUMN NotifiedAt VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Announcements", "PinScope")) Execute("ALTER TABLE Announcements ADD COLUMN PinScope VARCHAR(64) NOT NULL DEFAULT 'global'");
            if (!HasColumn("Announcements", "PinExpiresAt")) Execute("ALTER TABLE Announcements ADD COLUMN PinExpiresAt VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Announcements", "RequireConfirm")) Execute("ALTER TABLE Announcements ADD COLUMN RequireConfirm INT NOT NULL DEFAULT 0");
            if (!HasColumn("Announcements", "Version")) Execute("ALTER TABLE Announcements ADD COLUMN Version INT NOT NULL DEFAULT 1");

            Execute("""
                CREATE TABLE IF NOT EXISTS AnnouncementAudiences (
                    Id VARCHAR(140) PRIMARY KEY,
                    AnnouncementId VARCHAR(64) NOT NULL,
                    AccountId VARCHAR(64) NOT NULL,
                    Created VARCHAR(64) NOT NULL,
                    KEY IDX_AnnouncementAudiences_Ann (AnnouncementId)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS AnnouncementReads (
                    Id VARCHAR(140) PRIMARY KEY,
                    AnnouncementId VARCHAR(64) NOT NULL,
                    AccountId VARCHAR(64) NOT NULL,
                    ReadAt VARCHAR(64) NOT NULL,
                    ConfirmedAt VARCHAR(64) NOT NULL DEFAULT '',
                    KEY IDX_AnnouncementReads_Ann (AnnouncementId)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);

            Execute("""
                CREATE TABLE IF NOT EXISTS EvacuationPlans (
                    Id VARCHAR(64) PRIMARY KEY,
                    Name VARCHAR(128) NOT NULL,
                    IncidentType VARCHAR(64) NOT NULL,
                    BuildingId VARCHAR(64) NOT NULL,
                    AssemblyPoint VARCHAR(64) NOT NULL,
                    BlockRadius DOUBLE NOT NULL,
                    Note VARCHAR(500) NOT NULL DEFAULT '',
                    CreatedBy VARCHAR(64) NOT NULL,
                    Created VARCHAR(64) NOT NULL
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS CalendarEvents (
                    Id VARCHAR(64) PRIMARY KEY,
                    Title VARCHAR(300) NOT NULL,
                    StartDate VARCHAR(16) NOT NULL,
                    EndDate VARCHAR(16) NOT NULL,
                    Kind VARCHAR(32) NOT NULL
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS Waitlists (
                    Id VARCHAR(64) PRIMARY KEY,
                    Room VARCHAR(64) NOT NULL,
                    Date VARCHAR(16) NOT NULL,
                    Start INT NOT NULL,
                    End INT NOT NULL,
                    Purpose VARCHAR(300) NOT NULL,
                    Owner VARCHAR(64) NOT NULL,
                    Status VARCHAR(32) NOT NULL,
                    Created VARCHAR(64) NOT NULL,
                    AttendeeCount INT NOT NULL DEFAULT 1,
                    OfferedUntil VARCHAR(64) NOT NULL DEFAULT '',
                    SkipReason VARCHAR(300) NOT NULL DEFAULT '',
                    CONSTRAINT FK_Waitlists_Rooms FOREIGN KEY (Room) REFERENCES Rooms(Id),
                    CONSTRAINT FK_Waitlists_Users FOREIGN KEY (Owner) REFERENCES Users(Name)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            if (!HasColumn("Waitlists", "AttendeeCount")) Execute("ALTER TABLE Waitlists ADD COLUMN AttendeeCount INT NOT NULL DEFAULT 1");
            if (!HasColumn("Waitlists", "OfferedUntil")) Execute("ALTER TABLE Waitlists ADD COLUMN OfferedUntil VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Waitlists", "SkipReason")) Execute("ALTER TABLE Waitlists ADD COLUMN SkipReason VARCHAR(300) NOT NULL DEFAULT ''");
            Execute("""
                CREATE TABLE IF NOT EXISTS BookingEvents (
                    Id VARCHAR(64) PRIMARY KEY,
                    TargetKind VARCHAR(32) NOT NULL,
                    TargetId VARCHAR(64) NOT NULL,
                    EventType VARCHAR(64) NOT NULL,
                    FromStatus VARCHAR(32) NOT NULL DEFAULT '',
                    ToStatus VARCHAR(32) NOT NULL DEFAULT '',
                    Actor VARCHAR(64) NOT NULL,
                    ActorRole VARCHAR(32) NOT NULL DEFAULT '',
                    Reason VARCHAR(500) NOT NULL DEFAULT '',
                    IsOverride INT NOT NULL DEFAULT 0,
                    Created VARCHAR(64) NOT NULL,
                    KEY IDX_BookingEvents_Target (TargetId, Created)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS BookingTemplates (
                    Id VARCHAR(64) PRIMARY KEY,
                    Owner VARCHAR(64) NOT NULL,
                    Title VARCHAR(128) NOT NULL,
                    RoomId VARCHAR(64) NOT NULL,
                    Start INT NOT NULL,
                    End INT NOT NULL,
                    Purpose VARCHAR(300) NOT NULL,
                    AttendeeCount INT NOT NULL DEFAULT 1,
                    UpdatedAt VARCHAR(64) NOT NULL,
                    KEY IDX_BookingTemplates_Owner (Owner)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS Notifications (
                    Id VARCHAR(64) PRIMARY KEY,
                    Recipient VARCHAR(64) NOT NULL,
                    Kind VARCHAR(32) NOT NULL,
                    Title VARCHAR(300) NOT NULL,
                    Body VARCHAR(1000) NOT NULL,
                    TargetPage VARCHAR(32) NOT NULL DEFAULT '',
                    TargetId VARCHAR(64) NOT NULL DEFAULT '',
                    IsRead INT NOT NULL DEFAULT 0,
                    Created VARCHAR(64) NOT NULL,
                    RefType VARCHAR(32) NOT NULL DEFAULT '',
                    RefId VARCHAR(64) NOT NULL DEFAULT '',
                    DedupKey VARCHAR(160) NOT NULL DEFAULT '',
                    IsTodo INT NOT NULL DEFAULT 0,
                    ResolvedAt VARCHAR(64) NOT NULL DEFAULT '',
                    ReadAt VARCHAR(64) NOT NULL DEFAULT '',
                    ExpiresAt VARCHAR(64) NOT NULL DEFAULT '',
                    Priority VARCHAR(16) NOT NULL DEFAULT 'normal',
                    KEY IDX_Notifications_Recipient (Recipient, IsRead),
                    KEY IDX_Notifications_Dedup (Recipient, DedupKey)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            if (!HasColumn("Notifications", "RefType")) Execute("ALTER TABLE Notifications ADD COLUMN RefType VARCHAR(32) NOT NULL DEFAULT ''");
            if (!HasColumn("Notifications", "RefId")) Execute("ALTER TABLE Notifications ADD COLUMN RefId VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Notifications", "DedupKey")) Execute("ALTER TABLE Notifications ADD COLUMN DedupKey VARCHAR(160) NOT NULL DEFAULT ''");
            if (!HasColumn("Notifications", "IsTodo")) Execute("ALTER TABLE Notifications ADD COLUMN IsTodo INT NOT NULL DEFAULT 0");
            if (!HasColumn("Notifications", "ResolvedAt")) Execute("ALTER TABLE Notifications ADD COLUMN ResolvedAt VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Notifications", "ReadAt")) Execute("ALTER TABLE Notifications ADD COLUMN ReadAt VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Notifications", "ExpiresAt")) Execute("ALTER TABLE Notifications ADD COLUMN ExpiresAt VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("Notifications", "Priority")) Execute("ALTER TABLE Notifications ADD COLUMN Priority VARCHAR(16) NOT NULL DEFAULT 'normal'");
            Execute("""
                CREATE TABLE IF NOT EXISTS NotificationPreferences (
                    Id VARCHAR(100) PRIMARY KEY,
                    AccountId VARCHAR(64) NOT NULL,
                    Category VARCHAR(32) NOT NULL,
                    InAppEnabled INT NOT NULL DEFAULT 1,
                    PushEnabled INT NOT NULL DEFAULT 0,
                    EmailEnabled INT NOT NULL DEFAULT 0,
                    QuietStart VARCHAR(16) NOT NULL DEFAULT '',
                    QuietEnd VARCHAR(16) NOT NULL DEFAULT '',
                    KEY IDX_NotificationPreferences_Account (AccountId)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS AuditLogs (
                    Id VARCHAR(64) PRIMARY KEY,
                    Actor VARCHAR(64) NOT NULL,
                    ActorRole VARCHAR(32) NOT NULL,
                    Action VARCHAR(64) NOT NULL,
                    TargetType VARCHAR(64) NOT NULL,
                    TargetId VARCHAR(128) NOT NULL,
                    Summary VARCHAR(500) NOT NULL,
                    BeforeJson MEDIUMTEXT,
                    AfterJson MEDIUMTEXT,
                    Created VARCHAR(64) NOT NULL,
                    KEY IDX_AuditLogs_Created (Created)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS SemesterArchives (
                    Id VARCHAR(64) PRIMARY KEY,
                    SemesterName VARCHAR(128) NOT NULL,
                    StartDate VARCHAR(16) NOT NULL,
                    TotalWeeks INT NOT NULL,
                    CourseCount INT NOT NULL,
                    BookingCount INT NOT NULL,
                    RepairCount INT NOT NULL,
                    SummaryJson MEDIUMTEXT,
                    ArchivedBy VARCHAR(64) NOT NULL,
                    Created VARCHAR(64) NOT NULL
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS ApiKeys (
                    Id VARCHAR(64) PRIMARY KEY,
                    Name VARCHAR(128) NOT NULL,
                    KeyPrefix VARCHAR(32) NOT NULL,
                    KeyHash VARCHAR(128) NOT NULL,
                    Scope VARCHAR(64) NOT NULL DEFAULT 'read:facilities',
                    Enabled INT NOT NULL DEFAULT 1,
                    CreatedBy VARCHAR(64) NOT NULL,
                    Created VARCHAR(64) NOT NULL,
                    LastUsed VARCHAR(64) NOT NULL DEFAULT '',
                    ExpiresAt VARCHAR(64) NOT NULL DEFAULT '',
                    AllowedIps VARCHAR(500) NOT NULL DEFAULT '',
                    UseCount INT NOT NULL DEFAULT 0
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            if (!HasColumn("ApiKeys", "ExpiresAt")) Execute("ALTER TABLE ApiKeys ADD COLUMN ExpiresAt VARCHAR(64) NOT NULL DEFAULT ''");
            if (!HasColumn("ApiKeys", "AllowedIps")) Execute("ALTER TABLE ApiKeys ADD COLUMN AllowedIps VARCHAR(500) NOT NULL DEFAULT ''");
            if (!HasColumn("ApiKeys", "UseCount")) Execute("ALTER TABLE ApiKeys ADD COLUMN UseCount INT NOT NULL DEFAULT 0");
            Execute("""
                CREATE TABLE IF NOT EXISTS Meta (
                    `Key` VARCHAR(64) PRIMARY KEY,
                    `Value` TEXT NOT NULL
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            try { Execute("ALTER TABLE Meta MODIFY COLUMN `Value` TEXT NOT NULL"); } catch { }

            // 自增序号只用于按插入顺序读取，与 SQLite 的 rowid 顺序保持一致
            foreach (var table in OrderedTables) {
                if (!HasColumn(table, "RowSeq")) {
                    Execute($"ALTER TABLE `{table}` ADD COLUMN RowSeq BIGINT NOT NULL AUTO_INCREMENT UNIQUE");
                }
            }
            return true;
        });
    }

    public T Transaction<T>(bool write, Func<T> operation) {
        if (activeConn != null) return operation();
        using var conn = dataSource.OpenConnection();
        using var tx = conn.BeginTransaction(IsolationLevel.RepeatableRead);
        activeConn = conn;
        activeTx = tx;
        try {
            var result = operation();
            tx.Commit();
            return result;
        } catch (MySqlException ex) when (ex.ErrorCode is MySqlErrorCode.DuplicateKeyEntry or MySqlErrorCode.NoReferencedRow2 or MySqlErrorCode.RowIsReferenced2) {
            try { tx.Rollback(); } catch { }
            throw new ConflictDataException($"数据库唯一键或外键约束冲突：{ex.Message}");
        } catch (MySqlException ex) when (ex.ErrorCode is MySqlErrorCode.DataTooLong) {
            try { tx.Rollback(); } catch { }
            throw new InvalidDataException("输入字段长度超出数据库限制");
        } catch {
            try { tx.Rollback(); } catch { }
            throw;
        } finally {
            activeTx = null;
            activeConn = null;
        }
    }

    MySqlCommand Prepare(string sql, object?[] args) {
        var cmd = RequireConnection().CreateCommand();
        cmd.Transaction = activeTx;
        cmd.CommandText = sql;
        for (int i = 0; i < args.Length; i++) {
            cmd.Parameters.AddWithValue($"@p{i}", RecordMapping<object>.Serialize(args[i]));
        }
        return cmd;
    }

    public void Execute(string sql, params object?[] args) {
        try {
            using var cmd = Prepare(sql, args);
            cmd.ExecuteNonQuery();
        } catch (MySqlException ex) when (ex.ErrorCode is MySqlErrorCode.DuplicateKeyEntry or MySqlErrorCode.NoReferencedRow2 or MySqlErrorCode.RowIsReferenced2) {
            throw new ConflictDataException($"数据库唯一键或外键约束冲突：{ex.Message}");
        } catch (MySqlException ex) when (ex.ErrorCode is MySqlErrorCode.DataTooLong) {
            throw new InvalidDataException("输入字段长度超出数据库限制");
        }
    }

    public List<T> Rows<T>(string table) {
        var rows = new List<T>();
        var fields = RecordMapping<T>.Fields;
        var cols = string.Join(",", fields.Select(f => $"`{f.Name}`"));
        using var cmd = RequireConnection().CreateCommand();
        cmd.Transaction = activeTx;
        cmd.CommandText = $"SELECT {cols} FROM `{table}` ORDER BY RowSeq";
        using var reader = cmd.ExecuteReader();
        while (reader.Read()) {
            var values = new object[fields.Length];
            for (int i = 0; i < values.Length; i++) {
                var raw = reader.IsDBNull(i) ? "" : Convert.ToString(reader.GetValue(i), System.Globalization.CultureInfo.InvariantCulture) ?? "";
                values[i] = RecordMapping<T>.ParseValue(raw, fields[i].ParameterType);
            }
            rows.Add((T)RecordMapping<T>.Constructor.Invoke(values));
        }
        return rows;
    }

    static object NormalizeKey(object key) => key is string s ? s.ToUpperInvariant() : key;

    public void Sync<T>(string table, List<T> before, List<T> after) where T : notnull {
        var fields = RecordMapping<T>.Properties;
        var key = fields[0].Name;
        var previous = new Dictionary<object, List<(object RawKey, T Record)>>();
        foreach (var v in before) {
            var rawKey = fields[0].GetValue(v)!;
            var norm = NormalizeKey(rawKey);
            if (!previous.TryGetValue(norm, out var bucket)) previous[norm] = bucket = [];
            bucket.Add((rawKey, v));
        }
        var cols = string.Join(",", fields.Select(f => $"`{f.Name}`"));
        var placeholders = string.Join(",", fields.Select((_, i) => $"@p{i}"));
        var updates = string.Join(",", fields.Skip(1).Select(f => $"`{f.Name}`=new_row.`{f.Name}`"));
        var sql = $"INSERT INTO `{table}` ({cols}) VALUES ({placeholders}) AS new_row ON DUPLICATE KEY UPDATE {updates}";
        foreach (var record in after) {
            var rawId = fields[0].GetValue(record)!;
            bool unchanged = false;
            if (previous.Remove(NormalizeKey(rawId), out var olds)) {
                // A pure letter-case rename must rewrite the key; update in place so row order and references survive.
                bool caseRenamed = olds.Any(o => !Equals(o.RawKey, rawId));
                if (caseRenamed) Execute($"UPDATE `{table}` SET `{key}`=@p0 WHERE `{key}`=@p1", rawId, olds[0].RawKey);
                unchanged = !caseRenamed && olds.Any(o => EqualityComparer<T>.Default.Equals(o.Record, record));
            }
            if (unchanged) continue;
            Execute(sql, fields.Select(f => f.GetValue(record)).ToArray());
        }
        foreach (var entry in previous.Values.SelectMany(b => b)) {
            Execute($"DELETE FROM `{table}` WHERE `{key}`=@p0", entry.RawKey);
        }
    }

    public void DeleteIds<T>(string table, IEnumerable<object> ids) where T : notnull {
        var key = RecordMapping<T>.Properties[0].Name;
        foreach (var id in ids) {
            Execute($"DELETE FROM `{table}` WHERE `{key}`=@p0", id);
        }
    }
}
