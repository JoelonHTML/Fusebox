using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Fusebox.Core.Brightness;
using Fusebox.Platform.Brightness;
using static Fusebox.Core.Strings;

namespace Fusebox.App;

/// <summary>
/// Brightness (Mac Helderheid.swift): a sun in the system tray with a slider for all screens and one per screen. Per screen the best way:
/// the laptop panel's own backlight (WMI, through PowerShell), a monitor that allows it over DDC/CI (dxva2), otherwise a black,
/// click-through layer over the screen ("dimming", also for screens set to "Always dim"). The dark layers never show in screenshots
/// or screen sharing (WDA_EXCLUDEFROMCAPTURE). Backlight and DDC are written a moment after the slider stops (they are slow);
/// dimming follows the slider at once. Everything runs on the UI thread except the slow reads and writes.
/// </summary>
public static partial class Brightness
{
    public sealed class Screen(Display d, BrightScreen s, DdcPort? port)
    {
        public Display Display { get; } = d;
        public BrightScreen Model { get; } = s;
        public DdcPort? Port { get; } = port;
        public nint Overlay;
    }

    static List<Screen> screens = [];
    static bool started, building, pending;
    static BrightnessFlyout? flyout;
    static readonly Lock ddcGate = new();
    static readonly Dictionary<string, int> wanted = [];      // newest level asked per screen (older writes are skipped)
    static readonly HashSet<string> missed = [];              // DDC screens whose level changed while the screens were being found again
    static readonly SemaphoreSlim panelGate = new(1);         // one PowerShell for the laptop panel at a time
    static CancellationTokenSource? panelWrite, saveSoon;
    static nint listener;                                     // hidden window that hears screen changes, only while brightness is on
    static int layoutChange, lastFloor;
    static readonly HashSet<string> ddcSeen = [];             // screens that answered DDC since the start

    public static IReadOnlyList<Screen> Screens => screens;
    public static bool On => Prefs.Bool("brightnessMenu");
    public static int Master
    {
        get => (int)Math.Clamp(Prefs.Long("brightMaster"), 0, 100);
        set => Prefs.Set("brightMaster", (long)Math.Clamp(value, 0, 100));
    }
    static int Floor => BrightnessMath.Floor(Prefs.Long("brightMin"));

    /// <summary>Raised on the UI thread after the screens were found again (the flyout and Settings rebuild their rows).</summary>
    public static event Action? ScreensChanged;

    public static void Start()
    {
        if (started) return;
        started = true;
        Prefs.Changed += k =>
        {
            if (k is "brightnessMenu" or "brightMethod") App.Main?.DispatcherQueue.TryEnqueue(Apply);
            else if (k == "brightMin") App.Main?.DispatcherQueue.TryEnqueue(ApplyFloor);
        };
        lastFloor = Floor;
        Apply();
    }

    /// <summary>Follows the prefs: sun and layers on, or everything away (otherwise a screen stays dark without a slider).</summary>
    static void Apply()
    {
        App.Tray?.SetSun(On);
        if (!On)
        {
            flyout?.Hide();
            foreach (var s in screens) { DestroyOverlay(s); s.Port?.Dispose(); }
            screens = [];
            missed.Clear();
            if (listener != 0) { DestroyWindow(listener); listener = 0; }
            ScreensChanged?.Invoke();
            return;
        }
        if (listener == 0) listener = MakeListener();
        Rebuild();
    }

    /// <summary>"Lowest level" changed: only screens that are below it, or were held at the old one, are written; the others may have been set with their own buttons.</summary>
    static void ApplyFloor()
    {
        int limit = Math.Max(Floor, lastFloor);
        lastFloor = Floor;
        foreach (var s in screens) if (s.Model.Kind != ScreenKind.Overlay && Actual(s) < limit) Write(s);
    }

    public static void Toggle()
    {
        if (!On) return;
        flyout ??= new BrightnessFlyout();
        flyout.Toggle();
    }

    public static bool FlyoutOpen => flyout?.IsOpen ?? false;

    // ---- finding the screens ----

