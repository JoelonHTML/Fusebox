using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Fusebox.Core.Settings;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;

namespace Fusebox.App;

/// <summary>
/// Global shortcuts. "hotkey" (Prefs "hotkeyCode" = virtual key, −1 = off; "hotkeyMods" = MOD_* flags; default Ctrl+Alt+F) shows or hides
/// the main window; "blackToggle", "blackOn" and "blackOff" (off by default) turn the black screen (<see cref="Blackout"/>) on and off.
/// RegisterHotKey posts WM_HOTKEY to a hidden message-only window of our own, so the shortcuts never depend on the
/// WinUI window and its message handling. A key needs Ctrl or Alt, except F13–F24, Pause and Scroll Lock (<see cref="HotkeyLogic.Valid"/>).
/// </summary>
public static unsafe partial class Hotkey
{
    /// <summary>Pref prefix (…Code, …Mods, …Label) → id for RegisterHotKey and what the shortcut does.</summary>
    static readonly (string Prefix, int Id, Action Run)[] Slots =
    [
        ("hotkey", 0x4642, Toggle),
        ("blackToggle", 0x4643, () => Blackout.Toggle()),
        ("blackOn", 0x4644, () => Blackout.Set(true)),
        ("blackOff", 0x4645, () => Blackout.Set(false)),
    ];
    const int EscapeId = 0x4646;
    static nint hwnd, mainHwnd;
    static Window? window;
    static bool suspended;
    static readonly HashSet<string> registered = [];

    /// <summary>Raised on the UI thread after the shortcuts were registered again (Settings shows whether each one works).</summary>
    public static event Action? Changed;

    /// <summary>False when another program already owns the combination.</summary>
    public static bool Registered => registered.Contains("hotkey");

    /// <summary>A shortcut is set but Windows refused it (another app owns it).</summary>
    public static bool Conflict => ConflictFor("hotkey");

    public static bool ConflictFor(string prefix) => !suspended && Prefs.Int(prefix + "Code") > 0 && !registered.Contains(prefix);

    public static bool Works(string prefix) => registered.Contains(prefix);

    /// <summary>While the Settings recorder listens, the shortcuts must not trigger themselves.</summary>
    public static void Suspend(bool on) { suspended = on; Apply(); }

    public static void Start(Window w)
    {
        window = w;
        mainHwnd = WinRT.Interop.WindowNative.GetWindowHandle(w);
        fixed (char* cls = "FuseboxHotkeys")
        {
            var wc = new WNDCLASSEXW
            {
                cbSize = (uint)sizeof(WNDCLASSEXW),
                lpfnWndProc = (nint)(delegate* unmanaged[Stdcall]<nint, uint, nuint, nint, nint>)&WndProc,
                hInstance = GetModuleHandleW(null),
                lpszClassName = cls,
            };
            RegisterClassExW(&wc);
            hwnd = CreateWindowExW(0, cls, cls, 0, 0, 0, 0, 0, -3 /* HWND_MESSAGE */, 0, wc.hInstance, 0);
        }
        Prefs.Changed += k => { if (Slots.Any(s => k == s.Prefix + "Code" || k == s.Prefix + "Mods")) window?.DispatcherQueue.TryEnqueue(Apply); };
        Apply();
    }

    public static void Apply()
    {
        if (hwnd == 0) return;
        foreach (var (prefix, id, _) in Slots)
        {
            if (registered.Remove(prefix)) SettingsNative.UnregisterHotKey(hwnd, id);
            int code = Prefs.Int(prefix + "Code"), mods = Prefs.Int(prefix + "Mods") & 0xF;   // MOD_ALT|CONTROL|SHIFT|WIN
            if (!suspended && HotkeyLogic.Valid(code, mods) && SettingsNative.RegisterHotKey(hwnd, id, (uint)mods | SettingsNative.MOD_NOREPEAT, (uint)code))
                registered.Add(prefix);
        }
        Changed?.Invoke();
    }

