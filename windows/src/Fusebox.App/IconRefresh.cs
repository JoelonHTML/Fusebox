using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Fusebox.App;

/// <summary>
/// Once per new logo: Windows keeps icons in its icon cache per file path, so after an update the taskbar, Start menu and pinned shortcuts
/// kept the fuse. The icon now has its own file name per design (Assets\FuseboxBars.ico, like the Mac's FuseboxBars.icns), and this points
/// the Start menu shortcut and a pinned taskbar shortcut at it (only shortcuts to this Fusebox.exe), tells the shell that icons changed and
/// lets ie4uinit rebuild the user's icon cache. The old icon files in our own folder are removed. Runs off the UI thread, once per <see cref="Mark"/>.
/// </summary>
public static partial class IconRefresh
{
    const string Mark = "bars-3";
    static bool running;

    /// <summary>Called by Updater.Confirm: the new version has proven it starts, so no rollback needs the old icon files any more.</summary>
    public static void Run()
    {
        if (running || Prefs.Str("iconMark") == Mark) return;
        running = true;
        Task.Run(() =>
        {
            var dir = AppContext.BaseDirectory;
            var exe = Environment.ProcessPath;
            var icon = Path.Combine(dir, "Assets", "FuseboxBars.ico");
            // The updater leaves files the new version doesn't have: the fuse must not stay behind in the folder
            if (File.Exists(icon))
                foreach (var old in new[] { "Fusebox.ico", "Fusebox-256.png" })
                    try { File.Delete(Path.Combine(dir, "Assets", old)); } catch { }
            if (exe != null && File.Exists(icon))
            {
                foreach (var lnk in Shortcuts())
                    try
                    {
                        if (!PointsTo(lnk, exe)) continue;   // only shortcuts that start this copy
                        SettingsNative.CreateShortcut(lnk, exe, Path.GetDirectoryName(exe)!, icon);
                        Updated(lnk);
                    }
                    catch { }
                Updated(exe);
            }
            try { SHChangeNotify(0x08000000 /* SHCNE_ASSOCCHANGED */, 0x1000 /* SHCNF_FLUSH */, 0, 0); } catch { }
            foreach (var arg in new[] { "-ClearIconCache", "-show" })
                try
                {
                    using var p = Process.Start(new ProcessStartInfo("ie4uinit.exe", arg) { CreateNoWindow = true, UseShellExecute = false });
                    p?.WaitForExit(15000);
                }
                catch { }
            Prefs.Set("iconMark", Mark);   // only now: stopped halfway = again at the next start
        });
    }

    /// <summary>Every shortcut where Fusebox can be: Start menu, desktop, and pinned to the taskbar or Start (any file name).</summary>
    static IEnumerable<string> Shortcuts()
    {
        var pinned = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Microsoft", "Internet Explorer", "Quick Launch");
        foreach (var (folder, deep) in new[]
        {
            (Environment.GetFolderPath(Environment.SpecialFolder.Programs), true),
            (Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), false),
            (pinned, true),
        })
        {
            string[] files = [];
            try { files = Directory.GetFiles(folder, "*.lnk", deep ? SearchOption.AllDirectories : SearchOption.TopDirectoryOnly); } catch { }
            foreach (var f in files) yield return f;
        }
    }

    static unsafe void Updated(string path)
    {
        fixed (char* p = path) SHChangeNotify(0x2000 /* SHCNE_UPDATEITEM */, 0x1005 /* SHCNF_PATHW | SHCNF_FLUSH */, (nint)p, 0);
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
