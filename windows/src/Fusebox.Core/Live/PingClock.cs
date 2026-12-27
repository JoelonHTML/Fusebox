namespace Fusebox.Core.Live;

/// <summary>
/// When to measure the internet response time and what the samples carry in between (Mac Pinger + Meter.publish). Pure; one thread.
/// "Pending" = nothing measured (check off, just started, other host, just woken up): then nothing is shown and no alert counts it.
/// </summary>
public sealed class PingClock
{
    /// <summary>No tick for this long = the PC slept: the last answer says nothing about now.</summary>
    const long GapMs = 30_000;
    string host = "";
    bool busy, answered;
    double last = double.NaN;
    long? startedAt, seenAt;
    int round = 1;

    /// <summary>Every 10 s while someone looks, 30 s otherwise, 60 s in Low impact.</summary>
    public static int EverySeconds(bool lowImpact, bool watched) => lowImpact ? 60 : watched ? 10 : 30;

    /// <summary>Call on every tick. Non-zero = start one measurement now and hand the number back to <see cref="Done"/>. An empty host never starts one.</summary>
    public int Start(string pingHost, int everySeconds, long nowMs)
    {
        if (pingHost != host || nowMs - seenAt > GapMs) { host = pingHost; answered = false; last = double.NaN; startedAt = null; round++; }
        seenAt = nowMs;
        if (host.Length == 0 || busy || nowMs - startedAt < everySeconds * 1000 - 500) return 0;
        startedAt = nowMs;
        busy = true;
        return round;
    }

    /// <summary>A measurement finished (null = no answer). An answer for an old host or from before sleep only frees the slot.</summary>
    public void Done(int startedRound, double? ms)
    {
        busy = false;
        if (startedRound != round) return;
        last = ms ?? double.NaN;
        answered = true;
    }

    public void Apply(LiveSample s) { s.PingMs = last; s.PingPending = !answered; }
}
