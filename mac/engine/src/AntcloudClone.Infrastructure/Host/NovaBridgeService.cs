using System.Diagnostics;
using System.Net.NetworkInformation;
using System.Text.Json;
using System.Text.RegularExpressions;
using AntcloudClone.Infrastructure.Games;
using AntcloudClone.Infrastructure.Downloads;
using AntcloudClone.Infrastructure.Files;
using AntcloudClone.Infrastructure.Gpu;
using AntcloudClone.Infrastructure.Mic;
using AntcloudClone.Infrastructure.Tailscale;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;

namespace AntcloudClone.Infrastructure.Host;

public sealed class NovaBridgeService : IDisposable
{
    private readonly ISessionController _controller;
    private readonly HostSettingsStore _settings;
    private readonly HostSessionHistoryStore _history;
    private readonly HostLogBuffer _logs;
    private readonly HostEnvironmentService _environment;
    private readonly INativeShell _shell;
    private readonly IClock _clock;
    private readonly INovaEventSink _sink;
    private readonly IRecordingService? _recording;
    private readonly ISecondDisplay? _secondDisplay;

    private readonly object _gate = new();
    private readonly object _startGate = new();
    private readonly object _planRefreshGate = new();
    private DateTimeOffset? _lastPlanReadAt;
    private DateTimeOffset? _lastPlanRefreshTryAt;
    private static readonly TimeSpan PlanRefreshEvery = TimeSpan.FromHours(6);
    private static readonly TimeSpan PlanRefreshRetry = TimeSpan.FromMinutes(10);
    private string? _cancelledStart;
    private SessionState _previousState;
    private DateTimeOffset? _recordStart;
    private double _pingTotalMs;
    private int _pingSamples;
    private DateTimeOffset? _segmentStart;
    private string _segmentKind = "stream";
    private double _streamMinutes;
    private double _heldMinutes;
    private readonly List<UiHeldSpan> _heldSpans = [];
    private string? _lastVmIp;
    private UiEnvironment? _lastEnvironment;
    private readonly object _environmentGate = new();
    private int _environmentRequests;
    private int _environmentPublished;
    private System.Threading.Timer? _telemetryTimer;
    private static readonly TimeSpan StatusGather = TimeSpan.FromMilliseconds(100);
    private readonly object _statusGate = new();
    private readonly System.Threading.Timer _statusTimer;
    private StreamStatus? _statusToSend;
    private StreamStatus? _statusSent;
    private bool _shutdown;
    private System.Threading.Timer? _holdMeterTimer;
    private CancellationTokenSource? _cooldownEnd;
    private string? _telemetryVmIp;
    private long _lastNetworkBytes;
    private DateTimeOffset _lastNetworkAt;
    private int _telemetryBusy;
    private int _telemetryTicks;
    private string _recordId = string.Empty;
    private readonly SessionDataMeter _dataMeter;
    private readonly SpeedTestService _speedTest;
    private readonly AntcloudLinkHost? _link;
    private readonly Func<string>? _clipboardAccess;
    private readonly MicService? _mic;
    private readonly GameService? _games;
    private readonly HostStartScheduler? _scheduler;
    private readonly FileSendService? _files;
    private readonly FileFetchService? _fetches;
    private readonly GpuShareService? _gpu;
    private readonly DownloadGuardService? _downloads;
    private string _lastMicNote = "Mic off";
    private string _lastRecordingState = "Idle";
    private CancellationTokenSource? _replayPush;
    private UiSessionSettings? _recordSettings;

    public NovaBridgeService(
        ISessionController controller,
        HostSettingsStore settings,
        HostSessionHistoryStore history,
        HostLogBuffer logs,
        HostEnvironmentService environment,
        INativeShell shell,
        IClock clock,
        INovaEventSink sink,
        IRecordingService? recording = null,
        ISecondDisplay? secondDisplay = null,
        SpeedTestService? speedTest = null,
        SessionDataMeter? dataMeter = null,
        AntcloudLinkHost? link = null,
        MicService? mic = null,
        GameService? games = null,
        Func<string>? clipboardAccess = null,
        HostStartScheduler? scheduler = null,
        FileSendService? files = null,
        DownloadGuardService? downloads = null,
        FileFetchService? fetches = null,
        GpuShareService? gpu = null)
    {
        _controller = controller ?? throw new ArgumentNullException(nameof(controller));
        _settings = settings ?? throw new ArgumentNullException(nameof(settings));
        _history = history ?? throw new ArgumentNullException(nameof(history));
        _logs = logs ?? throw new ArgumentNullException(nameof(logs));
        _environment = environment ?? throw new ArgumentNullException(nameof(environment));
        _shell = shell ?? throw new ArgumentNullException(nameof(shell));
        _clock = clock ?? throw new ArgumentNullException(nameof(clock));
        _sink = sink ?? throw new ArgumentNullException(nameof(sink));
        _recording = recording;
        _lastRecordingState = _recording?.Status.State ?? "Idle";
        _controller.SetRecordingActive(_recording is not null && RecordingActive(_recording.Status));
        _secondDisplay = secondDisplay;
        _link = link;
        _clipboardAccess = clipboardAccess;
        _mic = mic;
        _games = games;
        _scheduler = scheduler;
        _files = files;
        _fetches = fetches;
        _gpu = gpu;
        _downloads = downloads;
        _speedTest = speedTest ?? new SpeedTestService();
        _dataMeter = dataMeter ?? new SessionDataMeter();
        _previousState = _controller.Snapshot.State;
        _lastVmIp = _controller.Snapshot.VmIp;
        _settings.Changed += OnSettingsChanged;
        ApplyLeaveAction(_settings.Current);
        if (_games is not null)
        {
            _games.Connect = () => _controller.ConnectAsync(EffectiveSettings(_settings.ToCore()));
            _games.Note = text => _ = _controller.ShowStreamNoteAsync(text);
            _games.GameOpened = async id =>
            {
                var free = GameOverrides.Apply(_settings.ToCore(), _games.OverridesFor(id)).AbsoluteMouse;
                await _controller.SetMouseFreeAsync(free);
            };
            _games.Changed += (_, status) => _sink.Emit("games.changed", status);
        }

        if (_files is not null)
        {
            _files.Note = NoteOverStream;
            _files.Changed += (_, status) => _sink.Emit("files.changed", status);
            _files.OnState(_controller.Snapshot.State);
        }

        if (_fetches is not null)
        {
            _fetches.Note = NoteOverStream;
            _fetches.Changed += (_, status) => _sink.Emit("fromPc.changed", status);
            _fetches.SetEnabled(_settings.Current.FilesFromPc);
            _fetches.OnState(_controller.Snapshot.State);
        }

        if (_gpu is not null)
        {
            _gpu.Note = NoteOverStream;
            _gpu.OpenUrl = url => _shell.OpenLinkSignIn(url);
            _gpu.Changed += (_, status) => _sink.Emit("gpu.changed", status);
            _gpu.SetEnabled(_settings.Current.GpuShare);
            _gpu.OnState(_controller.Snapshot.State);
        }

        if (_downloads is not null)
        {
            _downloads.UploadBusy = () => _files?.Busy == true || _fetches?.Busy == true;
            _downloads.GpuBusy = () => _gpu?.Busy == true;
            _downloads.Changed += (_, status) => _sink.Emit("downloads.changed", status);
            _downloads.OnState(_controller.Snapshot.State);
        }

        if (_mic is not null)
        {
            _mic.Changed += (_, _) => OnMicChanged();
            _controller.MicToggleRequested += (_, _) => SetMic(!_settings.Current.MicOn);
            _mic.SetOn(_settings.Current.MicOn);
        }

        _statusTimer = new System.Threading.Timer(_ => SendStreamStatus(), null, Timeout.Infinite, Timeout.Infinite);
        _controller.SnapshotChanged += OnSnapshotChanged;
        _controller.PlanChanged += OnPlanChanged;
        if (_controller.Plan is not null)
        {
            _lastPlanReadAt = PlanClockNow();
        }

        _controller.StreamStatusChanged += OnStreamStatusChanged;
        _controller.LowerQualityRequested += (_, _) => _ = _controller.LowerQualityAsync()
            .ContinueWith(static task => _ = task.Exception, CancellationToken.None,
                TaskContinuationOptions.OnlyOnFaulted | TaskContinuationOptions.ExecuteSynchronously,
                TaskScheduler.Default);
        _controller.QualityChanged += (_, state) => _sink.Emit("session.qualityChanged", ToUi(state));
        // The new window replaced the old one without a state change, so it needs replay again.
        _controller.StreamReopened += (_, _) => PushReplaySettings();
        _controller.TimeLeftWarning += OnTimeLeftWarning;
        _controller.Diagnostic += (_, message) => Log("info", message);
        if (_recording is not null)
        {
            _recording.Changed += (_, status) =>
            {
                _controller.SetRecordingActive(RecordingActive(status));
                _sink.Emit("recording.changed", status);
                NoteRecordingChange(_recording);
            };
        }

        if (_secondDisplay is not null)
        {
            _secondDisplay.Changed += (_, status) =>
            {
                // Never log the status itself here: it carries the pairing PIN.
                Log("info", "second display: " + status.State +
                            (status.Reason is null ? string.Empty : " (" + status.Reason + ")"));
                _sink.Emit("secondDisplay.changed", status);
            };
        }
    }

    internal TimeSpan HoldMeterInterval { get; set; } = TimeSpan.FromMinutes(1);

    private const int LinkDetailLimit = 300;
    private static readonly Regex LinkSignInAddress = new(
        @"(?:https?://)?login\.tailscale\.com(?:/[^\s]*)?",
        RegexOptions.Compiled | RegexOptions.IgnoreCase);
    private static readonly Regex LinkKey = new(
        @"\btskey-[A-Za-z0-9_-]+",
        RegexOptions.Compiled | RegexOptions.IgnoreCase);
    private static readonly Regex LinkNamedKey = new(
        @"(?<![A-Za-z0-9])[""']?(?:[A-Za-z0-9_-]*key|auth|token|secret|password)[""']?\s*[:=]\s*[""']?\S+",
        RegexOptions.Compiled | RegexOptions.IgnoreCase);

