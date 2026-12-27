using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Fusebox.Core.Brightness;
using Fusebox.Platform.Brightness;
using Microsoft.UI.Dispatching;

namespace Fusebox.App;

/// <summary>
/// Black screen (Windows only): a fully black, click-through window over the chosen screens (Settings › Brightness › Black screen), for a
/// screen in a hall or a projector. Turned on and off with its shortcuts (<see cref="Hotkey"/>: on/off, on, off) or the tray menu. It works
/// whether brightness is on or not, and it is never saved: after a restart every screen shows its picture again. While black, the windows
/// are raised above other always-on-top windows (a slide show, a video player) every second. Only the monitors go black: the layer is left
/// out of screen capture, so remote control (TeamViewer) and screen sharing still see the picture. <see cref="BlackoutBanner"/> says
/// that it is on. The same second looks whether the screens changed: a projector that comes back goes black again, also when no black
/// window was left to hear it. Everything runs on the UI thread.
/// </summary>
public static partial class Blackout
{
    static readonly Dictionary<string, nint> windows = [];
    static List<Display> shown = [], all = [];
    static BlackoutBanner? banner;
    static bool bannerShown;
    static DispatcherQueueTimer? keepOnTop;
    static ushort windowClass;
    static (int, int, int, int, int) layout;   // the screens at the last Show
    static int settle;                         // seconds to keep looking after a change: Windows may not know every screen (or its name) at once
    static bool wayBack, escape;               // no way back but the mouse: notice above the black for a moment, and Esc (when Windows gave it)
    static long noticeUntil;

    public static bool On { get; private set; }

    /// <summary>Raised on the UI thread when the black screen goes on or off.</summary>
    public static event Action? Changed;

    public static void Toggle(bool fromUi = false) => Set(!On, fromUi);

    /// <summary>"on", "off" or "toggle" from the command line (<see cref="BlackoutMath.Command"/>).</summary>
    public static void Run(string command)
    {
        if (command == "on") Set(true);
        else if (command == "off") Set(false);
        else Toggle();
    }

    /// <summary><paramref name="fromUi"/>: clicked in the sun panel or the tray menu, by someone who may not know a way back (<see cref="BlackoutMath.NeedsWayBack"/>).</summary>
    public static void Set(bool black, bool fromUi = false)
    {
        if (black == On) { if (black) Refresh(); return; }   // "on" again: at least cover every screen there is now
        On = black;
        if (black) Show(fromUi); else Hide();
        Changed?.Invoke();
    }

    /// <summary>On quit: black layers away and the notice bar closed (an open hidden window kept the app from exiting).</summary>
    public static void Shutdown()
    {
        try
        {
            if (On) { On = false; Hide(); }
            banner?.Close();
            banner = null;
            bannerShown = false;
        }
        catch { }
    }

    /// <summary>Settings changed which screens go black: follow at once while black.</summary>
    public static void Refresh() { if (On) Show(); }

    static void Show(bool fromUi = false)
    {
        layout = Layout();
        all = Displays.List();
        var keys = BlackoutMath.Targets(all.Select(d => d.Key), Prefs.Str("blackSkip"));
        shown = all.Where(d => keys.Contains(d.Key)).ToList();
        foreach (var k in windows.Keys.Where(k => !keys.Contains(k)).ToList()) { DestroyWindow(windows[k]); windows.Remove(k); }
        foreach (var d in shown)
        {
            if (windows.ContainsKey(d.Key)) continue;   // Raise puts it in place
            var n = Make(d);
            if (n != 0) windows[d.Key] = n;
        }
        if (BlackoutMath.NeedsWayBack(fromUi, all.Count, windows.Count, Hotkey.Works("blackToggle") || Hotkey.Works("blackOff")))
        {
            wayBack = true;
            escape = Hotkey.CatchEscape(true);
            noticeUntil = Environment.TickCount64 + 10_000;
        }
        else if (windows.Count < all.Count) EndWayBack();   // a screen stays on: the notice is there
        if (keepOnTop == null && App.Main?.DispatcherQueue is { } q)
        {
            keepOnTop = q.CreateTimer();
            keepOnTop.Interval = TimeSpan.FromSeconds(1);
            keepOnTop.Tick += (_, _) =>
            {
                if (Layout() != layout) settle = 3;
                else if (settle > 0) settle--;
                else if (windows.Count >= shown.Count) { Raise(); return; }   // fewer: a black window couldn't be made, try again
                Show();
            };
        }
        keepOnTop?.Start();
        Raise();
    }

    /// <summary>Number of monitors and the rectangle around them: cheap enough for every second.</summary>
    static (int, int, int, int, int) Layout() => (GetSystemMetrics(80 /* SM_CMONITORS */), GetSystemMetrics(76), GetSystemMetrics(77), GetSystemMetrics(78), GetSystemMetrics(79));

    /// <summary>Black above everything, then the notice. With <see cref="wayBack"/> the notice is first on top and the black right behind it (no flicker).</summary>
    static void Raise()
    {
        bool notice = wayBack && Environment.TickCount64 < noticeUntil;
        if (notice) PlaceBanner(true);
        nint after = notice && banner != null ? banner.Handle : -1 /* HWND_TOPMOST */;
        foreach (var d in shown) if (windows.TryGetValue(d.Key, out var h)) Place(h, d, after);
        if (!notice) PlaceBanner(false);
    }

