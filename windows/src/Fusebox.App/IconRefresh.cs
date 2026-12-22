using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Fusebox.App;

/// <summary>
/// Once per new logo: Windows keeps icons in its icon cache per file path, so after an update the taskbar, Start menu and pinned shortcuts
/// kept the fuse. The icon now has its own file name per design (Assets\FuseboxBars.ico, like the Mac's FuseboxBars.icns). This gives every
/// shortcut to a Fusebox.exe that icon (Start menu, desktop, pinned to the taskbar), tells Explorer about each one, removes the old icon files
/// from our own folder and lets ie4uinit rebuild the user's icon cache. Off the UI thread, once per <see cref="Mark"/>. Tested as a real
/// upgrade with Explorer running: tools/upgrade-icon-test.ps1.
/// </summary>
public static partial class IconRefresh
{
    const string Mark = "bars-3";
    static bool running;

    /// <summary>
    /// Before the first window, once per logo (a few seconds): a pinned taskbar button only takes its new icon while no Fusebox window is open.
    /// After an update the old version is gone at this point and the new one isn't on the taskbar yet.
    /// </summary>
    public static void BeforeUi()
    {
        try
        {
            if (Prefs.Str("iconMark") == Mark) return;
            if (Repoint() == 0) return;
            Flush();
            Thread.Sleep(1500);   // Explorer redraws the button
        }
        catch { }
    }

    /// <summary>The new icon in every Fusebox shortcut, and Explorer told about each one. How many there were.</summary>
    static int Repoint()
    {
        var icon = Path.Combine(AppContext.BaseDirectory, "Assets", "FuseboxBars.ico");
        if (!File.Exists(icon)) return 0;
        int n = 0;
        foreach (var lnk in Shortcuts())
            try { if (SettingsNative.SetShortcutIcon(lnk, icon)) { Updated(lnk); n++; } } catch { }
        return n;
    }

    /// <summary>Icons changed: Explorer and the user's icon cache.</summary>
    static void Flush()
    {
        try { SHChangeNotify(0x08000000 /* SHCNE_ASSOCCHANGED */, 0x1000 /* SHCNF_FLUSH */, 0, 0); } catch { }
        foreach (var arg in new[] { "-ClearIconCache", "-show" })
            try
            {
                using var p = Process.Start(new ProcessStartInfo("ie4uinit.exe", arg) { CreateNoWindow = true, UseShellExecute = false });
                p?.WaitForExit(5000);
            }
            catch { }
    }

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
            Repoint();
            if (exe != null) Updated(exe);
            Flush();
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

    [LibraryImport("shell32.dll")]
    private static partial void SHChangeNotify(int eventId, uint flags, nint item1, nint item2);
}