    /// <summary>Only ever open the sign-in address of the service the helper uses.</summary>
    private static bool IsLinkSignIn(string? url)
        => url?.StartsWith("https://login.tailscale.com/", StringComparison.Ordinal) == true;

    /// <summary>The error reason from the helper, without the sign-in address, a key or more than 300 characters.</summary>
    private static string? LinkDetail(string? detail, string? signInUrl)
    {
        if (string.IsNullOrWhiteSpace(detail))
        {
            return null;
        }

        var text = detail;
        if (!string.IsNullOrEmpty(signInUrl))
        {
            text = text.Replace(signInUrl, "[redacted]", StringComparison.OrdinalIgnoreCase);
        }

        text = LinkSignInAddress.Replace(text, "[redacted]");
        text = LinkKey.Replace(text, "[redacted]");
        text = LinkNamedKey.Replace(text, "[redacted]");
        text = Redactor.Redact(text);
        return text.Length > LinkDetailLimit ? text[..LinkDetailLimit] : text;
    }

    /// <summary>Cheap and safe to ask; the answer is remembered from the last clipboard read.</summary>
    private string ClipboardAccess()
    {
        try
        {
            var value = _clipboardAccess?.Invoke();
            return string.IsNullOrEmpty(value) ? "ok" : value;
        }
        catch
        {
            return "ok";
        }
    }

