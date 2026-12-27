using Fusebox.Core;
using Fusebox.Core.Logbook;
using Fusebox.Core.Processes;
using Fusebox.Core.Reports;

public class LogbookTests
{
    static readonly DateTime T0 = new(2026, 12, 20, 10, 0, 0);
    static LogMinute Min(int i, double cpu = 10, double ram = 50, double disk = 100, bool online = true) => new(T0.AddMinutes(i), cpu, ram, disk, online);
    static LogProgram App(string n, double cpu = 1, long ram = 100_000_000) => new(n, AppKind.App, cpu, ram);

    [Fact]
    public void Programs_opening_and_closing_are_logged_after_the_first_minute()
    {
        var w = new LogWatch();
        Assert.Empty(w.Minute(Min(0), [App("Edge")]));
        var e = w.Minute(Min(1), [App("Edge"), App("PowerPoint")]);
        Assert.Single(e);
        Assert.Equal((LogKinds.ProgramStart, "PowerPoint"), (e[0].Kind, e[0].Program));
        e = w.Minute(Min(2), [App("PowerPoint")]);
        Assert.Equal((LogKinds.ProgramStop, "Edge"), (e[0].Kind, e[0].Program));
        // Background programs come and go without a line
        Assert.Empty(w.Minute(Min(3), [App("PowerPoint"), new("Updater", AppKind.Background, 0, 0)]));
    }

    [Fact]
    public void Busy_needs_three_minutes_and_ends_after_two_calm_ones()
    {
        var w = new LogWatch();
        var apps = new[] { App("node", cpu: 80) };
        Assert.Empty(w.Minute(Min(0, cpu: 95), apps));
        Assert.Empty(w.Minute(Min(1, cpu: 95), apps));
        var e = w.Minute(Min(2, cpu: 95), apps);
        Assert.Equal((LogKinds.Busy, "node", 1), (e[0].Kind, e[0].Program, e[0].Level));
        Assert.Empty(w.Minute(Min(3, cpu: 50), apps));
        e = w.Minute(Min(4, cpu: 50), apps);
        Assert.Equal(LogKinds.BusyEnd, e[0].Kind);
        Assert.Equal("4 min", e[0].Detail);
        // One peak alone writes nothing
        Assert.Empty(w.Minute(Min(5, cpu: 99), apps));
        Assert.Empty(w.Minute(Min(6, cpu: 10), apps));
    }

    [Fact]
    public void Network_disk_and_memory()
    {
        var w = new LogWatch();
        Assert.Empty(w.Minute(Min(0, online: false), []));
        Assert.Equal(LogKinds.Offline, w.Minute(Min(1, online: false), []).Single().Kind);
        var back = w.Minute(Min(3), []).Single();
        Assert.Equal((LogKinds.Online, "3 min"), (back.Kind, back.Detail));
        var low = w.Minute(Min(4, disk: 3), []).Single();
        Assert.Equal((LogKinds.DiskLow, 2), (low.Kind, low.Level));
        Assert.Empty(w.Minute(Min(5, disk: 3), []));   // once, not every minute
        w.Minute(Min(6, ram: 95), []);
        w.Minute(Min(7, ram: 95), []);
        Assert.Equal(LogKinds.MemoryFull, w.Minute(Min(8, ram: 95), []).Single().Kind);
        Assert.Equal(LogKinds.MemoryOk, w.Minute(Min(9, ram: 60), []).Single().Kind);
    }

    [Fact]
    public void A_program_that_keeps_growing()
    {
        var w = new LogWatch();
        const long Mb = 1024 * 1024;
        w.Minute(Min(0), [App("node", ram: 300 * Mb)]);
        Assert.Empty(w.Minute(Min(30), [App("node", ram: 700 * Mb)]));
        var e = w.Minute(Min(61), [App("node", ram: 1000 * Mb)]).Single();
        Assert.Equal((LogKinds.Grows, "node"), (e.Kind, e.Program));
        Assert.Empty(w.Minute(Min(62), [App("node", ram: 1010 * Mb)]));
    }

