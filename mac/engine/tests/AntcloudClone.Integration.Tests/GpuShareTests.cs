using System.Net;
using System.Text;
using System.Text.Json;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Gpu;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.Infrastructure.Tailscale;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public sealed class GpuShareTests : IDisposable
{
    private readonly string _directory =
        Path.Combine(Path.GetTempPath(), "nova-gpu-" + Guid.NewGuid().ToString("N"));

    public GpuShareTests()
    {
        Directory.CreateDirectory(_directory);
    }

    public void Dispose()
    {
        try
        {
            if (Directory.Exists(_directory))
            {
                Directory.Delete(_directory, recursive: true);
            }
        }
        catch
        {
            // Best effort on cleanup.
        }
    }

    private sealed class FakeGpu : IGpuLink
    {
        public bool IsConnected { get; set; } = true;
        public DateTime StartedAt { get; set; } = DateTime.MinValue;
        public GpuFetchResult Result { get; set; } = new(GpuFetchStatus.Ok, new GpuInfo([], []));
        public Func<CancellationToken, Task<GpuFetchResult>>? OnGet { get; set; }
        public int Calls;

        public Task<GpuFetchResult> GetAsync(CancellationToken ct)
        {
            Interlocked.Increment(ref Calls);
            return OnGet is null ? Task.FromResult(Result) : OnGet(ct);
        }
    }

    private sealed class StubHandler : HttpMessageHandler
    {
        public Func<HttpRequestMessage, HttpResponseMessage>? OnSend { get; set; }
        public HttpRequestMessage? Last { get; private set; }
        public int Calls;

        protected override Task<HttpResponseMessage> SendAsync(
            HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Interlocked.Increment(ref Calls);
            Last = request;
            return Task.FromResult(OnSend!(request));
        }
    }

    private GpuShareService Create(FakeGpu link, string? folder = null, Action<string>? log = null)
    {
        return new GpuShareService(link, log, folder ?? _directory)
        {
            AnswerReuse = TimeSpan.Zero,
            BackgroundEvery = TimeSpan.FromHours(1),
            BusyPollEvery = TimeSpan.FromHours(1)
        };
    }

    private void WriteLocal(string json, DateTime at)
    {
        var path = Path.Combine(_directory, "gpu.json");
        File.WriteAllText(path, json);
        File.SetLastWriteTimeUtc(path, at);
    }

    private static async Task Until(Func<bool> condition, int timeoutMs = 3000)
    {
        var end = Environment.TickCount64 + timeoutMs;
        while (!condition())
        {
            if (Environment.TickCount64 > end)
            {
                throw new Xunit.Sdk.XunitException("Timed out waiting for a condition.");
            }

            await Task.Delay(10);
        }
    }

    private static readonly GpuInfo SampleInfo = new(
        [new GpuCard("NVIDIA RTX 4090", 24576, 1200, 3)],
        [
            new GpuProgram("ollama", "Ollama", 11434, true, false, ["llama3.2:3b"]),
            new GpuProgram("comfyui", "ComfyUI", 8188, true, true, []),
            new GpuProgram("jupyter", "Jupyter", 8888, true, true, []),
            new GpuProgram("webui", "Stable Diffusion WebUI", 7860, false, true, [])
        ]);

    [Fact]
    public void Switch_file_follows_the_setting_and_agrees_at_start_up()
    {
        var link = new FakeGpu();
        var marker = Path.Combine(_directory, "gpu-on");
        using var service = Create(link);
        Assert.False(File.Exists(marker));

        service.SetEnabled(true);
        Assert.True(File.Exists(marker));
        Assert.True(service.IsOn);

        service.SetEnabled(false);
        Assert.False(File.Exists(marker));
        Assert.False(service.IsOn);

        // A file left behind while the setting is off is removed at start-up.
        File.WriteAllText(marker, "on\n");
        using (var again = Create(link))
        {
            again.SetEnabled(false);
            Assert.False(File.Exists(marker));
        }

        // A setting that is on writes the file at start-up.
        using (var on = Create(link))
        {
            on.SetEnabled(true);
            Assert.True(File.Exists(marker));
        }
    }

    [Fact]
    public async Task Switch_file_that_cannot_be_written_leaves_state_honest_and_tells_the_user()
    {
        var blocked = Path.Combine(_directory, "not-a-folder");
        File.WriteAllText(blocked, "x");
        var notes = new List<string>();
        var link = new FakeGpu();
        using var service = Create(link, blocked);
        service.Note = notes.Add;

        service.SetEnabled(true);

        Assert.False(service.IsOn);
        var status = await service.StatusAsync();
        Assert.False(status.On);
        Assert.Equal("off", status.State);
        Assert.False(status.Busy);
        Assert.Empty(status.Gpus);
        Assert.Empty(status.Programs);
        Assert.Equal(0, link.Calls);
        var note = Assert.Single(notes);
        Assert.False(string.IsNullOrWhiteSpace(note));
        Assert.DoesNotContain("0x", note);
    }

    [Fact]
    public async Task States_follow_switch_session_and_link()
    {
        var link = new FakeGpu();
        using var service = Create(link);

        var off = await service.StatusAsync();
        Assert.False(off.On);
        Assert.Equal("off", off.State);
        Assert.Equal(0, link.Calls);

        service.SetEnabled(true);
        service.OnState(SessionState.LoggedOut);
        var pcOff = await service.StatusAsync();
        Assert.True(pcOff.On);
        Assert.Equal("pcOff", pcOff.State);
        Assert.Equal(0, link.Calls);

        link.IsConnected = false;
        service.OnState(SessionState.Streaming);
        var linkOff = await service.StatusAsync();
        Assert.Equal("linkOff", linkOff.State);
        Assert.Equal(0, link.Calls);

        link.IsConnected = true;
        link.Result = new GpuFetchResult(GpuFetchStatus.HelperOld);
        var old = await service.StatusAsync();
        Assert.Equal("oldHelper", old.State);
        Assert.Empty(old.Programs);

        link.Result = new GpuFetchResult(GpuFetchStatus.Ok, SampleInfo);
        service.PortProbe = _ => Task.FromResult(true);
        var ready = await service.StatusAsync();
        Assert.Equal("ready", ready.State);
        Assert.True(ready.On);
        Assert.Single(ready.Gpus);
        Assert.Equal(4, ready.Programs.Count);
    }

    [Fact]
    public async Task Ready_merges_pc_info_with_local_file_and_open_ports()
    {
        var link = new FakeGpu { Result = new GpuFetchResult(GpuFetchStatus.Ok, SampleInfo) };
        var open = new HashSet<int> { 21434, 8188, 27860 };
        using var service = Create(link);
        service.PortProbe = port => Task.FromResult(open.Contains(port));
        service.SetEnabled(true);
        service.OnState(SessionState.Streaming);
        var now = DateTime.UtcNow;
        WriteLocal(
            "{\"on\":true,\"busy\":false,\"future\":1,\"programs\":[" +
            "{\"id\":\"ollama\",\"localPort\":21434,\"error\":\"\"}," +
            "{\"id\":\"comfyui\",\"localPort\":8188,\"error\":\"\"}," +
            "{\"id\":\"jupyter\",\"localPort\":0,\"error\":\"portTaken\"}," +
            "{\"id\":\"webui\",\"localPort\":27860,\"error\":\"\"}]}",
            now.AddSeconds(-10));

        var status = await service.StatusAsync();
        Assert.Equal("ready", status.State);
        Assert.True(status.On);
        Assert.False(status.Busy);
        var card = Assert.Single(status.Gpus);
        Assert.Equal("NVIDIA RTX 4090", card.Name);
        Assert.Equal(24576, card.MemoryMB);
        Assert.Equal(1200, card.UsedMB);
        Assert.Equal(3, card.BusyPercent);

        var ollama = status.Programs.Single(p => p.Id == "ollama");
        Assert.Equal("http://127.0.0.1:21434", ollama.Address);
        Assert.Null(ollama.Error);
        Assert.Equal("llama3.2:3b", Assert.Single(ollama.Models));
        Assert.False(ollama.Web);

        var comfy = status.Programs.Single(p => p.Id == "comfyui");
        Assert.Equal("http://127.0.0.1:8188", comfy.Address);
        Assert.True(comfy.Web);

        var jupyter = status.Programs.Single(p => p.Id == "jupyter");
        Assert.Null(jupyter.Address);
        Assert.Equal("portTaken", jupyter.Error);

        var webui = status.Programs.Single(p => p.Id == "webui");
        Assert.Null(webui.Address);
        Assert.Null(webui.Error);

        var json = JsonSerializer.Serialize(status, HostJson.Options);
        Assert.Contains("\"memoryMB\":24576", json);
        Assert.Contains("\"busyPercent\":3", json);
        Assert.Contains("\"usedMB\":1200", json);
        Assert.Contains("\"address\":\"http://127.0.0.1:21434\"", json);
        Assert.Contains("\"error\":\"portTaken\"", json);
        Assert.Contains("\"on\":true", json);
        Assert.Contains("\"state\":\"ready\"", json);
    }

    [Fact]
    public async Task First_turn_off_check_during_a_link_gap_keeps_busy_gpu_work_alive()
    {
        var link = new FakeGpu();
        using var service = Create(link);
        WriteLocal("""{"on":true,"busy":true,"programs":[]}""", DateTime.UtcNow);
        service.SetEnabled(true);
        service.OnState(SessionState.KeepAlive);
        Assert.True((await service.StatusAsync()).Busy);

        link.IsConnected = false;
        Assert.True(service.Busy);
        service.LinkGrace = TimeSpan.FromMilliseconds(-1);
        Assert.False(service.Busy);
    }

    [Fact]
    public async Task Busy_comes_from_gpu_json_and_ends_when_stale_or_link_is_lost()
    {
        var link = new FakeGpu { Result = new GpuFetchResult(GpuFetchStatus.Ok, SampleInfo) };
        using var service = Create(link);
        service.PortProbe = _ => Task.FromResult(true);
        service.SetEnabled(true);
        service.OnState(SessionState.Streaming);

        var now = DateTime.UtcNow;
        WriteLocal("{\"on\":true,\"busy\":true,\"programs\":[]}", now.AddSeconds(-10));
        var status = await service.StatusAsync();
        Assert.True(status.Busy);
        Assert.True(service.Busy);

        // A newer status file means a new link: the old gpu.json no longer counts.
        link.StartedAt = now.AddSeconds(1);
        Assert.False(service.Busy);
        var stale = await service.StatusAsync();
        Assert.False(stale.Busy);

        // The link being away also means not busy.
        WriteLocal("{\"on\":true,\"busy\":true,\"programs\":[]}", now.AddSeconds(5));
        await service.StatusAsync();
        Assert.True(service.Busy);
        // One missed answer does not end the work, a link that stays away does.
        link.IsConnected = false;
        Assert.True(service.Busy);
        service.LinkGrace = TimeSpan.FromMilliseconds(-1);
        Assert.False(service.Busy);
        link.IsConnected = true;

        // Work that began a moment ago counts at once, without a new look at the status.
        WriteLocal("{\"on\":true,\"busy\":false,\"programs\":[]}", now.AddSeconds(6));
        Assert.False(service.Busy);
        WriteLocal("{\"on\":true,\"busy\":true,\"programs\":[]}", now.AddSeconds(7));
        Assert.True(service.Busy);

        service.OnState(SessionState.KeepAlive);
        service.SetEnabled(false);
        Assert.False(service.Busy);
    }

    [Theory]
    [InlineData("")]
    [InlineData("{")]
    [InlineData("[]")]
    [InlineData("{\"busy\":\"yes\"}")]
    [InlineData("{\"busy\":1}")]
    [InlineData("{\"on\":\"true\",\"busy\":true}")]
    [InlineData("{\"busy\":true,\"programs\":\"none\"}")]
    public async Task Bad_gpu_json_is_treated_as_not_open_yet(string text)
    {
        var link = new FakeGpu { Result = new GpuFetchResult(GpuFetchStatus.Ok, SampleInfo) };
        using var service = Create(link);
        service.PortProbe = _ => Task.FromResult(true);
        service.SetEnabled(true);
        service.OnState(SessionState.Streaming);
        var now = DateTime.UtcNow;
        WriteLocal(text, now.AddSeconds(-10));

        var status = await service.StatusAsync();
        Assert.Equal("ready", status.State);
        Assert.False(status.Busy);
        Assert.False(service.Busy);
        Assert.All(status.Programs, program =>
        {
            Assert.Null(program.Address);
            Assert.Null(program.Error);
        });
    }

    [Fact]
    public async Task Gpu_json_over_64_kb_and_missing_file_are_treated_as_not_open_yet()
    {
        var link = new FakeGpu { Result = new GpuFetchResult(GpuFetchStatus.Ok, SampleInfo) };
        using var service = Create(link);
        service.PortProbe = _ => Task.FromResult(true);
        service.SetEnabled(true);
        service.OnState(SessionState.Streaming);
        var now = DateTime.UtcNow;

        var missing = await service.StatusAsync();
        Assert.Equal("ready", missing.State);
        Assert.False(missing.Busy);
        Assert.All(missing.Programs, program => Assert.Null(program.Address));

        var filler = new string('x', 65 * 1024);
        WriteLocal("{\"busy\":true,\"pad\":\"" + filler + "\",\"programs\":[]}", now.AddSeconds(-10));
        var big = await service.StatusAsync();
        Assert.Equal("ready", big.State);
        Assert.False(big.Busy);
        Assert.False(service.Busy);
    }

    [Fact]
    public async Task Answer_is_reused_for_three_seconds_then_asked_again()
    {
        var link = new FakeGpu { Result = new GpuFetchResult(GpuFetchStatus.Ok, SampleInfo) };
        using var service = new GpuShareService(link, null, _directory)
        {
            BackgroundEvery = TimeSpan.FromHours(1),
            BusyPollEvery = TimeSpan.FromHours(1)
        };
        service.PortProbe = _ => Task.FromResult(true);
        service.SetEnabled(true);
        service.OnState(SessionState.Streaming);
        await Until(() => link.Calls >= 1);
        await Task.Delay(40);

        var calls = link.Calls;
        await service.StatusAsync();
        await service.StatusAsync();
        Assert.Equal(calls, link.Calls);

        service.AnswerReuse = TimeSpan.FromMilliseconds(40);
        await Task.Delay(80);
        await service.StatusAsync();
        Assert.True(link.Calls > calls);
    }

    [Fact]
    public async Task Background_asks_only_while_on_session_runs_and_link_connected()
    {
        var link = new FakeGpu { Result = new GpuFetchResult(GpuFetchStatus.Ok, SampleInfo) };
        using var service = new GpuShareService(link, null, _directory)
        {
            AnswerReuse = TimeSpan.Zero,
            BackgroundEvery = TimeSpan.FromMilliseconds(60),
            BusyPollEvery = TimeSpan.FromMilliseconds(15)
        };
        service.PortProbe = _ => Task.FromResult(true);

        service.OnState(SessionState.Streaming);
        await Task.Delay(120);
        Assert.Equal(0, link.Calls);

        service.SetEnabled(true);
        await Until(() => link.Calls >= 2);

        link.IsConnected = false;
        await Task.Delay(30);
        var calls = link.Calls;
        await Task.Delay(150);
        Assert.Equal(calls, link.Calls);

        link.IsConnected = true;
        await Until(() => link.Calls > calls);

        service.OnState(SessionState.Idle);
        await Task.Delay(50);
        calls = link.Calls;
        await Task.Delay(150);
        Assert.Equal(calls, link.Calls);

        service.OnState(SessionState.Ready);
        await Until(() => link.Calls > calls);

        service.SetEnabled(false);
        await Task.Delay(50);
        calls = link.Calls;
        await Task.Delay(150);
        Assert.Equal(calls, link.Calls);
    }

    [Fact]
    public async Task Gpu_changed_only_when_the_record_really_changed()
    {
        var link = new FakeGpu { Result = new GpuFetchResult(GpuFetchStatus.Ok, SampleInfo) };
        var events = new List<UiGpuStatus>();
        using var service = new GpuShareService(link, null, _directory)
        {
            AnswerReuse = TimeSpan.Zero,
            BackgroundEvery = TimeSpan.FromMilliseconds(40),
            BusyPollEvery = TimeSpan.FromMilliseconds(15)
        };
        service.PortProbe = _ => Task.FromResult(true);
        service.Changed += (_, status) =>
        {
            lock (events)
            {
                events.Add(status);
            }
        };

        var now = DateTime.UtcNow;
        WriteLocal("{\"busy\":false,\"programs\":[{\"id\":\"comfyui\",\"localPort\":8188,\"error\":\"\"}]}", now.AddSeconds(-10));
        service.SetEnabled(true);
        service.OnState(SessionState.Streaming);
        await Until(() => { lock (events) { return events.Count == 1; } });
        Assert.Equal("ready", events[0].State);

        await Task.Delay(180);
        lock (events)
        {
            Assert.Single(events);
        }

        WriteLocal("{\"busy\":true,\"programs\":[{\"id\":\"comfyui\",\"localPort\":8188,\"error\":\"\"}]}", now.AddSeconds(-5));
        await Until(() => { lock (events) { return events.Count >= 2 && events[^1].Busy; } });
        await Task.Delay(150);
        int count;
        lock (events)
        {
            count = events.Count;
        }

        await Task.Delay(150);
        lock (events)
        {
            Assert.Equal(count, events.Count);
        }

        WriteLocal("{\"busy\":false,\"programs\":[{\"id\":\"comfyui\",\"localPort\":8188,\"error\":\"\"}]}", now.AddSeconds(-1));
        await Until(() => { lock (events) { return !events[^1].Busy; } });
    }

    [Fact]
    public async Task Slow_pc_answer_is_cut_off_after_the_limit()
    {
        var cancelled = false;
        var link = new FakeGpu
        {
            OnGet = async ct =>
            {
                try
                {
                    await Task.Delay(TimeSpan.FromSeconds(30), ct);
                }
                catch (OperationCanceledException)
                {
                    cancelled = true;
                    throw;
                }

                return new GpuFetchResult(GpuFetchStatus.Ok, SampleInfo);
            }
        };
        using var service = Create(link);
        service.RequestLimit = TimeSpan.FromMilliseconds(80);
        service.SetEnabled(true);
        service.OnState(SessionState.Streaming);

        var started = Environment.TickCount64;
        var status = await service.StatusAsync();
        var elapsed = Environment.TickCount64 - started;
        Assert.Equal("linkOff", status.State);
        Assert.True(elapsed < 2000);
        await Until(() => cancelled);
    }

    [Fact]
    public async Task Turning_sharing_off_during_the_port_check_cancels_open()
    {
        var link = new FakeGpu { Result = new GpuFetchResult(GpuFetchStatus.Ok, SampleInfo) };
        using var service = Create(link);
        var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var finish = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        service.PortProbe = _ =>
        {
            entered.TrySetResult();
            return finish.Task;
        };
        var opened = new List<string>();
        service.OpenUrl = opened.Add;
        WriteLocal("""{"on":true,"programs":[{"id":"comfyui","localPort":8188}]}""", DateTime.UtcNow);
        service.SetEnabled(true);
        service.OnState(SessionState.Streaming);
        var opening = service.OpenAsync("comfyui");
        await entered.Task.WaitAsync(TimeSpan.FromSeconds(3));
        service.SetEnabled(false);
        finish.SetResult(true);
        await Assert.ThrowsAsync<NovaBridgeException>(() => opening);
        Assert.Empty(opened);
    }

    [Fact]
    public async Task Open_opens_only_known_web_programs_that_run_with_an_open_address()
    {
        var link = new FakeGpu { Result = new GpuFetchResult(GpuFetchStatus.Ok, SampleInfo) };
        var open = new HashSet<int> { 21434, 8188, 27860, 9999 };
        var opened = new List<string>();
        using var service = Create(link);
        service.PortProbe = port => Task.FromResult(open.Contains(port));
        service.OpenUrl = opened.Add;
        service.SetEnabled(true);
        service.OnState(SessionState.Streaming);
        var now = DateTime.UtcNow;
        WriteLocal(
            "{\"on\":true,\"busy\":false,\"programs\":[" +
            "{\"id\":\"ollama\",\"localPort\":21434,\"error\":\"\"}," +
            "{\"id\":\"comfyui\",\"localPort\":8188,\"error\":\"\"}," +
            "{\"id\":\"webui\",\"localPort\":27860,\"error\":\"\"}," +
            "{\"id\":\"jupyter\",\"localPort\":0,\"error\":\"portTaken\"}," +
            "{\"id\":\"surprise\",\"localPort\":9999,\"error\":\"\"}]}",
            now.AddSeconds(-10));

        await service.OpenAsync("comfyui");
        Assert.Equal("http://127.0.0.1:8188", Assert.Single(opened));

        await Assert.ThrowsAsync<NovaBridgeException>(() => service.OpenAsync("ollama"));
        await Assert.ThrowsAsync<NovaBridgeException>(() => service.OpenAsync("surprise"));
        await Assert.ThrowsAsync<NovaBridgeException>(() => service.OpenAsync("not-a-program"));
        await Assert.ThrowsAsync<NovaBridgeException>(() => service.OpenAsync("webui"));
        await Assert.ThrowsAsync<NovaBridgeException>(() => service.OpenAsync("jupyter"));
        Assert.Single(opened);

        // The port is closed: the address is no longer offered.
        open.Remove(8188);
        var closed = await Assert.ThrowsAsync<NovaBridgeException>(() => service.OpenAsync("comfyui"));
        Assert.DoesNotContain("8188", closed.Message);
        Assert.Single(opened);

        open.Add(8188);
        service.SetEnabled(false);
        await Assert.ThrowsAsync<NovaBridgeException>(() => service.OpenAsync("comfyui"));
        Assert.Single(opened);
    }

    [Fact]
    public void GpuShare_setting_defaults_to_false_and_is_kept_over_the_store()
    {
        var path = Path.Combine(_directory, "settings.json");
        var store = new HostSettingsStore(path);
        Assert.False(store.Current.GpuShare);

        store.ApplyPatch(JsonSerializer.SerializeToElement(new { gpuShare = true }));
        Assert.True(store.Current.GpuShare);
        Assert.True(new HostSettingsStore(path).Current.GpuShare);

        store.ApplyPatch(JsonSerializer.SerializeToElement(new { gpuShare = false }));
        Assert.False(store.Current.GpuShare);
        Assert.False(new HostSettingsStore(path).Current.GpuShare);
    }

    [Fact]
    public async Task Http_link_asks_gpu_with_the_link_header_and_reads_defensively()
    {
        var handler = new StubHandler
        {
            OnSend = request =>
            {
                var models = string.Join(",", Enumerable.Range(0, 40).Select(i => "\"m" + i + "\""));
                var body = "{\"unknown\":1,\"gpus\":[" +
                           "{\"name\":\"NVIDIA RTX 4090\",\"memoryMB\":24576,\"usedMB\":1200,\"busyPercent\":3}," +
                           "{\"name\":\"broken\",\"memoryMB\":\"many\"}," +
                           "{\"memoryMB\":100}," +
                           "\"nope\"]," +
                           "\"programs\":[" +
                           "{\"id\":\"ollama\",\"name\":\"Ollama\",\"port\":11434,\"running\":true,\"web\":false,\"models\":[" + models + "]}," +
                           "{\"id\":\"comfyui\",\"name\":\"ComfyUI\",\"port\":8188,\"running\":true,\"web\":true,\"models\":[]}," +
                           "{\"name\":\"no id\"}," +
                           "{\"id\":\"lmstudio\",\"name\":\"LM Studio\",\"port\":1234,\"running\":\"yes\",\"web\":false,\"models\":\"none\"}]}";
                return new HttpResponseMessage(HttpStatusCode.OK)
                {
                    Content = new StringContent(body, Encoding.UTF8, "application/json")
                };
            }
        };
        var link = new HttpGpuLink(
            () => new AntcloudLinkStatus(AntcloudLinkStatus.Connected, null), handler);
        Assert.True(link.IsConnected);

        var result = await link.GetAsync(CancellationToken.None);
        Assert.Equal(GpuFetchStatus.Ok, result.Status);
        Assert.NotNull(result.Info);
        Assert.Equal("/gpu", handler.Last!.RequestUri!.AbsolutePath);
        Assert.Contains("1", handler.Last.Headers.GetValues("X-Antcloud-Link"));

        var card = Assert.Single(result.Info!.Gpus);
        Assert.Equal("NVIDIA RTX 4090", card.Name);
        Assert.Equal(24576, card.MemoryMB);
        Assert.Equal(1200, card.UsedMB);
        Assert.Equal(3, card.BusyPercent);

        Assert.Equal(3, result.Info.Programs.Count);
        var ollama = result.Info.Programs.Single(p => p.Id == "ollama");
        Assert.Equal(30, ollama.Models.Count);
        Assert.Equal("m0", ollama.Models[0]);
        var lm = result.Info.Programs.Single(p => p.Id == "lmstudio");
        Assert.False(lm.Running);
        Assert.Empty(lm.Models);
    }

    [Fact]
    public async Task Http_link_reports_old_helper_and_failures()
    {
        var status = HttpStatusCode.NotFound;
        var body = "{}";
        var handler = new StubHandler
        {
            OnSend = _ => new HttpResponseMessage(status)
            {
                Content = new StringContent(body, Encoding.UTF8, "application/json")
            }
        };
        var link = new HttpGpuLink(
            () => new AntcloudLinkStatus(AntcloudLinkStatus.Connected, null), handler);

        Assert.Equal(GpuFetchStatus.HelperOld, (await link.GetAsync(CancellationToken.None)).Status);

        status = HttpStatusCode.InternalServerError;
        Assert.Equal(GpuFetchStatus.Failed, (await link.GetAsync(CancellationToken.None)).Status);

        status = HttpStatusCode.OK;
        body = "{\"gpus\":";
        Assert.Equal(GpuFetchStatus.Failed, (await link.GetAsync(CancellationToken.None)).Status);

        body = "[]";
        Assert.Equal(GpuFetchStatus.Failed, (await link.GetAsync(CancellationToken.None)).Status);
    }

    private sealed class Shell : INativeShell
    {
        public List<string> Opened { get; } = [];
        public void OpenPlans() { }
        public void OpenSignup() { }
        public void OpenSupport() { }
        public void OpenUpdate() { }
        public void OpenLinkSignIn(string url) => Opened.Add(url);
        public void OpenMicSettings(bool access) { }
        public void ShowStream() { }
        public void ShowInFolder(string path) { }
        public void Minimize() { }
        public void Maximize() { }
        public void Close() { }
        public Task<UiClipboardResult> PasteClipboardAsync(string? text, CancellationToken ct = default)
            => Task.FromResult(new UiClipboardResult());
    }

    private sealed class Sink : INovaEventSink
    {
        public List<(string Name, object? Payload)> Events { get; } = [];

        public void Emit(string eventName, object? payload)
        {
            lock (Events)
            {
                Events.Add((eventName, payload));
            }
        }
    }

    [Fact]
    public async Task Bridge_gpu_status_open_and_settings_wire_up()
    {
        var api = new FakeAntcloudApi();
        var clock = new FakeClock();
        var controller = new SessionController(
            api, new FakeSocketSession(), new FakeClientLauncher(), new FakeTokenStore(), clock);
        var shell = new Shell();
        var sink = new Sink();
        var folder = Path.Combine(_directory, "link-client");
        Directory.CreateDirectory(folder);
        var link = new FakeGpu();
        using var gpu = new GpuShareService(link, null, folder)
        {
            AnswerReuse = TimeSpan.Zero,
            BackgroundEvery = TimeSpan.FromHours(1),
            BusyPollEvery = TimeSpan.FromHours(1)
        };
        gpu.PortProbe = _ => Task.FromResult(true);
        var settings = new HostSettingsStore(Path.Combine(_directory, "bridge-settings.json"));
        var bridge = new NovaBridgeService(
            controller,
            settings,
            new HostSessionHistoryStore(Path.Combine(_directory, "history.json")),
            new HostLogBuffer(),
            new HostEnvironmentService(api, clientPath: null),
            shell,
            clock,
            sink,
            gpu: gpu);
        using var disposable = bridge;

        var marker = Path.Combine(folder, "gpu-on");
        var off = Assert.IsType<UiGpuStatus>(await bridge.InvokeAsync("gpu.status", null));
        Assert.False(off.On);
        Assert.Equal("off", off.State);
        Assert.False(File.Exists(marker));
        Assert.Equal(0, link.Calls);

        var updated = Assert.IsType<UiStreamSettings>(
            await bridge.InvokeAsync("settings.set", JsonSerializer.SerializeToElement(new { gpuShare = true })));
        Assert.True(updated.GpuShare);
        Assert.True(File.Exists(marker));

        var pcOff = Assert.IsType<UiGpuStatus>(await bridge.InvokeAsync("gpu.status", null));
        Assert.True(pcOff.On);
        Assert.Equal("pcOff", pcOff.State);
        lock (sink.Events)
        {
            Assert.Contains(sink.Events, item => item.Name == "gpu.changed");
        }

        var refused = await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync("gpu.open", JsonSerializer.SerializeToElement(new { id = "comfyui" })));
        Assert.False(string.IsNullOrWhiteSpace(refused.Message));
        Assert.DoesNotContain("0x", refused.Message);

        var notWeb = await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync("gpu.open", JsonSerializer.SerializeToElement(new { id = "ollama" })));
        Assert.False(string.IsNullOrWhiteSpace(notWeb.Message));

        await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync("gpu.open", JsonSerializer.SerializeToElement(new { })));

        await bridge.InvokeAsync("settings.set", JsonSerializer.SerializeToElement(new { gpuShare = false }));
        Assert.False(File.Exists(marker));
        var backOff = Assert.IsType<UiGpuStatus>(await bridge.InvokeAsync("gpu.status", null));
        Assert.False(backOff.On);
        Assert.Equal("off", backOff.State);

        var unconfigured = await Assert.ThrowsAsync<NovaBridgeException>(
            () => bridge.InvokeAsync("gpu.open", JsonSerializer.SerializeToElement(new { id = "comfyui" })));
        Assert.False(string.IsNullOrWhiteSpace(unconfigured.Message));
    }
}