    public async Task<object?> InvokeAsync(string method, JsonElement? payload, CancellationToken ct = default)
    {
        if (method != "link.status") // asked every few seconds while Settings shows it
        {
            Log("info", "invoke " + method);
        }

        try
        {
            switch (method)
            {
                case "session.current":
                    MaybeRefreshPlan();
                    return new
                    {
                        snapshot = ToUi(_controller.Snapshot),
                        plan = _controller.Plan is null ? null : ToUi(_controller.Plan)
                    };
                case "session.loginWithRefresh":
                case "session.importSaved":
                {
                    var plan = await _controller.LoginWithRefreshAsync(ct);
                    RefreshEnvironment();
                    if (!await TryAdoptRunningClientAsync(ct))
                    {
                        await TryOfferReconnectAsync(ct);
                    }
                    Log("info", method + " ok");
                    return ToUi(plan);
                }
                case "session.login":
                {
                    var email = RequireString(payload, "email");
                    var password = RequireString(payload, "password");
                    var plan = await _controller.LoginAsync(email, password, ct);
                    RefreshEnvironment();
                    if (!await TryAdoptRunningClientAsync(ct))
                    {
                        await TryOfferReconnectAsync(ct);
                    }
                    Log("info", "session.login ok");
                    return ToUi(plan);
                }
                case "session.sendOtp":
                {
                    await _controller.SendOtpAsync(RequireString(payload, "phone"), ct);
                    Log("info", "session.sendOtp ok");
                    return null;
                }
                case "session.forgotPassword":
                {
                    await _controller.ForgotPasswordAsync(RequireString(payload, "email"), ct);
                    Log("info", "session.forgotPassword ok");
                    return null;
                }
                case "session.loginWithOtp":
                {
                    var phone = RequireString(payload, "phone");
                    var otp = RequireString(payload, "otp");
                    var plan = await _controller.LoginWithOtpAsync(phone, otp, ct);
                    RefreshEnvironment();
                    if (!await TryAdoptRunningClientAsync(ct))
                    {
                        await TryOfferReconnectAsync(ct);
                    }
                    Log("info", "session.loginWithOtp ok");
                    return ToUi(plan);
                }
                case "session.logout":
                    _scheduler?.OwnerDecided();
                    await _controller.LogoutAsync(ct);
                    SaveSettingsSafely(_settings.Current);
                    Log("info", "session.logout");
                    return null;
                case "session.start":
                {
                    var currentState = _controller.Snapshot.State;
                    if (currentState is SessionState.Streaming or SessionState.Connecting)
                    {
                        Log("info", $"session.start ignored (state={currentState})");
                        return null;
                    }

                    var settings = ReadSettings(payload);
                    SaveSettingsSafely(settings);
                    var keepAlive = ReadBool(payload, "keepAlive");
                    Log("info", $"session.start begin (keepAlive={keepAlive})");
                    var options = new StartSessionOptions
                    {
                        Settings = EffectiveSettings(HostStreamSettingsMapper.ToCore(settings)),
                        KeepAlive = keepAlive
                    };
                    // The host can run Cancel first. Once Start enters the controller,
                    // Stop can cancel it there without waiting for sign-in.
                    long ownerStart = 0;
                    try
                    {
                        Task start;
                        lock (_startGate)
                        {
                            if (OptionalString(payload, "startId") is { } id && id == _cancelledStart)
                            {
                                return null;
                            }

                            ownerStart = _scheduler?.OwnerStarted() ?? 0;
                            start = _controller.StartAsync(options, ct);
                        }

                        await start;
                    }
                    finally
                    {
                        if (ownerStart != 0) _scheduler?.OwnerStartFinished(ownerStart);
                    }
                    Log("info", "session.start requested");
                    return null;
                }
                case "session.connect":
                {
                    var settings = ReadSettings(payload);
                    SaveSettingsSafely(settings);
                    _scheduler?.OwnerDecided();
                    Log("info", "session.connect begin");
                    await _controller.ConnectAsync(EffectiveSettings(HostStreamSettingsMapper.ToCore(settings)), ct);
                    Log("info", "session.connect requested");
                    return null;
                }
                case "session.enableKeepAlive":
                {
                    var settings = ReadSettings(payload);
                    SaveSettingsSafely(settings);
                    _scheduler?.OwnerDecided();
                    await _controller.EnableKeepAliveAsync(EffectiveSettings(HostStreamSettingsMapper.ToCore(settings)), ct);
                    Log("info", "session.enableKeepAlive");
                    return null;
                }
                case "session.resolveLeave":
                {
                    var keep = ReadBool(payload, "keep");
                    await _controller.ResolveLeaveAsync(keep, ct);
                    Log("info", "session.resolveLeave -> " + (keep ? "keep" : "stop"));
                    return null;
                }
                case "session.disconnect":
                    _scheduler?.OwnerDecided();
                    await _controller.DisconnectAsync(ct);
                    Log("info", method);
                    return null;
                case "session.stop":
                    if (OptionalString(payload, "startId") is { } cancelled)
                    {
                        lock (_startGate)
                        {
                            _cancelledStart = cancelled;
                        }
                    }

                    _scheduler?.OwnerDecided();
                    _games?.Cancel(); // the person said stop, so no game may open later
                    var stop = await _controller.StopWithResultAsync(ct);
                    Log("info", method);
                    return stop;
                case "session.dismissError":
                    _controller.DismissError();
                    Log("info", "session.dismissError");
                    return null;
                case "settings.get":
                    return _settings.Current;
                case "settings.set":
                    if (payload.HasValue)
                    {
                        _settings.ApplyPatch(payload.Value);
                    }

                    PublishSettings();
                    return _settings.Current;
                case "settings.applyPreset":
                {
                    var preset = RequireString(payload, "preset");
                    _settings.ApplyPreset(preset);
                    PublishSettings();
                    return _settings.Current;
                }
                case "schedule.get":
                    return _scheduler is null
                        ? new UiScheduleState()
                        : _scheduler.GetState();
                case "schedule.set":
                {
                    if (_scheduler is null)
                    {
                        throw new NovaBridgeException("scheduleUnavailable", "The schedule is not available in this build.");
                    }

                    return await _scheduler.SetScheduleAsync(ReadSchedule(payload), ct);
                }
                case "schedule.skip":
                {
                    if (_scheduler is null)
                    {
                        throw new NovaBridgeException("scheduleUnavailable", "The schedule is not available in this build.");
                    }

                    return await _scheduler.SkipAsync(
                        RequireString(payload, "readyAt"), ReadBool(payload, "undo"), ct);
                }
                case "session.hideStream":
                    // Unlike keepAlive.toggle, repeating this never stops the PC.
                    if (_controller.Snapshot.State != SessionState.KeepAlive)
                    {
                        if (_controller.Snapshot.State != SessionState.Streaming)
                        {
                            throw new NovaBridgeException("notStreaming", "There is no stream to hide.");
                        }

                        await _controller.SwitchToKeepAliveAsync(EffectiveSettings(_settings.ToCore()), ct);
                        Log("info", "session.hideStream");
                    }

                    return null;
                case "session.lowerQuality":
                {
                    if (_controller.Snapshot.State != SessionState.Streaming)
                    {
                        throw new NovaBridgeException("notStreaming", "Start a stream first.");
                    }

                    var accept = !payload.HasValue ||
                                 payload.Value.ValueKind != JsonValueKind.Object ||
                                 !payload.Value.TryGetProperty("accept", out var answer) ||
                                 answer.ValueKind != JsonValueKind.False;
                    var state = accept
                        ? await _controller.LowerQualityAsync(ct)
                        : _controller.DeclineQualityOffer();
                    Log("info", accept ? "session.lowerQuality -> lower" : "session.lowerQuality -> keep");
                    return ToUi(state);
                }
                case "session.miniStream":
                {
                    var on = ReadBool(payload, "on");
                    if (_controller.Snapshot.State != SessionState.Streaming)
                    {
                        throw new NovaBridgeException("notStreaming", "There is no stream to make small.");
                    }

                    if (!await _controller.SetStreamMiniAsync(on, ct))
                    {
                        throw new NovaBridgeException("streamNotReady", "The stream window is not ready.");
                    }

                    Log("info", "session.miniStream -> " + (on ? "on" : "off"));
                    return null;
                }
                case "session.saveReplay":
                {
                    if (_controller.Snapshot.State != SessionState.Streaming)
                    {
                        throw new NovaBridgeException("notStreaming", "There is no stream to save a replay from.");
                    }

                    if (!_settings.Current.InstantReplay)
                    {
                        throw new NovaBridgeException("replayOff", "Instant replay is off. Turn it on in Settings, Recording.");
                    }

                    if (!await _controller.SaveReplayAsync(ct))
                    {
                        throw new NovaBridgeException("streamNotReady", "The stream window is not ready.");
                    }

                    Log("info", "session.saveReplay");
                    return null;
                }
                case "keepAlive.toggle":
                    await ToggleKeepAliveAsync(ct);
                    return null;
                case "keepAlive.set":
                {
                    var enabled = ReadBool(payload, "enabled");
                    _controller.SetKeepAliveIntent(enabled);
                    Log("info", "keepAlive.set -> " + (enabled ? "on" : "off"));
                    return null;
                }
                case "holdTimer.get":
                {
                    var controller = RequireHoldTimerController();
                    return new { stopAt = controller.HoldStopAt ?? _scheduler?.UnusedOffAt };
                }
                case "holdTimer.set":
                {
                    var minutes = ReadHoldMinutes(payload);
                    var controller = RequireHoldTimerController();
                    _scheduler?.OwnerDecided();
                    controller.SetHoldTimer(minutes);
                    return new { stopAt = controller.HoldStopAt };
                }
                case "secondDisplay.start":
                {
                    if (_secondDisplay is null)
                    {
                        throw new NovaBridgeException("secondDisplayUnavailable",
                            "The second display is not available in this build.");
                    }

                    var status = await _secondDisplay.StartAsync(_settings.ToCore(), ct);
                    Log("info", "secondDisplay.start -> " + status.State);
                    return status;
                }
                case "secondDisplay.pair":
                {
                    if (_secondDisplay is null)
                    {
                        throw new NovaBridgeException("secondDisplayUnavailable",
                            "The second display is not available in this build.");
                    }

                    var status = await _secondDisplay.PairAsync(_settings.ToCore(), ct);
                    Log("info", "secondDisplay.pair -> " + status.State);
                    return status;
                }
                case "secondDisplay.stop":
                {
                    if (_secondDisplay is null)
                    {
                        throw new NovaBridgeException("secondDisplayUnavailable",
                            "The second display is not available in this build.");
                    }

                    var status = await _secondDisplay.StopAsync(ct);
                    Log("info", "secondDisplay.stop");
                    return status;
                }
                case "secondDisplay.status":
                    return _secondDisplay?.Status ?? SecondDisplayStatus.Idle;
                case "link.status":
                {
                    var link = _link?.Status;
                    return new
                    {
                        available = _link is { IsAvailable: true },
                        state = link?.State ?? AntcloudLinkStatus.Off,
                        canSignIn = IsLinkSignIn(link?.SignInUrl),
                        account = link?.Account,
                        detail = link?.State == AntcloudLinkStatus.Error
                            ? LinkDetail(link.Detail, link.SignInUrl)
                            : null,
                        clipboardAccess = ClipboardAccess()
                    };
                }
                case "link.signIn":
                {
                    var url = _link?.Status.SignInUrl;
                    if (!IsLinkSignIn(url))
                    {
                        throw new NovaBridgeException("linkSignInUnavailable", "No sign-in is needed right now.");
                    }

                    _shell.OpenLinkSignIn(url!);
                    return null;
                }
                case "link.signOut":
                    await (_link?.SignOutAsync() ?? Task.CompletedTask);
                    return null;
                case "mic.status":
                    return _mic?.Status ?? UiMicStatus.Off;
                case "mic.set":
                    if (_mic is null)
                    {
                        throw new NovaBridgeException("micUnavailable", "The microphone is not available in this build.");
                    }

                    SetMic(ReadBool(payload, "on"));
                    return _mic.Status;
                case "games.list":
                    return _games?.Current;
                case "games.art":
                {
                    var picture = _games?.Art(RequireString(payload, "id"));
                    return picture is null ? null : new { data = PictureUrl(picture) };
                }
                case "games.show":
                    RequireGames().SetShown(RequireString(payload, "id"), ReadBool(payload, "shown"));
                    return RequireGames().Current;
                case "games.play":
                    RequireGames().Play(RequireString(payload, "id"));
                    if (_controller.Snapshot.State == SessionState.Streaming)
                    {
                        _shell.ShowStream();
                    }

                    return RequireGames().Current;
                case "games.cancel":
                    _games?.Cancel();
                    return _games?.Current;
                case "games.setSettings":
                {
                    var (id, overrides) = ReadGameOverrides(payload);
                    var games = RequireGames();
                    var before = games.OverridesFor(id);
                    games.SetSettings(id, overrides);
                    bool? mouseNow = null;
                    var normal = _settings.ToCore();
                    if (_controller.Snapshot.State == SessionState.Streaming && games.ActiveId == id &&
                        before?.Mouse != overrides.Mouse)
                    {
                        var free = GameOverrides.Apply(normal, overrides).AbsoluteMouse;
                        mouseNow = await _controller.SetMouseFreeAsync(free, ct);
                    }

                    return new { games = games.Current, mouseNow };
                }
                case "files.list":
                    return RequireFiles().Current;
                case "files.send":
                    return RequireFiles().Send(ReadPaths(payload));
                case "files.cancel":
                    return RequireFiles().Cancel(RequireString(payload, "id"));
                case "fromPc.list":
                    return RequireFetches().Current;
                case "fromPc.cancel":
                    return RequireFetches().Cancel(RequireString(payload, "id"));
                case "fromPc.retry":
                    return RequireFetches().Retry(RequireString(payload, "id"));
                case "fromPc.show":
                    RequireFetches().Show(ReadOptionalString(payload, "id"));
                    return null;
                case "gpu.status":
                    return await RequireGpu().StatusAsync(ct);
                case "gpu.open":
                    await RequireGpu().OpenAsync(RequireString(payload, "id"), ct);
                    return null;
                case "downloads.get":
                    return _downloads?.Current ??
                           new UiDownloadsStatus(false, "off", "unknown", "unknown", "unknown", null, null, null);
                case "downloads.set":
                    return RequireDownloads().SetArmed(ReadBool(payload, "on"));
                case "downloads.cancel":
                    return RequireDownloads().Cancel();
                case "mic.openSettings":
                    _shell.OpenMicSettings(access: _mic?.Status.Error == "blocked");
                    return null;
                case "environment.get":
                case "environment.recheck":
                {
                    var environment = await PublishEnvironmentAsync(ct);
                    return environment;
                }
                case "speedtest.status":
                    return _speedTest.Last;
                case "speedtest.run":
                {
                    var result = await _speedTest.RunAsync(ReportSpeedTestProgress, ct);
                    Log("info",
                        $"speedtest: {result.LatencyMs:0.0} ms · jitter {result.JitterMs:0.0} ms · " +
                        $"loss {result.LossPercent:0.0}% · {result.DownloadMbps:0.0}/{result.UploadMbps:0.0} Mbps " +
                        $"→ {result.Suggested?.BitrateKbps ?? 0} kbps ({result.Verdict})");
                    return result;
                }
                case "speedtest.cancel":
                    _speedTest.Cancel();
                    return null;
                case "diagnostics.get":
                    return BuildDiagnostics();
                case "diagnostics.export":
                    return ExportDiagnostics();
                case "history.list":
                    return _history.Snapshot();
                case "logs.tail":
                    return _logs.Snapshot();
                case "clipboard.paste":
                {
                    var text = OptionalString(payload, "text");
                    var result = await _shell.PasteClipboardAsync(text, ct);
                    Log(result.Ok ? "info" : "warn", "clipboard.paste: " + (result.Message ?? (result.Ok ? "ok" : "failed")));
                    return result;
                }
                case "shell.openPlans":
                    _shell.OpenPlans();
                    return null;
                case "shell.openSignup":
                    _shell.OpenSignup();
                    return null;
                case "shell.openSupport":
                    _shell.OpenSupport();
                    return null;
                case "shell.openUpdate":
                    _shell.OpenUpdate();
                    return null;
                case "window.minimize":
                    _shell.Minimize();
                    return null;
                case "window.maximize":
                    _shell.Maximize();
                    return null;
                case "window.close":
                    Shutdown();
                    _shell.Close();
                    return null;
                case "desktop.notify":
                {
                    var kind = ReadDesktopNotificationKind(payload);
                    return new { ok = await _shell.NotifyAsync(kind, ct) };
                }
                case "recording.start":
                {
                    var recording = RequireRecording();
                    if (_controller.Snapshot.State != SessionState.Streaming)
                    {
                        throw new NovaBridgeException("notStreaming", "Start a stream before recording.");
                    }

                    var request = ReadRecordingRequest(payload);
                    Log("info", $"recording.start {request?.Fps ?? 60}fps {request?.BitrateKbps ?? 20_000}kbps");
                    var started = await recording.StartAsync(request, ct);
                    if (started.State == "Error")
                    {
                        NoteOverStream("Recording not started");
                    }

                    return started;
                }
                case "recording.pause":
                    return RequireRecording().Pause();
                case "recording.resume":
                    return RequireRecording().Resume();
                case "recording.stop":
                    return RequireRecording().Stop();
                case "recording.screenshot":
                {
                    var format = ReadScreenshotFormat(payload);
                    var screenshot = RequireRecording().Screenshot(format);
                    NoteOverStream(screenshot.Ok ? "Screenshot saved" : "Screenshot not saved");
                    return screenshot;
                }
                case "recording.status":
                    return _recording?.Status ?? new UiRecordingStatus();
                case "recording.showInFolder":
                {
                    // Always the recorder's own file: the page never names a path.
                    var file = RequireRecording().Status.FilePath;
                    if (string.IsNullOrEmpty(file) || !File.Exists(file))
                    {
                        throw new NovaBridgeException("recordingMissing", "The video is not there any more.");
                    }

                    _shell.ShowInFolder(file);
                    return null;
                }
                case "update.check":
                    return await CheckUpdateAsync(ct);
                case "update.download":
                    return await DownloadAndVerifyUpdateAsync(ct);
                default:
                    throw new NovaBridgeException("unknown", $"Unknown bridge method: {method}");
            }
        }
        catch (NovaBridgeException)
        {
            throw;
        }
        catch (Exception ex)
        {
            var code = HostErrorMapper.FromException(ex);
            Log("error", method + " failed: " + ex.Message);
            throw new NovaBridgeException(code, ex.Message);
        }
    }

