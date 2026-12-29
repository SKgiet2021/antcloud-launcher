using System.Text.RegularExpressions;

namespace AntcloudClone.Core.Services;

public static class Redactor
{
    private static readonly Regex Jwt = new(
        @"eyJ[A-Za-z0-9_-]*\.[A-Za-z0-9_-]*\.[A-Za-z0-9_-]*",
        RegexOptions.Compiled);

    private const string PrivateFields =
        "pin|otp|code|token|access_?token|refresh_?token|verification_?token|password|auth|secret|salt|user|email|phone|" +
        "mobile|phoneNumber|firstName|lastName|name|address|location|city|_?id|userId|vmId|vmip|ip";

    // The second form is an answer quoted inside another one: \"mobile\":\"...\"
    private static readonly Regex JsonSecretField = new(
        $"""(?<name>"(?:{PrivateFields})"\s*:\s*)(?:"(?:[^"\\]|\\.)*"|-?\d+)|(?<name>\\"(?:{PrivateFields})\\"\s*:\s*)(?:\\"(?:(?!\\").)*\\"|-?\d+)""",
        RegexOptions.Compiled | RegexOptions.IgnoreCase);

    private static readonly Regex EmailAddress = new(
        @"[A-Za-z0-9._%+-]+(?:@|%40)[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+",
        RegexOptions.Compiled);

    private static readonly Regex PhoneNumber = new(
        @"(?<![\w.])\+\d(?:[ -]?\d){7,14}(?!\d)|(?<![\w.+-])(?<!""\s*:\s*)(?:91)?[6-9]\d{9}(?!\w|\.\d)",
        RegexOptions.Compiled);

    private static readonly Regex KeyValueSecret = new(
        @"\b(?<name>token|access_?token|refresh_?token|verification_?token|pin|salt|clientchallenge|serverchallengeresp|clientpairingsecret|clientcert|rikey|rikeyid)=(?<value>[^&\s;]+)",
        RegexOptions.Compiled | RegexOptions.IgnoreCase);

    private static readonly Regex AuthorizationHeader = new(
        @"(?<prefix>\b(?:Authorization|refresh)\s*:\s*(?:JWT|Bearer)\s+)\S+",
        RegexOptions.Compiled | RegexOptions.IgnoreCase);

    private static readonly Regex SessionCookie = new(
        @"(?<prefix>connect\.sid=)[^;\s]+",
        RegexOptions.Compiled | RegexOptions.IgnoreCase);

    // Every address except this Mac itself: the cloud PC's is a public one.
    private static readonly Regex Address = new(
        @"(?<![\d.])(?!127\.|0\.0\.0\.0)(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)(?![\d.]*\d)(?::\d+)?",
        RegexOptions.Compiled);

    private static readonly Regex IPv6 = new(@"(?<![a-fA-F0-9:])[a-fA-F0-9:]{2,45}(?![a-fA-F0-9:])", RegexOptions.Compiled);
    private static readonly Regex HomeFolder = new(@"/Users/[^/""\r\n]+/", RegexOptions.Compiled);

    private static readonly Regex InternalIds = new(
        @"\b(?:qemu(?:-server)?/\d+|VM(?:ID)?\s*[:=]?\s*\d{6,}|node(?:s)?/[A-Za-z0-9_-]+)\b",
        RegexOptions.Compiled | RegexOptions.IgnoreCase);

    private static readonly Regex HypervisorName = new(
        @"\bProxmox\b",
        RegexOptions.Compiled | RegexOptions.IgnoreCase);

    public static string Redact(string? input)
    {
        if (string.IsNullOrEmpty(input))
        {
            return string.Empty;
        }

        var output = Jwt.Replace(input, "[redacted-jwt]");
        output = AuthorizationHeader.Replace(output, "${prefix}[redacted]");
        output = JsonSecretField.Replace(output, "${name}\"[redacted]\"");
        output = KeyValueSecret.Replace(output, "${name}=[redacted]");
        output = SessionCookie.Replace(output, "${prefix}[redacted]");
        output = EmailAddress.Replace(output, "[redacted-email]");
        output = PhoneNumber.Replace(output, "[redacted-phone]");
        output = HomeFolder.Replace(output, "/Users/[redacted]/");
        output = IPv6.Replace(output, match => match.Value.Contains(':') &&
            System.Net.IPAddress.TryParse(match.Value, out var address) &&
            !System.Net.IPAddress.IsLoopback(address) ? "[redacted-ip]" : match.Value);
        output = Address.Replace(output, "[redacted-ip]");
        output = InternalIds.Replace(output, "[redacted-vm]");
        output = HypervisorName.Replace(output, "[redacted-hypervisor]");
        return output;
    }

    public static bool ContainsSecret(string? input)
    {
        return !string.IsNullOrEmpty(input) && !string.Equals(Redact(input), input, StringComparison.Ordinal);
    }

    /// <summary>
    /// Scrubs a log written by an older build that predates the topology
    /// redaction rules. The replacement is atomic so a crash cannot leave a
    /// half-written diagnostics file.
    /// </summary>
    public static void SanitizeFile(string path)
    {
        try
        {
            if (!File.Exists(path))
            {
                return;
            }

            var original = File.ReadAllText(path);
            var cleaned = Redact(original);
            if (string.Equals(original, cleaned, StringComparison.Ordinal))
            {
                return;
            }

            var temp = path + ".sanitize";
            File.WriteAllText(temp, cleaned);
            File.Move(temp, path, overwrite: true);
        }
        catch
        {
            // A locked or partial log must not block startup.
        }
    }
}
