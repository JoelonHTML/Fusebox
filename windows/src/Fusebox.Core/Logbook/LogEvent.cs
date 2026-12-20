using System.Globalization;
using System.Text;
using static Fusebox.Core.Strings;

namespace Fusebox.Core.Logbook;

/// <summary>
/// One line of the program log (Windows): when, how serious (0 = information, 1 = worth a look, 2 = a problem), what happened (a fixed
/// English id, <see cref="LogKinds"/>), which program and a short detail ("CPU 92%", "3 min"). Stored in logboek-YYYY-MM-DD.csv next to the
/// other logs in Documents\Fusebox, so "Keep logs" and "Delete all logs" cover it too.
/// </summary>
public sealed record LogEvent(DateTime Time, int Level, string Kind, string Program = "", string Detail = "");

/// <summary>The kinds of log lines and their text in the app, the CSV export and the PDF.</summary>
public static class LogKinds
{
    public const string FuseboxStart = "fusebox-start", FuseboxStop = "fusebox-stop", PcStart = "pc-start", Shutdown = "shutdown",
        Unexpected = "unexpected-restart", Sleep = "sleep", Wake = "wake", ProgramStart = "program-start", ProgramStop = "program-stop",
        Crash = "program-crash", Hang = "program-hang", Busy = "busy", BusyEnd = "busy-end", MemoryFull = "memory-full", MemoryOk = "memory-ok",
        DiskLow = "disk-low", Offline = "offline", Online = "online", Grows = "program-grows", DisplayReset = "display-reset", Update = "update",
        BlackOn = "black-on", BlackOff = "black-off";

    public static string Text(string kind) => kind switch
    {
        FuseboxStart => L("Fusebox started"),
        FuseboxStop => L("Fusebox stopped"),
        PcStart => L("PC started"),
        Shutdown => L("PC shut down"),
        Unexpected => L("PC restarted unexpectedly"),
        Sleep => L("PC went to sleep"),
        Wake => L("PC woke up"),
        ProgramStart => L("Program opened"),
        ProgramStop => L("Program closed"),
        Crash => L("Program crashed"),
        Hang => L("Program stopped responding"),
        Busy => L("Processor busy"),
        BusyEnd => L("Processor calm again"),
        MemoryFull => L("Memory nearly full"),
        MemoryOk => L("Memory fine again"),
        DiskLow => L("Disk almost full"),
        Offline => L("Network connection lost"),
        Online => L("Network connection back"),
        Grows => L("Program keeps using more memory"),
        DisplayReset => L("Graphics driver restarted"),
        Update => L("Windows update installed"),
        BlackOn => L("Black screen on"),
        BlackOff => L("Black screen off"),
        _ => kind,
    };
}

/// <summary>logboek-YYYY-MM-DD.csv: write and read (Dutch column names like the other logs, a comma or line break in a field becomes a space).</summary>
public static class LogCsv
{
    public const string Prefix = "logboek";
    public const string Header = "tijd,niveau,soort,programma,detail\n";
    static readonly CultureInfo C = CultureInfo.InvariantCulture;

    static string Clean(string s) => s.Replace(',', ' ').Replace('\r', ' ').Replace('\n', ' ').Trim();

    public static string Line(LogEvent e) =>
        $"{CsvLog.Stamp(e.Time)},{e.Level.ToString(C)},{Clean(e.Kind)},{Clean(e.Program)},{Clean(e.Detail)}\n";

    public static string Lines(IEnumerable<LogEvent> events)
    {
        var sb = new StringBuilder();
        foreach (var e in events) sb.Append(Line(e));
        return sb.ToString();
    }

    public static List<LogEvent> Parse(string csv)
    {
        var list = new List<LogEvent>();
        foreach (var raw in csv.Split('\n'))
        {
            var line = raw.TrimEnd('\r');
            if (line.Length < 19 || line.StartsWith("tijd", StringComparison.Ordinal)) continue;
            var p = line.Split(',');
            if (p.Length < 3 || !DateTime.TryParseExact(p[0], "yyyy-MM-dd HH:mm:ss", C, DateTimeStyles.None, out var t)) continue;
            int.TryParse(p[1], NumberStyles.Integer, C, out int level);
            list.Add(new LogEvent(t, Math.Clamp(level, 0, 2), p[2], p.Length > 3 ? p[3] : "", p.Length > 4 ? string.Join(' ', p[4..]) : ""));
        }
        return list;
    }

    /// <summary>The log lines of the days from <paramref name="from"/> to <paramref name="to"/>, oldest first.</summary>
    public static List<LogEvent> Read(DateTime from, DateTime to, string? dir = null)
    {
        var all = new List<LogEvent>();
        for (var d = from.Date; d <= to.Date; d = d.AddDays(1))
        {
            try
            {
                var f = CsvLog.FileFor(d, Prefix, dir);
                if (File.Exists(f)) all.AddRange(Parse(File.ReadAllText(f)));
            }
            catch { }
        }
        return all.Where(e => e.Time >= from && e.Time <= to).OrderBy(e => e.Time).ToList();
    }

    /// <summary>The export: the log lines with readable text in the language of the app, plus the fixed id for spreadsheets.</summary>
    public const string ExportHeader = "tijd,niveau,soort,wat,programma,detail\n";

    public static string Export(IEnumerable<LogEvent> events)
    {
        var sb = new StringBuilder(ExportHeader);
        foreach (var e in events)
            sb.Append(CsvLog.Stamp(e.Time)).Append(',').Append(e.Level switch { >= 2 => "probleem", 1 => "let op", _ => "info" }).Append(',')
              .Append(Clean(e.Kind)).Append(',').Append(Clean(LogKinds.Text(e.Kind))).Append(',').Append(Clean(e.Program)).Append(',').Append(Clean(e.Detail)).Append('\n');
        return sb.ToString();
    }
}
