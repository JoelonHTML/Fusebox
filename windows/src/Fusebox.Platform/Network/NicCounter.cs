namespace Fusebox.Platform.Network;

/// <summary>Bytes received and sent by one network adapter since it came up (64-bit counters).</summary>
public static unsafe class NicCounter
{
    public static (long Down, long Up)? Read(uint index)
    {
        if (index == 0) return null;
        var row = new Native.MIB_IF_ROW2 { InterfaceIndex = index };
        return Native.GetIfEntry2(&row) == 0 ? ((long)row.InOctets, (long)row.OutOctets) : null;
    }
}
