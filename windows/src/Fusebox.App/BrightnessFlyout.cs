using Fusebox.App.Settings;
using Fusebox.Core.Brightness;
using Fusebox.Core.Look;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using static Fusebox.Core.Strings;

namespace Fusebox.App;

/// <summary>
/// The brightness panel above the sun in the tray (Mac: the sun's menu): "All screens" at the top, then one slider per screen with its
/// name, the way it is changed (backlight, DDC, dimming) and its real level. The screen sliders move along with "All screens".
/// Same window shell as <see cref="TrayFlyout"/>: borderless, always on top, closes when you click elsewhere.
/// </summary>
public sealed partial class BrightnessFlyout : Window
{
    const double Wd = 300;
    readonly nint hwnd;
    readonly StackPanel panel = new() { Width = Wd, Padding = new Thickness(14, 12, 14, 12), Spacing = 6 };
    readonly List<(Brightness.Screen S, Slider Slider, TextBlock Value)> rows = [];
    Slider? masterSlider;
    TextBlock? masterValue;
    bool updating;
    long hiddenAt;

    public bool IsOpen { get; private set; }

    public BrightnessFlyout()
    {
        Content = new Grid { Children = { panel } };
        Title = L("Brightness");
        hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        var p = OverlappedPresenter.Create();   // own presenter: casting AppWindow.Presenter threw under Native AOT
        AppWindow.SetPresenter(p);
        p.SetBorderAndTitleBar(true, false);
        p.IsResizable = p.IsMaximizable = p.IsMinimizable = false;
        p.IsAlwaysOnTop = true;
        AppWindow.IsShownInSwitchers = false;
        long ex = Win32.GetWindowLongPtr(hwnd, Win32.GWL_EXSTYLE);
        Win32.SetWindowLongPtr(hwnd, Win32.GWL_EXSTYLE, (nint)((ex | Win32.WS_EX_TOOLWINDOW) & ~Win32.WS_EX_APPWINDOW));
        ThemeService.Attach(this);
        Activated += (_, e) => { if (e.WindowActivationState == WindowActivationState.Deactivated) Hide(); };
        panel.SizeChanged += (_, _) => { if (IsOpen) Place(); };
        Brightness.ScreensChanged += () => { if (IsOpen) Build(); };
        ThemeService.ThemeChanged += () => { if (IsOpen) Build(); };
        Blackout.Changed += () => { if (IsOpen) Build(); };   // turned on or off with a shortcut while the panel is open
    }

    public void Toggle()
    {
        if (IsOpen) { Hide(); return; }
        if (Environment.TickCount64 - hiddenAt < 400) return;   // the click that just closed it must not reopen it
        Open();
    }

    void Open()
    {
        Brightness.CheckScreens();
        Build();
        IsOpen = true;
        Place();
        AppWindow.Show();
        Activate();
        SettingsNative.SetForegroundWindow(hwnd);
    }

    public void Hide()
    {
        if (!IsOpen) return;
        IsOpen = false;
        hiddenAt = Environment.TickCount64;
        AppWindow.Hide();
    }

