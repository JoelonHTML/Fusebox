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
/// are raised above other always-on-top windows (a slide show, a video player) every second. Everything runs on the UI thread.
/// </summary>
public static partial class Blackout
{
    static readonly Dictionary<string, nint> windows = [];
    static List<Display> shown = [];
    static DispatcherQueueTimer? keepOnTop;
    static ushort windowClass;

    public static bool On { get; private set; }

    /// <summary>Raised on the UI thread when the black screen goes on or off.</summary>
    public static event Action? Changed;

    public static void Toggle() => Set(!On);

    public static void Set(bool black)
    {
        if (black == On) return;
        On = black;
        if (black) Show(); else Hide();
        Changed?.Invoke();
    }

    /// <summary>Settings changed which screens go black: follow at once while black.</summary>
    public static void Refresh() { if (On) Show(); }

    static void Show()
    {
        var all = Displays.List();
        var keys = BlackoutMath.Targets(all.Select(d => d.Key), Prefs.Str("blackSkip"));
        shown = all.Where(d => keys.Contains(d.Key)).ToList();
        foreach (var k in windows.Keys.Where(k => !keys.Contains(k)).ToList()) { DestroyWindow(windows[k]); windows.Remove(k); }
        foreach (var d in shown)
        {
            if (windows.TryGetValue(d.Key, out var h)) Place(h, d);
            else { var n = Make(d); if (n != 0) windows[d.Key] = n; }
        }
        if (keepOnTop == null && App.Main?.DispatcherQueue is { } q)
        {
            keepOnTop = q.CreateTimer();
            keepOnTop.Interval = TimeSpan.FromSeconds(1);
            keepOnTop.Tick += (_, _) => { foreach (var d in shown) if (windows.TryGetValue(d.Key, out var h)) Place(h, d); };
        }
        keepOnTop?.Start();
    }

    static void Hide()
    {
        keepOnTop?.Stop();
        foreach (var h in windows.Values) DestroyWindow(h);
        windows.Clear();
        shown = [];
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
            ShowWindow(h, 4 /* SW_SHOWNOACTIVATE */);
            Place(h, d);
            return h;
        }
    }

    static void Place(nint h, Display d) => SetWindowPos(h, -1 /* HWND_TOPMOST */, d.X, d.Y, d.Width, d.Height, 0x10 /* SWP_NOACTIVATE */);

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
    [LibraryImport("gdi32.dll")]
    private static partial nint GetStockObject(int obj);
}