    [Fact]
    public void Csv_round_trip_and_export()
    {
        var lines = new List<LogEvent> { new(T0, 2, LogKinds.Crash, "node.exe", "module a,b"), new(T0.AddMinutes(1), 0, LogKinds.PcStart) };
        var parsed = LogCsv.Parse(LogCsv.Header + LogCsv.Lines(lines));
        Assert.Equal(2, parsed.Count);
        Assert.Equal(new LogEvent(T0, 2, LogKinds.Crash, "node.exe", "module a b"), parsed[0]);
        var csv = LogCsv.Export(parsed);
        Assert.StartsWith(LogCsv.ExportHeader, csv);
        Assert.Contains("probleem,program-crash", csv);
        Assert.Equal(3, csv.Trim().Split('\n').Length);
    }

    [Fact]
    public void Read_takes_the_period_from_the_day_files()
    {
        var dir = Path.Combine(Path.GetTempPath(), "fusebox-logbook-" + Guid.NewGuid().ToString("N"));
        try
        {
            CsvLog.Append(CsvLog.FileFor(T0, LogCsv.Prefix, dir), LogCsv.Header, LogCsv.Lines([new(T0, 0, LogKinds.PcStart), new(T0.AddHours(5), 1, LogKinds.Hang, "x")]));
            var got = LogCsv.Read(T0.AddHours(1), T0.AddHours(6), dir);
            Assert.Equal(LogKinds.Hang, got.Single().Kind);
        }
        finally { try { Directory.Delete(dir, true); } catch { } }
    }

    [Fact]
    public void Windows_events_are_mapped_from_their_xml()
    {
        const string crash = "<Event xmlns='http://schemas.microsoft.com/win/2004/08/events/event'><System><Provider Name='Application Error'/><EventID Qualifiers='0'>1000</EventID>"
            + "<TimeCreated SystemTime='2026-12-20T09:15:00.1234567Z'/></System><EventData><Data Name='AppName'>node.exe</Data><Data>20.1</Data><Data>0</Data>"
            + "<Data Name='ModuleName'>C:\\Windows\\System32\\ntdll.dll</Data></EventData></Event>";
        var e = WinEventMap.FromXml(crash)!;
        Assert.Equal((LogKinds.Crash, 2, "node.exe", "module ntdll.dll"), (e.Kind, e.Level, e.Program, e.Detail));
        Assert.Equal(new DateTime(2026, 12, 20, 9, 15, 0, DateTimeKind.Utc).ToLocalTime().Minute, e.Time.Minute);

        const string power = "<Event><System><Provider Name='Microsoft-Windows-Kernel-Power' Guid='{x}'/><EventID>41</EventID><TimeCreated SystemTime='2026-12-20T09:00:00Z'/></System></Event>";
        Assert.Equal(LogKinds.Unexpected, WinEventMap.FromXml(power)!.Kind);
        Assert.Null(WinEventMap.FromXml("<Event><System><Provider Name='Other'/><EventID>1000</EventID><TimeCreated SystemTime='2026-12-20T09:00:00Z'/></System></Event>"));
        Assert.Equal("app.exe", WinEventMap.FileName("\"C:\\Program Files\\x\\app.exe\""));
        Assert.Equal("wininit.exe", WinEventMap.FileName("C:\\Windows\\system32\\wininit.exe (MINI-PC)"));
        Assert.Equal("setup.exe", WinEventMap.FileName("C:\\Program Files (x86)\\Tool\\setup.exe (MINI-PC)"));
        Assert.Equal("setup (1).exe", WinEventMap.FileName("setup (1).exe"));
        Assert.Equal(2, WinEventMap.Queries(DateTime.UtcNow).Count);
    }

    [Fact]
    public void An_empty_first_measurement_is_no_starting_point()
    {
        var w = new LogWatch();
        Assert.Empty(w.Minute(Min(0), []));
        Assert.Empty(w.Minute(Min(1), [App("Edge"), App("PowerPoint")]));
        Assert.Empty(w.Minute(Min(2), []));   // not measured: nothing closed
        Assert.Equal((LogKinds.ProgramStop, "Edge"), (w.Minute(Min(3), [App("PowerPoint")]) is [var e] ? (e.Kind, e.Program) : default));
    }