    void Build()
    {
        panel.Children.Clear();
        rows.Clear();
        (masterSlider, masterValue) = Row(L("All screens"), null, Brightness.Master, bold: true, v =>
        {
            Brightness.SetMaster(v);
            Refresh();
        });
        panel.Children.Add(new Border { Height = 1, Margin = new Thickness(0, 4, 0, 4), Background = ThemeService.Brush("FuseboxSecondary"), Opacity = 0.25 });
        if (Brightness.Screens.Count == 0)
            panel.Children.Add(new TextBlock { Text = L("Looking for screens…"), Foreground = ThemeService.Brush("FuseboxSecondary"), FontSize = 12 });
        foreach (var s in Brightness.Screens)
        {
            var screen = s;
            var (slider, value) = Row(s.Model.Name, Brightness.Method(s.Model.Kind), Brightness.Actual(s), bold: false, v =>
            {
                Brightness.SetScreen(screen, v);
                Refresh();
            });
            rows.Add((s, slider, value));
        }
        panel.Children.Add(new Border { Height = 1, Margin = new Thickness(0, 4, 0, 2), Background = ThemeService.Brush("FuseboxSecondary"), Opacity = 0.25 });
        // Black screen (Settings › Brightness › Black screen): the chosen screens fully black, also with its shortcuts
        var black = new Grid();
        black.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        black.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var blackSwitch = new ToggleSwitch { IsOn = Blackout.On, OnContent = null, OffContent = null, MinWidth = 0, Margin = new Thickness(0, 0, -12, 0) };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(blackSwitch, L("Black screen"));
        blackSwitch.Toggled += (_, _) => Blackout.Set(blackSwitch.IsOn, fromUi: true);
        Grid.SetColumn(blackSwitch, 1);
        black.Children.Add(new TextBlock { Text = L("Black screen"), FontSize = 13, VerticalAlignment = VerticalAlignment.Center, Foreground = ThemeService.Brush("FuseboxText") });
        black.Children.Add(blackSwitch);
        panel.Children.Add(black);
        var again = new HyperlinkButton { Content = L("Find screens again"), Padding = new Thickness(0) };
        again.Click += (_, _) => Brightness.Rebuild();
        var more = new HyperlinkButton { Content = L("More settings…"), Padding = new Thickness(0) };
        more.Click += (_, _) => { Hide(); SettingsWindow.Open("brightness"); };
        var links = new Grid();
        links.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        links.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(more, 1);
        links.Children.Add(again);
        links.Children.Add(more);
        panel.Children.Add(links);
    }

    /// <summary>Name (+ method, small) and the level on the right, the slider below.</summary>
    (Slider, TextBlock) Row(string name, string? method, int value, bool bold, Action<int> changed)
    {
        var head = new Grid();
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var title = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        title.Children.Add(new TextBlock
        {
            Text = name, FontSize = 13, TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 190,
            FontWeight = bold ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal, Foreground = ThemeService.Brush("FuseboxText"),
        });
        if (method != null)
            title.Children.Add(new TextBlock { Text = method, FontSize = 11, VerticalAlignment = VerticalAlignment.Bottom, Foreground = ThemeService.Brush("FuseboxSecondary") });
        var pct = new TextBlock { Text = value + "%", FontSize = 12, Foreground = ThemeService.Brush("FuseboxSecondary"), HorizontalAlignment = HorizontalAlignment.Right };
        Grid.SetColumn(pct, 1);
        head.Children.Add(title);
        head.Children.Add(pct);
        var slider = new Slider { Minimum = 0, Maximum = 100, StepFrequency = 1, Value = value, IsThumbToolTipEnabled = false, Margin = new Thickness(0, -4, 0, 2) };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(slider, name);
        slider.ValueChanged += (_, e) =>
        {
            if (updating) return;
            changed((int)Math.Round(e.NewValue));
        };
        panel.Children.Add(head);
        panel.Children.Add(slider);
        return (slider, pct);
    }

    /// <summary>Every slider to the real level now (they move along with "All screens").</summary>
    void Refresh()
    {
        updating = true;
        try
        {
            if (masterSlider != null) masterSlider.Value = Brightness.Master;
            if (masterValue != null) masterValue.Text = Brightness.Master + "%";
            foreach (var (s, slider, value) in rows)
            {
                int v = Brightness.Actual(s);
                slider.Value = v;
                value.Text = v + "%";
            }
        }
        finally { updating = false; }
    }

    /// <summary>Above the taskbar next to the sun; height = content.</summary>
    void Place()
    {
        double s = Win32.Scale(hwnd);
        panel.Measure(new Windows.Foundation.Size(Wd, double.PositiveInfinity));
        int w = (int)Math.Ceiling(Wd * s), h = (int)Math.Ceiling(panel.DesiredSize.Height * s);
        Box icon;
        if (App.Tray?.IconRect(2) is { } r) icon = r;
        else { Win32.GetCursorPos(out var pt); icon = new Box(pt.X, pt.Y, 1, 1); }
        var work = DisplayArea.GetFromPoint(new((int)icon.X, (int)icon.Y), DisplayAreaFallback.Nearest).WorkArea;
        AppWindow.ResizeClient(new Windows.Graphics.SizeInt32(w, h));
        var outer = AppWindow.Size;
        var (x, y) = Placement.Flyout(icon, new Box(work.X, work.Y, work.Width, work.Height), outer.Width, outer.Height, 12 * s);
        AppWindow.Move(new((int)x, (int)y));
    }
}
