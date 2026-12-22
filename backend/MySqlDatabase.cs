using System.Data;
using MySqlConnector;

// Compile-time MySQL backend (enabled when DatabaseProvider=MySql in backend/database.props).
sealed class MySqlDatabase : ICampusDatabase {
    readonly MySqlConnection connection;
    MySqlTransaction? currentTx;

    public MySqlDatabase(string connectionString) {
        if (string.IsNullOrWhiteSpace(connectionString))
            throw new InvalidOperationException("未配置 MySQL 连接字符串（请设置 CAMPUS_MYSQL_CONNECTION 或 appsettings.json 中的 ConnectionStrings:MySql）");
        connection = new MySqlConnection(connectionString);
        connection.Open();
    }

    public void Dispose() {
        currentTx?.Dispose();
        connection.Dispose();
    }

    void EnsureOpen() {
        if (connection.State != ConnectionState.Open) connection.Open();
    }

    public void EnsureSchema() {
        Transaction(true, () => {
            Execute("""
                CREATE TABLE IF NOT EXISTS Users (
                    Name VARCHAR(64) PRIMARY KEY,
                    Role VARCHAR(32) NOT NULL,
                    RealName VARCHAR(128) NOT NULL,
                    Code VARCHAR(64) NOT NULL,
                    ClassId VARCHAR(64) NOT NULL,
                    Phone VARCHAR(32) NOT NULL DEFAULT '',
                    Salt VARCHAR(128) NOT NULL,
                    Hash VARCHAR(128) NOT NULL
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS Buildings (
                    Id VARCHAR(64) PRIMARY KEY,
                    Name VARCHAR(128) NOT NULL,
                    Kind VARCHAR(64) NOT NULL,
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
                    Name VARCHAR(64) NOT NULL,
                    Capacity INT NOT NULL,
                    Kind VARCHAR(64) NOT NULL,
                    Equipment VARCHAR(300) NOT NULL,
                    UNIQUE KEY UQ_Building_Room (Building, Name),
                    CONSTRAINT FK_Rooms_Buildings FOREIGN KEY (Building) REFERENCES Buildings(Id)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS Classes (
                    Id VARCHAR(64) PRIMARY KEY,
                    Name VARCHAR(128) NOT NULL,
                    Grade VARCHAR(64) NOT NULL,
                    Department VARCHAR(128) NOT NULL
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS Courses (
                    Id VARCHAR(64) PRIMARY KEY,
                    Room VARCHAR(64) NOT NULL,
                    Day INT NOT NULL,
                    Start INT NOT NULL,
                    End INT NOT NULL,
                    Name VARCHAR(300) NOT NULL,
                    ClassId VARCHAR(64) NOT NULL,
                    Teacher VARCHAR(300) NOT NULL,
                    KEY IDX_CourseSlots (Room, Day, Start, End),
                    CONSTRAINT FK_Courses_Rooms FOREIGN KEY (Room) REFERENCES Rooms(Id)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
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
                    KEY IDX_BookingSlots (Room, Date, Start, End),
                    CONSTRAINT FK_Bookings_Rooms FOREIGN KEY (Room) REFERENCES Rooms(Id),
                    CONSTRAINT FK_Bookings_Users FOREIGN KEY (Owner) REFERENCES Users(Name)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS Repairs (
                    Id VARCHAR(64) PRIMARY KEY,
                    Building VARCHAR(64) NOT NULL,
                    Room VARCHAR(64) NOT NULL,
                    Note VARCHAR(300) NOT NULL,
                    Owner VARCHAR(64) NOT NULL,
                    Created VARCHAR(64) NOT NULL,
                    Status VARCHAR(32) NOT NULL,
                    CONSTRAINT FK_Repairs_Buildings FOREIGN KEY (Building) REFERENCES Buildings(Id),
                    CONSTRAINT FK_Repairs_Users FOREIGN KEY (Owner) REFERENCES Users(Name)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            Execute("""
                CREATE TABLE IF NOT EXISTS Announcements (
                    Id VARCHAR(64) PRIMARY KEY,
                    Title VARCHAR(300) NOT NULL,
                    Body TEXT NOT NULL,
                    Author VARCHAR(64) NOT NULL,
                    Created VARCHAR(64) NOT NULL
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
                """);
            return true;
        });
    }

    public T Transaction<T>(bool write, Func<T> operation) {
        EnsureOpen();
        using var tx = connection.BeginTransaction(write ? IsolationLevel.ReadCommitted : IsolationLevel.RepeatableRead);
        currentTx = tx;
        try {
            var result = operation();
            tx.Commit();
            return result;
        } catch {
            tx.Rollback();
            throw;
        } finally {
            currentTx = null;
        }
    }

    MySqlCommand Prepare(string sql, object?[] args) {
        EnsureOpen();
        var cmd = connection.CreateCommand();
        cmd.Transaction = currentTx;
        cmd.CommandText = sql;
        for (int i = 0; i < args.Length; i++) {
            cmd.Parameters.AddWithValue($"@p{i}", RecordMapping<object>.Serialize(args[i]));
        }
        return cmd;
    }

    public void Execute(string sql, params object?[] args) {
        using var cmd = Prepare(sql, args);
        cmd.ExecuteNonQuery();
    }

    public List<T> Rows<T>(string table) {
        EnsureOpen();
        var rows = new List<T>();
        var fields = RecordMapping<T>.Fields;
        var cols = string.Join(",", fields.Select(f => $"`{f.Name}`"));
        using var cmd = connection.CreateCommand();
        cmd.Transaction = currentTx;
        cmd.CommandText = $"SELECT {cols} FROM `{table}`";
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

    public void Sync<T>(string table, List<T> before, List<T> after) where T : notnull {
        var fields = RecordMapping<T>.Properties;
        var key = fields[0].Name;
        var previous = before.ToDictionary(v => fields[0].GetValue(v)!);
        var cols = string.Join(",", fields.Select(f => $"`{f.Name}`"));
        var placeholders = string.Join(",", fields.Select((_, i) => $"@p{i}"));
        var updates = string.Join(",", fields.Skip(1).Select(f => $"`{f.Name}`=VALUES(`{f.Name}`)"));
        var sql = $"INSERT INTO `{table}` ({cols}) VALUES ({placeholders}) ON DUPLICATE KEY UPDATE {updates}";
        foreach (var record in after) {
            var id = fields[0].GetValue(record)!;
            if (previous.Remove(id, out var old) && EqualityComparer<T>.Default.Equals(old, record)) continue;
            Execute(sql, fields.Select(f => f.GetValue(record)).ToArray());
        }
        foreach (var id in previous.Keys) {
            Execute($"DELETE FROM `{table}` WHERE `{key}`=@p0", id);
        }
    }
}
