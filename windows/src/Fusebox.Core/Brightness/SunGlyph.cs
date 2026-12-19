namespace Fusebox.Core.Brightness;

/// <summary>The sun for the brightness tray icon (Mac: SF Symbol "sun.max"): a disc with 8 rays, anti-aliased, ARGB pixels (not premultiplied).
/// White on a dark taskbar, near-black on a light one, like the other tray icon.</summary>
public static class SunGlyph
{
    public static uint[] Render(int size, bool lightTaskbar)
    {
        const int ss = 4;   // 4×4 samples per pixel
        uint rgb = lightTaskbar ? 0x1A1A1Au : 0xFFFFFFu;
        double c = size / 2.0, disc = size * 0.2, inner = size * 0.32, outer = size * 0.47, ray = Math.Max(1.0, size / 16.0) * 0.9;
        var px = new uint[size * size];
        for (int y = 0; y < size; y++)
            for (int x = 0; x < size; x++)
            {
                int hit = 0;
                for (int sy = 0; sy < ss; sy++)
                    for (int sx = 0; sx < ss; sx++)
                    {
                        double dx = x + (sx + 0.5) / ss - c, dy = y + (sy + 0.5) / ss - c, r = Math.Sqrt(dx * dx + dy * dy);
                        if (r <= disc) { hit++; continue; }
                        if (r < inner || r > outer) continue;
                        // distance to the nearest of the 8 rays (every 45°)
                        double a = Math.Atan2(dy, dx), k = Math.Round(a / (Math.PI / 4)) * (Math.PI / 4);
                        if (Math.Abs(r * Math.Sin(a - k)) <= ray) hit++;
                    }
                uint alpha = (uint)(hit * 255 / (ss * ss));
                px[y * size + x] = alpha << 24 | rgb;
            }
        return px;
    }
}