    static void EndWayBack()
    {
        if (escape) Hotkey.CatchEscape(false);
        wayBack = escape = false;
    }

    /// <summary>
    /// The notice goes at the top of the first screen that stays on, above everything. When every screen is black it goes on the main screen
    /// just under its black layer: invisible in the hall, visible over remote control (the layer is not captured) and clickable through it.
    /// <paramref name="above"/>: above the black after all, for someone at this PC without another way back.
    /// </summary>
    static void PlaceBanner(bool above)
    {
        var free = all.FirstOrDefault(d => !windows.ContainsKey(d.Key));
        var target = free ?? all.FirstOrDefault(d => d.Primary) ?? all.FirstOrDefault();
        if (target == null) return;
        try
        {
            banner ??= new BlackoutBanner();
            banner.Update(escape);
            double scale = GetDpiForMonitor(target.Monitor, 0 /* MDT_EFFECTIVE_DPI */, out uint dpi, out _) == 0 && dpi > 0 ? dpi / 96.0 : 1;
            int w = (int)(BlackoutBanner.W * scale), h = (int)(BlackoutBanner.H * scale);
            int x = target.X + (target.Width - w) / 2, y = target.Y + (int)(16 * scale);
            if (!bannerShown) { banner.AppWindow.Show(false); bannerShown = true; }
            nint after = !above && free == null && windows.TryGetValue(target.Key, out var black) ? black : -1 /* HWND_TOPMOST */;
            SetWindowPos(banner.Handle, after, x, y, w, h, 0x10 /* SWP_NOACTIVATE */);
        }
        catch { }
    }

    static void Hide()
    {
        keepOnTop?.Stop();
        EndWayBack();
        foreach (var h in windows.Values) DestroyWindow(h);
        windows.Clear();
        shown = [];
        if (bannerShown) { banner?.AppWindow.Hide(); bannerShown = false; }
    }

    static unsafe nint Make(Display d)
    {
        var inst = GetModuleHandleW(null);
        fixed (char* cls = "FuseboxBlack")
        {
            if (windowClass == 0)
            {
                var wc = new WNDCLASSEXW
                {
                    cbSize = (uint)sizeof(WNDCLASSEXW), hInstance = inst, lpszClassName = cls, hbrBackground = GetStockObject(4 /* BLACK_BRUSH */),
                    lpfnWndProc = (nint)(delegate* unmanaged[Stdcall]<nint, uint, nuint, nint, nint>)&BlackProc,
                };
                windowClass = RegisterClassExW(&wc);
            }
            const uint exStyle = 0x80000 /* LAYERED */ | 0x20 /* TRANSPARENT: clicks go through */ | 0x8 /* TOPMOST */ | 0x80 /* TOOLWINDOW */ | 0x08000000 /* NOACTIVATE */;
            var h = CreateWindowExW(exStyle, cls, cls, 0x80000000 /* WS_POPUP */, d.X, d.Y, d.Width, d.Height, 0, 0, inst, 0);
            if (h == 0) return 0;
            SetLayeredWindowAttributes(h, 0, 255, 2 /* LWA_ALPHA: fully black */);
            SetWindowDisplayAffinity(h, 0x11 /* WDA_EXCLUDEFROMCAPTURE: TeamViewer and screen sharing see the picture */);
            ShowWindow(h, 4 /* SW_SHOWNOACTIVATE */);
            Place(h, d);
            return h;
        }
    }

    static void Place(nint h, Display d, nint after = -1 /* HWND_TOPMOST */) => SetWindowPos(h, after, d.X, d.Y, d.Width, d.Height, 0x10 /* SWP_NOACTIVATE */);

    /// <summary>Clicks go through; a new screen layout (projector plugged in, resolution changed) covers the screens again.</summary>
    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    static nint BlackProc(nint hwnd, uint msg, nuint wParam, nint lParam)
    {
        try
        {
            if (msg == 0x84 /* WM_NCHITTEST */) return -1;   // HTTRANSPARENT
            if (msg == 0x7E /* WM_DISPLAYCHANGE */ && windows.Count > 0 && windows.Values.First() == hwnd)
                App.Main?.DispatcherQueue.TryEnqueue(() => _ = RefreshLater());
        }
        catch { }
        return DefWindowProcW(hwnd, msg, wParam, lParam);
    }

    static async Task RefreshLater() { await Task.Delay(800); Refresh(); }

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
    private static partial bool ShowWindow(nint hwnd, int cmd);
    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetWindowPos(nint hwnd, nint after, int x, int y, int w, int h, uint flags);
    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetWindowDisplayAffinity(nint hwnd, uint affinity);
    [LibraryImport("user32.dll")]
    private static partial int GetSystemMetrics(int index);
    [LibraryImport("shcore.dll")]
    private static partial int GetDpiForMonitor(nint monitor, int type, out uint dpiX, out uint dpiY);
    [LibraryImport("gdi32.dll")]
    private static partial nint GetStockObject(int obj);
}
