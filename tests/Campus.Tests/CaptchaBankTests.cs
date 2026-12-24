using System.Collections;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using Xunit;

public class CaptchaBankTests {
    const string Alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";

    static string Solve(string id) {
        var items = (IDictionary)typeof(CaptchaBank).GetField("items", BindingFlags.NonPublic | BindingFlags.Static)!.GetValue(null)!;
        var entry = items[id]!;
        var hash = (byte[])entry.GetType().GetProperty("Hash")!.GetValue(entry)!;
        Span<char> c = stackalloc char[4];
        foreach (var a in Alphabet) foreach (var b in Alphabet) foreach (var d in Alphabet) foreach (var e in Alphabet) {
            c[0] = a; c[1] = b; c[2] = d; c[3] = e;
            var s = new string(c);
            if (SHA256.HashData(Encoding.UTF8.GetBytes(s)).AsSpan().SequenceEqual(hash)) return s;
        }
        throw new InvalidOperationException("captcha not solvable");
    }

    [Fact]
    public void SameClientCookieAcceptedAfterIpChange() {
        var (id, _) = CaptchaBank.Issue("1.1.1.1", "cid-ip-change", "login", null);
        var code = Solve(id);
        Assert.True(CaptchaBank.VerifyAndConsume(id, code.ToLowerInvariant(), "2.2.2.2", "cid-ip-change", "login"));
    }

    [Fact]
    public void DifferentClientCookieRejected() {
        var (id, _) = CaptchaBank.Issue("1.1.1.1", "cid-owner", "login", null);
        var code = Solve(id);
        Assert.False(CaptchaBank.VerifyAndConsume(id, code, "1.1.1.1", "cid-other", "login"));
    }

    [Fact]
    public void WithoutClientCookieIpMustMatch() {
        var (id, _) = CaptchaBank.Issue("1.1.1.1", "", "login", null);
        var code = Solve(id);
        Assert.False(CaptchaBank.VerifyAndConsume(id, code, "2.2.2.2", "", "login"));

        var (id2, _) = CaptchaBank.Issue("1.1.1.1", "", "login", null);
        Assert.True(CaptchaBank.VerifyAndConsume(id2, Solve(id2), "1.1.1.1", "", "login"));
    }

    [Fact]
    public void OtherClientsOnSharedIpDoNotEvictCaptcha() {
        var (id, _) = CaptchaBank.Issue("9.9.9.9", "cid-first", "login", null);
        var code = Solve(id);
        for (int i = 0; i < 10; i++) CaptchaBank.Issue("9.9.9.9", $"cid-crowd-{i}", "login", null);
        Assert.True(CaptchaBank.VerifyAndConsume(id, code, "9.9.9.9", "cid-first", "login"));
    }
}
