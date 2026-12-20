using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Fusebox.App;

/// <summary>
/// Once per new logo: Windows keeps old icons in its icon cache (taskbar, Start menu, shortcuts, notifications), so after the update that
/// brought the three-bars logo it would still show the fuse. Tell the shell that icons changed and let ie4uinit rebuild the user's icon
/// cache. Runs off the UI thread, at most once per <see cref="Mark"/>; nothing is deleted.
/// </summary>
public static partial class IconRefresh
{
    const string Mark = "bars-1";

    public static void Run()
    {
        if (Prefs.Str("iconMark") == Mark) return;
        Prefs.Set("iconMark", Mark);
        Task.Run(() =>
        {
            try { SHChangeNotify(0x08000000 /* SHCNE_ASSOCCHANGED */, 0x1000 /* SHCNF_FLUSH */, 0, 0); } catch { }
            try
            {
                using var p = Process.Start(new ProcessStartInfo("ie4uinit.exe", "-show") { CreateNoWindow = true, UseShellExecute = false });
                p?.WaitForExit(15000);
            }
            catch { }
        });
    }

    [LibraryImport("shell32.dll")]
    private static partial void SHChangeNotify(int eventId, uint flags, nint item1, nint item2);
}
