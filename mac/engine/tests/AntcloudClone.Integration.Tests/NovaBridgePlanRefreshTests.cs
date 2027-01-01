using System.Text.Json;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public class NovaBridgePlanRefreshTests
{
    private sealed class Sink : INovaEventSink
    {
        private readonly List<(string Event, object? Payload)> _events = new();

        public IReadOnlyList<(string Event, object? Payload)> Events
        {
            get
            {
                lock (_events)
                {
                    return _events.ToList();
                }
            }
        }

        public void Emit(string eventName, object? payload)
        {
            lock (_events)
            {
                _events.Add((eventName, payload));
            }
        }
    }

    private sealed class FakeShell : INativeShell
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
            => Task.FromResult(new UiClipboardResult { Ok = false });
    }

    [Fact]
    public async Task Session_current_does_not_wait_for_the_background_plan_refresh()
    {
        var api = new FakeAntcloudApi();
        var socket = new FakeSocketSession();
        var controllerClock = new FakeClock { UtcNow = new DateTimeOffset(2026, 10, 27, 18, 0, 0, TimeSpan.Zero) };
        var bridgeClock = new FakeClock { UtcNow = controllerClock.UtcNow };
        var controller = new SessionController(
            api,
            socket,
            new FakeClientLauncher(),
            new FakeTokenStore { Token = "old-refresh" },
            controllerClock,
            new SessionControllerOptions { PinFactory = () => 1234 });
        var id = Guid.NewGuid().ToString("N");
        var settingsPath = Path.Combine(Path.GetTempPath(), "nova-plan-refresh-" + id + ".json");
        var historyPath = Path.Combine(Path.GetTempPath(), "nova-plan-refresh-history-" + id + ".json");
        var sink = new Sink();
        var bridge = new NovaBridgeService(
            controller,
            new HostSettingsStore(settingsPath),
            new HostSessionHistoryStore(historyPath),
            new HostLogBuffer(),
            new HostEnvironmentService(api, clientPath: null),
            new FakeShell(),
            bridgeClock,
            sink);
        try
        {
            await controller.LoginWithRefreshAsync();
            Assert.Contains(sink.Events, e => e.Event == "session.planChanged");
            api.GetMeUser = new AccountUser
            {
                CurrentPlan = "Supultimate",
                SubscriptionStatus = "paid",
                TotalTimeMonth = 9000,
                TimeUsedMonth = 100
            };
            api.GetMeStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            api.GetMeGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            controllerClock.UtcNow = controllerClock.UtcNow.AddHours(7);

            var answer = await bridge.InvokeAsync("session.current", null).WaitAsync(TimeSpan.FromSeconds(5));

            using (var document = JsonDocument.Parse(JsonSerializer.Serialize(answer, HostJson.Options)))
            {
                Assert.Equal(8776, document.RootElement.GetProperty("plan").GetProperty("leftMinutes").GetInt32());
            }

            await api.GetMeStarted.Task.WaitAsync(TimeSpan.FromSeconds(5));
            Assert.False(api.GetMeGate.Task.IsCompleted);
            api.GetMeGate.SetResult();
            // The pages hear about it a moment after the plan itself has changed.
            await Wait.UntilAsync(() => sink.Events.Any(e =>
                e.Event == "session.planChanged" &&
                JsonSerializer.Serialize(e.Payload, HostJson.Options).Contains("\"leftMinutes\":8900", StringComparison.Ordinal)));
            Assert.Equal(8900, controller.Plan?.LeftMinutes);

            var reads = api.GetMeCalls;
            await bridge.InvokeAsync("session.current", null);
            await Task.Delay(50);
            Assert.Equal(reads, api.GetMeCalls);
        }
        finally
        {
            bridge.Dispose();
            foreach (var path in new[] { settingsPath, historyPath })
            {
                if (File.Exists(path))
                {
                    File.Delete(path);
                }
            }
        }
    }
}
