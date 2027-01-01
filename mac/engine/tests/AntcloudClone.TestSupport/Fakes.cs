using System.Diagnostics;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;

namespace AntcloudClone.TestSupport;

public sealed class FakeAntcloudApi : IAntcloudApi
{
    public RefreshResult RefreshResult { get; set; } = new("access-token", "rotated-refresh");
    public AccountUser User { get; set; } = new()
    {
        CurrentPlan = "Supultimate",
        SubscriptionStatus = "paid",
        TotalTimeMonth = 9000,
        TimeUsedMonth = 224,
        Resolution = "2160"
    };

    public string VmIp { get; set; } = "203.0.113.143";
    public ServiceVersion Version { get; set; } = new("0.015", true);
    public Queue<bool> VmAuthResults { get; } = new();
    public bool VmAuthDefault { get; set; } = true;
    public Queue<bool> ConnectionResults { get; } = new();
    public bool ConnectionDefault { get; set; } = true;
    public TaskCompletionSource? RefreshStarted { get; set; }
    public TaskCompletionSource? RefreshGate { get; set; }
    public TaskCompletionSource? LoginStarted { get; set; }
    public TaskCompletionSource? LoginGate { get; set; }
    public TaskCompletionSource? GetMeStarted { get; set; }
    public TaskCompletionSource? GetMeGate { get; set; }
    public Exception? GetMeException { get; set; }
    public AccountUser? GetMeUser { get; set; }
    public TaskCompletionSource? CheckConnectionGate { get; set; }
    public Exception? CheckConnectionException { get; set; }
    public TaskCompletionSource? GetVmIpStarted { get; set; }
    public TaskCompletionSource? GetVmIpGate { get; set; }
    public DateTimeOffset Realtime { get; set; } = new(2026, 10, 27, 18, 0, 0, TimeSpan.Zero);

    public int RefreshCalls { get; private set; }
    public int LoginCalls { get; private set; }
    public int GetMeCalls { get; private set; }
    public int GetVmIpCalls { get; private set; }
    public int VmAuthCalls { get; private set; }
    public int CheckConnectionCalls { get; private set; }
    public string? LastRefreshToken { get; private set; }
    public string? LastAccessToken { get; private set; }
    public string? LastPin { get; private set; }

    public async Task<RefreshResult> RefreshAsync(string refreshToken, CancellationToken ct = default)
    {
        RefreshCalls++;
        LastRefreshToken = refreshToken;
        RefreshStarted?.TrySetResult();
        if (RefreshGate is not null)
        {
            await RefreshGate.Task.WaitAsync(ct);
        }

        return RefreshResult;
    }

    public async Task<AccountUser> GetMeAsync(string accessToken, CancellationToken ct = default)
    {
        GetMeCalls++;
        LastAccessToken = accessToken;
        GetMeStarted?.TrySetResult();
        if (GetMeGate is not null)
        {
            await GetMeGate.Task.WaitAsync(ct);
        }

        if (GetMeException is not null)
        {
            throw GetMeException;
        }

        return GetMeUser ?? User;
    }

    public async Task<LoginResult> LoginAsync(string email, string password, CancellationToken ct = default)
    {
        LoginCalls++;
        LastAccessToken = "access-token";
        LoginStarted?.TrySetResult();
        if (LoginGate is not null)
        {
            await LoginGate.Task.WaitAsync(ct);
        }

        return new LoginResult("access-token", "rotated-refresh", User);
    }

    public Task<OtpSendResult> SendOtpAsync(string phone, CancellationToken ct = default)
        => Task.FromResult(new OtpSendResult(true, "sent"));

    public Task ForgotPasswordAsync(string email, CancellationToken ct = default)
        => Task.CompletedTask;

    public Task<LoginResult> LoginWithOtpAsync(string phone, string otp, CancellationToken ct = default)
        => Task.FromResult(new LoginResult("access-token", "rotated-refresh", User));

    public async Task<string> GetVmIpAsync(string accessToken, CancellationToken ct = default)
    {
        GetVmIpCalls++;
        LastAccessToken = accessToken;
        GetVmIpStarted?.TrySetResult();
        if (GetVmIpGate is not null)
        {
            await GetVmIpGate.Task.WaitAsync(ct);
        }

        return VmIp;
    }

    public async Task<bool> CheckConnectionAsync(string accessToken, CancellationToken ct = default)
    {
        CheckConnectionCalls++;
        if (CheckConnectionGate is not null)
        {
            await CheckConnectionGate.Task.WaitAsync(ct);
        }

        if (CheckConnectionException is not null)
        {
            throw CheckConnectionException;
        }

        return ConnectionResults.Count > 0 ? ConnectionResults.Dequeue() : ConnectionDefault;
    }

