namespace Fusebox.Core.Docked;

/// <summary>One mode a monitor offers: size, colour depth, refresh rate (Windows says 59 for 59.94) and whether it is interlaced.</summary>
public readonly record struct RefreshMode(int Width, int Height, int Bits, int Hz, bool Interlaced = false);

/// <summary>"Always the highest refresh rate" (Mac Verversing.swift): which rate to switch to, and when a monitor counts as new.</summary>
public static class RefreshMath
{
    /// <summary>The highest refresh rate at the size and depth the monitor has now, or null when it already runs at it (59/60 and 143/144 count as the same).</summary>
    public static int? Pick(IEnumerable<RefreshMode> modes, RefreshMode now)
    {
        int best = now.Hz + 1;
        foreach (var m in modes)
            if (!m.Interlaced && m.Width == now.Width && m.Height == now.Height && m.Bits == now.Bits && m.Hz > best) best = m.Hz;
        return best > now.Hz + 1 ? best : null;
    }

    /// <summary>
    /// A monitor that loses its picture on the higher rate (weak cable) goes away and comes back: don't try again within half a minute,
    /// or it would keep switching.
    /// </summary>
    public static bool TooSoon(DateTime? lastSet, DateTime now) => lastSet is { } t && now - t < TimeSpan.FromSeconds(30);
}
