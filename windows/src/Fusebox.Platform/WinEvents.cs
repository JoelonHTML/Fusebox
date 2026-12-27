using System.Runtime.InteropServices;
using Fusebox.Core.Logbook;

namespace Fusebox.Platform;

/// <summary>
/// Reads the Windows Event Log entries the program log keeps (<see cref="WinEventMap"/>) through wevtapi: two small queries (Application,
/// System) filtered by Windows itself on id and time, so only a handful of events cross over. Off the UI thread; never throws.
/// </summary>
public static unsafe partial class WinEvents
{
    public static List<LogEvent> Since(DateTime sinceUtc)
    {
        var list = new List<LogEvent>();
        foreach (var (channel, query) in WinEventMap.Queries(sinceUtc))
        {
            try { Read(channel, query, list); } catch { }
        }
        return LogCsv.OneRestart(list.OrderBy(e => e.Time));
    }

    static void Read(string channel, string query, List<LogEvent> into)
    {
        nint q = EvtQuery(0, channel, query, 0x1 /* EvtQueryChannelPath */ | 0x1000 /* EvtQueryTolerateQueryErrors */);
        if (q == 0) return;
        try
        {
            var handles = new nint[32];
            int guard = 0;
            while (guard++ < 200)
            {
                uint got;
                fixed (nint* h = handles)
                    if (!EvtNext(q, (uint)handles.Length, h, 1000, 0, out got) || got == 0) break;
                for (int i = 0; i < got; i++)
                {
                    try { if (Render(handles[i]) is { } xml && WinEventMap.FromXml(xml) is { } e) into.Add(e); }
                    finally { EvtClose(handles[i]); }
                }
            }
        }
        finally { EvtClose(q); }
    }

    static string? Render(nint ev)
    {
        EvtRender(0, ev, 1 /* EvtRenderEventXml */, 0, null, out uint used, out _);
        if (used == 0 || used > 1 << 20) return null;
        var buf = new char[used / 2 + 1];
        fixed (char* b = buf)
            if (!EvtRender(0, ev, 1, (uint)(buf.Length * 2), b, out used, out _)) return null;
        return new string(buf, 0, (int)Math.Max(0, used / 2 - 1));
    }

    /// <summary>Windows' own idea of the connection (NL_NETWORK_CONNECTIVITY_LEVEL_HINT, read by <see cref="ConnectionLevel"/>); null when it doesn't answer. No traffic.</summary>
    public static int? Connectivity()
    {
        try { return GetNetworkConnectivityHint(out var h) == 0 ? h.Level : null; } catch { return null; }
    }

    /// <summary>NL_NETWORK_CONNECTIVITY_HINT (nldef.h): two enums and three BOOLEANs, 12 bytes.</summary>
    [StructLayout(LayoutKind.Sequential)]
    struct ConnectivityHint { public int Level, Cost; public byte ApproachingDataLimit, OverDataLimit, Roaming; }

    [LibraryImport("iphlpapi.dll")]
    private static partial uint GetNetworkConnectivityHint(out ConnectivityHint hint);

    [LibraryImport("wevtapi.dll", StringMarshalling = StringMarshalling.Utf16)]
    private static partial nint EvtQuery(nint session, string path, string query, uint flags);
    [LibraryImport("wevtapi.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool EvtNext(nint resultSet, uint count, nint* events, uint timeout, uint flags, out uint returned);
    [LibraryImport("wevtapi.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool EvtRender(nint context, nint fragment, uint flags, uint bufferSize, char* buffer, out uint bufferUsed, out uint propertyCount);
    [LibraryImport("wevtapi.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool EvtClose(nint handle);
}
