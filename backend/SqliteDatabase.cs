using System.Globalization;
using System.Reflection;
using System.Runtime.InteropServices;

// Use the SQLite runtime shipped with macOS, Windows and most Linux distributions.
sealed class SqliteDatabase : ICampusDatabase {
    const int Row = 100, Done = 101;
    readonly IntPtr connection;
    static SqliteDatabase() {
        NativeLibrary.SetDllImportResolver(typeof(SqliteDatabase).Assembly,(name,_,_) =>
            name=="campus_sqlite" ? NativeLibrary.Load(OperatingSystem.IsWindows()?"winsqlite3.dll":OperatingSystem.IsMacOS()?"/usr/lib/libsqlite3.dylib":"libsqlite3.so.0"):IntPtr.Zero);
    }
    public SqliteDatabase(string path) {
        int result=Native.sqlite3_open_v2(path,out connection,2|4|0x10000,IntPtr.Zero);
        if(result!=0)throw new IOException("无法打开校园数据库");
        Check(Native.sqlite3_busy_timeout(connection,10000));
    }
    public void Dispose()=>Native.sqlite3_close_v2(connection);
    void Check(int code) {
        if(code!=0) throw new IOException(Marshal.PtrToStringUTF8(Native.sqlite3_errmsg(connection)));
    }
    public void EnsureSchema() {
        Execute("PRAGMA foreign_keys=ON");
        Execute("PRAGMA journal_mode=WAL");
        Transaction(true, () => {
            Execute("CREATE TABLE IF NOT EXISTS Users (Name TEXT PRIMARY KEY, Role TEXT NOT NULL, RealName TEXT NOT NULL, Code TEXT NOT NULL, ClassId TEXT NOT NULL, Phone TEXT NOT NULL DEFAULT '', Salt TEXT NOT NULL, Hash TEXT NOT NULL)");
            bool hasPhone = false;
            Statement("PRAGMA table_info(Users)", [], stmt => {
                if (Marshal.PtrToStringUTF8(Native.sqlite3_column_text(stmt, 1)) == "Phone") hasPhone = true;
            });
            if (!hasPhone) {
                Execute("ALTER TABLE Users ADD COLUMN Phone TEXT NOT NULL DEFAULT ''");
                Execute("UPDATE Users SET Phone='13800138001' WHERE Name='teacher01' AND Phone=''");
                Execute("UPDATE Users SET Phone='13900139001' WHERE Name='student01' AND Phone=''");
            }
            Execute("CREATE TABLE IF NOT EXISTS Buildings (Id TEXT PRIMARY KEY,Name TEXT NOT NULL,Kind TEXT NOT NULL,Floors INTEGER NOT NULL,X REAL NOT NULL,Z REAL NOT NULL)");
            Execute("CREATE TABLE IF NOT EXISTS Rooms (Id TEXT PRIMARY KEY,Building TEXT NOT NULL REFERENCES Buildings(Id),Floor INTEGER NOT NULL,Name TEXT NOT NULL,Capacity INTEGER NOT NULL,Kind TEXT NOT NULL,Equipment TEXT NOT NULL,UNIQUE(Building,Name))");
            Execute("CREATE TABLE IF NOT EXISTS Classes (Id TEXT PRIMARY KEY, Name TEXT NOT NULL, Grade TEXT NOT NULL, Department TEXT NOT NULL)");
            Execute("CREATE TABLE IF NOT EXISTS Courses (Id TEXT PRIMARY KEY,Room TEXT NOT NULL REFERENCES Rooms(Id),Day INTEGER NOT NULL,Start INTEGER NOT NULL,End INTEGER NOT NULL,Name TEXT NOT NULL,ClassId TEXT NOT NULL,Teacher TEXT NOT NULL)");
            Execute("CREATE TABLE IF NOT EXISTS Bookings (Id TEXT PRIMARY KEY,Room TEXT NOT NULL REFERENCES Rooms(Id),Date TEXT NOT NULL,Start INTEGER NOT NULL,End INTEGER NOT NULL,Purpose TEXT NOT NULL,Owner TEXT NOT NULL REFERENCES Users(Name),Status TEXT NOT NULL)");
            Execute("CREATE TABLE IF NOT EXISTS Repairs (Id TEXT PRIMARY KEY,Building TEXT NOT NULL REFERENCES Buildings(Id),Room TEXT NOT NULL,Note TEXT NOT NULL,Owner TEXT NOT NULL REFERENCES Users(Name),Created TEXT NOT NULL,Status TEXT NOT NULL)");
            Execute("CREATE TABLE IF NOT EXISTS Announcements (Id TEXT PRIMARY KEY, Title TEXT NOT NULL, Body TEXT NOT NULL, Author TEXT NOT NULL, Created TEXT NOT NULL)");
            Execute("CREATE INDEX IF NOT EXISTS BookingSlots ON Bookings(Room,Date,Start,End)");
            Execute("CREATE INDEX IF NOT EXISTS CourseSlots ON Courses(Room,Day,Start,End)");
            return true;
        });
    }

