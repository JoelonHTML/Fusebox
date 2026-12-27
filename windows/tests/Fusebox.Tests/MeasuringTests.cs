using System.Globalization;
using Fusebox.Core;
using Fusebox.Core.Alerts;
using Fusebox.Core.Live;
using Fusebox.Core.Processes;

public class MeasuringTests
{
    static readonly DateTime T0 = new(2026, 1, 5, 10, 0, 0);

    [Fact]
    public void AdapterThatComesBackIsNoTraffic()
    {
        var n = new NetRates();
        n.Add(1, 5_000_000_000, 100);
        Assert.True(double.IsNaN(n.Finish(1000).In));                 // first reading
        n.Add(1, 5_000_002_000, 300);
        Assert.Equal((1000, 100), n.Finish(3000));
        Assert.Equal((0, 0), n.Finish(5000));                         // Wi-Fi down
        n.Add(1, 5_000_004_000, 300); n.Add(2, 9_000_000_000, 0);     // back, and a second adapter
        Assert.Equal((0, 0), n.Finish(7000));
        n.Add(1, 10, 700); n.Add(2, 9_000_004_000, 0);                // adapter 1 counts from 0 again
        Assert.Equal((2000, 0), n.Finish(9000));
        n.Add(1, 100_000_000_010, 700); n.Add(2, 9_000_004_000, 200);   // 50 GB/s: not traffic
        Assert.Equal((0, 100), n.Finish(11000));
    }

    [Fact]
    public void FastAdapterMayGoAboveTenGigabit()
    {
        var n = new NetRates();
        n.Add(1, 0, 0, 40_000_000_000); n.Finish(0);
        n.Add(1, 3_000_000_000, 0, 40_000_000_000);
        Assert.Equal(3e9, n.Finish(1000).In);
    }

    [Fact]
    public void PingClockPacesAndForgets()
    {
        var p = new PingClock();
        var s = new LiveSample();
        Assert.Equal(0, p.Start("", 10, 0));
        p.Apply(s); Assert.True(s.PingPending);                       // off
        int a = p.Start("1.1.1.1", 10, 2000);
        Assert.NotEqual(0, a);
        Assert.Equal(0, p.Start("1.1.1.1", 10, 14_000));              // still running: never two at once
        p.Apply(s); Assert.True(s.PingPending);
        p.Done(a, 18);
        p.Apply(s); Assert.Equal((18.0, false), (s.PingMs, s.PingPending));
        int b = p.Start("1.1.1.1", 10, 16_000);
        Assert.NotEqual(0, b);
        p.Done(b, null);
        p.Apply(s); Assert.True(double.IsNaN(s.PingMs) && !s.PingPending);   // no answer
        Assert.Equal(0, p.Start("1.1.1.1", 10, 24_000));
        int c = p.Start("1.1.1.1", 10, 25_600);                       // 9.6 s later: half a second of margin
        Assert.NotEqual(0, c);
        Assert.Equal(0, p.Start("nas.local", 10, 26_000));            // other host while one is running
        p.Done(c, 5);
        p.Apply(s); Assert.True(s.PingPending);                       // the old host's answer doesn't count
        int d = p.Start("nas.local", 10, 28_000);
        Assert.NotEqual(0, d);
        p.Done(d, 2);
        int e = p.Start("nas.local", 60, 28_000 + 3_600_000);         // slept an hour
        Assert.NotEqual(0, e);
        p.Apply(s); Assert.True(s.PingPending);
        p.Done(e, 3);
        Assert.Equal(0, p.Start("", 10, 28_000 + 3_602_000));         // switched off
        p.Apply(s); Assert.True(s.PingPending);
        Assert.Equal((60, 10, 30), (PingClock.EverySeconds(true, true), PingClock.EverySeconds(false, true), PingClock.EverySeconds(false, false)));
    }

    [Fact]
    public void FirstTryAfterWakingMayFail()
    {
        var p = new PingClock();
        var s = new LiveSample();
        p.Done(p.Start("1.1.1.1", 60, 0), null);                      // Wi-Fi isn't back yet
        p.Apply(s); Assert.True(s.PingPending);
        Assert.Equal(0, p.Start("1.1.1.1", 60, 5_000));
        p.Done(p.Start("1.1.1.1", 60, 10_000), null);                 // again after 10 s, also in Low impact: now it is an outage
        p.Apply(s); Assert.True(double.IsNaN(s.PingMs) && !s.PingPending);
        Assert.Equal(0, p.Start("1.1.1.1", 60, 20_000));              // from here on the normal pace
    }

