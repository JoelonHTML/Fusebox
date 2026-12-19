using Fusebox.Core.Brightness;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Fusebox.App.Settings.SettingsUi;
using static Fusebox.Core.Strings;

namespace Fusebox.App.Settings;

/// <summary>
/// Settings › Brightness (Mac BrightnessSettings): the sun in the tray on or off, the lowest level for backlight and DDC, and per screen how
/// it is changed, with "Always dim" for monitors whose DDC misbehaves.
/// </summary>
public sealed partial class BrightnessSettingsPage : Page
{
    readonly StackPanel screens = new() { Spacing = 4 };

    public BrightnessSettingsPage()
    {
        InitializeComponent();
        SettingsUi.TranslateOnce(this);

        Body.Children.Add(Card("Brightness in the system tray",
            "A sun with a slider per screen and one for all screens. The laptop screen and monitors that allow it (DDC/CI) change their real brightness; other screens are dimmed with an overlay.",
            Toggle("brightnessMenu")));
        Body.Children.Add(Card("Lowest level", "", LongChoice("brightMin", [(1, "1%"), (5, "5%"), (10, "10%"), (20, "20%")])));

        Body.Children.Add(Section("Screens"));
        Body.Children.Add(screens);
        var again = new Button { Content = L("Find screens again"), Margin = new Thickness(0, 4, 0, 0) };
        again.Click += (_, _) => Brightness.Rebuild();
        Body.Children.Add(again);
        Footer(Body, L("Backlight: the laptop's own light. DDC: the monitor changes its real brightness. Dimming: a dark layer over the screen, for monitors that don't allow DDC (DisplayLink, some docks). It doesn't show in screenshots or when you share your screen."));

        Fill();
        Action changed = () => DispatcherQueue.TryEnqueue(Fill);
        Brightness.ScreensChanged += changed;
        Unloaded += (_, _) => Brightness.ScreensChanged -= changed;
        Kit.WhilePrefs(screens, k => { if (k == "brightnessMenu") Fill(); });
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
            screens.Children.Add(new SettingsCard { Header = s.Model.Name, Description = Brightness.Method(s.Model.Kind), Action = action });
        }
    }
}
