using System.Globalization;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Services;

public sealed partial class SessionController : ISessionController
{
    private readonly IAntcloudApi _api;
    private readonly ISocketSession _socket;
    private readonly IClientLauncher _launcher;
    private readonly ITokenStore _tokens;
    private readonly IClock _clock;
    private readonly SessionControllerOptions _options;
    private readonly IVmAddressResolver _addressResolver;
    private readonly IHeldSessionStore _heldSessions;
    private readonly object _gate = new();
    private readonly SemaphoreSlim _authGate = new(1, 1);
    private int _authGeneration;

    private SessionSnapshot _snapshot;
    private PlanSnapshot? _plan;
    private StreamStatus? _streamStatus;
    private string? _accessToken;
    private StreamSettings _settings = StreamSettings.Default;
    private bool _keepAliveRequested;
    private StreamLeaveAction _leaveAction = StreamLeaveAction.Ask;
    private int _readyHandled;
    private int _readyEpoch;
    private volatile bool _stopping;
    /// <summary>Done when the running stop is over. A start waits for that.</summary>
    private Task<StopResult> _stopDone = Task.FromResult(default(StopResult));
    private IClientProcess? _client;
    private bool _clientAdopted;
    // The output feed of the currently owned client. A retired process's
    // reader keeps its OutputLine subscription alive until it is explicitly
    // detached, so the feed is tracked here to unsubscribe on retire/replace
    // and FeedClientLogLine ignores any source that is not the current client.
    private IClientProcess? _clientLogSource;
    private EventHandler<string>? _clientLogHandler;
    private CancellationTokenSource? _connectAttempt;
    private static readonly TimeSpan AccessTokenFreshFor = TimeSpan.FromMinutes(10);
    private static readonly TimeSpan TokenRefreshWait = TimeSpan.FromSeconds(5);
    private DateTimeOffset _accessTokenAt;
    private Task<bool>? _tokenRefresh;
    private int _tokenRefreshGeneration;
    private Task<bool>? _planRefresh;
    private int _planRefreshGeneration;
    private readonly SemaphoreSlim _planRefreshGate = new(1, 1);
    /// <summary>The newest sign-in, for as long as the store refuses to keep it.
    /// The one it still holds is used up.</summary>
    private string? _unsavedRefreshToken;
    private Task<PlanSnapshot>? _savedSignIn;
    private int _savedSignInGeneration;
    /// <summary>Counts the stops the user asked for, so that a start they came
    /// in between of does not go on.</summary>
    private int _userStops;
    private CancellationTokenSource? _startAttempt;
    private CancellationTokenSource? _capacityCts;
    private Task? _capacityTask;
    private bool _clientQuitRequested;
    private int _streamLossSignalled;
    private bool _clientVideoStarted;
    // Startup steps of the hidden client's current process seen in its log,
    // and a counter bumped whenever one of them arrives for the first time.
    // The client's reader feeds them from another thread.
    private int _holdClientStepMask;
    private int _holdClientProgress;
    private bool _clientPairing;
    private bool _clientPairingFailed;
    private string? _clientPairingError;
    private CancellationTokenSource? _holdPinAuthCts;
    private int _holdPairingRetries;
    // Timestamps of background hold-client launches inside the current window.
    // Bounds a client crash loop so it cannot spawn a client forever.
    private readonly List<DateTimeOffset> _holdClientLaunches = new();
    private bool _holdLaunchLimiterNotified;
    private int _autoReconnectAttempts;
    private DateTimeOffset? _lastShutdown;
    private DateTimeOffset? _lastClientExitAt;
    // The UI can fire Connect twice while the first attempt is still retiring
    // the held client / launching. Two overlapping attaches make the vendor
    // report 'dual' or reset the socket, so only one connect may run at a time.
    private int _connectInFlight;
    private int _startInFlight;
    private int _quietSocketDrop;
    private int _reconnectSocketAttemptActive;
    private int _reconnectSocketAttemptRejected;
    private TaskCompletionSource<bool>? _reconnectSocketAttemptDecision;
    private int _dualRejoinInProgress;
    private CancellationTokenSource? _socketRetryCts;
    private int _socketRetryAttemptActive;
    private TaskCompletionSource<bool>? _socketRetryDecision;
    /// <summary>The connection was opened again during a stream, and the server has
    /// not yet said that it belongs to the running PC.</summary>
    private volatile bool _socketUnproven;
    // The vendor keeps an ended stream lease for the same 90-second window the
    // official launcher enforces (its LastShutdownTime check). Starting a new
    // socket inside that window is answered with `inactive dual`.
    private static readonly TimeSpan SessionLeaseGrace = TimeSpan.FromSeconds(90);
    private static readonly TimeSpan DetachCheckLimit = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan CapacityMinimumWait = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan CapacityProbePoll = TimeSpan.FromMilliseconds(250);

    // How long one capacity request may stay unanswered. "Full" comes within 17 s, but
    // a free host was often announced only after 20 to 38 s, so hanging up early throws
    // that host away.
    private static readonly TimeSpan CapacityAnswerTimeout = TimeSpan.FromSeconds(60);
    private DateTimeOffset? _lastSessionLossAt;
    private volatile bool _leaseWaitInProgress;
    // True once this start has asked the server for the PC.
    private volatile bool _startConnectCalled;
    // True while the hidden hold client owns the vendor stream, so the
    // keepalive heartbeat re-asserts the same low profile instead of the
    // user's full stream settings.
    private volatile bool _holdProfileActive;
    private Timer? _keepAliveTimer;
    private int _keepAliveHeartbeatBusy;
    private Task? _holdClientTask;
    private bool _holdClientWanted;
    private TaskCompletionSource? _holdLaunchSignal;

    public SessionController(
        IAntcloudApi api,
        ISocketSession socket,
        IClientLauncher launcher,
        ITokenStore tokens,
        IClock clock,
        SessionControllerOptions? options = null,
        IVmAddressResolver? addressResolver = null,
        IHeldSessionStore? heldSessions = null)
    {
        _api = api ?? throw new ArgumentNullException(nameof(api));
        _socket = socket ?? throw new ArgumentNullException(nameof(socket));
        _launcher = launcher ?? throw new ArgumentNullException(nameof(launcher));
        _tokens = tokens ?? throw new ArgumentNullException(nameof(tokens));
        _clock = clock ?? throw new ArgumentNullException(nameof(clock));
        _options = options ?? new SessionControllerOptions();
        _quality = new AutoQualityPolicy(_options.AutoQuality);
        _addressResolver = addressResolver ?? new PassThroughVmAddressResolver();
        // Default to memory: a controller must not touch the user's profile
        // unless the host opts in with a real store. Tests rely on this.
        _heldSessions = heldSessions ?? new InMemoryHeldSessionStore();
        _snapshot = new SessionSnapshot { State = SessionState.LoggedOut, UpdatedAt = _clock.UtcNow };

        _socket.EventReceived += OnSocketEvent;
        _socket.Disconnected += OnSocketDisconnected;
    }

    public SessionSnapshot Snapshot
    {
        get
        {
            lock (_gate)
            {
                return _snapshot;
            }
        }
    }

    public PlanSnapshot? Plan => _plan;
    public IClock? Clock => _clock;

    /// <summary>
    /// Reason for the most recent StopInternalAsync. The history store uses it
    /// to distinguish a user stop from a vendor reset or lost connection.
    /// </summary>
    public string? LastStopReason { get; private set; }
    public bool HasRecordedVm => _heldSessions.Load() is not null;

    public StreamLeaveAction LeaveAction
    {
        get
        {
            lock (_gate)
            {
                return _leaveAction;
            }
        }
        set
        {
            IClientProcess? client;
            lock (_gate)
            {
                if (_leaveAction == value)
                {
                    return;
                }

                _leaveAction = value;
                client = _client;
            }

            if (client is { HasExited: false })
            {
                _ = client.SetKeepAliveAsync(value != StreamLeaveAction.Stop);
            }

            Diagnostic?.Invoke(this, "leave action -> " + value);
        }
    }

    public event EventHandler<SessionSnapshot>? SnapshotChanged;
    public event EventHandler<PlanSnapshot>? PlanChanged;
    public event EventHandler<StreamStatus>? StreamStatusChanged;
    public event EventHandler<int>? TimeLeftWarning;
    public event EventHandler? KeepAliveRequested;
    public event EventHandler? MicToggleRequested;
    public event EventHandler? LauncherRequested;
    public event EventHandler<string>? Diagnostic;

    /// <summary>
    /// Signs in with the saved sign-in. Its token works once and is then replaced, so
    /// callers at the same time share one request, and giving up does not cancel it.
    /// </summary>
    public Task<PlanSnapshot> LoginWithRefreshAsync(CancellationToken ct = default)
    {
        lock (_gate)
        {
            var authGeneration = CaptureAuthGeneration();
            if (_savedSignIn is null || _savedSignIn.IsCompleted || _savedSignInGeneration != authGeneration)
            {
                _savedSignIn = Task.Run(() => SignInWithSavedAsync(authGeneration, CancellationToken.None), CancellationToken.None);
                _savedSignInGeneration = authGeneration;
                ObserveTaskFault(_savedSignIn);
            }

            return _savedSignIn.WaitAsync(ct);
        }
    }

    private async Task<PlanSnapshot> SignInWithSavedAsync(int authGeneration, CancellationToken ct)
    {
        var refreshToken = _unsavedRefreshToken ?? await _tokens.LoadRefreshTokenAsync(ct);
        if (string.IsNullOrWhiteSpace(refreshToken))
        {
            throw new InvalidOperationException("No refresh token is stored. Log in first.");
        }

        var refreshed = await _api.RefreshAsync(refreshToken, ct);
        await SaveRefreshedTokenIfCurrentAsync(authGeneration, refreshed.RefreshToken, ct);
        var user = await _api.GetMeAsync(refreshed.AccessToken, ct);
        return await CommitSignedInStateAsync(authGeneration, refreshed.AccessToken, user, ct);
    }

    public async Task<PlanSnapshot> LoginAsync(string email, string password, CancellationToken ct = default)
    {
        var authGeneration = CaptureAuthGeneration();
        var result = await _api.LoginAsync(email, password, ct);
        authGeneration = ReplaceEarlierSignIns(authGeneration);
        await SaveRefreshedTokenIfCurrentAsync(authGeneration, result.RefreshToken, ct);
        return await CommitSignedInStateAsync(authGeneration, result.AccessToken, result.User, ct);
    }

    public async Task SendOtpAsync(string phone, CancellationToken ct = default)
    {
        var result = await _api.SendOtpAsync(phone, ct);
        if (!result.Sent)
        {
            throw new InvalidOperationException("OTP could not be sent: " + (result.Message ?? "unknown error"));
        }
    }

    public Task ForgotPasswordAsync(string email, CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(email))
        {
            throw new InvalidOperationException("Email is required.");
        }

