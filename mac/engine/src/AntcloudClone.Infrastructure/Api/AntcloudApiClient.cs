using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;

namespace AntcloudClone.Infrastructure.Api;

public sealed class AntcloudApiClient : IAntcloudApi
{
    private static readonly Uri DefaultBaseUri = new("https://api.antcloud.co");
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);

    private readonly HttpClient _http;
    private readonly Uri _baseUri;

    public AntcloudApiClient(HttpClient http, Uri? baseUri = null)
    {
        _http = http ?? throw new ArgumentNullException(nameof(http));
        _baseUri = baseUri ?? DefaultBaseUri;
    }

    public async Task<RefreshResult> RefreshAsync(string refreshToken, CancellationToken ct = default)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, new Uri(_baseUri, "/api/users/refreshToken"));
        request.Headers.TryAddWithoutValidation("refresh", "JWT " + refreshToken);
        using var response = await _http.SendAsync(request, ct);
        var body = await response.Content.ReadAsStringAsync(ct);
        EnsureSuccess(response, body, "refresh");

        var root = ParseRoot(body, response, "refresh");
        var access = GetString(root, "accessToken") ?? GetString(root, "token");
        if (string.IsNullOrWhiteSpace(access))
        {
            throw new AntcloudApiException("Refresh response did not contain an access token.", (int)response.StatusCode, body);
        }

        return new RefreshResult(access, GetString(root, "refreshToken"));
    }

    public async Task<AccountUser> GetMeAsync(string accessToken, CancellationToken ct = default)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, new Uri(_baseUri, "/api/myself"));
        AddJwt(request, accessToken);
        using var response = await _http.SendAsync(request, ct);
        var body = await response.Content.ReadAsStringAsync(ct);
        EnsureSuccess(response, body, "myself");

        var root = ParseRoot(body, response, "myself");
        if (root.TryGetProperty("user", out var userElement) && userElement.ValueKind == JsonValueKind.Object)
        {
            return MapUser(userElement);
        }

        if (root.TryGetProperty("currentPlan", out _))
        {
            return MapUser(root);
        }

        throw new AntcloudApiException("myself returned no user.", (int)response.StatusCode, body);
    }

    public async Task<LoginResult> LoginAsync(string email, string password, CancellationToken ct = default)
    {
        var payload = JsonSerializer.Serialize(new { user = email, auth = password }, JsonOptions);
        using var request = new HttpRequestMessage(HttpMethod.Post, new Uri(_baseUri, "/api/login"))
        {
            Content = new StringContent(payload, Encoding.UTF8, "application/json")
        };
        using var response = await _http.SendAsync(request, ct);
        var body = await response.Content.ReadAsStringAsync(ct);
        EnsureSuccess(response, body, "login");
        return ParseLogin(body, response, "login");
    }

    public async Task<OtpSendResult> SendOtpAsync(string phone, CancellationToken ct = default)
    {
        var payload = JsonSerializer.Serialize(new { mobile = phone, register = false }, JsonOptions);
        using var request = new HttpRequestMessage(HttpMethod.Post, new Uri(_baseUri, "/api/phoneNumber/otp"))
        {
            Content = new StringContent(payload, Encoding.UTF8, "application/json")
        };
        using var response = await _http.SendAsync(request, ct);
        var body = await response.Content.ReadAsStringAsync(ct);
        if (!response.IsSuccessStatusCode)
        {
            return new OtpSendResult(false, $"(HTTP {(int)response.StatusCode}): {Redactor.Redact(body)}");
        }

        return new OtpSendResult(true, GetString(ParseRoot(body, response, "phoneNumber/otp"), "message"));
    }

    public async Task ForgotPasswordAsync(string email, CancellationToken ct = default)
    {
        var payload = JsonSerializer.Serialize(new { email }, JsonOptions);
        using var request = new HttpRequestMessage(HttpMethod.Post, new Uri(_baseUri, "/api/users/forgot-password"))
        {
            Content = new StringContent(payload, Encoding.UTF8, "application/json")
        };
        using var response = await _http.SendAsync(request, ct);
        var body = await response.Content.ReadAsStringAsync(ct);
        EnsureSuccess(response, body, "users/forgot-password");
    }

    public async Task<LoginResult> LoginWithOtpAsync(string phone, string otp, CancellationToken ct = default)
    {
        var payload = JsonSerializer.Serialize(new { mobile = phone, verificationToken = otp }, JsonOptions);
        using var request = new HttpRequestMessage(HttpMethod.Post, new Uri(_baseUri, "/api/phoneLogin"))
        {
            Content = new StringContent(payload, Encoding.UTF8, "application/json")
        };
        using var response = await _http.SendAsync(request, ct);
        var body = await response.Content.ReadAsStringAsync(ct);
        EnsureSuccess(response, body, "phone/login");
        return ParseLogin(body, response, "phone/login");
    }

    public async Task<string> GetVmIpAsync(string accessToken, CancellationToken ct = default)
    {
        // `getControllVmIp` is the control-session address. When the control
        // socket has died but the VM is still alive, the official launcher's
        // recovery path uses `getVmIp` instead. Try both before giving up.
        Exception? firstError = null;
        foreach (var path in new[] { "/api/vm/getControllVmIp", "/api/vm/getVmIp" })
        {
            try
            {
                using var request = new HttpRequestMessage(HttpMethod.Get, new Uri(_baseUri, path));
                AddJwt(request, accessToken);
                using var response = await _http.SendAsync(request, ct);
                var body = await response.Content.ReadAsStringAsync(ct);
                EnsureSuccess(response, body, path);
                var vmIp = GetString(ParseRoot(body, response, path), "vmip");
                if (!string.IsNullOrWhiteSpace(vmIp))
                {
                    return vmIp;
                }

                throw new AntcloudApiException(path + " returned no vmip.", (int)response.StatusCode, body);
            }
            catch (Exception ex) when (!ct.IsCancellationRequested &&
                                       ex is AntcloudApiException or HttpRequestException or TaskCanceledException)
            {
                // A missing control session alone says nothing about the VM.
                if (firstError is not AntcloudApiException { VmIsOff: true } &&
                    (firstError is null or AntcloudApiException { VmAbsent: true } ||
                     ex is AntcloudApiException { VmAbsent: true }))
                {
                    firstError = ex;
                }
            }
        }

        throw firstError ?? new AntcloudApiException("VM IP is not available.", 0, string.Empty);
    }

    public async Task<bool> CheckConnectionAsync(string accessToken, CancellationToken ct = default)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, new Uri(_baseUri, "/api/vm/checkVmConnectionStatus"));
        AddJwt(request, accessToken);
        using var response = await _http.SendAsync(request, ct);
        var body = await response.Content.ReadAsStringAsync(ct);

        JsonElement root;
        try
        {
            root = ParseRoot(body, response, "checkVmConnectionStatus");
        }
        catch (AntcloudApiException) when (response.StatusCode == HttpStatusCode.BadRequest)
        {
            return false;
        }

        if (root.TryGetProperty("connected", out var connected))
        {
            return connected.ValueKind == JsonValueKind.True;
        }

        if (response.IsSuccessStatusCode)
        {
            return false;
        }

        throw new AntcloudApiException("checkVmConnectionStatus returned no connected field.", (int)response.StatusCode, body);
    }

    public async Task<bool> VmAuthAsync(string accessToken, string pin, CancellationToken ct = default)
    {
        // 0.016 schema (compat-diff): POST /api/vm/vmAuthentication with
        // {"code":"NNNN"}. The older 0.015 launcher used /api/vm/vmauth and
        // {"pin":...}; that endpoint is 404 on the current service.
        var payload = JsonSerializer.Serialize(new { code = pin }, JsonOptions);
        using var request = new HttpRequestMessage(HttpMethod.Post, new Uri(_baseUri, "/api/vm/vmAuthentication"))
        {
            Content = new StringContent(payload, Encoding.UTF8, "application/json")
        };
        AddJwt(request, accessToken);
        using var response = await _http.SendAsync(request, ct);
        var body = await response.Content.ReadAsStringAsync(ct);
        if (!response.IsSuccessStatusCode)
        {
            return false;
        }

        return VmauthResponseParser.Parse(body);
    }

    public async Task<DateTimeOffset> GetRealtimeAsync(CancellationToken ct = default)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, new Uri(_baseUri, "/api/realtime"));
        using var response = await _http.SendAsync(request, ct);
        var body = await response.Content.ReadAsStringAsync(ct);
        EnsureSuccess(response, body, "realtime");
        var time = GetString(ParseRoot(body, response, "realtime"), "time");
        if (string.IsNullOrWhiteSpace(time) ||
            !DateTimeOffset.TryParse(time, out var parsed))
        {
            throw new AntcloudApiException("realtime returned an invalid time.", (int)response.StatusCode, body);
        }

        return parsed;
    }

    public async Task<ServiceVersion> GetVersionAsync(CancellationToken ct = default)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, new Uri(_baseUri, "/api/windows/version"));
        using var response = await _http.SendAsync(request, ct);
        var body = await response.Content.ReadAsStringAsync(ct);
        EnsureSuccess(response, body, "windows/version");
        var root = ParseRoot(body, response, "windows/version");
        var version = GetString(root, "version") ?? string.Empty;
        bool? windowsTest = root.TryGetProperty("windowsTest", out var wt)
            ? wt.ValueKind == JsonValueKind.True
            : null;
        var downloadUrl = GetString(root, "downloadUrl") ?? GetString(root, "download_url");
        var sha256 = GetString(root, "sha256") ?? GetString(root, "sha256sum") ?? GetString(root, "hash");
        return new ServiceVersion(version, windowsTest, downloadUrl, sha256);
    }

    public async Task LogoutAsync(string accessToken, CancellationToken ct = default)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, new Uri(_baseUri, "/api/users/logout"));
        AddJwt(request, accessToken);
        using var response = await _http.SendAsync(request, ct);
        var body = await response.Content.ReadAsStringAsync(ct);
        EnsureSuccess(response, body, "users/logout");
    }

    public async Task<MaintenanceStatus> GetMaintenanceAsync(CancellationToken ct = default)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, new Uri(_baseUri, "/api/globals/maintenance"));
        using var response = await _http.SendAsync(request, ct);
        var body = await response.Content.ReadAsStringAsync(ct);
        EnsureSuccess(response, body, "globals/maintenance");
        var root = ParseRoot(body, response, "globals/maintenance");
        return new MaintenanceStatus(
            root.TryGetProperty("active", out var active) && active.ValueKind == JsonValueKind.True,
            root.TryGetProperty("partialActive", out var partial) && partial.ValueKind == JsonValueKind.True,
            GetString(root, "message"),
            GetString(root, "startTime"),
            root.TryGetProperty("showOnApp", out var show) && show.ValueKind == JsonValueKind.True);
    }

    private static LoginResult ParseLogin(string body, HttpResponseMessage response, string operation)
    {
        var root = ParseRoot(body, response, operation);
        if (!root.TryGetProperty("user", out var userElement) || userElement.ValueKind != JsonValueKind.Object)
        {
            throw new AntcloudApiException("Login returned no user.", (int)response.StatusCode, body);
        }

        var access = GetString(root, "token") ?? GetString(root, "accessToken");
        if (string.IsNullOrWhiteSpace(access))
        {
            throw new AntcloudApiException("Login returned no access token.", (int)response.StatusCode, body);
        }

        // 0.016 returns the refresh token on the user object, not the root.
        var refresh = GetString(root, "refreshToken") ?? GetString(userElement, "refreshToken");
        return new LoginResult(access, refresh, MapUser(userElement));
    }

    private static AccountUser MapUser(JsonElement user)
    {
        DateTimeOffset? renewDate = null;
        var renewRaw = GetString(user, "renewDate");
        if (!string.IsNullOrWhiteSpace(renewRaw) && DateTimeOffset.TryParse(renewRaw, out var parsedRenew))
        {
            renewDate = parsedRenew;
        }

        return new AccountUser
        {
            Id = GetString(user, "id") ?? string.Empty,
            FirstName = GetString(user, "firstName"),
            LastName = GetString(user, "lastName"),
            Location = GetString(user, "location"),
            Email = GetString(user, "email"),
            CurrentPlan = GetString(user, "currentPlan"),
            RenewDate = renewDate,
            TotalTimeMonth = GetInt(user, "totalTimeMonth"),
            TimeUsedMonth = GetInt(user, "timeUsedMonth"),
            Resolution = GetString(user, "resolution"),
            Win11 = GetBool(user, "win11"),
            SubscriptionStatus = GetString(user, "subscriptionStatus"),
            Inactive = GetBool(user, "inactive"),
            EmailVerified = GetBool(user, "emailVerified"),
            VmId = GetLong(user, "vmId")
        };
    }

    private static void AddJwt(HttpRequestMessage request, string accessToken)
    {
        request.Headers.Authorization = new AuthenticationHeaderValue("JWT", accessToken);
    }

    private static bool IsWebPage(string body)
    {
        foreach (var c in body)
        {
            if (c == '\uFEFF' || char.IsWhiteSpace(c))
            {
                continue;
            }

            return c == '<';
        }

        return false;
    }

    private static void EnsureSuccess(HttpResponseMessage response, string body, string operation)
    {
        if (!response.IsSuccessStatusCode)
        {
            var code = (int)response.StatusCode;
            // A login page or redirect in front of the service is not a refusal of the request.
            var notAnAnswer = (code is >= 300 and < 400) || code == 511 ||
                (code != 429 && code < 500 && IsWebPage(body));
            if (notAnAnswer)
            {
                throw new AntcloudApiException(
                    $"{operation}: status {code}, but not an answer of the service.",
                    (int)HttpStatusCode.BadGateway);
            }

            throw new AntcloudApiException($"{operation} failed.", code, body);
        }
    }

    /// <summary>
    /// The service answers with a JSON object. A web page or nothing at all comes from
    /// something in front of it. That is trouble at the server, whatever status it has:
    /// it says nothing about the password, the saved sign-in or the PC.
    /// </summary>
    private static JsonElement ParseRoot(string body, HttpResponseMessage response, string operation)
    {
        try
        {
            using var document = JsonDocument.Parse(body);
            if (document.RootElement.ValueKind == JsonValueKind.Object)
            {
                return document.RootElement.Clone();
            }
        }
        catch (JsonException)
        {
            // Not JSON at all.
        }

        throw new AntcloudApiException(
            $"{operation}: status {(int)response.StatusCode}, but not an answer of the service.",
            (int)HttpStatusCode.BadGateway);
    }

    private static string? GetString(JsonElement element, string name)
    {
        if (!element.TryGetProperty(name, out var value))
        {
            return null;
        }

        return value.ValueKind switch
        {
            JsonValueKind.String => value.GetString(),
            JsonValueKind.Number => value.GetRawText(),
            _ => null
        };
    }

    private static int GetInt(JsonElement element, string name)
    {
        if (!element.TryGetProperty(name, out var value))
        {
            return 0;
        }

        if (value.ValueKind == JsonValueKind.Number && value.TryGetInt32(out var number))
        {
            return number;
        }

        return value.ValueKind == JsonValueKind.String && int.TryParse(value.GetString(), out number) ? number : 0;
    }

    private static long? GetLong(JsonElement element, string name)
    {
        if (!element.TryGetProperty(name, out var value))
        {
            return null;
        }

        if (value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out var number))
        {
            return number;
        }

        return value.ValueKind == JsonValueKind.String && long.TryParse(value.GetString(), out number) ? number : null;
    }

    private static bool GetBool(JsonElement element, string name)
    {
        if (!element.TryGetProperty(name, out var value))
        {
            return false;
        }

        return value.ValueKind switch
        {
            JsonValueKind.True => true,
            JsonValueKind.String => bool.TryParse(value.GetString(), out var parsed) && parsed,
            JsonValueKind.Number => value.TryGetInt32(out var number) && number != 0,
            _ => false
        };
    }
}
