namespace Fusebox.Core.Live;

/// <summary>
/// Down/up bytes per second out of the adapters' running totals. Compared per adapter, not as one sum: an adapter that comes back
/// (Wi-Fi after sleep, a cable plugged in) still has its total since boot, which would look like gigabytes in one tick.
/// Per tick: <see cref="Add"/> every adapter that is up, then <see cref="Finish"/>. Not thread-safe.
/// </summary>
public sealed class NetRates
{
    const double MinLimit = 1.25e9;   // bytes/s: more than 10 Gbit/s (or the adapter's own link speed) is a restarted counter, not traffic (as on the Mac)
    Dictionary<ulong, (ulong In, ulong Out, double Limit)> prev = [], cur = [];
    long prevMs = -1;

    /// <param name="linkBits">The adapter's link speed in bit/s; 0 or ulong.MaxValue = unknown.</param>
    public void Add(ulong adapter, ulong inBytes, ulong outBytes, ulong linkBits = 0) =>
        cur[adapter] = (inBytes, outBytes, linkBits == ulong.MaxValue ? MinLimit : Math.Max(MinLimit, linkBits / 8.0));

    /// <summary>Rates since the previous reading; NaN on the very first one, 0 when nothing is up.</summary>
    public (double In, double Out) Finish(long nowMs)
    {
        double sec = (nowMs - prevMs) / 1000.0, down = 0, up = 0;
        bool first = prevMs < 0 || sec <= 0;
        if (!first)
            foreach (var (id, c) in cur)
            {
                if (!prev.TryGetValue(id, out var p) || c.In < p.In || c.Out < p.Out) continue;   // new, back again or counted from 0
                double i = (c.In - p.In) / sec, o = (c.Out - p.Out) / sec;
                if (i <= c.Limit) down += i;
                if (o <= c.Limit) up += o;
            }
        prevMs = nowMs;
        (prev, cur) = (cur, prev);   // only adapters that are up now are remembered
        cur.Clear();
        return first ? (double.NaN, double.NaN) : (down, up);
    }
}
