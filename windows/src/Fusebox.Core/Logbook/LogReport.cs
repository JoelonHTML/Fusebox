using System.Globalization;
using System.Text;
using Fusebox.Core.Processes;
using Fusebox.Core.Reports;
using static Fusebox.Core.Strings;

namespace Fusebox.Core.Logbook;

/// <summary>Everything the program log report shows: the log lines, the minute log and the apps log of the period. Nothing new is measured.</summary>
public sealed record LogbookInput(DateTime From, DateTime To, DateTime Now, string PcLine, IReadOnlyList<LogEvent> Events,
    IReadOnlyList<CsvLog.Minute> Minutes, IReadOnlyList<AppsLog.Row> Apps);

/// <summary>The periods of the report and the export.</summary>
public static class LogPeriods
{
    public static readonly int[] Days = [1, 7, 30];
    public static string Title(int days) => days switch { 1 => L("Last 24 hours"), 7 => L("Last 7 days"), _ => L("Last 30 days") };
    public static (DateTime From, DateTime To) Range(int days, DateTime now) => (now.AddDays(-days), now);
}

/// <summary>
/// The numbers and the short advice of the program log: counted from the log lines (crashes, unexpected restarts, busy and full moments, lost
/// network) and the minute log (how long the PC was measured, the busiest program). The advice says what to do, at most six points.
/// </summary>
public static class LogAdvice
{
    static readonly CultureInfo C = CultureInfo.InvariantCulture;

    static int Count(LogbookInput x, string kind) => x.Events.Count(e => e.Kind == kind);

    /// <summary>"12 min" → 12; anything else 0.</summary>
    public static int MinutesOf(string detail)
    {
        var p = detail.Split(' ');
        return p.Length == 2 && p[1] == "min" && int.TryParse(p[0], NumberStyles.Integer, C, out int v) ? v : 0;
    }

    /// <summary>
    /// Total minutes of a kind of trouble: the end lines say how long it lasted. A period without one (still going on, or cut off because Fusebox
    /// or the PC stopped) counts the minutes that were measured until then, so not the time the PC was off or asleep.
    /// </summary>
    public static int TotalMinutes(LogbookInput x, string startKind, string endKind)
    {
        int sum = 0;
        DateTime? open = null;
        void Cut(DateTime until)
        {
            if (open is { } from) sum += x.Minutes.Count(m => m.Time > from && m.Time <= until);
            open = null;
        }
        foreach (var e in x.Events.OrderBy(e => e.Time))
            if (e.Kind == endKind) { sum += MinutesOf(e.Detail); open = null; }
            else if (e.Kind == startKind) { Cut(e.Time); open = e.Time; }
            else if (e.Kind is LogKinds.FuseboxStart or LogKinds.FuseboxStop) Cut(e.Time);
        Cut(x.To);
        return sum;
    }

    /// <summary>Average share of the whole PC per program over the measured minutes, highest first (Windows itself left out).</summary>
    public static List<(string Name, double Cpu)> TopCpu(LogbookInput x, int n = 6)
    {
        int minutes = Math.Max(1, x.Apps.Select(a => a.Time).Distinct().Count());
        return x.Apps.Where(a => a.Kind != "macos").GroupBy(a => a.App, StringComparer.OrdinalIgnoreCase)
            .Select(g => (g.Key, g.Sum(a => a.Cpu) / minutes)).Where(v => v.Item2 >= 0.1).OrderByDescending(v => v.Item2).Take(n).ToList();
    }

    public static List<Tile> Tiles(LogbookInput x)
    {
        int crashes = Count(x, LogKinds.Crash), hangs = Count(x, LogKinds.Hang), unexpected = Count(x, LogKinds.Unexpected);
        int busy = TotalMinutes(x, LogKinds.Busy, LogKinds.BusyEnd);
        int offline = TotalMinutes(x, LogKinds.Offline, LogKinds.Online);
        var disk = x.Minutes.OrderBy(m => m.Time).LastOrDefault(m => double.IsFinite(m.DiskFreeGb))?.DiskFreeGb ?? double.NaN;
        return
        [
            new(L("Measured"), Fmt.Duration(x.Minutes.Count), "", L("of the period")),
            new(L("Crashes"), (crashes + hangs).ToString(C), "", hangs > 0 ? L("%lld stopped responding", hangs) : ""),
            new(L("Unexpected restarts"), unexpected.ToString(C)),
            new(L("Processor busy"), Fmt.Duration(busy)),
            new(L("Network lost"), Fmt.Duration(offline)),
            new(L("Disk free"), double.IsFinite(disk) ? Math.Round(disk).ToString(C) : "–", double.IsFinite(disk) ? "GB" : ""),
        ];
    }