    /// <summary>Finds the screens again: DDC and the panel are read on a background thread, the layers are made on the UI thread.</summary>
    public static void Rebuild()
    {
        if (!On) return;
        if (building) { pending = true; return; }
        building = true;
        var forced = BrightnessMath.ParseKeys(Prefs.Str("brightMethod"));
        var old = screens.Where(s => s.Port != null).Select(s => s.Port!).ToList();
        var ddc = ddcSeen.ToHashSet();
        lock (ddcGate) { missed.UnionWith(wanted.Keys); wanted.Clear(); }   // not written yet: their port closes now, so after finding them again
        Task.Run(() =>
        {
            lock (ddcGate) foreach (var p in old) p.Dispose();   // reopened below; a monitor may have gone
            var list = Displays.List();
            var panels = Displays.PanelLevels();
            var found = new List<(Display D, ScreenKind Kind, DdcPort? Port, int? Level)>();
            foreach (var d in list)
            {
                if (panels.TryGetValue(BrightnessMath.HardwareId(d.Key), out var p) && !forced.Contains(d.Key)) { found.Add((d, ScreenKind.Builtin, null, p)); continue; }
                var port = forced.Contains(d.Key) ? null : DdcPort.Open(d.Monitor);
                // A monitor that did DDC before is often deaf for a moment after a change; a dark layer over it would dim it twice
                for (int i = 0; port == null && i < 3 && ddc.Contains(d.Key) && !forced.Contains(d.Key); i++) { Thread.Sleep(1000); port = DdcPort.Open(d.Monitor); }
                found.Add(port != null ? (d, ScreenKind.Ddc, port, port.Percent) : (d, ScreenKind.Overlay, null, null));
            }
            App.Main?.DispatcherQueue.TryEnqueue(() => Finish(found));
        });
    }

    static void Finish(List<(Display D, ScreenKind Kind, DdcPort? Port, int? Level)> found)
    {
        building = false;
        if (!On) { foreach (var f in found) f.Port?.Dispose(); return; }
        var saved = BrightnessMath.ParseLevels(Prefs.Str("brightOwn"));
        var previous = screens.ToDictionary(s => s.Model.Key, s => s.Model.Own);
        // Re-use the dark layers: removing and making them again flashes the screen bright
        var spare = screens.Where(s => s.Overlay != 0).ToDictionary(s => s.Model.Key, s => s.Overlay);
        int m = Master, n = 0;
        var next = new List<Screen>();
        foreach (var (d, kind, port, level) in found)
        {
            n++;
            if (kind == ScreenKind.Ddc) ddcSeen.Add(d.Key);
            int own = previous.TryGetValue(d.Key, out var p) ? p
                : level is { } l ? BrightnessMath.OwnFromActual(l, m)
                : saved.TryGetValue(d.Key, out var v) ? v : 100;
            var s = new Screen(d, new BrightScreen(d.Key, BrightnessMath.Name(d.Description, n, kind == ScreenKind.Builtin), kind, own), port);
            if (kind == ScreenKind.Overlay)
            {
                byte alpha = BrightnessMath.Alpha(BrightnessMath.Actual(s.Model, m));
                if (spare.Remove(d.Key, out var h)) { s.Overlay = h; Place(h, d); SetLayeredWindowAttributes(h, 0, alpha, 2); }
                else s.Overlay = MakeOverlay(d, alpha);   // made at the right darkness, never clear first
            }
            next.Add(s);
        }
        foreach (var h in spare.Values) DestroyWindow(h);
        screens = next;
        ScreensChanged?.Invoke();
        // Only levels moved meanwhile: the other monitors may have been set with their own buttons
        foreach (var s in screens) if (missed.Contains(s.Model.Key)) Write(s);
        missed.Clear();
        if (pending) { pending = false; Rebuild(); }
    }

    // ---- sliders ----

    /// <summary>"All screens" moved: every screen follows.</summary>
    public static void SetMaster(int v)
    {
        Master = v;
        foreach (var s in screens) Write(s);
        SaveSoon();
    }

    /// <summary>One screen's slider moved to real level <paramref name="v"/> (may pull "All screens" up).</summary>
    public static void SetScreen(Screen s, int v)
    {
        int m = BrightnessMath.SetScreen(screens.Select(x => x.Model).ToList(), s.Model, v, Master);
        if (m != Master) { Master = m; foreach (var o in screens) Write(o); }
        else Write(s);
        SaveSoon();
    }

