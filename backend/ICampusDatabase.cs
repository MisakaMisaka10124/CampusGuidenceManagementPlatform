using System.Globalization;
using System.Reflection;

interface ICampusDatabase : IDisposable {
    void EnsureSchema();
    T Transaction<T>(bool write, Func<T> operation);
    void Execute(string sql, params object?[] args);
    List<T> Rows<T>(string table);
    void Sync<T>(string table, List<T> before, List<T> after) where T : notnull;
}

static class RecordMapping<T> {
    public static readonly ConstructorInfo Constructor = typeof(T).GetConstructors().Single();
    public static readonly ParameterInfo[] Fields = Constructor.GetParameters();
    public static readonly PropertyInfo[] Properties = Fields.Select(p => typeof(T).GetProperty(p.Name!)!).ToArray();
    public static readonly string Columns = string.Join(",", Fields.Select(f => f.Name));

    public static string Serialize(object? arg) => arg switch {
        DateOnly d => d.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
        DateTimeOffset d => d.ToString("O", CultureInfo.InvariantCulture),
        IFormattable v => v.ToString(null, CultureInfo.InvariantCulture),
        string s => s,
        _ => throw new InvalidDataException("字段不能为空"),
    };

    public static object ParseValue(string s, Type type) =>
        type == typeof(DateOnly) ? DateOnly.ParseExact(s, "yyyy-MM-dd", CultureInfo.InvariantCulture) :
        type == typeof(DateTimeOffset) ? DateTimeOffset.Parse(s, CultureInfo.InvariantCulture) :
        type == typeof(Guid) ? Guid.Parse(s) :
        Convert.ChangeType(s, type, CultureInfo.InvariantCulture);
}
