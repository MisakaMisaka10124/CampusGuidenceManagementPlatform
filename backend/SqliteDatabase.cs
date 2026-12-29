using System.Runtime.InteropServices;

// Use the SQLite runtime shipped with macOS, Windows and most Linux distributions.
sealed class SqliteDatabase : ICampusDatabase {
    const int Constraint = 19, Row = 100, Done = 101;
    readonly IntPtr connection;

    static SqliteDatabase() {
        NativeLibrary.SetDllImportResolver(typeof(SqliteDatabase).Assembly, (name, _, _) =>
            name == "campus_sqlite"
                ? NativeLibrary.Load(
                    OperatingSystem.IsWindows() ? "winsqlite3.dll" :
                    OperatingSystem.IsMacOS() ? "/usr/lib/libsqlite3.dylib" :
                    "libsqlite3.so.0")
                : IntPtr.Zero);
    }

    public SqliteDatabase(string path) {
        int result = Native.sqlite3_open_v2(path, out connection, 2 | 4 | 0x10000, IntPtr.Zero);
        if (result != 0) {
            if (connection != IntPtr.Zero) Native.sqlite3_close_v2(connection);
            throw new IOException("无法打开校园数据库");
        }
        Check(Native.sqlite3_busy_timeout(connection, 10000));
    }

    public void Dispose() => Native.sqlite3_close_v2(connection);

    void Check(int code) {
        if (code == 0) return;
        var msg = Marshal.PtrToStringUTF8(Native.sqlite3_errmsg(connection)) ?? "数据库操作异常";
        if (code == Constraint) throw new ConflictDataException($"数据约束冲突：{msg}");
        throw new IOException(msg);
    }

    bool HasColumn(string table, string column) {
        bool found = false;
        Statement($"PRAGMA table_info({table})", [], stmt => {
            if (string.Equals(Marshal.PtrToStringUTF8(Native.sqlite3_column_text(stmt, 1)), column, StringComparison.OrdinalIgnoreCase))
                found = true;
        });
        return found;
    }

