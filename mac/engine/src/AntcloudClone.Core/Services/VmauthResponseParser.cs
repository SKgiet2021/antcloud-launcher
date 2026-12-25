using System.Text.Json;

namespace AntcloudClone.Core.Services;

public static class VmauthResponseParser
{
    public static bool Parse(string? json)
    {
        if (string.IsNullOrWhiteSpace(json))
        {
            return false;
        }

        var trimmed = json.Trim();
        if (bool.TryParse(trimmed, out var boolean))
        {
            return boolean;
        }

        try
        {
            using var document = JsonDocument.Parse(trimmed);
            var root = document.RootElement;

            if (root.ValueKind == JsonValueKind.True)
            {
                return true;
            }

            if (root.ValueKind != JsonValueKind.Object)
            {
                return false;
            }

            if (root.TryGetProperty("data", out var data) &&
                data.ValueKind == JsonValueKind.Object &&
                data.TryGetProperty("status", out var status) &&
                status.ValueKind == JsonValueKind.True)
            {
                return true;
            }

            foreach (var name in new[] { "success", "accepted", "result", "ok" })
            {
                if (root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.True)
                {
                    return true;
                }
            }
        }
        catch (JsonException)
        {
            return false;
        }

        return false;
    }
}