    public Task<bool> VmAuthAsync(string accessToken, string pin, CancellationToken ct = default)
    {
        VmAuthCalls++;
        LastPin = pin;
        return Task.FromResult(VmAuthResults.Count > 0 ? VmAuthResults.Dequeue() : VmAuthDefault);
    }

    /// <summary>Holds the three status questions back, like a server on a bad connection.</summary>
    public Task StatusGate { get; set; } = Task.CompletedTask;
    public int StatusCalls { get; private set; }

    private async Task<T> StatusAnswer<T>(T answer)
    {
        StatusCalls++;
        await StatusGate;
        return answer;
    }

    public Task<DateTimeOffset> GetRealtimeAsync(CancellationToken ct = default) => StatusAnswer(Realtime);

    public Task<ServiceVersion> GetVersionAsync(CancellationToken ct = default) => StatusAnswer(Version);

    public MaintenanceStatus Maintenance { get; set; } = new(false, false, null);

    public Task<MaintenanceStatus> GetMaintenanceAsync(CancellationToken ct = default) => StatusAnswer(Maintenance);

    public Task LogoutAsync(string accessToken, CancellationToken ct = default) => Task.CompletedTask;
}

public sealed class FakeSocketSession : ISocketSession
{
    private bool _connected;

    public bool IsConnected
    {
        get
        {
            IsConnectedRead?.Invoke();
            return _connected;
        }
        private set => _connected = value;
    }

    /// <summary>Runs whenever somebody asks for the connection.</summary>
    public Action? IsConnectedRead { get; set; }

    public SocketConnectionOptions? LastOptions { get; private set; }
    public EmitLog Emits { get; } = new();
    public bool Disposed { get; private set; }
    public int ConnectCalls { get; private set; }

    /// <summary>How many connects have reached <see cref="ConnectGate"/>.</summary>
    public int HeldConnects { get; private set; }
    public int DisconnectCalls { get; private set; }
    public Exception? ConnectException { get; set; }
    public TaskCompletionSource? ConnectGate { get; set; }
    public Action? ConnectedCallback { get; set; }
    public Action<string, object?>? EmitCallback { get; set; }
    public Exception? ControlVideoEmitException { get; set; }

    /// <summary>Holds a message back, given its name, like a server on a bad connection.</summary>
    public Func<string, Task>? EmitGate { get; set; }
    public TaskCompletionSource? DisconnectGate { get; set; }

    public event EventHandler<SocketEvent>? EventReceived;
    public event EventHandler<string>? Disconnected;

    public async Task ConnectAsync(SocketConnectionOptions options, CancellationToken ct = default)
    {
        ConnectCalls++;
        if (ConnectException is { } failure)
        {
            throw failure;
        }

        if (ConnectGate is { } gate)
        {
            HeldConnects++;
            await gate.Task.WaitAsync(ct);
        }

        IsConnected = true;
        LastOptions = options;
        ConnectedCallback?.Invoke();
    }

    public async Task EmitAsync(string eventName, object? payload, CancellationToken ct = default)
    {
        if (!IsConnected)
        {
            throw new InvalidOperationException("Socket is not connected.");
        }

        if (eventName == "control" && Equals(payload, "video") && ControlVideoEmitException is not null)
        {
            throw ControlVideoEmitException;
        }

        Emits.Add((eventName, payload));
        EmitCallback?.Invoke(eventName, payload);
        if (EmitGate is { } gate)
        {
            await gate(eventName).WaitAsync(ct);
        }
    }

    public async Task DisconnectAsync(CancellationToken ct = default)
    {
        DisconnectCalls++;
        IsConnected = false;
        if (DisconnectGate is { } gate)
        {
            await gate.Task.WaitAsync(ct);
        }
    }

    public void Raise(SocketEvent socketEvent) => EventReceived?.Invoke(this, socketEvent);

    public void RaiseDisconnected(string reason)
    {
        IsConnected = false;
        Disconnected?.Invoke(this, reason);
    }

    public ValueTask DisposeAsync()
    {
        Disposed = true;
        return ValueTask.CompletedTask;
    }
}

public sealed class FakeClientLauncher : IClientLauncher
{
    public string ClientPath { get; set; } = @"C:\fake\Antcloud.exe";
    public FakeClientProcess Process { get; private set; } = new();
    public int LaunchCalls { get; private set; }
    public string? LastVmIp { get; private set; }
    public string? LastAppName { get; private set; }
    public StreamSettings? LastSettings { get; private set; }
    public int LastPin { get; private set; }