    public static int Actual(Screen s) => BrightnessMath.Actual(s.Model, Master);

    static void Write(Screen s)
    {
        int v = Actual(s);
        switch (s.Model.Kind)
        {
            case ScreenKind.Overlay:
                if (s.Overlay != 0) SetLayeredWindowAttributes(s.Overlay, 0, BrightnessMath.Alpha(v), 2);
                break;
            case ScreenKind.Ddc when building: missed.Add(s.Model.Key); break;   // its port is closed: Finish writes it
            case ScreenKind.Ddc when s.Port is { } port:
                int target = Math.Max(v, Floor);
                string key = s.Model.Key;
                lock (ddcGate) wanted[key] = target;
                Task.Run(async () =>
                {
                    await Task.Delay(120);
                    lock (ddcGate)
                    {
                        if (!wanted.TryGetValue(key, out var w) || w != target) return;   // a newer level is on its way
                        wanted.Remove(key);
                        try { port.Set(target); } catch { }
                    }
                });
                break;
            case ScreenKind.Builtin:
                panelWrite?.Cancel();
                var cts = panelWrite = new CancellationTokenSource();
                int level = Math.Max(v, Floor);
                Task.Run(async () =>
                {
                    try { await Task.Delay(350, cts.Token); await panelGate.WaitAsync(cts.Token); } catch { return; }   // a newer level is on its way
                    try { Displays.SetPanel(level); } finally { panelGate.Release(); }
                });
                break;
        }
    }

    /// <summary>Own levels of dimmed screens, a moment after the last change (other screens remember their level themselves).</summary>
    static void SaveSoon()
    {
        saveSoon?.Cancel();
        var cts = saveSoon = new CancellationTokenSource();
        Task.Delay(600, cts.Token).ContinueWith(t =>
        {
            if (t.IsCanceled) return;
            App.Main?.DispatcherQueue.TryEnqueue(() =>
            {
                var all = BrightnessMath.ParseLevels(Prefs.Str("brightOwn"));
                foreach (var s in screens.Where(x => x.Model.Kind == ScreenKind.Overlay)) all[s.Model.Key] = s.Model.Own;
                Prefs.Set("brightOwn", BrightnessMath.FormatLevels(all));
            });
        }, TaskScheduler.Default);
    }

    /// <summary>Settings: "Automatic" or "Always dim" for one screen.</summary>
    public static void Force(string key, bool dim)
    {
        var all = BrightnessMath.ParseKeys(Prefs.Str("brightMethod"));
        if (dim) all.Add(key); else all.Remove(key);
        Prefs.Set("brightMethod", BrightnessMath.FormatKeys(all));
    }

    public static bool Forced(string key) => BrightnessMath.ParseKeys(Prefs.Str("brightMethod")).Contains(key);

    public static string Method(ScreenKind k) => k switch { ScreenKind.Builtin => L("backlight"), ScreenKind.Ddc => "DDC", _ => L("dimming") };

    // ---- dark layers ----

    static ushort overlayClass;

    static unsafe void RegisterOverlayClass(nint inst, char* cls)
    {
        if (overlayClass != 0) return;
        var wc = new WNDCLASSEXW
        {
            cbSize = (uint)sizeof(WNDCLASSEXW), hInstance = inst, lpszClassName = cls, hbrBackground = GetStockObject(4 /* BLACK_BRUSH */),
            lpfnWndProc = (nint)(delegate* unmanaged[Stdcall]<nint, uint, nuint, nint, nint>)&OverlayProc,
        };
        overlayClass = RegisterClassExW(&wc);
    }

    /// <summary>A real top-level window that is never shown: it hears screen changes, also when no screen has a dark layer (a message-only window doesn't).</summary>
    static unsafe nint MakeListener()
    {
        var inst = GetModuleHandleW(null);
        fixed (char* cls = "FuseboxDim")
        {
            RegisterOverlayClass(inst, cls);
            return CreateWindowExW(0x80 /* TOOLWINDOW */ | 0x08000000 /* NOACTIVATE */, cls, cls, 0x80000000 /* WS_POPUP */, 0, 0, 0, 0, 0, 0, inst, 0);
        }
    }

