using Fusebox.Core.Checkup;
using Microsoft.Win32;

namespace Fusebox.App;

/// <summary>
/// HKCU\...\Run value "Fusebox" = "exe" --background (no admin needed). Task Manager and Windows Settings switch an app off in
/// StartupApproved\Run and leave the Run value, so both count. That switch is only cleared when the user turns this on here.
/// </summary>
public static class StartAtLogin
{
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const string ApprovedKey = @"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";

    public static bool Enabled
    {
        get
        {
            try
            {
                using var k = Registry.CurrentUser.OpenSubKey(RunKey);
                if (k?.GetValue("Fusebox") == null) return false;
                using var a = Registry.CurrentUser.OpenSubKey(ApprovedKey);
                return CheckupParsers.StartupEnabled(a?.GetValue("Fusebox") as byte[]);
            }
            catch { return false; }
        }
    }

    public static void Set(bool on)
    {
        try
        {
            using var k = Registry.CurrentUser.CreateSubKey(RunKey);
            if (on) k.SetValue("Fusebox", $"\"{Environment.ProcessPath}\" --background");
            else k.DeleteValue("Fusebox", false);
            if (on) ClearApproved();
        }
        catch { }
    }

    /// <summary>Forgets that Windows switched it off (turned on again here, or uninstalled).</summary>
    public static void ClearApproved()
    {
        try { using var a = Registry.CurrentUser.OpenSubKey(ApprovedKey, writable: true); a?.DeleteValue("Fusebox", false); } catch { }
    }
}
