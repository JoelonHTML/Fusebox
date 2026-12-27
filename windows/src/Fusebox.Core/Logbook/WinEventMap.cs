using System.Globalization;
using System.Net;
using System.Text.RegularExpressions;

namespace Fusebox.Core.Logbook;

/// <summary>
/// Which Windows Event Log entries go into the program log and how: read in Fusebox.Platform (wevtapi), mapped here from the event's XML so
/// it can be tested anywhere. Application: Application Error 1000 (crash), Application Hang 1002. System: Kernel-Power 41 and EventLog 6008
/// (unexpected restart), EventLog 6005 (PC started), User32 1074 (shut down or restarted, by whom), Kernel-Power 42 (sleep),
/// Power-Troubleshooter 1 (wake), Display 4101 (graphics driver restarted), WindowsUpdateClient 19 (update installed).
/// </summary>
public static partial class WinEventMap
{
    /// <summary>The XPath queries per channel, from <paramref name="sinceUtc"/>.</summary>
    public static IReadOnlyList<(string Channel, string Query)> Queries(DateTime sinceUtc)
    {
        string since = sinceUtc.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", CultureInfo.InvariantCulture);
        string time = $"TimeCreated[@SystemTime>='{since}']";
        return
        [
            ("Application", $"*[System[Provider[@Name='Application Error' or @Name='Application Hang'] and (EventID=1000 or EventID=1002) and {time}]]"),
            ("System", $"*[System[(EventID=41 or EventID=42 or EventID=6008 or EventID=6005 or EventID=1074 or EventID=1 or EventID=4101 or EventID=19) and {time}]]"),
        ];
    }

    [GeneratedRegex("<Provider [^>]*Name=['\"]([^'\"]+)['\"]")]
    private static partial Regex ProviderRx();
    [GeneratedRegex("<EventID[^>]*>(\\d+)</EventID>")]
    private static partial Regex IdRx();
    [GeneratedRegex("<TimeCreated [^>]*SystemTime=['\"]([^'\"]+)['\"]")]
    private static partial Regex TimeRx();
    [GeneratedRegex("<Data(?: [^>]*)?>([^<]*)</Data>")]
    private static partial Regex DataRx();

    /// <summary>The log line for one event (rendered as XML), or null when it isn't one we keep.</summary>
    public static LogEvent? FromXml(string xml)
    {
        var p = ProviderRx().Match(xml);
        var i = IdRx().Match(xml);
        var t = TimeRx().Match(xml);
        if (!p.Success || !i.Success || !t.Success) return null;
        if (!DateTime.TryParse(t.Groups[1].Value, CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal, out var utc)) return null;
        var data = DataRx().Matches(xml).Select(m => WebUtility.HtmlDecode(m.Groups[1].Value).Trim()).ToList();
        return Map(p.Groups[1].Value, int.Parse(i.Groups[1].Value, CultureInfo.InvariantCulture), utc.ToLocalTime(), data);
    }

    /// <summary>"C:\Program Files\nodejs\node.exe" → "node.exe".</summary>
    public static string FileName(string s)
    {
        s = s.Trim().Trim('"');
        // User32 1074: "C:\Windows\system32\wininit.exe (PC-NAME)": never the computer name. Only at the end: "Program Files (x86)" stays.
        if (s.EndsWith(')') && s.LastIndexOf(" (", StringComparison.Ordinal) is > 0 and var pc) s = s[..pc];
        int k = s.LastIndexOfAny(['\\', '/']);
        return k >= 0 ? s[(k + 1)..] : s;
    }

    public static LogEvent? Map(string provider, int id, DateTime time, IReadOnlyList<string> data)
    {
        string first = data.Count > 0 ? data[0] : "";
        bool P(string name) => provider.Equals(name, StringComparison.OrdinalIgnoreCase);
        return (provider, id) switch
        {
            _ when P("Application Error") && id == 1000 => new LogEvent(time, 2, LogKinds.Crash, FileName(first), data.Count > 3 ? "module " + FileName(data[3]) : ""),
            _ when P("Application Hang") && id == 1002 => new LogEvent(time, 1, LogKinds.Hang, FileName(first)),
            _ when P("Microsoft-Windows-Kernel-Power") && id == 41 => new LogEvent(time, 2, LogKinds.Unexpected, "", "Kernel-Power 41"),
            _ when P("EventLog") && id == 6008 => new LogEvent(time, 2, LogKinds.Unexpected, "", "EventLog 6008"),
            _ when P("EventLog") && id == 6005 => new LogEvent(time, 0, LogKinds.PcStart),
            _ when P("User32") && id == 1074 => new LogEvent(time, 0, LogKinds.Shutdown, FileName(first), data.Count > 4 ? data[4] : ""),
            _ when P("Microsoft-Windows-Kernel-Power") && id == 42 => new LogEvent(time, 0, LogKinds.Sleep),
            _ when P("Microsoft-Windows-Power-Troubleshooter") && id == 1 => new LogEvent(time, 0, LogKinds.Wake),
            _ when P("Display") && id == 4101 => new LogEvent(time, 1, LogKinds.DisplayReset, "", FileName(first)),
            _ when P("Microsoft-Windows-WindowsUpdateClient") && id == 19 => new LogEvent(time, 0, LogKinds.Update, "", first),
            _ => null,
        };
    }
}
