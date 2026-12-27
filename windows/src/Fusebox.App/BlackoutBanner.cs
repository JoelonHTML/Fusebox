using Fusebox.Core.Look;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using static Fusebox.Core.Strings;

namespace Fusebox.App;

/// <summary>
/// The notice while the black screen is on: a small bar with a red dot, "Black screen is on", the shortcut and a "Show picture" button.
/// <see cref="Blackout"/> puts it at the top of a screen that stays on, or, when every screen is black, just under the black layer: the hall
/// then sees only black, but remote control (TeamViewer) and screen sharing see the bar, because the black layer is left out of them.
/// </summary>
public sealed partial class BlackoutBanner : Window
{
    public const double W = 380, H = 56;
    readonly TextBlock hint = new() { FontSize = 12 };

    public nint Handle { get; }

    public BlackoutBanner()
    {
        var dot = new TextBlock { Text = "●", Foreground = new SolidColorBrush(ColorHelper.FromArgb(255, 0xE0, 0x2B, 0x2B)), FontSize = 16, VerticalAlignment = VerticalAlignment.Center };
        var title = new TextBlock { Text = L("Black screen is on"), FontWeight = Microsoft.UI.Text.FontWeights.SemiBold };
        hint.Foreground = ThemeService.Brush("FuseboxSecondary");
        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Children = { title, hint } };
        var off = new Button { Content = L("Show picture"), VerticalAlignment = VerticalAlignment.Center };
        off.Click += (_, _) => Blackout.Set(false);
        var grid = new Grid { Padding = new Thickness(14, 6, 10, 6), ColumnSpacing = 10 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(text, 1);
        Grid.SetColumn(off, 2);
        grid.Children.Add(dot);
        grid.Children.Add(text);
        grid.Children.Add(off);
        Content = grid;
        Title = L("Black screen is on");

        Handle = WinRT.Interop.WindowNative.GetWindowHandle(this);
        var p = OverlappedPresenter.Create();   // own presenter: casting AppWindow.Presenter threw under Native AOT
        AppWindow.SetPresenter(p);
        p.SetBorderAndTitleBar(true, false);
        p.IsResizable = p.IsMaximizable = p.IsMinimizable = false;
        p.IsAlwaysOnTop = true;
        AppWindow.IsShownInSwitchers = false;
        long ex = Win32.GetWindowLongPtr(Handle, Win32.GWL_EXSTYLE);
        Win32.SetWindowLongPtr(Handle, Win32.GWL_EXSTYLE, (nint)((ex | Win32.WS_EX_TOOLWINDOW) & ~Win32.WS_EX_APPWINDOW));
        ThemeService.Attach(this);
    }

    /// <summary>The shortcut that turns it off: "Ctrl+Alt+B shows the picture again". Only one that works (another app may own it), or Esc while
    /// <see cref="Blackout"/> caught that.</summary>
    public void Update(bool escape)
    {
        string label = Hotkey.Works("blackToggle") ? Prefs.Str("blackToggleLabel") : Hotkey.Works("blackOff") ? Prefs.Str("blackOffLabel") : escape ? "Esc" : "";
        hint.Text = label.Length > 0 ? L("%@ shows the picture again", label) : L("Also in the tray menu");
    }
}
