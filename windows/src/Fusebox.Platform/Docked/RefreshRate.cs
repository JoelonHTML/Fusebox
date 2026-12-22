using Fusebox.Core.Docked;
using static Fusebox.Platform.Docked.DockedNative;

namespace Fusebox.Platform.Docked;

/// <summary>Reads the modes of a screen and changes only its refresh rate (GDI device name, like "\\.\DISPLAY1").</summary>
public static unsafe class RefreshRate
{
    // DEVMODEW (220 bytes): dmSize u16 @68, dmFields u32 @72, bits @168, width @172, height @176, flags @180 (2 = interlaced), frequency @184
    const int Size = 220;

    static bool Read(string device, uint index, byte* dm)
    {
        new Span<byte>(dm, Size).Clear();
        *(ushort*)(dm + 68) = Size;
        return EnumDisplaySettingsEx(device, index, dm, 0);
    }

    static RefreshMode Mode(byte* dm) => new(*(int*)(dm + 172), *(int*)(dm + 176), *(int*)(dm + 168), *(int*)(dm + 184), (*(uint*)(dm + 180) & 2) != 0);

    public static RefreshMode? Current(string device)
    {
        byte* dm = stackalloc byte[Size];
        return Read(device, uint.MaxValue /* ENUM_CURRENT_SETTINGS */, dm) ? Mode(dm) : null;
    }

    public static List<RefreshMode> Modes(string device)
    {
        var list = new List<RefreshMode>();
        byte* dm = stackalloc byte[Size];
        for (uint i = 0; i < 4000 && Read(device, i, dm); i++) list.Add(Mode(dm));
        return list;
    }

    /// <summary>Same size and depth at <paramref name="hz"/>; Windows checks it first and remembers it. 0 = done. testOnly = only the check.</summary>
    public static int Set(string device, int hz, bool testOnly = false)
    {
        byte* dm = stackalloc byte[Size];
        if (!Read(device, uint.MaxValue, dm)) return -5;
        *(int*)(dm + 184) = hz;
        *(uint*)(dm + 72) = 0x40000 | 0x80000 | 0x100000 | 0x400000;   // DM_BITSPERPEL | DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY
        int rc = ChangeDisplaySettingsEx(device, dm, 0, 2 /* CDS_TEST */, 0);
        return rc != 0 || testOnly ? rc : ChangeDisplaySettingsEx(device, dm, 0, 1 /* CDS_UPDATEREGISTRY */, 0);
    }

    /// <summary>Laptop panels and duplicated screens (two monitors showing the same picture), by GDI device name: left alone.</summary>
    public static HashSet<string> Skipped() => Displays.BuiltInOrCloned();
}
