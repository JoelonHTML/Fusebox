using Fusebox.Core.Network;
using Xunit;

namespace Fusebox.Tests;

/// <summary>Same made-up lines as the Mac's SpeedCurve.selfTest().</summary>
public class SpeedCurveTests
{
    [Fact]
    public void SlowUpload_HalfAMegabit_IsStillAResult()
    {
        // 4 connections, 64 KB per write: the app's count jumps, the adapter's doesn't
        var s = new List<SpeedSample> { new(0, 0, 0) };
        for (int i = 1; i <= 80; i++) { long sent = i * 6250; s.Add(new(i / 10.0, 262_144 + sent / 65_536 * 65_536, (long)(sent / 0.95))); }
        Assert.InRange(SpeedCurve.Result(s, true, 0.95, 0, [])!.Mbit, 0.35, 0.7);
    }

    static List<SpeedSample> Line(double secs, Func<double, double> app, Func<double, double> nic)
    {
        double a = 0, n = 0;
        var o = new List<SpeedSample> { new(0, 0, 0) };
        for (int i = 1; i <= (int)(secs * 10); i++) { double t = i / 10.0; a += app(t) * 12_500; n += nic(t) * 12_500; o.Add(new(t, (long)a, (long)n)); }
        return o;
    }

    [Fact]
    public void Download_SkipsTheRampUp()
    {
        static double Ramp(double t) => t <= 1 ? 20 : 100;
        var s = Line(6, Ramp, t => Ramp(t) / 0.95);
        Assert.Equal(1, SpeedCurve.RampEnd(s));
        Assert.True(SpeedCurve.IsFlat(s, 0.02));
        Assert.Equal(0.95, SpeedCurve.Payload(s), 3);
        var d = SpeedCurve.Result(s, false, SpeedCurve.Payload(s), 0, [20, 40, 30])!;
        Assert.Equal(100, d.Mbit, 0.1); Assert.True(d.Variation < 0.01); Assert.Equal(30, d.Busy); Assert.True(d.Other < 0.1);
    }

    [Fact]
    public void Upload_CountsWhatTheAdapterSends()
    {
        var jumpy = SpeedCurve.Result(Line(6, t => (int)(t * 10) % 10 < 5 ? 150 : 50, _ => 100 / 0.95), true, 0.95, 0, [])!;
        Assert.Equal(100, jumpy.Mbit, 1.0); Assert.True(jumpy.Peak < 102); Assert.Null(jumpy.Busy);
        // An adapter that doesn't count, or lots of other traffic: then the app's count
        Assert.Equal(100, SpeedCurve.Result(Line(6, _ => 100, _ => 0), true, 0.95, 0, [])!.Mbit, 0.1);
        Assert.Equal(100, SpeedCurve.Result(Line(6, _ => 100, _ => 300), true, 0.95, 0, [])!.Mbit, 0.1);
    }

    [Fact]
    public void OneHiccup_KeepsMeasuring_AndDoesNotDecideTheResult()
    {
        var s = Line(6, t => t is >= 3 and <= 3.5 ? 10 : 100, _ => 0);
        Assert.False(SpeedCurve.IsFlat(s, 0.03));
        Assert.Equal(100, SpeedCurve.Result(s, false, 0.95, 0, [])!.Mbit, 0.5);
    }

    [Fact]
    public void Stalled_OrEmpty_IsNoResult()
    {
        Assert.Null(SpeedCurve.Result(Line(6, t => t < 2 ? 50 : 0, t => t < 2 ? 50 : 0), true, 0.95, 0, []));
        Assert.Null(SpeedCurve.Result([new(0, 0, null)], false, 0.95, 0, []));
        Assert.False(SpeedCurve.IsFlat([], 1));
        Assert.Equal(0.955, SpeedCurve.Payload([]));
    }

    [Fact]
    public void PortLimit_OnlyOnASteadyLineAtExactlyThatSpeed()
    {
        var e = new SpeedEntry(DateTime.UtcNow, 93.4, 40, null, Variation: 0.01);
        Assert.Contains("100 Mbit/s", SpeedMath.PortLimit(e));
        Assert.Contains("gigabit", SpeedMath.PortLimit(e with { Down = 941 }));
        Assert.Null(SpeedMath.PortLimit(e with { Variation = 0.2 })); Assert.Null(SpeedMath.PortLimit(e with { Down = 250 })); Assert.Null(SpeedMath.PortLimit(e with { Variation = null }));
    }
}