    [Fact]
    public void NothingMeasuredIsNotOffline()
    {
        Assert.Null(AlertKinds.Check("net", [new LiveSample { PingPending = true }], null, null, 300, 3, true));
        Assert.NotNull(AlertKinds.Check("net", [new LiveSample { PingPending = true }, new LiveSample()], null, null, 300, 3, true));
        var o = new LiveOptions(new HashSet<string>(), NetPing: true);
        Assert.Equal("", LiveCards.Card(Metric.Net, new() { PingPending = true }, o).Side);
        var none = LiveCards.Card(Metric.Net, new(), o);
        Assert.Equal(("– ms", 2), (none.Side, none.SideLevel));
    }

    [Fact]
    public void OfflineOnlyFromTheFirstAnswerOn()
    {
        string Row(int min, string ping) => $"2026-01-05 10:{min:00}:00,5.0,50.0,8.0,1,0.0,,,0,0,{ping},400.0,,900.0,0,0,0.00,,\n";
        Assert.DoesNotContain(CsvLog.ReadMinutes(CsvLog.Header + Row(0, "") + Row(1, "")), m => m.Offline);   // never answered: check off or older Fusebox
        var m = CsvLog.ReadMinutes(CsvLog.Header + Row(0, "") + Row(1, "12.0") + Row(2, "") + Row(3, "-") + Row(4, "14.0"));
        Assert.Equal([false, false, true, false, false], m.Select(x => x.Offline));
        var line = CsvLog.Line(new LiveSample { Time = T0, PingPending = true });
        Assert.Equal("-", line.Split(',')[10]);
        Assert.True(double.IsNaN(CsvLog.ReadSamples(CsvLog.Header + line.Replace(",0.0,0.0,0.0,", ",5.0,0.0,0.0,"))[0].PingMs));
    }

    [Theory]
    [InlineData("fa-IR"), InlineData("th-TH"), InlineData("ar-SA")]
    public void LogNamesAreGregorianInEveryRegion(string region)
    {
        var old = CultureInfo.CurrentCulture;
        var dir = Directory.CreateTempSubdirectory("fusebox-region").FullName;
        try
        {
            CultureInfo.CurrentCulture = new CultureInfo(region);
            var file = CsvLog.FileFor(T0, "apps", dir);
            Assert.Equal("apps-2026-01-05.csv", Path.GetFileName(file));
            File.WriteAllText(file, "");
            Assert.Equal(0, CsvLog.Prune(30, T0, dir));
            Assert.True(File.Exists(file));
        }
        finally { CultureInfo.CurrentCulture = old; Directory.Delete(dir, true); }
    }

    [Theory]
    [InlineData(95)]
    [InlineData(5)]
    public void PeakEndsWhenThePcSleeps(double after)
    {
        var t = new PeakTracker(PeakKind.Cpu);
        for (int i = 0; i < 3; i++) t.Feed(T0.AddSeconds(2 * i), 92, 80);
        var (started, closed) = t.Feed(T0.AddHours(8), after, 80);
        Assert.Equal(6, closed!.Seconds);
        Assert.Equal(after >= 80, started);
        Assert.Null(t.Current);
    }

    [Fact]
    public void PeakEndsWhenTheClockIsSetBack_AndYesterdaysIsNotToday()
    {
        var t = new PeakTracker(PeakKind.Cpu);
        for (int i = 0; i < 3; i++) t.Feed(T0.AddSeconds(2 * i), 92, 80);
        Assert.Equal(6, t.Feed(T0.AddHours(-1), 92, 80).Closed!.Seconds);
        var w = new PeakWatch();
        int logged = 0; w.Closed += _ => logged++;
        for (int i = 0; i < 3; i++) w.Feed(new LiveSample { Time = T0.AddSeconds(2 * i), Cpu = 92 });
        w.Feed(new LiveSample { Time = T0.AddDays(1), Cpu = 5 });
        Assert.Equal(1, logged);
        Assert.Empty(w.Today);
    }

    [Fact]
    public void LastSecondsStayShortAfterTheClockIsSetBack()
    {
        var h = new SampleHistory();
        for (int i = 0; i < 1000; i++) h.Add(new LiveSample { Time = T0.AddSeconds(2 * i), Cpu = 90 });
        for (int i = 0; i < 5; i++) h.Add(new LiveSample { Time = T0.AddSeconds(1998 - 3600 + 2 * i), Cpu = 10 });
        Assert.Equal([10.0, 10, 10, 10, 10], Metrics.Values(h.Since(30, 2), Metric.Cpu));
    }

