using System.Text.Json.Nodes;
using Fusebox.Platform;

public static class LogbookProbe
{
    /// <summary>Reads the program log's Windows Event Log entries of the last 7 days through wevtapi. A fresh CI VM has at least its own start
    /// (EventLog 6005) or a Windows update; none at all means the queries or the XML reading are broken.</summary>
    public static void Run(JsonObject o, List<string> failures)
    {
        try
        {
            var found = WinEvents.Since(DateTime.UtcNow.AddDays(-7));
            var level = WinEvents.Connectivity();   // 3 = internet
            o["logbook"] = new JsonObject
            {
                ["connectivity"] = level,
                ["events"] = found.Count,
                ["kinds"] = string.Join(", ", found.GroupBy(e => e.Kind).Select(g => $"{g.Key}={g.Count()}")),
                ["latest"] = string.Join(" | ", found.TakeLast(5).Select(e => $"{e.Time:MM-dd HH:mm} {e.Kind} {e.Program} {e.Detail}".Trim())),
            };
            if (found.Count == 0) failures.Add("logbook: no Event Log entries read");
            if (level is null) failures.Add("logbook: GetNetworkConnectivityHint failed");
        }
        catch (Exception e) { failures.Add("logbook: " + e.Message); }
    }
}
