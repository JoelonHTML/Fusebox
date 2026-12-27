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

    /// <summary>The highest refresh rate a monitor offers at this size, 0 when the size is not in the list.</summary>
    public static int Top(IEnumerable<RefreshMode> modes, int width, int height) =>
        modes.Where(m => !m.Interlaced && m.Width == width && m.Height == height).Select(m => m.Hz).DefaultIfEmpty(0).Max();

    /// <summary>
    /// The monitor's own resolution from its preferred mode, turned with the screen. (0, 0) = unknown: nothing reported, or less than it shows now
    /// (some TVs prefer 1080p). Never the largest mode in the list: TVs also take 4096 × 2160 and graphics drivers add sizes above the panel.
    /// </summary>
    public static (int W, int H) Native(int preferredW, int preferredH, int width, int height)
    {
        if (preferredW <= 0 || preferredH <= 0 || (long)preferredW * preferredH < (long)width * height) return (0, 0);
        return preferredW > preferredH == width > height ? (preferredW, preferredH) : (preferredH, preferredW);
    }

    /// <summary>
    /// A monitor that loses its picture on the higher rate (weak cable) goes away and comes back: don't try again within half a minute,
    /// or it would keep switching.
    /// </summary>
    public static bool TooSoon(DateTime? lastSet, DateTime now) => lastSet is { } t && now - t < TimeSpan.FromSeconds(30);
}
