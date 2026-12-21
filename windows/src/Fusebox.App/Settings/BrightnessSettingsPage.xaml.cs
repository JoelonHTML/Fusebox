using Fusebox.Core.Brightness;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Fusebox.App.Settings.SettingsUi;
using static Fusebox.Core.Strings;

namespace Fusebox.App.Settings;

/// <summary>
/// Settings › Brightness (Mac BrightnessSettings): the sun in the tray on or off, the lowest level for backlight and DDC, and per screen how
/// it is changed, with "Always dim" for monitors whose DDC misbehaves. Below that the black screen (Windows only): three shortcuts
/// (on or off, on, off), which screens go black, and a 3-second try.
/// </summary>
public sealed partial class BrightnessSettingsPage : Page
{
    readonly StackPanel screens = new() { Spacing = 4 };
    readonly StackPanel blackScreens = new() { Spacing = 4 };

    public BrightnessSettingsPage()
    {
        InitializeComponent();
        SettingsUi.TranslateOnce(this);

        Body.Children.Add(Card("Brightness in the system tray",
            "A sun with a slider per screen and one for all screens. The laptop screen and monitors that allow it (DDC/CI) change their real brightness; other screens are dimmed with an overlay.",
            Toggle("brightnessMenu"), "\uE706"));
        Body.Children.Add(Card("Lowest level", "", LongChoice("brightMin", [(1, "1%"), (5, "5%"), (10, "10%"), (20, "20%")]), "\uE793"));

        Body.Children.Add(Section("Screens"));
        Body.Children.Add(screens);
        var again = new Button { Content = L("Find screens again"), Margin = new Thickness(0, 4, 0, 0) };
        again.Click += (_, _) => Brightness.Rebuild();
        Body.Children.Add(again);
        Footer(Body, L("Backlight: the laptop's own light. DDC: the monitor changes its real brightness. Dimming: a dark layer over the screen, for monitors that don't allow DDC (DisplayLink, some docks). It doesn't show in screenshots or when you share your screen."));

        Body.Children.Add(Section("Black screen"));
        void Shortcut(SettingsCard card, string prefix)
        {
            var conflict = new InfoBar { Severity = InfoBarSeverity.Warning, IsOpen = false, IsClosable = false, Message = L("Another app already uses this shortcut.") };
            card.Action = HotkeyRecorder.Create(card, conflict, prefix);
            Body.Children.Add(card);
            Body.Children.Add(conflict);
        }
        Shortcut(Card("Black screen on or off", "", null, "\uE765"), "blackToggle");
        Shortcut(Card("Black screen on", "", null, "\uE765"), "blackOn");
        Shortcut(Card("Black screen off", "", null, "\uE765"), "blackOff");
        // Without a shortcut: a Stream Deck "Open" action or a script runs Fusebox with --black (a second start hands it to this one)
        string command = $"\"{Environment.ProcessPath}\" --black toggle";
        var copy = new Button { Content = L("Copy") };
        copy.Click += (_, _) =>
        {
            var data = new Windows.ApplicationModel.DataTransfer.DataPackage();
            data.SetText(command);
            Windows.ApplicationModel.DataTransfer.Clipboard.SetContent(data);
        };
        var script = Card("Stream Deck or script", "Let it open this command. Use on or off instead of toggle for two separate buttons.", copy, "\uE756");
        script.Below = new TextBox { Text = command, IsReadOnly = true, FontFamily = new Microsoft.UI.Xaml.Media.FontFamily("Cascadia Mono, Consolas"), FontSize = 12 };
        Body.Children.Add(script);
        Body.Children.Add(Kit.CaptionText(L("Screens that go black")));
        Body.Children.Add(blackScreens);
        var test = new Button { Content = L("Try it (3 seconds)"), Margin = new Thickness(0, 4, 0, 0) };
        test.Click += async (_, _) =>
        {
            test.IsEnabled = false;
            Blackout.Set(true);
            await Task.Delay(3000);
            Blackout.Set(false);
            test.IsEnabled = true;
        };
        Body.Children.Add(test);
        Footer(Body, L("Only the monitors go black: remote control (TeamViewer) and screen sharing still see the picture, with a bar saying the black screen is on. It covers everything, also a presentation or a video, and works with brightness on or off. The same shortcut, the bar or the tray menu shows the picture again. A remote or Stream Deck that sends one of these shortcuts works too."));

        Fill();
        FillBlack();
        Action changed = () => DispatcherQueue.TryEnqueue(() => { Fill(); FillBlack(); });
        Brightness.ScreensChanged += changed;
        Unloaded += (_, _) => Brightness.ScreensChanged -= changed;
        Kit.WhilePrefs(screens, k => { if (k == "brightnessMenu") Fill(); });
    }

    /// <summary>One switch per connected screen: does it go black? (Works without brightness, so the screens are read here.)</summary>
    void FillBlack()
    {
        blackScreens.Children.Clear();
        int n = 0;
        foreach (var d in Fusebox.Platform.Brightness.Displays.List())
        {
            n++;
            string key = d.Key;
            string name = Brightness.Screens.FirstOrDefault(s => s.Display.Key == key)?.Model.Name ?? BrightnessMath.Name(d.Description, n, false);
            string size = $"{d.Width} × {d.Height}" + (d.Primary ? " · " + L("main screen") : "");
            var t = new ToggleSwitch { IsOn = BlackoutMath.GoesBlack(Prefs.Str("blackSkip"), key), MinWidth = 0 };
            t.Toggled += (_, _) => { Prefs.Set("blackSkip", BlackoutMath.SetBlack(Prefs.Str("blackSkip"), key, t.IsOn)); Blackout.Refresh(); };
            blackScreens.Children.Add(new SettingsCard { Header = name, Description = size, Action = t, Glyph = "\uE7F4" });
        }
    }

    void Fill()
    {
        screens.Children.Clear();
        if (Brightness.Screens.Count == 0)
        {
            screens.Children.Add(Kit.CaptionText(Brightness.On ? L("Looking for screens…") : L("Turn brightness on to see your screens.")));
            return;
        }
        foreach (var s in Brightness.Screens)
        {
            string key = s.Model.Key;
            object? action = null;
            if (s.Model.Kind != ScreenKind.Builtin)
                action = Kit.Pick([("auto", L("Automatic")), ("dim", L("Always dim"))], Brightness.Forced(key) ? "dim" : "auto", id => Brightness.Force(key, id == "dim"));
            screens.Children.Add(new SettingsCard { Header = s.Model.Name, Description = Brightness.Method(s.Model.Kind), Action = action, Glyph = "\uE7F4" });
        }
    }
}
