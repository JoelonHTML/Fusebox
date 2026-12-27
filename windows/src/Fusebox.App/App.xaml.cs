using Fusebox.App.Settings;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.Windows.AppLifecycle;

namespace Fusebox.App;

public partial class App : Application
{
    static Task? gistLoad;
    public static MainWindow? Main { get; private set; }
    public static readonly LiveHub Live = new();
    public static Tray? Tray { get; private set; }
    public static bool Quitting { get; private set; }

    public App() => InitializeComponent();

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        Main = new MainWindow();
        Live.Watched = () => Main is { NobodyLooks: false } && (Main.IsOnScreen || (Tray?.FlyoutOpen ?? false));
        // Started at login: the window isn't shown at all (no flash, no stolen focus); Boot puts it on the taskbar when there is no tray icon.
        // Without a window on screen, closing Settings must not end the app.
        if (Boot.Background && !Boot.NeedsSetup) DispatcherShutdownMode = DispatcherShutdownMode.OnExplicitShutdown;
        else Main.Activate();
        Live.Start();
        // Tray icon unless its style is "off" (Mac menubarStyle). Prefs never allows it off together with the taskbar button.
        // The brightness sun lives in the same tray window, so the tray also exists for it alone.
        if (Prefs.Str("menubarStyle") != "off" || Prefs.Bool("brightnessMenu")) Tray = new Tray();
        Brightness.Start();
        RefreshMax.Start();   // highest refresh rate when a monitor is connected (off by default)
        Prefs.Changed += k =>
        {
            if (k == "brightnessMenu" && Prefs.Bool("brightnessMenu") && Tray == null) Main.DispatcherQueue.TryEnqueue(() => Tray ??= new Tray());
            if (k != "menubarStyle") return;
            Main.DispatcherQueue.TryEnqueue(() =>
            {
                bool on = Prefs.Str("menubarStyle") != "off";
                if (on && Tray == null) Tray = new Tray();
                else Tray?.SetVisible(on);
                if (!on && !Main.AppWindow.IsVisible) ToTaskbar();   // it was hidden to the icon that just went
            });
        };
        Boot.OnLaunched();
        // Tray flyout score row = today's Checkup gist (cached ≤ 10 min; loading it once is cheap: today's CSVs).
        TrayFlyout.GistProvider = () =>
        {
            if (gistLoad is not { IsCompleted: false }) gistLoad = Fusebox.App.Pages.CheckupData.GistAsync();   // one load at a time
            return Fusebox.App.Pages.CheckupData.GistNow() is { } g ? new TrayGist(g.Score, g.Reason, g.TipHead, g.TipRest, g.TipSerious) : null;
        };
        if (Environment.GetEnvironmentVariable("FUSEBOX_SMOKE") == "1") SmokeTour();
        // A second Fusebox start redirects here (Program.Main): bring this window back.
        // "Fusebox.exe --black on|off|toggle" (Stream Deck, a script): only the black screen, the window stays where it is.
        AppInstance.GetCurrent().Activated += (_, e) =>
        {
            string? black = null;
            try
            {
                if (e.Kind == ExtendedActivationKind.Launch && e.Data is Windows.ApplicationModel.Activation.ILaunchActivatedEventArgs l)
                    black = Fusebox.Core.Brightness.BlackoutMath.Command(l.Arguments.Split(' ', StringSplitOptions.RemoveEmptyEntries));
            }
            catch { }
            Main.DispatcherQueue.TryEnqueue(() => { if (black != null) Blackout.Run(black); else ShowMain(); });
        };
    }

    /// <summary>
    /// CI only: Live 20 s, then every other tab 5 s, then the Settings window 5 s (the workflow screenshots each), then quit cleanly.
    /// Writes per page how long opening took and the longest UI-thread stall (a 100 ms heartbeat that arrived late).
    /// </summary>
    /// <summary>Every Settings page gets a screenshot in CI (Battery only exists with a battery).</summary>
    static readonly string[] SettingsShots = ["live", "processes", "checkup", "network", "docked", "menubar", "brightness", "alerts", "programlog", "data", "about"];

    static void SmokeTour()
    {
        // Pass 1: default size, system (light) appearance. Pass 2: wide window, dark appearance, plus Settings › Appearance.
        var tabs = MainWindow.Tabs.Select(t => t.Tag).ToList();
        var items = tabs.Append("Settings").Append("wide-dark").Concat(tabs).Append("Settings:look").Concat(SettingsShots.Select(id => "Settings:" + id)).Append("tray").Append("close-settings").Append("hotkey").Append("refresh").ToList();
        var report = new System.Text.StringBuilder();
        var clock = System.Diagnostics.Stopwatch.StartNew();
        long lastBeat = 0, worst = 0;
        var beat = Main!.DispatcherQueue.CreateTimer();
        beat.Interval = TimeSpan.FromMilliseconds(100);
        beat.Tick += (_, _) => { long now = clock.ElapsedMilliseconds; worst = Math.Max(worst, now - lastBeat - 100); lastBeat = now; };
        lastBeat = clock.ElapsedMilliseconds;
        beat.Start();
        int i = 0;
        bool hotkeyOk = false;
        string Shows(string tag) => tag.StartsWith("Settings") ? SettingsWindow.Current?.CurrentPage ?? "no Settings window" : tag is "wide-dark" or "tray" ? (Tray?.FlyoutOpen == true ? "flyout open" : "-") : Main.CurrentPage;
        void Go(string tag)
        {
            if (tag == "wide-dark")
            {
                SettingsWindow.Current?.Close();
                Prefs.Set("appearanceMode", "dark");
                foreach (var k in new[] { "netConnDetails", "netLinkDetails", "netSpeedDetails" }) Prefs.Set(k, true);   // pass 2 shows Network with all card details open (the page must still scroll)
                Main.AppWindow.Resize(new Windows.Graphics.SizeInt32(1000, 680));
                Main.AppWindow.Move(new Windows.Graphics.PointInt32(10, 10));
                Main.Activate();
            }
            else if (tag.StartsWith("Settings:")) SettingsWindow.Open(tag[9..]);
            else if (tag == "tray") Tray?.ToggleFlyout();
            else if (tag == "close-settings") SettingsWindow.Current?.Close();
            // The black screen shortcut end to end: F13 as the on/off shortcut, pressed through SendInput like a Stream Deck does
            else if (tag == "hotkey")
            {
                // 1. Registered with Windows? 2. A real key press (SendInput; a CI desktop may not take it). 3. The message itself, posted to our
                // window: everything after Windows' own part must turn the black screen on and off.
                Prefs.Set("blackToggleCode", 0x7C);
                Prefs.Set("blackToggleMods", 0);
                Hotkey.Apply();
                bool registeredOk = Hotkey.Works("blackToggle");
                uint sent = Hotkey.Press(0x7C);
                bool keyOn = false, postOn = false;
                void After(double s, Action a)
                {
                    var tm = Main.DispatcherQueue.CreateTimer();
                    tm.Interval = TimeSpan.FromSeconds(s);
                    tm.IsRepeating = false;
                    tm.Tick += (_, _) => a();
                    tm.Start();
                }
                After(1, () =>
                {
                    keyOn = Blackout.On;
                    Blackout.Set(false);
                    Hotkey.Post("blackToggle");
                    After(1, () =>
                    {
                        postOn = Blackout.On;
                        Hotkey.Post("blackToggle");
                        After(1, () =>
                        {
                            bool postOff = !Blackout.On;
                            hotkeyOk = registeredOk && postOn && postOff;
                            report.AppendLine($"hotkey black: {(hotkeyOk ? "ok" : "FAILED")} (registered {registeredOk}; SendInput sent {sent} → black {keyOn}; posted message → black {postOn}, again → off {postOff})");
                            Blackout.Set(false);
                        });
                    });
                });
            }
            // Option on: our hidden window must exist and look at every screen (a CI VM usually has one refresh rate, so nothing to raise)
            else if (tag == "refresh")
            {
                Prefs.Set("refreshMax", true);
                var tm = Main.DispatcherQueue.CreateTimer();
                tm.Interval = TimeSpan.FromSeconds(3);
                tm.IsRepeating = false;
                tm.Tick += (_, _) => report.AppendLine("refresh: " + RefreshMax.Report);
                tm.Start();
            }
            else Main.Open(tag);
        }
        var t = Main.DispatcherQueue.CreateTimer();
        t.Interval = TimeSpan.FromSeconds(20);   // first 20 s on Live: the workflow measures idle CPU there
        t.Tick += (_, _) =>
        {
            if (t.Interval != TimeSpan.FromSeconds(5)) { t.Stop(); t.Interval = TimeSpan.FromSeconds(5); t.Start(); }   // a new interval only applies after a restart
            report.AppendLine($"{items[i]}: longest UI stall {worst} ms, shows {Shows(items[i])}");
            worst = 0;
            if (++i < items.Count)
            {
                long t0 = clock.ElapsedMilliseconds;
                try { Go(items[i]); }
                catch (Exception e) { Program.CrashLog(e); report.Append($"{items[i]}: FAILED {e.GetType().Name}; "); }
                report.Append($"{items[i]}: opened at {t0 / 1000.0:0.0} s, open {clock.ElapsedMilliseconds - t0} ms; ");
                lastBeat = clock.ElapsedMilliseconds;
                return;
            }
            t.Stop(); beat.Stop();
            report.AppendLine($"presenter check: main window presenter is OverlappedPresenter = {Main.AppWindow.Presenter is OverlappedPresenter} ({Main.AppWindow.Presenter?.GetType().Name})");
            // The black screen shortcut must work: without smoke-ok.txt the workflow fails ("Tour did not finish") and prints crash.log
            // The black screen shortcut must work: without smoke-ok.txt the workflow fails ("Tour did not finish"); the reason is in the
            // diagnostics artifact (shots/hotkey.txt) and crash.log
            try { File.WriteAllText(Path.Combine(AppContext.BaseDirectory, "..", "..", "shots", "hotkey.txt"), report.ToString()); } catch { }
            if (!hotkeyOk) Program.CrashLog(new Exception("Black screen shortcut test failed\n" + report));
            else File.WriteAllText(Path.Combine(AppContext.BaseDirectory, "smoke-ok.txt"), report.ToString());
            Quit();
        };
        t.Start();
    }

    /// <summary>Bring the main window back (tray, hotkey, second launch).</summary>
    public static void ShowMain()
    {
        if (Main == null) return;
        Main.AppWindow.Show();
        if (Main.AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } p) p.Restore();
        Main.Activate();
        SettingsNative.SetForegroundWindow(WinRT.Interop.WindowNative.GetWindowHandle(Main));   // Activate alone leaves an open window behind other apps
        Live.Refresh();
    }

    /// <summary>Main window minimized with a taskbar button, without taking the focus: the way back when there is no tray icon.</summary>
    public static void ToTaskbar()
    {
        if (Main == null) return;
        Main.AppWindow.IsShownInSwitchers = true;   // also with "dockIcon" off: the tray icon may be missing because Windows refused it
        if (!Main.AppWindow.IsVisible)
        {
            parked = true;
            SettingsNative.ShowWindow(WinRT.Interop.WindowNative.GetWindowHandle(Main), 7 /* SW_SHOWMINNOACTIVE: straight to minimized, no flash */);
        }
        else if (Main.AppWindow.Presenter is OverlappedPresenter p) p.Minimize();
    }

    static bool parked;   // hidden window put on the taskbar by ToTaskbar

    /// <summary>The tray icon came after all (<see cref="Tray"/> tried again): a window that only waited on the taskbar goes back to it.</summary>
    public static void TrayIsBack()
    {
        if (Main == null) return;
        if (parked && !Main.IsOnScreen) Main.AppWindow.Hide();
        parked = false;
        Main.AppWindow.IsShownInSwitchers = Prefs.Bool("dockIcon");
    }

    /// <summary>Main window on a tab (tray flyout tiles, notifications).</summary>
    public static void ShowMain(string tag, object? parameter = null)
    {
        ShowMain();
        Main?.Open(tag, parameter);
    }

    static bool stopLogged;

    /// <summary>
    /// Windows shuts down or signs out: only save what is still in memory (WM_ENDSESSION; the process ends right after). An installer that wants
    /// Fusebox closed sends the same message without ending the process: so keep measuring, and Quit must still work.
    /// </summary>
    public static void EndSession()
    {
        if (Quitting) return;
        if (!stopLogged) { stopLogged = true; Logbook.Stop(); }
        Live.Save();
        Prefs.Store.Flush();   // settings are written up to 0.3 s late
    }

    /// <summary>Really quit: flush the logs, remove the tray icon, close everything.</summary>
    public static void Quit()
    {
        if (Quitting) return;
        Quitting = true;
        // Safety net: should a window or a log keep the process alive, end it anyway (an update waits for this process, and rolls back after 2 min)
        _ = Task.Run(async () => { await Task.Delay(10_000); Environment.Exit(0); });
        if (!stopLogged) Logbook.Stop();
        Blackout.Shutdown();
        Live.Shutdown();
        Prefs.Store.Flush();
        Tray?.Dispose();
        Current.Exit();
    }
}
