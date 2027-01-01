using System.Text.RegularExpressions;

namespace AntcloudClone.Infrastructure.Host;

public static class HostErrorMapper
{
    private static readonly Dictionary<string, string> Mappings = new(StringComparer.OrdinalIgnoreCase)
    {
        ["daytime"] = "daytime",
        ["vmissue"] = "vmissue",
        ["vmfault"] = "vmissue",
        ["dual"] = "dual",
        ["dualsession"] = "dual",
        ["planover"] = "planover",
        ["planempty"] = "planover",
        ["serversfull"] = "serversfull",
        ["capacity"] = "serversfull",
        ["wrongtoken"] = "wrongToken",
        ["authinvalid"] = "wrongToken",
        ["videonotstarting"] = "videonotstarting",
        ["vmnotfound"] = "vmnotfound",
        ["accountdisabled"] = "accountDisabled",
        ["suspended"] = "accountDisabled",
        ["inactive"] = "accountDisabled",
        ["maintenancefull"] = "maintenanceFull",
        ["maintenance"] = "maintenanceFull",
        ["maintenancepartial"] = "maintenancePartial",
        ["clientmissing"] = "clientMissing",
        ["vpnmissing"] = "vpnMissing",
        ["tunnelmissing"] = "vpnMissing",
        ["compatibility"] = "compatibility",
        ["versionmismatch"] = "compatibility",
        ["offline"] = "offline",
        ["planrequired"] = "planRequired",
        ["planexpired"] = "planExpired"
    };

    public static string Map(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            return "unknown";
        }

        var key = raw.Trim();
        var lower = key.ToLowerInvariant();

        if (lower.Contains("socket disconnected", StringComparison.Ordinal) ||
            lower.Contains("transport close", StringComparison.Ordinal) ||
            lower.Contains("socket error", StringComparison.Ordinal) ||
            lower.Contains("connection reset", StringComparison.Ordinal) ||
            lower.Contains("connection lost", StringComparison.Ordinal))
        {
            return "offline";
        }

        if (lower.Contains("night plan is available", StringComparison.Ordinal))
        {
            return "daytime";
        }

        if (lower.Contains("pairing pin", StringComparison.Ordinal) ||
            lower.Contains("client to pair", StringComparison.Ordinal))
        {
            return "videonotstarting";
        }

        if (lower.Contains("client was not found", StringComparison.Ordinal))
        {
            return "clientMissing";
        }

        if (lower.Contains("did not become connected", StringComparison.Ordinal) ||
            lower.Contains("pairing with the virtual pc", StringComparison.Ordinal) ||
            lower.Contains("streaming client exited while pairing", StringComparison.Ordinal) ||
            lower.Contains("stream window closed before the picture started", StringComparison.Ordinal) ||
            lower.Contains("stream window closed right after it opened", StringComparison.Ordinal) ||
            lower.Contains("failed to start the streaming client", StringComparison.Ordinal))
        {
            return "videonotstarting";
        }

        if (FromServerAnswer(key) is { } answer)
        {
            return answer;
        }

        var inactive = key.IndexOf("inactive:", StringComparison.OrdinalIgnoreCase);
        if (inactive >= 0)
        {
            key = key[(inactive + "inactive:".Length)..];
        }

        key = key.Replace(" ", string.Empty, StringComparison.Ordinal).ToLowerInvariant();
        if (key == "unknown")
        {
            // An inactive reason we do not know yet is a recoverable host
            // condition, not a client crash.
            return "vmissue";
        }

        return Mappings.TryGetValue(key, out var mapped) ? mapped : "unknown";
    }

    public static string FromException(Exception exception)
    {
        var message = exception.Message;
        if (exception is TimeoutException or System.Net.Http.HttpRequestException or
            TaskCanceledException { InnerException: TimeoutException })
        {
            return "offline";
        }

        if (System.Text.RegularExpressions.Regex.IsMatch(message, @"\bPIN\b") ||
            message.Contains("not accepted", StringComparison.OrdinalIgnoreCase))
        {
            return "videonotstarting";
        }

        if (message.Contains("re-authentication", StringComparison.OrdinalIgnoreCase) ||
            message.Contains("reauthentication", StringComparison.OrdinalIgnoreCase) ||
            message.Contains("HTTP 403", StringComparison.OrdinalIgnoreCase))
        {
            return "wrongToken";
        }

        if (FromServerAnswer(message) is { } answer)
        {
            return answer;
        }

        if (message.Contains("client", StringComparison.OrdinalIgnoreCase) &&
            message.Contains("not found", StringComparison.OrdinalIgnoreCase))
        {
            return "clientMissing";
        }

        if (message.Contains("login", StringComparison.OrdinalIgnoreCase) ||
            message.Contains("token", StringComparison.OrdinalIgnoreCase) ||
            message.Contains("unauthorized", StringComparison.OrdinalIgnoreCase))
        {
            return "wrongToken";
        }

        return Map(message);
    }

    /// <summary>
    /// The meaning of an answer from Antcloud's server, whose text ends in
    /// "(HTTP 502)" and often in more. Null when it is not such an answer.
    /// </summary>
    private static string? FromServerAnswer(string message)
    {
        if (message.Contains("getControllVmIp", StringComparison.OrdinalIgnoreCase) ||
            message.Contains("VM is not running", StringComparison.OrdinalIgnoreCase) ||
            message.Contains("Configuration file", StringComparison.OrdinalIgnoreCase) ||
            message.Contains("Proxmox", StringComparison.OrdinalIgnoreCase) ||
            message.Contains("Virtual machine IP is not available", StringComparison.OrdinalIgnoreCase))
        {
            return "vmissue";
        }

        var status = Regex.Match(message, @"\(HTTP (\d{3})\)");
        return !status.Success ? null : status.Groups[1].Value switch
        {
            "401" or "403" => "wrongToken",
            "429" => "serverProblem",
            ['5', ..] => "serverProblem",
            _ => null
        };
    }
}
