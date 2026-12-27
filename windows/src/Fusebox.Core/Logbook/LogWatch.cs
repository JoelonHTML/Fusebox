using System.Globalization;
using Fusebox.Core.Processes;

namespace Fusebox.Core.Logbook;

/// <summary>What the program log looks at once a minute: the minute's average processor and memory, free disk space and whether there is a connection.</summary>
public sealed record LogMinute(DateTime Time, double Cpu, double RamPercent, double DiskFreeGb, bool Online);

/// <summary>
/// Is there a connection? From Windows' own connectivity level (NL_NETWORK_CONNECTIVITY_LEVEL_HINT): a virtual adapter that is always "up" or a
/// router without internet doesn't hide an outage. "Only the local network" is an outage only after internet was seen, so a show network
/// without internet writes nothing.
/// </summary>
public sealed class ConnectionLevel
{
    bool seen;

    /// <param name="level">null = Windows didn't answer.</param>
    /// <param name="adapterUp">What counts when Windows doesn't know: any network adapter connected.</param>
    public bool Online(int? level, Func<bool> adapterUp)
    {
        switch (level)
        {
            case 1: return false;                 // none
            case 2: return !seen;                 // local network only
            case 3 or 4: return seen = true;      // internet (4 = limited, such as a sign-in page)
            default: return adapterUp();          // unknown, hidden
        }
    }
}

/// <summary>One program in that minute (an app group of the Apps page).</summary>
public sealed record LogProgram(string Name, AppKind Kind, double Cpu, long Ram);

/// <summary>
/// Turns the minutes Fusebox already measures into log lines, without measuring anything itself: programs with a window that open or close,
/// a busy processor (≥ 85% for 3 minutes, calm again below 70% for 2), memory nearly full (≥ 90% for 3 minutes, fine again below 85%), a disk
/// with less than 5 GB free, a lost network (2 minutes) and a program that keeps growing (more than 500 MB in an hour). The first minute with
/// programs only sets the starting point; an empty list = not measured. Thresholds have a duration, so one short peak writes nothing. How long
/// something lasted is the measured time: sleep and a changed clock don't count.
/// </summary>
public sealed class LogWatch
{
    public const double BusyCpu = 85, CalmCpu = 70, FullRam = 90, OkRam = 85, LowDiskGb = 5, DiskBackGb = 8;
    const long GrowBytes = 500L * 1024 * 1024;
    static readonly CultureInfo C = CultureInfo.InvariantCulture;

    HashSet<string>? open;
    int busyCount, calmCount, fullCount, okCount, offCount;
    bool busy, full, diskLow, offline;
    DateTime prev;
    TimeSpan busyFor, fullFor, offFor;
    readonly Dictionary<string, (DateTime Time, long Ram)> grow = new(StringComparer.OrdinalIgnoreCase);

    static string Pct(double v) => Math.Round(v).ToString("0", C) + "%";
    static string Gb(double bytes) => (bytes / 1073741824).ToString("0.0", C) + " GB";
    public static string Minutes(TimeSpan d) => Math.Max(1, (int)Math.Round(d.TotalMinutes)).ToString(C) + " min";

