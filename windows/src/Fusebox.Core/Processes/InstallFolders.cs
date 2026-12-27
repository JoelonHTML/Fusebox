namespace Fusebox.Core.Processes;

/// <summary>Which folder belongs to an app (for "Size on disk"). Windows paths, pure text.</summary>
public static class InstallFolders
{
    /// <summary>The first folder under one of <paramref name="programRoots"/> (most specific root first), else the exe's own folder.
    /// Null inside Windows, in a drive root and directly in a folder that isn't the app's (a program root, or one of <paramref name="shared"/>: Downloads, Desktop…).</summary>
    public static string? Of(string exe, string windows, IReadOnlyList<string> programRoots, IEnumerable<string> shared)
    {
        int slash = exe.LastIndexOf('\\');
        if (slash <= 2) return null;   // no folder, or directly in "C:\"
        string dir = exe[..slash];
        if (windows.Length > 0 && dir.StartsWith(windows, StringComparison.OrdinalIgnoreCase)) return null;
        foreach (var r in programRoots)
        {
            var root = r.TrimEnd('\\');
            if (root.Length == 0 || !dir.StartsWith(root + "\\", StringComparison.OrdinalIgnoreCase)) continue;
            return root + "\\" + dir[(root.Length + 1)..].Split('\\')[0];
        }
        return programRoots.Concat(shared).Any(s => s.Length > 0 && s.TrimEnd('\\').Equals(dir, StringComparison.OrdinalIgnoreCase)) ? null : dir;
    }
}
