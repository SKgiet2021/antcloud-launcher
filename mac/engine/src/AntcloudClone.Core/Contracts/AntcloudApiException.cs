using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Contracts;

public sealed class AntcloudApiException : Exception
{
    public AntcloudApiException(string message, int? statusCode = null, string? body = null)
        : base($"{message}{(statusCode.HasValue ? $" (HTTP {statusCode})" : string.Empty)}{(string.IsNullOrWhiteSpace(body) ? string.Empty : ": " + Redactor.Redact(body).Trim())}")
    {
        StatusCode = statusCode;
        Body = body;
    }

    public int? StatusCode { get; }
    public string? Body { get; }
}
