using System.Runtime.InteropServices;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;

namespace Fusebox.App;

/// <summary>
/// Global shortcuts. "hotkey" (Prefs "hotkeyCode" = virtual key, −1 = off; "hotkeyMods" = MOD_* flags; default Ctrl+Alt+F) shows or hides
/// the main window; "blackToggle", "blackOn" and "blackOff" (off by default) turn the black screen (<see cref="Blackout"/>) on and off.
/// RegisterHotKey posts WM_HOTKEY to the window, which we read through a comctl32 window subclass (no message loop of our own).
/// </summary>
public static unsafe class Hotkey
{
    /// <summary>Pref prefix (…Code, …Mods, …Label) → id for RegisterHotKey and what the shortcut does.</summary>
    static readonly (string Prefix, int Id, Action Run)[] Slots =
    [
        ("hotkey", 0x4642, Toggle),
        ("blackToggle", 0x4643, () => Blackout.Toggle()),
        ("blackOn", 0x4644, () => Blackout.Set(true)),
        ("blackOff", 0x4645, () => Blackout.Set(false)),
    ];
    static nint hwnd;
    static Window? window;
    static bool installed, suspended;
    static readonly HashSet<string> registered = [];

    /// <summary>False when another program already owns the combination.</summary>
    public static bool Registered => registered.Contains("hotkey");

    /// <summary>A shortcut is set but Windows refused it (another app owns it).</summary>
    public static bool Conflict => ConflictFor("hotkey");

    public static bool ConflictFor(string prefix) => !suspended && Prefs.Int(prefix + "Code") > 0 && !registered.Contains(prefix);

    /// <summary>While the Settings recorder listens, the shortcuts must not trigger themselves.</summary>
    public static void Suspend(bool on) { suspended = on; Apply(); }

    public static void Start(Window w)
    {
        window = w;
        hwnd = WinRT.Interop.WindowNative.GetWindowHandle(w);
        Prefs.Changed += k => { if (Slots.Any(s => k == s.Prefix + "Code" || k == s.Prefix + "Mods")) window?.DispatcherQueue.TryEnqueue(Apply); };
        Apply();
    }

    public static void Apply()
    {
        if (hwnd == 0) return;
        if (!installed) installed = SettingsNative.SetWindowSubclass(hwnd, &WndProc, 1, 0);
        foreach (var (prefix, id, _) in Slots)
        {
            if (registered.Remove(prefix)) SettingsNative.UnregisterHotKey(hwnd, id);
            int code = Prefs.Int(prefix + "Code"), mods = Prefs.Int(prefix + "Mods") & 0xF;   // MOD_ALT|CONTROL|SHIFT|WIN
            if (code > 0 && mods != 0 && !suspended && SettingsNative.RegisterHotKey(hwnd, id, (uint)mods | SettingsNative.MOD_NOREPEAT, (uint)code))
                registered.Add(prefix);
        }
    }

    [UnmanagedCallersOnly]   // platform default = stdcall on x64/arm64, matches delegate* unmanaged
    static nint WndProc(nint h, uint msg, nuint wParam, nint lParam, nuint id, nuint data)
    {
        if (msg == SettingsNative.WM_HOTKEY)
            foreach (var s in Slots)
                if ((int)wParam == s.Id) { window?.DispatcherQueue.TryEnqueue(() => s.Run()); return 0; }
        return SettingsNative.DefSubclassProc(h, msg, wParam, lParam);
    }

    /// <summary>In front → hide (keeps measuring). Otherwise show, restore and bring to front.</summary>
    public static void Toggle()
    {
        if (window == null) return;
        var aw = window.AppWindow;
        bool minimized = aw.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized };
        if (aw.IsVisible && !minimized && SettingsNative.GetForegroundWindow() == hwnd)
        {
            // Hide to the tray; without a tray icon minimize, so the taskbar button stays (never unreachable).
            if (App.Tray is { Visible: true }) aw.Hide(); else if (aw.Presenter is OverlappedPresenter op) op.Minimize();
            return;
        }
        aw.Show();
        if (aw.Presenter is OverlappedPresenter p && minimized) p.Restore();
        window.Activate();
        SettingsNative.SetForegroundWindow(hwnd);
    }
}