    public List<LogEvent> Minute(LogMinute m, IReadOnlyList<LogProgram> programs)
    {
        var e = new List<LogEvent>();
        var t = m.Time;
        var step = prev == default ? TimeSpan.Zero : TimeSpan.FromMinutes(Math.Clamp((t - prev).TotalMinutes, 0, 5));
        prev = t;
        busyFor += step; fullFor += step; offFor += step;   // set to zero at the first bad minute

        // Programs with a window: opened and closed (background work comes and goes all the time: not logged)
        if (programs.Count > 0)
        {
            var now = new HashSet<string>(programs.Where(p => p.Kind == AppKind.App).Select(p => p.Name), StringComparer.OrdinalIgnoreCase);
            if (open != null)
            {
                foreach (var n in now.Where(n => !open.Contains(n)).Order(StringComparer.OrdinalIgnoreCase)) e.Add(new(t, 0, LogKinds.ProgramStart, n));
                foreach (var n in open.Where(n => !now.Contains(n)).Order(StringComparer.OrdinalIgnoreCase)) e.Add(new(t, 0, LogKinds.ProgramStop, n));
            }
            open = now;
        }

        string TopCpu() => programs.Where(p => p.Kind != AppKind.Windows).OrderByDescending(p => p.Cpu).FirstOrDefault()?.Name ?? "";
        string TopRam() => programs.Where(p => p.Kind != AppKind.Windows).OrderByDescending(p => p.Ram).FirstOrDefault()?.Name ?? "";

        // Processor
        if (double.IsFinite(m.Cpu))
        {
            if (!busy)
            {
                busyCount = m.Cpu >= BusyCpu ? busyCount + 1 : 0;
                if (busyCount == 1) busyFor = TimeSpan.Zero;
                if (busyCount >= 3) { busy = true; calmCount = 0; e.Add(new(t, 1, LogKinds.Busy, TopCpu(), "CPU " + Pct(m.Cpu))); }
            }
            else
            {
                calmCount = m.Cpu < CalmCpu ? calmCount + 1 : 0;
                if (calmCount >= 2) { busy = false; busyCount = 0; e.Add(new(t, 0, LogKinds.BusyEnd, "", Minutes(busyFor))); }
            }
        }

        // Memory
        if (double.IsFinite(m.RamPercent))
        {
            if (!full)
            {
                fullCount = m.RamPercent >= FullRam ? fullCount + 1 : 0;
                if (fullCount == 1) fullFor = TimeSpan.Zero;
                if (fullCount >= 3) { full = true; okCount = 0; e.Add(new(t, 1, LogKinds.MemoryFull, TopRam(), Pct(m.RamPercent))); }
            }
            else
            {
                okCount = m.RamPercent < OkRam ? okCount + 1 : 0;
                if (okCount >= 1) { full = false; fullCount = 0; e.Add(new(t, 0, LogKinds.MemoryOk, "", Minutes(fullFor))); }
            }
        }

        // Disk
        if (double.IsFinite(m.DiskFreeGb))
        {
            if (!diskLow && m.DiskFreeGb < LowDiskGb) { diskLow = true; e.Add(new(t, 2, LogKinds.DiskLow, "", m.DiskFreeGb.ToString("0.0", C) + " GB")); }
            else if (diskLow && m.DiskFreeGb > DiskBackGb) diskLow = false;
        }

        // Network
        if (!m.Online)
        {
            offCount++;
            if (offCount == 1) offFor = TimeSpan.Zero;
            if (offCount == 2 && !offline) { offline = true; e.Add(new(t, 1, LogKinds.Offline)); }
        }
        else
        {
            if (offline) e.Add(new(t, 0, LogKinds.Online, "", Minutes(offFor)));
            offline = false;
            offCount = 0;
        }

        // A program that keeps growing: compared with its size an hour ago
        foreach (var p in programs.Where(p => p.Kind != AppKind.Windows))
        {
            if (!grow.TryGetValue(p.Name, out var b)) { grow[p.Name] = (t, p.Ram); continue; }
            if (p.Ram < b.Ram) { grow[p.Name] = (b.Time, p.Ram); continue; }   // the lowest point counts, a dip is no growth
            if ((t - b.Time).TotalMinutes < 60) continue;
            if (p.Ram - b.Ram > GrowBytes) e.Add(new(t, 1, LogKinds.Grows, p.Name, "+" + Gb(p.Ram - b.Ram) + " → " + Gb(p.Ram)));
            grow[p.Name] = (t, p.Ram);
        }
        if (programs.Count > 0) foreach (var gone in grow.Keys.Where(k => !programs.Any(p => string.Equals(p.Name, k, StringComparison.OrdinalIgnoreCase))).ToList()) grow.Remove(gone);

        return e;
    }
}
