namespace Fusebox.Core.Brightness;

/// <summary>
/// Black screen (Windows): which screens go black. Every screen does, except the ones in Prefs "blackSkip" (screen keys, "k;k"),
/// so a new screen (a projector plugged in later) goes black too.
/// </summary>
public static class BlackoutMath
{
    /// <summary>The keys of <paramref name="screens"/> that go black.</summary>
    public static List<string> Targets(IEnumerable<string> screens, string skip)
    {
        var s = BrightnessMath.ParseKeys(skip);
        return screens.Where(k => !s.Contains(k)).ToList();
    }

    /// <summary>"blackSkip" after switching one screen's "Goes black" on or off.</summary>
    public static string SetBlack(string skip, string key, bool black)
    {
        var s = BrightnessMath.ParseKeys(skip);
        if (black) s.Remove(key); else s.Add(key);
        return BrightnessMath.FormatKeys(s);
    }

    public static bool GoesBlack(string skip, string key) => !BrightnessMath.ParseKeys(skip).Contains(key);
}
