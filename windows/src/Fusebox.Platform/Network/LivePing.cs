using System.Net;

namespace Fusebox.Platform.Network;

/// <summary>One internet response time for the live samples (LiveHub decides when, <see cref="Fusebox.Core.Live.PingClock"/>).</summary>
public static class LivePing
{
    /// <summary>
    /// Connect time to host:443 in ms (as the Mac), else one ping (a router or NAS without a web server on 443); null = no answer.
    /// Takes at most about 7 s; call from a worker thread. The host must not be empty.
    /// </summary>
    public static async Task<double?> Measure(string host)
    {
        try
        {
            using var dns = new CancellationTokenSource(3000);
            var ip = IPAddress.TryParse(host, out var literal) ? literal : await InternetPing.ResolveHost(host, dns.Token);
            if (ip == null) return null;
            return await NetProbe.TcpConnect(ip, 443, 3000) ?? await NetProbe.PingOnce(ip, 1000);
        }
        catch { return null; }
    }
}
