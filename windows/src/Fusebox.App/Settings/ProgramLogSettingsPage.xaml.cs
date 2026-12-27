using System.Diagnostics;
using System.Globalization;
using Fusebox.App.Pages;
using Fusebox.Core;
using Fusebox.Core.Checkup;
using Fusebox.Core.Logbook;
using Fusebox.Core.Reports;
using Fusebox.Platform.Checkup;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using static Fusebox.App.Settings.SettingsUi;
using static Fusebox.Core.Strings;

namespace Fusebox.App.Settings;

/// <summary>
/// Settings › Program log (Windows only): the program log on or off (off by default), a period, the PDF report in the Stadslicht look with
/// a short advice, the CSV exports (log lines, minutes), the log folder, and the latest log lines.
/// </summary>
public sealed partial class ProgramLogSettingsPage : Page
{
    readonly StackPanel latest = new() { Spacing = 2 };
    int days = 7;

    public ProgramLogSettingsPage()
    {
        InitializeComponent();
        SettingsUi.TranslateOnce(this);

        Body.Children.Add(Card("Program log",
            "Keeps track of programs that open, close, crash or stop responding, unexpected restarts, sleep, Windows updates, busy moments, full memory, a full disk and a lost network. For a PC that runs on its own. Uses what Fusebox already measures: hardly any extra work.",
            Toggle("programLog"), "\uE81C"));

        Body.Children.Add(Section("Report"));
        Body.Children.Add(Card("Period", "", Kit.Pick(LogPeriods.Days.Select(d => (d.ToString(CultureInfo.InvariantCulture), LogPeriods.Title(d))).ToArray(), "7",
            id => days = int.Parse(id, CultureInfo.InvariantCulture)), "\uE787"));
        var pdf = new Button { Content = L("PDF report…") };
        pdf.Click += async (_, _) => await SavePdf(pdf);
        Body.Children.Add(Card("PDF report", "With the numbers, a short advice, graphs and the problems. In the style of the De Stad lighting app.", pdf, "\uEA90"));
        var csv = new Button { Content = L("Log as CSV…") };
        csv.Click += async (_, _) => await SaveCsv(false);
        var minutes = new Button { Content = L("Minutes as CSV…") };
        minutes.Click += async (_, _) => await SaveCsv(true);
        Body.Children.Add(Card("CSV", "For Excel or Numbers: every log line, or one row per minute with processor, memory, disk and network.", Kit.Row(8, csv, minutes), "\uE9F9"));
        var folder = new Button { Content = L("Open log folder") };
        folder.Click += (_, _) =>
        {
            try { Directory.CreateDirectory(CsvLog.Dir); Process.Start(new ProcessStartInfo("explorer.exe", $"\"{CsvLog.Dir}\"") { UseShellExecute = true }); } catch { }
        };
        Body.Children.Add(Card("Log files", "logboek-YYYY-MM-DD.csv in Documents\\Fusebox. They are kept as long as the other logs (Settings › Privacy).", folder, "\uE8B7"));

        Body.Children.Add(Section("Latest"));
        Body.Children.Add(latest);
        Footer(Body, L("Nothing leaves this PC. The log has program names only: no user name, no files, no websites."));

        Fill();
        Action written = () => DispatcherQueue.TryEnqueue(Fill);
        Logbook.Written += written;
        Unloaded += (_, _) => Logbook.Written -= written;
        Kit.WhilePrefs(latest, k => { if (k == "programLog") Fill(); });
    }

