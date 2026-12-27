namespace Fusebox.Core.Brightness;

/// <summary>How a screen's brightness is changed: the laptop's own backlight, the monitor itself over DDC/CI, or a dark layer over it.</summary>
public enum ScreenKind { Builtin, Ddc, Overlay }

/// <summary>One screen in the brightness panel. <see cref="Own"/> is its own level; what you see is Own × master / 100.</summary>
public sealed class BrightScreen(string key, string name, ScreenKind kind, int own)
{
    public string Key { get; } = key;
    public string Name { get; } = name;
    public ScreenKind Kind { get; } = kind;
    public int Own { get; set; } = own;
}

/// <summary>
/// The Mac's brightness logic (Sources/Helderheid.swift), without any Windows calls. "All screens" (master) is relative: a screen's real
/// level = its own level × master / 100. The screen sliders show the real level and move along with master; setting a screen higher
/// than master pulls master up, and the other screens keep their real level.
/// Prefs: brightnessMenu (on/off), brightMin (%), brightMaster, brightOwn ("key=60;key=80", dimmed screens), brightMethod ("key;key", always dim).
/// </summary>
public static class BrightnessMath
{
    /// <summary>Opacity of the dark layer for a real level 0–100: 100 % = clear, 0 % = 80 % black (never fully black: you must still see the slider).</summary>
    public static double Darkness(int level) => 0.8 * (1 - Math.Clamp(level, 0, 100) / 100.0);

    public static byte Alpha(int level) => (byte)Math.Round(Darkness(level) * 255);

    public static int Actual(BrightScreen s, int master) => s.Own * Math.Clamp(master, 0, 100) / 100;

    /// <summary>Own level from a real level (read from the screen, or asked with its slider). Rounded up, because <see cref="Actual"/> rounds
    /// down: together they give the same level back (rounding down twice lost a percent at every slider step).</summary>
    public static int OwnFromActual(int actual, int master)
    {
        int m = Math.Max(master, 1);
        return Math.Min(100, (Math.Clamp(actual, 0, 100) * 100 + m - 1) / m);
    }

    /// <summary>Lowest real level for backlight and DDC (setting 1–50, default 5); dimming may go to 0 because it never goes fully black.</summary>
    public static int Floor(long setting) => (int)Math.Clamp(setting <= 0 ? 5 : setting, 1, 50);

    /// <summary>The slider of one screen moved to real level <paramref name="v"/>. Returns the new master.</summary>
    public static int SetScreen(IReadOnlyList<BrightScreen> all, BrightScreen s, int v, int master)
    {
        v = Math.Clamp(v, 0, 100);
        if (v <= master && master > 0) { s.Own = OwnFromActual(v, master); return master; }
        foreach (var o in all) if (o != s) o.Own = OwnFromActual(Actual(o, master), v);
        s.Own = 100;
        return v;
    }

    /// <summary>DDC reports current and maximum; 0–100 %.</summary>
    public static int Percent(uint current, uint max) => max == 0 ? 0 : (int)Math.Clamp(current * 100 / max, 0, 100);

    /// <summary>Percent → DDC value with the monitor's own range.</summary>
    public static uint DdcValue(int pct, uint min, uint max) => max <= min ? (uint)Math.Clamp(pct, 0, 100) : min + (uint)Math.Round((max - min) * Math.Clamp(pct, 0, 100) / 100.0);

    public static Dictionary<string, int> ParseLevels(string s)
    {
        var d = new Dictionary<string, int>();
        foreach (var part in s.Split(';', StringSplitOptions.RemoveEmptyEntries))
        {
            int eq = part.LastIndexOf('=');
            if (eq > 0 && int.TryParse(part[(eq + 1)..], out var v)) d[part[..eq]] = Math.Clamp(v, 0, 100);
        }
        return d;
    }

    public static string FormatLevels(IEnumerable<KeyValuePair<string, int>> d) => string.Join(";", d.OrderBy(p => p.Key, StringComparer.Ordinal).Select(p => $"{p.Key}={p.Value}"));

    public static HashSet<string> ParseKeys(string s) => new(s.Split(';', StringSplitOptions.RemoveEmptyEntries), StringComparer.Ordinal);

    public static string FormatKeys(IEnumerable<string> keys) => string.Join(";", keys.Distinct().OrderBy(k => k, StringComparer.Ordinal));

    /// <summary>
    /// Stable key for a monitor from its device interface name ("\\?\DISPLAY#GSM5B7F#5&amp;12ab&amp;0&amp;UID4353#{e6f07b5f-…}"): the hardware id and
    /// the instance ("GSM5B7F#5&amp;12ab&amp;0&amp;UID4353"). Without such a name: the GDI device name ("\\.\DISPLAY2").
    /// </summary>
    public static string Key(string? interfaceName, string deviceName)
    {
        var p = (interfaceName ?? "").Split('#');
        return p.Length >= 3 && p[1].Length > 0 ? p[1] + "#" + p[2] : deviceName;
    }

    /// <summary>Hardware id ("GSM5B7F") of a key, or of a WMI instance name ("DISPLAY\BOE0A1B\4&amp;…_0"): to find the laptop panel among the screens.</summary>
    public static string HardwareId(string keyOrInstance)
    {
        if (keyOrInstance.Contains('#')) return keyOrInstance.Split('#')[0];
        var p = keyOrInstance.Split('\\');
        return p.Length >= 2 ? p[1] : keyOrInstance;
    }

    /// <summary>Monitor name from EDID-less device strings: "Generic PnP Monitor" etc. become "Screen n".</summary>
    public static string Name(string? friendly, int index, bool builtin)
    {
        if (builtin) return Strings.L("Laptop screen");
        var f = (friendly ?? "").Trim();
        return f.Length == 0 || f.StartsWith("Generic", StringComparison.OrdinalIgnoreCase) || f.Contains("PnP", StringComparison.OrdinalIgnoreCase)
            ? Strings.L("Screen %lld", index) : f;
    }
}
