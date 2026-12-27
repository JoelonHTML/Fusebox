using System.Diagnostics;
using Fusebox.Core.Checkup;
using Fusebox.Core.Processes;

namespace Fusebox.Platform.Checkup;

/// <summary>"What Windows is doing" right now: CPU of the processes behind the housekeeping jobs (Search indexer, OneDrive, Windows Update, Defender), measured
/// over one second. From the system's process list: most of these run as SYSTEM and can't be opened by a normal user.</summary>
public static class WindowsJobs
{
    /// <summary>The busy jobs' texts (≥ 25 % of a core), in table order. Blocks about a second: background thread only.</summary>
    public static List<string> Busy(int cores)
    {
        var reader = new ProcessReader();
        var cpu = new CpuTracker();
        cpu.Update(reader.Read(), Now(), cores);
        Thread.Sleep(1000);
        var procs = reader.Read();
        var pct = cpu.Update(procs, Now(), cores);
        return Housekeeping.Busy(procs.GroupBy(p => p.Name).Select(g => (g.Key, g.Sum(p => pct.GetValueOrDefault(p.Pid)))), cores);
    }

    static long Now() => (long)(Stopwatch.GetTimestamp() * (10_000_000.0 / Stopwatch.Frequency));
}
