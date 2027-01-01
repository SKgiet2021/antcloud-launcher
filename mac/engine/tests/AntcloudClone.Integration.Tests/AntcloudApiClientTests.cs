using System.Net;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Infrastructure.Api;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public class AntcloudApiClientTests
{
    private static (AntcloudApiClient Client, FakeHttpHandler Handler) Create()
    {
        var handler = new FakeHttpHandler();
        var http = new HttpClient(handler);
        return (new AntcloudApiClient(http), handler);
    }

    [Fact]
    public async Task Refresh_uses_refresh_header_and_parses_rotation()
    {
        var (client, handler) = Create();
        handler.Responses.Enqueue(HttpResponses.Json("{\"message\":\"success\",\"accessToken\":\"access-1\",\"refreshToken\":\"refresh-2\"}"));

        var result = await client.RefreshAsync("refresh-1");

        Assert.Equal("access-1", result.AccessToken);
        Assert.Equal("refresh-2", result.RefreshToken);
        var request = Assert.Single(handler.Requests);
        Assert.Equal("GET", request.Method);
        Assert.Contains("/api/users/refreshToken", request.Uri);
        Assert.Equal("JWT refresh-1", request.Headers["refresh"]);
    }

    [Fact]
    public async Task Me_uses_jwt_scheme_and_maps_user()
    {
        var (client, handler) = Create();
        handler.Responses.Enqueue(HttpResponses.Json("""
        {
          "id": "6512ab34cd56ef7890123456",
          "firstName": "Test",
          "email": "test@example.com",
          "currentPlan": "Supultimate",
          "renewDate": "2026-01-15T10:00:00.000Z",
          "totalTimeMonth": 9000,
          "timeUsedMonth": 224,
          "resolution": "2160",
          "win11": false,
          "subscriptionStatus": "paid",
          "inactive": false,
          "emailVerified": true,
          "vmId": 123456789
        }
        """));

        var user = await client.GetMeAsync("access-1");

        Assert.Equal("Supultimate", user.CurrentPlan);
        Assert.Equal(9000, user.TotalTimeMonth);
        Assert.Equal(224, user.TimeUsedMonth);
        Assert.Equal("2160", user.Resolution);
        Assert.False(user.Win11);
        Assert.Equal("paid", user.SubscriptionStatus);
        Assert.True(user.EmailVerified);
        Assert.Equal(123456789, user.VmId);
        Assert.Equal("JWT access-1", handler.Requests.Single().Headers["Authorization"]);
    }

    [Fact]
    public async Task Login_posts_credentials_and_maps_user()
    {
        var (client, handler) = Create();
        handler.Responses.Enqueue(HttpResponses.Json("""
        {
          "user": {"id":"u1","currentPlan":"Paid","totalTimeMonth":100,"timeUsedMonth":10},
          "token": "access-1",
          "refreshToken": "refresh-1"
        }
        """));

        var result = await client.LoginAsync("a@b.com", "secret");

        Assert.Equal("access-1", result.AccessToken);
        Assert.Equal("refresh-1", result.RefreshToken);
        Assert.Equal("Paid", result.User.CurrentPlan);
        var request = Assert.Single(handler.Requests);
        Assert.Equal("POST", request.Method);
        Assert.Contains("a@b.com", request.Body);
        Assert.Contains("secret", request.Body);
    }

    [Fact]
    public async Task Vmauth_parses_data_status_shape()
    {
        var (client, handler) = Create();
        handler.Responses.Enqueue(HttpResponses.Json("{\"message\":\"success\",\"data\":{\"status\":true}}"));

        var accepted = await client.VmAuthAsync("access-1", "1234");

        Assert.True(accepted);
        var request = Assert.Single(handler.Requests);
        Assert.Contains("\"code\":\"1234\"", request.Body);
        Assert.Contains("/api/vm/vmAuthentication", request.Uri);
    }

    [Fact]
    public async Task Check_connection_treats_400_not_ready_as_false()
    {
        var (client, handler) = Create();
        handler.Responses.Enqueue(HttpResponses.Json("{\"connected\":false}", HttpStatusCode.BadRequest));
        handler.Responses.Enqueue(HttpResponses.Json("{\"connected\":true}"));

        Assert.False(await client.CheckConnectionAsync("access-1"));
        Assert.True(await client.CheckConnectionAsync("access-1"));
    }

    [Fact]
    public async Task Get_vm_ip_parses_vmip()
    {
        var (client, handler) = Create();
        handler.Responses.Enqueue(HttpResponses.Json("{\"vmip\":\"203.0.113.143\"}"));

        Assert.Equal("203.0.113.143", await client.GetVmIpAsync("access-1"));
    }

    [Fact]
    public async Task Api_errors_are_redacted()
    {
        var (client, handler) = Create();
        handler.Responses.Enqueue(HttpResponses.Json("{\"token\":\"secret-token-value\"}", HttpStatusCode.Unauthorized));

        var exception = await Assert.ThrowsAsync<AntcloudApiException>(() => client.GetMeAsync("access-1"));

        Assert.DoesNotContain("secret-token-value", exception.Message);
        Assert.Contains("[redacted]", exception.Message);
        Assert.Equal(401, exception.StatusCode);
    }

    [Fact]
    public async Task Version_and_maintenance_parse()
    {
        var (client, handler) = Create();
        handler.Responses.Enqueue(HttpResponses.Json("{\"version\":0.015,\"windowsTest\":true}"));
        handler.Responses.Enqueue(HttpResponses.Json("{\"active\":false,\"partialActive\":true,\"message\":\"Partial\"}"));

        var version = await client.GetVersionAsync();
        var maintenance = await client.GetMaintenanceAsync();

        Assert.Equal("0.015", version.Version);
        Assert.True(version.WindowsTest);
        Assert.False(maintenance.Active);
        Assert.True(maintenance.PartialActive);
        Assert.Equal("Partial", maintenance.Message);
    }

    public static TheoryData<int, string> LoginPagesInFrontOfTheService()
    {
        var data = new TheoryData<int, string>();
        foreach (var status in new[] { 302, 307, 403, 511 })
        {
            data.Add(status, "<!DOCTYPE html><title>Sign in</title>");
        }

        data.Add(403, "  \uFEFF<html><body>Sign in</body></html>");
        data.Add(511, string.Empty);
        return data;
    }

    [Theory]
    [MemberData(nameof(LoginPagesInFrontOfTheService))]
    public async Task A_login_page_in_front_of_the_service_is_trouble_at_the_server(int status, string body)
    {
        var (client, handler) = Create();
        handler.Responses.Enqueue(HttpResponses.Json(body, (HttpStatusCode)status));

        var error = await Assert.ThrowsAsync<AntcloudApiException>(() => client.LoginAsync("a@b.com", "secret"));

        Assert.Contains("(HTTP 502)", error.Message);
        Assert.DoesNotContain("invalid", error.Message, StringComparison.OrdinalIgnoreCase);
        Assert.Equal("serverProblem", HostErrorMapper.FromException(error));
    }

    [Fact]
    public async Task A_login_page_on_refresh_is_not_a_refused_sign_in()
    {
        var (client, handler) = Create();
        handler.Responses.Enqueue(HttpResponses.Json("<html><body>Sign in</body></html>", HttpStatusCode.Forbidden));

        var error = await Assert.ThrowsAsync<AntcloudApiException>(() => client.RefreshAsync("refresh-1"));

        Assert.Equal(502, error.StatusCode);
        Assert.Equal("serverProblem", HostErrorMapper.FromException(error));
    }

    public static TheoryData<int, string> RefusalsOfTheService()
    {
        var data = new TheoryData<int, string>();
        foreach (var status in new[] { 400, 401, 403 })
        {
            foreach (var body in new[] { string.Empty, "{\"errors\":[{\"message\":\"Wrong password\"}]}", "Refused" })
            {
                data.Add(status, body);
            }
        }

        return data;
    }

    [Theory]
    [MemberData(nameof(RefusalsOfTheService))]
    public async Task A_refusal_keeps_its_status(int status, string body)
    {
        var (client, handler) = Create();
        handler.Responses.Enqueue(HttpResponses.Json(body, (HttpStatusCode)status));

        var error = await Assert.ThrowsAsync<AntcloudApiException>(() => client.LoginAsync("a@b.com", "secret"));

        Assert.Equal(status, error.StatusCode);
    }

    [Theory]
    [InlineData(429)]
    [InlineData(500)]
    [InlineData(503)]
    public async Task A_busy_or_broken_server_keeps_its_status_even_with_a_web_page(int status)
    {
        var (client, handler) = Create();
        handler.Responses.Enqueue(HttpResponses.Json("<html><body>Try later</body></html>", (HttpStatusCode)status));

        var error = await Assert.ThrowsAsync<AntcloudApiException>(() => client.GetMeAsync("access-1"));

        Assert.Equal(status, error.StatusCode);
    }

    public static TheoryData<string, string> AnswersOfSomebodyElse()
    {
        var data = new TheoryData<string, string>();
        foreach (var call in new[] { "refresh", "me", "login", "code", "sendCode", "vmIp", "time" })
        {
            foreach (var body in new[] { "<!DOCTYPE html><title>Back soon</title>", "", "null", "[]" })
            {
                data.Add(call, body);
            }
        }

        return data;
    }

    [Theory]
    [MemberData(nameof(AnswersOfSomebodyElse))]
    public async Task A_web_page_or_nothing_instead_of_an_answer_is_trouble_at_the_server(string call, string body)
    {
        var (client, handler) = Create();
        handler.Handler = _ => HttpResponses.Json(body);

        var error = await Assert.ThrowsAsync<AntcloudApiException>(() => call switch
        {
            "refresh" => client.RefreshAsync("refresh-1"),
            "me" => client.GetMeAsync("access-1"),
            "login" => client.LoginAsync("a@b.com", "secret"),
            "code" => client.LoginWithOtpAsync("+919999999999", "123456"),
            "sendCode" => client.SendOtpAsync("+919999999999"),
            "vmIp" => client.GetVmIpAsync("access-1"),
            _ => (Task)client.GetRealtimeAsync()
        });

        // The sign-in page takes "invalid" for a wrong password, and "token" for an expired sign-in.
        Assert.Contains("(HTTP 502)", error.Message);
        Assert.DoesNotContain("invalid", error.Message, StringComparison.OrdinalIgnoreCase);
        Assert.Equal(call == "vmIp" ? "vmissue" : "serverProblem", HostErrorMapper.FromException(error));
    }

    [Theory]
    [InlineData(500, "<html>Unavailable</html>", false)]
    [InlineData(500, """{"message":"server error"}""", false)]
    [InlineData(500, """{"message":"VM is not running"}""", true)]
    [InlineData(200, """{"vmip":null}""", true)]
    [InlineData(200, "{}", false)]
    public async Task The_VM_lookup_needs_a_clear_answer_from_the_second_address(int status, string body, bool absent)
    {
        var (client, handler) = Create();
        handler.Responses.Enqueue(HttpResponses.Json("""{"vmip":""}"""));
        handler.Responses.Enqueue(HttpResponses.Json(body, (HttpStatusCode)status));
        var error = await Assert.ThrowsAsync<AntcloudApiException>(() => client.GetVmIpAsync("access-1"));
        Assert.Equal(absent, error.VmAbsent);
    }

    [Fact]
    public async Task A_web_page_for_the_first_address_still_asks_for_the_second()
    {
        var (client, handler) = Create();
        handler.Responses.Enqueue(HttpResponses.Json("<html></html>"));
        handler.Responses.Enqueue(HttpResponses.Json("{\"vmip\":\"203.0.113.143\"}"));

        Assert.Equal("203.0.113.143", await client.GetVmIpAsync("access-1"));
    }

    [Theory]
    [InlineData(HttpStatusCode.TooManyRequests)]
    [InlineData(HttpStatusCode.InternalServerError)]
    public async Task A_phone_code_that_was_not_sent_keeps_the_status_of_the_answer(HttpStatusCode status)
    {
        var (client, handler) = Create();
        handler.Responses.Enqueue(HttpResponses.Json("{\"errors\":[{\"message\":\"Something went wrong.\"}]}", status));

        var result = await client.SendOtpAsync("+919999999999");

        Assert.False(result.Sent);
        Assert.Contains($"(HTTP {(int)status})", result.Message);
    }
}