    /// <summary>Esc turns the black screen off, only while <see cref="Blackout"/> asks for it (no other way back). True when Windows gave it to us.</summary>
    public static bool CatchEscape(bool on)
    {
        if (hwnd == 0) return false;
        if (on) return SettingsNative.RegisterHotKey(hwnd, EscapeId, SettingsNative.MOD_NOREPEAT, 0x1B /* VK_ESCAPE */);
        SettingsNative.UnregisterHotKey(hwnd, EscapeId);
        return false;
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    static nint WndProc(nint h, uint msg, nuint wParam, nint lParam)
    {
        try
        {
            if (msg == SettingsNative.WM_HOTKEY)
            {
                if ((int)wParam == EscapeId) { window?.DispatcherQueue.TryEnqueue(() => Blackout.Set(false)); return 0; }
                foreach (var s in Slots)
                    if ((int)wParam == s.Id) { var run = s.Run; window?.DispatcherQueue.TryEnqueue(() => run()); return 0; }
            }
        }
        catch { }
        return DefWindowProcW(h, msg, wParam, lParam);
    }

    /// <summary>In front → hide (keeps measuring). Otherwise show, restore and bring to front.</summary>
    public static void Toggle()
    {
        if (window == null) return;
        var aw = window.AppWindow;
        bool minimized = aw.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized };
        if (aw.IsVisible && !minimized && SettingsNative.GetForegroundWindow() == mainHwnd)
        {
            // Hide to the tray; without a tray icon minimize, so the taskbar button stays (never unreachable).
            if (App.Tray is { Visible: true }) aw.Hide(); else App.ToTaskbar();
            return;
        }
        aw.Show();
        if (aw.Presenter is OverlappedPresenter p && minimized) p.Restore();
        window.Activate();
        SettingsNative.SetForegroundWindow(mainHwnd);
    }

    /// <summary>CI: press a key the way a keyboard or Stream Deck would (SendInput), to test a shortcut end to end.</summary>
    public static uint Press(int vk)
    {
        var inputs = stackalloc INPUT[2];
        inputs[0] = new INPUT { type = 1, ki = new KEYBDINPUT { wVk = (ushort)vk } };
        inputs[1] = new INPUT { type = 1, ki = new KEYBDINPUT { wVk = (ushort)vk, dwFlags = 2 /* KEYUP */ } };
        return SendInput(2, inputs, sizeof(INPUT));
    }

    /// <summary>CI: hand our window the message Windows sends for a shortcut, to test everything after Windows' own part.</summary>
    public static void Post(string prefix)
    {
        foreach (var s in Slots) if (s.Prefix == prefix) PostMessageW(hwnd, SettingsNative.WM_HOTKEY, (nuint)s.Id, 0);
    }

    [StructLayout(LayoutKind.Sequential)]
    struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public nint dwExtraInfo; }

    /// <summary>INPUT with the union sized like MOUSEINPUT (the largest member), so sizeof matches Windows' own.</summary>
    [StructLayout(LayoutKind.Explicit, Size = 40)]
    struct INPUT { [FieldOffset(0)] public uint type; [FieldOffset(8)] public KEYBDINPUT ki; }

    [StructLayout(LayoutKind.Sequential)]
    struct WNDCLASSEXW
    {
        public uint cbSize, style;
        public nint lpfnWndProc;
        public int cbClsExtra, cbWndExtra;
        public nint hInstance, hIcon, hCursor, hbrBackground;
        public char* lpszMenuName, lpszClassName;
        public nint hIconSm;
    }

    [LibraryImport("kernel32.dll")]
    private static partial nint GetModuleHandleW(char* name);
    [LibraryImport("user32.dll")]
    private static partial ushort RegisterClassExW(WNDCLASSEXW* wc);
    [LibraryImport("user32.dll")]
    private static partial nint CreateWindowExW(uint exStyle, char* cls, char* name, uint style, int x, int y, int w, int h, nint parent, nint menu, nint instance, nint param);
    [LibraryImport("user32.dll")]
    private static partial nint DefWindowProcW(nint hwnd, uint msg, nuint wParam, nint lParam);
    [LibraryImport("user32.dll")]
    private static partial uint SendInput(uint count, INPUT* inputs, int size);
    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool PostMessageW(nint hwnd, uint msg, nuint wParam, nint lParam);
}