    public IClientProcess? AttachResult { get; set; }
    public Exception? LaunchException { get; set; }
    /// <summary>Number of the next launches that fail before any process is made.</summary>
    public int FailLaunchesRemaining { get; set; }
    /// <summary>Optional gate so a test can hold a launch in flight.</summary>
    public TaskCompletionSource? LaunchGate { get; set; }

    public int KillRunningCalls { get; private set; }
    public List<FakeClientProcess> Processes { get; } = new();
    /// <summary>Maximum number of live processes observed at a launch instant.</summary>
    public int MaxLiveClientsAtLaunch { get; private set; }

    public IClientProcess? TryAttachRunning() => AttachResult;

    public void KillRunningClients() => KillRunningCalls++;

    public async Task<IClientProcess> LaunchAsync(string vmIp, string appName, StreamSettings settings, int pin, bool hidden, CancellationToken ct = default)
    {
        LaunchCalls++;
        LastVmIp = vmIp;
        LastAppName = appName;
        LastSettings = settings;
        LastPin = pin;
        if (FailLaunchesRemaining > 0)
        {
            FailLaunchesRemaining--;
            throw new InvalidOperationException("launch failed (test)");
        }

        if (LaunchException is not null)
        {
            throw LaunchException;
        }

        if (LaunchGate is not null)
        {
            await LaunchGate.Task.WaitAsync(ct);
        }

        Process = new FakeClientProcess(startedHidden: hidden);
        Processes.Add(Process);
        var live = Processes.Count(p => !p.HasExited && !p.Killed);
        if (live > MaxLiveClientsAtLaunch)
        {
            MaxLiveClientsAtLaunch = live;
        }

        return Process;
    }
}

public sealed class FakeClientProcess : IClientProcess
{
    private readonly TaskCompletionSource _exit = new(TaskCreationOptions.RunContinuationsAsynchronously);

    public FakeClientProcess(bool startedHidden = false)
    {
        StartedHidden = startedHidden;
        Visible = !startedHidden;
    }

    public int Id { get; set; } = 4242;
    public bool HasExited { get; private set; }
    public bool Killed { get; private set; }
    /// <summary>Launched without a window, as opposed to hidden later.</summary>
    public bool StartedHidden { get; }
    public bool Visible { get; private set; }
    public bool IsVisible => Visible;
    public bool KeepAliveEnabled { get; private set; }
    /// <summary>Simulates a hidden client whose graceful quit never arrives.</summary>
    public bool IgnoreQuit { get; set; }
    public event EventHandler<string>? OutputLine;
    /// <summary>The controller hears this process. A line printed before that is lost.</summary>
    public bool IsHeard => OutputLine is not null;

    public void EmitLine(string line) => OutputLine?.Invoke(this, line);
    public Task WaitForExitAsync(CancellationToken ct = default) => _exit.Task;

    public Task RequestQuitAsync(CancellationToken ct = default)
    {
        if (!IgnoreQuit)
        {
            Exit();
        }

        return Task.CompletedTask;
    }

    public Task SetKeepAliveAsync(bool enabled)
    {
        KeepAliveEnabled = enabled;
        return Task.CompletedTask;
    }

    public List<string> Notes { get; } = new();
    public List<bool> MiniStreamRequests { get; } = new();

    public Task ShowNoteAsync(string text)
    {
        Notes.Add(text);
        return Task.CompletedTask;
    }

    public List<bool> MouseFreeCalls { get; } = new();

    public Task<bool> SetMouseFreeAsync(bool free)
    {
        MouseFreeCalls.Add(free);
        return Task.FromResult(true);
    }

    public Task<bool> SetMiniStreamAsync(bool on)
    {
        MiniStreamRequests.Add(on);
        return Task.FromResult(true);
    }

    public int ReplaySaveCalls { get; private set; }

    public Task<bool> SaveReplayAsync()
    {
        ReplaySaveCalls++;
        return Task.FromResult(true);
    }

    public void SetVisible(bool visible) => Visible = visible;

    public void Kill()
    {
        Killed = true;
        HasExited = true;
        _exit.TrySetResult();
    }

    public void Exit()
    {
        HasExited = true;
        _exit.TrySetResult();
    }
}

