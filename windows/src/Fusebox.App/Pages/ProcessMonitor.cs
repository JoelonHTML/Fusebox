using System.Diagnostics;
using System.Runtime.InteropServices.WindowsRuntime;
using Fusebox.Core.Processes;
using Fusebox.Platform;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;

namespace Fusebox.App.Pages;

/// <summary>
/// Shared by ProcessesPage and AppPage: samples processes on a worker thread when a visible page asks (<see cref="Refresh"/>),
/// keeps the in-memory history, and caches icons. Idle (no cost) while no page calls it. The always-on minute monitor lives in
/// LiveHub and uses the same <see cref="ProcessSampler"/> (same grouping keys, names and "Windows itself" leftover).
/// </summary>
public static class ProcessMonitor
{
    static readonly ProcessSampler Sampler = new();
    static readonly Dictionary<string, ImageSource?> Icons = [];
    static readonly Dictionary<string, IconPixels?> Pixels = [];   // filled on worker threads (lock)
    static readonly Queue<string> Wanted = new();                  // icons to read (lock on Pixels)
    static readonly HashSet<string> Pending = [];                  // the same and the one being read (lock on Pixels)
    static bool readingIcons;                                      // one reader at a time (lock on Pixels)
    static long lastRun;                                           // start of the last sample
    static bool busy;
    static Task<ProcessSnapshot?>? running;
    static DispatcherQueue? ui;
    static Task<List<InstalledApp>>? installed;

    public static AppHistory History { get; } = new();
    public static ProcessSnapshot? Last { get; private set; }

    /// <summary>Raised on the UI thread after each new snapshot (and when an icon arrived).</summary>
    public static event Action? Changed;

    /// <summary>Call from App.Live.Updated on the UI thread. Skips while the previous run is busy; Low impact = every 10 s.</summary>
    public static void Refresh(bool force = false)
    {
        ui ??= DispatcherQueue.GetForCurrentThread();
        if (busy) return;
        if (!force && Last != null && LowImpact.On && Stopwatch.GetElapsedTime(lastRun).TotalSeconds < 9) return;   // 9: the second 5 s tick can come a little early
        running = RunAsync(settle: true);
    }

    /// <summary>What runs now, sampled after this call (waits for a running sample first): look here before acting on pids. Null when it failed. UI thread.</summary>
    public static async Task<ProcessSnapshot?> FreshAsync()
    {
        ui ??= DispatcherQueue.GetForCurrentThread();
        if (busy && running != null) await running;
        if (!busy) running = RunAsync(settle: false);   // else one that started after this call: fresh enough
        return running == null ? null : await running;
    }

    /// <summary>One sample. Rates (CPU, GPU, I/O) compare with the previous one; when that is missing or old (page just opened) they would be 0 or an
    /// average over hours, so <paramref name="settle"/> samples again after 0.7 s. The first list ever is shown before that, without rates.</summary>
    static async Task<ProcessSnapshot?> RunAsync(bool settle)
    {
        busy = true;
        try
        {
            var since = Stopwatch.GetElapsedTime(lastRun);
            bool cold = lastRun == 0 || since.TotalSeconds > 15;
            // CPU time counts in steps of about 16 ms: right after the previous sample (Stop, Efficiency mode) the percentages would be nonsense.
            if (!cold && since.TotalMilliseconds < 500) await Task.Delay(TimeSpan.FromMilliseconds(500) - since);
            lastRun = Stopwatch.GetTimestamp();
            var snap = await Task.Run(Sampler.Sample);
            if (cold)
            {
                snap = snap with { Warm = false };
                if (Last == null) Publish(snap);
                if (!settle) return snap;
                await Task.Delay(700);
                lastRun = Stopwatch.GetTimestamp();
                snap = await Task.Run(Sampler.Sample);
            }
            Publish(snap);
            return snap;
        }
        catch { return null; /* a failed sample just skips this tick */ }
        finally { busy = false; }
    }

    static void Publish(ProcessSnapshot snap)
    {
        if (snap.Warm) History.Record(snap.Groups, snap.Time);
        Last = snap;
        Changed?.Invoke();
    }

    public static AppGroup? Find(string key) => Last?.Groups.FirstOrDefault(g => g.Key == key);

    /// <summary>A running group by key or exe, else a running app with the same name (apps that run from another path), like the Mac.</summary>
    public static AppGroup? FindRunning(string key, string? name, string? path = null)
    {
        var g = Find(key) ?? (path == null ? null : Last?.Groups.FirstOrDefault(x => string.Equals(x.ExePath, path, StringComparison.OrdinalIgnoreCase)));
        if (g != null || string.IsNullOrEmpty(name)) return g;
        return Last?.Groups.FirstOrDefault(x => x.Kind == AppKind.App && string.Equals(x.Name, name, StringComparison.CurrentCultureIgnoreCase));
    }

    /// <summary>Installed apps, scanned once in the background on the first call (first keystroke in the search).</summary>
    public static Task<List<InstalledApp>> InstalledAsync() => installed ??= Task.Run(InstalledApps.All);

    /// <summary>Icon for an exe: pixels are read once per path on a worker (started here when nobody read them yet), the bitmap is built on the UI thread.
    /// Null = none (yet): the page is told through <see cref="Changed"/> when it arrives.</summary>
    public static ImageSource? IconFor(string? path)
    {
        if (path == null) return null;
        ui ??= DispatcherQueue.GetForCurrentThread();
        if (Icons.TryGetValue(path, out var cached)) return cached;
        IconPixels? px;
        lock (Pixels)
        {
            if (!Pixels.TryGetValue(path, out px))
            {
                if (Pending.Add(path)) Wanted.Enqueue(path);
                if (!readingIcons) { readingIcons = true; _ = Task.Run(ReadIcons); }
                return null;
            }
        }
        ImageSource? src = null;
        try
        {
            if (px != null)
            {
                var bmp = new WriteableBitmap(px.Width, px.Height);
                using (var s = bmp.PixelBuffer.AsStream()) s.Write(px.Bgra, 0, px.Bgra.Length);
                bmp.Invalidate();
                src = bmp;
            }
        }
        catch { }
        return Icons[path] = src;
    }

    /// <summary>Worker: reads the wanted icons one by one and tells the page at most 4× a second (each time is a full render), and at the end.</summary>
    static void ReadIcons()
    {
        long told = Stopwatch.GetTimestamp();
        while (true)
        {
            string? path;
            lock (Pixels) if (!Wanted.TryDequeue(out path)) { readingIcons = false; break; }
            IconPixels? read = null;
            try { read = IconReader.Read(path); } catch { }
            lock (Pixels) { Pixels[path] = read; Pending.Remove(path); }
            if (Stopwatch.GetElapsedTime(told).TotalMilliseconds < 250) continue;
            told = Stopwatch.GetTimestamp();
            ui?.TryEnqueue(() => Changed?.Invoke());
        }
        ui?.TryEnqueue(() => Changed?.Invoke());
    }

    /// <summary>Explorer with the file selected.</summary>
    public static void Reveal(string path)
    {
        try { Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{path}\"") { UseShellExecute = true }); } catch { }
    }
}