        return _api.ForgotPasswordAsync(email.Trim(), ct);
    }

    public async Task<PlanSnapshot> LoginWithOtpAsync(string phone, string otp, CancellationToken ct = default)
    {
        var authGeneration = CaptureAuthGeneration();
        var result = await _api.LoginWithOtpAsync(phone, otp, ct);
        authGeneration = ReplaceEarlierSignIns(authGeneration);
        await SaveRefreshedTokenIfCurrentAsync(authGeneration, result.RefreshToken, ct);
        return await CommitSignedInStateAsync(authGeneration, result.AccessToken, result.User, ct);
    }

    public async Task LogoutAsync(CancellationToken ct = default)
    {
        Interlocked.Increment(ref _authGeneration);
        CancelHoldTimer();
        // Sign-out is reachable mid-stream (Ctrl+Alt+N surfaces the launcher
        // over a fullscreen stream). The live stream, control socket and
        // client process must not survive it: they would keep burning plan
        // minutes behind the login screen. StopInternalAsync needs no token
        // and every step inside is individually guarded, but the teardown is
        // still best effort with a bounded timeout so sign-out always
        // completes even if the vendor socket is wedged.
        try
        {
            using var teardown = CancellationTokenSource.CreateLinkedTokenSource(ct);
            teardown.CancelAfter(TimeSpan.FromSeconds(5));
            await StopInternalAsync("logged out", error: false, teardown.Token);
        }
        catch
        {
            // Teardown is best effort; local sign-out must always finish.
        }

        CancelCapacityWait();
        StopKeepAliveHeartbeat();

        // Clear the local credential BEFORE calling the server. The login
        // screen auto-imports a saved token; if clearing races with navigation
        // it silently signs the user straight back in.
        // From here on nothing cancels it: half signed out would be signed in at the next start.
        string? token;
        await _authGate.WaitAsync(CancellationToken.None);
        try
        {
            // Again: what began during the teardown must not sign back in either.
            Interlocked.Increment(ref _authGeneration);
            token = _accessToken;
            _accessToken = null;
            _unsavedRefreshToken = null;
            try
            {
                await _tokens.ClearAsync(CancellationToken.None);
            }
            catch (Exception ex)
            {
                // The user is signed out here and at the server all the same.
                Diagnostic?.Invoke(this, "saved sign-in could not be removed: " + ex.Message);
            }

            _plan = null;
            _lastShutdown = null;
            SetSnapshot(s => s with
            {
                State = SessionState.LoggedOut,
                Error = null,
                VmIp = null,
                TimeLeftMinutes = null,
                KeepAliveEnabled = false,
                QueuePosition = null,
                LeavePrompt = false,
                HoldAtRisk = false,
                StartWaits = false
            });
        }
        finally
        {
            _authGate.Release();
        }

        if (string.IsNullOrWhiteSpace(token))
        {
            return;
        }

        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeout.CancelAfter(TimeSpan.FromSeconds(5));
            await _api.LogoutAsync(token, timeout.Token);
        }
        catch
        {
            // Local sign-out already completed; remote revocation is best effort.
        }
    }

    private int CaptureAuthGeneration() => Volatile.Read(ref _authGeneration);

    private bool IsAuthGenerationCurrent(int authGeneration) =>
        Volatile.Read(ref _authGeneration) == authGeneration;

    /// <summary>
    /// The user has just signed in by hand. A saved sign-in that is still waiting for its
    /// answer must not replace that later, perhaps with another account.
    /// </summary>
    private int ReplaceEarlierSignIns(int authGeneration)
        => Interlocked.CompareExchange(ref _authGeneration, authGeneration + 1, authGeneration) == authGeneration
            ? authGeneration + 1
            : throw SignInReplaced();

    private static InvalidOperationException SignInReplaced()
        => new("You signed out, or signed in another way, in the meantime.");

    private async Task SaveRefreshedTokenIfCurrentAsync(
        int authGeneration,
        string? refreshToken,
        CancellationToken ct)
    {
        if (string.IsNullOrWhiteSpace(refreshToken))
        {
            return;
        }

        await _authGate.WaitAsync(ct);
        try
        {
            if (!IsAuthGenerationCurrent(authGeneration))
            {
                return;
            }

            await KeepRefreshTokenAsync(refreshToken, ct);
        }
        finally
        {
            _authGate.Release();
        }
    }

    /// <summary>
    /// Being able to remember the sign-in is no condition for using it: when the
    /// store refuses, the token stays in memory and the next renewal tries again.
    /// </summary>
    private async Task KeepRefreshTokenAsync(string refreshToken, CancellationToken ct)
    {
        _unsavedRefreshToken = refreshToken;
        try
        {
            await _tokens.SaveRefreshTokenAsync(refreshToken, ct);
            _unsavedRefreshToken = null;
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "sign-in could not be saved; keeping it in memory: " + ex.Message);
        }
    }

    private async Task<PlanSnapshot> CommitSignedInStateAsync(
        int authGeneration,
        string accessToken,
        AccountUser user,
        CancellationToken ct)
    {
        var plan = CreatePlanSnapshot(user);
        await _authGate.WaitAsync(ct);
        try
        {
            if (!IsAuthGenerationCurrent(authGeneration))
            {
                // Handing out the plan would show somebody as signed in who is not.
                throw SignInReplaced();
            }

            _accessToken = accessToken;
            _accessTokenAt = _clock.UtcNow;
            _plan = plan;
            // Restoring sign-in can finish after the owner has already started the PC.
            TrySetSnapshot(s => s.State is SessionState.LoggedOut or SessionState.Idle or SessionState.Error,
                s => s with { State = SessionState.Idle, Error = null });
        }
        finally
        {
            _authGate.Release();
        }

        PlanChanged?.Invoke(this, plan);
        return plan;
    }

    private PlanSnapshot CreatePlanSnapshot(AccountUser user) => PlanCalculator.Create(user, _clock.UtcNow);

    public Task<bool> RefreshPlanAsync(CancellationToken ct = default)
    {
        lock (_gate)
        {
            var authGeneration = CaptureAuthGeneration();
            if (!CanRefreshPlanLocked(authGeneration))
            {
                return Task.FromResult(false);
            }

            if (_planRefresh is null || _planRefresh.IsCompleted || _planRefreshGeneration != authGeneration)
            {
                _planRefresh = Task.Run(() => RefreshPlanCoreAsync(authGeneration, CancellationToken.None), CancellationToken.None);
                _planRefreshGeneration = authGeneration;
                ObserveTaskFault(_planRefresh);
            }

            return _planRefresh.WaitAsync(ct);
        }
    }

    private bool CanRefreshPlanLocked(int authGeneration) =>
        IsAuthGenerationCurrent(authGeneration) &&
        _snapshot.State == SessionState.Idle &&
        _plan is not null &&
        !string.IsNullOrWhiteSpace(_accessToken);

    private bool IsPlanRefreshEligible(int authGeneration)
    {
        lock (_gate)
        {
            return CanRefreshPlanLocked(authGeneration);
        }
    }

    private async Task<bool> RefreshPlanCoreAsync(int authGeneration, CancellationToken ct)
    {
        await _planRefreshGate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            if (!IsPlanRefreshEligible(authGeneration))
            {
                return false;
            }

            await EnsureFreshAccessTokenAsync(ct).ConfigureAwait(false);

            string? token;
            PlanSnapshot? before;
            await _authGate.WaitAsync(ct).ConfigureAwait(false);
            try
            {
                if (!IsPlanRefreshEligible(authGeneration))
                {
                    return false;
                }

                token = _accessToken;
                before = _plan;
            }
            finally
            {
                _authGate.Release();
            }

            if (string.IsNullOrWhiteSpace(token) || before is null)
            {
                return false;
            }

            var user = await _api.GetMeAsync(token, ct).ConfigureAwait(false);
            var plan = CreatePlanSnapshot(user);

            var taken = false;
            await _authGate.WaitAsync(ct).ConfigureAwait(false);
            try
            {
                bool idle;
                lock (_gate)
                {
                    idle = _snapshot.State == SessionState.Idle;
                }

                if (IsAuthGenerationCurrent(authGeneration) &&
                    _accessToken is not null &&
                    _plan is not null &&
                    string.Equals(_plan.AccountHash, before.AccountHash, StringComparison.Ordinal) &&
                    string.Equals(plan.AccountHash, before.AccountHash, StringComparison.Ordinal) &&
                    idle)
                {
                    _plan = plan;
                    taken = true;
                }
            }
            finally
            {
                _authGate.Release();
            }

            if (!taken || !IsAuthGenerationCurrent(authGeneration))
            {
                return false;
            }

            // The time left on the socket belonged to the last session; the fresh plan counts now.
            TrySetSnapshot(
                s => s.State == SessionState.Idle && s.TimeLeftMinutes is not null &&
                     IsAuthGenerationCurrent(authGeneration),
                s => s with { TimeLeftMinutes = null });
            PlanChanged?.Invoke(this, plan);
            return true;
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "plan refresh failed: " + ex.Message);
            return false;
        }
        finally
        {
            _planRefreshGate.Release();
        }
    }

    public async Task<bool> AdoptRunningClientAsync(CancellationToken ct = default)
    {
        if (_client is { HasExited: false })
        {
            return true;
        }

        IClientProcess? attached;
        try
        {
            attached = _launcher.TryAttachRunning();
        }
        catch
        {
            return false;
        }

        if (attached is null || attached.HasExited)
        {
            return false;
        }

        // Reset the pairing state BEFORE the adopted process can report a line:
        // its reader runs on another thread, and a failure emitted between the
        // subscription and the reset would be silently wiped.
        _clientQuitRequested = false;
        _autoReconnectAttempts = 0;
        _clientVideoStarted = false;
        ResetHoldClientProgress();
        _clientPairing = false;
        _clientPairingFailed = false;
        _clientPairingError = null;

        lock (_gate)
        {
            _client = attached;
            _clientAdopted = true;
        }

        AttachClientLogFeed(attached);
        _ = attached.SetKeepAliveAsync(LeaveAction != StreamLeaveAction.Stop);
        _ = MonitorClientAsync(attached);

        try
        {
            var vmIp = await _api.GetVmIpAsync(_accessToken!, ct);
            if (!string.IsNullOrWhiteSpace(vmIp))
            {
                SetSnapshot(s => s with { VmIp = vmIp });
            }
        }
        catch
        {
            // The VM IP may lag; the attached client still has its session.
        }

        var opened = false;
        if (!_socket.IsConnected)
        {
            try
            {
                await _socket.ConnectAsync(BuildSocketOptions(_settings), ct);
                opened = true;
            }
            catch (Exception ex)
            {
                Diagnostic?.Invoke(this, "adopted client socket failed: " + ex.Message);
            }
        }

        var recorded = _heldSessions.Load();
        var recordedOnSince = recorded?.OnSince ?? recorded?.StartedAt;
        var visible = attached.IsVisible;
        if (!TrySetSnapshot(
                s => ReferenceEquals(_client, attached) && !attached.HasExited && s.State != SessionState.LoggedOut,
                s => s with
                {
                    State = visible ? SessionState.Streaming : SessionState.KeepAlive,
                    KeepAliveEnabled = !visible,
                    Error = null,
                    QueuePosition = null,
                    LeavePrompt = false,
                    OnSince = s.OnSince ?? recordedOnSince
                }))
        {
            // It was already closing, and nobody would notice that it is gone.
            Diagnostic?.Invoke(this, "the running client ended while it was adopted");
            DetachClientLogFeed(attached);
            if (opened)
            {
                await DropSocketQuietlyAsync();
            }

            return false;
        }

        if (!visible)
        {
            StartKeepAliveHeartbeat();
        }
        else
        {
            try
            {
                await _socket.EmitAsync("control", "video", ct);
            }
            catch
            {
                // The old session may already be gone; the client will tell us.
            }
        }

        Diagnostic?.Invoke(this, visible
            ? "adopted the running client (streaming)"
            : "adopted the running client (held warm)");
        return true;
    }

    /// <summary>
    /// A clock corrected back after sign-in must not make an old token look fresh.
    /// </summary>
    private TimeSpan AccessTokenAge
    {
        get
        {
            var age = _clock.UtcNow - _accessTokenAt;
            return age < TimeSpan.Zero ? TimeSpan.MaxValue : age;
        }
    }

    /// <summary>
    /// Renews an ageing access token before a reconnect. Best effort: a failed
    /// or slow refresh keeps the current token. The request itself is shared
    /// and never cancelled, because losing a rotated refresh token would sign
    /// the user out.
    /// </summary>
    private async Task EnsureFreshAccessTokenAsync(CancellationToken ct, bool force = false)
    {
        if (!force && AccessTokenAge < AccessTokenFreshFor)
        {
            return;
        }

        try
        {
            await SharedTokenRefresh().WaitAsync(TokenRefreshWait, ct);
        }
        catch (Exception ex) when (!ct.IsCancellationRequested)
        {
            Diagnostic?.Invoke(this, "access token refresh skipped: " + ex.Message);
        }
    }

    private Task<bool> SharedTokenRefresh()
    {
        lock (_gate)
        {
            // A renewal of an earlier sign-in answers false; it is not for this one.
            var authGeneration = CaptureAuthGeneration();
            if (_tokenRefresh is null || _tokenRefresh.IsCompleted || _tokenRefreshGeneration != authGeneration)
            {
                _tokenRefresh = RefreshAccessTokenAsync(CancellationToken.None);
                _tokenRefreshGeneration = authGeneration;
                ObserveTaskFault(_tokenRefresh);
            }

            return _tokenRefresh;
        }
    }

    private async Task<bool> RefreshAccessTokenAsync(CancellationToken ct)
    {
        var authGeneration = CaptureAuthGeneration();
        var refreshToken = _unsavedRefreshToken ?? await _tokens.LoadRefreshTokenAsync(ct);
        if (string.IsNullOrWhiteSpace(refreshToken))
        {
            return IsAuthGenerationCurrent(authGeneration);
        }

        var refreshed = await _api.RefreshAsync(refreshToken, ct);
        await _authGate.WaitAsync(ct);
        try
        {
            if (!IsAuthGenerationCurrent(authGeneration))
            {
                return false;
            }

            if (!string.IsNullOrWhiteSpace(refreshed.RefreshToken))
            {
                await KeepRefreshTokenAsync(refreshed.RefreshToken, ct);
            }

            if (!string.IsNullOrWhiteSpace(refreshed.AccessToken))
            {
                _accessToken = refreshed.AccessToken;
                _accessTokenAt = _clock.UtcNow;
            }

            return true;
        }
        finally
        {
            _authGate.Release();
        }
    }

    public async Task StartAsync(StartSessionOptions options, CancellationToken ct = default)
    {
        var userStops = Volatile.Read(ref _userStops);
        if (Interlocked.CompareExchange(ref _startInFlight, 1, 0) != 0)
        {
            // The official launcher has a start lock; a second Start while the
            // first is waiting for a lease or booting must not open a socket.
            // But the user's click must not vanish either: wait for the one in
            // flight and then re-run, so the click either succeeds or reports a
            // real failure instead of doing nothing visible.
            Diagnostic?.Invoke(this, "start queued behind an in-flight start");
            if (!await WaitForStartSlotAsync(ct) ||
                Interlocked.CompareExchange(ref _startInFlight, 1, 0) != 0)
            {
                // A start that shows its progress goes on. An error over it would only be wrong.
                if (!TrySetSnapshot(
                        s => s.State is SessionState.Idle or SessionState.Error or SessionState.Cooldown && !s.StartWaits,
                        s => s with
                        {
                            State = SessionState.Error,
                            Error = "The previous start is still finishing. Try again in a moment."
                        }))
                {
                    Diagnostic?.Invoke(this, "start dropped; the one in flight goes on");
                }

                return;
            }
        }

        try
        {
            if (!TrySuspendHoldTimerForActivity())
            {
                return;
            }

            await _stopDone.WaitAsync(ct);
            using var attempt = CancellationTokenSource.CreateLinkedTokenSource(ct);
            lock (_gate)
            {
                if (_holdShutdown || userStops != _userStops ||
                    (options.ScheduledAccountHash is { } account && _plan?.AccountHash != account))
                {
                    Diagnostic?.Invoke(this, "start abandoned; stopped before it began");
                    return;
                }

                _startAttempt = attempt;
            }

            try
            {
                await StartAsyncGuarded(options, attempt.Token);
            }
            catch (Exception ex) when (attempt.IsCancellationRequested && !ct.IsCancellationRequested)
            {
                // Stop or sign-out came in between, so its failure is not news.
                Diagnostic?.Invoke(this, "start abandoned: " + ex.Message);
            }
            catch (OperationCanceledException ex) when (Snapshot.State is SessionState.Starting or SessionState.Booting)
            {
                SetError(ex.Message);
                throw;
            }
            finally
            {
                lock (_gate)
                {
                    _startAttempt = null;
                }
            }
        }
        finally
        {
            Interlocked.Exchange(ref _startInFlight, 0);
            RestoreHoldTimer();
        }
    }

    /// <summary>
    /// Wait for the in-flight start to release the slot. Returns false when the
    /// caller should report failure instead of proceeding.
    /// </summary>
    private async Task<bool> WaitForStartSlotAsync(CancellationToken ct)
    {
        var deadline = _clock.UtcNow + _options.InFlightWaitTimeout;
        while (_clock.UtcNow < deadline)
        {
            if (Volatile.Read(ref _startInFlight) == 0)
            {
                return true;
            }

            await _clock.DelayAsync(TimeSpan.FromMilliseconds(200), ct);
        }

        return false;
    }

    private static bool IsDuplicateActiveStart(SessionSnapshot snapshot) =>
        snapshot.State is SessionState.Streaming or SessionState.Connecting ||
        (snapshot.State == SessionState.Ready && snapshot.ReconnectOffered);

    private async Task StartAsyncGuarded(StartSessionOptions options, CancellationToken ct)
    {
        var initial = Snapshot;
        if (IsDuplicateActiveStart(initial) ||
            (IsBootEligible(initial) && _socket.IsConnected))
        {
            // Also while Antcloud is answering: asking again would only throw away
            // the place, and nothing says that the PC is ready.
            Diagnostic?.Invoke(this, "duplicate start ignored in " + initial.State);
            return;
        }

        await StopCapacityWaitAsync();

        var current = Snapshot;
        if (IsDuplicateActiveStart(current))
        {
            return;
        }

        // Only here: a second Start must not make the first one look as if it had asked for nothing.
        _startConnectCalled = false;

        if (current.State == SessionState.KeepAlive && !_socket.IsConnected)
        {
            // A hidden stream holds the PC. A new session would throw it away.
            Diagnostic?.Invoke(this, "start ignored; the PC is already kept on");
            return;
        }

        CancelSocketRetry();
        _autoReconnectAttempts = 0;
        _clientQuitRequested = false;
        ResetHoldClientLaunchBudget();

        // The vendor launcher keeps the server session alive when you go back
        // home. Reuse that socket instead of opening a second session (which
        // the server answers with a reset or a duplicate stream). This applies
        // even after an error: a connected socket still owns the VM session.
        var state = current.State;
        if (_socket.IsConnected)
        {
            _settings = options.Settings ?? _settings;
            _keepAliveRequested = options.KeepAlive;
            if (state is not (SessionState.Ready or SessionState.KeepAlive))
            {
                _lastSessionLossAt = null;
                if (TrySetSnapshot(
                        s => !_stopping &&
                             s.State is not (SessionState.Streaming or SessionState.Connecting or SessionState.LoggedOut),
                        s => s with
                        {
                            State = ConnectedState(),
                            Error = null,
                            KeepAliveEnabled = false,
                            QueuePosition = null
                        }))
                {
                    Diagnostic?.Invoke(this, "start reused the existing session socket after " + state);
                }

                return;
            }

            if (state == SessionState.KeepAlive)
            {
                StopKeepAliveHeartbeat();
                TrySetSnapshot(
                    s => s.State == SessionState.KeepAlive,
                    s => s with
                    {
                        State = SessionState.Ready,
                        Error = null,
                        KeepAliveEnabled = false,
                        QueuePosition = null
                    });
            }

            Diagnostic?.Invoke(this, "start reused the existing session socket");
            return;
        }

        // The socket is gone but the VM/session may still be alive. The
        // official launcher's recovery path is GetVmIp + launch the client
        // directly at that VM; do that before falling back to a new session.
        if (_lastSessionLossAt is not null &&
            await TryReattachExistingSessionAsync(options.Settings ?? _settings, ct))
        {
            return;
        }

        // This process never saw the loss (typically an app restart) but the
        // previous run recorded a VM it was attached to. Ask the vendor whether
        // that VM is still up and adopt it instead of requesting a second
        // session — which the server answers with "another session in progress".
        if (_lastSessionLossAt is null &&
            await TryAdoptRecordedVmAsync(options.Settings ?? _settings, ct))
        {
            return;
        }

        // The socket is gone and no live VM could be attached. The vendor may
        // still be holding the stream lease; wait it out before a new socket.
        if (_lastSessionLossAt is { } lostAt)
        {
            var remaining = SessionLeaseGrace - (_clock.UtcNow - lostAt);
            if (remaining > TimeSpan.Zero)
            {
                _leaseWaitInProgress = true;
                try
                {
                    SetSnapshot(s => s with
                    {
                        State = SessionState.Cooldown,
                        Error = "Previous session is still releasing.",
                        KeepAliveEnabled = false,
                        QueuePosition = null,
                        StartWaits = true
                    });
                    Diagnostic?.Invoke(this,
                        $"waiting {remaining.TotalSeconds:0}s for the previous session lease");
                    await _clock.DelayAsync(remaining + TimeSpan.FromSeconds(2), ct);
                }
                finally
                {
                    _leaseWaitInProgress = false;
                    TrySetSnapshot(s => s.StartWaits, s => s with { StartWaits = false });
                }
            }

            _lastSessionLossAt = null;
        }

        await StartAsyncCore(options, refreshToken: true, ct);
    }

    /// <summary>
    /// A fresh process (app restart) with a recorded VM: if the vendor still
    /// reports that VM running, offer a reconnect and land on Ready so the user
    /// can pick resolution/fps/bitrate and press Connect, instead of opening a
    /// second session or auto-launching a stream.
    /// </summary>
    private async Task<bool> TryAdoptRecordedVmAsync(StreamSettings settings, CancellationToken ct)
    {
        var recorded = _heldSessions.Load();
        if (recorded is null)
        {
            return false;
        }

        try
        {
            await EnsureFreshAccessTokenAsync(ct);
            var named = await _api.GetVmIpAsync(_accessToken!, ct);
            var vmIp = await _addressResolver.ResolveAsync(named, ct);
            if (string.IsNullOrWhiteSpace(vmIp))
            {
                // A broken address still says that the VM is there.
                if (string.IsNullOrWhiteSpace(named) && !recorded.Starting)
                {
                    _heldSessions.Clear();
                }

                return false;
            }

            vmIp = vmIp.Trim();
            Diagnostic?.Invoke(this, "existing recorded VM found at " + vmIp);
            if (!PublishReconnectOffer(vmIp, settings, startedAt: recorded.StartedAt, onSince: recorded.OnSince, ct: ct))
            {
                Diagnostic?.Invoke(this, "recorded VM adoption ignored; state changed");
                return true;
            }

            return true;
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception ex)
        {
            if (ex is AntcloudApiException { VmAbsent: true } or InvalidOperationException { Message: "VM is not running" })
            {
                Diagnostic?.Invoke(this, "recorded VM is gone: " + ex.Message);
                if (!recorded.Starting)
                {
                    _heldSessions.Clear();
                }

                return false;
            }

            // No clear answer says nothing about the VM. Keep the record, and let the
            // Start go on: the service gives an account its own PC back.
            Diagnostic?.Invoke(this, "recorded VM could not be checked: " + ex.Message);
            return false;
        }
    }

    private async Task<bool> TryReattachExistingSessionAsync(StreamSettings settings, CancellationToken ct)
    {
        try
        {
            IClientProcess? existing;
            lock (_gate)
            {
                existing = _client;
            }

            if (existing is { HasExited: false })
            {
                // The Moonlight stream can outlive the control socket. Show the
                // surviving client instead of launching a second stream.
                existing.SetVisible(true);
                _lastSessionLossAt = null;
                var recordedOnSince = _heldSessions.Load()?.OnSince;
                SetSnapshot(s => s with
                {
                    State = SessionState.Streaming,
                    Error = null,
                    KeepAliveEnabled = false,
                    QueuePosition = null,
                    OnSince = s.OnSince ?? recordedOnSince
                });
                Diagnostic?.Invoke(this, "reattached to the surviving client");
                return true;
            }

            await EnsureFreshAccessTokenAsync(ct);
            var vmIp = await _api.GetVmIpAsync(_accessToken!, ct);
            vmIp = await _addressResolver.ResolveAsync(vmIp, ct);
            if (string.IsNullOrWhiteSpace(vmIp))
            {
                return false;
            }

            vmIp = vmIp.Trim();
            Diagnostic?.Invoke(this, "existing VM found for reconnect at " + vmIp);
            if (!PublishReconnectOffer(vmIp, settings, ct: ct))
            {
                Diagnostic?.Invoke(this, "reconnect offer ignored; state changed");
                return true;
            }

            return true;
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "reconnect lookup failed: " + ex.Message);
            return false;
        }
    }

    /// <summary>
    /// Publish the reconnect offer for a VM the vendor still reports running.
    /// The stream client is deliberately not launched here: the user chooses
    /// resolution/FPS/bitrate and presses Connect.
    /// </summary>
    private bool PublishReconnectOffer(
        string vmIp,
        StreamSettings? settings = null,
        Func<SessionSnapshot, bool>? predicate = null,
        DateTimeOffset? startedAt = null,
        DateTimeOffset? onSince = null,
        string diagnostic = "reconnect offered",
        CancellationToken ct = default)
    {
        predicate ??= s => s.State is not (SessionState.Streaming or SessionState.Connecting or SessionState.LoggedOut) &&
                           !(s.State == SessionState.Ready && s.ReconnectOffered);
        var committed = TrySetSnapshot(
            s => !_stopping && !ct.IsCancellationRequested && predicate(s),
            s => s with
            {
                State = SessionState.Ready,
                VmIp = vmIp,
                ReconnectOffered = true,
                Error = null,
                KeepAliveEnabled = false,
                QueuePosition = null,
                QueueAttempt = null,
                QueueNextAttemptAt = null,
                QueueLastResult = null,
                OnSince = s.OnSince ?? onSince
            });
        if (!committed)
        {
            return false;
        }

        if (settings is not null)
        {
            _settings = settings;
        }

        _lastSessionLossAt = null;
        _heldSessions.Save(new HeldSessionRecord(vmIp, startedAt ?? _clock.UtcNow, OnSince: onSince ?? Snapshot.OnSince));
        Diagnostic?.Invoke(this, diagnostic + " at " + vmIp);
        WatchReconnectOffer();
        return true;
    }

    private async Task StartAsyncCore(StartSessionOptions options, bool refreshToken, CancellationToken ct, bool queueProbe = false)
    {
        try
        {
            await RunStartAsync(options, refreshToken, ct, queueProbe);
        }
        catch (Exception ex) when (
            (Snapshot.State is SessionState.Starting or SessionState.Booting) &&
            Volatile.Read(ref _dualRejoinInProgress) == 0 &&
            !IsAbandoned(queueProbe, ct))
        {
            Diagnostic?.Invoke(this, "start failed while " + Snapshot.State + ": " + ex.Message);
            SetError(ex.Message);
            throw;
        }
        catch (Exception ex) when (
            !queueProbe && !ct.IsCancellationRequested &&
            (Snapshot.State == SessionState.Idle ||
             (Snapshot.State is SessionState.Error or SessionState.Cooldown && Snapshot.Error != ex.Message)))
        {
            // It failed before Starting was shown, for example while renewing the
            // sign-in. Without this the user waits for a start that is over.
            Diagnostic?.Invoke(this, "start failed before it began: " + ex.Message);
            SetError(ex.Message);
            throw;
        }
    }

    /// <summary>
    /// True when Stop or sign-out ended this start, or the wait in line it was
    /// made for. Its failure is then expected and must not be shown.
    /// </summary>
    private bool IsAbandoned(bool queueProbe, CancellationToken ct) =>
        ct.IsCancellationRequested || (queueProbe && _capacityCts is not { IsCancellationRequested: false });

    private async Task RunStartAsync(StartSessionOptions options, bool refreshToken, CancellationToken ct, bool queueProbe)
    {
        EnsureLoggedIn();

        // A client left behind, by an earlier launcher or by the last session, is a
        // second stream from the vendor's point of view. Reap it before starting a
        // fresh session; the official app always owns exactly one stream client.
        IClientProcess? old;
        lock (_gate)
        {
            old = _client;
            _client = null;
        }

        DetachClientLogFeed();
        try
        {
            if (old is { HasExited: false })
            {
                old.Kill();
            }

            _launcher.KillRunningClients();
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "stale client reap failed: " + ex.Message);
        }

        var remaining = CooldownPolicy.GetRemaining(_lastShutdown, _clock.UtcNow, _options.Cooldown);
        if (remaining > TimeSpan.Zero)
        {
            var seconds = Math.Ceiling(remaining.TotalSeconds);
            var message = $"Cooldown active: {seconds:0}s remaining.";
            TrySetSnapshot(
                s => s.State != SessionState.LoggedOut,
                s => s with { State = SessionState.Cooldown, Error = message });
            throw new InvalidOperationException(message);
        }

        // Access tokens are short-lived. Refresh before opening the socket so a
        // launcher left signed in works even after the token has expired.
        if (refreshToken && !await SharedTokenRefresh().WaitAsync(ct))
        {
            Diagnostic?.Invoke(this, "start abandoned after logout invalidated the token refresh");
            return;
        }

        ct.ThrowIfCancellationRequested();
        _settings = options.Settings ?? throw new ArgumentNullException(nameof(options));
        _keepAliveRequested = options.KeepAlive;

        if (_plan?.IsNightPlan == true)
        {
            DateTimeOffset? serverNow;
            try
            {
                serverNow = await _api.GetRealtimeAsync(ct).WaitAsync(ct);
            }
            catch (Exception) when (!ct.IsCancellationRequested)
            {
                // The hours follow the server's clock, which this one says nothing
                // about. Antcloud refuses the start itself when it is not night there.
                serverNow = null;
            }

            if (serverNow is { } now && !NightPlanPolicy.IsWithinWindow(now))
            {
                ct.ThrowIfCancellationRequested();
                var message = $"Night Plan is available only between 00:30 and 09:35 (server time {now:HH:mm}).";
                SetError(message);
                throw new InvalidOperationException(message);
            }
        }

        bool Unwanted(SessionSnapshot s) =>
            s.State == SessionState.LoggedOut || IsAbandoned(queueProbe, ct) || (queueProbe && !IsBootEligible(s));
        while (!TrySetSnapshot(
                   s => !_stopping && !Unwanted(s),
                   s => s with
                   {
                       State = SessionState.Starting,
                       Error = null,
                       QueuePosition = _capacityCts is { IsCancellationRequested: false } ? -1 : null,
                       TimeLeftMinutes = null,
                       VmIp = null,
                       KeepAliveEnabled = false,
                       HoldAtRisk = false
                   },
                   () =>
                   {
                       _readyHandled = 0;
                       _readyEpoch++;
                   }))
        {
            if (Unwanted(Snapshot))
            {
                throw new OperationCanceledException("The PC was stopped before it could start.", ct);
            }

            // The end of the previous session comes first, or it would hide this one.
            await _stopDone.WaitAsync(ct);
        }

        try
        {
            _socketUnproven = false;
            var socketOptions = BuildSocketOptions(_settings);
            ct.ThrowIfCancellationRequested(); // also after a sign-out
            _startConnectCalled = true;
            await _socket.ConnectAsync(socketOptions, ct);
            if (ct.IsCancellationRequested)
            {
                // A connection asks for the PC, and nobody wants it any more.
                await DropSocketQuietlyAsync();
                ct.ThrowIfCancellationRequested();
            }
        }
        catch (Exception) when (IsAbandoned(queueProbe, ct))
        {
            throw;
        }
        catch (Exception ex)
        {
            if (Volatile.Read(ref _dualRejoinInProgress) != 0 ||
                Snapshot is { State: SessionState.Ready, ReconnectOffered: true })
            {
                Diagnostic?.Invoke(this, "start socket failure ignored while resolving dual: " + ex.Message);
                return;
            }

            // One failed connection must not cost the place in line: the
            // capacity loop sees a closed socket and asks again at the next turn.
            if (_capacityCts is { IsCancellationRequested: false })
            {
                Diagnostic?.Invoke(this, "capacity probe could not connect; retrying: " + ex.Message);
                SetSnapshot(s => s with { QueueLastResult = "could not reach Antcloud" });
                return;
            }

            if (Snapshot.State is SessionState.Starting or SessionState.Booting)
            {
                SetError(ex.Message);
            }

            throw;
        }
    }

    public async Task ConnectAsync(StreamSettings settings, CancellationToken ct = default)
    {
        if (Interlocked.CompareExchange(ref _connectInFlight, 1, 0) != 0)
        {
            // A second Connect while the first is retiring/attaching would
            // attach two clients before the old one detaches. The official
            // launcher guards this with a start lock; mirror that here.
            Diagnostic?.Invoke(this, "connect ignored; another connect is already in progress");
            return;
        }

        // Known to Stop from the first moment: getting ready for a connect takes
        // several seconds, and a Stop in that time must not be undone by it.
        using var attempt = CancellationTokenSource.CreateLinkedTokenSource(ct);
        var holdBroken = false;
        try
        {
            if (!TrySuspendHoldTimerForActivity())
            {
                return;
            }

            lock (_gate)
            {
                _connectAttempt = attempt;
            }

            if (_stopping)
            {
                throw new InvalidOperationException(JustStoppedMessage);
            }

            await ConnectAsyncCore(settings, attempt, ct);
        }
        catch (Exception ex) when (attempt.IsCancellationRequested && !ct.IsCancellationRequested)
        {
            Diagnostic?.Invoke(this, "connect abandoned: " + ex.Message);
        }
        catch (Exception) when (Snapshot.State == SessionState.KeepAlive && !_stopping)
        {
            holdBroken = true;
            throw;
        }
        finally
        {
            lock (_gate)
            {
                if (ReferenceEquals(_connectAttempt, attempt))
                {
                    _connectAttempt = null;
                }
            }

            Interlocked.Exchange(ref _connectInFlight, 0);
            RestoreHoldTimer();
            if (holdBroken)
            {
                // The hidden stream may already be gone, and the PC is still shown
                // as kept on.
                if (_client is not { HasExited: false })
                {
                    TrySetSnapshot(s => s.State == SessionState.KeepAlive, s => s with { HoldAtRisk = true });
                }

                StartKeepAliveHeartbeat();
                ScheduleHoldClient();
            }

            if (Snapshot.State is SessionState.Streaming or SessionState.KeepAlive && !_socket.IsConnected)
            {
                StartSocketRetry();
            }
        }
    }

    private const string JustStoppedMessage = "Your PC was just stopped. Start it again first.";

    private async Task ConnectAsyncCore(StreamSettings settings, CancellationTokenSource attempt, CancellationToken ct)
    {
        var token = attempt.Token;
        var authGeneration = CaptureAuthGeneration();
        EnsureLoggedIn();
        var previousSettings = _settings;
        _settings = settings ?? throw new ArgumentNullException(nameof(settings));

        if (Snapshot.LeavePrompt)
        {
            SetSnapshot(s => s with { LeavePrompt = false });
        }

        var state = Snapshot.State;
        if (state == SessionState.Streaming)
        {
            return;
        }

        if (state == SessionState.Cooldown)
        {
            // The PC was just stopped. The service can still call it connected
            // for a while, which would show a stream that has no picture.
            throw new InvalidOperationException(JustStoppedMessage);
        }

        var reconnectWithoutSocket =
            state == SessionState.Ready && Snapshot.ReconnectOffered && !_socket.IsConnected;

        if (state == SessionState.Connecting && _client is { HasExited: false })
        {
            // The UI can fire Connect twice; never launch a second client over
            // a live one, which the server reports as a duplicate stream.
            return;
        }

        // From here on the connect decides about the socket. One that a retry is
        // still opening may yet be refused, which must not end the new stream.
        var retryUnderWay = Volatile.Read(ref _socketRetryAttemptActive) != 0;
        CancelSocketRetry();
        if (retryUnderWay)
        {
            await DropSocketQuietlyAsync();
        }

        if (state == SessionState.Ready)
        {
            await EnsureFreshAccessTokenAsync(token);
        }

        if (state != SessionState.KeepAlive && _client is { HasExited: false } readyClient)
        {
            // A settings change while warm means the new launch arguments must
            // take effect (mouse mode, resolution, codec, ...). Retire the warm
            // client, wait for its stream to detach, then launch with the new
            // settings. A client that already lost its control stream is dead
            // even if its process is still alive; never resume that one as a
            // healthy hidden stream. Nor one that failed to pair.
            if (state != SessionState.Ready ||
                _holdProfileActive || Volatile.Read(ref _streamLossSignalled) != 0 ||
                (_clientPairingFailed && !_clientVideoStarted) ||
                StreamSettingsChange.RequiresRestart(previousSettings, settings))
            {
                Diagnostic?.Invoke(this,
                    _holdProfileActive
                        ? "hold-profile client cannot be resumed as a session; relaunching"
                        : "settings changed or stream lost; restarting the held client");
                await RetireHeldClientAsync(readyClient, token);
            }
            else
            {
                if (await ResumeHiddenClientAsync(readyClient, token))
                {
                    Diagnostic?.Invoke(this, "resumed the hidden hold client from Ready");
                }

                return;
            }
        }

        if (state == SessionState.KeepAlive)
        {
            IClientProcess? held = _client is { HasExited: false } live ? live : null;
            if (held is null && !StreamSettingsChange.RequiresRestart(previousSettings, settings))
            {
                // Make sure the hidden hold client has been launched before
                // deciding whether to resume it. A settings change skips this
                // and goes straight to a fresh launch.
                ScheduleHoldClient();
                TaskCompletionSource? launchSignal;
                lock (_gate)
                {
                    launchSignal = _holdLaunchSignal;
                }

                if (launchSignal is not null)
                {
                    try
                    {
                        await launchSignal.Task.WaitAsync(token);
                    }
                    catch
                    {
                        // A failed hold-client launch falls through to a normal connect.
                    }

                    token.ThrowIfCancellationRequested();
                }

                held = _client is { HasExited: false } pending ? pending : null;
            }

            if (held is not null)
            {
                // A hold-profile client runs the configured low keep-warm
                // contract (HoldFps/HoldBitrateKbps), not the user's stream. It
                // cannot be promoted to a session: the vendor negotiated the
                // hold profile, so resuming it leaves the
                // UI claiming Streaming over a picture the user never asked for
                // (or over no video at all). Retire it and launch fresh.
                if (_holdProfileActive)
                {
                    Diagnostic?.Invoke(this,
                        "hold-profile client cannot be resumed as a session; relaunching");
                    await RetireHeldClientAsync(held, token);
                }
                else if (Volatile.Read(ref _streamLossSignalled) != 0 ||
                    StreamSettingsChange.RequiresRestart(previousSettings, settings))
                {
                    Diagnostic?.Invoke(this,
                        "settings changed or stream lost; restarting the held client");
                    await RetireHeldClientAsync(held, token);
                }
                else
                {
                    await EnsureFreshAccessTokenAsync(token);
                    if (await ResumeHiddenClientAsync(held, token))
                    {
                        Diagnostic?.Invoke(this, "resumed the hidden hold client");
                    }

                    return;
                }
            }

            StopKeepAliveHeartbeat();
            // The hidden stream is gone by now: a renewal that fails must not cost the PC.
            await EnsureFreshAccessTokenAsync(token, force: true);
            if (!IsAuthGenerationCurrent(authGeneration))
            {
                Diagnostic?.Invoke(this, "connect abandoned after logout invalidated the token refresh");
                return;
            }

            await WaitForPreviousClientDetachAsync(token);
        }

        var reconnectSocketAttemptStarted = false;
        IClientProcess? launched = null;
        var connectSucceeded = false;
        try
        {
            // An adopted/held client may have cached a malformed address from the
            // service. Such a one is asked for again, not dialled.
            var vmIp = string.IsNullOrWhiteSpace(Snapshot.VmIp)
                ? null
                : await _addressResolver.ResolveAsync(Snapshot.VmIp, token);
            if (string.IsNullOrWhiteSpace(vmIp))
            {
                vmIp = await GetVmIpWithRetryAsync(token);
            }

            SetSnapshot(s => s with { VmIp = vmIp });

            var pin = _options.PinFactory();
            if (pin is < 1000 or > 9999)
            {
                throw new InvalidOperationException("PIN factory returned an invalid 4-digit PIN.");
            }

            Diagnostic?.Invoke(this, "connect vm ip " + vmIp);
            if (reconnectWithoutSocket && !_socket.IsConnected)
            {
                reconnectSocketAttemptStarted = true;
                await TryOpenReconnectSocketAsync(settings, token);
            }

            // A direct reattach has no vendor control socket; the client's
            // launch request carries the settings. Only update stream settings
            // over the socket when it is actually connected.
            if (_socket.IsConnected)
            {
                try
                {
                    await EmitStreamSettingsAsync(settings, token);
                }
                catch (OperationCanceledException) when (token.IsCancellationRequested)
                {
                    throw;
                }
                catch (Exception ex) when (reconnectSocketAttemptStarted)
                {
                    Diagnostic?.Invoke(this,
                        "reconnect control socket settings failed; continuing without socket: " + ex.Message);
                    await DropSocketQuietlyAsync();
                }
            }

            launched = await LaunchClientAndWaitForStreamAsync(
                vmIp!, settings, pin, announceConnecting: true,
                socketReconnectAttempt: reconnectSocketAttemptStarted, token: token);

            if (!TrySetSnapshot(
                    s => !token.IsCancellationRequested && s.State == SessionState.Connecting,
                    s => s with { State = SessionState.Streaming, Error = null }))
            {
                token.ThrowIfCancellationRequested();
                // The user hid the stream before it was confirmed. It stays hidden.
            }

            connectSucceeded = true;
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested)
        {
            // The client exited while pairing. The monitor parks the VM in
            // KeepAlive; leave the state for that transition.
        }
        catch (Exception ex) when (attempt.IsCancellationRequested && !ct.IsCancellationRequested)
        {
            // The attempt was already abandoned, so its failure is not news.
            Diagnostic?.Invoke(this, "abandoned connect failed: " + ex.Message);
        }
        catch (OperationCanceledException ex)
        {
            SetError(ex.Message);
            throw;
        }
        catch (Exception ex)
        {
            // A launcher failure (missing client, spawn error) must not leave
            // the UI stuck in Connecting forever.
            SetError(ex.Message);
            throw;
        }
        finally
        {
            if (!connectSucceeded && launched is not null)
            {
                AbortConnectAttemptClient(launched);
            }

            if (reconnectSocketAttemptStarted)
            {
                EndReconnectSocketAttempt();
            }
        }
    }

    /// <summary>
    /// Launches the streaming client and waits until the PC confirms the
    /// connection or the client reports video. Shared by a normal connect and
    /// by the quality change that reopens the same stream with a lower bitrate.
    /// Aborts the launched client when the wait fails.
    /// </summary>
    private async Task<IClientProcess> LaunchClientAndWaitForStreamAsync(
        string vmIp,
        StreamSettings settings,
        int pin,
        bool announceConnecting,
        bool socketReconnectAttempt,
        CancellationToken token)
    {
        if (announceConnecting && !TrySetSnapshot(
                _ => !token.IsCancellationRequested,
                s => s with { State = SessionState.Connecting, Error = null, KeepAliveEnabled = false }))
        {
            token.ThrowIfCancellationRequested();
        }

        _holdProfileActive = false;

        _clientQuitRequested = false;
        _clientVideoStarted = false;
        ResetHoldClientProgress();
        _streamLossSignalled = 0;
        _clientPairing = false;
        _clientPairingFailed = false;
        _clientPairingError = null;
        _streamStatus = null;
        var launched = await _launcher.LaunchAsync(vmIp, _options.AppName, settings, pin, hidden: false, token);
        try
        {
            IClientProcess current;
            lock (_gate)
            {
                _client = launched;
                _clientAdopted = false;
                current = launched;
            }
            AttachClientLogFeed(current);
            _ = current.SetKeepAliveAsync(LeaveAction != StreamLeaveAction.Stop);
            _ = MonitorClientAsync(current);

            // PIN authentication is best-effort and runs alongside the
            // connection poll. The official launcher does the same: the PIN
            // endpoint can keep returning status=false for an already-paired
            // host, but video still starts and the server confirms the
            // session independently.
            using var authCts = CancellationTokenSource.CreateLinkedTokenSource(token);
            var authTask = AuthenticatePinInBackgroundAsync(pin.ToString(CultureInfo.InvariantCulture), authCts.Token);
            var connected = false;
            var statusErrorLogged = false;
            try
            {
                Diagnostic?.Invoke(this, "waiting for vm connection status");
                for (var pollAttempt = 0; pollAttempt < _options.ConnectionPollMaxAttempts; pollAttempt++)
                {
                    if (!announceConnecting && launched.HasExited && !_clientVideoStarted)
                    {
                        // A normal connect lets the monitor park the PC; a quality
                        // change keeps Streaming and retries with the same rate.
                        throw new InvalidOperationException("The stream window closed before the picture started.");
                    }

                    if (_clientPairingFailed && !_clientVideoStarted)
                    {
                        throw new InvalidOperationException(
                            _clientPairingError ?? "Pairing with the Virtual PC failed.");
                    }

                    var apiConnected = false;
                    using var question = CancellationTokenSource.CreateLinkedTokenSource(token);
                    question.CancelAfter(_options.ConnectionAnswerLimit);
                    try
                    {
                        apiConnected = await _api.CheckConnectionAsync(_accessToken!, question.Token);
                    }
                    catch (OperationCanceledException) when (token.IsCancellationRequested)
                    {
                        throw;
                    }
                    catch (Exception ex)
                    {
                        if (ex is OperationCanceledException or TimeoutException)
                        {
                            // One lost answer ends nothing, but its time counts.
                            pollAttempt += (int)(_options.ConnectionAnswerLimit / _options.ConnectionPollInterval);
                        }

                        if (!statusErrorLogged)
                        {
                            statusErrorLogged = true;
                            Diagnostic?.Invoke(this, "vm connection status error: " + ex.Message);
                        }
                    }

                    if (_clientPairingFailed && !_clientVideoStarted)
                    {
                        throw new InvalidOperationException(
                            _clientPairingError ?? "Pairing with the Virtual PC failed.");
                    }

                    if (apiConnected && !_clientPairing && !_clientPairingFailed)
                    {
                        connected = true;
                        Diagnostic?.Invoke(this, "vm connection confirmed by API");
                        break;
                    }

                    if (_clientVideoStarted && !_clientPairing && _client is { HasExited: false })
                    {
                        // The client is already decoding remote frames. Trust
                        // that over a stale server-side status so the server
                        // does not tear the stream down as videonotstarting.
                        connected = true;
                        Diagnostic?.Invoke(this, "client video active; bypassing stale connection status");
                        break;
                    }

                    await _clock.DelayAsync(_options.ConnectionPollInterval, token);
                }
            }
            finally
            {
                authCts.Cancel();
                try
                {
                    await authTask;
                }
                catch (OperationCanceledException)
                {
                }
            }

            if (!connected)
            {
                throw new InvalidOperationException("VM did not become connected.");
            }

            token.ThrowIfCancellationRequested();
            if (_socket.IsConnected)
            {
                try
                {
                    await _socket.EmitAsync("control", "video", token);
                }
                catch (OperationCanceledException) when (token.IsCancellationRequested)
                {
                    throw;
                }
                catch (Exception ex) when (_clientVideoStarted || socketReconnectAttempt)
                {
                    Diagnostic?.Invoke(this, "control video emit failed after video started: " + ex.Message);
                }
            }

            if (!announceConnecting && !socketReconnectAttempt && launched.HasExited)
            {
                // The service may still say "connected" about a window that is gone already.
                throw new InvalidOperationException("The stream window closed right after it opened.");
            }

            _autoReconnectAttempts = 0;
            _lastSessionLossAt = null;
            return launched;
        }
        catch
        {
            AbortConnectAttemptClient(launched);
            throw;
        }
    }

    /// <summary>
    /// Retires a hidden hold client when its stream settings changed. The
    /// client is detached from the controller first so its monitor does not
    /// park the VM or schedule a second hold client, then the process is
    /// stopped and the normal connect path launches a replacement.
    /// </summary>
    private async Task RetireHeldClientAsync(IClientProcess client, CancellationToken ct)
    {
        // A crash-hold client was launched with the keepalive IPC flag set. Its
        // quit command can therefore be ignored while it is still pairing, and
        // the real client's CloseMainWindow path can block. Holding Connect
        // there produced no replacement launch for the vendor's full 60 second
        // reset window. The hold is hidden infrastructure: kill it outright
        // instead of trying to close it politely.
        var isHoldProfile = _holdProfileActive;

        lock (_gate)
        {
            if (ReferenceEquals(_client, client))
            {
                _client = null;
            }
        }

        // The retiring process can flush output while it is being quit or
        // killed; stop listening so its last lines cannot poison the
        // replacement launch.
        DetachClientLogFeed(client);

        StopKeepAliveHeartbeat();
        StopHoldPinAuthentication();

        try
        {
            if (isHoldProfile)
            {
                try
                {
                    client.Kill();
                }
                catch
                {
                    // The process may already be gone.
                }
            }
            else
            {
                if (!client.HasExited)
                {
                    await FinishBeforeClientStopAsync();
                }

                if (!client.HasExited)
                {
                    try
                    {
                        // Bound the graceful path too: CloseMainWindow and the
                        // pipe write live inside this call and can stall on a
                        // hidden/hung Qt window.
                        await client.RequestQuitAsync(ct)
                            .WaitAsync(TimeSpan.FromSeconds(2), ct);
                    }
                    catch
                    {
                        // Fall through to the force-stop fallback.
                    }
                }

                if (!client.HasExited)
                {
                    using var exitWait = CancellationTokenSource.CreateLinkedTokenSource(ct);
                    exitWait.CancelAfter(TimeSpan.FromSeconds(3));
                    try
                    {
                        await client.WaitForExitAsync(exitWait.Token);
                    }
                    catch
                    {
                        // Fall through to the force-stop fallback.
                    }
                }
            }
        }
        finally
        {
            // Never leave a retired client alive, even if a graceful step
            // threw or was cancelled.
            if (!client.HasExited)
            {
                try
                {
                    client.Kill();
                }
                catch
                {
                    // The process may already be gone.
                }
            }
        }

        // The vendor only notices the dead hold when the old socket contract
        // times out. Do not let that timeout block Connect indefinitely; the
        // replacement launch can still be attempted after this bounded wait.
        using var detachWait = CancellationTokenSource.CreateLinkedTokenSource(ct);
        detachWait.CancelAfter(TimeSpan.FromSeconds(12));
        try
        {
            await WaitForPreviousClientDetachAsync(detachWait.Token);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            Diagnostic?.Invoke(this, "previous stream detach wait timed out; launching anyway");
        }
    }

    /// <summary>
    /// Shows the background client that kept the VM alive and waits for it to
    /// finish pairing before claiming the stream is live. A hidden client can
    /// be alive while it is still sitting in the pairing loop; showing the
    /// Streaming screen then leaves the user on a blank window.
    /// </summary>
    private async Task<bool> ResumeHiddenClientAsync(IClientProcess client, CancellationToken ct)
    {
        StopKeepAliveHeartbeat();
        var wasHoldProfile = _holdProfileActive;
        _holdProfileActive = false;
        if (wasHoldProfile)
        {
            TrySetSnapshot(s => s.State == SessionState.KeepAlive, s => s with { HoldIsSmall = false });
        }

        // Restore the user's full stream profile only for the same-client warm
        // path. A hold-profile client must not be reconfigured to the user's
        // stream without a fresh launch.
        if (!wasHoldProfile && _socket.IsConnected)
        {
            await EmitStreamSettingsAsync(_settings, ct);
        }

        // Keep the window hidden until pairing/video actually succeeds. A dying
        // vendor session can reset while the client is still pairing; showing
        // it early leaves the user with a stream window that never connects.
        if (_socket.IsConnected)
        {
            await _socket.EmitAsync("control", "video", ct);
        }

        // A pairing failure is terminal, not "not pairing yet". The log
        // handler clears _clientPairing and sets _clientPairingFailed, so
        // gating only on _clientPairing would skip the validation block below
        // and claim Streaming over a client that is sitting in its pairing
        // error/retry loop with no video. Only a decoded frame outranks a
        // stale failure marker for the same process.
        if (_clientPairingFailed && !_clientVideoStarted)
        {
            SetError(_clientPairingError ?? "Pairing with the Virtual PC failed.");
            return false;
        }

        if (_clientPairing && !_clientVideoStarted)
        {
            if (!TrySetSnapshot(
                    _ => !ct.IsCancellationRequested,
                    s => s with { State = SessionState.Connecting, Error = null }))
            {
                ct.ThrowIfCancellationRequested();
            }

            Diagnostic?.Invoke(this, "hidden client is still pairing; waiting for video");

            for (var attempt = 0; attempt < 240; attempt++)
            {
                ct.ThrowIfCancellationRequested();
                if (client.HasExited)
                {
                    SetError("The streaming client exited while pairing.");
                    return false;
                }

                if (_clientPairingFailed)
                {
                    SetError(_clientPairingError ?? "Pairing with the Virtual PC failed.");
                    return false;
                }

                if (_clientVideoStarted && !_clientPairing)
                {
                    break;
                }

                // Some client builds do not print the pairing marker. Once the
                // marker is gone for a full second, fall back to the normal
                // connection check rather than blocking the UI forever.
                if (!_clientPairing && attempt >= 4)
                {
                    break;
                }

                await _clock.DelayAsync(TimeSpan.FromMilliseconds(250), ct);
            }

            if (client.HasExited)
            {
                SetError("The streaming client exited while pairing.");
                return false;
            }

            if (_clientPairingFailed)
            {
                SetError(_clientPairingError ?? "Pairing with the Virtual PC failed.");
                return false;
            }

            if (_clientPairing)
            {
                SetError("Timed out waiting for the streaming client to pair.");
                return false;
            }
        }

        // A hold-profile client is never resumed any more (see ConnectAsyncCore),
        // so reaching here means a genuine warm client. Its own video/pairing
        // validation above is the gate; claiming Streaming now is correct.
        _autoReconnectAttempts = 0;
        if (!TrySetSnapshot(
                _ => !ct.IsCancellationRequested,
                s => s with { State = SessionState.Streaming, Error = null }))
        {
            ct.ThrowIfCancellationRequested();
        }

        client.SetVisible(true);
        return true;
    }

    private async Task AuthenticatePinInBackgroundAsync(string pin, CancellationToken ct)
    {
        try
        {
            for (var attempt = 0; attempt < _options.VmAuthMaxAttempts; attempt++)
            {
                try
                {
                    if (await _api.VmAuthAsync(_accessToken!, pin, ct))
                    {
                        Diagnostic?.Invoke(this, "vm authentication accepted");
                        return;
                    }

                    if (attempt == 0 || (attempt + 1) % 10 == 0)
                    {
                        Diagnostic?.Invoke(this, $"vm authentication pending (attempt {attempt + 1})");
                    }
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested)
                {
                    return;
                }
                catch (Exception ex)
                {
                    Diagnostic?.Invoke(this, "vm authentication error: " + ex.Message);
                }

                await _clock.DelayAsync(_options.VmAuthRetryInterval, ct);
            }

            Diagnostic?.Invoke(this, "vm authentication retries exhausted; continuing on connection status");
        }
        catch (OperationCanceledException)
        {
            // A replacement hold client or an explicit stop ended this loop.
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "vm authentication failed: " + ex.Message);
        }
    }

    private void CancelConnectAttempt()
    {
        CancellationTokenSource? attempt;
        lock (_gate)
        {
            attempt = _connectAttempt;
        }

        // Not under the lock: what waits for it goes on right here.
        CancelQuietly(attempt);
    }

    private void AbortConnectAttemptClient(IClientProcess client)
    {
        lock (_gate)
        {
            if (ReferenceEquals(_client, client))
            {
                _client = null;
            }
        }

        DetachClientLogFeed(client);
        try
        {
            if (!client.HasExited)
            {
                client.Kill();
            }
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "failed connect client could not be killed: " + ex.Message);
        }
    }

    private bool IsReconnectSocketAttemptActive =>
        Volatile.Read(ref _reconnectSocketAttemptActive) != 0;

    private TaskCompletionSource<bool> BeginReconnectSocketAttempt()
    {
        lock (_gate)
        {
            var decision = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            _reconnectSocketAttemptRejected = 0;
            _reconnectSocketAttemptDecision = decision;
            Volatile.Write(ref _reconnectSocketAttemptActive, 1);
            return decision;
        }
    }

    private void AcceptReconnectSocketAttempt()
    {
        lock (_gate)
        {
            if (Volatile.Read(ref _reconnectSocketAttemptActive) == 0 ||
                _reconnectSocketAttemptRejected != 0)
            {
                return;
            }

            _reconnectSocketAttemptDecision?.TrySetResult(true);
        }
    }

    private void RejectReconnectSocketAttempt()
    {
        lock (_gate)
        {
            if (Volatile.Read(ref _reconnectSocketAttemptActive) == 0)
            {
                return;
            }

            _reconnectSocketAttemptRejected = 1;
            _reconnectSocketAttemptDecision?.TrySetResult(false);
        }
    }

    private void EndReconnectSocketAttempt()
    {
        lock (_gate)
        {
            _reconnectSocketAttemptDecision = null;
            _reconnectSocketAttemptRejected = 0;
            Volatile.Write(ref _reconnectSocketAttemptActive, 0);
        }
    }

    private static void ObserveTaskFault(Task task)
    {
        _ = task.ContinueWith(
            static completed => _ = completed.Exception,
            CancellationToken.None,
            TaskContinuationOptions.OnlyOnFaulted | TaskContinuationOptions.ExecuteSynchronously,
            TaskScheduler.Default);
    }

    private async Task<bool> TryOpenReconnectSocketAsync(
        StreamSettings settings,
        CancellationToken ct)
    {
        if (IsReconnectSocketAttemptActive)
        {
            return false;
        }

        var decision = BeginReconnectSocketAttempt();
        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        try
        {
            _socketUnproven = false;
            var connectTask = _socket.ConnectAsync(BuildSocketOptions(settings), timeoutCts.Token);
            Task? timeoutTask = null;
            if (!connectTask.IsCompleted)
            {
                timeoutTask = _clock.DelayAsync(_options.ReconnectSocketAttemptTimeout, timeoutCts.Token);
                var finished = await Task.WhenAny(connectTask, timeoutTask);
                if (!ReferenceEquals(finished, connectTask))
                {
                    ct.ThrowIfCancellationRequested();
                    Diagnostic?.Invoke(this, "reconnect control socket attempt timed out");
                    RejectReconnectSocketAttempt();
                    timeoutCts.Cancel();
                    ObserveTaskFault(connectTask);
                    await DropSocketQuietlyAsync();
                    return false;
                }
            }

            await connectTask;
            if (Volatile.Read(ref _reconnectSocketAttemptRejected) != 0 || !_socket.IsConnected)
            {
                RejectReconnectSocketAttempt();
                await DropSocketQuietlyAsync();
                return false;
            }

            if (!decision.Task.IsCompleted)
            {
                timeoutTask ??= _clock.DelayAsync(_options.ReconnectSocketAttemptTimeout, timeoutCts.Token);
                var finished = await Task.WhenAny(decision.Task, timeoutTask);
                if (!ReferenceEquals(finished, decision.Task))
                {
                    ct.ThrowIfCancellationRequested();
                    Diagnostic?.Invoke(this, "reconnect control socket acknowledgement timed out");
                    RejectReconnectSocketAttempt();
                    await DropSocketQuietlyAsync();
                    return false;
                }
            }

            var accepted = await decision.Task;
            if (!accepted ||
                Volatile.Read(ref _reconnectSocketAttemptRejected) != 0 ||
                !_socket.IsConnected)
            {
                await DropSocketQuietlyAsync();
                return false;
            }

            Diagnostic?.Invoke(this, "reconnect control socket accepted by server");
            return true;
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "reconnect control socket attempt failed: " + ex.Message);
            RejectReconnectSocketAttempt();
            await DropSocketQuietlyAsync();
            return false;
        }
    }

    private async Task DropSocketQuietlyAsync()
    {
        Interlocked.Increment(ref _quietSocketDrop);
        try
        {
            await _socket.DisconnectAsync(CancellationToken.None);
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "quiet socket drop failed: " + ex.Message);
        }
        finally
        {
            Interlocked.Decrement(ref _quietSocketDrop);
        }
    }

    /// <summary>
    /// Runs before the stream window is closed, while it still answers.
    /// A video being recorded is completed here; closing first would ruin it.
    /// </summary>
    public Func<Task>? BeforeClientStop { get; set; }

    /// <summary>True while files are still moving; a keep-alive hold timer waits for them.</summary>
    public Func<bool>? Busy { get; set; }

    private async Task FinishBeforeClientStopAsync()
    {
        if (BeforeClientStop is not { } finish)
        {
            return;
        }

        try
        {
            await finish().WaitAsync(_options.BeforeClientStopLimit);
        }
        catch (Exception ex)
        {
            // The window is closed without it.
            Diagnostic?.Invoke(this, "before client stop: " + ex.Message);
        }
    }

    /// <summary>The stream window's process, or null when none is running.</summary>
    public int? ClientProcessId
    {
        get
        {
            lock (_gate)
            {
                return _client is { HasExited: false } client ? client.Id : null;
            }
        }
    }

    /// <summary>Types text on the cloud PC. False when no stream could take it.</summary>
    public Task<bool> TypeTextAsync(string text)
    {
        IClientProcess? client;
        lock (_gate)
        {
            client = _client;
        }

        return Snapshot.State == SessionState.Streaming && client is { HasExited: false }
            ? client.TypeTextAsync(text)
            : Task.FromResult(false);
    }

    private bool IsLiveVideoClient()
    {
        IClientProcess? client;
        lock (_gate)
        {
            client = _client;
        }

        return Snapshot.State is SessionState.Streaming or SessionState.KeepAlive &&
               (Volatile.Read(ref _qualitySwapInFlight) != 0 ||
                (client is { HasExited: false } && _clientVideoStarted));
    }

    /// <summary>
    /// The hidden stream goes to the PC itself, so the PC stays on without the
    /// control socket while that stream runs or is being opened.
    /// </summary>
    private bool IsHeldByHiddenClient()
    {
        lock (_gate)
        {
            return _snapshot.State == SessionState.KeepAlive &&
                (_client is { HasExited: false } ||
                 _holdClientTask is { IsCompleted: false } ||
                 Volatile.Read(ref _connectInFlight) != 0);
        }
    }

    // An adopted client may have printed its video line before we attached.
    // Keep it running, but a ping alone cannot prove video for a socket retry.
    private bool IsRunningAdoptedClient()
    {
        lock (_gate)
        {
            return _clientAdopted && _client is { HasExited: false };
        }
    }

    private void StartSocketRetry()
    {
        lock (_gate)
        {
            if (_socketRetryCts is { IsCancellationRequested: false })
            {
                Diagnostic?.Invoke(this, "control socket retry is already running");
                return;
            }

            _socketRetryCts = new CancellationTokenSource();
            var cts = _socketRetryCts;
            _ = Task.Run(() => RetrySocketWhileStreamingAsync(cts));
        }
    }

    private void CancelSocketRetry()
    {
        CancellationTokenSource? cts;
        lock (_gate)
        {
            cts = _socketRetryCts;
            _socketRetryCts = null;
        }

        if (cts is null)
        {
            return;
        }

        try
        {
            cts.Cancel();
        }
        catch
        {
            // The retry may already have completed.
        }
    }

    private async Task RetrySocketWhileStreamingAsync(CancellationTokenSource cts)
    {
        var ct = cts.Token;
        var lostAgain = false;
        try
        {
            var delays = _options.ReconnectSocketRetryDelays;
            // Longer means that the Mac slept, and the stream has to prove itself again.
            async Task WaitAwakeAsync(TimeSpan delay, Func<Task> wait)
            {
                DateTimeOffset since;
                do
                {
                    since = _clock.UtcNow;
                    await wait();
                }
                while (_clock.UtcNow - since > delay + TimeSpan.FromSeconds(5));
            }

            for (var attempt = 0; Snapshot.State is SessionState.Streaming or SessionState.KeepAlive; attempt++)
            {
                if (attempt < delays.Count)
                {
                    var delay = delays[attempt];
                    Diagnostic?.Invoke(this, $"control socket reconnect attempt {attempt + 1} due in {delay.TotalSeconds:0}s");
                    await WaitAwakeAsync(delay, () => _clock.DelayAsync(delay, ct));
                }
                else
                {
                    if (attempt == delays.Count)
                    {
                        Diagnostic?.Invoke(this,
                            "control socket reconnect retries exhausted; still streaming, asking on every " +
                            $"{_options.ReconnectSocketRetryInterval.TotalSeconds:0}s");
                    }

                    var interval = _options.ReconnectSocketRetryInterval;
                    await WaitAwakeAsync(interval, () => Task.Delay(interval, ct));
                }

                // A new connection asks for the PC. Only a stream with a picture
                // proves that it is still ours, so anything less waits.
                ct.ThrowIfCancellationRequested();
                if (IsLiveVideoClient() &&
                    Volatile.Read(ref _streamLossSignalled) == 0 &&
                    Volatile.Read(ref _connectInFlight) == 0 &&
                    await TryReconnectSocketWhileStreamingAsync(ct))
                {
                    return;
                }
            }
        }
        catch (OperationCanceledException)
        {
            // The stream ended or the controller is stopping.
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "control socket background retry failed: " + ex.Message);
        }
        finally
        {
            lock (_gate)
            {
                if (ReferenceEquals(_socketRetryCts, cts))
                {
                    _socketRetryCts = null;
                    // It can be lost again before this retry stops counting as running.
                    lostAgain = !_stopping && !_socket.IsConnected &&
                        _snapshot.State is SessionState.Streaming or SessionState.KeepAlive;
                }
            }

            cts.Dispose();
            if (lostAgain)
            {
                StartSocketRetry();
            }
        }
    }

    private async Task<bool> TryReconnectSocketWhileStreamingAsync(CancellationToken ct)
    {
        using var attemptCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        var decision = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        Volatile.Write(ref _socketRetryDecision, decision);
        Volatile.Write(ref _socketRetryAttemptActive, 1);
        try
        {
            if (_socket.IsConnected)
            {
                return true;
            }

            await EnsureFreshAccessTokenAsync(attemptCts.Token);
            _socketUnproven = true;
            var connectTask = _socket.ConnectAsync(BuildSocketOptions(SocketRetrySettings(forStream: false)), attemptCts.Token);
            if (!connectTask.IsCompleted)
            {
                var timeoutTask = _clock.DelayAsync(_options.ReconnectSocketAttemptTimeout, attemptCts.Token);
                var finished = await Task.WhenAny(connectTask, timeoutTask);
                if (!ReferenceEquals(finished, connectTask))
                {
                    ct.ThrowIfCancellationRequested();
                    Diagnostic?.Invoke(this, "control socket reconnect timed out");
                    attemptCts.Cancel();
                    ObserveTaskFault(connectTask);
                    await DropSocketQuietlyAsync();
                    return false;
                }
            }

            await connectTask;
            ct.ThrowIfCancellationRequested();

            // The server answers a moment after the connect. Silence is not a
            // refusal: the socket is kept. A refusal can still come later.
            var answered = await Task.WhenAny(
                decision.Task,
                _clock.DelayAsync(_options.ReconnectSocketAttemptTimeout, attemptCts.Token));
            ct.ThrowIfCancellationRequested();
            if ((ReferenceEquals(answered, decision.Task) && !await decision.Task) || !_socket.IsConnected)
            {
                await DropSocketQuietlyAsync();
                return false;
            }

            try
            {
                await EmitStreamSettingsAsync(SocketRetrySettings(forStream: true), ct);
                await _socket.EmitAsync("control", "video", ct);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                throw;
            }
            catch (Exception ex)
            {
                Diagnostic?.Invoke(this, "control socket reconnected but stream setup failed: " + ex.Message);
                await DropSocketQuietlyAsync();
                return false;
            }

            if (Snapshot.State == SessionState.KeepAlive)
            {
                // It stops itself while the socket is down.
                StartKeepAliveHeartbeat();
            }

            if (!_socket.IsConnected)
            {
                Diagnostic?.Invoke(this, "control socket lost again while it was set up");
                return false;
            }

            Diagnostic?.Invoke(this, "control socket reconnected while video stayed live");
            return true;
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            return false;
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "control socket reconnect attempt failed: " + ex.Message);
            await DropSocketQuietlyAsync();
            return false;
        }
        finally
        {
            attemptCts.Cancel();
            Volatile.Write(ref _socketRetryAttemptActive, 0);
            Volatile.Write(ref _socketRetryDecision, null);
        }
    }

    public async Task EnableKeepAliveAsync(StreamSettings settings, CancellationToken ct = default)
    {
        EnsureLoggedIn();
        _settings = settings ?? throw new ArgumentNullException(nameof(settings));
        // An explicit user action gets a fresh relaunch budget, otherwise a
        // crash loop that exhausted the window would also block a deliberate
        // "keep the VM alive" request.
        ResetHoldClientLaunchBudget();

        if (await EnableKeepAliveInternalAsync(CanKeepOn, ct: ct) &&
            !_socket.IsConnected &&
            _client is not { HasExited: false })
        {
            // Nothing holds the PC yet. A hidden stream does, socket or not.
            TrySetSnapshot(s => s.State == SessionState.KeepAlive, s => s with { HoldAtRisk = true });
            ScheduleHoldClient();
        }
    }

    public Task SwitchToKeepAliveAsync(StreamSettings settings, CancellationToken ct = default)
        => SwitchToKeepAliveAsync(settings, ask: false, ct);

    private async Task SwitchToKeepAliveAsync(StreamSettings settings, bool ask, CancellationToken ct)
    {
        EnsureLoggedIn();
        _settings = settings ?? throw new ArgumentNullException(nameof(settings));
        ResetHoldClientLaunchBudget();
        if (await EnableKeepAliveInternalAsync(CanKeepOn, ask, ct) &&
            _client is not { HasExited: false })
        {
            ScheduleHoldClient();
        }
    }

    private static bool CanKeepOn(SessionSnapshot s) => s.State is
        SessionState.Ready or SessionState.Connecting or SessionState.Streaming or SessionState.KeepAlive;

    public void SetKeepAliveIntent(bool enabled)
    {
        if (Snapshot.State is SessionState.Streaming or SessionState.Ready or
            SessionState.Connecting or SessionState.KeepAlive or
            SessionState.Starting or SessionState.Booting)
        {
            SetSnapshot(s => s with { KeepAliveEnabled = enabled });
        }
    }

    public void EndCooldown()
    {
        // While a start is waiting for the previous session it goes on by itself.
        TrySetSnapshot(
            s => s.State == SessionState.Cooldown && !_leaseWaitInProgress,
            s => s with
            {
                State = SessionState.Idle,
                Error = null,
                KeepAliveEnabled = false,
                QueuePosition = null,
                LeavePrompt = false
            },
            // The cooldown was ended for the UI, so the internal rate limiter must
            // agree: a start now must not bounce back with "Cooldown active".
            () => _lastShutdown = null);
    }

    /// <summary>
    /// Launcher shutdown: never leave a streaming client behind. The Windows
    /// job object is the primary guard; this is the in-process fallback for
    /// environments where job assignment is refused.
    /// </summary>
    public void Shutdown()
    {
        CancelHoldTimerForShutdown();
        CancelQuietly(_startAttempt);
        CancelCapacityWait();
        CancelSocketRetry();
        _offerWatch?.Cancel();
        try { _connectAttempt?.Cancel(); } catch { }
        try { _holdPinAuthCts?.Cancel(); } catch { }
        try { StopKeepAliveHeartbeat(); } catch { }
        try { DetachClientLogFeed(); } catch { }
        try { _client?.Kill(); } catch { }
        try { _launcher.KillRunningClients(); } catch { }
    }

    public void DismissError()
    {
        // While the control connection is open the PC is still ours, and it costs
        // time: it must stay possible to open it again or to stop it.
        var connected = _socket.IsConnected;
        TrySetSnapshot(s => s.State == SessionState.Error, s => s with
        {
            State = connected ? ConnectedState() : SessionState.Idle,
            Error = null,
            KeepAliveEnabled = false,
            QueuePosition = null,
            LeavePrompt = false,
            HoldAtRisk = false
        });
    }

    /// <summary>What an open control connection stands for: a PC that is on, or one that still starts.</summary>
    private SessionState ConnectedState() =>
        _readyHandled != 0 || !string.IsNullOrWhiteSpace(_snapshot.VmIp) ? SessionState.Ready : SessionState.Booting;

    public Task DisconnectAsync(CancellationToken ct = default)
    {
        // "End session" with Keep the VM alive checked parks the machine; it
        // must not send closestream and force a cooldown.
        if (Snapshot.KeepAliveEnabled &&
            Snapshot.State is SessionState.Streaming or SessionState.KeepAlive or SessionState.Connecting)
        {
            return SwitchToKeepAliveAsync(_settings, ct);
        }

        return StopInternalAsync("disconnected", error: false, ct);
    }

    public Task StopAsync(CancellationToken ct = default) => StopWithResultAsync(ct);

    public Task<StopResult> StopWithResultAsync(CancellationToken ct = default) => StopInternalAsync("stopped", error: false, ct);

    public async Task ResolveLeaveAsync(bool keep, CancellationToken ct = default)
    {
        if (keep)
        {
            SetSnapshot(s => s with { LeavePrompt = false });
            return;
        }

        await StopInternalAsync("stopped", error: false, ct);
    }

    public ClipboardCommand CreateClipboardPasteCommand(string? text = null) => new() { Text = text };

    /// <summary>
    /// Routes a launched client's output into the controller. The previous
    /// client's handler is detached first so a retired process's reader can
    /// no longer feed lines after a replacement is launched.
    /// </summary>
    private void AttachClientLogFeed(IClientProcess client)
    {
        DetachClientLogFeed();
        EventHandler<string> handler = (_, line) => FeedClientLogLine(client, line);
        lock (_gate)
        {
            _clientLogSource = client;
            _clientLogHandler = handler;
        }

        client.OutputLine += handler;
    }

    /// <summary>
    /// Unsubscribes the tracked client output feed. When <paramref name="client"/>
    /// is given, only the feed of that exact process is detached, so a racing
    /// replacement's feed is never dropped.
    /// </summary>
    private void DetachClientLogFeed(IClientProcess? client = null)
    {
        IClientProcess? source;
        EventHandler<string>? handler;
        lock (_gate)
        {
            if (client is not null && !ReferenceEquals(_clientLogSource, client))
            {
                return;
            }

            source = _clientLogSource;
            handler = _clientLogHandler;
            _clientLogSource = null;
            _clientLogHandler = null;
        }

        if (source is null || handler is null)
        {
            return;
        }

        try
        {
            source.OutputLine -= handler;
        }
        catch
        {
            // Unsubscribing is best effort; FeedClientLogLine still ignores
            // lines from a source that is not the current client.
        }
    }

    public Task ShowStreamNoteAsync(string text)
    {
        IClientProcess? client;
        lock (_gate)
        {
            client = _client;
        }

        return client?.ShowNoteAsync(text) ?? Task.CompletedTask;
    }

    public async Task<bool> SetMouseFreeAsync(bool free, CancellationToken ct = default)
    {
        IClientProcess? client;
        lock (_gate)
        {
            client = _snapshot.State == SessionState.Streaming &&
                     _client is { HasExited: false, IsVisible: true } visible
                ? visible
                : null;
        }

        return client is not null && await client.SetMouseFreeAsync(free);
    }

    public async Task<bool> SetStreamMiniAsync(bool on, CancellationToken ct = default)
    {
        if (Snapshot.State != SessionState.Streaming)
        {
            return false;
        }

        IClientProcess? client;
        lock (_gate)
        {
            client = _client;
        }

        return client is { HasExited: false } && await client.SetMiniStreamAsync(on).ConfigureAwait(false);
    }

    public async Task<bool> SaveReplayAsync(CancellationToken ct = default)
    {
        if (Snapshot.State != SessionState.Streaming)
        {
            return false;
        }

        IClientProcess? client;
        lock (_gate)
        {
            client = _client;
        }

        return client is { HasExited: false } && await client.SaveReplayAsync().ConfigureAwait(false);
    }

    /// <summary>
    /// The startup step a client log line reports, in the order the client takes
    /// them: 1 to 7, or 0 for any other line.
    /// </summary>
    public static int HoldClientStartStep(string? line)
    {
        if (string.IsNullOrEmpty(line))
        {
            return 0;
        }

        if (line.Contains("Launch response:", StringComparison.OrdinalIgnoreCase))
        {
            return 1;
        }

        if (line.Contains("Initializing platform", StringComparison.OrdinalIgnoreCase))
        {
            return 2;
        }

        if (line.Contains("Initializing audio stream", StringComparison.OrdinalIgnoreCase))
        {
            return 3;
        }

        if (line.Contains("Starting RTSP handshake", StringComparison.OrdinalIgnoreCase))
        {
            return 4;
        }

        if (line.Contains("Initializing control stream", StringComparison.OrdinalIgnoreCase))
        {
            return 5;
        }

        if (line.Contains("Initializing video stream", StringComparison.OrdinalIgnoreCase))
        {
            return 6;
        }

        if (line.Contains("Initializing input stream", StringComparison.OrdinalIgnoreCase))
        {
            return 7;
        }

        return 0;
    }

    public void FeedClientLogLine(IClientProcess source, string line)
    {
        IClientProcess? current;
        lock (_gate)
        {
            current = _client;
        }

        // A retired client's reader thread can flush lines long after a
        // replacement client launched (a kill is not instantaneous and output
        // keeps draining). Only the current session's process may touch the
        // shared pairing/video/stream-status state.
        if (!ReferenceEquals(current, source))
        {
            return;
        }

        if (line.Contains("Detected quit key combo", StringComparison.OrdinalIgnoreCase))
        {
            _clientQuitRequested = true;
            if (Snapshot.State is SessionState.Streaming or SessionState.Connecting &&
                LeaveAction == StreamLeaveAction.Stop)
            {
                Diagnostic?.Invoke(this, "quit combo pressed; ending the session");
                _ = StopInternalAsync("stopped", error: false, CancellationToken.None);
                return;
            }
        }

        if (line.Contains("Antcloud keepalive hide requested", StringComparison.OrdinalIgnoreCase))
        {
            _ = RequestKeepAliveHideAsync();
            KeepAliveRequested?.Invoke(this, EventArgs.Empty);
            return;
        }

        if (line.Contains("Antcloud mic toggle requested", StringComparison.OrdinalIgnoreCase))
        {
            MicToggleRequested?.Invoke(this, EventArgs.Empty);
            return;
        }

        if (line.Contains("Antcloud lower quality requested", StringComparison.OrdinalIgnoreCase))
        {
            LowerQualityRequested?.Invoke(this, EventArgs.Empty);
            return;
        }

        if (line.Contains("Antcloud launcher requested", StringComparison.OrdinalIgnoreCase))
        {
            LauncherRequested?.Invoke(this, EventArgs.Empty);
            return;
        }

        if (line.Contains("Antcloud mini stream on", StringComparison.OrdinalIgnoreCase))
        {
            SetSnapshot(s => s with { MiniStream = true });
            return;
        }

        if (line.Contains("Antcloud mini stream off", StringComparison.OrdinalIgnoreCase))
        {
            SetSnapshot(s => s with { MiniStream = false });
            return;
        }

        // Why the user's own stream ended. The hidden client that only keeps the
        // PC on is not a stream the user watched, so its troubles stay in the log.
        const string failureMark = "Stream failure: ";
        var failureAt = line.IndexOf(failureMark, StringComparison.OrdinalIgnoreCase);
        if (failureAt >= 0)
        {
            var reason = line[(failureAt + failureMark.Length)..].Trim();
            Diagnostic?.Invoke(this, "stream failure: " + reason);
            NoteStreamFailure(reason);
        }

        // The client quits the moment its ENet control stream dies, but the
        // process can outlive the session. The server releases an unattached VM
        // after about a minute, so the park cannot wait for the process exit.
        if (line.Contains("Connection terminated", StringComparison.OrdinalIgnoreCase) ||
            line.Contains("Control stream received unexpected disconnect event", StringComparison.OrdinalIgnoreCase))
        {
            SignalStreamLost();
        }

        if (line.Contains("Pairing with", StringComparison.OrdinalIgnoreCase) &&
            line.Contains("before streaming", StringComparison.OrdinalIgnoreCase))
        {
            _clientPairing = true;
            _clientPairingFailed = false;
            _clientPairingError = null;
            Diagnostic?.Invoke(this, "client pairing started");
        }
        else if (line.Contains("Pairing completed", StringComparison.OrdinalIgnoreCase))
        {
            _clientPairing = false;
            Diagnostic?.Invoke(this, "client pairing completed");
        }
        else if (line.Contains("Pairing with", StringComparison.OrdinalIgnoreCase) &&
                 line.Contains("timed out", StringComparison.OrdinalIgnoreCase))
        {
            _clientPairing = false;
            _clientPairingFailed = true;
            _clientPairingError = "Pairing with the Virtual PC timed out.";
            Diagnostic?.Invoke(this, "client pairing timed out");
            _ = RecoverFromHoldPairingFailureAsync();
        }
        else if (line.Contains("Pairing failed", StringComparison.OrdinalIgnoreCase) ||
                 line.Contains("didn't match", StringComparison.OrdinalIgnoreCase) ||
                 line.Contains("Another pairing attempt is already in progress", StringComparison.OrdinalIgnoreCase) ||
                 line.Contains("cannot pair while a previous session", StringComparison.OrdinalIgnoreCase))
        {
            _clientPairing = false;
            _clientPairingFailed = true;
            _clientPairingError = line.Contains("didn't match", StringComparison.OrdinalIgnoreCase)
                ? "The server rejected the pairing PIN."
                : "Pairing with the Virtual PC failed.";
            Diagnostic?.Invoke(this, "client pairing failed: " + line);
            _ = RecoverFromHoldPairingFailureAsync();
        }

        var holdStartStep = HoldClientStartStep(line);
        if (holdStartStep > 0)
        {
            lock (_gate)
            {
                if (ReferenceEquals(_client, source))
                {
                    var stepBit = 1 << (holdStartStep - 1);
                    if ((_holdClientStepMask & stepBit) == 0)
                    {
                        _holdClientStepMask |= stepBit;
                        _holdClientProgress++;
                    }
                }
            }
        }

        // Do not use a decoded frame as the stream marker. The client decodes a
        // probe frame before pairing, which used to flip the UI to Streaming
        // while it was still sitting on the pairing request.
        if (!_clientVideoStarted &&
            (line.Contains("Video stream is ", StringComparison.OrdinalIgnoreCase) ||
             line.Contains("Video stream: ", StringComparison.OrdinalIgnoreCase)))
        {
            _clientVideoStarted = true;
            _streamLossSignalled = 0;
            _holdPairingRetries = 0;
            if (!_holdProfileActive && Snapshot.StreamFailure is not null)
            {
                SetSnapshot(s => s with { StreamFailure = null });
            }

            if (Snapshot.HoldAtRisk)
            {
                SetSnapshot(s => s with { HoldAtRisk = false });
            }

            Diagnostic?.Invoke(this, "client video started");
        }

        if (!StreamStatusParser.TryParse(line, out var update))
        {
            return;
        }

        _streamStatus = StreamStatusParser.Merge(_streamStatus, update);
        StreamStatusChanged?.Invoke(this, _streamStatus);
        if (update.NetworkDropPercent is not null)
        {
            ObserveAutoQuality(_streamStatus);
        }
    }

    private Task RequestKeepAliveHideAsync()
    {
        if (Volatile.Read(ref _qualitySwapInFlight) != 0)
        {
            // The window is about to be replaced: hidden as soon as that is settled.
            Interlocked.Exchange(ref _qualityHideAsked, 1);
            if (Volatile.Read(ref _qualitySwapInFlight) != 0 ||
                Interlocked.Exchange(ref _qualityHideAsked, 0) == 0)
            {
                return Task.CompletedTask;
            }
        }

        _clientQuitRequested = false;
        return SwitchToKeepAliveAsync(_settings, ask: LeaveAction == StreamLeaveAction.Ask, CancellationToken.None);
    }

    private async Task WaitForPreviousClientDetachAsync(CancellationToken ct)
    {
        // The old RTSP/control session can outlive the process by a moment.
        // Launching while the server still sees it produces the 'dual' event
        // or a server reset after the next client attaches.
        for (var attempt = 0; attempt < 20; attempt++)
        {
            if (_client is null or { HasExited: true })
            {
                break;
            }

            await _clock.DelayAsync(TimeSpan.FromMilliseconds(250), ct);
        }

        if (_lastClientExitAt is { } exitAt)
        {
            var dwell = TimeSpan.FromSeconds(2);
            var remaining = dwell - (_clock.UtcNow - exitAt);
            if (remaining > TimeSpan.Zero)
            {
                await _clock.DelayAsync(remaining, ct);
            }
        }

        var failures = 0;
        for (var attempt = 0; attempt < 40; attempt++)
        {
            try
            {
                if (!await _api.CheckConnectionAsync(_accessToken!, ct).WaitAsync(DetachCheckLimit, ct))
                {
                    return;
                }
            }
            catch (Exception ex) when (!ct.IsCancellationRequested)
            {
                // No answer says nothing about the old stream, and giving up here
                // would leave the PC without any stream.
                if (++failures >= 3)
                {
                    Diagnostic?.Invoke(this, "previous stream could not be checked; going on: " + ex.Message);
                    return;
                }
            }

            await _clock.DelayAsync(TimeSpan.FromMilliseconds(250), ct);
        }

        Diagnostic?.Invoke(this, "previous stream did not detach before reconnect");
    }

    private async Task RetryConnectAfterEarlyExitAsync()
    {
        try
        {
            await Task.Delay(TimeSpan.FromSeconds(2));
            if (Snapshot.State != SessionState.KeepAlive)
            {
                return;
            }

            Diagnostic?.Invoke(this, "retrying connect after early client exit");
            await ConnectAsync(_settings);
        }
        catch (OperationCanceledException)
        {
            // User stopped or the session ended while waiting.
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "connect retry failed: " + ex.Message);
        }
    }

    private async Task MonitorClientAsync(IClientProcess client)
    {
        try
        {
            await client.WaitForExitAsync();

            // A replacement client may already be connecting/streaming. An old
            // failed launch must not cancel the replacement or park its session.
            lock (_gate)
            {
                if (_stopping || _holdShutdown)
                {
                    return;
                }

                if (!ReferenceEquals(_client, client))
                {
                    Diagnostic?.Invoke(this, "stale client exit ignored");
                    return;
                }

                _client = null;
                _lastClientExitAt = _clock.UtcNow;
            }

            // The exited process can still drain buffered output for a moment;
            // stop feeding it into the controller.
            DetachClientLogFeed(client);

            var state = Snapshot.State;
            if (state is SessionState.Streaming or SessionState.Connecting &&
                _clientQuitRequested && LeaveAction == StreamLeaveAction.Stop)
            {
                Diagnostic?.Invoke(this, "client quit via combo; ending the session");
                await StopInternalAsync("stopped", error: false, CancellationToken.None);
                return;
            }

            if (state == SessionState.Streaming)
            {
                if (Volatile.Read(ref _qualitySwapInFlight) != 0)
                {
                    // The quality change handles a new window that fails to open. It
                    // looks at this mark when it ends, so the exit is never lost.
                    Interlocked.Exchange(ref _qualityClientExited, 1);
                    if (Volatile.Read(ref _qualitySwapInFlight) != 0 ||
                        Interlocked.Exchange(ref _qualityClientExited, 0) == 0)
                    {
                        return;
                    }
                }

                Diagnostic?.Invoke(this, "client exited while streaming");
                await ParkInKeepAliveAfterClientExitAsync();
            }
            else if (state == SessionState.KeepAlive)
            {
                Diagnostic?.Invoke(this, "hold client exited; parking recovery");
                await ParkInKeepAliveAfterClientExitAsync();
            }
            else if (state == SessionState.Connecting)
            {
                CancelConnectAttempt();
                var quitRequested = _clientQuitRequested;
                await ParkInKeepAliveAfterClientExitAsync();

                // A host that still thinks an old app is running rejects the
                // first launch. Retry once or twice unless the user pressed
                // Ctrl+F9 themselves.
                if (!quitRequested && _autoReconnectAttempts < 2 && Snapshot.State == SessionState.KeepAlive)
                {
                    _autoReconnectAttempts++;
                    _ = RetryConnectAfterEarlyExitAsync();
                }
            }
        }
        catch
        {
            // Client supervision must never take down the controller.
        }
    }

    /// <summary>
    /// Closing the streaming client is not a session stop. Keep the socket and
    /// tell the server to keep the video session warm so the UI can reconnect
    /// without a full VM reboot. Only an explicit stop ends the session.
    /// </summary>
    /// <summary>
    /// Warm profile for the still-attached same-client session. The decoder was
    /// negotiated at the user's resolution/codec, so keep those fixed and ask
    /// the vendor for the configured low hold profile while the client is
    /// hidden. Connect restores the full profile on the same client.
    /// </summary>
    private StreamSettings BuildWarmSettings(StreamSettings settings) => settings with
    {
        Fps = _options.HoldFps,
        BitrateKbps = _options.HoldBitrateKbps
    };

    /// <summary>
    /// The warm/hold client is infrastructure, not a viewing session. It keeps
    /// the user's resolution, codec and AutoPair so the VM pairs and negotiates
    /// exactly like a normal connect; only audio, windowing and the low hold
    /// profile differ. The user's real stream settings are untouched and apply
    /// to the next explicit start.
    /// </summary>
    private StreamSettings BuildHoldSettings(StreamSettings settings) => settings with
    {
        Fps = _options.HoldFps,
        BitrateKbps = _options.HoldBitrateKbps,
        DisplayMode = DisplayMode.Windowed,
        // Losing the hidden client must not close what runs on the VM.
        QuitAfter = false,
        MuteOnFocusLoss = true
    };

    private StreamSettings HeldProfile() =>
        _holdProfileActive ? BuildHoldSettings(_settings) : BuildWarmSettings(_settings);

    private async Task ParkInKeepAliveAfterClientExitAsync()
    {
        try
        {
            // The user closed the stream without asking for a stop. The hidden
            // stream holds the PC on its own, so a lost connection changes nothing.
            var left = _clientQuitRequested &&
                LeaveAction != StreamLeaveAction.Stop &&
                Snapshot.State is SessionState.Streaming or SessionState.Connecting &&
                !string.IsNullOrWhiteSpace(Snapshot.VmIp);
            var connected = _socket.IsConnected;
            if (!connected && !left)
            {
                await StopInternalAsync("client exited and socket was gone", error: false, CancellationToken.None);
                return;
            }

            // The hold stream exists only to keep the VM alive. Do not decode
            // or encode the full desktop profile while nobody is watching.
            // The user left the stream, so ask what should happen to the PC. Only
            // once: the hidden stream that follows can end as well.
            var ask = _clientQuitRequested && LeaveAction == StreamLeaveAction.Ask;
            _clientQuitRequested = false;
            var parked = TrySetSnapshot(
                s => !_stopping &&
                     s.State is SessionState.Streaming or SessionState.Connecting or SessionState.KeepAlive,
                s => s with
                {
                    State = SessionState.KeepAlive,
                    KeepAliveEnabled = true,
                    LeavePrompt = s.LeavePrompt || ask,
                    HoldAtRisk = true,
                    HoldIsSmall = true,
                    Error = null,
                    QueuePosition = null
                },
                () => _holdProfileActive = true);
            if (parked)
            {
                // Cancelling the attempt can finish Connect before we park.
                RestoreHoldTimer();
                StartKeepAliveHeartbeat();
                ScheduleHoldClient();
                if (!connected)
                {
                    StartSocketRetry();
                }
            }

            Diagnostic?.Invoke(this, parked
                ? "client exited; VM parked in keepalive"
                : "client exited; session was already stopping");
            if (parked && connected)
            {
                await SendHeldProfileAsync(CancellationToken.None);
            }
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "client-exit keepalive failed: " + ex.Message);
            await StopInternalAsync("client exited", error: false, CancellationToken.None);
        }
    }

    /// <summary>
    /// Keeps the PC on from now on. The window goes first, because hiding has to be
    /// instant. The server hears about it afterwards, and a connection that is slow
    /// or just gone is no reason not to hide.
    /// </summary>
    private async Task<bool> EnableKeepAliveInternalAsync(
        Func<SessionSnapshot, bool> eligible,
        bool ask = false,
        CancellationToken ct = default)
    {
        if (!TrySetSnapshot(
                s => !_stopping && eligible(s),
                s => s with
                {
                    State = SessionState.KeepAlive,
                    KeepAliveEnabled = true,
                    LeavePrompt = s.LeavePrompt || ask,
                    HoldIsSmall = _holdProfileActive,
                    Error = null,
                    QueuePosition = null
                },
                () =>
                {
                    // The server releases a parked VM about a minute after the client
                    // disconnects. Keep the real client session attached but hidden.
                    if (_client is { HasExited: false } client)
                    {
                        client.SetVisible(false);
                    }
                    else
                    {
                        _holdProfileActive = false;
                    }
                }))
        {
            return false;
        }

        StartKeepAliveHeartbeat();
        if (_socket.IsConnected)
        {
            await SendHeldProfileAsync(ct);
        }
        else
        {
            StartSocketRetry();
        }

        return true;
    }

    /// <summary>
    /// Asks the server for the small stream while nobody watches. The resolution and
    /// codec stay the same so the existing decoder remains valid. The heartbeat
    /// repeats it, so one that does not get through is no loss.
    /// </summary>
    private async Task SendHeldProfileAsync(CancellationToken ct)
    {
        try
        {
            await EmitStreamSettingsAsync(HeldProfile(), ct);
            await _socket.EmitAsync("control", "video", ct);
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "held profile not sent: " + ex.Message);
        }
    }

    /// <summary>
    /// The client reported that its session died. Park the VM now instead of
    /// waiting for the process to exit: the client can outlive its session, and
    /// the server drops an unattached VM after roughly a minute.
    /// </summary>
    private void SignalStreamLost()
    {
        if (Volatile.Read(ref _qualitySwapInFlight) != 0)
        {
            // The quality change is replacing this window itself and knows why.
            return;
        }

        // The control stream's own message can come first, and this client is
        // retired right after it. A better reason, if there was one, stays.
        if (Snapshot.StreamFailure is null)
        {
            NoteStreamFailure("lost");
        }

        if (Snapshot.State is not (SessionState.Streaming or SessionState.KeepAlive))
        {
            return;
        }

        if (Interlocked.Exchange(ref _streamLossSignalled, 1) == 1)
        {
            return;
        }

        Diagnostic?.Invoke(this, "stream connection lost; parking the vm");
        _ = ParkInKeepAliveAfterClientExitAsync();
    }

    /// <summary>Remembers why the user's own stream ended, hidden or not. The
    /// client that only holds the PC never counts.</summary>
    private void NoteStreamFailure(string reason) => TrySetSnapshot(
        s => !_holdProfileActive &&
             s.State is (SessionState.Connecting or SessionState.Streaming or SessionState.KeepAlive),
        s => s with { StreamFailure = reason });

    private void ScheduleHoldClient()
    {
        if (!_options.KeepAliveHoldClient)
        {
            return;
        }

        lock (_gate)
        {
            if (_holdShutdown)
            {
                return;
            }

            if (_holdClientTask is { IsCompleted: false })
            {
                // It may just have finished its work and not see this any more.
                _holdClientWanted = true;
                return;
            }

            _holdClientWanted = false;
            var launchSignal = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            _holdLaunchSignal = launchSignal;
            var initiatedDuringConnect = Volatile.Read(ref _connectInFlight) != 0;
            _holdClientTask = Task.Run(() => EnsureHoldClientAsync(launchSignal, initiatedDuringConnect));
            _ = _holdClientTask.ContinueWith(
                _ => ScheduleWantedHoldClient(),
                CancellationToken.None,
                TaskContinuationOptions.DenyChildAttach,
                TaskScheduler.Default);
        }
    }

    /// <summary>Makes up for a request that came while the last start was ending.</summary>
    private void ScheduleWantedHoldClient()
    {
        lock (_gate)
        {
            if (!_holdClientWanted || _holdClientTask is { IsCompleted: false })
            {
                return;
            }

            _holdClientWanted = false;
            if (_stopping || _snapshot.State != SessionState.KeepAlive ||
                Volatile.Read(ref _connectInFlight) != 0 || _client is { HasExited: false })
            {
                return;
            }
        }

        ScheduleHoldClient();
    }

    /// <summary>Clear the background relaunch budget. Called for explicit user
    /// actions so a normal keepalive transition is never blocked by an earlier
    /// crash loop.</summary>
    private void ResetHoldClientLaunchBudget()
    {
        lock (_gate)
        {
            _holdClientLaunches.Clear();
            _holdLaunchLimiterNotified = false;
        }
    }

    /// <summary>
    /// Reserve one background hold-client launch. A client that exits right
    /// after every launch would otherwise re-arm the supervision loop forever
    /// (each exit schedules a fresh hold client). The window bounds that churn
    /// while leaving normal single-exit replacement untouched.
    /// </summary>
    private bool TryReserveHoldClientLaunch()
    {
        var now = _clock.UtcNow;
        lock (_gate)
        {
            _holdClientLaunches.RemoveAll(
                startedAt => now - startedAt >= _options.HoldClientLaunchWindow);

            if (_holdClientLaunches.Count >= _options.HoldClientLaunchMaxPerWindow)
            {
                return false;
            }

            _holdClientLaunches.Add(now);
            return true;
        }
    }

    private async Task EnsureHoldClientAsync(TaskCompletionSource launchSignal, bool initiatedDuringConnect)
    {
        try
        {
            while (Snapshot.State == SessionState.KeepAlive && !_stopping && !_holdShutdown)
            {
                if (!initiatedDuringConnect && Volatile.Read(ref _connectInFlight) != 0)
                {
                    // A user connect took ownership and is retiring or
                    // launching the stream itself.
                    return;
                }

                IClientProcess? existing;
                lock (_gate)
                {
                    existing = _client;
                }

                if (existing is { HasExited: false })
                {
                    if (Volatile.Read(ref _streamLossSignalled) == 0)
                    {
                        // A healthy client already owns the session. Never
                        // start a second one while it lives.
                        return;
                    }

                    Diagnostic?.Invoke(this, "retiring lost client before hold replacement");
                    await FinishBeforeClientStopAsync();
                    if (!await StopClientForHoldReplacementAsync(existing))
                    {
                        Diagnostic?.Invoke(this, "hold replacement deferred; another client is already live");
                        return;
                    }

                    continue;
                }

                IClientProcess? launched = null;
                try
                {
                    if (!TryReserveHoldClientLaunch())
                    {
                        if (!_holdLaunchLimiterNotified)
                        {
                            _holdLaunchLimiterNotified = true;
                            Diagnostic?.Invoke(this,
                                $"hold client relaunch suppressed: {_options.HoldClientLaunchMaxPerWindow} launches " +
                                $"within {_options.HoldClientLaunchWindow.TotalMinutes:0} min");
                        }

                        Diagnostic?.Invoke(this, "hold client recovery exhausted; VM remains at risk");
                        return;
                    }

                    // After hours in the background the sign-in is an old one, and pairing needs it.
                    await EnsureFreshAccessTokenAsync(CancellationToken.None);
                    var vmIp = string.IsNullOrWhiteSpace(Snapshot.VmIp)
                        ? null
                        : await _addressResolver.ResolveAsync(Snapshot.VmIp, CancellationToken.None);
                    if (string.IsNullOrWhiteSpace(vmIp))
                    {
                        vmIp = await GetVmIpWithRetryAsync(CancellationToken.None);
                    }

                    if (string.IsNullOrWhiteSpace(vmIp))
                    {
                        Diagnostic?.Invoke(this, "hold replacement failed: VM address unavailable");
                        await _clock.DelayAsync(TimeSpan.FromSeconds(2), CancellationToken.None);
                        continue;
                    }

                    SetSnapshot(s => s with { VmIp = vmIp });
                    var pin = _options.PinFactory();
                    _clientVideoStarted = false;
                    ResetHoldClientProgress();
                    _clientPairing = false;
                    _clientPairingFailed = false;
                    _clientPairingError = null;
                    _streamLossSignalled = 0;

                    // Give the foreground client's RTSP/control session a moment to
                    // detach. Attaching the hold in the same second left the vendor
                    // auth pending and then reset the session.
                    if (_lastClientExitAt is { } exitedAt &&
                        _clock.UtcNow - exitedAt < TimeSpan.FromSeconds(10))
                    {
                        await _clock.DelayAsync(TimeSpan.FromSeconds(2), CancellationToken.None);
                    }

                    if (!initiatedDuringConnect && Volatile.Read(ref _connectInFlight) != 0)
                    {
                        return;
                    }

                    // A hold client is a real streaming client and must complete
                    // pairing just like a foreground launch. Without this call the
                    // server never learns the new PIN and every pairing request
                    // hangs until its 60 second timeout.
                    StartHoldPinAuthentication(pin);

                    launched = await _launcher.LaunchAsync(
                        vmIp!, _options.AppName, BuildHoldSettings(_settings), pin, hidden: true, CancellationToken.None);

                    lock (_gate)
                    {
                        // A connect that came in between opens a stream of its own.
                        if (Snapshot.State != SessionState.KeepAlive || _stopping || _holdShutdown ||
                            (!initiatedDuringConnect && Volatile.Read(ref _connectInFlight) != 0))
                        {
                            try
                            {
                                launched.Kill();
                            }
                            catch
                            {
                            }

                            return;
                        }

                        if (_client is { HasExited: false })
                        {
                            // Never run two clients at once.
                            try
                            {
                                launched.Kill();
                            }
                            catch
                            {
                            }

                            return;
                        }

                        _holdProfileActive = true;
                        _client = launched;
                        _clientAdopted = false;
                    }

                    TrySetSnapshot(
                        s => s.State == SessionState.KeepAlive && _holdProfileActive,
                        s => s with { HoldIsSmall = true });
                    AttachClientLogFeed(launched);
                    _ = launched.SetKeepAliveAsync(LeaveAction != StreamLeaveAction.Stop);
                    _ = MonitorClientAsync(launched);
                    _ = HideHoldClientAsync(launched);
                    Diagnostic?.Invoke(this, "hold client attached in the background");
                    launchSignal.TrySetResult();

                    var (videoStarted, waited) = await WaitForHoldVideoAsync(launched);
                    if (videoStarted)
                    {
                        return;
                    }

                    lock (_gate)
                    {
                        if (_client is { HasExited: false } newer && !ReferenceEquals(newer, launched))
                        {
                            // A foreground connect took over the session.
                            return;
                        }
                    }

                    if (Volatile.Read(ref _connectInFlight) != 0)
                    {
                        // A user connect owns the transition and retires this
                        // hold client itself.
                        return;
                    }

                    Diagnostic?.Invoke(this,
                        $"hold client produced no video within {waited.TotalSeconds:0}s; replacing it");
                    if (!await StopClientForHoldReplacementAsync(launched))
                    {
                        Diagnostic?.Invoke(this, "hold replacement deferred; another client is already live");
                        return;
                    }
                }
                catch (Exception ex)
                {
                    Diagnostic?.Invoke(this, "hold client launch failed: " + ex.Message);
                    if (launched is not null && !await StopClientForHoldReplacementAsync(launched))
                    {
                        return;
                    }

                    await _clock.DelayAsync(TimeSpan.FromSeconds(2), CancellationToken.None);
                }
            }
        }
        finally
        {
            launchSignal.TrySetResult();
            if (Snapshot.State == SessionState.KeepAlive &&
                !_stopping && !_holdShutdown &&
                Volatile.Read(ref _connectInFlight) == 0 &&
                !_socket.IsConnected &&
                _client is not { HasExited: false })
            {
                // Neither a stream nor a connection holds the PC any more, so it
                // must not be shown as kept on.
                await StopInternalAsync("client exited and socket was gone", error: false, CancellationToken.None);
            }
        }
    }

    private void ResetHoldClientProgress()
    {
        lock (_gate)
        {
            _holdClientStepMask = 0;
            _holdClientProgress = 0;
        }
    }

    private async Task<(bool Started, TimeSpan Waited)> WaitForHoldVideoAsync(IClientProcess client)
    {
        const double PollMilliseconds = 250.0;
        var pollInterval = TimeSpan.FromMilliseconds(PollMilliseconds);
        var timeout = _options.HoldVideoStartTimeout;
        var limit = _options.HoldVideoStartLimit;
        var polls = timeout <= TimeSpan.Zero
            ? 0
            : (int)Math.Ceiling(timeout.TotalMilliseconds / PollMilliseconds);
        var limitPolls = limit <= TimeSpan.Zero
            ? 0
            : (int)Math.Ceiling(limit.TotalMilliseconds / PollMilliseconds);
        var deadline = Math.Min(polls, limitPolls);
        var seenProgress = 0;
        var attempt = 0;
        for (; ; attempt++)
        {
            if (client.HasExited)
            {
                return (false, TimeSpan.FromMilliseconds(attempt * PollMilliseconds));
            }

            int progress;
            lock (_gate)
            {
                if (!ReferenceEquals(_client, client))
                {
                    return (false, TimeSpan.FromMilliseconds(attempt * PollMilliseconds));
                }

                progress = _holdClientProgress;
            }

            if (_clientVideoStarted)
            {
                return (true, TimeSpan.FromMilliseconds(attempt * PollMilliseconds));
            }

            if (progress > seenProgress)
            {
                seenProgress = progress;
                deadline = Math.Max(deadline, Math.Min(attempt + polls, limitPolls));
            }

            if (Snapshot.State != SessionState.KeepAlive || _stopping || _holdShutdown)
            {
                return (false, TimeSpan.FromMilliseconds(attempt * PollMilliseconds));
            }

            if (attempt >= deadline)
            {
                break;
            }

            await _clock.DelayAsync(pollInterval, CancellationToken.None);
        }

        return (false, TimeSpan.FromMilliseconds(attempt * PollMilliseconds));
    }

    private async Task<bool> StopClientForHoldReplacementAsync(IClientProcess client)
    {
        lock (_gate)
        {
            if (!ReferenceEquals(_client, client) && _client is { HasExited: false })
            {
                // A newer client already took ownership; never launch over it.
                return false;
            }

            if (ReferenceEquals(_client, client))
            {
                _client = null;
            }
        }

        DetachClientLogFeed(client);
        if (!client.HasExited)
        {
            try
            {
                client.Kill();
            }
            catch
            {
            }
        }

        using var exitWait = new CancellationTokenSource(TimeSpan.FromSeconds(3));
        try
        {
            await client.WaitForExitAsync(exitWait.Token).ConfigureAwait(false);
        }
        catch
        {
            // The wait is bounded; the exit check below decides whether it is safe.
        }

        if (!client.HasExited)
        {
            return false;
        }

        _lastClientExitAt = _clock.UtcNow;
        return true;
    }
    private void StartHoldPinAuthentication(int pin)
    {
        var cts = new CancellationTokenSource();
        CancellationTokenSource? previous;
        lock (_gate)
        {
            previous = _holdPinAuthCts;
            _holdPinAuthCts = cts;
        }

        try
        {
            previous?.Cancel();
            previous?.Dispose();
        }
        catch
        {
            // Replacing a stale auth loop must not break the hold launch.
        }

        Diagnostic?.Invoke(this, "hold client PIN authentication started");
        _ = AuthenticatePinInBackgroundAsync(
            pin.ToString(CultureInfo.InvariantCulture), cts.Token);
    }

    private void StopHoldPinAuthentication()
    {
        CancellationTokenSource? cts;
        lock (_gate)
        {
            cts = _holdPinAuthCts;
            _holdPinAuthCts = null;
        }

        if (cts is null)
        {
            return;
        }

        try
        {
            cts.Cancel();
            cts.Dispose();
        }
        catch
        {
            // Teardown is best effort.
        }
    }

    /// <summary>
    /// The SDL window is created after pairing, not at process start. Keep
    /// re-applying the transparent state until the client is resumed so a
    /// hold session cannot pop up a visible fullscreen window later.
    /// </summary>
    private async Task HideHoldClientAsync(IClientProcess client)
    {
        for (var attempt = 0; attempt < 120; attempt++)
        {
            if (client.HasExited || Snapshot.State is not (SessionState.KeepAlive or SessionState.Ready))
            {
                return;
            }

            lock (_gate)
            {
                if (!ReferenceEquals(_client, client))
                {
                    return;
                }
            }

            client.SetVisible(false);
            await _clock.DelayAsync(TimeSpan.FromSeconds(1), CancellationToken.None);
        }
    }

    /// <summary>
    /// A pairing failure leaves the Moonlight process alive in its UI loop.
    /// For a background hold client that process must be replaced, otherwise
    /// it sits hidden forever and the VM is only kept alive by the socket
    /// heartbeat. Limit retries so a server-side pairing outage cannot spin.
    /// </summary>
    private async Task RecoverFromHoldPairingFailureAsync()
    {
        if (Snapshot.State != SessionState.KeepAlive)
        {
            return;
        }

        if (Interlocked.Increment(ref _holdPairingRetries) > 3)
        {
            Diagnostic?.Invoke(this, "hold client pairing retries exhausted");
            return;
        }

        await _clock.DelayAsync(TimeSpan.FromSeconds(2), CancellationToken.None);
        if (Snapshot.State != SessionState.KeepAlive)
        {
            return;
        }

        IClientProcess? client;
        lock (_gate)
        {
            client = _client;
        }

        if (client is null || client.HasExited)
        {
            return;
        }

        Diagnostic?.Invoke(this, "replacing hold client after pairing failure");
        try
        {
            client.Kill();
        }
        catch
        {
            // MonitorClient will still observe the exit when it happens.
        }
    }

    private void StartKeepAliveHeartbeat()
    {
        var interval = _options.KeepAliveHeartbeatInterval;
        if (interval <= TimeSpan.Zero)
        {
            return;
        }

        lock (_gate)
        {
            // Replaced in one go: a timer that nobody knows any more would tick for ever.
            _keepAliveTimer?.Dispose();
            Timer? timer = null;
            timer = new Timer(
                _ => _ = KeepAliveHeartbeatAsync(timer),
                null,
                interval,
                interval);
            _keepAliveTimer = timer;
        }
    }

    private void StopKeepAliveHeartbeat() => StopKeepAliveHeartbeat(null);

    private void StopKeepAliveHeartbeat(Timer? owner)
    {
        Timer? timer = null;
        lock (_gate)
        {
            if (owner is not null && !ReferenceEquals(_keepAliveTimer, owner))
            {
                // A stale heartbeat callback must not dispose the newer timer
                // installed while the previous one was still firing.
                return;
            }

            timer = _keepAliveTimer;
            _keepAliveTimer = null;
        }

        try
        {
            timer?.Dispose();
        }
        catch
        {
            // Disposal is best effort.
        }
    }

    private async Task KeepAliveHeartbeatAsync(Timer? owner = null)
    {
        if (Interlocked.Exchange(ref _keepAliveHeartbeatBusy, 1) != 0)
        {
            return;
        }

        try
        {
            if (Snapshot.State != SessionState.KeepAlive || !_socket.IsConnected)
            {
                StopKeepAliveHeartbeat(owner);
                return;
            }

            // The server releases an idle held VM after roughly a minute.
            // Re-assert the stream contract to keep the lease alive. Both the
            // hold client and a hidden foreground client keep the user's
            // resolution and run the configured HoldFps/HoldBitrateKbps profile.
            await _socket.EmitAsync(
                "setstream",
                StreamSettingsFormatter.ToStreamString(HeldProfile()),
                CancellationToken.None);
            await _socket.EmitAsync("control", "video", CancellationToken.None);
            Diagnostic?.Invoke(this, "keepalive heartbeat sent");
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "keepalive heartbeat failed: " + ex.Message);
        }
        finally
        {
            Interlocked.Exchange(ref _keepAliveHeartbeatBusy, 0);
        }
    }

    private void CancelCapacityWait()
    {
        var cts = _capacityCts;
        _capacityCts = null;
        _capacityTask = null;
        if (cts is not null)
        {
            try
            {
                cts.Cancel();
            }
            catch
            {
                // Cancellation must not block teardown.
            }

            cts.Dispose();
        }
    }

    private async Task StopCapacityWaitAsync()
    {
        var task = _capacityTask;
        CancelCapacityWait();
        if (task is null)
        {
            return;
        }

        try
        {
            // Let an in-flight probe finish its disconnect before a new start
            // opens another socket, otherwise the server sees a second stream.
            await task.WaitAsync(TimeSpan.FromSeconds(2));
        }
        catch
        {
            // Canceled or timed out; StopInternal will close the socket below.
        }
    }

    private async Task DisconnectCapacityProbeAsync()
    {
        try
        {
            await _socket.DisconnectAsync(CancellationToken.None);
        }
        catch
        {
            // The probe socket is allowed to be gone already.
        }
    }

    private async Task BeginCapacityWaitAsync()
    {
        if (_capacityCts is { IsCancellationRequested: false })
        {
            await KeepWaitingInLineAsync();
            return;
        }

        // Mark the wait before disconnecting so OnSocketDisconnected treats the
        // disconnect as intentional rather than a fatal socket error.
        var cts = new CancellationTokenSource();
        if (!TrySetWaitingInLine(s => !_holdShutdown && !_stopping && IsBootEligible(s), () => _capacityCts = cts))
        {
            return;
        }

        await DisconnectCapacityProbeAsync();
        lock (_gate)
        {
            if (!IsCurrentCapacityWait(cts))
            {
                return;
            }

            _capacityTask = Task.Run(() => CapacityLoopAsync(cts));
        }

        Diagnostic?.Invoke(this, "capacity full; waiting for a free host");
    }

    // The probe socket now belongs to the PC. Let its connect finish.
    private void EndCapacityWaitOnAllocation()
    {
        _capacityCts = null;
        _capacityTask = null;
    }

    private bool IsCurrentCapacityWait(CancellationTokenSource? wait) =>
        wait is not null && ReferenceEquals(_capacityCts, wait);

    private bool TrySetWaitingInLine(Func<SessionSnapshot, bool> predicate, Action? onAccepted = null) =>
        TrySetSnapshot(
            predicate,
            s => s with
            {
                State = SessionState.Starting,
                QueuePosition = -1,
                Error = null,
                KeepAliveEnabled = false
            },
            onAccepted);

    /// <summary>
    /// This request was refused, which is not the end of the wait. A Stop is, and
    /// it can come while the refused connection is still being closed.
    /// </summary>
    private async Task KeepWaitingInLineAsync()
    {
        var wait = _capacityCts;
        await DisconnectCapacityProbeAsync();
        TrySetWaitingInLine(_ => IsCurrentCapacityWait(wait));
    }

    /// <summary>
    /// The wait can last for hours, and the sign-in it began with does not. False
    /// when Antcloud does not know the user any more, which ends the wait.
    /// </summary>
    private async Task<bool> RenewSignInWhileWaitingAsync(CancellationToken ct)
    {
        if (AccessTokenAge < AccessTokenFreshFor)
        {
            return true;
        }

        try
        {
            await SharedTokenRefresh().WaitAsync(ct);
        }
        catch (Exception ex) when (!ct.IsCancellationRequested)
        {
            Diagnostic?.Invoke(this, "sign-in not renewed while waiting: " + ex.Message);
            if (IsSignInRefused(ex))
            {
                await StopInternalAsync(ex.Message, error: true, CancellationToken.None);
                return false;
            }
        }

        return true;
    }

    private static bool IsSignInRefused(Exception ex) =>
        ex.Message.Contains("HTTP 401", StringComparison.OrdinalIgnoreCase) ||
        ex.Message.Contains("HTTP 403", StringComparison.OrdinalIgnoreCase) ||
        ex.Message.Contains("re-authentication", StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// What Antcloud says to a request made while waiting in line. Most of it passes,
    /// such as a server that is just restarting, and the next request follows.
    /// </summary>
    private async Task HandleQueueAnswerAsync(string? reason)
    {
        Diagnostic?.Invoke(this, $"capacity probe inactive: {reason}");
        if (EndsTheWaitInLine(reason))
        {
            await StopInternalAsync($"inactive: {reason}", error: true, CancellationToken.None);
            return;
        }

        var wait = _capacityCts;
        await KeepWaitingInLineAsync();
        if (string.Equals(reason, "dual", StringComparison.OrdinalIgnoreCase) &&
            await TryResolveDualVmAddressAsync(CancellationToken.None) is { Length: > 0 } vmIp &&
            PublishReconnectOffer(
                vmIp,
                _settings,
                s => IsCurrentCapacityWait(wait) && IsBootEligible(s),
                diagnostic: "the PC is on already; reconnect offered"))
        {
            CancelCapacityWait();
        }
    }

    /// <summary>
    /// True for answers about the account or its plan, which asking again does not
    /// change. A sign-in that is only too old is renewed for the next request.
    /// </summary>
    private bool EndsTheWaitInLine(string? reason)
    {
        switch (reason?.ToLowerInvariant())
        {
            case "planover" or "planempty" or "planexpired" or "planrequired" or "daytime" or
                "accountdisabled" or "suspended" or "vmnotfound" or "emailverification":
                return true;
            case "wrongtoken" or "authinvalid":
                var renewed = AccessTokenAge < CapacityAnswerTimeout + CapacityMinimumWait;
                _accessTokenAt = DateTimeOffset.MinValue;
                return renewed;
            default:
                return false;
        }
    }

    private async Task CapacityLoopAsync(CancellationTokenSource cts)
    {
        var ct = cts.Token;
        var attempt = 0;
        DateTimeOffset? askedAt = null;
        try
        {
            while (!ct.IsCancellationRequested && IsCurrentCapacityWait(cts))
            {
                var delays = _options.CapacityRetryDelays;
                var interval = delays.Count == 0
                    ? TimeSpan.FromSeconds(60)
                    : delays[Math.Min(attempt, delays.Count - 1)];

                // Count from the last request, not from its answer, which can take
                // 10 s or more. The short minimum keeps a very slow answer from
                // causing two requests right after each other.
                var delay = askedAt is { } asked ? asked + interval - _clock.UtcNow : interval;
                var minimum = interval < CapacityMinimumWait ? interval : CapacityMinimumWait;
                if (delay < minimum)
                {
                    delay = minimum;
                }

                // Publish the wait so the queue screen can show a countdown
                // instead of an unexplained spinner. The session state is left
                // alone: the capacity path owns it, and overriding it here would
                // fight the Starting/Booting transitions the UI polls for.
                var dueAt = _clock.UtcNow + delay;
                SetSnapshot(s => s with
                {
                    QueueAttempt = attempt,
                    QueueNextAttemptAt = dueAt,
                    QueueLastResult = attempt == 0 ? "waiting for a free host" : s.QueueLastResult
                });

                try
                {
                    await _clock.DelayAsync(delay, ct);
                }
                catch (OperationCanceledException)
                {
                    return;
                }

                if (ct.IsCancellationRequested)
                {
                    return;
                }

                attempt++;
                askedAt = _clock.UtcNow;
                Diagnostic?.Invoke(this, $"capacity retry {attempt}");
                SetSnapshot(s => s with
                {
                    QueueAttempt = attempt,
                    QueueNextAttemptAt = null,
                    QueueLastResult = $"probe {attempt} sent"
                });

                try
                {
                    if (!await RenewSignInWhileWaitingAsync(ct))
                    {
                        return;
                    }

                    await StartAsyncCore(
                        new StartSessionOptions { Settings = _settings, KeepAlive = _keepAliveRequested },
                        refreshToken: false,
                        ct,
                        queueProbe: true);
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested)
                {
                    return;
                }
                catch (Exception ex)
                {
                    Diagnostic?.Invoke(this, "capacity retry failed: " + ex.Message);
                }

                // Hold this probe open until the server reports a boot, a
                // failure, or the socket closes. Calling StartAsyncCore again
                // while it is still connected creates a second server stream.
                var lastTick = (int)(CapacityAnswerTimeout / CapacityProbePoll) - 1;
                for (var probeTick = 0; probeTick <= lastTick && !ct.IsCancellationRequested; probeTick++)
                {
                    var state = Snapshot.State;
                    if (!IsCurrentCapacityWait(cts)) return;
                    if (state is SessionState.Booting or SessionState.Ready or
                        SessionState.Connecting or SessionState.Streaming or
                        SessionState.KeepAlive or SessionState.Error)
                    {
                        // A real "all hosts busy" answer is final for this
                        // cycle: stop holding the probe open and go straight to
                        // the next delay. Waiting out the remaining ticks only
                        // stretches the interval well beyond the configured one.
                        if (state == SessionState.Booting && Snapshot.QueueLastResult == "all hosts busy")
                        {
                            break;
                        }

                        // Lost again before the PC came, and during a wait nobody else
                        // notices that. The next request follows.
                        if (!_socket.IsConnected && TrySetWaitingInLine(
                                s => IsCurrentCapacityWait(cts) && s.State == SessionState.Booting))
                        {
                            break;
                        }

                        return;
                    }

                    if (!_socket.IsConnected)
                    {
                        break;
                    }

                    if (probeTick == lastTick)
                    {
                        Diagnostic?.Invoke(this, "capacity probe timed out; retrying");
                        try
                        {
                            await _socket.DisconnectAsync(CancellationToken.None);
                        }
                        catch
                        {
                            // The probe socket may already be gone.
                        }

                        break;
                    }

                    await _clock.DelayAsync(CapacityProbePoll, ct);
                }
            }
        }
        finally
        {
            if (ReferenceEquals(_capacityCts, cts))
            {
                _capacityCts = null;
                _capacityTask = null;
            }

            cts.Dispose();
        }
    }

    /// <summary>
    /// True when the stop came from the user or from a normal end of session,
    /// as opposed to the vendor tearing the VM down underneath us. Only the
    /// former may charge a cooldown.
    /// </summary>
    private static bool IsUserInitiatedStop(string? reason)
    {
        if (string.IsNullOrWhiteSpace(reason))
        {
            return false;
        }

        // Vendor-side causes: the user is entitled to retry immediately.
        var vendorSide = new[]
        {
            "reset",
            "vmissue",
            "vmfault",
            "plan ended",
            "planover",
            "inactive",
            "client exited",
            "socket",
            "serversfull",
            "capacity"
        };

        foreach (var marker in vendorSide)
        {
            if (reason.Contains(marker, StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }
        }

        return true;
    }

    /// <summary>
    /// The vendor also uses "inactive" for notices. An unverified email blocks a
    /// start, but neither notice is a reason to end a running stream.
    /// </summary>
    private bool IsNoticeOnly(string? reason) =>
        string.Equals(reason, "planendwarning", StringComparison.OrdinalIgnoreCase) ||
        (string.Equals(reason, "emailverification", StringComparison.OrdinalIgnoreCase) &&
         (Snapshot.State is SessionState.Streaming or SessionState.KeepAlive));

    /// <summary>
    /// A connection that was opened again during a stream asks for a PC once more,
    /// and the server can refuse that, even some seconds later. As long as the
    /// stream itself shows that the PC is on, this ends neither the stream nor
    /// keeping the PC on.
    /// </summary>
    private bool ConcernsReopenedSocketOnly(string? answer) =>
        answer?.ToLowerInvariant() switch
        {
            "serversfull" or "capacity" => true,
            "dual" or "wrongtoken" or "authinvalid" or "reset" => _socketUnproven,
            _ => false
        } &&
        (IsLiveVideoClient() || IsHeldByHiddenClient() || Volatile.Read(ref _connectInFlight) != 0);

    private async Task RetryRefusedSocketAsync(string answer)
    {
        Diagnostic?.Invoke(this, "reopened control socket refused: " + answer);
        if (answer is "wrongtoken" or "authinvalid")
        {
            // The next connection is made with a renewed sign-in.
            _accessTokenAt = DateTimeOffset.MinValue;
        }

        Volatile.Read(ref _socketRetryDecision)?.TrySetResult(false);
        await DropSocketQuietlyAsync();
        StartSocketRetry();
    }

    private async Task<StopResult> StopInternalAsync(string reason, bool error, CancellationToken ct)
    {
        CancellationTokenSource? startAttempt = null;
        Task<StopResult>? running = null;
        var done = new TaskCompletionSource<StopResult>(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (_gate)
        {
            if (IsUserInitiatedStop(reason))
            {
                _userStops++;
                startAttempt = _startAttempt;
            }

            if (_stopping)
            {
                running = _stopDone;
            }
            else
            {
                _stopDone = done.Task;
                _stopping = true;
            }
        }

        CancelHoldTimer();
        CancelSocketRetry();
        // Cancelling the start clears the flag in its finally, so read it first.
        var leaseWaitInProgress = _leaseWaitInProgress;
        CancelQuietly(startAttempt);

        // A connect still in flight must not launch a client, or publish
        // Streaming or an error, after the session has been torn down.
        CancelConnectAttempt();
        if (running is not null)
        {
            return await running.WaitAsync(ct);
        }

        StopResult result = default;
        try
        {
            result = await EndSessionAsync(reason, error, ct, leaseWaitInProgress);
            return result;
        }
        finally
        {
            _stopping = false;
            done.SetResult(result);
        }
    }

    private async Task<StopResult> EndSessionAsync(string reason, bool error, CancellationToken ct, bool leaseWaitInProgress)
    {
        // Only the device with the stream can stop it. Keep the offer open.
        if (reason == "stopped" && IsOpenOffer(Snapshot) && !_socket.IsConnected &&
            _client is not { HasExited: false })
        {
            return default;
        }

        var authGeneration = CaptureAuthGeneration();
        var wasActive = Snapshot.State is SessionState.Streaming or SessionState.Connecting or SessionState.KeepAlive;
        if (error && wasActive)
        {
            _lastSessionLossAt = _clock.UtcNow;
        }
        else if (!error && (reason == "stopped" || reason == "disconnected"))
        {
            _lastSessionLossAt = null;
        }

        StopKeepAliveHeartbeat();
        StopHoldPinAuthentication();
        var wasCapacityWait = _capacityCts is { IsCancellationRequested: false };
        var stateBeforeStop = Snapshot.State;
        var unansweredStop = !_socket.IsConnected && _client is not { HasExited: false };
        var leaseWaitCancelled = reason == "stopped" && leaseWaitInProgress &&
                                 stateBeforeStop == SessionState.Cooldown && unansweredStop;
        var cancelledBeforeStart = reason == "stopped" && unansweredStop &&
                                   (stateBeforeStop == SessionState.Idle ||
                                    leaseWaitCancelled ||
                                    (stateBeforeStop == SessionState.Starting && !_startConnectCalled));
        await StopCapacityWaitAsync();
        LastStopReason = reason;

        // Only a deliberate end of session forgets the VM. A vendor fault or a
        // lost socket leaves the record intact so a restart can try to adopt it.
        // The same when the server never heard of the stop: the PC then runs on until
        // the server misses the stream, so the next start must ask about it.
        if (_client is { HasExited: false })
        {
            await FinishBeforeClientStopAsync();
        }

        var told = false;
        if (_socket.IsConnected)
        {
            try
            {
                await _socket.EmitAsync("closestream", null, ct).WaitAsync(_options.StopMessageLimit, ct);
                told = true;
            }
            catch
            {
                // The socket may already be gone; stopping must still complete.
            }
        }

        if (IsUserInitiatedStop(reason) && !cancelledBeforeStart)
        {
            if (told)
            {
                _heldSessions.Clear();
            }
            else if (!wasCapacityWait)
            {
                Diagnostic?.Invoke(this, "stop did not reach the server; the PC may run on for a short while");
            }
        }

        try
        {
            await _socket.DisconnectAsync(ct).WaitAsync(_options.StopMessageLimit, ct);
        }
        catch
        {
            // Ignore disconnect failures during teardown.
        }

        if (_client is { HasExited: false })
        {
            try
            {
                _client.Kill();
            }
            catch
            {
                // Process may already be gone.
            }
        }

        DetachClientLogFeed();
        _client = null;

        // A cooldown exists to rate-limit deliberate user stops. When the
        // vendor tore the session down (VPS reset, vmissue, the VM simply
        // not running, the plan ending) the user did nothing and must be
        // able to start again immediately. Charging them 90 seconds here is
        // what turned a vendor-side death into a "Retry bounces to
        // Cooldown" loop.
        var userInitiated = IsUserInitiatedStop(reason) && !cancelledBeforeStart;
        if (!error && !wasCapacityWait && userInitiated && IsAuthGenerationCurrent(authGeneration))
        {
            _lastShutdown = _clock.UtcNow;
        }

        // A sign-out that came in between has the last word, also when somebody has signed in since.
        TrySetSnapshot(s => s.State != SessionState.LoggedOut && IsAuthGenerationCurrent(authGeneration), s => s with
        {
            State = error ? SessionState.Error
                : leaseWaitCancelled ? SessionState.Cooldown
                : (wasCapacityWait || !userInitiated ? SessionState.Idle : SessionState.Cooldown),
            Error = error ? reason : userInitiated && !told && !wasCapacityWait ? "stopNotSent" : null,
            KeepAliveEnabled = false,
            QueuePosition = null,
            LeavePrompt = false,
            HoldAtRisk = false,
            StartWaits = false
        });
        return new StopResult(told, cancelledBeforeStart || wasCapacityWait);
    }

    private void OnSocketEvent(object? sender, SocketEvent socketEvent)
    {
        if (_holdShutdown) return;
        Diagnostic?.Invoke(this, Describe(socketEvent));
        if (_leaseWaitInProgress)
        {
            // The old socket is being retired while we wait out the lease; its
            // reset/disconnect must not replace the cooldown with an error.
            Diagnostic?.Invoke(this, "socket event ignored during lease wait");
            return;
        }

        if (_stopping)
        {
            // It is about the session that is being ended.
            Diagnostic?.Invoke(this, "socket event ignored during a stop");
            return;
        }

        _ = HandleSocketEventAsync(socketEvent);
    }

    private static string Describe(SocketEvent socketEvent) => socketEvent switch
    {
        StatusEvent status => "socket status " + status.Status,
        NewConnectionEvent connection => $"socket new_connection clients={connection.Clients} server={connection.ServerConnected}",
        ControlEvent control => "socket control " + (control.Video ?? "?") + (control.TimeLeft is null ? "" : $" timeleft={control.TimeLeft}"),
        InactiveEvent inactive => "socket inactive " + inactive.Reason,
        StreamSettingsEvent settings => "socket stream " + settings.Settings,
        _ => "socket " + socketEvent.Name
    };

    private async Task HandleSocketEventAsync(SocketEvent socketEvent)
    {
        try
        {
            switch (socketEvent)
            {
                case StatusEvent status:
                    await HandleStatusAsync(status.Status);
                    break;
                case NewConnectionEvent newConnection:
                    if (IsReconnectSocketAttemptActive)
                    {
                        if (newConnection.Clients >= 2)
                        {
                            AcceptReconnectSocketAttempt();
                        }

                        break;
                    }

                    if (newConnection.Clients >= 2)
                    {
                        _socketUnproven = false;
                        Volatile.Read(ref _socketRetryDecision)?.TrySetResult(true);
                        await HandleVmReadyAsync();
                    }

                    break;
                case ControlEvent control:
                    if (control.TimeLeft.HasValue)
                    {
                        var previous = Snapshot.TimeLeftMinutes;
                        SetSnapshot(s => s with { TimeLeftMinutes = control.TimeLeft.Value });
                        var warning = TimeLeftWarnings.Next(previous, control.TimeLeft.Value);
                        if (warning.HasValue)
                        {
                            TimeLeftWarning?.Invoke(this, warning.Value);
                        }

                        if (control.TimeLeft.Value <= 0)
                        {
                            await StopInternalAsync("plan ended", error: false, CancellationToken.None);
                        }
                    }

                    break;
                case InactiveEvent inactive:
                    if (IsReconnectSocketAttemptActive)
                    {
                        Diagnostic?.Invoke(this, "reconnect control socket inactive: " + inactive.Reason);
                        RejectReconnectSocketAttempt();
                        await DropSocketQuietlyAsync();
                    }
                    else if (ConcernsReopenedSocketOnly(inactive.Reason))
                    {
                        await RetryRefusedSocketAsync(inactive.Reason!.ToLowerInvariant());
                    }
                    else if (string.Equals(inactive.Reason, "serversfull", StringComparison.OrdinalIgnoreCase) &&
                        _options.AutoQueueOnCapacity && IsBootEligible(Snapshot))
                    {
                        // Remember the answer so the queue loop can stop holding
                        // the probe open and move to the next delay immediately.
                        SetSnapshot(s => s with { QueueLastResult = "all hosts busy" });
                        await BeginCapacityWaitAsync();
                    }
                    else if (_capacityCts is { IsCancellationRequested: false })
                    {
                        await HandleQueueAnswerAsync(inactive.Reason);
                    }
                    else if (string.Equals(inactive.Reason, "dual", StringComparison.OrdinalIgnoreCase) &&
                             ((Snapshot.State is SessionState.Starting or SessionState.Booting) ||
                              Volatile.Read(ref _dualRejoinInProgress) != 0))
                    {
                        if (Interlocked.CompareExchange(ref _dualRejoinInProgress, 1, 0) == 0)
                        {
                            await ResolveDualRejoinAsync();
                        }
                        else
                        {
                            Diagnostic?.Invoke(this, "duplicate inactive dual ignored while resolving");
                            await DropSocketQuietlyAsync();
                        }
                    }
                    else if (IsNoticeOnly(inactive.Reason))
                    {
                        Diagnostic?.Invoke(this, "vendor notice, session kept: " + inactive.Reason);
                    }
                    else
                    {
                        await StopInternalAsync($"inactive: {inactive.Reason}", error: true, CancellationToken.None);
                    }

                    break;
                case ResetEvent:
                    if (IsReconnectSocketAttemptActive)
                    {
                        Diagnostic?.Invoke(this, "reset during reconnect control socket attempt ignored");
                        RejectReconnectSocketAttempt();
                        await DropSocketQuietlyAsync();
                    }
                    else if (ConcernsReopenedSocketOnly("reset"))
                    {
                        await RetryRefusedSocketAsync("reset");
                    }
                    else if (Volatile.Read(ref _connectInFlight) != 0)
                    {
                        // Replacing a held client deliberately stops its stream.
                        // The vendor acknowledges that with a reset, which must
                        // not race the replacement launch and force Cooldown.
                        // The connect's own status poll owns the outcome.
                        Diagnostic?.Invoke(this, "reset ignored during connect");
                    }
                    else if (_capacityCts is { IsCancellationRequested: false })
                    {
                        Diagnostic?.Invoke(this, "capacity probe reset; retrying");
                        await KeepWaitingInLineAsync();
                    }
                    else
                    {
                        await StopInternalAsync("reset", error: false, CancellationToken.None);
                    }

                    break;
            }
        }
        catch (Exception ex)
        {
            SetError(ex.Message);
        }
    }

    private async Task ResolveDualRejoinAsync()
    {
        try
        {
            await DropSocketQuietlyAsync();
            var vmIp = await TryResolveDualVmAddressAsync(CancellationToken.None);
            if (!string.IsNullOrWhiteSpace(vmIp))
            {
                if (!PublishReconnectOffer(
                        vmIp,
                        _settings,
                        s => (s.State is SessionState.Starting or SessionState.Booting) ||
                             (s.State == SessionState.Ready && !s.ReconnectOffered),
                        diagnostic: "inactive dual; reconnect offered"))
                {
                    Diagnostic?.Invoke(this, "dual reconnect offer ignored; state changed");
                }

                return;
            }

            if (Snapshot.State is SessionState.Starting or SessionState.Booting)
            {
                await StopInternalAsync("inactive: dual", error: true, CancellationToken.None);
            }
            else
            {
                Diagnostic?.Invoke(this, "dual reconnect lookup ignored; state changed");
            }
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "dual rejoin failed: " + ex.Message);
            if (Snapshot.State is SessionState.Starting or SessionState.Booting)
            {
                await StopInternalAsync("inactive: dual", error: true, CancellationToken.None);
            }
        }
        finally
        {
            Interlocked.Exchange(ref _dualRejoinInProgress, 0);
        }
    }

    private async Task<string?> TryResolveDualVmAddressAsync(CancellationToken ct)
    {
        try
        {
            var apiVmIp = await _api.GetVmIpAsync(_accessToken!, ct);
            if (string.IsNullOrWhiteSpace(apiVmIp))
            {
                return null;
            }

            var resolved = await _addressResolver.ResolveAsync(apiVmIp, ct);
            resolved = resolved?.Trim();
            return IsValidVmAddress(resolved) ? resolved : null;
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception ex)
        {
            Diagnostic?.Invoke(this, "dual rejoin VM lookup failed: " + ex.Message);
            return null;
        }
    }

    /// <summary>
    /// The VM is booted (server `done`) or a client attached. Resolve its IP and
    /// expose the ready gate. Idempotent so `done` followed by
    /// `new_connection clients=2` does not repeat the work.
    /// </summary>
    private static bool IsBootEligible(SessionSnapshot snapshot) =>
        snapshot.State is SessionState.Starting or SessionState.Booting;

    private bool TryBeginVmReady(out int readyEpoch)
    {
        lock (_gate)
        {
            readyEpoch = _readyEpoch;
            if (!IsBootEligible(_snapshot))
            {
                return false;
            }

            return Interlocked.CompareExchange(ref _readyHandled, 1, 0) == 0;
        }
    }

    private bool IsVmReadyEligible(SessionSnapshot snapshot, int readyEpoch) =>
        readyEpoch == _readyEpoch &&
        Volatile.Read(ref _readyHandled) != 0 &&
        IsBootEligible(snapshot);

    private bool IsReadyEpochCurrent(int readyEpoch)
    {
        lock (_gate)
        {
            return readyEpoch == _readyEpoch && Volatile.Read(ref _readyHandled) != 0;
        }
    }

    private bool TryGetVmIpForReadyEpoch(int readyEpoch, out string? vmIp)
    {
        lock (_gate)
        {
            if (readyEpoch != _readyEpoch || Volatile.Read(ref _readyHandled) == 0)
            {
                vmIp = null;
                return false;
            }

            vmIp = _snapshot.VmIp;
            return true;
        }
    }

    private async Task HandleVmReadyAsync()
    {
        if (!TryBeginVmReady(out var readyEpoch))
        {
            return;
        }

        try
        {
            EnsureLoggedIn();
            // The wait is over: clear the queue progress along with the position
            // so the UI cannot keep showing a stale attempt countdown.
            if (!TrySetSnapshot(
                    s => !_stopping && IsVmReadyEligible(s, readyEpoch),
                    s => s with
                    {
                        QueuePosition = null,
                        QueueAttempt = null,
                        QueueNextAttemptAt = null,
                        QueueLastResult = null,
                        Error = null
                    },
                    EndCapacityWaitOnAllocation))
            {
                return;
            }

            var committed = _keepAliveRequested
                ? await EnableKeepAliveInternalAsync(s => IsVmReadyEligible(s, readyEpoch))
                : TrySetSnapshot(
                    s => IsVmReadyEligible(s, readyEpoch),
                    s => s with { State = SessionState.Ready, Error = null });

            if (!committed)
            {
                return;
            }

            // Remember this VM so a restarted launcher can adopt it rather than
            // asking the vendor for a second session.
            if (TryGetVmIpForReadyEpoch(readyEpoch, out var liveVm) &&
                liveVm is { Length: > 0 })
            {
                _heldSessions.Save(new HeldSessionRecord(
                    liveVm,
                    _clock.UtcNow,
                    OnSince: Snapshot.OnSince ?? _clock.UtcNow));
            }
        }
        catch (Exception ex)
        {
            if (TrySetSnapshot(
                    s => IsVmReadyEligible(s, readyEpoch),
                    s => s with
                    {
                        State = SessionState.Error,
                        Error = ex.Message,
                        KeepAliveEnabled = false,
                        LeavePrompt = false,
                        HoldAtRisk = false
                    }))
            {
                StopKeepAliveHeartbeat();
            }

            return;
        }

        /* The VM is ready even if /vm/getVmIp is still catching up. Resolve the
           IP in the background; ConnectAsync fetches it again if needed. */
        if (IsReadyEpochCurrent(readyEpoch))
        {
            _ = ResolveVmIpAsync(readyEpoch);
        }
    }

    private async Task<string> GetVmIpWithRetryAsync(CancellationToken ct)
    {
        Exception? lastError = null;
        for (var attempt = 0; attempt < _options.VmIpMaxAttempts; attempt++)
        {
            try
            {
                // Also without an address from the service: the private network may know the VM.
                var vmIp = await _addressResolver.ResolveAsync(await _api.GetVmIpAsync(_accessToken!, ct), ct);
                if (!string.IsNullOrWhiteSpace(vmIp))
                {
                    return vmIp.Trim();
                }
            }
            catch (Exception ex) when (!IsSignInRefused(ex))
            {
                // The VM config/IP can lag behind status=done by a few seconds.
                lastError = ex;
                Diagnostic?.Invoke(this, "vm ip not ready; retrying: " + ex.Message);
            }

            if (attempt + 1 < _options.VmIpMaxAttempts)
            {
                await _clock.DelayAsync(_options.VmIpRetryInterval, ct);
            }
        }

        throw new InvalidOperationException("Virtual machine IP is not available yet.", lastError);
    }

    private static bool HasPc(SessionSnapshot s) => s.State is
        SessionState.Ready or SessionState.Connecting or SessionState.Streaming or SessionState.KeepAlive;

    private async Task ResolveVmIpAsync(int readyEpoch)
    {
        try
        {
            for (var attempt = 0; attempt < _options.VmIpMaxAttempts; attempt++)
            {
                if (!IsReadyEpochCurrent(readyEpoch) || !HasPc(Snapshot))
                {
                    return;
                }

                try
                {
                    var vmIp = await _api.GetVmIpAsync(_accessToken!, CancellationToken.None);
                    if (!string.IsNullOrWhiteSpace(vmIp))
                    {
                        TrySetSnapshot(
                            s => readyEpoch == _readyEpoch && Volatile.Read(ref _readyHandled) != 0 && HasPc(s),
                            s => s with { VmIp = vmIp });
                        return;
                    }
                }
                catch
                {
                    // A missing IP is not a boot failure; connect retries it.
                }

                if (attempt + 1 < _options.VmIpMaxAttempts)
                {
                    await _clock.DelayAsync(_options.VmIpRetryInterval, CancellationToken.None);
                }
            }
        }
        catch
        {
            // Background enrichment must never take the controller down.
        }
    }

    private async Task HandleStatusAsync(string? value)
    {
        if (string.IsNullOrWhiteSpace(value))
        {
            return;
        }

        var status = value.Trim();
        if (status.StartsWith("waiting", StringComparison.OrdinalIgnoreCase))
        {
            var parts = status.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            int? position = parts.Length >= 2 && int.TryParse(parts[1], NumberStyles.Integer, CultureInfo.InvariantCulture, out var parsed)
                ? parsed
                : null;
            TrySetSnapshot(
                IsBootEligible,
                s => s with { State = SessionState.Booting, QueuePosition = position, Error = null });
            return;
        }

        if (status.Equals("starting", StringComparison.OrdinalIgnoreCase))
        {
            var first = false;
            if (TrySetSnapshot(
                    s =>
                    {
                        first = s.State != SessionState.Booting || s.QueuePosition is not null;
                        return !_stopping && IsBootEligible(s);
                    },
                    s => s with { State = SessionState.Booting, QueuePosition = null, Error = null },
                    EndCapacityWaitOnAllocation))
            {
                var existing = _heldSessions.Load();
                if (first || existing is null || existing is { Starting: true })
                {
                    // A new allocation gets its own clock; repeated notices keep it.
                    var startedAt = first || existing is null ? _clock.UtcNow : existing.StartedAt;
                    // A VM is on its way now, also when the app is closed before it is ready.
                    _heldSessions.Save(new HeldSessionRecord(
                        existing?.VmIp ?? string.Empty,
                        startedAt,
                        Starting: true,
                        OnSince: Snapshot.OnSince ?? _clock.UtcNow));
                }
            }

            return;
        }

        if (status.Equals("done", StringComparison.OrdinalIgnoreCase))
        {
            await HandleVmReadyAsync();
        }
    }

    private void OnSocketDisconnected(object? sender, string reason)
    {
        if (_stopping)
        {
            return;
        }

        if (IsReconnectSocketAttemptActive)
        {
            Diagnostic?.Invoke(this, "socket disconnect during reconnect attempt: " + reason);
            RejectReconnectSocketAttempt();
            return;
        }

        if (Volatile.Read(ref _socketRetryAttemptActive) != 0)
        {
            Diagnostic?.Invoke(this, "socket disconnect during control socket retry: " + reason);
            Volatile.Read(ref _socketRetryDecision)?.TrySetResult(false);
            return;
        }

        if (Volatile.Read(ref _quietSocketDrop) != 0)
        {
            Diagnostic?.Invoke(this, "quiet socket drop disconnected: " + reason);
            return;
        }

        if (Volatile.Read(ref _dualRejoinInProgress) != 0)
        {
            Diagnostic?.Invoke(this, "socket disconnect ignored while resolving dual: " + reason);
            return;
        }

        if (_leaseWaitInProgress)
        {
            Diagnostic?.Invoke(this, "socket disconnect ignored during lease wait: " + reason);
            return;
        }

        // The capacity loop disconnects its probe socket intentionally.
        if (_capacityCts is { IsCancellationRequested: false })
        {
            return;
        }

        if (IsLiveVideoClient() || IsHeldByHiddenClient() || IsRunningAdoptedClient())
        {
            Diagnostic?.Invoke(this, "control socket disconnected while streaming; keeping video: " + reason);
            StartSocketRetry();
            return;
        }

        _ = StopInternalAsync($"socket disconnected: {reason}", error: true, CancellationToken.None);
    }

    private void SetError(string message)
    {
        StopKeepAliveHeartbeat();
        TrySetSnapshot(s => s.State != SessionState.LoggedOut, s => s with
        {
            State = SessionState.Error,
            Error = message,
            KeepAliveEnabled = false,
            LeavePrompt = false,
            HoldAtRisk = false
        });
    }

    private void SetSnapshot(Func<SessionSnapshot, SessionSnapshot> mutate)
    {
        SessionSnapshot snapshot;
        SessionSnapshot previous;
        CancellationTokenSource? holdTimerToCancel;
        lock (_gate)
        {
            previous = _snapshot;
            var next = StampOnSince(mutate(_snapshot));
            _snapshot = Settle(previous, next) with { UpdatedAt = _clock.UtcNow };
            snapshot = _snapshot;
            holdTimerToCancel = OnSnapshotUpdatedLocked(previous, snapshot);
        }

        CancelQuietly(holdTimerToCancel);
        OnQualitySnapshotChanged(previous, snapshot);
        SnapshotChanged?.Invoke(this, snapshot);
    }

    /// <summary>Remembers when the PC started, and forgets it once the PC is off.</summary>
    private SessionSnapshot StampOnSince(SessionSnapshot next)
    {
        var live = next.State is SessionState.Booting or SessionState.Ready or SessionState.Connecting or
            SessionState.Streaming or SessionState.KeepAlive;
        if (!live)
        {
            return next.OnSince is null ? next : next with { OnSince = null };
        }

        var waiting = next.State == SessionState.Booting && (next.QueuePosition == -1 || next.QueuePosition > 0);
        var reconnectOnly = next.State == SessionState.Ready && next.ReconnectOffered;
        if (next.OnSince is null && !waiting && !reconnectOnly)
        {
            return next with { OnSince = _clock.UtcNow };
        }

        return next;
    }

    /// <summary>Drops the parts of a snapshot that do not belong to its state.</summary>
    private SessionSnapshot Settle(SessionSnapshot previous, SessionSnapshot next)
    {
        if (next.State != SessionState.Ready)
        {
            next = next with { ReconnectOffered = false };
        }

        if (next.State != SessionState.Cooldown || !_leaseWaitInProgress)
        {
            next = next with { StartWaits = false };
        }

        if (next.State != SessionState.KeepAlive || !_holdProfileActive)
        {
            next = next with { HoldIsSmall = false };
        }

        next = next with
        {
            HoldHasNoStream = next.State == SessionState.KeepAlive && !_holdProfileActive &&
                _client is not { HasExited: false }
        };

        if (next.State != SessionState.Streaming)
        {
            next = next with { MiniStream = false };
        }

        // The reason describes the stream that just ended. It stays while the
        // PC is held, and goes with the next connect or when the session ends.
        var newStream = next.State != previous.State &&
            (next.State == SessionState.Connecting ||
             (next.State == SessionState.Streaming && previous.State == SessionState.KeepAlive));
        if (next.StreamFailure is not null &&
            (newStream || next.State is not (SessionState.Connecting or SessionState.Streaming or SessionState.KeepAlive)))
        {
            next = next with { StreamFailure = null };
        }

        return next;
    }

    /// <summary>Apply a state change only when the predicate still holds, so a
    /// client-exit park cannot overwrite a concurrent stop.</summary>
    private bool TrySetSnapshot(
        Func<SessionSnapshot, bool> predicate,
        Func<SessionSnapshot, SessionSnapshot> mutate,
        Action? onAcceptedBeforePublish = null)
    {
        SessionSnapshot snapshot;
        SessionSnapshot previous;
        CancellationTokenSource? holdTimerToCancel;
        lock (_gate)
        {
            if (!predicate(_snapshot))
            {
                return false;
            }

            onAcceptedBeforePublish?.Invoke();
            previous = _snapshot;
            var next = StampOnSince(mutate(_snapshot));
            _snapshot = Settle(previous, next) with { UpdatedAt = _clock.UtcNow };
            snapshot = _snapshot;
            holdTimerToCancel = OnSnapshotUpdatedLocked(previous, snapshot);
        }

        CancelQuietly(holdTimerToCancel);
        OnQualitySnapshotChanged(previous, snapshot);
        SnapshotChanged?.Invoke(this, snapshot);
        return true;
    }

    private SocketConnectionOptions BuildSocketOptions(StreamSettings settings) => new()
    {
        Token = _accessToken!,
        Resolution = StreamSettingsFormatter.ResolutionString(settings),
        Bitrate = settings.BitrateKbps.ToString(CultureInfo.InvariantCulture),
        Fps = settings.Fps.ToString(CultureInfo.InvariantCulture),
        Aspect = StreamSettingsFormatter.AspectCode(settings.Aspect)
    };

    /// <summary>
    /// Pushes display settings to the VM. Two events, in this order, exactly as
    /// the official Windows client does it.
    ///
    /// `setstream` carries the resolution/bitrate/fps/aspect string and is what
    /// reconfigures the host's video pipeline. `aspect-ratio-update` carries
    /// `{ aspectRatio, token }` and is what the vendor's launcher emits on its
    /// own alongside it — their binary shows both strings side by side, and the
    /// Mac client sends both for the same reason: setstream alone can leave the
    /// VM's virtual display on its previous mode. We sent only `setstream`,
    /// which is the difference between "settings applied automatically" and
    /// "the user has to pick 1080p120 in the VM by hand".
    /// </summary>
    private async Task EmitStreamSettingsAsync(StreamSettings settings, CancellationToken ct)
    {
        await _socket.EmitAsync("setstream", StreamSettingsFormatter.ToStreamString(settings), ct);
        await _socket.EmitAsync(
            "aspect-ratio-update",
            new { aspectRatio = StreamSettingsFormatter.AspectCode(settings.Aspect), token = _accessToken },
            ct);
    }

    private void EnsureLoggedIn()
    {
        if (string.IsNullOrWhiteSpace(_accessToken))
        {
            throw new InvalidOperationException("Log in before starting a session.");
        }
    }
}