    /// <summary>The short advice: the most serious first, at most six points. Empty = everything ran fine.</summary>
    public static List<Mark> Marks(LogbookInput x)
    {
        var m = new List<Mark>();
        int unexpected = Count(x, LogKinds.Unexpected);
        if (unexpected > 0)
            m.Add(new(2, L("The PC restarted unexpectedly %lld×.", unexpected),
                L("Check the power: plug, power strip, a loose cable. A UPS helps when the power dips. Otherwise look at Windows updates and the drivers.")));
        foreach (var g in x.Events.Where(e => e.Kind == LogKinds.Crash && e.Program.Length > 0).GroupBy(e => e.Program, StringComparer.OrdinalIgnoreCase).OrderByDescending(g => g.Count()).Take(2))
            m.Add(new(g.Count() >= 2 ? 2 : 1, L("%@ crashed %lld×.", g.Key, g.Count()), L("Update %@ or install it again. Does it keep happening? Ask the maker of the program.", g.Key)));
        foreach (var g in x.Events.Where(e => e.Kind == LogKinds.Hang && e.Program.Length > 0).GroupBy(e => e.Program, StringComparer.OrdinalIgnoreCase).OrderByDescending(g => g.Count()).Take(1))
            m.Add(new(1, L("%@ stopped responding %lld×.", g.Key, g.Count()), L("Often the PC was too busy at that moment, or the program waits for a network or a disk.")));
        int disk = Count(x, LogKinds.DiskLow);
        if (disk > 0) m.Add(new(2, L("The disk is almost full."), L("Empty the Recycle Bin and Downloads, and remove programs you don't use. Under 5 GB Windows and updates start to fail.")));
        var grows = x.Events.Where(e => e.Kind == LogKinds.Grows && e.Program.Length > 0).GroupBy(e => e.Program, StringComparer.OrdinalIgnoreCase).OrderByDescending(g => g.Count()).FirstOrDefault();
        if (grows != null) m.Add(new(1, L("%@ keeps using more memory.", grows.Key), L("Restart %@ once a day, for example before an event.", grows.Key)));
        int full = Count(x, LogKinds.MemoryFull);
        if (full > 0)
        {
            var who = x.Events.Where(e => e.Kind == LogKinds.MemoryFull && e.Program.Length > 0).GroupBy(e => e.Program).OrderByDescending(g => g.Count()).FirstOrDefault()?.Key;
            m.Add(new(full >= 3 ? 2 : 1, L("Memory was nearly full %lld×.", full),
                who != null ? L("Mostly %@. Close programs you don't use, or give the PC more memory.", who) : L("Close programs you don't use, or give the PC more memory.")));
        }
        int busy = Count(x, LogKinds.Busy);
        if (busy > 0)
        {
            var who = x.Events.Where(e => e.Kind == LogKinds.Busy && e.Program.Length > 0).GroupBy(e => e.Program).OrderByDescending(g => g.Count()).FirstOrDefault()?.Key;
            m.Add(new(busy >= 5 ? 2 : 1, L("The processor was busy %lld×.", busy),
                who != null ? L("Mostly %@. Close what you don't need during an event.", who) : L("Close what you don't need during an event.")));
        }
        int offline = Count(x, LogKinds.Offline);
        if (offline > 0)
        {
            int min = TotalMinutes(x, LogKinds.Offline, LogKinds.Online);
            m.Add(new(offline >= 3 ? 2 : 1, L("The network connection was lost %lld×.", offline),
                min > 0 ? L("%@ in total. Check the cable or the Wi-Fi, and the router.", Fmt.Duration(min)) : L("Check the cable or the Wi-Fi, and the router.")));
        }
        int display = Count(x, LogKinds.DisplayReset);
        if (display > 0) m.Add(new(1, L("The graphics driver restarted %lld×.", display), L("Update the graphics driver. A screen may have gone black for a moment.")));
        return m.OrderByDescending(v => v.Level).Take(6).ToList();
    }

    /// <summary>The minute log as CSV: one row per minute (export next to the log lines).</summary>
    public const string MinutesHeader = "tijd,cpu_pct,geheugen_gb,schijf_vrij_gb,ping_ms,offline\n";

    public static string MinutesCsv(IEnumerable<CsvLog.Minute> minutes, char sep = ',', string dec = ".")
    {
        string N(double v, string f) => double.IsFinite(v) ? v.ToString(f, C).Replace(".", dec) : "";
        var sb = new StringBuilder(MinutesHeader.Replace(',', sep));
        foreach (var m in minutes.OrderBy(m => m.Time))
            sb.Append(CsvLog.Stamp(m.Time)).Append(sep).Append(N(m.Cpu, "0.0")).Append(sep).Append(N(m.RamGb, "0.00")).Append(sep)
              .Append(N(m.DiskFreeGb, "0.0")).Append(sep).Append(N(m.Ping, "0")).Append(sep).Append(m.Offline ? '1' : '0').Append('\n');
        return sb.ToString();
    }
}

