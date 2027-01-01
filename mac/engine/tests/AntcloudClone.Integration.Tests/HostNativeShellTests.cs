using System.Text.Json;
using AntcloudClone.Host;

namespace AntcloudClone.Integration.Tests;

public sealed class HostNativeShellTests
{
    private sealed class FakeHost
    {
        public List<(string Method, JsonElement Payload)> Calls { get; } = new();
        public Func<string, object?> Answer { get; set; } = _ => null;

        public Task<JsonElement?> CallAsync(string method, object? payload, CancellationToken ct)
        {
            Calls.Add((method, JsonSerializer.SerializeToElement(payload)));
            var answer = Answer(method);
            return Task.FromResult(answer is null ? (JsonElement?)null : JsonSerializer.SerializeToElement(answer));
        }
    }

    [Theory]
    [InlineData("ready")]
    [InlineData("low")]
    [InlineData("failed")]
    [InlineData("lost")]
    [InlineData("done")]
    [InlineData("turnoff")]
    [InlineData("test")]
    public async Task Every_alert_reaches_the_mac_app_with_a_title_and_a_body(string kind)
    {
        var host = new FakeHost { Answer = _ => new { ok = true } };

        Assert.True(await new HostNativeShell(host.CallAsync).NotifyAsync(kind));

        var (method, payload) = Assert.Single(host.Calls);
        Assert.Equal("notify", method);
        Assert.Equal(kind, payload.GetProperty("kind").GetString());
        Assert.NotEmpty(payload.GetProperty("title").GetString()!);
        Assert.NotEmpty(payload.GetProperty("body").GetString()!);
    }

    [Fact]
    public async Task An_alert_the_mac_refused_is_reported_as_not_sent()
    {
        var host = new FakeHost { Answer = _ => new { ok = false } };
        Assert.False(await new HostNativeShell(host.CallAsync).NotifyAsync("test"));
        Assert.False(await new HostNativeShell(host.CallAsync).NotifyAsync("something else"));
        Assert.Single(host.Calls);
    }

    [Fact]
    public async Task An_alert_survives_a_failing_mac_app()
    {
        var errors = new List<string>();
        var shell = new HostNativeShell((_, _, _) => throw new InvalidOperationException("gone"), errors.Add);
        Assert.False(await shell.NotifyAsync("test"));
        Assert.Contains("gone", Assert.Single(errors));
    }

    [Fact]
    public async Task Given_text_goes_to_the_stream_and_the_stream_is_shown()
    {
        var host = new FakeHost();
        var typed = new List<string>();
        var shell = new HostNativeShell(host.CallAsync, typeText: text =>
        {
            typed.Add(text);
            return Task.FromResult(true);
        });

        Assert.True((await shell.PasteClipboardAsync("hello")).Ok);
        Assert.Equal("hello", Assert.Single(typed));
        Assert.Equal("window.showStream", Assert.Single(host.Calls).Method);
    }

    [Fact]
    public async Task Without_given_text_the_mac_clipboard_is_used()
    {
        var host = new FakeHost { Answer = method => method == "clipboard.read" ? new { text = "copied" } : null };
        var typed = new List<string>();
        var shell = new HostNativeShell(host.CallAsync, typeText: text =>
        {
            typed.Add(text);
            return Task.FromResult(true);
        });

        Assert.True((await shell.PasteClipboardAsync(null)).Ok);
        Assert.Equal("copied", Assert.Single(typed));
    }

    [Fact]
    public async Task Refused_text_tells_the_owner_to_open_the_full_stream()
    {
        var host = new FakeHost();
        var shell = new HostNativeShell(host.CallAsync, typeText: _ => Task.FromResult(false));

        var refused = await shell.PasteClipboardAsync("hello");

        Assert.False(refused.Ok);
        Assert.Equal(
            "Open the stream in its full size first, then send the text.",
            refused.Message);
        Assert.DoesNotContain(host.Calls, call => call.Method == "window.showStream");
    }

    [Fact]
    public async Task Text_is_refused_without_a_stream_or_without_text()
    {
        var host = new FakeHost();
        var shell = new HostNativeShell(host.CallAsync, typeText: _ => Task.FromResult(false));

        var noStream = await shell.PasteClipboardAsync("hello");
        Assert.False(noStream.Ok);
        Assert.Contains("stream", noStream.Message);
        Assert.False((await shell.PasteClipboardAsync("  ")).Ok);
        Assert.DoesNotContain(host.Calls, call => call.Method == "window.showStream");
    }
}