    [Fact]
    public void TwoGraphicsChipsAreNotAdded()
    {
        const string A = "luid_0x00000000_0x0000A1B2_phys_0", B = "luid_0x00000000_0x0000C3D4_phys_0";
        var g = new GpuTotals();
        for (int round = 0; round < 2; round++)   // the second reading starts from zero
        {
            g.Add($"pid_1_{A}_eng_0_engtype_3D", 25); g.Add($"pid_2_{A}_eng_0_engtype_3D", 15);
            g.Add($"pid_3_{B}_eng_0_engtype_3D", 45); g.Add($"pid_3_{B}_eng_1_engtype_Copy", 0);
            g.Add("no engine type", 99);
            Assert.Equal([("3D", 45.0), ("Copy", 0.0)], g.Take());
        }
        g.Add($"pid_1_{A}_eng_0_engtype_3D", 70); g.Add($"pid_1_{A}_eng_1_engtype_3D", 70);
        Assert.Equal([("3D", 100.0)], g.Take());   // engines of one chip do add up; the other chip is gone
        Assert.Equal(45, GpuInstance.PerPid([($"pid_5_{A}_eng_0_engtype_3D", 40), ($"pid_5_{B}_eng_0_engtype_3D", 45)])[5]);
    }

    [Fact]
    public void BatteryAlertNotWhilePluggedIn_AndStepChangeKeepsTheStreak()
    {
        var plugged = new LiveSample { Battery = 50, OnAc = true };
        Assert.Null(AlertKinds.Check("battery", [plugged], null, null, 50, 1, true));
        Assert.Equal(0, LiveCards.Card(Metric.Battery, new() { Battery = 5, OnAc = true }, new LiveOptions(new HashSet<string>())).Level);
        // 12 samples 5 s apart, just after going from Low impact to 2 s
        var last = Enumerable.Range(0, 12).Select(i => new LiveSample { Time = T0.AddSeconds(5 * i), Cpu = 95 }).ToList();
        Assert.Single(new AlertEngine().Evaluate(new(last, 2, true, true, 30, T0, null, null), [new("cpu", true, 90, 1)]));
    }

    [Fact]
    public void UnknownRatesAreADash()
    {
        Assert.Equal(["–", "–", "–", "–"], [Fmt.Bytes(double.NaN), Fmt.Rate(double.NaN), Fmt.Short(double.NaN), Fmt.Short(double.NaN, bits: true)]);
    }

    [Fact]
    public void LinesWaitUntilTheyCanBeWritten()
    {
        var dir = Directory.CreateTempSubdirectory("fusebox-put").FullName;
        try
        {
            var file = Path.Combine(dir, "apps-2026-01-05.csv");
            Directory.CreateDirectory(file);                    // something in the way: writing fails
            CsvLog.Put(file, "h\n", "a\n", slow: false);
            Directory.Delete(file);
            CsvLog.Put(file, "h\n", "b\n", slow: false);
            Assert.Equal("h\na\nb\n", File.ReadAllText(file));
            // In a OneDrive folder: at most one write per 10 minutes, but a reader gets everything
            CsvLog.Put(file, "h\n", "c\n", slow: true);
            CsvLog.Put(file, "h\n", "d\n", slow: true);
            Assert.DoesNotContain("d", File.ReadAllText(file));
            Assert.Equal("h\na\nb\nc\nd\n", Fusebox.Core.Checkup.DayLoader.ReadShared(file));
            CsvLog.Put(file, "h\n", "e\n", slow: true);
            CsvLog.DeleteAll(dir);
            CsvLog.WritePending();
            Assert.False(File.Exists(file));                    // deleted logs don't come back
        }
        finally { Directory.Delete(dir, true); }
        Assert.True(CsvLog.InFolder(@"C:\Users\x\OneDrive\Documents\Fusebox", [null, "", @"C:\Users\x\OneDrive"]));
        Assert.False(CsvLog.InFolder(@"C:\Users\x\OneDrive2\Fusebox", [@"C:\Users\x\OneDrive"]));
    }

    [Fact]
    public void SnapshotKeepsOnlyTheBiggestApps()
    {
        var apps = Enumerable.Range(0, 50).Select(i => new AppGroup { Name = $"P{i}", Cpu = i, Ram = 1000 - i, Gpu = i == 20 ? 90 : 0, Kind = i == 49 ? AppKind.Windows : AppKind.App }).ToList();
        var kept = PeakInfo.Biggest(apps);
        Assert.InRange(kept.Count, 7, 9);
        foreach (var k in new[] { PeakKind.Cpu, PeakKind.Gpu, PeakKind.Mem }) Assert.Equal(PeakInfo.Cause(k, apps), PeakInfo.Cause(k, kept));
    }
}