    public void Dispose() => Shutdown();

    public void Shutdown()
    {
        _secondDisplay?.OnAppQuit();
        _scheduler?.Dispose();
        _files?.Dispose();
        _fetches?.Dispose();
        _gpu?.Dispose();
        _downloads?.Dispose();
        StopTelemetry();
        lock (_statusGate)
        {
            _shutdown = true;
            _statusTimer.Dispose();
            FlushStreamStatus();
        }

        var snapshot = _controller.Snapshot;
        CompleteRecord(snapshot.State, snapshot.Error, quitting: true);
        _history.Flush();
    }

    private void SaveSettingsSafely(UiStreamSettings settings)
    {
        try
        {
            _settings.Set(settings);
        }
        catch (NovaBridgeException ex) when (ex.Code == "settingsNotSaved")
        {
            Log("warn", "settings could not be saved; continuing with this session: " + ex.Message);
        }
    }

    private void OnSettingsChanged(object? sender, UiStreamSettings settings)
    {
        ApplyLeaveAction(settings);
        _mic?.SetOn(settings.MicOn);
        _fetches?.SetEnabled(settings.FilesFromPc);
        _gpu?.SetEnabled(settings.GpuShare);
        if (_controller.Snapshot.State == SessionState.Streaming)
        {
            PushReplaySettings();
        }
    }

    private void PushReplaySettings()
    {
        IRecordingService? recording = _recording;
        if (recording is null)
        {
            return;
        }

        var settings = _settings.Current;
        var push = new CancellationTokenSource();
        lock (_gate)
        {
            // A newer value wins over any earlier attempt that is still retrying.
            _replayPush?.Cancel();
            _replayPush = push;
        }

        _ = PushReplaySettingsAsync(recording, settings, push.Token);
    }

    private async Task PushReplaySettingsAsync(IRecordingService recording, UiStreamSettings settings, CancellationToken ct)
    {
        try
        {
            await recording.ConfigureReplayAsync(settings.InstantReplay, settings.InstantReplaySeconds, ct).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            // Replaced by a newer setting.
        }
        catch (Exception ex)
        {
            Log("warn", "replay settings not sent: " + ex.Message);
        }
    }

    private GameService RequireGames()
        => _games ?? throw new NovaBridgeException("gamesUnavailable", "The game list is not available in this build.");

    private StreamSettings EffectiveSettings(StreamSettings normal)
    {
        var id = _games?.PendingId ?? _games?.ActiveId;
        if (id is null || _games is null)
        {
            return normal;
        }

        return GameOverrides.Apply(normal, _games.OverridesFor(id));
    }

    private static (string Id, GameOverrides Settings) ReadGameOverrides(JsonElement? payload)
    {
        var id = RequireString(payload, "id");
        if (!payload.HasValue || payload.Value.ValueKind != JsonValueKind.Object ||
            !payload.Value.TryGetProperty("settings", out var settings) || settings.ValueKind != JsonValueKind.Object)
        {
            throw InvalidGameSettings();
        }

        GameSettingsInput? input;
        try
        {
            input = settings.Deserialize<GameSettingsInput>(HostJson.Options);
        }
        catch (JsonException)
        {
            throw InvalidGameSettings();
        }

        if (input is null)
        {
            throw InvalidGameSettings();
        }

        ResolutionTier? resolution = null;
        if (input.Resolution is not null)
        {
            if (!Enum.TryParse<ResolutionTier>(input.Resolution, ignoreCase: true, out var parsed) ||
                !GameOverrides.IsAllowedResolution(parsed))
            {
                throw InvalidGameSettings();
            }

            resolution = parsed;
        }

        GameMouseMode? mouse = input.Mouse switch
        {
            null => null,
            "locked" => GameMouseMode.Locked,
            "free" => GameMouseMode.Free,
            _ => throw InvalidGameSettings()
        };
        var overrides = new GameOverrides
        {
            Resolution = resolution,
            Fps = input.Fps,
            BitrateKbps = input.BitrateKbps,
            Mouse = mouse
        };
        if (!overrides.IsValid)
        {
            throw InvalidGameSettings();
        }

        return (id, overrides);
    }

    private static NovaBridgeException InvalidGameSettings()
        => new("gameSettingsInvalid", "Those settings for this game are not valid.");

    private sealed record GameSettingsInput(string? Resolution, int? Fps, int? BitrateKbps, string? Mouse);

    private FileSendService RequireFiles()
        => _files ?? throw new NovaBridgeException("filesUnavailable", "Sending files is not available in this build.");

    private FileFetchService RequireFetches()
        => _fetches ?? throw new NovaBridgeException("fromPcUnavailable", "Files from your PC are not available in this build.");

    private GpuShareService RequireGpu()
        => _gpu ?? throw new NovaBridgeException("gpuUnavailable", "The PC's graphics card is not available in this build.");

    private static string? ReadOptionalString(JsonElement? payload, string name)
    {
        if (!payload.HasValue || payload.Value.ValueKind != JsonValueKind.Object ||
            !payload.Value.TryGetProperty(name, out var value) ||
            value.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined)
        {
            return null;
        }

        if (value.ValueKind != JsonValueKind.String)
        {
            throw new NovaBridgeException("unknown", name + " must be a string.");
        }

        return value.GetString();
    }

    private DownloadGuardService RequireDownloads()
        => _downloads ?? throw new NovaBridgeException("downloadsUnavailable", "Turning off after downloads is not available in this build.");

    private static IReadOnlyList<string> ReadPaths(JsonElement? payload)
    {
        if (!payload.HasValue || payload.Value.ValueKind != JsonValueKind.Object ||
            !payload.Value.TryGetProperty("paths", out var value) || value.ValueKind != JsonValueKind.Array)
        {
            throw new NovaBridgeException("unknown", "paths is required.");
        }

        var paths = new List<string>();
        foreach (var item in value.EnumerateArray())
        {
            if (item.ValueKind != JsonValueKind.String)
            {
                throw new NovaBridgeException("unknown", "paths must be strings.");
            }

            var path = item.GetString();
            if (!string.IsNullOrWhiteSpace(path))
            {
                paths.Add(path);
            }
        }

        return paths;
    }

    private static string PictureUrl(byte[] picture)
        => (picture is [0x89, (byte)'P', ..] ? "data:image/png;base64," : "data:image/jpeg;base64,") +
           Convert.ToBase64String(picture);

    private void SetMic(bool on)
    {
        try
        {
            _settings.ApplyPatch(JsonSerializer.SerializeToElement(new { micOn = on }));
            PublishSettings();
        }
        catch (NovaBridgeException ex) when (ex.Code == "settingsNotSaved")
        {
            // The switch still has to work; it is only not remembered.
            Log("warn", "microphone choice could not be saved: " + ex.Message);
            _mic?.SetOn(on);
        }
    }

    private void OnMicChanged()
    {
        var status = _mic!.Status;
        _sink.Emit("mic.changed", status);
        NoteMic(status);
    }

    internal static string? MicNote(UiMicStatus status, bool mac) => status switch
    {
        { State: "off" } => "Mic off",
        { State: "live" } => "Mic on",
        { State: "error", Error: "noMic" } => "Mic: no microphone found on " + (mac ? "this Mac" : "your PC"),
        { State: "error", Error: "blocked" } => mac
            ? "Mic: blocked by macOS, see System Settings"
            : "Mic: Windows on your PC blocks the microphone",
        { State: "error", Error: "busy" } => "Mic: another app is using your microphone",
        { State: "error" } => "Mic: your microphone does not work",
        _ => null
    };

    /// <summary>Tell the person inside the stream, who cannot see the launcher.</summary>
    private void NoteMic(UiMicStatus status)
    {
        if (_controller.Snapshot.State != SessionState.Streaming)
        {
            return;
        }

        var note = MicNote(status, OperatingSystem.IsMacOS());
        lock (_gate)
        {
            if (note is null || note == _lastMicNote)
            {
                return;
            }

            _lastMicNote = note;
        }

        _ = _controller.ShowStreamNoteAsync(note);
    }

    /// <summary>Someone inside the stream does not see the launcher; a note over the picture is the only sign.</summary>
    private void NoteOverStream(string? note)
    {
        if (note is not null && _controller.Snapshot.State == SessionState.Streaming)
        {
            _ = _controller.ShowStreamNoteAsync(note);
        }
    }

    private void NoteRecordingChange(IRecordingService recording)
    {
        string? note;
        lock (_gate)
        {
            // Asked anew: the status that came with the event can be older than the last one.
            var status = recording.Status;
            note = RecordingNote(_lastRecordingState, status);
            _lastRecordingState = status.State;
        }

        NoteOverStream(note);
    }

    internal static string? RecordingNote(string before, UiRecordingStatus now)
        => (before, now.State) switch
        {
            ("Paused", "Recording") => "Recording resumed",
            ("Idle" or "Error", "Recording") => "Recording started",
            ("Recording", "Paused") => "Recording paused",
            // The recorder has already said why it stopped.
            ("Recording" or "Paused" or "Finalizing", "Idle") when now.Warning == UiRecordingStatus.StoppedForRoom => null,
            ("Recording" or "Paused" or "Finalizing", "Idle") => "Recording saved",
            ("Recording" or "Paused" or "Finalizing", "Error") => "Recording not saved",
            _ => null
        };

    private void ApplyLeaveAction(UiStreamSettings settings)
    {
        _controller.LeaveAction = settings.LeaveAction?.Trim().ToLowerInvariant() switch
        {
            "keep" => StreamLeaveAction.Keep,
            "stop" => StreamLeaveAction.Stop,
            _ => StreamLeaveAction.Ask
        };
    }