    [Fact]
    public void Sleep_and_a_changed_clock_are_not_trouble_time()
    {
        var w = new LogWatch();
        for (int i = 0; i <= 10; i++) w.Minute(Min(i, online: false), []);
        Assert.Equal("15 min", w.Minute(Min(540), []).Single().Detail);   // 10 measured + at most 5 for the night
        for (int i = 541; i <= 544; i++) w.Minute(Min(i, online: false), []);
        Assert.Equal("3 min", w.Minute(Min(485), []).Single().Detail);    // the clock went back an hour
    }

    [Fact]
    public void Connection_comes_from_the_windows_level()
    {
        var c = new ConnectionLevel();
        bool Up() => true;
        Assert.True(c.Online(2, Up));    // a show network that never had internet
        Assert.False(c.Online(1, Up));   // no network, although a virtual adapter is up
        Assert.True(c.Online(3, Up));
        Assert.False(c.Online(2, Up));   // internet was there: the router lost it
        Assert.True(c.Online(4, Up));
        Assert.True(c.Online(null, Up));
        Assert.False(c.Online(0, () => false));
    }

    [Fact]
    public void One_power_loss_is_one_restart()
    {
        var dir = Path.Combine(Path.GetTempPath(), "fusebox-logbook-" + Guid.NewGuid().ToString("N"));
        try
        {
            var lines = new List<LogEvent> { new(T0, 2, LogKinds.Unexpected, "", "Kernel-Power 41"), new(T0.AddSeconds(20), 2, LogKinds.Unexpected, "", "EventLog 6008"),
                new(T0.AddSeconds(21), 0, LogKinds.PcStart), new(T0.AddHours(1), 2, LogKinds.Unexpected, "", "EventLog 6008") };
            CsvLog.Put(CsvLog.FileFor(T0, LogCsv.Prefix, dir), LogCsv.Header, LogCsv.Lines(lines), slow: false);
            var got = LogCsv.Read(T0, T0.AddHours(2), dir);
            Assert.Equal(3, got.Count);
            Assert.Equal("2", LogAdvice.Tiles(Input(got))[2].Value);
        }
        finally { try { Directory.Delete(dir, true); } catch { } }
    }

    [Fact]
    public void Log_lines_wait_while_the_file_is_locked()
    {
        var dir = Path.Combine(Path.GetTempPath(), "fusebox-logbook-" + Guid.NewGuid().ToString("N"));
        try
        {
            // A folder in the place of the file: can't be written, on any system
            var f = CsvLog.FileFor(T0, LogCsv.Prefix, dir);
            Directory.CreateDirectory(f);
            CsvLog.Put(f, LogCsv.Header, LogCsv.Line(new(T0, 2, LogKinds.Crash, "a.exe")), slow: false);
            Assert.Empty(LogCsv.Read(T0, T0.AddHours(1), dir));
            Directory.Delete(f);
            Assert.Equal("a.exe", LogCsv.Read(T0, T0.AddHours(1), dir).Single().Program);
        }
        finally { try { Directory.Delete(dir, true); } catch { } }
    }

    [Fact]
    public void Export_opens_in_excel_of_the_region()
    {
        Assert.Equal((';', ","), LogCsv.Excel(new System.Globalization.CultureInfo("nl-NL")));
        Assert.Equal((',', "."), LogCsv.Excel(new System.Globalization.CultureInfo("en-US")));
        var csv = LogCsv.Export([new(T0, 1, LogKinds.Grows, "a;b", "+1.0 GB → 2.0 GB")], ';');
        Assert.StartsWith("tijd;niveau;soort;wat;programma;detail\n", csv);
        Assert.Contains(";a b;+1.0 GB → 2.0 GB", csv);
        var minutes = LogAdvice.MinutesCsv(Input([]).Minutes.Take(1), ';', ",");
        Assert.Contains("10:00:00;20,0;4,00;50,0;12;0", minutes);
        Assert.Equal(new byte[] { 0xEF, 0xBB, 0xBF, (byte)'x' }, LogCsv.ExcelBytes("x"));
    }