    static unsafe nint MakeOverlay(Display d, byte alpha)
    {
        var inst = GetModuleHandleW(null);
        fixed (char* cls = "FuseboxDim")
        {
            RegisterOverlayClass(inst, cls);
            const uint exStyle = 0x80000 /* LAYERED */ | 0x20 /* TRANSPARENT: clicks go through */ | 0x8 /* TOPMOST */ | 0x80 /* TOOLWINDOW */ | 0x08000000 /* NOACTIVATE */;
            var h = CreateWindowExW(exStyle, cls, cls, 0x80000000 /* WS_POPUP */, d.X, d.Y, d.Width, d.Height, 0, 0, inst, 0);
            if (h == 0) return 0;
            SetLayeredWindowAttributes(h, 0, alpha, 2 /* LWA_ALPHA */);   // before showing: no bright flash
            SetWindowDisplayAffinity(h, 0x11 /* WDA_EXCLUDEFROMCAPTURE */);
            ShowWindow(h, 4 /* SW_SHOWNOACTIVATE */);
            return h;
        }
    }

    static void Place(nint h, Display d) => SetWindowPos(h, -1 /* HWND_TOPMOST */, d.X, d.Y, d.Width, d.Height, 0x10 /* SWP_NOACTIVATE */);

    static void DestroyOverlay(Screen s) { if (s.Overlay != 0) { DestroyWindow(s.Overlay); s.Overlay = 0; } }

    /// <summary>Of the layers and the hidden listener: clicks go through, and a screen change finds the screens again.</summary>
    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    static nint OverlayProc(nint hwnd, uint msg, nuint wParam, nint lParam)
    {
        try
        {
            if (msg == 0x84 /* WM_NCHITTEST */) return -1;   // HTTRANSPARENT
            if (msg == 0x7E /* WM_DISPLAYCHANGE */ && hwnd == listener)
                App.Main?.DispatcherQueue.TryEnqueue(() => _ = RebuildLater());
        }
        catch { }
        return DefWindowProcW(hwnd, msg, wParam, lParam);
    }

    /// <summary>Windows announces a new screen layout in a few steps: wait until it has been quiet for a moment.</summary>
    static async Task RebuildLater()
    {
        int mine = ++layoutChange;
        await Task.Delay(800);
        if (mine == layoutChange) Rebuild();
    }

    /// <summary>Opening the flyout: did screens come, go or change after all (also a new monitor handle)? Then look again.</summary>
    public static void CheckScreens()
    {
        if (!On || building) return;
        var now = Displays.List();
        if (now.Count != screens.Count || now.Any(d => !screens.Any(s => s.Display == d)))
            Rebuild();
    }

    [StructLayout(LayoutKind.Sequential)]
    unsafe struct WNDCLASSEXW
    {
        public uint cbSize, style;
        public nint lpfnWndProc;
        public int cbClsExtra, cbWndExtra;
        public nint hInstance, hIcon, hCursor, hbrBackground;
        public char* lpszMenuName, lpszClassName;
        public nint hIconSm;
    }

    [LibraryImport("kernel32.dll")]
    private static unsafe partial nint GetModuleHandleW(char* name);
    [LibraryImport("user32.dll")]
    private static unsafe partial ushort RegisterClassExW(WNDCLASSEXW* wc);
    [LibraryImport("user32.dll", SetLastError = true)]
    private static unsafe partial nint CreateWindowExW(uint exStyle, char* cls, char* name, uint style, int x, int y, int w, int h, nint parent, nint menu, nint instance, nint param);
    [LibraryImport("user32.dll")]
    private static partial nint DefWindowProcW(nint hwnd, uint msg, nuint wParam, nint lParam);
    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool DestroyWindow(nint hwnd);
    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetLayeredWindowAttributes(nint hwnd, uint key, byte alpha, uint flags);
    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetWindowDisplayAffinity(nint hwnd, uint affinity);
    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool ShowWindow(nint hwnd, int cmd);
    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetWindowPos(nint hwnd, nint after, int x, int y, int w, int h, uint flags);
    [LibraryImport("gdi32.dll")]
    private static partial nint GetStockObject(int obj);
}
