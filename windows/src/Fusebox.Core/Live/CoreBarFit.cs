namespace Fusebox.Core.Live;

/// <summary>How wide the per-core bars in a card header can be, so they never push the CPU value off the card.</summary>
public static class CoreBarFit
{
    /// <summary>Extra space between efficiency and performance cores.</summary>
    public const double SplitGap = 4;
    static readonly (double Bar, double Spacing)[] sizes = [(6, 2), (4, 2), (3, 1), (2, 1)];

    public static double Width(int threads, double bar, double spacing, bool split) =>
        threads <= 0 ? 0 : threads * bar + (threads - 1) * spacing + (split ? SplitGap : 0);

    /// <summary>The widest bars (at most <paramref name="max"/>) that fit in <paramref name="room"/>; null = leave them out (the detail screen has them).</summary>
    public static (double Bar, double Spacing)? Pick(double room, int threads, bool split, double max)
    {
        foreach (var (bar, spacing) in sizes)
            if (bar <= max && Width(threads, bar, spacing, split) <= room) return (bar, spacing);
        return null;
    }
}
