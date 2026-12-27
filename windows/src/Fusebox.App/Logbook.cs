using System.Net.NetworkInformation;
using Fusebox.Core;
using Fusebox.Core.Logbook;
using Fusebox.Platform;
using static Fusebox.Core.Strings;

namespace Fusebox.App;

/// <summary>
/// The program log (Settings › Program log, off by default): to keep an eye on a PC that runs on its own, such as the mini PC in a hall.
/// It measures nothing extra. Once a minute it reads what Fusebox already measured (the last minute's samples and the apps measurement) and
/// <see cref="LogWatch"/> turns that into log lines; every 5 minutes it asks Windows for new Event Log entries (crashes, hangs, unexpected
/// restarts, sleep, updates: two small filtered queries). Whether there is a connection comes from Windows itself, without any traffic.
/// Lines go to Documents\Fusebox\logboek-YYYY-MM-DD.csv, written off the UI thread.
/// The black screen and Fusebox starting and stopping are logged too.
/// </summary>
public static class Logbook
{
    static readonly ConnectionLevel connection = new();
    static LogWatch watch = new();
    static bool started, eventsBusy;
    static int minutes;

    public static bool On => Prefs.Bool("programLog");

    /// <summary>Raised on the UI thread after new lines were written (Settings shows the latest).</summary>
    public static event Action? Written;

    public static void Start()
    {
        if (started) return;
        started = true;
        App.Live.MinuteTick += Tick;
        Blackout.Changed += () => { if (On) Write([new(DateTime.Now, 0, Blackout.On ? LogKinds.BlackOn : LogKinds.BlackOff)]); };
        Prefs.Changed += k => { if (k == "programLog" && On) App.Main?.DispatcherQueue.TryEnqueue(Begin); };
        if (On) Begin();
    }

    /// <summary>Switched on (or started with it on): a start line, and the Event Log from where it stopped reading (the first time: the last 24 hours).</summary>
    static void Begin()
    {
        watch = new();   // what changed while the log was off is not news
        var boot = DateTime.Now - TimeSpan.FromMilliseconds(Environment.TickCount64);
        Write([new(DateTime.Now, 0, LogKinds.FuseboxStart, "", $"{BuildInfo.Version} · " + L("PC on since %@", boot.ToString("d MMM HH:mm", Strings.Culture)))]);
        ReadEvents();
    }

    public static void Stop()
    {
        if (!On) return;
        try { Append([new(DateTime.Now, 0, LogKinds.FuseboxStop)]); CsvLog.WritePending(); } catch { }   // on quit: written right away
    }

    static void Tick()
    {
        if (!On) return;
        try
        {
            var samples = App.Live.History.Since(60, LiveHub.StepSeconds);
            if (samples.Count == 0) return;
            static double Avg(IEnumerable<double> v) { var ok = v.Where(double.IsFinite).ToList(); return ok.Count == 0 ? double.NaN : ok.Average(); }
            var last = samples[^1];
            bool online = connection.Online(WinEvents.Connectivity(), () => { try { return NetworkInterface.GetIsNetworkAvailable(); } catch { return true; } });
            var m = new LogMinute(DateTime.Now, Avg(samples.Select(s => s.Cpu)), Avg(samples.Select(s => s.RamPercent)), last.DiskFree / 1e9, online);
            var programs = (App.Live.Apps ?? []).Select(g => new LogProgram(g.Name, g.Kind, g.Cpu, g.Ram)).ToList();
            var lines = watch.Minute(m, programs);
            if (lines.Count > 0) Write(lines);
            if (++minutes % 5 == 0) ReadEvents();
        }
        catch { }
    }

    /// <summary>New Event Log entries since the last read (kept in Prefs, so a restart neither misses nor repeats them).</summary>
    static void ReadEvents()
    {
        if (eventsBusy) return;
        eventsBusy = true;
        var now = DateTime.UtcNow;
        var since = DateTime.TryParse(Prefs.Str("programLogRead"), System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.AdjustToUniversal | System.Globalization.DateTimeStyles.AssumeUniversal, out var t) && t > now.AddDays(-30)
            ? t : now.AddHours(-24);
        Task.Run(() =>
        {
            var found = WinEvents.Since(since);
            App.Main?.DispatcherQueue.TryEnqueue(() =>
            {
                eventsBusy = false;
                Prefs.Set("programLogRead", now.ToString("o", System.Globalization.CultureInfo.InvariantCulture));
                if (found.Count > 0) Write(found);
            });
        });
    }

    static void Write(List<LogEvent> lines) { _ = Task.Run(() => { Append(lines); App.Main?.DispatcherQueue.TryEnqueue(() => Written?.Invoke()); }); }

    /// <summary>Each line in the file of its own day (Event Log entries can be from yesterday). Lines that can't be written (disk full, file
    /// open in Excel) wait in <see cref="CsvLog.Put"/>.</summary>
    static void Append(List<LogEvent> lines)
    {
        foreach (var day in lines.GroupBy(e => e.Time.Date))
            CsvLog.Put(CsvLog.FileFor(day.Key, LogCsv.Prefix), LogCsv.Header, LogCsv.Lines(day));
    }
}
