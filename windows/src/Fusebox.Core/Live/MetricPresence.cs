namespace Fusebox.Core.Live;

/// <summary>
/// Which metrics exist on this PC. CPU, GPU and I/O are differences between two samples, so the very first sample has no value for them
/// yet: that says nothing. Once seen, one failed reading never takes a card away (only the battery can really leave).
/// </summary>
public sealed class MetricPresence
{
    readonly HashSet<Metric> seen = [];
    bool settled;

    /// <param name="samples">How many samples there are in memory.</param>
    public bool Shows(Metric m, LiveSample? s, int samples)
    {
        if (s == null || m == Metric.Net) return true;
        if (samples >= 2) settled = true;
        if (!double.IsNaN(Metrics.Value(m, s))) { if (m != Metric.Battery) seen.Add(m); return true; }
        return seen.Contains(m) || (!settled && m is Metric.Cpu or Metric.Gpu or Metric.Io);
    }
}
