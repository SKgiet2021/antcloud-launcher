using System.Globalization;

namespace AntcloudClone.Core.Services;

public enum UpdateCompatibility
{
    Unknown,
    Current,
    ServiceChanged,
    ClientChanged,
    Breaking
}

public sealed record UpdateCheckResult(UpdateCompatibility Compatibility, string Message);

public static class ServiceVersionComparer
{
    public static int Compare(string? left, string? right)
    {
        if (string.IsNullOrWhiteSpace(left) && string.IsNullOrWhiteSpace(right))
        {
            return 0;
        }

        if (string.IsNullOrWhiteSpace(left))
        {
            return -1;
        }

        if (string.IsNullOrWhiteSpace(right))
        {
            return 1;
        }

        var leftParts = left.Split('.', StringSplitOptions.RemoveEmptyEntries);
        var rightParts = right.Split('.', StringSplitOptions.RemoveEmptyEntries);
        var count = Math.Max(leftParts.Length, rightParts.Length);

        for (var i = 0; i < count; i++)
        {
            var leftPart = i < leftParts.Length ? leftParts[i] : "0";
            var rightPart = i < rightParts.Length ? rightParts[i] : "0";

            if (int.TryParse(leftPart, NumberStyles.Integer, CultureInfo.InvariantCulture, out var leftNumber) &&
                int.TryParse(rightPart, NumberStyles.Integer, CultureInfo.InvariantCulture, out var rightNumber))
            {
                var comparison = leftNumber.CompareTo(rightNumber);
                if (comparison != 0)
                {
                    return Math.Sign(comparison);
                }
            }
            else
            {
                var comparison = string.Compare(leftPart, rightPart, StringComparison.OrdinalIgnoreCase);
                if (comparison != 0)
                {
                    return Math.Sign(comparison);
                }
            }
        }

        return 0;
    }
}

public static class UpdateMonitor
{
    public static UpdateCheckResult Evaluate(
        string? apiVersion,
        string? knownApiVersion,
        string? clientVersion,
        string? knownClientVersion,
        bool clientHashMatches)
    {
        if (string.IsNullOrWhiteSpace(apiVersion) ||
            string.IsNullOrWhiteSpace(knownApiVersion) ||
            string.IsNullOrWhiteSpace(clientVersion) ||
            string.IsNullOrWhiteSpace(knownClientVersion))
        {
            return new UpdateCheckResult(
                UpdateCompatibility.Unknown,
                "One or more versions are unavailable; compatibility cannot be determined.");
        }

        var serviceChanged = ServiceVersionComparer.Compare(apiVersion, knownApiVersion) != 0;
        var clientChanged = ServiceVersionComparer.Compare(clientVersion, knownClientVersion) != 0 || !clientHashMatches;

        if (serviceChanged && clientChanged)
        {
            return new UpdateCheckResult(
                UpdateCompatibility.Breaking,
                "Antcloud service and streaming client both changed. Run the live compatibility suite before use.");
        }

        if (serviceChanged)
        {
            return new UpdateCheckResult(
                UpdateCompatibility.ServiceChanged,
                "Antcloud service changed. Review the API/socket contract and run the live compatibility suite.");
        }

        if (clientChanged)
        {
            return new UpdateCheckResult(
                UpdateCompatibility.ClientChanged,
                "Streaming client changed. Validate the launch flags and client hash.");
        }

        return new UpdateCheckResult(UpdateCompatibility.Current, "Service and client match the known-good versions.");
    }
}
