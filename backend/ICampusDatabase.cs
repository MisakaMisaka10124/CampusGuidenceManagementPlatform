using System.Globalization;
using System.Reflection;

sealed class ConflictDataException(string message) : Exception(message);

interface ICampusDatabase : IDisposable {
    void EnsureSchema();
    T Transaction<T>(bool write, Func<T> operation);
    void Execute(string sql, params object?[] args);
    List<T> Rows<T>(string table);
    void Sync<T>(string table, List<T> before, List<T> after) where T : notnull;
    void DeleteIds<T>(string table, IEnumerable<object> ids) where T : notnull;
    bool SupportsFileSnapshot => false;
    void CreateSnapshot(string destPath) => throw new NotSupportedException("当前数据库驱动不支持 SQLite 文件快照");
}

static class RecordMapping<T> {
    public static readonly ConstructorInfo Constructor = typeof(T).GetConstructors().Single();
    public static readonly ParameterInfo[] Fields = Constructor.GetParameters();
    public static readonly PropertyInfo[] Properties = Fields.Select(p => typeof(T).GetProperty(p.Name!)!).ToArray();
    public static readonly string Columns = string.Join(",", Fields.Select(f => f.Name));

    public static string Serialize(object? arg) => arg switch {
        bool b => b ? "1" : "0",
        DateOnly d => d.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
        DateTimeOffset d => d.ToString("O", CultureInfo.InvariantCulture),
        IFormattable v => v.ToString(null, CultureInfo.InvariantCulture),
        string s => s,
        _ => throw new InvalidDataException("字段不能为空"),
    };

    public static object ParseValue(string s, Type type) =>
        type == typeof(bool) ? (s == "1" || (bool.TryParse(s, out var bv) && bv)) :
        type == typeof(DateOnly) ? (DateOnly.TryParseExact(s, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var dv) ? dv : DateOnly.FromDateTime(DateTime.UtcNow)) :
        type == typeof(DateTimeOffset) ? (DateTimeOffset.TryParse(s, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var dto) ? dto : DateTimeOffset.UtcNow) :
        type == typeof(Guid) ? Guid.Parse(s) :
        Convert.ChangeType(s, type, CultureInfo.InvariantCulture);
}
