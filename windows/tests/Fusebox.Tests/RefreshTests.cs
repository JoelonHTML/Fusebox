using Fusebox.Core.Docked;

public class RefreshTests
{
    static readonly RefreshMode Now = new(2560, 1440, 32, 60);

    [Fact]
    public void Highest_rate_at_the_same_size()
    {
        RefreshMode[] modes = [Now, Now with { Hz = 120 }, Now with { Hz = 144 }, Now with { Hz = 240, Interlaced = true }, Now with { Bits = 16, Hz = 200 }, new(1920, 1080, 32, 240)];
        Assert.Equal(144, RefreshMath.Pick(modes, Now));
        Assert.Null(RefreshMath.Pick(modes, Now with { Hz = 144 }));
        Assert.Null(RefreshMath.Pick([], Now));
    }

    [Fact]
    public void Rounded_rates_are_the_same()
    {
        Assert.Null(RefreshMath.Pick([Now], Now with { Hz = 59 }));
        Assert.Null(RefreshMath.Pick([Now with { Hz = 144 }], Now with { Hz = 143 }));
    }

    [Fact]
    public void No_endless_switching_when_the_picture_drops()
    {
        var t = new DateTime(2026, 12, 22, 10, 0, 0);
        Assert.True(RefreshMath.TooSoon(t, t.AddSeconds(5)));
        Assert.False(RefreshMath.TooSoon(t, t.AddMinutes(2)));
        Assert.False(RefreshMath.TooSoon(null, t));
    }
}