    public T Transaction<T>(bool write,Func<T> operation) {
        Execute(write?"BEGIN IMMEDIATE":"BEGIN");
        try {var result=operation(); Execute("COMMIT");return result;}
        catch {Execute("ROLLBACK");throw;}
    }
    void Statement(string sql,IReadOnlyList<object?> args,Action<IntPtr>? read=null) {
        Check(Native.sqlite3_prepare_v2(connection,sql,-1,out var stmt,IntPtr.Zero));
        try {
            for(int i=0;i<args.Count;i++){
                string value=args[i] switch {
                    DateOnly d=>d.ToString("yyyy-MM-dd",CultureInfo.InvariantCulture),
                    DateTimeOffset d=>d.ToString("O",CultureInfo.InvariantCulture),
                    IFormattable v=>v.ToString(null,CultureInfo.InvariantCulture),
                    string s=>s,_=>throw new InvalidDataException("字段不能为空")
                };
                Check(Native.sqlite3_bind_text(stmt,i+1,value,-1,new IntPtr(-1)));
            }
            int status;
            while((status=Native.sqlite3_step(stmt))==Row)read?.Invoke(stmt);
            if(status!=Done)Check(status);
        } finally {Native.sqlite3_finalize(stmt);}
    }
    public void Execute(string sql,params object?[] args)=>Statement(sql,args);
    // Record constructor parameters match the schema's column names.
    static class Mapping<T> {
        public static readonly ConstructorInfo Constructor=typeof(T).GetConstructors().Single();
        public static readonly ParameterInfo[] Fields=Constructor.GetParameters();
        public static readonly PropertyInfo[] Properties=Fields.Select(p=>typeof(T).GetProperty(p.Name!)!).ToArray();
        public static readonly string Columns=string.Join(",",Fields.Select(f=>f.Name));
    }
    public List<T> Rows<T>(string table) {
        var rows=new List<T>();var fields=Mapping<T>.Fields;
        Statement($"SELECT {Mapping<T>.Columns} FROM {table} ORDER BY rowid",[],stmt=>{
            var values=new object[fields.Length];
            for(int i=0;i<values.Length;i++){
                var s=Marshal.PtrToStringUTF8(Native.sqlite3_column_text(stmt,i))!;
                var type=fields[i].ParameterType;
                values[i]=type==typeof(DateOnly)?DateOnly.ParseExact(s,"yyyy-MM-dd",CultureInfo.InvariantCulture):
                    type==typeof(DateTimeOffset)?DateTimeOffset.Parse(s,CultureInfo.InvariantCulture):
                    type==typeof(Guid)?Guid.Parse(s):Convert.ChangeType(s,type,CultureInfo.InvariantCulture);
            }
            rows.Add((T)Mapping<T>.Constructor.Invoke(values));
        });
        return rows;
    }
    public void Sync<T>(string table,List<T> before,List<T> after) where T:notnull {
        var fields=Mapping<T>.Properties;var key=fields[0].Name;
        var previous=before.ToDictionary(v=>fields[0].GetValue(v)!);
        var changed=string.Join(",",fields.Skip(1).Select(f=>$"{f.Name}=excluded.{f.Name}"));
        var sql=$"INSERT INTO {table} ({Mapping<T>.Columns}) VALUES ({string.Join(",",fields.Select(_=>"?"))}) ON CONFLICT({key}) DO UPDATE SET {changed}";
        foreach(var record in after) {
            var id=fields[0].GetValue(record)!;
            if(previous.Remove(id,out var old)&&EqualityComparer<T>.Default.Equals(old,record))continue;
            Execute(sql,fields.Select(f=>f.GetValue(record)).ToArray());
        }
        foreach(var id in previous.Keys)Execute($"DELETE FROM {table} WHERE {key}=?",id);
    }
    static class Native {
        const string Lib="campus_sqlite";
        [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)]internal static extern int sqlite3_open_v2([MarshalAs(UnmanagedType.LPUTF8Str)]string path,out IntPtr db,int flags,IntPtr vfs);
        [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)]internal static extern int sqlite3_close_v2(IntPtr db);
        [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)]internal static extern int sqlite3_busy_timeout(IntPtr db,int ms);
        [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)]internal static extern int sqlite3_prepare_v2(IntPtr db,[MarshalAs(UnmanagedType.LPUTF8Str)]string sql,int bytes,out IntPtr stmt,IntPtr tail);
        [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)]internal static extern int sqlite3_bind_text(IntPtr stmt,int index,[MarshalAs(UnmanagedType.LPUTF8Str)]string value,int length,IntPtr destroy);
        [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)]internal static extern int sqlite3_step(IntPtr stmt);
        [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)]internal static extern int sqlite3_finalize(IntPtr stmt);
        [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)]internal static extern IntPtr sqlite3_column_text(IntPtr stmt,int col);
        [DllImport(Lib,CallingConvention=CallingConvention.Cdecl)]internal static extern IntPtr sqlite3_errmsg(IntPtr db);
    }
}
