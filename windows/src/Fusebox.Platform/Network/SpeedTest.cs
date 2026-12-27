using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using Fusebox.Core.Network;
using static Fusebox.Core.Strings;

namespace Fusebox.Platform.Network;

public sealed record SpeedOutcome(SpeedDirection Down, SpeedDirection Up, double? Ping, double? Jitter);

/// <summary>The connection stalled halfway: no honest result, nothing to save.</summary>
public sealed class SpeedStalledException(bool upload) : Exception { public bool Upload => upload; }

/// <summary>Uploads a block of random bytes (a VPN that compresses gains nothing), reporting every written byte (HttpContent subclass: AOT-safe, no reflection).</summary>
sealed class CountingContent(byte[] block, Action<int> counted) : HttpContent
{
    const int Chunk = 64 * 1024;
    protected override async Task SerializeToStreamAsync(Stream stream, TransportContext? context) => await SerializeToStreamAsync(stream, context, default);
    protected override async Task SerializeToStreamAsync(Stream stream, TransportContext? context, CancellationToken ct)
    {
        for (int at = 0; at < block.Length; at += Chunk)
        {
            int n = Math.Min(block.Length - at, Chunk);
            await stream.WriteAsync(block.AsMemory(at, n), ct);
            counted(n);
        }
    }
    protected override bool TryComputeLength(out long length) { length = block.Length; return true; }
}

/// <summary>Speed test, same method as the Mac (Sources/Snelheidstest.swift). Only on request.
/// 1. At rest: the delay is a bare TCP handshake (no TLS, no server time), plus the traffic already on the line.
/// 2. Per direction parallel connections; more are added as long as they bring more speed. The first go to Cloudflare, the extra ones to Apple
///    (the server of macOS's own networkQuality), so one slow server doesn't decide the result; a refused connection moves to the other server.
/// 3. Only the flat part counts, and flat = done.
/// 4. Uploads count what the network adapter sends.</summary>
public static class SpeedTest
{
    const string Host = "https://speed.cloudflare.com";
    static readonly string[] DownUrl = [$"{Host}/__down?bytes=50000000", "https://mensura.cdn-apple.com/api/v1/gm/large"];   // Cloudflare refuses >= 100 MB per request
    static readonly string[] UpUrl = [$"{Host}/__up", "https://mensura.cdn-apple.com/api/v1/gm/slurp"];

    static HttpClient NewClient(int timeoutSec) =>
        new(new SocketsHttpHandler { MaxConnectionsPerServer = 1, UseCookies = false, AutomaticDecompression = DecompressionMethods.None, ConnectTimeout = TimeSpan.FromSeconds(10) })
        { Timeout = TimeSpan.FromSeconds(timeoutSec) };

    /// <summary>A refused request in plain words (shown as is); only seen when both servers refuse.</summary>
    static HttpRequestException Refused(HttpResponseMessage r)
    {
        if (r.StatusCode != HttpStatusCode.TooManyRequests) return new(L("The speed test servers didn't accept the test (error %lld). Try again later.", (int)r.StatusCode), null, r.StatusCode);
        var wait = r.Headers.RetryAfter?.Delta ?? (r.Headers.RetryAfter?.Date - DateTimeOffset.UtcNow);
        int min = wait is { } w && w > TimeSpan.Zero ? Math.Max(1, (int)Math.Ceiling(w.TotalMinutes)) : 5;
        return new(L("The speed test servers are limiting tests from your connection right now. Try again in %lld min.", min), null, r.StatusCode);
    }

