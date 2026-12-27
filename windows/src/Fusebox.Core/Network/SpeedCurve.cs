namespace Fusebox.Core.Network;

/// <summary>One reading: seconds since the start, bytes according to the app and to the network adapter (null = adapter can't be read).</summary>
public readonly record struct SpeedSample(double T, long App, long? Nic);

/// <summary>Result of one direction. Other = Mbit/s something else on this PC used, Busy = delay while the line is full.</summary>
public sealed record SpeedDirection(double Mbit, double Peak, double? Variation, double Other, double? Busy);

/// <summary>Turns the readings into an honest number (same as the Mac's SpeedCurve): finds the ramp-up itself, only counts the flat part,
/// and for uploads counts what the adapter sends (what the app hands over first disappears into buffers and jumps up and down).</summary>
public static class SpeedCurve
{
    const double Step = 0.5;

    /// <summary>Mbit/s between two moments, on the nearest earlier readings.</summary>
    public static double? Rate(IReadOnlyList<SpeedSample> s, double from, double to, bool nic = false)
    {
        if (s.Count == 0) return null;
        SpeedSample a = s[0], b = s[0];
        foreach (var x in s)
        {
            if (x.T <= from + 0.001) a = x;
            if (x.T <= to + 0.001) b = x; else break;
        }
        if (b.T <= a.T) return null;
        long bytes;
        if (nic) { if (a.Nic is not { } x || b.Nic is not { } y) return null; bytes = y - x; } else bytes = b.App - a.App;
        return SpeedMath.Mbps(Math.Max(0, bytes), b.T - a.T);
    }

    /// <summary>Speed per half second.</summary>
    static List<double> Rates(IReadOnlyList<SpeedSample> s, double from = 0, bool nic = false)
    {
        var o = new List<double>();
        if (s.Count == 0) return o;
        for (double t = from; t <= s[^1].T - Step + 0.05; t += Step) if (Rate(s, t, t + Step, nic) is { } r) o.Add(r);
        return o;
    }

    /// <summary>End of the ramp-up: the first half second at 90 % of the median of the second half. At most half the test.</summary>
    public static double RampEnd(IReadOnlyList<SpeedSample> s, bool nic = false)
    {
        var r = Rates(s, 0, nic);
        if (r.Count <= 3 || SpeedMath.Median(r.TakeLast(r.Count / 2).ToList()) is not { } level) return 0;
        int i = r.FindIndex(x => x >= 0.9 * level);
        return i < 0 ? 0 : Math.Min(Math.Max(i, 1), r.Count / 2) * Step;
    }

    /// <summary>Mean of the middle half: one hiccup or peak doesn't decide the result.</summary>
    static double? Typical(List<double> v)
    {
        int cut = v.Count / 4;
        return SpeedMath.Mean(v.OrderBy(x => x).Skip(cut).Take(v.Count - 2 * cut).ToList());
    }

    /// <summary>Flat: the last two seconds differ less than <paramref name="within"/>, without a hiccup since the ramp-up.</summary>
    public static bool IsFlat(IReadOnlyList<SpeedSample> s, double within, bool nic = false)
    {
        if (s.Count == 0 || s[^1].T is var end && end < 2) return false;
        if (Rate(s, end - 2, end - 1, nic) is not { } a || Rate(s, end - 1, end, nic) is not { } b || Math.Max(a, b) <= 0) return false;
        return Math.Abs(a - b) / Math.Max(a, b) < within && (SpeedMath.Variation(Rates(s, RampEnd(s, nic), nic)) ?? 0) < 0.1;
    }

    /// <summary>Useful share of what the adapter counts (minus headers), measured during the download, where the app's count is exact.</summary>
    public static double Payload(IReadOnlyList<SpeedSample> s)
    {
        double from = RampEnd(s);
        if (s.Count == 0 || Rate(s, from, s[^1].T) is not { } app || Rate(s, from, s[^1].T, true) is not { } nic || nic <= 0) return 0.955;
        return app / nic is >= 0.9 and <= 1 ? app / nic : 0.955;
    }

    /// <summary>background = Mbit/s already on the line before the test (only reported: it may just have stopped). null = the connection stalled or nothing came.</summary>
    public static SpeedDirection? Result(IReadOnlyList<SpeedSample> s, bool upload, double payload, double background, IReadOnlyList<double> busy)
    {
        if (s.Count == 0) return null;
        double end = s[^1].T;
        if (Rate(s, RampEnd(s), end) is not { } first || first <= 0) return null;
        // The adapter counts everything on the line. If it doesn't match the app (other traffic, or an adapter that doesn't count), the app rules.
        bool useNic = upload && Rate(s, RampEnd(s), end, true) is { } n && n * payload / first is >= 0.75 and <= 1.2;
        double from = RampEnd(s, useNic), scale = useNic ? payload : 1;
        if (Rate(s, from, end, useNic) is not { } raw) return null;
        var steps = Rates(s, from, useNic).Select(x => x * scale).ToList();
        double mbit = Typical(steps) ?? raw * scale;
        // Stalled: the last two seconds carried less than a twentieth of what it was
        if (mbit <= 0.05 || Rate(s, Math.Max(from, end - 2), end) is not { } tail || tail <= first / 20) return null;
        var seconds = steps.Zip(steps.Skip(1), (a, b) => (a + b) / 2).ToList();
        double during = Rate(s, from, end, true) is { } all ? Math.Max(0, all * payload - first) : 0;
        // During an upload that difference is partly buffer: then only what was already running counts
        return new(mbit, Math.Max(mbit, seconds.Count > 0 ? seconds.Max() : mbit), SpeedMath.Variation(seconds), upload ? background : Math.Max(background, during), SpeedMath.Median(busy));
    }
}