    [Fact]
    public void Trouble_without_an_end_counts_the_measured_minutes()
    {
        // Input: measured from T0 for 120 minutes
        int Off(params LogEvent[] e) => LogAdvice.TotalMinutes(Input([.. e]), LogKinds.Offline, LogKinds.Online);
        Assert.Equal(5, Off(new(T0, 1, LogKinds.Offline), new(T0.AddMinutes(5), 0, LogKinds.Online, "", "5 min")));
        Assert.Equal(19, Off(new LogEvent(T0.AddMinutes(100), 1, LogKinds.Offline)));   // still out: until the last measured minute
        Assert.Equal(10 + 9, Off(new(T0, 1, LogKinds.Offline), new(T0.AddMinutes(10), 0, LogKinds.FuseboxStart), new(T0.AddMinutes(110), 1, LogKinds.Offline)));
    }

    [Fact]
    public void Day_file_names_do_not_follow_the_region()
    {
        var before = System.Globalization.CultureInfo.CurrentCulture;
        try
        {
            System.Globalization.CultureInfo.CurrentCulture = new("th-TH");   // Buddhist year
            Assert.Equal(T0.Date, CsvLog.DayOf(Path.GetFileName(CsvLog.FileFor(T0, LogCsv.Prefix, "x"))));
            Assert.Equal("20261220", Fusebox.Core.Install.AppsList.Values("e", "d", "1", 1, T0)["InstallDate"]);
        }
        finally { System.Globalization.CultureInfo.CurrentCulture = before; }
    }

    static LogbookInput Input(List<LogEvent> events)
    {
        var minutes = Enumerable.Range(0, 120).Select(i => new CsvLog.Minute(T0.AddMinutes(i), 20 + i % 30, 4, 1, double.NaN, 50, 256, 12, false, false, double.NaN, 30)).ToList();
        var apps = Enumerable.Range(0, 120).Select(i => new AppsLog.Row(T0.AddMinutes(i), "node", "achtergrond", 12, 0.5, 0, 0, 0)).ToList();
        return new LogbookInput(T0, T0.AddDays(1), T0.AddDays(1), "Intel N100 · 16 GB · Windows 11", events, minutes, apps);
    }

    [Fact]
    public void Advice_puts_the_most_serious_first()
    {
        var x = Input([
            new(T0, 1, LogKinds.Offline), new(T0.AddMinutes(5), 0, LogKinds.Online, "", "5 min"),
            new(T0.AddMinutes(9), 2, LogKinds.Crash, "node.exe"), new(T0.AddMinutes(19), 2, LogKinds.Crash, "node.exe"),
            new(T0.AddMinutes(30), 2, LogKinds.Unexpected),
        ]);
        var m = LogAdvice.Marks(x);
        Assert.Equal(3, m.Count);
        Assert.All(m.Take(2), v => Assert.Equal(2, v.Level));
        Assert.Contains("node.exe", m[0].Text + m[1].Text);
        Assert.Empty(LogAdvice.Marks(Input([])));
        Assert.Equal("node", LogAdvice.TopCpu(x).Single().Name);
        Assert.Equal(5, LogAdvice.MinutesOf("5 min"));
        Assert.Equal(6, LogAdvice.Tiles(x).Count);
        Assert.StartsWith(LogAdvice.MinutesHeader, LogAdvice.MinutesCsv(x.Minutes));
    }

    [Fact]
    public void The_pdf_is_built_in_the_stadslicht_look()
    {
        var events = Enumerable.Range(0, 120).Select(i => new LogEvent(T0.AddMinutes(i), i % 3, i % 2 == 0 ? LogKinds.ProgramStart : LogKinds.Hang, "app" + i)).ToList();
        var bytes = LogbookPdf.Build(Input(events), s => s, compress: false);
        var text = System.Text.Encoding.Latin1.GetString(bytes);
        Assert.StartsWith("%PDF", text);
        Assert.Contains("De Stad", text);
        Assert.Contains("0.98 0.95 0.89 rg", text);   // the crème page #FBF1E2
        Assert.NotNull(LogbookPdf.Build(Input([]), s => s));
        // The Fusebox reports keep their white page
        var plain = System.Text.Encoding.Latin1.GetString(new ReportPdf("t", "s", s => s, compress: false).Save("f", "", "t"));
        Assert.DoesNotContain("0.98 0.95 0.89 rg", plain);
    }
}
