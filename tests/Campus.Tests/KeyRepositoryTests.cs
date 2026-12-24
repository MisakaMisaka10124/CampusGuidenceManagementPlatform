using System.Xml.Linq;
using Xunit;

public sealed class KeyRepositoryTests : IDisposable {
    readonly string dir = Path.Combine(Path.GetTempPath(), "campus-keys-" + Guid.NewGuid().ToString("N"));

    public void Dispose() {
        if (Directory.Exists(dir)) Directory.Delete(dir, true);
    }

    [Fact]
    public void CorruptKeyFailsLoudlyAtStartup() {
        Directory.CreateDirectory(dir);
        File.WriteAllText(Path.Combine(dir, "key-broken.xml"), "<key><unclosed>");

        var ex = Assert.Throws<InvalidOperationException>(() => new CampusKeyRepository(dir));
        Assert.Contains("key-broken.xml", ex.Message);
    }

    [Fact]
    public void OrphanTempFilesAreRemovedAndValidKeysKept() {
        Directory.CreateDirectory(dir);
        File.WriteAllText(Path.Combine(dir, "key-a.xml.tmp"), "<key");
        var repo = new CampusKeyRepository(dir);
        repo.StoreElement(new XElement("key", new XAttribute("id", "a")), "key-a");

        Assert.False(File.Exists(Path.Combine(dir, "key-a.xml.tmp")));
        var keys = repo.GetAllElements();
        Assert.Single(keys);
        Assert.Equal("a", keys.First().Attribute("id")?.Value);
    }
}