/// <summary>
/// The program log as an A4 PDF in the Stadslicht look (crème page, antraciet text, event green; <see cref="PdfTheme.Stadslicht"/>): the
/// numbers at a glance, a short advice, graphs of processor and memory, the busiest programs, the problems and the latest log lines. Program
/// names only; every text passes the scrubber.
/// </summary>
public static class LogbookPdf
{
    static readonly CultureInfo C = CultureInfo.InvariantCulture;
    static string F(double v) => !double.IsFinite(v) ? "–" : Math.Abs(v) < 10 ? v.ToString("0.#", C) : Math.Round(v).ToString("#,0", C);

    public static byte[] Build(LogbookInput x, Func<string, string> scrub, bool compress = true)
    {
        int days = Math.Max(1, (int)Math.Round((x.To - x.From).TotalDays));
        string period = LogPeriods.Title(days);
        var date = x.Now.ToString("D", Strings.Culture) + ", " + x.Now.ToString("HH:mm", C);
        var doc = new ReportPdf(L("Program log · %@", period), string.Join(" · ", new[] { date, x.PcLine }.Where(s => s.Length > 0)), scrub, compress, PdfTheme.Stadslicht);
        var th = doc.Theme;

        doc.Glance(L("At a glance"), x.From.ToString("d MMM HH:mm", Strings.Culture) + " – " + x.To.ToString("d MMM HH:mm", Strings.Culture), LogAdvice.Tiles(x));
        doc.Gap(12);
        doc.StandsOut(L("Advice"), L("What we would do"), LogAdvice.Marks(x), L("Everything ran fine. Nothing to do."));

        var mins = x.Minutes.OrderBy(m => m.Time).ToList();
        if (mins.Count > 1)
        {
            double x1 = (x.To - x.From).TotalMinutes;
            var ticks = ReportPdf.TimeTicks(x.From, x.To);
            List<(double, double)> Pts(Func<CsvLog.Minute, double> f) => ReportPdf.Gaps(mins.Select(m => ((m.Time - x.From).TotalMinutes, f(m))));
            doc.Section(L("Graphs"));
            doc.Chart(L("Processor (CPU)"), 0, x1, ticks, Fmt.Pct, [new(L("CPU"), th.Accent, Pts(m => m.Cpu), MarkMax: true)], yMax: 100);
            if (mins.Any(m => double.IsFinite(m.RamGb)))
                doc.Chart(L("Memory in use"), 0, x1, ticks, v => F(v) + " GB", [new(L("Memory"), th.Accent, Pts(m => m.RamGb), MarkMax: true)]);
        }

        var top = LogAdvice.TopCpu(x);
        if (top.Count > 0)
        {
            doc.Section(L("Busiest programs"));
            doc.HBars(L("By CPU (average share of the whole PC)"), top.Select(t => (t.Name, t.Cpu, Fmt.Pct(t.Cpu))).ToList(), th.Accent);
        }

        string When(DateTime t) => days <= 1 ? t.ToString("HH:mm", C) : t.ToString("d MMM HH:mm", Strings.Culture);
        string[] Row(LogEvent e) => [When(e.Time), LogKinds.Text(e.Kind), e.Program, e.Detail];
        var problems = x.Events.Where(e => e.Level >= 1).OrderByDescending(e => e.Time).Take(40).ToList();
        if (problems.Count > 0)
        {
            doc.Section(L("Problems"));
            doc.Table([L("When"), L("What"), L("Program"), L("Detail")], problems.Select(Row).ToList(), [0.17, 0.33, 0.25, 0.25], "LLLL");
        }
        doc.Section(L("Log"));
        var latest = x.Events.OrderByDescending(e => e.Time).Take(80).ToList();
        if (latest.Count == 0) doc.Paragraph(L("No log lines in this period. Is the program log on?"), color: th.Soft);
        else doc.Table([L("When"), L("What"), L("Program"), L("Detail")], latest.Select(Row).ToList(), [0.17, 0.33, 0.25, 0.25], "LLLL");
        if (x.Events.Count > 80) doc.Paragraph(L("The CSV export has all %lld log lines.", x.Events.Count), 8.5, th.Soft);

        return doc.Save("Fusebox · " + L("Program log") + " · " + date, L("No user name, computer name or network name in this report."), L("Program log"));
    }
}
