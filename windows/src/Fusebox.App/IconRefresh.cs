using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Fusebox.App;

/// <summary>
/// Once per new logo: Windows keeps icons in its icon cache per file path, so after an update the taskbar, Start menu and pinned shortcuts
/// kept the fuse. The icon now has its own file name per design (Assets\FuseboxBars.ico, like the Mac's FuseboxBars.icns), and this points
/// the Start menu shortcut and a pinned taskbar shortcut at it (only shortcuts to this Fusebox.exe), tells the shell that icons changed and
/// lets ie4uinit rebuild the user's icon cache. Runs off the UI thread, at most once per <see cref="Mark"/>; nothing is deleted.
/// </summary>
public static partial class IconRefresh
{
    const string Mark = "bars-2";

    public static void Run()
    {
        if (Prefs.Str("iconMark") == Mark) return;
        Prefs.Set("iconMark", Mark);
        Task.Run(() =>
        {
            var exe = Environment.ProcessPath;
            var icon = Path.Combine(AppContext.BaseDirectory, "Assets", "FuseboxBars.ico");
            if (exe != null && File.Exists(icon))
            {
                var dir = Path.GetDirectoryName(exe)!;
                foreach (var lnk in new[]
                {
                    Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), "Fusebox.lnk"),
                    Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Microsoft", "Internet Explorer", "Quick Launch", "User Pinned", "TaskBar", "Fusebox.lnk"),
                    Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), "Fusebox.lnk"),
                })
                {
                    // Only a shortcut that starts this copy (a pinned copy elsewhere keeps its own target)
                    try { if (File.Exists(lnk) && PointsTo(lnk, exe)) SettingsNative.CreateShortcut(lnk, exe, dir, icon); } catch { }
                }
            }
            try { SHChangeNotify(0x08000000 /* SHCNE_ASSOCCHANGED */, 0x1000 /* SHCNF_FLUSH */, 0, 0); } catch { }
            try
            {
                using var p = Process.Start(new ProcessStartInfo("ie4uinit.exe", "-show") { CreateNoWindow = true, UseShellExecute = false });
                p?.WaitForExit(15000);
            }
            catch { }
        });
    }

    /// <summary>Whether a .lnk file mentions <paramref name="exe"/> (the target is stored as a UTF-16 or ANSI path inside it).</summary>
    static bool PointsTo(string lnk, string exe)
    {
        var bytes = File.ReadAllBytes(lnk);
        var path = exe.ToLowerInvariant();
        return System.Text.Encoding.Unicode.GetString(bytes).ToLowerInvariant().Contains(path)
            || (bytes.Length > 1 && System.Text.Encoding.Unicode.GetString(bytes, 1, bytes.Length - 1).ToLowerInvariant().Contains(path))   // UTF-16 at an odd offset
            || System.Text.Encoding.Latin1.GetString(bytes).ToLowerInvariant().Contains(path);
    }

    [LibraryImport("shell32.dll")]
    private static partial void SHChangeNotify(int eventId, uint flags, nint item1, nint item2);
}