    private string ReadScreenshotFormat(JsonElement? payload)
    {
        if (payload.HasValue && payload.Value.ValueKind == JsonValueKind.Object &&
            payload.Value.TryGetProperty("format", out var value) &&
            value.ValueKind is not JsonValueKind.Null and not JsonValueKind.Undefined)
        {
            if (value.ValueKind != JsonValueKind.String)
            {
                throw new NovaBridgeException(
                    "invalidScreenshotFormat",
                    "Screenshot format must be PNG or JPEG.");
            }

            var requested = value.GetString()?.Trim();
            if (string.Equals(requested, "PNG", StringComparison.OrdinalIgnoreCase))
            {
                return "PNG";
            }

            if (string.Equals(requested, "JPEG", StringComparison.OrdinalIgnoreCase))
            {
                return "JPEG";
            }

            throw new NovaBridgeException(
                "invalidScreenshotFormat",
                "Screenshot format must be PNG or JPEG.");
        }

        var saved = _settings.Current.ScreenshotFormat;
        return string.Equals(saved?.Trim(), "JPEG", StringComparison.OrdinalIgnoreCase)
            ? "JPEG"
            : "PNG";
    }

    private async Task ToggleKeepAliveAsync(CancellationToken ct)
    {
        var snapshot = _controller.Snapshot;
        switch (snapshot.State)
        {
            case SessionState.KeepAlive:
                await _controller.StopAsync(ct);
                Log("info", "keepAlive.toggle -> stop");
                return;
            case SessionState.Streaming:
                await _controller.SwitchToKeepAliveAsync(EffectiveSettings(_settings.ToCore()), ct);
                Log("info", "keepAlive.toggle -> switch to keepalive");
                return;
            case SessionState.Ready:
            case SessionState.Starting:
            case SessionState.Booting:
            case SessionState.Connecting:
            {
                var enabled = !snapshot.KeepAliveEnabled;
                _controller.SetKeepAliveIntent(enabled);
                Log("info", "keepAlive.toggle -> intent " + (enabled ? "on" : "off"));
                return;
            }
            default:
                throw new NovaBridgeException(
                    "notRunning",
                    "Keep-alive cannot be toggled because no session is running.");
        }
    }

    private void OnSnapshotChanged(object? sender, SessionSnapshot snapshot)
    {
        SendStreamStatus();
        var ui = ToUi(snapshot);
        _sink.Emit("session.snapshotChanged", ui);

        SessionState previous;
        lock (_gate)
        {
            previous = _previousState;
            _previousState = snapshot.State;
        }

        if (previous != snapshot.State)
        {
            Log("info", $"state {previous} -> {snapshot.State}");
            HandleStateTransition(previous, snapshot);
        }

        if (snapshot.State != SessionState.Streaming)
        {
            // A new stream starts without a note unless the microphone is on.
            lock (_gate)
            {
                _lastMicNote = "Mic off";
            }
        }

        _mic?.SetTarget(snapshot.State == SessionState.Streaming ? snapshot.VmIp : null);
        _games?.OnState(snapshot.State);
        _files?.OnState(snapshot.State);
        _fetches?.OnState(snapshot.State);
        _gpu?.OnState(snapshot.State);
        _downloads?.OnState(snapshot.State);
        if (snapshot.State != SessionState.Streaming)
        {
            _secondDisplay?.OnSessionState(snapshot.State);
        }

        if (!string.Equals(_lastVmIp, snapshot.VmIp, StringComparison.Ordinal))
        {
            _lastVmIp = snapshot.VmIp;
            RefreshEnvironment();
        }
    }

    private static bool IsLive(SessionState state) =>
        state is SessionState.Booting or SessionState.Ready or SessionState.Connecting or
            SessionState.Streaming or SessionState.KeepAlive;

    private void HandleStateTransition(SessionState previous, SessionSnapshot snapshot)
    {
        if (snapshot.State == SessionState.Streaming)
        {
            StartTelemetry(snapshot.VmIp);
            PushReplaySettings();
        }
        else
        {
            StopTelemetry();
        }

        if (snapshot.State is SessionState.Streaming or SessionState.KeepAlive)
        {
            _dataMeter.Start(snapshot.VmIp);
            if (snapshot.State == SessionState.KeepAlive)
            {
                StartHoldMeter(snapshot.VmIp);
            }

            lock (_gate)
            {
                var now = _clock.UtcNow;
                var kind = snapshot.State == SessionState.KeepAlive ? "keep" : "stream";
                if (!_recordStart.HasValue)
                {
                    _recordStart = now;
                    _recordId = "s-" + Guid.NewGuid().ToString("N")[..10];
                    _pingTotalMs = 0;
                    _pingSamples = 0;
                    _segmentStart = now;
                    _segmentKind = kind;
                    _recordSettings = CaptureSettings();
                }
                else if (_segmentStart.HasValue && !string.Equals(_segmentKind, kind, StringComparison.Ordinal))
                {
                    var minutes = Math.Max(0, (now - _segmentStart.Value).TotalMinutes);
                    if (_segmentKind == "keep")
                    {
                        _heldMinutes += minutes;
                        _heldSpans.Add(new UiHeldSpan(_segmentStart.Value, now));
                    }
                    else
                    {
                        _streamMinutes += minutes;
                    }

                    _segmentStart = now;
                    _segmentKind = kind;
                }
            }
        }

        if (snapshot.State == SessionState.Ready && previous != SessionState.Ready)
        {
            EmitEvent("boot-done");
        }

        if (snapshot.State == SessionState.Streaming)
        {
            EmitEvent("stream-started");
        }

        if (snapshot.State == SessionState.Idle)
        {
            // The PC is off and the user did not stop it: say why.
            if (_controller.LastStopReason == "plan ended" && IsLive(previous))
            {
                EmitEvent("planover");
            }
            else if (previous == SessionState.Ready)
            {
                EmitEvent("offer-expired");
            }
            else if (IsLive(previous) &&
                     _controller.LastStopReason is ("reset" or "client exited and socket was gone"))
            {
                EmitEvent("pc-stopped");
            }
        }

        if (snapshot.State == SessionState.Error)
        {
            var code = HostErrorMapper.Map(snapshot.Error);
            if (code == "planover")
            {
                EmitEvent("planover");
            }
            else if (code == "videonotstarting" && previous == SessionState.Ready)
            {
                EmitEvent("ready-expired");
                // Nobody connected and the PC is off. An error page with "Connect again" would lead nowhere.
                _ = Task.Run(_controller.DismissError);
            }
        }

        if (snapshot.State != SessionState.Streaming && _recording is not null)
        {
            var recordingState = _recording.Status.State;
            if (recordingState is "Recording" or "Paused")
            {
                _recording.Stop();
                Log("info", "recording auto-stopped because the stream ended");
            }
        }

        if (snapshot.State is SessionState.Cooldown or SessionState.Error or SessionState.Idle)
        {
            CompleteRecord(snapshot.State, snapshot.Error);
        }

        if (snapshot.State == SessionState.Cooldown)
        {
            var end = new CancellationTokenSource();
            Interlocked.Exchange(ref _cooldownEnd, end)?.Cancel();
            _ = EmitCooldownDoneAsync(end.Token);
        }
        else
        {
            // Otherwise the end of this cooldown would cut a later one short.
            Interlocked.Exchange(ref _cooldownEnd, null)?.Cancel();
        }
    }

    private async Task EmitCooldownDoneAsync(CancellationToken ct)
    {
        try
        {
            // In steps, because a wait stands still while the Mac sleeps. The next
            // morning nothing is left of the cooldown.
            var end = _clock.UtcNow.AddSeconds(90);
            for (var step = 0; step < 18 && _clock.UtcNow < end; step++)
            {
                await _clock.DelayAsync(TimeSpan.FromSeconds(5), ct);
            }

            if (ct.IsCancellationRequested)
            {
                return;
            }

            _controller.EndCooldown();
            if (_controller.Snapshot.State != SessionState.Cooldown)
            {
                EmitEvent("cooldown-done");
            }
        }
        catch
        {
            // Best effort; the UI also has its own countdown.
        }
    }

    private UiSessionSettings? CaptureSettings()
    {
        try
        {
            var s = _settings.Current;
            return new UiSessionSettings
            {
                Resolution = s.Resolution,
                Fps = s.Fps,
                BitrateKbps = s.BitrateKbps,
                Codec = s.Codec,
                PacketSize = s.PacketSize,
                Yuv444 = s.Yuv444,
                Hdr = s.Hdr
            };
        }
        catch
        {
            return null;
        }
    }

    /// <summary>
    /// Kept on disk about once a minute, so that a crash or an empty battery does
    /// not lose the session. The next start puts it into the history.
    /// </summary>
    private void SaveRunningRecord()
    {
        UiSessionRecord record;
        lock (_gate)
        {
            if (_recordStart is not { } start)
            {
                return;
            }

            var now = _clock.UtcNow;
            var held = _heldMinutes;
            var spans = new List<UiHeldSpan>(_heldSpans);
            if (_segmentKind == "keep" && _segmentStart is { } segment)
            {
                held += Math.Max(0, (now - segment).TotalMinutes);
                spans.Add(new UiHeldSpan(segment, now));
            }

            var (down, up) = _dataMeter.Totals;
            var heldMinutes = Math.Max(0, (int)Math.Round(held));
            record = new UiSessionRecord
            {
                Id = _recordId,
                Start = start.ToString("O"),
                Minutes = Math.Max(1, (int)Math.Round((now - start).TotalMinutes)),
                Held = heldMinutes,
                HeldSpans = spans.ToArray(),
                Ended = "lost",
                Kind = heldMinutes > 0 ? "keep" : "stream",
                BytesDown = down,
                BytesUp = up,
                AvgPingMs = _pingSamples > 0 ? (int)Math.Round(_pingTotalMs / _pingSamples) : null,
                Settings = _recordSettings
            };
        }

        _history.SaveRunning(record);
    }

