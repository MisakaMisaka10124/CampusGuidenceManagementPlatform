using Xunit;

public sealed class NavigationDataTests {
    [Fact]
    public void MissingMetaFallsBackToDefault() {
        var s = new State();
        Assert.Same(CampusNavigationData.Default, CampusNavigationData.For(s));
    }

    [Fact]
    public void ValidMetaIsUsed() {
        var s = new State();
        s.SetMeta(CampusNavigationData.MetaKey,
            """{"entrances":{"main":[0,0]},"assemblyPoints":[{"id":"gate","name":"南门","x":10,"z":20}]}""");
        var d = CampusNavigationData.For(s);
        Assert.Equal("gate", Assert.Single(d.AssemblyPoints).Id);
        Assert.Equal([0.0, 0.0], d.Entrances["main"]);
    }

    [Theory]
    [InlineData("not json")]
    [InlineData("""{"entrances":{},"assemblyPoints":[]}""")]
    [InlineData("""{"entrances":{"main":[9999,0]},"assemblyPoints":[{"id":"a","name":"A","x":0,"z":0}]}""")]
    [InlineData("""{"entrances":{},"assemblyPoints":[{"id":"a","name":"A","x":0,"z":0},{"id":"a","name":"B","x":1,"z":1}]}""")]
    [InlineData("""{"entrances":{},"assemblyPoints":[null]}""")]
    [InlineData("""{"entrances":{"main":null},"assemblyPoints":[{"id":"a","name":"A","x":0,"z":0}]}""")]
    public void InvalidMetaIsRejected(string raw) {
        Assert.Null(CampusNavigationData.Parse(raw));
    }
}
