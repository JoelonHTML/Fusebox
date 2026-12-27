using System.Globalization;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Fusebox.Core.Brightness;

namespace Fusebox.Platform.Brightness;

/// <summary>A connected screen: monitor handle, GDI device name, stable key, a name from Windows and its rectangle (physical pixels).</summary>
public sealed record Display(nint Monitor, string Device, string Key, string Description, int X, int Y, int Width, int Height, bool Primary);

/// <summary>One monitor that answers DDC/CI (dxva2). Keep it open while the screen list stays the same; Dispose closes the handle.</summary>
public sealed unsafe partial class DdcPort : IDisposable
{
    nint handle;   // 0 = closed
    public uint Min { get; }
    public uint Max { get; }
    public int Percent { get; }

    DdcPort(nint h, uint min, uint cur, uint max) { handle = h; Min = min; Max = max; Percent = BrightnessMath.Percent(cur - Math.Min(cur, min), max - min); }

    /// <summary>The first physical monitor behind <paramref name="monitor"/> that reports its brightness, or null (no DDC/CI, DisplayLink, laptop panel).
    /// Slow (tens to hundreds of ms per monitor): call it off the UI thread.</summary>
    public static DdcPort? Open(nint monitor)
    {
        if (!Displays.GetNumberOfPhysicalMonitorsFromHMONITOR(monitor, out uint n) || n == 0 || n > 8) return null;
        var arr = new Displays.PHYSICAL_MONITOR[n];
        fixed (Displays.PHYSICAL_MONITOR* p = arr)
        {
            if (!Displays.GetPhysicalMonitorsFromHMONITOR(monitor, n, p)) return null;
            DdcPort? found = null;
            for (int i = 0; i < n; i++)
            {
                if (found == null && Displays.GetMonitorBrightness(p[i].hPhysicalMonitor, out uint min, out uint cur, out uint max) && max > min)
                    found = new DdcPort(p[i].hPhysicalMonitor, min, cur, max);
                else Displays.DestroyPhysicalMonitor(p[i].hPhysicalMonitor);
            }
            return found;
        }
    }

    /// <summary>Set the monitor to <paramref name="pct"/> % of its own range. Slow; off the UI thread.</summary>
    public bool Set(int pct) => handle != 0 && Displays.SetMonitorBrightness(handle, BrightnessMath.DdcValue(pct, Min, Max));

    public void Dispose()
    {
        var h = Interlocked.Exchange(ref handle, 0);
        if (h != 0) Displays.DestroyPhysicalMonitor(h);
    }
}

/// <summary>The screens of this PC and the laptop panel's own brightness. All LibraryImport (AOT); WMI only through PowerShell, on demand.</summary>
public static unsafe partial class Displays
{
    [StructLayout(LayoutKind.Sequential)]
    internal struct RECT { public int Left, Top, Right, Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    internal struct MONITORINFOEXW { public uint cbSize; public RECT rcMonitor, rcWork; public uint dwFlags; public fixed char szDevice[32]; }

    [StructLayout(LayoutKind.Sequential)]
    internal struct DISPLAY_DEVICEW { public uint cb; public fixed char DeviceName[32]; public fixed char DeviceString[128]; public uint StateFlags; public fixed char DeviceID[128]; public fixed char DeviceKey[128]; }

    [StructLayout(LayoutKind.Sequential)]
    internal struct PHYSICAL_MONITOR { public nint hPhysicalMonitor; public fixed char szPhysicalMonitorDescription[128]; }

    [ThreadStatic] static List<nint>? found;

    /// <summary>All active screens, primary first, then left to right.</summary>
    public static List<Display> List()
    {
        found = [];
        EnumDisplayMonitors(0, 0, (nint)(delegate* unmanaged[Stdcall]<nint, nint, RECT*, nint, int>)&Add, 0);
        var list = new List<Display>();
        foreach (var h in found)
        {
            var mi = new MONITORINFOEXW { cbSize = (uint)sizeof(MONITORINFOEXW) };
            if (!GetMonitorInfoW(h, &mi)) continue;
            string device = new(mi.szDevice);
            var dd = new DISPLAY_DEVICEW { cb = (uint)sizeof(DISPLAY_DEVICEW) };
            string? iface = null, desc = null;
            fixed (char* dev = device)
                if (EnumDisplayDevicesW(dev, 0, &dd, 1 /* EDD_GET_DEVICE_INTERFACE_NAME */)) { iface = new string(dd.DeviceID); desc = new string(dd.DeviceString); }
            var r = mi.rcMonitor;
            list.Add(new Display(h, device, BrightnessMath.Key(iface, device), desc ?? "", r.Left, r.Top, r.Right - r.Left, r.Bottom - r.Top, (mi.dwFlags & 1) != 0));
        }
        found = null;
        return list.OrderByDescending(d => d.Primary).ThenBy(d => d.X).ToList();
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    static int Add(nint monitor, nint hdc, RECT* r, nint data) { found?.Add(monitor); return 1; }

    // ---- laptop panel (WmiMonitorBrightness: only internal panels have it) ----

    /// <summary>Hardware id → current % of the laptop panel(s), e.g. "BOE0A1B" → 70. Empty on a desktop PC (known without
    /// starting PowerShell). Takes ~0.5 s on a laptop (PowerShell).</summary>
    public static Dictionary<string, int> PanelLevels()
    {
        var d = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        try
        {
            if (!Docked.Displays.HasBuiltIn()) return d;
            var text = Checkup.CheckupReader.PowerShell(
                "Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightness -ErrorAction SilentlyContinue | ForEach-Object { $_.InstanceName + '|' + $_.CurrentBrightness }", 8000);
            foreach (var line in text.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
            {
                int bar = line.LastIndexOf('|');
                if (bar > 0 && int.TryParse(line[(bar + 1)..], NumberStyles.Integer, CultureInfo.InvariantCulture, out var v))
                    d[BrightnessMath.HardwareId(line[..bar])] = Math.Clamp(v, 0, 100);
            }
        }
        catch { }
        return d;
    }

    /// <summary>Sets the laptop panel to <paramref name="pct"/> % (all internal panels). Takes ~0.5 s (PowerShell); off the UI thread.</summary>
    public static void SetPanel(int pct)
    {
        int v = Math.Clamp(pct, 0, 100);
        try
        {
            Checkup.CheckupReader.PowerShell(
                "Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightnessMethods -ErrorAction SilentlyContinue | ForEach-Object { " +
                $"Invoke-CimMethod -InputObject $_ -MethodName WmiSetBrightness -Arguments @{{Timeout=[uint32]1; Brightness=[byte]{v}}} | Out-Null }}", 8000);
        }
        catch { }
    }

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool EnumDisplayMonitors(nint hdc, nint clip, nint proc, nint data);
    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool GetMonitorInfoW(nint monitor, MONITORINFOEXW* info);
    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool EnumDisplayDevicesW(char* device, uint index, DISPLAY_DEVICEW* dd, uint flags);

    [LibraryImport("dxva2.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static partial bool GetNumberOfPhysicalMonitorsFromHMONITOR(nint monitor, out uint count);
    [LibraryImport("dxva2.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static partial bool GetPhysicalMonitorsFromHMONITOR(nint monitor, uint count, PHYSICAL_MONITOR* monitors);
    [LibraryImport("dxva2.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static partial bool GetMonitorBrightness(nint physical, out uint min, out uint current, out uint max);
    [LibraryImport("dxva2.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static partial bool SetMonitorBrightness(nint physical, uint value);
    [LibraryImport("dxva2.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static partial bool DestroyPhysicalMonitor(nint physical);
}