    /// <summary>One TCP handshake in ms, null = no answer within 2 s.</summary>
    static async Task<double?> Handshake(IPAddress ip, CancellationToken ct)
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(ct);
        limit.CancelAfter(2000);
        try
        {
            using var s = new Socket(ip.AddressFamily, SocketType.Stream, ProtocolType.Tcp);
            long t0 = Stopwatch.GetTimestamp();
            await s.ConnectAsync(new IPEndPoint(ip, 443), limit.Token);
            return Stopwatch.GetElapsedTime(t0).TotalMilliseconds;
        }
        catch when (!ct.IsCancellationRequested) { return null; }
    }

    /// <summary>The first address that answers (IPv6 can exist without working).</summary>
    static async Task<IPAddress?> Target(CancellationToken ct)
    {
        try { foreach (var ip in await Dns.GetHostAddressesAsync("speed.cloudflare.com", ct)) if (await Handshake(ip, ct) != null) return ip; }
        catch when (!ct.IsCancellationRequested) { }
        return null;
    }

    /// <summary>report(phase, liveMbps, progress 0..1). Throws on failure; OperationCanceledException when cancelled.</summary>
    public static async Task<SpeedOutcome> RunAsync(SpeedKind kind, Action<string, double?, double> report, CancellationToken ct)
    {
        report(L("Measuring delay…"), null, 0);
        uint adapter = ArpNative.BestInterface();
        var before = NicCounter.Read(adapter);
        long t0 = Stopwatch.GetTimestamp();
        var target = await Target(ct);
        var idle = new List<double>();
        for (int i = 0; i < (kind == SpeedKind.Quick ? 12 : 20); i++)
        {
            if (target != null && await Handshake(target, ct) is { } ms) idle.Add(ms);
            await Task.Delay(60, ct);
        }
        double secs = Stopwatch.GetElapsedTime(t0).TotalSeconds;
        var after = NicCounter.Read(adapter);
        double Background(bool up) => before is { } a && after is { } b ? SpeedMath.Mbps(Math.Max(0, up ? b.Up - a.Up : b.Down - a.Down), secs) : 0;

        var d = await Transfer(kind, null, adapter, target, report, ct);
        double payload = SpeedCurve.Payload(d.Samples);
        var down = SpeedCurve.Result(d.Samples, false, payload, Background(false), d.Busy) ?? throw d.Error ?? new SpeedStalledException(false);
        var block = RandomNumberGenerator.GetBytes(20_000_000);
        var u = await Transfer(kind, block, adapter, target, report, ct);
        var up = SpeedCurve.Result(u.Samples, true, payload, Background(true), u.Busy) ?? throw u.Error ?? new SpeedStalledException(true);
        return new(down, up, SpeedMath.Median(idle), idle.Count > 1 ? Enumerable.Range(1, idle.Count - 1).Average(i => Math.Abs(idle[i] - idle[i - 1])) : null);
    }

    static async Task<(List<SpeedSample> Samples, List<double> Busy, Exception? Error)> Transfer(SpeedKind kind, byte[]? block, uint adapter, IPAddress? target,
        Action<string, double?, double> report, CancellationToken ct)
    {
        bool upload = block != null;
        long cap = SpeedMath.Cap(kind), total = 0;
        double maxSecs = SpeedMath.MaxSeconds(kind);
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(ct);
        Exception? error = null;
        var clients = new List<HttpClient>();
        var tasks = new List<Task>();

        async Task Worker(HttpClient c, int server)
        {
            var buf = upload ? [] : new byte[128 * 1024];
            bool moved = false;
            while (!stop.IsCancellationRequested)
            {
                try
                {
                    HttpRequestException? no = null;
                    if (upload)
                    {
                        using var content = new CountingContent(block!, n => Interlocked.Add(ref total, n));
                        using var r = await c.PostAsync(UpUrl[server], content, stop.Token);
                        if (!r.IsSuccessStatusCode) no = Refused(r);
                    }
                    else
                    {
                        using var r = await c.GetAsync(DownUrl[server], HttpCompletionOption.ResponseHeadersRead, stop.Token);
                        if (!r.IsSuccessStatusCode) no = Refused(r);
                        else
                        {
                            await using var s = await r.Content.ReadAsStreamAsync(stop.Token);
                            int n;
                            while ((n = await s.ReadAsync(buf, stop.Token)) > 0) Interlocked.Add(ref total, n);
                        }
                    }
                    if (no == null) { moved = false; continue; }   // a finished request: a later hiccup may switch servers again
                    error = no;
                }
                catch (Exception e)
                {
                    if (stop.IsCancellationRequested) return;
                    if (error is not HttpRequestException { StatusCode: not null }) error = e;   // a refusal says more than the failure after it
                }
                if (moved) return;   // both servers failed: this connection stops
                moved = true; server = 1 - server;
            }
        }
        void Add(int server) { for (int i = 0; i < 4; i++) { var c = NewClient(30); clients.Add(c); tasks.Add(Task.Run(() => Worker(c, server))); } }

        // Delay while the line is full; the first 1.5 s (ramp-up) don't count
        var pinger = Task.Run(async () =>
        {
            var o = new List<double>();
            try
            {
                await Task.Delay(1500, stop.Token);
                while (target != null) { if (await Handshake(target, stop.Token) is { } ms) o.Add(ms); await Task.Delay(150, stop.Token); }
            }
            catch { }
            return o;
        });

        var first = NicCounter.Read(adapter);
        var samples = new List<SpeedSample> { new(0, 0, first == null ? null : 0) };
        long start = Stopwatch.GetTimestamp();
        double lastAdd = 0, best = 0, shown = 0;
        bool growing = true;
        Add(0);
        try
        {
            while (true)
            {
                await Task.Delay(100, ct);
                double t = Stopwatch.GetElapsedTime(start).TotalSeconds;
                long? nic = first is { } a && NicCounter.Read(adapter) is { } b ? upload ? b.Up - a.Up : b.Down - a.Down : null;
                long bytes = Interlocked.Read(ref total);
                samples.Add(new(t, bytes, nic));
                // Every second: did the previous extra connections bring more? Then four more
                if (growing && t - lastAdd >= 1 && tasks.Count < SpeedMath.MaxStreams(kind) && SpeedCurve.Rate(samples, t - 0.6, t) is { } r)
                {
                    if (r > best * 1.1) { Add(1); best = r; lastAdd = t; } else growing = false;
                }
                if (t - shown >= 0.25)
                {
                    shown = t;
                    report(L("%@ · %@ · %lld connections", kind == SpeedKind.Quick ? L("Quick") : L("Full"), upload ? L("Upload") : L("Download"), tasks.Count),
                        SpeedCurve.Rate(samples, Math.Max(0, t - 1), t, upload && nic != null), (upload ? 0.5 : 0) + 0.5 * Math.Min(1, t / maxSecs));
                }
                if (bytes >= cap || t >= maxSecs || tasks.All(x => x.IsCompleted)
                    || (t >= SpeedMath.MinSeconds(kind) && t - lastAdd >= 2 && SpeedCurve.IsFlat(samples, 0.03, upload && nic != null))) break;
            }
        }
        finally
        {
            stop.Cancel();
            foreach (var c in clients) c.Dispose();   // closes the sockets, so a blocked write ends too
            try { await Task.WhenAll(tasks); } catch { }
        }
        return (samples, await pinger, error);
    }

    /// <summary>Public IP and country from Cloudflare's trace, provider from RIPEstat (public service of the IP registry, all continents), like the Mac. Only after a click.
    /// (speed.cloudflare.com/meta also gave the provider, but refuses other sites since late 2026.)</summary>
    public static async Task<PublicIp?> PublicIpAsync(CancellationToken ct)
    {
        using var c = NewClient(8);
        c.MaxResponseContentBufferSize = 200_000;
        if (PublicIpParser.Trace(await c.GetStringAsync($"{Host}/cdn-cgi/trace", ct)) is not { } ip) return null;
        try { return ip with { Isp = PublicIpParser.Holder(await c.GetStringAsync($"https://stat.ripe.net/data/prefix-overview/data.json?resource={Uri.EscapeDataString(ip.Ip)}&sourceapp=fusebox", ct)) }; }
        catch when (!ct.IsCancellationRequested) { return ip; }   // the address alone is still useful
    }
}