    /// <summary>The newest 15 lines (today and yesterday), newest first, with a coloured dot per level.</summary>
    void Fill()
    {
        latest.Children.Clear();
        var now = DateTime.Now;
        var lines = LogCsv.Read(now.AddDays(-1).Date, now).OrderByDescending(e => e.Time).Take(15).ToList();
        if (lines.Count == 0)
        {
            latest.Children.Add(Kit.CaptionText(Logbook.On ? L("No log lines yet. The first appear within a few minutes.") : L("Turn the program log on to start.")));
            return;
        }
        foreach (var e in lines)
        {
            var row = new Grid { ColumnSpacing = 10, Padding = new Thickness(12, 6, 12, 6) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(70) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var color = e.Level >= 2 ? Windows.UI.Color.FromArgb(255, 0xC4, 0x2B, 0x1C) : e.Level == 1 ? Windows.UI.Color.FromArgb(255, 0xC8, 0x86, 0x2A) : Windows.UI.Color.FromArgb(255, 0x39, 0x8B, 0x4E);
            var dot = new TextBlock { Text = "●", Foreground = new SolidColorBrush(color), VerticalAlignment = VerticalAlignment.Center };
            var when = new TextBlock { Text = e.Time.Date == now.Date ? e.Time.ToString("HH:mm", CultureInfo.InvariantCulture) : e.Time.ToString("ddd HH:mm", Strings.Culture), Opacity = 0.7 };
            var what = new TextBlock { Text = string.Join(" · ", new[] { LogKinds.Text(e.Kind), e.Program, e.Detail }.Where(s => s.Length > 0)), TextTrimming = TextTrimming.CharacterEllipsis };
            Grid.SetColumn(when, 1);
            Grid.SetColumn(what, 2);
            row.Children.Add(dot);
            row.Children.Add(when);
            row.Children.Add(what);
            latest.Children.Add(row);
        }
    }

    /// <summary>The period's log lines, minutes and apps, read on the worker the save runs on. Up to 30 days: nothing of it stays in memory.</summary>
    static LogbookInput Load(int days, string pc, bool minutesOnly = false)
    {
        var now = DateTime.Now;
        var (from, to) = LogPeriods.Range(days, now);
        var minutes = new List<CsvLog.Minute>();
        var apps = new List<Fusebox.Core.Processes.AppsLog.Row>();
        for (var d = from.Date; d <= to.Date; d = d.AddDays(1))
        {
            var day = DayLoader.Load(d, keep: false, minutesOnly: minutesOnly);
            minutes.AddRange(day.Minutes.Where(m => m.Time >= from && m.Time <= to));
            apps.AddRange(day.Apps.Where(a => a.Time >= from && a.Time <= to));
        }
        return new LogbookInput(from, to, now, pc, LogCsv.Read(from, to), minutes, apps);
    }

    static string Stamp => DateTime.Now.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

    async Task SavePdf(Button b)
    {
        b.IsEnabled = false;
        int d = days;
        var pc = CheckupShare.PcLine();   // read on the UI thread
        var id = CheckupReader.Identity();
        var (_, error) = await CheckupShare.SaveAsync($"Fusebox-logboek-{d}d-{Stamp}", ".pdf", "PDF",
            () => LogbookPdf.Build(Load(d, pc()), s => Scrubber.Scrub(s, id)));
        b.IsEnabled = true;
        if (error != null) await new ContentDialog { XamlRoot = XamlRoot, Title = L("Saving failed: %@", error), CloseButtonText = L("OK") }.ShowAsync();
    }

    async Task SaveCsv(bool minutes)
    {
        int d = days;
        var (_, error) = await CheckupShare.SaveAsync($"Fusebox-{(minutes ? "minuten" : "logboek")}-{d}d-{Stamp}", ".csv", "CSV", () =>
        {
            var (sep, dec) = LogCsv.Excel(CultureInfo.CurrentCulture);   // the Windows region, not the language of the app
            if (minutes) return LogCsv.ExcelBytes(LogAdvice.MinutesCsv(Load(d, "", minutesOnly: true).Minutes, sep, dec));
            var (from, to) = LogPeriods.Range(d, DateTime.Now);
            return LogCsv.ExcelBytes(LogCsv.Export(LogCsv.Read(from, to), sep));
        });
        if (error != null) await new ContentDialog { XamlRoot = XamlRoot, Title = L("Saving failed: %@", error), CloseButtonText = L("OK") }.ShowAsync();
    }
}
