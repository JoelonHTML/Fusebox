using System.Text.Json.Nodes;
using Fusebox.Platform.Brightness;

public static class BrightnessProbe
{
    /// <summary>Lists the screens, whether each answers DDC/CI and the laptop panel level. A CI VM has one virtual screen without DDC or panel:
    /// only a reader that throws, or no screen at all, is a failure. Never writes a brightness.</summary>
    public static void Run(JsonObject o, List<string> failures)
    {
        try
        {
            var list = Displays.List();
            var panels = Displays.PanelLevels();
            var arr = new JsonArray();
            foreach (var d in list)
            {
                using var port = DdcPort.Open(d.Monitor);
                arr.Add((JsonNode)JsonValue.Create($"{d.Key} '{d.Description}' {d.Width}x{d.Height} at {d.X},{d.Y} primary={d.Primary} ddc={(port == null ? "no" : $"{port.Percent}% ({port.Min}-{port.Max})")}")!);
            }
            o["brightness"] = new JsonObject { ["screens"] = arr, ["panels"] = string.Join(", ", panels.Select(p => $"{p.Key}={p.Value}%")) };
            if (list.Count == 0) failures.Add("brightness: no screens found");
        }
        catch (Exception e) { failures.Add("brightness: " + e.Message); }
    }
}
