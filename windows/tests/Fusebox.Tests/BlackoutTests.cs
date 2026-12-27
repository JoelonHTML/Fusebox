using Fusebox.Core.Brightness;
using Fusebox.Core.Settings;

public class BlackoutTests
{
    [Fact]
    public void Every_screen_goes_black_unless_skipped()
    {
        Assert.Equal(new[] { "a", "b" }, BlackoutMath.Targets(new[] { "a", "b" }, ""));
        Assert.Equal(new[] { "b" }, BlackoutMath.Targets(new[] { "a", "b" }, "a"));
        Assert.Empty(BlackoutMath.Targets(new[] { "a" }, "a;b"));
    }

    [Fact]
    public void Switching_a_screen_updates_the_skip_list()
    {
        string s = BlackoutMath.SetBlack("", "b", false);
        Assert.Equal("b", s);
        s = BlackoutMath.SetBlack(s, "a", false);
        Assert.Equal("a;b", s);
        Assert.False(BlackoutMath.GoesBlack(s, "a"));
        s = BlackoutMath.SetBlack(s, "a", true);
        Assert.Equal("b", s);
        Assert.True(BlackoutMath.GoesBlack(s, "a"));
        Assert.True(BlackoutMath.GoesBlack(s, "new screen"));
    }

    [Fact]
    public void Black_screen_shortcuts_start_off()
    {
        foreach (var p in new[] { "blackToggle", "blackOn", "blackOff" })
        {
            Assert.True(PrefTable.Known(p + "Code"), p);
            Assert.True(PrefTable.Known(p + "Mods"), p);
            Assert.True(PrefTable.Known(p + "Label"), p);
        }
        Assert.Equal(-1L, PrefTable.All.First(x => x.Key == "blackToggleCode").Default);
        Assert.Equal(PrefScope.Local, PrefTable.All.First(x => x.Key == "blackSkip").Scope);
    }

    [Fact]
    public void Way_back_only_after_a_click_with_everything_black_and_no_shortcut()
    {
        Assert.True(BlackoutMath.NeedsWayBack(fromUi: true, screens: 1, black: 1, shortcutWorks: false));
        Assert.False(BlackoutMath.NeedsWayBack(fromUi: true, screens: 2, black: 1, shortcutWorks: false));   // one screen stays on
        Assert.False(BlackoutMath.NeedsWayBack(fromUi: true, screens: 1, black: 1, shortcutWorks: true));
        Assert.False(BlackoutMath.NeedsWayBack(fromUi: false, screens: 1, black: 1, shortcutWorks: false));  // shortcut or --black
    }

    [Fact]
    public void Command_line_for_a_stream_deck()
    {
        Assert.Equal("on", BlackoutMath.Command(["C:\\Fusebox\\Fusebox.exe", "--black", "on"]));
        Assert.Equal("off", BlackoutMath.Command(["--black=OFF"]));
        Assert.Equal("off", BlackoutMath.Command(["--black", "uit"]));
        Assert.Equal("toggle", BlackoutMath.Command(["--black"]));
        Assert.Equal("toggle", BlackoutMath.Command(["--black", "toggle"]));
        Assert.Null(BlackoutMath.Command(["--wait-pid", "12"]));
        Assert.Equal("on", BlackoutMath.Command(["--wait-pid", "12", "--background", "--black", "on"]));   // after an update
        Assert.Null(BlackoutMath.Command([]));
    }
}