    public void EnsureSchema() {
        Execute("PRAGMA foreign_keys=ON");
        Execute("PRAGMA journal_mode=WAL");
        Transaction(true, () => {
            Execute("""
                CREATE TABLE IF NOT EXISTS Users (
                    Name TEXT PRIMARY KEY,
                    Role TEXT NOT NULL,
                    RealName TEXT NOT NULL,
                    Code TEXT NOT NULL,
                    ClassId TEXT NOT NULL,
                    Phone TEXT NOT NULL DEFAULT '',
                    Salt TEXT NOT NULL,
                    Hash TEXT NOT NULL,
                    SessionVersion INTEGER NOT NULL DEFAULT 1,
                    MustChangePassword INTEGER NOT NULL DEFAULT 0,
                    Permissions TEXT NOT NULL DEFAULT '',
                    Status TEXT NOT NULL DEFAULT 'active',
                    DisableReason TEXT NOT NULL DEFAULT '',
                    DisabledAt TEXT NOT NULL DEFAULT ''
                )
                """);
            if (!HasColumn("Users", "Phone")) {
                Execute("ALTER TABLE Users ADD COLUMN Phone TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Users", "SessionVersion")) {
                Execute("ALTER TABLE Users ADD COLUMN SessionVersion INTEGER NOT NULL DEFAULT 1");
            }
            if (!HasColumn("Users", "MustChangePassword")) {
                Execute("ALTER TABLE Users ADD COLUMN MustChangePassword INTEGER NOT NULL DEFAULT 0");
            }
            if (!HasColumn("Users", "Permissions")) {
                Execute("ALTER TABLE Users ADD COLUMN Permissions TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Users", "Status")) {
                Execute("ALTER TABLE Users ADD COLUMN Status TEXT NOT NULL DEFAULT 'active'");
            }
            if (!HasColumn("Users", "DisableReason")) {
                Execute("ALTER TABLE Users ADD COLUMN DisableReason TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Users", "DisabledAt")) {
                Execute("ALTER TABLE Users ADD COLUMN DisabledAt TEXT NOT NULL DEFAULT ''");
            }

            // Ensure legacy duplicate Code values (if any) are disambiguated before adding unique index
            var seenCodes = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var dupUsers = new List<(string Name, string Code)>();
            Statement("SELECT Name, Code FROM Users", [], stmt => {
                var n = Marshal.PtrToStringUTF8(Native.sqlite3_column_text(stmt, 0)) ?? "";
                var c = (Marshal.PtrToStringUTF8(Native.sqlite3_column_text(stmt, 1)) ?? "").Trim();
                if (c.Length > 0 && !seenCodes.Add(c)) dupUsers.Add((n, c));
            });
            foreach (var (uName, uCode) in dupUsers) {
                Execute("UPDATE Users SET Code=? WHERE Name=?", $"{uCode}_{uName}", uName);
            }
            Execute("CREATE UNIQUE INDEX IF NOT EXISTS UQ_Users_Code ON Users(Code COLLATE NOCASE) WHERE Code <> ''");

            Execute("""
                CREATE TABLE IF NOT EXISTS Departments (
                    Id TEXT PRIMARY KEY,
                    Code TEXT NOT NULL,
                    Name TEXT NOT NULL,
                    Active INTEGER NOT NULL DEFAULT 1,
                    SortOrder INTEGER NOT NULL DEFAULT 100
                )
                """);
            Execute("CREATE UNIQUE INDEX IF NOT EXISTS UQ_Departments_Code ON Departments(Code COLLATE NOCASE)");
            Execute("""
                CREATE TABLE IF NOT EXISTS AccountDepartments (
                    Id TEXT PRIMARY KEY,
                    AccountId TEXT NOT NULL,
                    DepartmentId TEXT NOT NULL
                )
                """);
            Execute("CREATE INDEX IF NOT EXISTS IDX_AccountDepartments_Account ON AccountDepartments(AccountId)");
            Execute("""
                CREATE TABLE IF NOT EXISTS PermissionGrants (
                    Id TEXT PRIMARY KEY,
                    AccountId TEXT NOT NULL,
                    Permission TEXT NOT NULL,
                    ScopeType TEXT NOT NULL DEFAULT 'global',
                    ScopeId TEXT NOT NULL DEFAULT '',
                    ExpiresAt TEXT NOT NULL DEFAULT '',
                    Deny INTEGER NOT NULL DEFAULT 0,
                    Source TEXT NOT NULL DEFAULT 'preset',
                    GrantedBy TEXT NOT NULL DEFAULT 'system',
                    Reason TEXT NOT NULL DEFAULT '',
                    Created TEXT NOT NULL
                )
                """);
            Execute("CREATE INDEX IF NOT EXISTS IDX_PermissionGrants_Account ON PermissionGrants(AccountId, Permission)");
            Execute("""
                CREATE TABLE IF NOT EXISTS PendingAdminActions (
                    Id TEXT PRIMARY KEY,
                    ActionKind TEXT NOT NULL,
                    TargetId TEXT NOT NULL,
                    PayloadJson TEXT NOT NULL DEFAULT '',
                    Summary TEXT NOT NULL,
                    RequestedBy TEXT NOT NULL,
                    Created TEXT NOT NULL,
                    ExpiresAt TEXT NOT NULL,
                    Status TEXT NOT NULL DEFAULT 'pending',
                    ConfirmedBy TEXT NOT NULL DEFAULT '',
                    ResolvedAt TEXT NOT NULL DEFAULT ''
                )
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS StudentRosters (
                    Code TEXT PRIMARY KEY COLLATE NOCASE,
                    RealName TEXT NOT NULL,
                    ClassId TEXT NOT NULL,
                    ImportedBy TEXT NOT NULL,
                    Created TEXT NOT NULL
                )
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS RegistrationReviews (
                    AccountId TEXT PRIMARY KEY COLLATE NOCASE,
                    DeclaredCode TEXT NOT NULL,
                    DeclaredClassId TEXT NOT NULL,
                    RegisterSource TEXT NOT NULL DEFAULT 'self',
                    IsDispute INTEGER NOT NULL DEFAULT 0,
                    DisputedAccountId TEXT NOT NULL DEFAULT '',
                    Status TEXT NOT NULL DEFAULT 'pending',
                    ReviewedBy TEXT NOT NULL DEFAULT '',
                    ReviewedAt TEXT NOT NULL DEFAULT '',
                    ReviewReason TEXT NOT NULL DEFAULT '',
                    Created TEXT NOT NULL
                )
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS CredentialIssues (
                    Id TEXT PRIMARY KEY,
                    AccountId TEXT NOT NULL,
                    Kind TEXT NOT NULL,
                    IssuedBy TEXT NOT NULL,
                    IssuedAt TEXT NOT NULL,
                    ExpiresAt TEXT NOT NULL,
                    ExportedAt TEXT NOT NULL DEFAULT '',
                    ActivatedAt TEXT NOT NULL DEFAULT '',
                    RevokedAt TEXT NOT NULL DEFAULT '',
                    VerificationMethod TEXT NOT NULL DEFAULT '',
                    Reason TEXT NOT NULL DEFAULT ''
                )
                """);
            Execute("CREATE INDEX IF NOT EXISTS IDX_CredentialIssues_Account ON CredentialIssues(AccountId)");
            Execute("""
                CREATE TABLE IF NOT EXISTS UserSessions (
                    Id TEXT PRIMARY KEY,
                    AccountId TEXT NOT NULL,
                    DeviceLabel TEXT NOT NULL,
                    IpAddress TEXT NOT NULL,
                    CreatedAt TEXT NOT NULL,
                    LastSeenAt TEXT NOT NULL,
                    ExpiresAt TEXT NOT NULL,
                    RevokedAt TEXT NOT NULL DEFAULT ''
                )
                """);
            Execute("CREATE INDEX IF NOT EXISTS IDX_UserSessions_Account ON UserSessions(AccountId)");
            Execute("""
                CREATE TABLE IF NOT EXISTS ProfileChangeRequests (
                    Id TEXT PRIMARY KEY,
                    AccountId TEXT NOT NULL,
                    RequestedRealName TEXT NOT NULL,
                    Reason TEXT NOT NULL DEFAULT '',
                    Status TEXT NOT NULL DEFAULT 'pending',
                    ReviewedBy TEXT NOT NULL DEFAULT '',
                    ReviewedAt TEXT NOT NULL DEFAULT '',
                    ReviewNote TEXT NOT NULL DEFAULT '',
                    Created TEXT NOT NULL
                )
                """);
            Execute("CREATE INDEX IF NOT EXISTS IDX_ProfileChangeRequests_Account ON ProfileChangeRequests(AccountId)");
            Execute("CREATE TABLE IF NOT EXISTS Buildings (Id TEXT PRIMARY KEY, Name TEXT NOT NULL, Kind TEXT NOT NULL, Floors INTEGER NOT NULL, X REAL NOT NULL, Z REAL NOT NULL)");
            Execute("CREATE TABLE IF NOT EXISTS Rooms (Id TEXT PRIMARY KEY, Building TEXT NOT NULL REFERENCES Buildings(Id), Floor INTEGER NOT NULL, Name TEXT NOT NULL, Capacity INTEGER NOT NULL, Kind TEXT NOT NULL, Equipment TEXT NOT NULL, BookingMode TEXT NOT NULL DEFAULT '', UNIQUE(Building, Name))");
            if (!HasColumn("Rooms", "BookingMode")) {
                Execute("ALTER TABLE Rooms ADD COLUMN BookingMode TEXT NOT NULL DEFAULT ''");
            }
            Execute("""
                CREATE TABLE IF NOT EXISTS Classes (
                    Id TEXT PRIMARY KEY,
                    Name TEXT NOT NULL,
                    Grade TEXT NOT NULL,
                    Department TEXT NOT NULL,
                    DepartmentId TEXT NOT NULL DEFAULT '',
                    HeadTeacherId TEXT NOT NULL DEFAULT '',
                    Active INTEGER NOT NULL DEFAULT 1
                )
                """);
            if (!HasColumn("Classes", "DepartmentId")) {
                Execute("ALTER TABLE Classes ADD COLUMN DepartmentId TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Classes", "HeadTeacherId")) {
                Execute("ALTER TABLE Classes ADD COLUMN HeadTeacherId TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Classes", "Active")) {
                Execute("ALTER TABLE Classes ADD COLUMN Active INTEGER NOT NULL DEFAULT 1");
            }
            Execute("""
                CREATE TABLE IF NOT EXISTS Courses (
                    Id TEXT PRIMARY KEY,
                    Room TEXT NOT NULL REFERENCES Rooms(Id),
                    Day INTEGER NOT NULL,
                    Start INTEGER NOT NULL,
                    End INTEGER NOT NULL,
                    Name TEXT NOT NULL,
                    ClassId TEXT NOT NULL,
                    TeacherId TEXT NOT NULL DEFAULT '',
                    Teacher TEXT NOT NULL,
                    StartWeek INTEGER NOT NULL DEFAULT 1,
                    EndWeek INTEGER NOT NULL DEFAULT 18,
                    WeekType INTEGER NOT NULL DEFAULT 0
                )
                """);
            if (!HasColumn("Courses", "TeacherId")) {
                Execute("ALTER TABLE Courses ADD COLUMN TeacherId TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Courses", "StartWeek")) {
                Execute("ALTER TABLE Courses ADD COLUMN StartWeek INTEGER NOT NULL DEFAULT 1");
            }
            if (!HasColumn("Courses", "EndWeek")) {
                Execute("ALTER TABLE Courses ADD COLUMN EndWeek INTEGER NOT NULL DEFAULT 18");
            }
            if (!HasColumn("Courses", "WeekType")) {
                Execute("ALTER TABLE Courses ADD COLUMN WeekType INTEGER NOT NULL DEFAULT 0");
            }

            Execute("""
                CREATE TABLE IF NOT EXISTS Bookings (
                    Id TEXT PRIMARY KEY,
                    Room TEXT NOT NULL REFERENCES Rooms(Id),
                    Date TEXT NOT NULL,
                    Start INTEGER NOT NULL,
                    End INTEGER NOT NULL,
                    Purpose TEXT NOT NULL,
                    Owner TEXT NOT NULL REFERENCES Users(Name),
                    Status TEXT NOT NULL,
                    Created TEXT NOT NULL DEFAULT '2026-01-01T00:00:00+08:00',
                    SeriesId TEXT NOT NULL DEFAULT '',
                    AttendeeCount INTEGER NOT NULL DEFAULT 1,
                    ReviewReason TEXT NOT NULL DEFAULT '',
                    ReviewedBy TEXT NOT NULL DEFAULT '',
                    ReviewedAt TEXT NOT NULL DEFAULT '',
                    CheckedInAt TEXT NOT NULL DEFAULT ''
                )
                """);
            if (!HasColumn("Bookings", "Created")) {
                Execute("ALTER TABLE Bookings ADD COLUMN Created TEXT NOT NULL DEFAULT '2026-01-01T00:00:00+08:00'");
            }
            if (!HasColumn("Bookings", "SeriesId")) {
                Execute("ALTER TABLE Bookings ADD COLUMN SeriesId TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Bookings", "AttendeeCount")) {
                Execute("ALTER TABLE Bookings ADD COLUMN AttendeeCount INTEGER NOT NULL DEFAULT 1");
            }
            if (!HasColumn("Bookings", "ReviewReason")) {
                Execute("ALTER TABLE Bookings ADD COLUMN ReviewReason TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Bookings", "ReviewedBy")) {
                Execute("ALTER TABLE Bookings ADD COLUMN ReviewedBy TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Bookings", "ReviewedAt")) {
                Execute("ALTER TABLE Bookings ADD COLUMN ReviewedAt TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Bookings", "CheckedInAt")) {
                Execute("ALTER TABLE Bookings ADD COLUMN CheckedInAt TEXT NOT NULL DEFAULT ''");
            }
            Execute("CREATE INDEX IF NOT EXISTS IDX_Bookings_Series ON Bookings(SeriesId)");

            Execute("""
                CREATE TABLE IF NOT EXISTS Repairs (
                    Id TEXT PRIMARY KEY,
                    Building TEXT NOT NULL REFERENCES Buildings(Id),
                    Room TEXT NOT NULL,
                    Note TEXT NOT NULL,
                    Owner TEXT NOT NULL REFERENCES Users(Name),
                    Created TEXT NOT NULL,
                    Status TEXT NOT NULL,
                    ExpectedEnd TEXT NOT NULL DEFAULT '',
                    Category TEXT NOT NULL DEFAULT '其他',
                    Urgency TEXT NOT NULL DEFAULT '一般',
                    PhotoData TEXT NOT NULL DEFAULT '',
                    Rating INTEGER NOT NULL DEFAULT 0,
                    Feedback TEXT NOT NULL DEFAULT '',
                    AssigneeId TEXT NOT NULL DEFAULT '',
                    AcceptedAt TEXT NOT NULL DEFAULT '',
                    StartedAt TEXT NOT NULL DEFAULT '',
                    CompletedAt TEXT NOT NULL DEFAULT '',
                    ConfirmedAt TEXT NOT NULL DEFAULT '',
                    ConfirmedBy TEXT NOT NULL DEFAULT '',
                    ImpactScope TEXT NOT NULL DEFAULT 'room',
                    StatusReason TEXT NOT NULL DEFAULT '',
                    RatingSource TEXT NOT NULL DEFAULT '',
                    RatingReply TEXT NOT NULL DEFAULT '',
                    RatingReplyBy TEXT NOT NULL DEFAULT '',
                    RatingReplyAt TEXT NOT NULL DEFAULT '',
                    Version INTEGER NOT NULL DEFAULT 1
                )
                """);
            if (!HasColumn("Repairs", "ExpectedEnd")) {
                Execute("ALTER TABLE Repairs ADD COLUMN ExpectedEnd TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Repairs", "Category")) {
                Execute("ALTER TABLE Repairs ADD COLUMN Category TEXT NOT NULL DEFAULT '其他'");
            }
            if (!HasColumn("Repairs", "Urgency")) {
                Execute("ALTER TABLE Repairs ADD COLUMN Urgency TEXT NOT NULL DEFAULT '一般'");
            }
            if (!HasColumn("Repairs", "PhotoData")) {
                Execute("ALTER TABLE Repairs ADD COLUMN PhotoData TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Repairs", "Rating")) {
                Execute("ALTER TABLE Repairs ADD COLUMN Rating INTEGER NOT NULL DEFAULT 0");
            }
            if (!HasColumn("Repairs", "Feedback")) {
                Execute("ALTER TABLE Repairs ADD COLUMN Feedback TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Repairs", "AssigneeId")) Execute("ALTER TABLE Repairs ADD COLUMN AssigneeId TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "AcceptedAt")) Execute("ALTER TABLE Repairs ADD COLUMN AcceptedAt TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "StartedAt")) Execute("ALTER TABLE Repairs ADD COLUMN StartedAt TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "CompletedAt")) Execute("ALTER TABLE Repairs ADD COLUMN CompletedAt TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "ConfirmedAt")) Execute("ALTER TABLE Repairs ADD COLUMN ConfirmedAt TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "ConfirmedBy")) Execute("ALTER TABLE Repairs ADD COLUMN ConfirmedBy TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "ImpactScope")) Execute("ALTER TABLE Repairs ADD COLUMN ImpactScope TEXT NOT NULL DEFAULT 'room'");
            if (!HasColumn("Repairs", "StatusReason")) Execute("ALTER TABLE Repairs ADD COLUMN StatusReason TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "RatingSource")) Execute("ALTER TABLE Repairs ADD COLUMN RatingSource TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "RatingReply")) Execute("ALTER TABLE Repairs ADD COLUMN RatingReply TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "RatingReplyBy")) Execute("ALTER TABLE Repairs ADD COLUMN RatingReplyBy TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "RatingReplyAt")) Execute("ALTER TABLE Repairs ADD COLUMN RatingReplyAt TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Repairs", "Version")) Execute("ALTER TABLE Repairs ADD COLUMN Version INTEGER NOT NULL DEFAULT 1");

            Execute("""
                CREATE TABLE IF NOT EXISTS RepairEvents (
                    Id TEXT PRIMARY KEY,
                    RepairId TEXT NOT NULL,
                    EventType TEXT NOT NULL,
                    FromStatus TEXT NOT NULL DEFAULT '',
                    ToStatus TEXT NOT NULL DEFAULT '',
                    Actor TEXT NOT NULL,
                    ActorRole TEXT NOT NULL DEFAULT '',
                    Note TEXT NOT NULL DEFAULT '',
                    Created TEXT NOT NULL
                )
                """);
            Execute("CREATE INDEX IF NOT EXISTS IDX_RepairEvents_Repair ON RepairEvents(RepairId, Created)");
            Execute("""
                CREATE TABLE IF NOT EXISTS RepairMessages (
                    Id TEXT PRIMARY KEY,
                    RepairId TEXT NOT NULL,
                    Author TEXT NOT NULL,
                    AuthorRole TEXT NOT NULL DEFAULT '',
                    Body TEXT NOT NULL,
                    Created TEXT NOT NULL
                )
                """);
            Execute("CREATE INDEX IF NOT EXISTS IDX_RepairMessages_Repair ON RepairMessages(RepairId, Created)");
            Execute("""
                CREATE TABLE IF NOT EXISTS RepairFollowers (
                    Id TEXT PRIMARY KEY,
                    RepairId TEXT NOT NULL,
                    AccountId TEXT NOT NULL,
                    Created TEXT NOT NULL
                )
                """);
            Execute("CREATE INDEX IF NOT EXISTS IDX_RepairFollowers_Repair ON RepairFollowers(RepairId)");
            Execute("""
                CREATE TABLE IF NOT EXISTS RepairPhotos (
                    Id TEXT PRIMARY KEY,
                    RepairId TEXT NOT NULL,
                    Kind TEXT NOT NULL DEFAULT 'after',
                    Uploader TEXT NOT NULL,
                    PhotoData TEXT NOT NULL,
                    Created TEXT NOT NULL
                )
                """);
            Execute("CREATE INDEX IF NOT EXISTS IDX_RepairPhotos_Repair ON RepairPhotos(RepairId)");

            Execute("""
                CREATE TABLE IF NOT EXISTS Announcements (
                    Id TEXT PRIMARY KEY,
                    Title TEXT NOT NULL,
                    Body TEXT NOT NULL,
                    Author TEXT NOT NULL,
                    Created TEXT NOT NULL,
                    Pinned INTEGER NOT NULL DEFAULT 0,
                    AuthorId TEXT NOT NULL DEFAULT '',
                    TargetScope TEXT NOT NULL DEFAULT 'all',
                    TargetValue TEXT NOT NULL DEFAULT '',
                    PublishAt TEXT NOT NULL DEFAULT '',
                    ExpiresAt TEXT NOT NULL DEFAULT '',
                    TargetsJson TEXT NOT NULL DEFAULT '',
                    Status TEXT NOT NULL DEFAULT 'published',
                    AudienceCount INTEGER NOT NULL DEFAULT 0,
                    NotifiedAt TEXT NOT NULL DEFAULT '',
                    PinScope TEXT NOT NULL DEFAULT 'global',
                    PinExpiresAt TEXT NOT NULL DEFAULT '',
                    RequireConfirm INTEGER NOT NULL DEFAULT 0,
                    Version INTEGER NOT NULL DEFAULT 1
                )
                """);
            if (!HasColumn("Announcements", "Pinned")) {
                Execute("ALTER TABLE Announcements ADD COLUMN Pinned INTEGER NOT NULL DEFAULT 0");
            }
            if (!HasColumn("Announcements", "AuthorId")) {
                Execute("ALTER TABLE Announcements ADD COLUMN AuthorId TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Announcements", "TargetScope")) {
                Execute("ALTER TABLE Announcements ADD COLUMN TargetScope TEXT NOT NULL DEFAULT 'all'");
            }
            if (!HasColumn("Announcements", "TargetValue")) {
                Execute("ALTER TABLE Announcements ADD COLUMN TargetValue TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Announcements", "PublishAt")) {
                Execute("ALTER TABLE Announcements ADD COLUMN PublishAt TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Announcements", "ExpiresAt")) {
                Execute("ALTER TABLE Announcements ADD COLUMN ExpiresAt TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Announcements", "TargetsJson")) Execute("ALTER TABLE Announcements ADD COLUMN TargetsJson TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Announcements", "Status")) Execute("ALTER TABLE Announcements ADD COLUMN Status TEXT NOT NULL DEFAULT 'published'");
            if (!HasColumn("Announcements", "AudienceCount")) Execute("ALTER TABLE Announcements ADD COLUMN AudienceCount INTEGER NOT NULL DEFAULT 0");
            if (!HasColumn("Announcements", "NotifiedAt")) Execute("ALTER TABLE Announcements ADD COLUMN NotifiedAt TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Announcements", "PinScope")) Execute("ALTER TABLE Announcements ADD COLUMN PinScope TEXT NOT NULL DEFAULT 'global'");
            if (!HasColumn("Announcements", "PinExpiresAt")) Execute("ALTER TABLE Announcements ADD COLUMN PinExpiresAt TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Announcements", "RequireConfirm")) Execute("ALTER TABLE Announcements ADD COLUMN RequireConfirm INTEGER NOT NULL DEFAULT 0");
            if (!HasColumn("Announcements", "Version")) Execute("ALTER TABLE Announcements ADD COLUMN Version INTEGER NOT NULL DEFAULT 1");

            Execute("""
                CREATE TABLE IF NOT EXISTS AnnouncementAudiences (
                    Id TEXT PRIMARY KEY,
                    AnnouncementId TEXT NOT NULL,
                    AccountId TEXT NOT NULL,
                    Created TEXT NOT NULL
                )
                """);
            Execute("CREATE INDEX IF NOT EXISTS IDX_AnnouncementAudiences_Ann ON AnnouncementAudiences(AnnouncementId)");
            Execute("""
                CREATE TABLE IF NOT EXISTS AnnouncementReads (
                    Id TEXT PRIMARY KEY,
                    AnnouncementId TEXT NOT NULL,
                    AccountId TEXT NOT NULL,
                    ReadAt TEXT NOT NULL,
                    ConfirmedAt TEXT NOT NULL DEFAULT ''
                )
                """);
            Execute("CREATE INDEX IF NOT EXISTS IDX_AnnouncementReads_Ann ON AnnouncementReads(AnnouncementId)");
            Execute("""
                CREATE TABLE IF NOT EXISTS EvacuationPlans (
                    Id TEXT PRIMARY KEY,
                    Name TEXT NOT NULL,
                    IncidentType TEXT NOT NULL,
                    BuildingId TEXT NOT NULL,
                    AssemblyPoint TEXT NOT NULL,
                    BlockRadius REAL NOT NULL,
                    Note TEXT NOT NULL DEFAULT '',
                    CreatedBy TEXT NOT NULL,
                    Created TEXT NOT NULL
                )
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS CalendarEvents (
                    Id TEXT PRIMARY KEY,
                    Title TEXT NOT NULL,
                    StartDate TEXT NOT NULL,
                    EndDate TEXT NOT NULL,
                    Kind TEXT NOT NULL
                )
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS Waitlists (
                    Id TEXT PRIMARY KEY,
                    Room TEXT NOT NULL REFERENCES Rooms(Id),
                    Date TEXT NOT NULL,
                    Start INTEGER NOT NULL,
                    End INTEGER NOT NULL,
                    Purpose TEXT NOT NULL,
                    Owner TEXT NOT NULL REFERENCES Users(Name),
                    Status TEXT NOT NULL,
                    Created TEXT NOT NULL,
                    AttendeeCount INTEGER NOT NULL DEFAULT 1,
                    OfferedUntil TEXT NOT NULL DEFAULT '',
                    SkipReason TEXT NOT NULL DEFAULT ''
                )
                """);
            if (!HasColumn("Waitlists", "AttendeeCount")) {
                Execute("ALTER TABLE Waitlists ADD COLUMN AttendeeCount INTEGER NOT NULL DEFAULT 1");
            }
            if (!HasColumn("Waitlists", "OfferedUntil")) {
                Execute("ALTER TABLE Waitlists ADD COLUMN OfferedUntil TEXT NOT NULL DEFAULT ''");
            }
            if (!HasColumn("Waitlists", "SkipReason")) {
                Execute("ALTER TABLE Waitlists ADD COLUMN SkipReason TEXT NOT NULL DEFAULT ''");
            }
            Execute("""
                CREATE TABLE IF NOT EXISTS BookingEvents (
                    Id TEXT PRIMARY KEY,
                    TargetKind TEXT NOT NULL,
                    TargetId TEXT NOT NULL,
                    EventType TEXT NOT NULL,
                    FromStatus TEXT NOT NULL DEFAULT '',
                    ToStatus TEXT NOT NULL DEFAULT '',
                    Actor TEXT NOT NULL,
                    ActorRole TEXT NOT NULL DEFAULT '',
                    Reason TEXT NOT NULL DEFAULT '',
                    IsOverride INTEGER NOT NULL DEFAULT 0,
                    Created TEXT NOT NULL
                )
                """);
            Execute("CREATE INDEX IF NOT EXISTS IDX_BookingEvents_Target ON BookingEvents(TargetId, Created)");
            Execute("""
                CREATE TABLE IF NOT EXISTS BookingTemplates (
                    Id TEXT PRIMARY KEY,
                    Owner TEXT NOT NULL,
                    Title TEXT NOT NULL,
                    RoomId TEXT NOT NULL,
                    Start INTEGER NOT NULL,
                    End INTEGER NOT NULL,
                    Purpose TEXT NOT NULL,
                    AttendeeCount INTEGER NOT NULL DEFAULT 1,
                    UpdatedAt TEXT NOT NULL
                )
                """);
            Execute("CREATE INDEX IF NOT EXISTS IDX_BookingTemplates_Owner ON BookingTemplates(Owner)");
            Execute("""
                CREATE TABLE IF NOT EXISTS Notifications (
                    Id TEXT PRIMARY KEY,
                    Recipient TEXT NOT NULL,
                    Kind TEXT NOT NULL,
                    Title TEXT NOT NULL,
                    Body TEXT NOT NULL,
                    TargetPage TEXT NOT NULL DEFAULT '',
                    TargetId TEXT NOT NULL DEFAULT '',
                    IsRead INTEGER NOT NULL DEFAULT 0,
                    Created TEXT NOT NULL,
                    RefType TEXT NOT NULL DEFAULT '',
                    RefId TEXT NOT NULL DEFAULT '',
                    DedupKey TEXT NOT NULL DEFAULT '',
                    IsTodo INTEGER NOT NULL DEFAULT 0,
                    ResolvedAt TEXT NOT NULL DEFAULT '',
                    ReadAt TEXT NOT NULL DEFAULT '',
                    ExpiresAt TEXT NOT NULL DEFAULT '',
                    Priority TEXT NOT NULL DEFAULT 'normal'
                )
                """);
            if (!HasColumn("Notifications", "RefType")) Execute("ALTER TABLE Notifications ADD COLUMN RefType TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Notifications", "RefId")) Execute("ALTER TABLE Notifications ADD COLUMN RefId TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Notifications", "DedupKey")) Execute("ALTER TABLE Notifications ADD COLUMN DedupKey TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Notifications", "IsTodo")) Execute("ALTER TABLE Notifications ADD COLUMN IsTodo INTEGER NOT NULL DEFAULT 0");
            if (!HasColumn("Notifications", "ResolvedAt")) Execute("ALTER TABLE Notifications ADD COLUMN ResolvedAt TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Notifications", "ReadAt")) Execute("ALTER TABLE Notifications ADD COLUMN ReadAt TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Notifications", "ExpiresAt")) Execute("ALTER TABLE Notifications ADD COLUMN ExpiresAt TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("Notifications", "Priority")) Execute("ALTER TABLE Notifications ADD COLUMN Priority TEXT NOT NULL DEFAULT 'normal'");
            Execute("CREATE INDEX IF NOT EXISTS IDX_Notifications_Recipient ON Notifications(Recipient, IsRead)");
            Execute("CREATE INDEX IF NOT EXISTS IDX_Notifications_Dedup ON Notifications(Recipient, DedupKey)");
            Execute("""
                CREATE TABLE IF NOT EXISTS NotificationPreferences (
                    Id TEXT PRIMARY KEY,
                    AccountId TEXT NOT NULL,
                    Category TEXT NOT NULL,
                    InAppEnabled INTEGER NOT NULL DEFAULT 1,
                    PushEnabled INTEGER NOT NULL DEFAULT 0,
                    EmailEnabled INTEGER NOT NULL DEFAULT 0,
                    QuietStart TEXT NOT NULL DEFAULT '',
                    QuietEnd TEXT NOT NULL DEFAULT ''
                )
                """);
            Execute("CREATE INDEX IF NOT EXISTS IDX_NotificationPreferences_Account ON NotificationPreferences(AccountId)");
            Execute("""
                CREATE TABLE IF NOT EXISTS AuditLogs (
                    Id TEXT PRIMARY KEY,
                    Actor TEXT NOT NULL,
                    ActorRole TEXT NOT NULL,
                    Action TEXT NOT NULL,
                    TargetType TEXT NOT NULL,
                    TargetId TEXT NOT NULL,
                    Summary TEXT NOT NULL,
                    BeforeJson TEXT NOT NULL DEFAULT '',
                    AfterJson TEXT NOT NULL DEFAULT '',
                    Created TEXT NOT NULL
                )
                """);
            Execute("CREATE INDEX IF NOT EXISTS IDX_AuditLogs_Created ON AuditLogs(Created)");
            Execute("""
                CREATE TABLE IF NOT EXISTS SemesterArchives (
                    Id TEXT PRIMARY KEY,
                    SemesterName TEXT NOT NULL,
                    StartDate TEXT NOT NULL,
                    TotalWeeks INTEGER NOT NULL,
                    CourseCount INTEGER NOT NULL,
                    BookingCount INTEGER NOT NULL,
                    RepairCount INTEGER NOT NULL,
                    SummaryJson TEXT NOT NULL DEFAULT '',
                    ArchivedBy TEXT NOT NULL,
                    Created TEXT NOT NULL
                )
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS ApiKeys (
                    Id TEXT PRIMARY KEY,
                    Name TEXT NOT NULL,
                    KeyPrefix TEXT NOT NULL,
                    KeyHash TEXT NOT NULL,
                    Scope TEXT NOT NULL DEFAULT 'read:facilities',
                    Enabled INTEGER NOT NULL DEFAULT 1,
                    CreatedBy TEXT NOT NULL,
                    Created TEXT NOT NULL,
                    LastUsed TEXT NOT NULL DEFAULT '',
                    ExpiresAt TEXT NOT NULL DEFAULT '',
                    AllowedIps TEXT NOT NULL DEFAULT '',
                    UseCount INTEGER NOT NULL DEFAULT 0
                )
                """);
            if (!HasColumn("ApiKeys", "ExpiresAt")) Execute("ALTER TABLE ApiKeys ADD COLUMN ExpiresAt TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("ApiKeys", "AllowedIps")) Execute("ALTER TABLE ApiKeys ADD COLUMN AllowedIps TEXT NOT NULL DEFAULT ''");
            if (!HasColumn("ApiKeys", "UseCount")) Execute("ALTER TABLE ApiKeys ADD COLUMN UseCount INTEGER NOT NULL DEFAULT 0");
            Execute("CREATE TABLE IF NOT EXISTS Meta (Key TEXT PRIMARY KEY, Value TEXT NOT NULL)");
            Execute("CREATE INDEX IF NOT EXISTS BookingSlots ON Bookings(Room, Date, Start, End)");
            Execute("CREATE INDEX IF NOT EXISTS CourseSlots ON Courses(Room, Day, Start, End)");
            return true;
        });
    }

    public bool SupportsFileSnapshot => true;

    public void CreateSnapshot(string destPath) {
        if (File.Exists(destPath)) throw new IOException($"快照文件已存在：{Path.GetFileName(destPath)}");
        Execute("VACUUM INTO ?", destPath);
    }

    public T Transaction<T>(bool write, Func<T> operation) {
        Execute(write ? "BEGIN IMMEDIATE" : "BEGIN");
        try {
            var result = operation();
            Execute("COMMIT");
            return result;
        } catch {
            try { Execute("ROLLBACK"); } catch { }
            throw;
        }
    }

    void Statement(string sql, IReadOnlyList<object?> args, Action<IntPtr>? read = null) {
        Check(Native.sqlite3_prepare_v2(connection, sql, -1, out var stmt, IntPtr.Zero));
        try {
            for (int i = 0; i < args.Count; i++) {
                string value = RecordMapping<object>.Serialize(args[i]);
                Check(Native.sqlite3_bind_text(stmt, i + 1, value, -1, new IntPtr(-1)));
            }
            int status;
            while ((status = Native.sqlite3_step(stmt)) == Row) read?.Invoke(stmt);
            if (status != Done) Check(status);
        } finally {
            Native.sqlite3_finalize(stmt);
        }
    }

    public void Execute(string sql, params object?[] args) => Statement(sql, args);

    public List<T> Rows<T>(string table) {
        var rows = new List<T>();
        var fields = RecordMapping<T>.Fields;
        Statement($"SELECT {RecordMapping<T>.Columns} FROM {table} ORDER BY rowid", [], stmt => {
            var values = new object[fields.Length];
            for (int i = 0; i < values.Length; i++) {
                var ptr = Native.sqlite3_column_text(stmt, i);
                var s = ptr == IntPtr.Zero ? "" : (Marshal.PtrToStringUTF8(ptr) ?? "");
                values[i] = RecordMapping<T>.ParseValue(s, fields[i].ParameterType);
            }
            rows.Add((T)RecordMapping<T>.Constructor.Invoke(values));
        });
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
        var changed = string.Join(",", fields.Skip(1).Select(f => $"{f.Name}=excluded.{f.Name}"));
        var sql = $"INSERT INTO {table} ({RecordMapping<T>.Columns}) VALUES ({string.Join(",", fields.Select(_ => "?"))}) ON CONFLICT({key}) DO UPDATE SET {changed}";
        // 存量里可能已有只差大小写的多行：只要它们在 after 中仍然存在就是活数据，不能当陈旧变体删掉
        // （删除会撞上其他表对它的外键引用，导致整个事务失败）。
        var liveKeys = new HashSet<object>(after.Select(r => fields[0].GetValue(r)!));
        foreach (var record in after) {
            var rawId = fields[0].GetValue(record)!;
            bool unchanged = false;
            if (previous.Remove(NormalizeKey(rawId), out var olds)) {
                // SQLite keys are case-sensitive: drop stale case variants so they never coexist.
                foreach (var o in olds.Where(o => !Equals(o.RawKey, rawId) && !liveKeys.Contains(o.RawKey))) {
                    Execute($"DELETE FROM {table} WHERE {key}=?", o.RawKey);
                }
                unchanged = olds.Any(o => Equals(o.RawKey, rawId) && EqualityComparer<T>.Default.Equals(o.Record, record));
            }
            if (unchanged) continue;
            Execute(sql, fields.Select(f => f.GetValue(record)).ToArray());
        }
        foreach (var entry in previous.Values.SelectMany(b => b)) {
            Execute($"DELETE FROM {table} WHERE {key}=?", entry.RawKey);
        }
    }

    public void DeleteIds<T>(string table, IEnumerable<object> ids) where T : notnull {
        var key = RecordMapping<T>.Properties[0].Name;
        foreach (var id in ids) {
            Execute($"DELETE FROM {table} WHERE {key}=?", id);
        }
    }

    static class Native {
        const string Lib = "campus_sqlite";
        [DllImport(Lib, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_open_v2([MarshalAs(UnmanagedType.LPUTF8Str)] string path, out IntPtr db, int flags, IntPtr vfs);
        [DllImport(Lib, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_close_v2(IntPtr db);
        [DllImport(Lib, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_busy_timeout(IntPtr db, int ms);
        [DllImport(Lib, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_prepare_v2(IntPtr db, [MarshalAs(UnmanagedType.LPUTF8Str)] string sql, int bytes, out IntPtr stmt, IntPtr tail);
        [DllImport(Lib, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_bind_text(IntPtr stmt, int index, [MarshalAs(UnmanagedType.LPUTF8Str)] string value, int length, IntPtr destroy);
        [DllImport(Lib, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_step(IntPtr stmt);
        [DllImport(Lib, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_finalize(IntPtr stmt);
        [DllImport(Lib, CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr sqlite3_column_text(IntPtr stmt, int col);
        [DllImport(Lib, CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr sqlite3_errmsg(IntPtr db);
    }
}
