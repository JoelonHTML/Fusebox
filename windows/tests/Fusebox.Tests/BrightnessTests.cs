using Fusebox.Core.Brightness;

public class BrightnessTests
{
    [Fact]
    public void Darkness_never_goes_fully_black()
    {
        Assert.Equal(0, BrightnessMath.Darkness(100));
        Assert.Equal(0.8, BrightnessMath.Darkness(0), 6);
        Assert.Equal(0.4, BrightnessMath.Darkness(50), 6);
        Assert.Equal(204, BrightnessMath.Alpha(0));
        Assert.Equal(0, BrightnessMath.Alpha(150));
    }

    [Fact]
    public void Screen_follows_master_and_pulls_it_up()
    {
        var a = new BrightScreen("a", "A", ScreenKind.Ddc, 100);
        var b = new BrightScreen("b", "B", ScreenKind.Overlay, 50);
        var all = new[] { a, b };
        Assert.Equal(60, BrightnessMath.Actual(a, 60));
        Assert.Equal(30, BrightnessMath.Actual(b, 60));
        // below master: only its own level changes
        Assert.Equal(60, BrightnessMath.SetScreen(all, b, 45, 60));
        Assert.Equal(75, b.Own);
        // above master: master goes up, the other screen keeps its real level (60)
        Assert.Equal(90, BrightnessMath.SetScreen(all, b, 90, 60));
        Assert.Equal(100, b.Own);
        Assert.Equal(60, BrightnessMath.Actual(a, 90));
    }

    [Fact]
    public void Slider_gives_the_asked_level_and_dragging_leaves_the_others()
    {
        for (int master = 1; master <= 100; master++)
            for (int v = 0; v <= master; v++)
            {
                var s = new BrightScreen("s", "S", ScreenKind.Ddc, 100);
                Assert.Equal(master, BrightnessMath.SetScreen([s], s, v, master));
                Assert.Equal(v, BrightnessMath.Actual(s, master));
                Assert.Equal(v, BrightnessMath.Actual(new BrightScreen("t", "T", ScreenKind.Ddc, BrightnessMath.OwnFromActual(v, master)), master));
            }
        foreach (int level in new[] { 60, 40, 7, 0 })
        {
            var a = new BrightScreen("a", "A", ScreenKind.Ddc, 100);
            var b = new BrightScreen("b", "B", ScreenKind.Ddc, BrightnessMath.OwnFromActual(level, 60));
            int m = 60;
            for (int v = 61; v <= 100; v++) m = BrightnessMath.SetScreen([a, b], a, v, m);
            Assert.Equal(100, m);
            Assert.Equal(level, BrightnessMath.Actual(b, m));
        }
    }

    [Fact]
    public void Levels_and_keys_round_trip()
    {
        var d = BrightnessMath.ParseLevels("GSM1#x=40;DEL2#y=120;bad;=5");
        Assert.Equal(40, d["GSM1#x"]);
        Assert.Equal(100, d["DEL2#y"]);
        Assert.Equal(2, d.Count);
        Assert.Equal("DEL2#y=100;GSM1#x=40", BrightnessMath.FormatLevels(d));
        Assert.Equal("a;b", BrightnessMath.FormatKeys(BrightnessMath.ParseKeys("b;a;;b")));
    }

    [Fact]
    public void Keys_and_hardware_ids()
    {
        var key = BrightnessMath.Key(@"\\?\DISPLAY#BOE0A1B#4&2b5c&0&UID8388688#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}", @"\\.\DISPLAY1");
        Assert.Equal("BOE0A1B#4&2b5c&0&UID8388688", key);
        Assert.Equal(@"\\.\DISPLAY2", BrightnessMath.Key(null, @"\\.\DISPLAY2"));
        Assert.Equal("BOE0A1B", BrightnessMath.HardwareId(key));
        Assert.Equal("BOE0A1B", BrightnessMath.HardwareId(@"DISPLAY\BOE0A1B\4&2b5c&0&UID8388688_0"));
    }

    [Fact]
    public void Ddc_ranges_and_floor()
    {
        Assert.Equal(50, BrightnessMath.Percent(50, 100));
        Assert.Equal(0, BrightnessMath.Percent(5, 0));
        Assert.Equal(60u, BrightnessMath.DdcValue(60, 0, 100));
        Assert.Equal(15u, BrightnessMath.DdcValue(50, 10, 20));
        Assert.Equal(5, BrightnessMath.Floor(0));
        Assert.Equal(50, BrightnessMath.Floor(80));
    }
}

public class SunGlyphTests
{
    [Fact]
    public void Sun_has_a_solid_centre_rays_and_clear_corners()
    {
        var px = SunGlyph.Render(16, lightTaskbar: false);
        Assert.Equal(256, px.Length);
        Assert.Equal(0xFFu, px[8 * 16 + 8] >> 24);          // disc
        Assert.Equal(0u, px[0] >> 24);                      // corner
        Assert.True(px[8 * 16 + 14] >> 24 > 0);             // ray to the right
        Assert.Equal(0xFFFFFFu, px[8 * 16 + 8] & 0xFFFFFF);
        Assert.Equal(0x1A1A1Au, SunGlyph.Render(16, true)[8 * 16 + 8] & 0xFFFFFF);
    }
}
