using System.Net;
using Xunit;

public class NetworkConfigTests {
    [Theory]
    [InlineData("127.0.0.1")]
    [InlineData("10.0.0.8")]
    [InlineData("192.168.1.1")]
    [InlineData("169.254.169.254")]
    [InlineData("::1")]
    [InlineData("fd00::1")]
    public void PrivateAddressesAreRejected(string ip) {
        Assert.True(NetworkConfig.IsPrivateAddress(IPAddress.Parse(ip)));
    }

    [Theory]
    [InlineData("1.1.1.1")]
    [InlineData("198.18.0.125")]
    [InlineData("2606:4700:4700::1111")]
    public void PublicAddressesAreAllowed(string ip) {
        Assert.False(NetworkConfig.IsPrivateAddress(IPAddress.Parse(ip)));
    }
}
