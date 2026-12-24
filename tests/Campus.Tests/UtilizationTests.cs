using Xunit;

public sealed class TeachingUtilizationTests {
    [Fact]
    public void WeekendExcludedAndAlternateWeeksCountHalf() {
        var minutes = TeachingUtilization.WeeklyMinutes([
            (1, 480, 570, 0),   // 周一 90 分钟，每周
            (2, 480, 570, 1),   // 周二 90 分钟，单周 → 45
            (6, 480, 570, 0),   // 周六不计
        ]);
        Assert.Equal(135, minutes);
    }

    [Fact]
    public void PctUsesFiveDaysOfEightHoursPerRoomAndCapsAt100() {
        Assert.Equal(0.0, TeachingUtilization.Pct(0, 1000));
        Assert.Equal(12.5, TeachingUtilization.Pct(2, 600));
        Assert.Equal(100.0, TeachingUtilization.Pct(1, 99999));
    }
}
