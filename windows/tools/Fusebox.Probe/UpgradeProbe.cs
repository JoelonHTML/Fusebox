using System.Diagnostics;

public static class UpgradeProbe
{
    /// <summary>Commit message with [upgrade-test]: runs tools/upgrade-icon-test.ps1 (old logo → this code, shots in windows/shots). It takes some minutes.</summary>
    public static void Run()
    {
        try
        {
            using var git = Process.Start(new ProcessStartInfo("git", "log -1 --format=%B") { RedirectStandardOutput = true, UseShellExecute = false })!;
            var message = git.StandardOutput.ReadToEnd();
            git.WaitForExit();
            if (Environment.GetEnvironmentVariable("GITHUB_ACTIONS") != "true" || !message.Contains("-test]")) return;
            var script = message.Contains("[taskbar-test]") ? "taskbar-icon-test" : "upgrade-icon-test";
            using var p = Process.Start(new ProcessStartInfo("pwsh", $"-NoProfile -File tools/{script}.ps1") { UseShellExecute = false, RedirectStandardOutput = true })!;
            p.StandardOutput.ReadToEnd();   // stdout of the probe is JSON
            p.WaitForExit();
        }
        catch (Exception e) { Console.Error.WriteLine("upgrade test: " + e.Message); }
    }
}
