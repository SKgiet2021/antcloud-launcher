using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Tests;

public class RedactorTests
{
    [Fact]
    public void Redacts_jwt_tokens()
    {
        var jwt = "eyJhbGciOiJIUzI1NiJ9.eyJpZCI6IjY4NDA0Y2U0In0.signature";
        var output = Redactor.Redact($"access={jwt}");

        Assert.DoesNotContain(jwt, output);
        Assert.Contains("[redacted-jwt]", output);
        Assert.True(Redactor.ContainsSecret($"access={jwt}"));
    }

    [Fact]
    public void Redacts_authorization_and_refresh_headers()
    {
        Assert.DoesNotContain("eyJ", Redactor.Redact("Authorization: JWT eyJabc.def.ghi"));
        Assert.DoesNotContain("eyJ", Redactor.Redact("refresh: JWT eyJabc.def.ghi"));
        Assert.DoesNotContain("eyJ", Redactor.Redact("Authorization: Bearer eyJabc.def.ghi"));
    }

    [Fact]
    public void Redacts_pin_and_token_fields()
    {
        Assert.DoesNotContain("1234", Redactor.Redact("{\"pin\":\"1234\"}"));
        Assert.DoesNotContain("abc123", Redactor.Redact("{\"accessToken\":\"abc123\"}"));
        Assert.DoesNotContain("abc123", Redactor.Redact("token=abc123"));
    }

    [Fact]
    public void Redacts_session_cookie()
    {
        Assert.DoesNotContain("s%3Asecret", Redactor.Redact("Cookie: connect.sid=s%3Asecret; lng=en"));
    }

    [Fact]
    public void Redacts_private_topology_and_vm_identifiers()
    {
        var output = Redactor.Redact(
            "Proxmox GET https://10.250.0.42:8006/api2/json/nodes/P1/qemu/123456789/agent failed for VM 123456789; file qemu-server/123456789.conf");

        Assert.DoesNotContain("10.250.0.42", output);
        Assert.DoesNotContain("123456789", output);
        Assert.DoesNotContain("Proxmox", output, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("[redacted-ip]", output);
        Assert.Contains("[redacted-vm]", output);
    }

    [Fact]
    public void Sanitizes_an_existing_log_file()
    {
        var path = Path.Combine(Path.GetTempPath(), "antcloud-redact-" + Guid.NewGuid().ToString("N") + ".log");
        try
        {
            File.WriteAllText(path, "GET https://10.250.0.42:8006/nodes/P1/qemu/123456789 failed for VM 123456789");
            Redactor.SanitizeFile(path);
            var text = File.ReadAllText(path);
            Assert.DoesNotContain("10.250.0.42", text);
            Assert.DoesNotContain("123456789", text);
            Assert.Contains("[redacted-ip]", text);
        }
        finally
        {
            if (File.Exists(path)) File.Delete(path);
        }
    }

    [Fact]
    public void Leaves_normal_text_unchanged()
    {
        const string text = "Plan Supultimate, 8776 minutes left, latency 12 ms";
        Assert.Equal(text, Redactor.Redact(text));
        Assert.False(Redactor.ContainsSecret(text));
    }

    [Fact]
    public void Redacts_the_account_in_an_answer_of_the_server()
    {
        const string user = """{"id":"6512ab34cd56ef7890123456","mobile":"+911234567890","email":"a@example.com","firstName":"Ma \"X\" de","lastName":"Up","location":"Street 5","vmId":104512,"pin":1234,"verificationToken":"123456","message":"wrong code"}""";
        foreach (var text in new[] { user, System.Text.Json.JsonSerializer.Serialize(new { body = "x", message = user }) })
        {
            var output = Redactor.Redact("login failed. (HTTP 400): " + text.Replace("\\u0022", "\\\"").Replace("\\u002B", "+"));
            foreach (var secret in new[] { "6512ab", "1234567890", "example.com", "Ma ", "Up", "Street", "104512", "1234", "123456" })
            {
                Assert.DoesNotContain(secret, output);
            }

            Assert.Contains("(HTTP 400)", output);
            Assert.Contains("wrong code", output);
        }
    }

    [Theory]
    [InlineData("No account for somebody@example.com", "somebody")]
    [InlineData("/reset?email=somebody%40example.com", "somebody")]
    [InlineData("Too many codes for +91 12345 67890", "67890")]
    [InlineData("Too many codes for 9812345678.", "98123")]
    [InlineData("connect vm ip 203.0.113.7", "203.0")]
    [InlineData("http://100.100.1.2:47989/pair?salt=AABB&clientpairingsecret=CCDD", "100.100")]
    [InlineData("http://100.100.1.2:47989/pair?salt=AABB&clientpairingsecret=CCDD", "CCDD")]
    public void Redacts_private_values_in_running_text(string text, string secret)
        => Assert.DoesNotContain(secret, Redactor.Redact(text));

    [Theory]
    [InlineData("Server GFE version: \"7.1.431.-1\"")]
    [InlineData("listening on 127.0.0.1:47812")]
    [InlineData("{\"bytesDown\":9123456789,\"minutes\":42}")]
    [InlineData("plan: Basic 8776 min left, state=Idle, status: 200")]
    [InlineData("Video stream is 1920x1080x60 (format 0x1)")]
    public void Leaves_versions_numbers_and_this_computer_alone(string text)
        => Assert.Equal(text, Redactor.Redact(text));
}
