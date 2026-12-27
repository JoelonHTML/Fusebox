namespace Fusebox.Core.Live;

/// <summary>
/// GPU % like Task Manager out of the "\GPU Engine(*)" instances (one per process and engine): sum over processes per adapter and engine
/// type; a type shows its busiest adapter, so two graphics chips are never added together. The engines are remembered between ticks, so
/// the thousands of instance names cost no strings. Not thread-safe.
/// </summary>
public sealed class GpuTotals
{
    sealed class Engine { public string Adapter = "", Type = ""; public double Sum; public bool Seen; }

    readonly Dictionary<string, Engine> engines = new(StringComparer.Ordinal);
    readonly Dictionary<string, Engine>.AlternateLookup<ReadOnlySpan<char>> bySpan;

    public GpuTotals() => bySpan = engines.GetAlternateLookup<ReadOnlySpan<char>>();

    /// <summary>"pid_1234_luid_0x…_0x…_phys_0_eng_0_engtype_3D"; names without an engine type are skipped.</summary>
    public void Add(ReadOnlySpan<char> instance, double value)
    {
        int type = instance.LastIndexOf("engtype_", StringComparison.Ordinal);
        if (type < 0) return;
        int luid = instance.IndexOf("luid_", StringComparison.Ordinal);
        var key = instance[(luid >= 0 && luid < type ? luid : type)..];
        if (!bySpan.TryGetValue(key, out var e))
            bySpan[key] = e = new Engine { Adapter = Adapter(instance).ToString(), Type = instance[(type + 8)..].ToString() };
        e.Sum += value;
        e.Seen = true;
    }

    /// <summary>The graphics chip in an instance name ("luid_0x…_0x…_phys_0"), empty when it has none.</summary>
    public static ReadOnlySpan<char> Adapter(ReadOnlySpan<char> instance)
    {
        int from = instance.IndexOf("luid_", StringComparison.OrdinalIgnoreCase), to = instance.IndexOf("_eng_", StringComparison.OrdinalIgnoreCase);
        return from >= 0 && to > from ? instance[from..to] : default;
    }

    /// <summary>Per engine type the busiest adapter (0–100), busiest type first; idle types stay in at 0. Starts the next reading.</summary>
    public (string Engine, double Percent)[] Take()
    {
        foreach (var (key, e) in engines) if (!e.Seen) engines.Remove(key);   // that engine is gone (allowed while enumerating)
        var result = engines.Values.GroupBy(e => (e.Adapter, e.Type)).Select(g => (g.Key.Type, Sum: g.Sum(e => e.Sum)))
            .GroupBy(a => a.Type).Select(g => (g.Key, Math.Min(g.Max(a => a.Sum), 100))).OrderByDescending(e => e.Item2).ToArray();
        foreach (var e in engines.Values) { e.Sum = 0; e.Seen = false; }
        return result;
    }
}
