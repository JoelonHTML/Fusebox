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

    /// <summary>Turned on with the mouse (sun panel, tray menu) while every screen goes black and no shortcut turns it off again: whoever sits at
    /// this PC needs to see a way back.</summary>
    public static bool NeedsWayBack(bool fromUi, int screens, int black, bool shortcutWorks) => fromUi && !shortcutWorks && black >= screens;

    /// <summary>
    /// "Fusebox.exe --black on|off|toggle" (also "--black=on"): what a Stream Deck "Open" action or a script asks. A second start hands it
    /// to the running Fusebox. Null when the arguments don't ask for the black screen; "--black" alone = toggle.
    /// </summary>
    public static string? Command(IEnumerable<string> args)
    {
        var a = args.Select(x => x.Trim().Trim('"').ToLowerInvariant()).Where(x => x.Length > 0).ToList();
        for (int i = 0; i < a.Count; i++)
        {
            string? word = a[i] == "--black" ? (i + 1 < a.Count ? a[i + 1] : "toggle") : a[i].StartsWith("--black=", StringComparison.Ordinal) ? a[i][8..] : null;
            if (word == null) continue;
            return word switch { "on" or "aan" => "on", "off" or "uit" => "off", _ => "toggle" };
        }
        return null;
    }
}