public sealed class FakeClock : IClock
{
    public DateTimeOffset UtcNow { get; set; } = new(2026, 10, 27, 18, 0, 0, TimeSpan.Zero);
    public List<TimeSpan> Delays { get; } = new();

    /// <summary>Overrides the instant delay, for tests where a wait must really last.</summary>
    public Func<TimeSpan, CancellationToken, Task>? DelayHandler { get; set; }

    public Task DelayAsync(TimeSpan delay, CancellationToken ct = default)
    {
        Delays.Add(delay);
        return DelayHandler?.Invoke(delay, ct) ?? Task.CompletedTask;
    }
}

public sealed class FakeTokenStore : ITokenStore
{
    public string? Token { get; set; }
    public int Saves { get; private set; }
    public int Clears { get; private set; }

    public Task<string?> LoadRefreshTokenAsync(CancellationToken ct = default) => Task.FromResult(Token);

    public Task SaveRefreshTokenAsync(string token, CancellationToken ct = default)
    {
        Token = token;
        Saves++;
        return Task.CompletedTask;
    }

    public Task ClearAsync(CancellationToken ct = default)
    {
        Token = null;
        Clears++;
        return Task.CompletedTask;
    }
}

public sealed class FakeVmAddressResolver : IVmAddressResolver
{
    public string? Result { get; set; }
    public Func<string?, string?>? Handler { get; set; }
    public int Calls { get; private set; }
    public List<string?> Inputs { get; } = new();

    public Task<string?> ResolveAsync(string? apiAddress, CancellationToken ct = default)
    {
        Calls++;
        Inputs.Add(apiAddress);
        var resolved = Handler is not null ? Handler(apiAddress) : Result ?? apiAddress;
        return Task.FromResult(resolved);
    }
}

/// <summary>What was sent, in order. Tests read it while the controller still sends, so every look is at a copy.</summary>
public sealed class EmitLog : IEnumerable<(string Name, object? Payload)>
{
    private readonly List<(string Name, object? Payload)> _items = new();

    public int Count { get { lock (_items) { return _items.Count; } } }
    public (string Name, object? Payload) this[int index] { get { lock (_items) { return _items[index]; } } }
    public void Add((string Name, object? Payload) item) { lock (_items) { _items.Add(item); } }
    public void Clear() { lock (_items) { _items.Clear(); } }
    public int FindIndex(Predicate<(string Name, object? Payload)> match) { lock (_items) { return _items.FindIndex(match); } }

    public IEnumerator<(string Name, object? Payload)> GetEnumerator()
    {
        lock (_items) { return _items.ToList().GetEnumerator(); }
    }

    System.Collections.IEnumerator System.Collections.IEnumerable.GetEnumerator() => GetEnumerator();
}

public static class Wait
{
    public static async Task UntilAsync(Func<bool> condition, int timeoutMs = 3000, string? message = null)
    {
        var stopwatch = Stopwatch.StartNew();
        while (!condition())
        {
            if (stopwatch.ElapsedMilliseconds > timeoutMs)
            {
                throw new TimeoutException(message ?? "Condition not met in time.");
            }

            await Task.Delay(10);
        }
    }
}

public sealed record CapturedRequest(
    string Method,
    string Uri,
    IReadOnlyDictionary<string, string> Headers,
    string? Body);

public sealed class FakeHttpHandler : HttpMessageHandler
{
    public List<CapturedRequest> Requests { get; } = new();
    public Queue<HttpResponseMessage> Responses { get; } = new();
    public Func<HttpRequestMessage, HttpResponseMessage>? Handler { get; set; }

    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        var headers = request.Headers.ToDictionary(h => h.Key, h => string.Join(",", h.Value), StringComparer.OrdinalIgnoreCase);
        var body = request.Content?.ReadAsStringAsync(cancellationToken).GetAwaiter().GetResult();
        if (request.Content?.Headers.ContentType is { } contentType)
        {
            headers["Content-Type"] = contentType.ToString();
        }

        Requests.Add(new CapturedRequest(request.Method.Method, request.RequestUri?.ToString() ?? string.Empty, headers, body));

        var response = Handler?.Invoke(request) ??
                       (Responses.Count > 0 ? Responses.Dequeue() : new HttpResponseMessage(System.Net.HttpStatusCode.NotFound));
        return Task.FromResult(response);
    }
}

public static class HttpResponses
{
    public static HttpResponseMessage Json(string body, System.Net.HttpStatusCode status = System.Net.HttpStatusCode.OK)
        => new(status)
        {
            Content = new System.Net.Http.StringContent(body, System.Text.Encoding.UTF8, "application/json")
        };
}

