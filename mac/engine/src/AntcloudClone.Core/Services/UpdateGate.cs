namespace AntcloudClone.Core.Services;

/// <summary>
/// Update-gate policy. The value advertised by <c>/api/windows/version</c> is a
/// launcher/app version, while <see cref="KnownVersions.Api"/> is the API schema
/// this build was written against. Comparing those two numbers made a
/// schema-only service bump look like a mandatory app update and blocked every
/// client, so the gate must always compare against <see cref="KnownVersions.App"/>.
/// </summary>
public static class UpdateGate
{
    /// <summary>
    /// True only when the advertised version is a parseable version newer than
    /// the installed launcher baseline. Unparseable values never gate: a broken
    /// or unrelated version string must not brick the app.
    /// </summary>
    public static bool IsUpdateRequired(string? advertisedVersion)
    {
        if (!TryParse(advertisedVersion, out var advertised) ||
            !TryParse(KnownVersions.App, out var installed))
        {
            return false;
        }

        return advertised.CompareTo(installed) > 0;
    }

    private static bool TryParse(string? value, out Version version)
    {
        version = new Version(0, 0);
        if (string.IsNullOrWhiteSpace(value))
        {
            return false;
        }

        var text = value.Trim();
        if (text.StartsWith('v') || text.StartsWith('V'))
        {
            text = text[1..];
        }

        var parts = text.Split('.');
        if (parts.Length is < 1 or > 4 || parts.Any(part => part.Length == 0))
        {
            return false;
        }

        var numbers = new int[4];
        for (var i = 0; i < parts.Length; i++)
        {
            if (!int.TryParse(parts[i], System.Globalization.NumberStyles.None,
                    System.Globalization.CultureInfo.InvariantCulture, out var number) || number < 0)
            {
                return false;
            }

            numbers[i] = number;
        }

        // Normalize to four components so 0.17.2 and 0.17.2.0 compare equally.
        version = new Version(numbers[0], numbers[1], numbers[2], numbers[3]);
        return true;
    }
}
