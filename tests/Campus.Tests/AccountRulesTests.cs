using Xunit;

public class AccountRulesTests {
    [Theory]
    [InlineData("张三", true)]
    [InlineData("Alice", true)]
    [InlineData("Alice Zhang", true)]
    [InlineData("张三1", false)]
    [InlineData("张_三", false)]
    [InlineData("", false)]
    public void PersonNameAllowsChineseOrEnglishOnly(string name, bool ok) {
        Assert.Equal(ok, Store.IsPersonName(name));
    }

    [Theory]
    [InlineData("13800138000", true)]
    [InlineData("19912345678", true)]
    [InlineData("12800138000", false)]
    [InlineData("1380013800", false)]
    [InlineData("138001380001", false)]
    public void MainlandMobileRequiresElevenDigits(string phone, bool ok) {
        Assert.Equal(ok, Store.IsMainlandMobile(phone));
    }

    [Theory]
    [InlineData("abc123", true)]
    [InlineData("A1!@#xyz", true)]
    [InlineData("abcdef", false)]
    [InlineData("12345678", false)]
    [InlineData("", false)]
    public void PasswordRequiresLetterAndDigit(string password, bool ok) {
        Assert.Equal(ok, Store.HasLetterAndDigit(password));
    }
}
