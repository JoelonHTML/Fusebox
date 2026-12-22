using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Fusebox.Core.Docked;
using Fusebox.Platform.Docked;

namespace Fusebox.App;

/// <summary>
/// "Always the highest refresh rate" (Mac Verversing.swift, Prefs "refreshMax", off by default): a monitor that is connected (again) goes straight
/// to the highest refresh rate at the size it has. Also when the option is turned on and when Fusebox starts; in between, a rate chosen by hand
/// stays. Size and scale never change; laptop panels and duplicated screens are left alone. A hidden top-level window hears WM_DISPLAYCHANGE
/// (a message-only window doesn't get it) and only exists while the option is on. Reading and switching run on a background thread.
/// </summary>
public static partial class RefreshMax
{
    static nint window;
    static ushort windowClass;
    static bool started, on;
    static int round;
    static readonly Lock gate = new();
    static readonly HashSet<string> handled = [];                 // connected monitors that had their turn
    static readonly Dictionary<string, DateTime> lastSet = [];

    /// <summary>What happened last, for the CI tour (device names and rates only).</summary>
    public static string Report { get; private set; } = "off";

    public static void Start()
    {
        if (started) return;
        started = true;
        Prefs.Changed += k => { if (k == "refreshMax") App.Main?.DispatcherQueue.TryEnqueue(Apply); };
        Apply();
    }

    static void Apply()
    {
        bool want = Prefs.Bool("refreshMax");
        if (want == on) return;
        on = want;
        if (!on)
        {
            round++;
            if (window != 0) { DestroyWindow(window); window = 0; }
            Report = "off";
            return;
        }
        lock (gate) handled.Clear();
        window = Make();
        Look();
    }

    /// <summary>Forget monitors that went away at once (also when they are back within a second), then look a few times: a monitor
    /// arrives in steps and its modes may come later.</summary>
    static void Look()
    {
        int mine = ++round;
        Task.Run(async () =>
        {
            try
            {
                Forget();
                foreach (int wait in new[] { 1500, 2500, 4000 })
                {
                    await Task.Delay(wait);
                    if (mine != round) return;   // the layout changed again: the newer round takes over
                    Raise(last: wait == 4000);
                }
            }
            catch { }
        });
    }

    static void Forget()
    {
        var now = Fusebox.Platform.Brightness.Displays.List().Select(d => d.Key).ToHashSet();
        lock (gate) handled.RemoveWhere(k => !now.Contains(k));
    }

    static void Raise(bool last)
    {
        var skip = RefreshRate.Skipped();
        var lines = new List<string>();
        lock (gate)
        {
            foreach (var d in Fusebox.Platform.Brightness.Displays.List())
            {
                if (handled.Contains(d.Key)) continue;
                if (skip.Contains(d.Device)) { handled.Add(d.Key); lines.Add($"{d.Device} skipped"); continue; }
                if (RefreshRate.Current(d.Device) is not { } now) continue;
                if (RefreshMath.Pick(RefreshRate.Modes(d.Device), now) is not { } hz)
                {
                    if (last) handled.Add(d.Key);
                    lines.Add($"{d.Device} {now.Hz} Hz is the highest");
                    continue;
                }
                handled.Add(d.Key);
                if (RefreshMath.TooSoon(lastSet.TryGetValue(d.Key, out var t) ? t : null, DateTime.UtcNow)) continue;
                lastSet[d.Key] = DateTime.UtcNow;
                int rc = RefreshRate.Set(d.Device, hz);
                lines.Add($"{d.Device} {now.Hz} -> {hz} Hz: {(rc == 0 ? "ok" : "refused " + rc)}");
            }
        }
        if (lines.Count > 0) Report = string.Join("; ", lines) + (window != 0 ? "" : " (no window)");
    }

    static unsafe nint Make()
    {
        var inst = GetModuleHandleW(null);
        fixed (char* cls = "FuseboxScreens")
        {
            if (windowClass == 0)
            {
                var wc = new WNDCLASSEXW
                {
                    cbSize = (uint)sizeof(WNDCLASSEXW), hInstance = inst, lpszClassName = cls,
                    lpfnWndProc = (nint)(delegate* unmanaged[Stdcall]<nint, uint, nuint, nint, nint>)&Proc,
                };
                windowClass = RegisterClassExW(&wc);
            }
            return CreateWindowExW(0x80 /* TOOLWINDOW */ | 0x08000000 /* NOACTIVATE */, cls, cls, 0x80000000 /* WS_POPUP, never shown */, 0, 0, 0, 0, 0, 0, inst, 0);
        }
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    static nint Proc(nint hwnd, uint msg, nuint wParam, nint lParam)
    {
        try { if (msg == 0x7E /* WM_DISPLAYCHANGE */ && on) Look(); }
        catch { }
        return DefWindowProcW(hwnd, msg, wParam, lParam);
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
}