    private void CompleteRecord(SessionState state, string? error, bool quitting = false)
    {
        DateTimeOffset? start = null;
        int held = 0;
        UiHeldSpan[]? spans = null;
        int? avgPing = null;
        lock (_gate)
        {
            if (_recordStart.HasValue)
            {
                var now = _clock.UtcNow;
                if (_segmentStart.HasValue)
                {
                    var tail = Math.Max(0, (now - _segmentStart.Value).TotalMinutes);
                    if (_segmentKind == "keep")
                    {
                        _heldMinutes += tail;
                        _heldSpans.Add(new UiHeldSpan(_segmentStart.Value, now));
                    }
                    else
                    {
                        _streamMinutes += tail;
                    }
                }

                start = _recordStart;
                avgPing = _pingSamples > 0 ? (int)Math.Round(_pingTotalMs / _pingSamples) : null;
                held = Math.Max(0, (int)Math.Round(_heldMinutes));
                _recordStart = null;
                _segmentStart = null;
                _segmentKind = "stream";
                _streamMinutes = 0;
                spans = _heldSpans.ToArray();
                _heldSpans.Clear();
                _heldMinutes = 0;
            }
        }

        if (!start.HasValue)
        {
            return;
        }

        var (bytesDown, bytesUp) = _dataMeter.Stop();
        UiSessionSettings? settings;
        lock (_gate)
        {
            settings = _recordSettings;
            _recordSettings = null;
        }

        var totalMinutes = Math.Max(0, (int)Math.Round((_clock.UtcNow - start.Value).TotalMinutes));
        var minutes = Math.Max(1, totalMinutes);
        var kind = held > 0 ? "keep" : "stream";
        var ended = state == SessionState.Error
            ? HostErrorMapper.Map(error) == "planover" ? "plan" : "error"
            : quitting ? "you" : _controller.LastStopReason switch
            {
                "reset" => "reset",
                "client exited" or "client exited and socket was gone" => "lost",
                "plan ended" => "plan",
                _ => "you"
            };
        var record = new UiSessionRecord
        {
            Id = _recordId,
            Start = start.Value.ToString("O"),
            Minutes = minutes,
            Held = held,
            HeldSpans = spans,
            Ended = ended,
            Kind = kind,
            BytesDown = bytesDown,
            BytesUp = bytesUp,
            AvgPingMs = avgPing,
            Settings = settings,
            Error = ended == "error" ? HostErrorMapper.Map(error) : null
        };

        _history.Add(record);
        _sink.Emit("history.changed", _history.Snapshot());
    }

    private void OnStreamStatusChanged(object? sender, StreamStatus status)
    {
        lock (_statusGate)
        {
            if (_shutdown)
            {
                return;
            }
        }

        if (status.LatencyMs is > 0)
        {
            lock (_gate)
            {
                // A hidden stream runs at a few frames per second, which
                // inflates its latency; only count what the user plays on.
                if (_recordStart.HasValue && _segmentKind == "stream")
                {
                    _pingTotalMs += status.LatencyMs.Value;
                    _pingSamples++;
                }
            }
        }

        // The client writes seven lines of numbers each second. Each one on its own woke
        // the app and drew the page again, so they go out together. The first picture and
        // a connection that turns good or bad do not wait.
        lock (_statusGate)
        {
            if (_shutdown)
            {
                return;
            }

            var waiting = _statusToSend is not null;
            _statusToSend = status;
            if (_statusSent is { } sent &&
                sent.FirstVideoPacket == status.FirstVideoPacket &&
                sent.ConnectionStatus == status.ConnectionStatus)
            {
                if (!waiting)
                {
                    _statusTimer.Change(StatusGather, Timeout.InfiniteTimeSpan);
                }

                return;
            }
        }

        SendStreamStatus();
    }

    /// <summary>Sends what waits, if anything does: always before the state that comes after it.</summary>
    private void SendStreamStatus()
    {
        lock (_statusGate)
        {
            if (_shutdown)
            {
                return;
            }

            FlushStreamStatus();
        }
    }

    /// <summary>Caller holds the status lock.</summary>
    private void FlushStreamStatus()
    {
        if (_statusToSend is not { } status)
        {
            return;
        }

        _statusToSend = null;
        _statusSent = status;
        _sink.Emit("session.streamStatusChanged", ToUi(status));
    }

    private void OnTimeLeftWarning(object? sender, int minutes)
    {
        _sink.Emit("session.timeLeftWarning", new { minutes });
    }

    /// <summary>
    /// Asks the vendor's server for its status without making the caller wait: on a bad
    /// connection the answer can take a minute, and nobody needs it to sign in.
    /// </summary>
    private void RefreshEnvironment() => _ = PublishEnvironmentAsync(CancellationToken.None);

    private async Task<UiEnvironment> PublishEnvironmentAsync(CancellationToken ct)
    {
        var request = Interlocked.Increment(ref _environmentRequests);
        var environment = await _environment.GetAsync(_controller.Snapshot.VmIp, ct);
        lock (_environmentGate)
        {
            if (request < _environmentPublished)
            {
                return environment; // a slow old answer must not replace a newer one
            }

            _environmentPublished = request;
            _lastEnvironment = environment;
        }

        _sink.Emit("environment.changed", environment);
        return environment;
    }

    private void ReportSpeedTestProgress(UiSpeedTestProgress progress)
        => _sink.Emit("speedTest.progress", progress);

    private DateTimeOffset PlanClockNow() => (_controller.Clock ?? _clock).UtcNow;

    private void OnPlanChanged(object? sender, PlanSnapshot plan)
    {
        lock (_planRefreshGate)
        {
            _lastPlanReadAt = PlanClockNow();
        }

        PublishPlan(plan);
    }

    /// <summary>Reads the plan again in the background when the last read is old.</summary>
    private void MaybeRefreshPlan()
    {
        if (_controller.Plan is null || _controller.Snapshot.State != SessionState.Idle)
        {
            return;
        }

        var now = PlanClockNow();
        lock (_planRefreshGate)
        {
            if (_lastPlanReadAt is { } read && now - read <= PlanRefreshEvery)
            {
                return;
            }

            if (_lastPlanRefreshTryAt is { } tried && now - tried < PlanRefreshRetry)
            {
                return;
            }

            _lastPlanRefreshTryAt = now;
        }

        _ = Task.Run(async () =>
        {
            try
            {
                if (await _controller.RefreshPlanAsync(CancellationToken.None).ConfigureAwait(false))
                {
                    lock (_planRefreshGate)
                    {
                        _lastPlanReadAt = PlanClockNow();
                    }
                }
            }
            catch (Exception ex)
            {
                Log("info", "plan refresh failed: " + ex.Message);
            }
        });
    }

    private void PublishPlan(PlanSnapshot plan)
    {
        _sink.Emit("session.planChanged", ToUi(plan));
        Log("info", "plan: " + plan.PlanName + " " + plan.LeftMinutes + " min left");
    }

    private void PublishSettings()
    {
        _sink.Emit("settings.changed", _settings.Current);
    }

    private void EmitEvent(string type) => _sink.Emit("session.event", new { type });

    private void Log(string level, string message)
    {
        _logs.Add(level, message);
        var last = _logs.Snapshot().LastOrDefault();
        if (last is not null)
        {
            _sink.Emit("logs.appended", last);
        }
    }

    private UiDiagnosticsExport ExportDiagnostics()
    {
        try
        {
            var root = AppPaths.Data("diagnostics");
            Directory.CreateDirectory(root);
            var path = Path.Combine(root, $"Antcloud-diagnostics-{DateTime.Now:yyyyMMdd-HHmmss}.zip");

            using var stream = File.Create(path);
            using var zip = new System.IO.Compression.ZipArchive(
                stream, System.IO.Compression.ZipArchiveMode.Create);

            void Add(string name, string content)
            {
                var entry = zip.CreateEntry(name);
                using var writer = new StreamWriter(entry.Open());
                writer.Write(content);
            }

            Add("diagnostics.txt", Redactor.Redact(BuildDiagnostics().Text));
            Add("bridge-log.txt", Redactor.Redact(string.Join(
                Environment.NewLine,
                _logs.Snapshot().Select(l => $"{l.T} [{l.Level}] {l.Msg}"))));
            Add("settings.json", JsonSerializer.Serialize(_settings.Current, HostJson.Options));
            var history = _history.Snapshot();
            foreach (var record in history) record.HeldSpans = null;
            Add("history.json", Redactor.Redact(JsonSerializer.Serialize(history, HostJson.Options)));
            if (_lastEnvironment is not null)
            {
                Add("environment.json", Redactor.Redact(JsonSerializer.Serialize(_lastEnvironment, HostJson.Options)));
            }

            var clientLog = AppPaths.Log("client.log");
            if (File.Exists(clientLog))
            {
                Add("client-log.txt", Redactor.Redact(File.ReadAllText(clientLog)));
            }

            return new UiDiagnosticsExport { Ok = true, Path = path };
        }
        catch (Exception ex)
        {
            return new UiDiagnosticsExport { Ok = false, Error = ex.Message };
        }
    }

    private UiDiagnostics BuildDiagnostics()
    {
        var snapshot = _controller.Snapshot;
        var plan = _controller.Plan;
        var environment = _lastEnvironment;
        var lines = new List<UiLogLine>
        {
            Line("state: " + snapshot.State),
            Line("error: " + (string.IsNullOrWhiteSpace(snapshot.Error) ? "none" : HostErrorMapper.Map(snapshot.Error))),
            Line("vmIp: " + (snapshot.VmIp ?? "—")),
            Line("plan: " + (plan?.PlanName ?? "Unknown") + " · " + (plan?.LeftMinutes.ToString() ?? "0") + " min left"),
            Line("client: " + (environment?.Client?.Version ?? "Unknown") + " · " + (environment?.Client?.Path ?? "not found")),
            Line("service maintenance: " + (environment?.Maintenance ?? "unknown"))
        };

        return new UiDiagnostics
        {
            GeneratedAt = _clock.UtcNow.ToString("O"),
            Lines = lines,
            Text = string.Join(Environment.NewLine, lines.Select(l => $"[{l.T}] {l.Level}: {l.Msg}"))
        };
    }

