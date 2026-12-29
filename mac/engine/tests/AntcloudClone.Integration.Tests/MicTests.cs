using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Text.Json;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.Infrastructure.Mic;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public class MicTests
{
    private static readonly TimeSpan Soon = TimeSpan.FromSeconds(5);

    /// <summary>10 ms of noise at about the given loudness, on top of a constant offset.</summary>
    private static byte[] Block(double db, short offset = 0)
    {
        var amplitude = 32768 * Math.Pow(10, db / 20);
        var samples = new short[MicGate.BlockBytes / 2];
        for (var i = 0; i < samples.Length; i++)
        {
            samples[i] = (short)(offset + (i % 2 == 0 ? amplitude : -amplitude));
        }

        return System.Runtime.InteropServices.MemoryMarshal.AsBytes(samples.AsSpan()).ToArray();
    }

    private static int Sent(MicGate gate, double db, int blocks, short offset = 0)
        => Enumerable.Range(0, blocks).Sum(_ => gate.Push(Block(db, offset)).Count);

    [Fact]
    public void Silence_is_never_sent_so_the_delay_cannot_build_up()
    {
        var gate = new MicGate();
        Assert.Equal(0, Sent(gate, -62, 1000));
        Assert.Equal(0, Sent(gate, -62, 1000, offset: 400));
    }

    [Fact]
    public void Loud_mains_hum_does_not_count_as_speech()
    {
        var gate = new MicGate();
        var sample = 0;
        var sent = 0;
        for (var block = 0; block < 1000; block++)
        {
            var hum = new short[MicGate.BlockBytes / 2];
            for (var i = 0; i < hum.Length; i++, sample++)
            {
                hum[i] = (short)(130 * Math.Sin(2 * Math.PI * 50 * sample / MicGate.SampleRate));
            }

            sent += gate.Push(System.Runtime.InteropServices.MemoryMarshal.AsBytes(hum.AsSpan()).ToArray()).Count;
        }

        Assert.Equal(0, sent);
    }

    [Fact]
    public void Speech_starts_with_what_came_just_before_it_and_ends_half_a_second_later()
    {
        var gate = new MicGate();
        Sent(gate, -62, 300);

        Assert.Equal(14, gate.Push(Block(-30)).Count);
        Assert.Equal(100, Sent(gate, -30, 100));

        var tail = Sent(gate, -62, 300);
        Assert.InRange(tail, 50, 90);
        Assert.False(gate.IsOpen);
    }

    [Fact]
    public void A_quiet_voice_over_a_quiet_room_is_heard()
    {
        var gate = new MicGate();
        Sent(gate, -80, 300);
        Assert.True(Sent(gate, -58, 20) > 0);
    }

    [Fact]
    public void Loud_surroundings_never_mute_the_voice()
    {
        var gate = new MicGate();
        Sent(gate, -40, 2000);
        Assert.True(gate.IsOpen);
        Assert.Equal(50, Sent(gate, -25, 50));
    }

    [Fact]
    public async Task Sound_reaches_the_receiver_only_while_switched_on_and_streaming()
    {
        using var receiver = new UdpClient(new IPEndPoint(IPAddress.Loopback, 0));
        var source = new FakeSource();
        using var mic = NewService(source, receiver);

        mic.SetTarget("127.0.0.1");
        Assert.Equal(UiMicStatus.Off, mic.Status);
        mic.SetOn(true);
        await Until(() => mic.Status.State == "live");
        Assert.Equal("Test mic", mic.Status.Device);

        source.Speak(Block(-30));
        var received = await receiver.ReceiveAsync().WaitAsync(Soon);
        Assert.Equal(MicGate.BlockBytes, received.Buffer.Length);
        await Until(() => mic.Status.Hearing);

        mic.SetTarget(null);
        Assert.Equal(new UiMicStatus(true, "waiting"), mic.Status);
        await Until(() => !source.IsRecording);

        mic.SetTarget("127.0.0.1");
        await Until(() => source.IsRecording);
        mic.SetOn(false);
        Assert.Equal(UiMicStatus.Off, mic.Status);
        await Until(() => !source.IsRecording);
    }

    [Fact]
    public async Task A_missing_microphone_is_reported_and_picked_up_once_it_is_there()
    {
        using var receiver = new UdpClient(new IPEndPoint(IPAddress.Loopback, 0));
        var source = new FakeSource { Fault = MicFault.NoMicrophone };
        using var mic = NewService(source, receiver);
        mic.SetTarget("127.0.0.1");
        mic.SetOn(true);
        await Until(() => mic.Status is { State: "error", Error: "noMic" });

        source.Fault = null;
        await Until(() => mic.Status.State == "live");
    }

    // macOS calls a headset "Alex's AirPods", and the log goes into the diagnostics report.
    [Fact]
    public async Task The_name_of_the_microphone_stays_out_of_the_log()
    {
        using var receiver = new UdpClient(new IPEndPoint(IPAddress.Loopback, 0));
        var log = new ConcurrentQueue<string>();
        var source = new FakeSource { Name = "Alex's AirPods" };
        using var mic = NewService(source, receiver, log.Enqueue);
        mic.SetTarget("127.0.0.1");
        mic.SetOn(true);
        await Until(() => mic.Status is { State: "live", Device: "Alex's AirPods" });

        Assert.NotEmpty(log);
        Assert.DoesNotContain(log, line => line.Contains("Alex", StringComparison.Ordinal));
    }

    [Fact]
    public async Task Quick_switching_never_opens_the_microphone_twice()
    {
        using var receiver = new UdpClient(new IPEndPoint(IPAddress.Loopback, 0));
        var source = new FakeSource();
        using var mic = NewService(source, receiver);
        mic.SetTarget("127.0.0.1");
        for (var i = 0; i < 25; i++)
        {
            mic.SetOn(true);
            mic.SetOn(false);
        }

        mic.SetOn(true);
        await Until(() => mic.Status.State == "live");
        Assert.Equal(1, source.MostAtOnce);
    }

    [Fact]
    public async Task The_key_in_the_stream_switches_the_mic_tells_the_page_and_is_remembered()
    {
        var path = Path.Combine(Path.GetTempPath(), "nova-mic-" + Guid.NewGuid().ToString("N") + ".json");
        var api = new FakeAntcloudApi { VmIp = "127.0.0.1" };
        var launcher = new FakeClientLauncher();
        var clock = new FakeClock();
        var controller = new SessionController(api, new FakeSocketSession(), launcher,
            new FakeTokenStore { Token = "old-refresh" }, clock,
            new SessionControllerOptions { PinFactory = () => 1234 });
        var settings = new HostSettingsStore(path);
        var sink = new Sink();
        using var receiver = new UdpClient(new IPEndPoint(IPAddress.Loopback, 0));
        var source = new FakeSource();
        using var mic = NewService(source, receiver);
        using var bridge = new NovaBridgeService(controller, settings,
            new HostSessionHistoryStore(path + ".history"), new HostLogBuffer(),
            new HostEnvironmentService(api, clientPath: null), new Shell(), clock, sink, mic: mic);

        await controller.LoginWithRefreshAsync();
        await controller.StartAsync(new StartSessionOptions { Settings = new StreamSettings() });
        await controller.ConnectAsync(new StreamSettings());
        launcher.Process.EmitLine("Received first video packet");
        await Until(() => controller.Snapshot.State == SessionState.Streaming);
        Assert.Empty(launcher.Process.Notes);

        launcher.Process.EmitLine("00:00:10 - SDL Info (0): Antcloud mic toggle requested");
        await Until(() => launcher.Process.Notes.SequenceEqual(["Mic on"]));
        Assert.True(source.IsRecording);
        Assert.True(new HostSettingsStore(path).Current.MicOn);
        Assert.Contains(sink.Events, e => e.Name == "settings.changed" && ((UiStreamSettings)e.Payload!).MicOn);
        Assert.Contains(sink.Events, e => e.Name == "mic.changed" && ((UiMicStatus)e.Payload!).State == "live");

        var off = await bridge.InvokeAsync("mic.set", JsonSerializer.SerializeToElement(new { on = false }));
        Assert.Equal(UiMicStatus.Off, off);
        await Until(() => launcher.Process.Notes.SequenceEqual(["Mic on", "Mic off"]));
        await Until(() => !source.IsRecording);
    }

    private static MicService NewService(FakeSource source, UdpClient receiver, Action<string>? log = null)
        => new(source, ((IPEndPoint)receiver.Client.LocalEndPoint!).Port, TimeSpan.FromMilliseconds(20), log);

    private static async Task Until(Func<bool> condition)
    {
        var deadline = DateTime.UtcNow + Soon;
        while (!condition())
        {
            Assert.True(DateTime.UtcNow < deadline, "Timed out waiting.");
            await Task.Delay(5);
        }
    }

    private sealed class FakeSource : IMicSource
    {
        private readonly BlockingCollection<byte[]> _blocks = new();
        private int _recording;

        public MicFault? Fault { get; set; }
        public string Name { get; init; } = "Test mic";
        public int MostAtOnce { get; private set; }
        public bool IsRecording => Volatile.Read(ref _recording) > 0;

        public void Speak(byte[] block) => _blocks.Add(block);

        public MicFault Record(Action<string> onOpened, Action<byte[]> onBlock, CancellationToken ct)
        {
            if (Fault is { } fault)
            {
                return fault;
            }

            MostAtOnce = Math.Max(MostAtOnce, Interlocked.Increment(ref _recording));
            try
            {
                onOpened(Name);
                foreach (var block in _blocks.GetConsumingEnumerable(ct))
                {
                    onBlock(block);
                }
            }
            catch (OperationCanceledException)
            {
                // Switched off.
            }
            finally
            {
                Interlocked.Decrement(ref _recording);
            }

            return MicFault.None;
        }
    }

    private sealed class Sink : INovaEventSink
    {
        public ConcurrentQueue<(string Name, object? Payload)> Events { get; } = new();
        public void Emit(string eventName, object? payload) => Events.Enqueue((eventName, payload));
    }

    private sealed class Shell : INativeShell
    {
        public void OpenPlans() { }
        public void OpenSignup() { }
        public void OpenSupport() { }
        public void OpenUpdate() { }
        public void OpenLinkSignIn(string url) { }
        public void OpenMicSettings(bool access) { }
        public void ShowStream() { }
        public void ShowInFolder(string path) { }
        public void Minimize() { }
        public void Maximize() { }
        public void Close() { }
        public Task<UiClipboardResult> PasteClipboardAsync(string? text, CancellationToken ct = default)
            => Task.FromResult(new UiClipboardResult());
    }
}
