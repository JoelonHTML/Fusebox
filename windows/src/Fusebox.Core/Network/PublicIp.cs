using System.Globalization;
using System.Net;
using System.Text.Json.Nodes;

namespace Fusebox.Core.Network;

public sealed record PublicIp(string Ip, string? Isp, string? Place);

/// <summary>Same as the Mac's parseTrace / parseHolder.</summary>
public static class PublicIpParser
{
    /// <summary>"ip=203.0.113.7\nloc=NL\n…" (cdn-cgi/trace) → address and country.</summary>
    public static PublicIp? Trace(string text)
    {
        string? ip = null, loc = null;
        foreach (var line in text.Split('\n'))
            if (line.StartsWith("ip=")) ip = line[3..].Trim(); else if (line.StartsWith("loc=")) loc = line[4..].Trim();
        return ip is { Length: < 64 } && IPAddress.TryParse(ip, out _) ? new(ip, null, Country(loc)) : null;
    }

    static string? Country(string? code)
    {
        if (code is not { Length: 2 }) return null;
        try { return new RegionInfo(code).DisplayName is { Length: > 0 } name ? name : code; } catch (ArgumentException) { return code; }
    }

    /// <summary>RIPEstat prefix-overview → name of the provider. "GTT-BACKBONE GTT Communications Inc." → "GTT Communications Inc." (the first word is the short network name in capitals).</summary>
    public static string? Holder(string json)
    {
        try
        {
            if (JsonNode.Parse(json)?["data"]?["asns"] is not JsonArray { Count: > 0 } asns || asns[0]?["holder"]?.GetValue<string>().Trim() is not { Length: > 0 } holder) return null;
            int i = holder.IndexOf(' ');
            if (i > 0 && holder[..i].All(c => char.IsUpper(c) || char.IsDigit(c) || c is '-' or '_')) holder = holder[(i + 1)..].Trim();
            return holder.Length <= 80 ? holder : holder[..80];
        }
        catch { return null; }
    }
}
