using System.Runtime.InteropServices;

namespace Fusebox.Platform.Checkup;

/// <summary>P/Invoke used only by Checkup (own file so it never collides with the shared Native.cs).</summary>
internal static unsafe partial class CheckupNative
{
    // ---- Event Log (wevtapi) ----
    public const uint EvtQueryChannelPath = 0x1, EvtQueryReverseDirection = 0x200, EvtRenderEventXml = 1;
    public const int ErrorNoMoreItems = 259, ErrorInsufficientBuffer = 122;

    [LibraryImport("wevtapi.dll", EntryPoint = "EvtQuery", SetLastError = true, StringMarshalling = StringMarshalling.Utf16)]
    public static partial IntPtr EvtQuery(IntPtr session, string path, string query, uint flags);

    [LibraryImport("wevtapi.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool EvtNext(IntPtr resultSet, uint size, IntPtr* events, uint timeout, uint flags, out uint returned);

    [LibraryImport("wevtapi.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool EvtRender(IntPtr context, IntPtr fragment, uint flags, uint bufferSize, void* buffer, out uint used, out uint propertyCount);

    [LibraryImport("wevtapi.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool EvtClose(IntPtr handle);

    // ---- Directory walking ----
    // Pack = 4: FILETIME is two DWORDs in Windows (4-byte aligned). As `long` without Pack, .NET padded 4 bytes after
    // dwFileAttributes, so every field after it was read 4 bytes off: sizes came out ~2^32 times too big (seen on a real PC).
    // Windows layout: 592 bytes, nFileSizeHigh at 28, nFileSizeLow at 32, cFileName at 44 (checked by the probe and a test).
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    public struct WIN32_FIND_DATAW
    {
        public uint dwFileAttributes;
        public long ftCreationTime, ftLastAccessTime, ftLastWriteTime;
        public uint nFileSizeHigh, nFileSizeLow, dwReserved0, dwReserved1;
        public fixed char cFileName[260];
        public fixed char cAlternateFileName[14];
    }

    public const int FindExInfoBasic = 1, FindExSearchNameMatch = 0, FindFirstExLargeFetch = 2;
    public const uint AttrDirectory = 0x10, AttrReparsePoint = 0x400;
    /// <summary>Cloud placeholders (OneDrive "online only"): reading them would download the file, so they are never counted or opened.</summary>
    public const uint AttrOffline = 0x1000, AttrRecallOnOpen = 0x40000, AttrRecallOnDataAccess = 0x400000;
    public static bool IsPlaceholder(uint attrs) => (attrs & (AttrOffline | AttrRecallOnOpen | AttrRecallOnDataAccess)) != 0;

    /// <summary>A link to another place (junction, symlink, mount point …): never followed, it would count files twice. Cloud folders are real folders.</summary>
    public static bool IsLink(uint attrs, uint reparseTag) => (attrs & AttrReparsePoint) != 0 && !Fusebox.Core.Checkup.ReparseTag.IsCloud(reparseTag);

    /// <summary>Attributes and reparse tag of one folder, without opening it; null when it can't be read.</summary>
    public static (uint Attrs, uint Tag)? Entry(string path)
    {
        var h = FindFirstFileExW(@"\\?\" + path, FindExInfoBasic, out var d, FindExSearchNameMatch, IntPtr.Zero, 0);
        if (h == new IntPtr(-1)) return null;
        FindClose(h);
        return (d.dwFileAttributes, d.dwReserved0);   // dwReserved0 = the reparse tag
    }

    [LibraryImport("kernel32.dll", EntryPoint = "FindFirstFileExW", SetLastError = true, StringMarshalling = StringMarshalling.Utf16)]
    public static partial IntPtr FindFirstFileExW(string fileName, int infoLevel, out WIN32_FIND_DATAW data, int searchOp, IntPtr filter, int flags);

    [LibraryImport("kernel32.dll", EntryPoint = "FindNextFileW", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool FindNextFileW(IntPtr handle, out WIN32_FIND_DATAW data);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool FindClose(IntPtr handle);

    // ---- Low priority for the scan thread ----
    public const int ThreadModeBackgroundBegin = 0x00010000, ThreadModeBackgroundEnd = 0x00020000;

    [LibraryImport("kernel32.dll")]
    public static partial IntPtr GetCurrentThread();

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool SetThreadPriority(IntPtr thread, int priority);

    // ---- Display name of the signed-in user (report scrubber) ----
    [LibraryImport("secur32.dll", EntryPoint = "GetUserNameExW", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool GetUserNameEx(int format, char* buffer, ref uint size);

    /// <summary>"Jane Doe" (NameDisplay), empty when the account has none.</summary>
    public static string DisplayName()
    {
        char* buf = stackalloc char[256];
        uint n = 256;
        return GetUserNameEx(3, buf, ref n) ? new string(buf, 0, (int)n) : "";
    }

    // ---- Battery presence ----
    [StructLayout(LayoutKind.Sequential)]
    public struct SYSTEM_POWER_STATUS
    {
        public byte ACLineStatus, BatteryFlag, BatteryLifePercent, SystemStatusFlag;
        public uint BatteryLifeTime, BatteryFullLifeTime;
    }

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool GetSystemPowerStatus(out SYSTEM_POWER_STATUS status);
}
