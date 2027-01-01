using System.Text.Json;
using System.Text.RegularExpressions;
using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Contracts;

public sealed class AntcloudApiException : Exception
{
    public AntcloudApiException(string message, int? statusCode = null, string? body = null)
        : base($"{message}{(statusCode.HasValue ? $" (HTTP {statusCode})" : string.Empty)}{(string.IsNullOrWhiteSpace(body) ? string.Empty : ": " + Redactor.Redact(body).Trim())}")
    {
        StatusCode = statusCode;
        Body = body;
        VmIsOff = statusCode is 500 && (body ?? message).TrimStart().StartsWith('{') && Off.IsMatch(body ?? message);
        VmAbsent = VmIsOff || (statusCode is 200 or 404 or 500 && SaysNoVm(body ?? message));
    }

    public int? StatusCode { get; }
    public string? Body { get; }
    /// <summary>The service says clearly that there is no running PC. Anything else says nothing about it.</summary>
    public bool VmAbsent { get; }
    /// <summary>The words of the host itself, which settle it whatever another address answers.</summary>
    public bool VmIsOff { get; }

    // What the service really sends, inside "errors": "VM 123 is not running" when the PC is off,
    // and a script error when the account has none. "QEMU guest agent is not running" comes from
    // a PC that is on, but still starting or shutting down.
    private static readonly Regex Off = new(
        @"(?<!agent )is not running|Cannot read properties of null",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    // A proxy can also send a 500. Look for an answer about the VM itself.
    private static bool SaysNoVm(string answer)
    {
        static bool Absent(string? text) => text?.Trim().TrimEnd('.').ToLowerInvariant() is
            "no vm" or "vm not found" or "vmnotfound" or "vm is not running" or "vm not running" or "no active vm";

        if (Absent(answer)) return true;
        if (!answer.TrimStart().StartsWith('{')) return false;
        try
        {
            using var document = JsonDocument.Parse(answer);
            var root = document.RootElement;
            if (root.TryGetProperty("vmip", out var address))
            {
                return address.ValueKind == JsonValueKind.Null ||
                       (address.ValueKind == JsonValueKind.String && string.IsNullOrWhiteSpace(address.GetString()));
            }

            return (root.TryGetProperty("message", out var message) && Absent(message.ToString())) ||
                   (root.TryGetProperty("error", out var error) && Absent(error.ToString()));
        }
        catch (JsonException)
        {
            return false;
        }
    }
}
