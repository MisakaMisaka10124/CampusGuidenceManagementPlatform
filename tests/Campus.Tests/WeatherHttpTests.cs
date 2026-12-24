using System.Net;
using System.Net.Sockets;
using System.Text;
using Xunit;

public class WeatherHttpTests {
    [Fact]
    public async Task LoopbackTargetIsRefusedBeforeConnecting() {
        using var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        int port = ((IPEndPoint)listener.LocalEndpoint).Port;
        using var http = new HttpClient(CampusWeatherService.CreateHandler());

        var ex = await Assert.ThrowsAsync<HttpRequestException>(() => http.GetAsync($"http://127.0.0.1:{port}/"));
        Assert.Contains("拒绝连接内网或本机地址", ex.Message);
        Assert.False(listener.Pending());
    }

    [Fact]
    public async Task RedirectIsNotFollowed() {
        using var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        int port = ((IPEndPoint)listener.LocalEndpoint).Port;
        var server = Task.Run(async () => {
            using var client = await listener.AcceptTcpClientAsync();
            var stream = client.GetStream();
            var buffer = new byte[4096];
            _ = await stream.ReadAsync(buffer);
            var reply = "HTTP/1.1 302 Found\r\nLocation: http://169.254.169.254/latest/meta-data\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
            await stream.WriteAsync(Encoding.ASCII.GetBytes(reply));
        });

        var handler = CampusWeatherService.CreateHandler();
        // 去掉公网校验只为连上本机测试桩，验证的是重定向策略本身
        handler.ConnectCallback = null;
        using var http = new HttpClient(handler);
        using var resp = await http.GetAsync($"http://127.0.0.1:{port}/");
        await server;

        Assert.Equal(HttpStatusCode.Found, resp.StatusCode);
        Assert.False(resp.IsSuccessStatusCode);
    }
}

public class WeatherLocationTests {
    [Fact]
    public void DefaultsToHarbinWhenNothingConfigured() {
        if (Environment.GetEnvironmentVariable("CAMPUS_WEATHER_LAT") != null) return;
        var loc = new State().WeatherLocation;
        Assert.Equal(NetworkConfig.DefaultWeatherLat, loc.Lat);
        Assert.Equal(NetworkConfig.DefaultWeatherLon, loc.Lon);
        Assert.Equal("哈尔滨", loc.City);
    }

    [Fact]
    public void AdminConfiguredLocationWins() {
        var s = new State();
        s.SetMeta("ops.weatherLat", "31.23");
        s.SetMeta("ops.weatherLon", "121.47");
        s.SetMeta("ops.weatherCity", "上海");
        Assert.Equal(new WeatherLocation(31.23, 121.47, "上海"), s.WeatherLocation);
    }

    [Fact]
    public void OutOfRangeCoordinatesFallBackToDefault() {
        var s = new State();
        s.SetMeta("ops.weatherLat", "200");
        s.SetMeta("ops.weatherLon", "121.47");
        Assert.Equal(NetworkConfig.DefaultWeatherLat, s.WeatherLocation.Lat);
    }
}
