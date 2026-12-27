using System.Buffers.Binary;
using System.Text;

namespace Fusebox.Core.Processes;

/// <summary>Reads the target of a .lnk file without the shell (no Resolve, so no disk or network search): the LinkInfo block of [MS-SHLLINK].</summary>
public static class ShellLink
{
    /// <summary>The local path the shortcut starts, or null: no plain target (advertised MSI, shell folders, network), or a target with arguments
    /// (Update.exe --processStart x, chrome_proxy.exe --app-id=…), because there the exe isn't the app.</summary>
    public static string? Target(ReadOnlySpan<byte> b)
    {
        const uint HasIdList = 1, HasLinkInfo = 2, HasArguments = 0x20, ForceNoLinkInfo = 0x100;
        if (b.Length < 0x4C || U32(b, 0) != 0x4C) return null;
        uint flags = U32(b, 0x14);
        if ((flags & HasLinkInfo) == 0 || (flags & (HasArguments | ForceNoLinkInfo)) != 0) return null;
        int at = 0x4C;
        if ((flags & HasIdList) != 0)
        {
            if (b.Length < at + 2) return null;
            at += 2 + BinaryPrimitives.ReadUInt16LittleEndian(b[at..]);
        }
        if (b.Length < at + 0x1C) return null;
        uint size = U32(b, at);
        if (size < 0x1C || size > b.Length - at) return null;
        var info = b.Slice(at, (int)size);
        uint header = U32(info, 4);
        if ((U32(info, 8) & 1) == 0) return null;   // no VolumeIDAndLocalBasePath: a network target
        string path = header >= 0x24 && info.Length >= 0x24
            ? Wide(info, U32(info, 0x1C)) + Wide(info, U32(info, 0x20))
            : Ansi(info, U32(info, 0x10)) + Ansi(info, U32(info, 0x18));
        return path.Length == 0 ? null : path;
    }

    static uint U32(ReadOnlySpan<byte> b, int at) => BinaryPrimitives.ReadUInt32LittleEndian(b[at..]);

    // Without a Unicode path the name fits the system code page; a non-ASCII letter that comes out wrong just fails the caller's File.Exists.
    static string Ansi(ReadOnlySpan<byte> b, uint at)
    {
        if (at == 0 || at >= b.Length) return "";
        var s = b[(int)at..];
        int end = s.IndexOf((byte)0);
        return Encoding.Latin1.GetString(end < 0 ? s : s[..end]);
    }

    static string Wide(ReadOnlySpan<byte> b, uint at)
    {
        if (at == 0 || at >= b.Length) return "";
        var sb = new StringBuilder();
        for (int i = (int)at; i + 1 < b.Length; i += 2)
        {
            char c = (char)BinaryPrimitives.ReadUInt16LittleEndian(b[i..]);
            if (c == 0) break;
            sb.Append(c);
        }
        return sb.ToString();
    }
}

/// <summary>Joins Start Menu shortcuts and the Uninstall registry list into one list of installed apps.</summary>
public static class InstalledList
{
    /// <summary>A shortcut keeps its own target; without one it borrows the exe of a registry entry with exactly the same name. Registry entries
    /// that a shortcut already covers (same exe or a name that contains the other) are left out. One entry per name and per exe.</summary>
    public static List<InstalledApp> Merge(IEnumerable<InstalledApp> shortcuts, IReadOnlyList<InstalledApp> registry)
    {
        const StringComparison Same = StringComparison.CurrentCultureIgnoreCase;
        var result = new List<InstalledApp>();
        foreach (var s in shortcuts)
        {
            if (s.Name.Equals("File Explorer", StringComparison.OrdinalIgnoreCase)) continue;   // always running, as "File Explorer and taskbar"
            result.Add(s.Path != null ? s : s with { Path = registry.FirstOrDefault(r => r.Path != null && r.Name.Equals(s.Name, Same))?.Path });
        }
        foreach (var r in registry)
            if (!result.Any(a => a.Name.Contains(r.Name, Same) || r.Name.Contains(a.Name, Same))) result.Add(r);
        return result.GroupBy(a => a.Name, StringComparer.CurrentCultureIgnoreCase).Select(g => g.OrderByDescending(a => a.Path != null).First())
            .GroupBy(a => a.Path ?? "name:" + a.Name, StringComparer.OrdinalIgnoreCase).Select(g => g.First())
            .OrderBy(a => a.Name, StringComparer.CurrentCultureIgnoreCase).ToList();
    }
}
