using System.Net;
using System.Net.Sockets;
using Fusebox.Core.Network;

namespace Fusebox.Platform.Network;

/// <summary>Quality test and live ping of the internet panel. Pings go to the router and to <c>pingHost</c> ("" = no internet traffic at all).</summary>
public static class InternetPing
{
    /// <summary>DnsFailed = the DNS server gave no answer; HostUnknown = DNS works, but <c>pingHost</c> has no address (typing error).</summary>
    public sealed record Quality(PingStats? Router, PingStats? Internet, bool ViaTcp, double? DnsMs, IPAddress? Target, bool DnsFailed = false, bool HostUnknown = false);

    const string DnsName = "apple.com";

    /// <summary>The ping host as an IPv4 address: a literal or the first A record; null = off or not found.</summary>
    public static async Task<IPAddress?> ResolveHost(string host, CancellationToken ct)
    {
        if (host.Length == 0) return null;
        if (IPAddress.TryParse(host, out var ip)) return ip.AddressFamily == AddressFamily.InterNetwork ? ip : null;
        try
        {
            var found = await NetProbe.WithTimeout(Dns.GetHostAddressesAsync(host, AddressFamily.InterNetwork, ct), 3000, ct);   // Windows itself can take over 10 s to give up
            ct.ThrowIfCancellationRequested();
            return found?.FirstOrDefault();
        }
        catch (OperationCanceledException) { throw; }
        catch { return null; }
    }

    /// <summary>10 ICMP pings 0.2 s apart to router and host; with no ICMP answer from the host, 10 TCP connects to host:443. Plus the DNS lookup time of apple.com.</summary>
    public static async Task<Quality> QualityAsync(LocalNet net, string host, CancellationToken ct)
    {
        var target = await ResolveHost(host, ct);
        var dns = host.Length > 0 ? DnsLookup.Ms(DnsName, ct) : Task.FromResult<double?>(null);
        var routerT = net.Gateway is { } g ? NetProbe.PingSeries(NetProbe.ToAddress(g), 10, 200, ct) : Task.FromResult<PingStats>(null!);
        var inetT = target != null ? NetProbe.PingSeries(target, 10, 200, ct) : Task.FromResult<PingStats>(null!);
        var router = net.Gateway == null ? null : await routerT;
        var inet = target == null ? null : await inetT;
        bool tcpUsed = false;
        if (target != null && inet is { Got: 0 })
        {
            var tcp = await NetProbe.Series(10, 200, () => NetProbe.TcpConnect(target, 443, 1000, ct), ct);
            if (tcp.Got > 0) { inet = tcp; tcpUsed = true; }
        }
        var dnsMs = await dns;
        ct.ThrowIfCancellationRequested();
        bool dnsFailed = host.Length > 0 && dnsMs == null;
        return new Quality(router, inet, tcpUsed, dnsMs, target, dnsFailed, !dnsFailed && target == null && host.Length > 0 && !IPAddress.TryParse(host, out _));
    }

    /// <summary>After a failed lookup: does the DNS server answer again, and does the ping host have an address?</summary>
    public static async Task<bool> NamesWork(string host, CancellationToken ct) =>
        await DnsLookup.Ms(DnsName, ct) != null && (IPAddress.TryParse(host, out _) || await ResolveHost(host, ct) != null);

    /// <summary>One reply-time sample for the live graph (null = no answer). Pings are sent together.
    /// <paramref name="down"/> = the last test got no answer at all: then ICMP and TCP are both tried, so recovery is seen either way.</summary>
    public static async Task<(double? Router, double? Internet)> Tick(LocalNet net, IPAddress? target, bool viaTcp, bool down, CancellationToken ct)
    {
        var r = net.Gateway is { } g ? NetProbe.PingOnce(NetProbe.ToAddress(g), 1000, ct) : Task.FromResult<double?>(null);
        var i = target == null ? Task.FromResult<double?>(null) : viaTcp ? NetProbe.TcpConnect(target, 443, 1000, ct) : NetProbe.PingOnce(target, 1000, ct);
        var tcp = down && !viaTcp && target != null ? NetProbe.TcpConnect(target, 443, 1000, ct) : Task.FromResult<double?>(null);
        return (await r, await i ?? await tcp);
    }
}
