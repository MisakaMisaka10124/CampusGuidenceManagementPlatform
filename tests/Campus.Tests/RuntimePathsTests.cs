using Xunit;

public sealed class RuntimePathsTests : IDisposable {
    readonly string root = Path.Combine(Path.GetTempPath(), "campus-paths-" + Guid.NewGuid().ToString("N"));

    public void Dispose() {
        if (Directory.Exists(root)) Directory.Delete(root, true);
    }

    string PackageBackendDir() {
        var backend = Path.Combine(root, "campus-server", "backend");
        var web = Path.Combine(root, "campus-server", "frontend", "build", "web");
        Directory.CreateDirectory(backend);
        Directory.CreateDirectory(web);
        File.WriteAllText(Path.Combine(web, "index.html"), "<html></html>");
        return backend;
    }

    [Fact]
    public void SingleFilePackageIgnoresWorkingDirectory() {
        var backend = PackageBackendDir();
        var unrelatedCwd = Path.Combine(root, "elsewhere");
        Directory.CreateDirectory(unrelatedCwd);

        Assert.True(RuntimePaths.IsSingleFile(backend));
        Assert.Equal(Path.Combine(backend, "data"), RuntimePaths.ResolveDataDirectory(null, backend));
        Assert.Equal(
            Path.GetFullPath(Path.Combine(root, "campus-server", "frontend", "build", "web")),
            RuntimePaths.ResolveWebRoot(null, unrelatedCwd, backend));
    }

    [Fact]
    public void ExplicitConfigurationWins() {
        var backend = PackageBackendDir();
        var custom = Path.Combine(root, "custom");
        Assert.Equal(custom, RuntimePaths.ResolveDataDirectory(custom, backend));
        Assert.Equal(custom, RuntimePaths.ResolveWebRoot(custom, backend, backend));
    }

    [Fact]
    public void DevelopmentKeepsWorkingDirectoryData() {
        var bin = Path.Combine(root, "bin");
        Directory.CreateDirectory(bin);
        File.WriteAllText(Path.Combine(bin, "Campus.dll"), "");
        Assert.False(RuntimePaths.IsSingleFile(bin));
        Assert.Equal(Path.GetFullPath("data"), RuntimePaths.ResolveDataDirectory(null, bin));
    }
}