    private static UiLogLine Line(string message) => new()
    {
        T = DateTimeOffset.UtcNow.ToString("O"),
        Level = "info",
        Msg = Redactor.Redact(message)
    };

    private static UiPlan ToUi(PlanSnapshot plan) => new()
    {
        AccountName = plan.AccountName,
        AccountLastName = plan.AccountLastName,
        AccountEmail = plan.AccountEmail,
        AccountLocation = plan.AccountLocation,
        EmailVerified = plan.EmailVerified,
        AccountInactive = plan.AccountInactive,
        VmId = plan.VmId,
        PlanName = plan.PlanName,
        SubscriptionStatus = plan.SubscriptionStatus,
        RenewDate = plan.RenewDate?.ToString("O"),
        TotalMinutes = plan.TotalMinutes,
        UsedMinutes = plan.UsedMinutes,
        LeftMinutes = plan.LeftMinutes,
        DaysLeft = plan.DaysLeft,
        IsNightPlan = plan.IsNightPlan,
        IsBasic = plan.IsBasic,
        IsPaid = plan.IsPaid
    };

    private static UiSessionSnapshot ToUi(SessionSnapshot snapshot) => new()
    {
        State = snapshot.State.ToString(),
        VmIp = snapshot.VmIp,
        QueuePosition = snapshot.QueuePosition,
        QueueAttempt = snapshot.QueueAttempt,
        QueueNextAttemptAt = snapshot.QueueNextAttemptAt?.ToString("O"),
        QueueLastResult = snapshot.QueueLastResult,
        TimeLeftMinutes = snapshot.TimeLeftMinutes,
        OnSince = snapshot.OnSince?.ToString("O"),
        Error = snapshot.State == SessionState.Error ? HostErrorMapper.Map(snapshot.Error)
            : snapshot.State == SessionState.Cooldown && snapshot.Error == "stopNotSent" ? snapshot.Error : null,
        KeepAliveEnabled = snapshot.KeepAliveEnabled,
        ReconnectOffered = snapshot.ReconnectOffered,
        LeavePrompt = snapshot.LeavePrompt,
        HoldAtRisk = snapshot.HoldAtRisk,
        StartWaits = snapshot.StartWaits,
        HoldIsSmall = snapshot.HoldIsSmall,
        HoldHasNoStream = snapshot.HoldHasNoStream,
        MiniStream = snapshot.MiniStream,
        StreamFailure = snapshot.StreamFailure,
        UpdatedAt = snapshot.UpdatedAt.ToString("O")
    };

    private void StartTelemetry(string? vmIp)
    {
        StopTelemetry();
        if (string.IsNullOrWhiteSpace(vmIp))
        {
            return;
        }

        _telemetryVmIp = vmIp;
        _lastNetworkBytes = _dataMeter.Totals.BytesDown;
        _lastNetworkAt = _clock.UtcNow;
        _telemetryTimer = new System.Threading.Timer(_ => _ = TelemetryTickAsync(), null, TimeSpan.Zero, TimeSpan.FromSeconds(1));
    }

    /// <summary>
    /// A hold can last for hours, and what an adapter carried is lost if it goes
    /// away (another network, an unplugged cable) before it was read.
    /// </summary>
    private void StartHoldMeter(string? vmIp)
        => _holdMeterTimer = new System.Threading.Timer(
            _ =>
            {
                try
                {
                    _dataMeter.Sample(vmIp);
                    SaveRunningRecord();
                }
                catch
                {
                    // The next sample tries again.
                }
            },
            null,
            HoldMeterInterval,
            HoldMeterInterval);

    private void StopTelemetry()
    {
        _holdMeterTimer?.Dispose();
        _holdMeterTimer = null;
        _telemetryTimer?.Dispose();
        _telemetryTimer = null;
        _telemetryVmIp = null;
    }

    private async Task TelemetryTickAsync()
    {
        if (Interlocked.Exchange(ref _telemetryBusy, 1) != 0)
        {
            return;
        }

        try
        {
            if (_controller.Snapshot.State != SessionState.Streaming || string.IsNullOrWhiteSpace(_telemetryVmIp))
            {
                return;
            }

            double? pingMs = null;
            try
            {
                using var ping = new Ping();
                var reply = await ping.SendPingAsync(_telemetryVmIp, 1000);
                if (reply.Status == IPStatus.Success)
                {
                    pingMs = reply.RoundtripTime;
                }
            }
            catch
            {
                // ICMP may be blocked; other stats still update.
            }

            // Only the adapter that carries the stream: adding up all of them counts
            // a VPN twice, and traffic that never leaves this Mac as well.
            _dataMeter.Sample(_telemetryVmIp);
            var bytes = _dataMeter.Totals.BytesDown;
            var now = _clock.UtcNow;
            var seconds = Math.Max(0.2, (now - _lastNetworkAt).TotalSeconds);
            var delta = bytes >= _lastNetworkBytes ? bytes - _lastNetworkBytes : 0;
            var networkKbps = _dataMeter.IsRunning && bytes >= _lastNetworkBytes
                ? (int)Math.Round(delta * 8.0 / 1000.0 / seconds)
                : (int?)null;

            if (_telemetryTicks++ % 60 == 59)
            {
                SaveRunningRecord();
            }

            _lastNetworkBytes = bytes;
            _lastNetworkAt = now;

            _sink.Emit("session.streamStatusChanged", new UiStreamStatus
            {
                PingMs = pingMs,
                NetworkKbps = networkKbps
            });
        }
        catch
        {
            // Telemetry is best effort and must never affect the session.
        }
        finally
        {
            Interlocked.Exchange(ref _telemetryBusy, 0);
        }
    }

    private static UiStreamStatus ToUi(StreamStatus status) => new()
    {
        IncomingFps = status.IncomingFps,
        DecodingFps = status.DecodingFps,
        LatencyMs = status.LatencyMs,
        LatencyVarianceMs = status.LatencyVarianceMs,
        BitrateKbps = status.BitrateKbps,
        AudioChannels = status.AudioChannels,
        VideoWidth = status.VideoWidth,
        VideoHeight = status.VideoHeight,
        VideoFps = status.VideoFps,
        FirstVideoPacket = status.FirstVideoPacket,
        ConnectionStatus = status.ConnectionStatus,
        PingMs = status.PingMs,
        NetworkKbps = status.NetworkKbps,
        NetworkDropPercent = status.NetworkDropPercent,
        JitterDropPercent = status.JitterDropPercent,
        DecodeTimeMs = status.DecodeTimeMs
    };

    private static bool RecordingActive(UiRecordingStatus status) =>
        status.State is "Recording" or "Paused" or "Finalizing";

    private static UiStreamQuality ToUi(StreamQualityState state) => new()
    {
        Offer = state.Offer,
        Lowered = state.Lowered,
        BitrateKbps = state.BitrateKbps,
        CeilingKbps = state.CeilingKbps,
        Recording = state.Recording
    };

    private static UiRecordingRequest? ReadRecordingRequest(JsonElement? payload)
    {
        if (!payload.HasValue || payload.Value.ValueKind != JsonValueKind.Object)
        {
            return null;
        }

        var value = payload.Value;
        if (value.TryGetProperty("request", out var nested) && nested.ValueKind == JsonValueKind.Object)
        {
            value = nested;
        }

        return value.Deserialize<UiRecordingRequest>(HostJson.Options);
    }

    private IRecordingService RequireRecording()
        => _recording ?? throw new NovaBridgeException("recordingUnavailable", "Recording is not available on this host.");

    private async Task<bool> TryAdoptRunningClientAsync(CancellationToken ct)
    {
        try
        {
            if (await _controller.AdoptRunningClientAsync(ct))
            {
                Log("info", "adopted an existing stream client");
                return true;
            }
        }
        catch (Exception ex)
        {
            Log("warn", "client adoption failed: " + ex.Message);
        }

        return false;
    }

    private async Task TryOfferReconnectAsync(CancellationToken ct)
    {
        try
        {
            if (await _controller.TryOfferReconnectAsync(ct))
            {
                Log("info", "reconnect offered; waiting for the user to connect");
            }
        }
        catch (Exception ex)
        {
            Log("warn", "reconnect offer failed: " + ex.Message);
        }
    }

    private async Task<UiUpdateCheck> CheckUpdateAsync(CancellationToken ct)
    {
        try
        {
            var latest = await _environment.GetLatestVersionAsync(ct);

            // The server's version is an app/launcher version, not the API schema
            // (KnownVersions.Api). Comparing it against the schema made a
            // schema-only service bump block every client.
            if (!UpdateGate.IsUpdateRequired(latest))
            {
                return new UiUpdateCheck();
            }

            return new UiUpdateCheck
            {
                Available = true,
                LatestVersion = latest,
                DownloadUrl = "https://download.antcloud.co/Antcloudpc.msi"
            };
        }
        catch (Exception ex)
        {
            // A version check failure is reported honestly, never as up to date.
            Log("warn", "update check failed: " + ex.Message);
            return new UiUpdateCheck { Error = "Update check failed: " + ex.Message };
        }
    }

    private static bool IsAllowedUpdateUrl(string? url)
    {
        // Pinned to the operator's own endpoints. The rebrand domain
        // "antcloud-stream.org" was deliberately removed (audit H-2): it is
        // DNS-dead and would otherwise be a lapsed-domain takeover target.
        return Uri.TryCreate(url, UriKind.Absolute, out var uri) &&
               uri.Scheme == Uri.UriSchemeHttps &&
               (string.Equals(uri.Host, "download.antcloud.co", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(uri.Host, "antcloud.co", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(uri.Host, "www.antcloud.co", StringComparison.OrdinalIgnoreCase));
    }

    private async Task<UiUpdateDownload> DownloadAndVerifyUpdateAsync(CancellationToken ct)
    {
        try
        {
            var service = await _environment.GetServiceVersionAsync(ct);
            if (service is null || !UpdateGate.IsUpdateRequired(service.Version))
            {
                return new UiUpdateDownload { Ok = false, Error = "No newer update is available." };
            }

            var url = IsAllowedUpdateUrl(service.DownloadUrl)
                ? service.DownloadUrl!
                : "https://download.antcloud.co/Antcloudpc.msi";
            var directory = AppPaths.Data("updates");
            Directory.CreateDirectory(directory);
            var path = Path.Combine(directory, "Antcloud-update.msi");

            using (var http = new HttpClient { Timeout = TimeSpan.FromMinutes(5) })
            using (var response = await http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, ct))
            {
                response.EnsureSuccessStatusCode();
                await using var source = await response.Content.ReadAsStreamAsync(ct);
                await using var target = File.Create(path);
                await source.CopyToAsync(target, ct);
            }

            // Verification policy (audit H-2, fail closed): authenticity comes
            // only from a valid Authenticode signature whose signer certificate
            // matches the compiled-in publisher pin (UpdateVerification.PublisherPin).
            // The API-published SHA-256 stays an additional integrity check — it
            // travels over the same channel as the payload and never proves
            // authenticity. Unsigned updates are rejected even when the hash
            // matches. Until the pin is filled from a real code-signing
            // certificate (audit F-2), every download is rejected with
            // "publisher pin not configured".
            var publishedHash = string.IsNullOrWhiteSpace(service.Sha256)
                ? null
                : service.Sha256.Trim();
            var hashMatches = false;
            if (publishedHash is not null)
            {
                await using var stream = File.OpenRead(path);
                var hash = Convert.ToHexString(await System.Security.Cryptography.SHA256.HashDataAsync(stream, ct));
                hashMatches = string.Equals(hash, publishedHash, StringComparison.OrdinalIgnoreCase);
                if (!hashMatches)
                {
                    File.Delete(path);
                    return new UiUpdateDownload { Ok = false, Error = "Update checksum did not match the published hash." };
                }
            }

            var (signatureStatus, signerIdentity) = await GetAuthenticodeStatusAsync(path, ct);
            var verdict = UpdateVerification.Evaluate(
                publishedHash is not null,
                hashMatches,
                signatureStatus,
                signerIdentity,
                UpdateVerification.PublisherPin);
            if (!verdict.Ok)
            {
                Log("warn", "update rejected: " + verdict.Error);
                File.Delete(path);
                return new UiUpdateDownload { Ok = false, Error = verdict.Error };
            }

            var start = new ProcessStartInfo("msiexec.exe")
            {
                UseShellExecute = false
            };
            start.ArgumentList.Add("/i");
            start.ArgumentList.Add(path);
            Process.Start(start);
            return new UiUpdateDownload { Ok = true, Path = path };
        }
        catch (Exception ex)
        {
            return new UiUpdateDownload { Ok = false, Error = ex.Message };
        }
    }

    // Audit H-10: the probe must never hang. stderr is drained from the moment
    // the process starts (a full stderr pipe would otherwise deadlock stdout),
    // and the whole probe is bounded by a hard timeout that kills PowerShell.
    // Every failure path returns Unknown, which the update policy rejects.
    private static readonly TimeSpan SignatureProbeTimeout = TimeSpan.FromSeconds(30);

    private static async Task<(AuthenticodeStatus Status, string? SignerIdentity)> GetAuthenticodeStatusAsync(
        string path, CancellationToken ct)
    {
        try
        {
            var escaped = path.Replace("'", "''", StringComparison.Ordinal);
            var info = new ProcessStartInfo("powershell.exe")
            {
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                CreateNoWindow = true
            };
            info.ArgumentList.Add("-NoProfile");
            info.ArgumentList.Add("-NonInteractive");
            info.ArgumentList.Add("-Command");
            info.ArgumentList.Add(
                "$s = Get-AuthenticodeSignature -LiteralPath '" + escaped + "'; " +
                "if ($null -eq $s -or $null -eq $s.SignerCertificate) { Write-Output 'NotSigned;' } " +
                "else { Write-Output ('{0};{1}' -f $s.Status, [Convert]::ToBase64String($s.SignerCertificate.RawData)) }");
            using var process = Process.Start(info);
            if (process is null)
            {
                return (AuthenticodeStatus.Unknown, null);
            }

            // Continuous drain: the handler discards stderr so PowerShell can
            // never block writing to a full pipe (audit H-10).
            process.ErrorDataReceived += (_, _) => { };
            process.BeginErrorReadLine();

            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeout.CancelAfter(SignatureProbeTimeout);
            try
            {
                var output = await process.StandardOutput.ReadToEndAsync(timeout.Token);
                await process.WaitForExitAsync(timeout.Token);
                if (process.ExitCode != 0)
                {
                    return (AuthenticodeStatus.Unknown, null);
                }

                var line = output.Split(
                    '\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                    .LastOrDefault();
                if (line is null)
                {
                    return (AuthenticodeStatus.Unknown, null);
                }

                var separator = line.IndexOf(';');
                var statusText = (separator < 0 ? line : line[..separator]).Trim().ToLowerInvariant();
                var certificatePart = separator < 0 ? null : line[(separator + 1)..].Trim();
                var status = statusText switch
                {
                    "valid" => AuthenticodeStatus.Valid,
                    "notsigned" => AuthenticodeStatus.NotSigned,
                    _ => AuthenticodeStatus.Invalid
                };
                return (status, DecodeSignerIdentity(certificatePart));
            }
            catch (OperationCanceledException)
            {
                // Timed out or the caller cancelled: fail closed.
                return (AuthenticodeStatus.Unknown, null);
            }
            finally
            {
                if (!process.HasExited)
                {
                    try
                    {
                        process.Kill(entireProcessTree: true);
                    }
                    catch
                    {
                        // Best effort; the policy treats an unfinished probe as Unknown.
                    }
                }
            }
        }
        catch
        {
            return (AuthenticodeStatus.Unknown, null);
        }
    }

    /// <summary>
    /// Pin identity for the update signer: SHA-256 fingerprint (hex) of the
    /// signer certificate's raw DER bytes. Must match
    /// <see cref="UpdateVerification.PublisherPin"/> (compared case-insensitively).
    /// </summary>
    private static string? DecodeSignerIdentity(string? certificateBase64)
    {
        if (string.IsNullOrEmpty(certificateBase64))
        {
            return null;
        }

        try
        {
            var rawCertificate = Convert.FromBase64String(certificateBase64);
            var fingerprint = System.Security.Cryptography.SHA256.HashData(rawCertificate);
            return Convert.ToHexString(fingerprint);
        }
        catch (FormatException)
        {
            return null;
        }
    }

    private static UiStreamSettings ReadSettings(JsonElement? payload)
    {
        if (!payload.HasValue || payload.Value.ValueKind != JsonValueKind.Object ||
            !payload.Value.TryGetProperty("settings", out var settings) ||
            settings.ValueKind != JsonValueKind.Object)
        {
            throw new NovaBridgeException("unknown", "settings payload is missing.");
        }

        return settings.Deserialize<UiStreamSettings>(HostJson.Options)
               ?? throw new NovaBridgeException("unknown", "settings payload is invalid.");
    }

    private static string RequireString(JsonElement? payload, string name)
    {
        var value = OptionalString(payload, name);
        if (string.IsNullOrWhiteSpace(value))
        {
            throw new NovaBridgeException("unknown", $"{name} is required.");
        }

        return value;
    }

    private static string? OptionalString(JsonElement? payload, string name)
    {
        if (payload.HasValue && payload.Value.ValueKind == JsonValueKind.Object &&
            payload.Value.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String)
        {
            return value.GetString();
        }

        return null;
    }

    private static bool ReadBool(JsonElement? payload, string name)
    {
        if (payload.HasValue && payload.Value.ValueKind == JsonValueKind.Object &&
            payload.Value.TryGetProperty(name, out var value))
        {
            return value.ValueKind == JsonValueKind.True;
        }

        return false;
    }

    private SessionController RequireHoldTimerController()
    {
        return _controller as SessionController
               ?? throw new NovaBridgeException("holdTimerUnsupported",
                   "The hold timer is not available in this build.");
    }

    private static int ReadHoldMinutes(JsonElement? payload)
    {
        if (!payload.HasValue || payload.Value.ValueKind != JsonValueKind.Object ||
            !payload.Value.TryGetProperty("minutes", out var value) ||
            value.ValueKind != JsonValueKind.Number ||
            !value.TryGetInt32(out var minutes) ||
            minutes < 0 || minutes > 1440)
        {
            throw new NovaBridgeException("invalidHoldTimer",
                "minutes must be an integer from 0 to 1440.");
        }

        return minutes;
    }

    private static string ReadDesktopNotificationKind(JsonElement? payload)
    {
        if (!payload.HasValue || payload.Value.ValueKind != JsonValueKind.Object ||
            !payload.Value.TryGetProperty("kind", out var value) ||
            value.ValueKind != JsonValueKind.String)
        {
            throw new NovaBridgeException("invalidNotificationKind",
                "kind must be one of ready, failed, low, lost, done, test.");
        }

        var kind = value.GetString();
        if (kind is "ready" or "failed" or "low" or "lost" or "done" or "test")
        {
            return kind;
        }

        throw new NovaBridgeException("invalidNotificationKind",
            "kind must be one of ready, failed, low, lost, done, test.");
    }

    private static StartSchedule ReadSchedule(JsonElement? payload)
    {
        if (!payload.HasValue || payload.Value.ValueKind != JsonValueKind.Object)
        {
            throw new NovaBridgeException("scheduleInvalid", "Schedule details are missing.");
        }

        try
        {
            return JsonSerializer.Deserialize<StartSchedule>(payload.Value.GetRawText(), HostJson.Options)
                   ?? throw new NovaBridgeException("scheduleInvalid", "Schedule details are missing.");
        }
        catch (JsonException)
        {
            throw new NovaBridgeException("scheduleInvalid", "Schedule details are invalid.");
        }
    }
}
