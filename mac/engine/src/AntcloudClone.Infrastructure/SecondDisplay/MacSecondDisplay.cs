using System.Globalization;
using System.Security.Cryptography;
using System.Text.Json;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Infrastructure.Client;

namespace AntcloudClone.Infrastructure.SecondDisplay;

/// <summary>
/// The second display on the Mac. The bundled stream client is run directly as
/// our own process, always with <c>--second-display</c>, so the main stream
/// never sees it. One operation runs at a time; a stop can cancel a start or
/// a pairing and then clean up.
/// </summary>
public sealed class MacSecondDisplay : ISecondDisplay, IDisposable
{
    public const string ServerInfoUrl = "http://127.0.0.1:48989/serverinfo";

    private static readonly TimeSpan ServerCheckTimeout = TimeSpan.FromSeconds(4);
    private static readonly TimeSpan ListTimeout = TimeSpan.FromSeconds(10);
    private static readonly TimeSpan RunningAfter = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan PairTimeout = TimeSpan.FromMinutes(3);
    private static readonly TimeSpan TerminateWait = TimeSpan.FromSeconds(3);
    private static readonly TimeSpan QuitTimeout = TimeSpan.FromSeconds(10);

    private const string NeedsPairingSentence = "Pair the second display with your PC first, then try again.";
    private const string WrongPinSentence = "That PIN didn't match. Check the PIN on your PC and try again.";
    private const string NoServerSentence = "The second display isn't set up on your PC yet.";
    private const string NoPictureSentence =
        "The second display closed right away. The display driver on your PC may need an update.";
    private const string QuitNotConfirmedSentence =
        "Your PC didn't confirm it removed the extra screen.";
    private const string WindowClosedSentence = "The second display window closed.";
    private const string AnotherAppSentence = "Another app is using the display on your PC.";

    private readonly ISecondDisplayProcessRunner _runner;
    private readonly IClock _clock;
    private readonly HttpClient _http;
    private readonly bool _ownsHttp;
    private readonly Func<SessionState>? _sessionState;
    private readonly Func<bool>? _linkConnected;
    private readonly Action<string, string>? _log;
    private readonly SecondDisplayOptions _options;
    private readonly object _gate = new();
    private readonly CancellationTokenSource _lifetime = new();

    private SecondDisplayStatus _status = SecondDisplayStatus.Idle;
    private ISecondDisplayStreamProcess? _client;
    private bool _apolloStarted;
    private OperationKind _operation;
    private CancellationTokenSource? _operationCts;
    private Task? _operationDone;
    private Task<SecondDisplayStatus>? _stopTask;
    private bool _stopRequested;
    private bool _disposed;

    private enum OperationKind
    {
        None,
        Start,
        Pair
    }

    public MacSecondDisplay(
        string clientPath,
        ISecondDisplayProcessRunner? runner = null,
        IClock? clock = null,
        HttpClient? http = null,
        Func<SessionState>? sessionState = null,
        Func<bool>? linkConnected = null,
        Action<string, string>? log = null,
        SecondDisplayOptions? options = null)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(clientPath);
        _runner = runner ?? new SystemSecondDisplayRunner(clientPath);
        _clock = clock ?? new SystemClock();
        _ownsHttp = http is null;
        _http = http ?? new HttpClient(new SocketsHttpHandler { AllowAutoRedirect = false, UseProxy = false })
        {
            Timeout = Timeout.InfiniteTimeSpan
        };
        _sessionState = sessionState;
        _linkConnected = linkConnected;
        _log = log;
        _options = options ?? new SecondDisplayOptions();
    }

    public event EventHandler<SecondDisplayStatus>? Changed;

    public SecondDisplayStatus Status
    {
        get
        {
            lock (_gate)
            {
                return _status;
            }
        }
    }

    public Task<SecondDisplayStatus> StartAsync(StreamSettings settings, CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(settings);
        return RunOperationAsync(OperationKind.Start, settings, ct);
    }

    public Task<SecondDisplayStatus> PairAsync(StreamSettings settings, CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(settings);
        return RunOperationAsync(OperationKind.Pair, settings, ct);
    }

    public Task<SecondDisplayStatus> StopAsync(CancellationToken ct = default) => RequestStopAsync(null);

    public void OnSessionState(SessionState state)
    {
        if (state == SessionState.Streaming)
        {
            return;
        }

        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }

            var active = _operation != OperationKind.None || _client is not null || _apolloStarted ||
                         _status.State is not ("idle" or "notReady" or "needsPairing");
            if (!active)
            {
                return;
            }
        }

        _ = RequestStopAsync(null);
    }

    public void OnAppQuit()
    {
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }
        }

        _ = RequestStopAsync(null);
    }

    /// <summary>Ends leftover second-display processes from an earlier run (never the main stream).</summary>
    public int CleanupLeftovers()
    {
        try
        {
            var ended = 0;
            foreach (var leftover in _runner.FindLeftovers())
            {
                _runner.Kill(leftover);
                ended++;
            }

            if (ended > 0)
            {
                _log?.Invoke("info", "ended " + ended + " leftover second display process" + (ended == 1 ? "" : "es"));
            }

            return ended;
        }
        catch
        {
            return 0;
        }
    }

    /// <summary>Stops cleanly, but waits no longer than <paramref name="maxWait"/> before killing our client.</summary>
    public void Shutdown(TimeSpan maxWait)
    {
        Task<SecondDisplayStatus> stopping;
        try
        {
            stopping = StopAsync();
        }
        catch
        {
            stopping = Task.FromResult(Status);
        }

        if (maxWait > TimeSpan.Zero)
        {
            var winner = Task.WhenAny(stopping, Task.Delay(maxWait)).GetAwaiter().GetResult();
            if (ReferenceEquals(winner, stopping))
            {
                try { stopping.GetAwaiter().GetResult(); } catch { }
                return;
            }
        }

        KillLocalClientNow();
    }

    public void Dispose()
    {
        lock (_gate)
        {
            _disposed = true;
        }

        try { _lifetime.Cancel(); } catch { }
        CancellationTokenSource? operation;
        lock (_gate)
        {
            operation = _operationCts;
        }

        try { operation?.Cancel(); } catch { }
        KillLocalClientNow();
        _lifetime.Dispose();
        if (_ownsHttp)
        {
            _http.Dispose();
        }
    }

    private async Task<SecondDisplayStatus> RunOperationAsync(
        OperationKind kind, StreamSettings settings, CancellationToken ct)
    {
        CancellationTokenSource cts;
        TaskCompletionSource done;
        lock (_gate)
        {
            if (_disposed || _operation != OperationKind.None || _stopTask is { IsCompleted: false })
            {
                return _status;
            }

            // Pairing starts the display too: a running one must not be left behind.
            if (_client is not null)
            {
                return _status;
            }

            _operation = kind;
            cts = CancellationTokenSource.CreateLinkedTokenSource(ct, _lifetime.Token);
            _operationCts = cts;
            done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            _operationDone = done.Task;
        }

        SecondDisplayStatus result;
        try
        {
            result = kind == OperationKind.Pair
                ? await PairCoreAsync(settings, cts.Token).ConfigureAwait(false)
                : await StartCoreAsync(settings, cts.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            bool stopOwned;
            lock (_gate)
            {
                stopOwned = _stopRequested || _stopTask is { IsCompleted: false };
            }

            if (stopOwned)
            {
                return Status;
            }

            result = await AbandonCanceledAsync().ConfigureAwait(false);
        }
        catch (Exception)
        {
            result = SetStatus(MakeStatus("notReady", error: "The second display couldn't start. Try again."));
        }
        finally
        {
            lock (_gate)
            {
                _operation = OperationKind.None;
                _operationCts = null;
                _operationDone = null;
            }

            done.TrySetResult();
            cts.Dispose();
        }

        return result;
    }

    private async Task<SecondDisplayStatus> AbandonCanceledAsync()
    {
        ISecondDisplayStreamProcess? client;
        bool hadStream;
        lock (_gate)
        {
            client = _client;
            hadStream = _apolloStarted;
            _client = null;
            _apolloStarted = false;
        }

        if (client is not null)
        {
            try { client.Terminate(); } catch { }
            try { if (!SafeHasExited(client)) client.Kill(); } catch { }
        }

        // Shutdown waits on this operation before it closes the link.
        var quitOk = !hadStream || client?.AnotherAppRunning == true ||
            await QuitAsync(CancellationToken.None).ConfigureAwait(false);
        return SetStatus(MakeStatus("idle", error: quitOk ? null : QuitNotConfirmedSentence));
    }

    private async Task<SecondDisplayStatus> StartCoreAsync(StreamSettings settings, CancellationToken token)
    {
        SetStatus(MakeStatus("starting"));
        var failure = await PrecheckAsync(token).ConfigureAwait(false);
        if (failure is not null)
        {
            return SetStatus(failure);
        }

        token.ThrowIfCancellationRequested();
        var (listFailure, ok) = await RunListAsync(token).ConfigureAwait(false);
        if (!ok)
        {
            return SetStatus(listFailure!);
        }

        token.ThrowIfCancellationRequested();
        var arguments = SecondDisplayCommandLine.Stream(settings, _options.AppName);
        ISecondDisplayStreamProcess client;
        try
        {
            client = await _runner.StartStreamAsync(arguments, token).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception)
        {
            return SetStatus(MakeStatus("notReady", reason: "noPicture",
                error: "The second display couldn't start. Try again."));
        }

        bool abort;
        lock (_gate)
        {
            _client = client;
            _apolloStarted = true;
            abort = _disposed || _stopRequested || token.IsCancellationRequested || _stopTask is { IsCompleted: false };
        }

        if (abort)
        {
            // Leave the client for the stop or the cancelled operation to clean up.
            throw new OperationCanceledException(token);
        }

        SetStatus(MakeStatus("starting", pid: client.Pid, address: SecondDisplayCommandLine.Host));
        var exitTask = WaitForExitQuietlyAsync(client);
        using var waitCts = CancellationTokenSource.CreateLinkedTokenSource(token);
        var delayTask = _clock.DelayAsync(RunningAfter, waitCts.Token);
        var winner = await Task.WhenAny(exitTask, delayTask).ConfigureAwait(false);
        if (token.IsCancellationRequested)
        {
            waitCts.Cancel();
            try { await delayTask.ConfigureAwait(false); } catch { }
            throw new OperationCanceledException(token);
        }

        if (winner == exitTask || SafeHasExited(client))
        {
            waitCts.Cancel();
            try { await delayTask.ConfigureAwait(false); } catch { }
            await exitTask.ConfigureAwait(false); // Includes the last line from the client.
            return await EarlyExitAsync(client, token).ConfigureAwait(false);
        }

        SetStatus(MakeStatus("running", running: true, pid: client.Pid, address: SecondDisplayCommandLine.Host));
        _ = MonitorAsync(client, exitTask);
        return Status;
    }

    private async Task<SecondDisplayStatus> PairCoreAsync(StreamSettings settings, CancellationToken token)
    {
        var failure = await PrecheckAsync(token).ConfigureAwait(false);
        if (failure is not null)
        {
            return SetStatus(failure);
        }

        token.ThrowIfCancellationRequested();
        var pin = RandomNumberGenerator.GetInt32(0, 10_000).ToString("D4", CultureInfo.InvariantCulture);
        SetStatus(MakeStatus("pairing", pin: pin));
        var (timedOut, result) = await RunCommandAsync(
            SecondDisplayCommandLine.Pair(pin), PairTimeout, token).ConfigureAwait(false);
        if (token.IsCancellationRequested)
        {
            throw new OperationCanceledException(token);
        }

        if (timedOut)
        {
            _log?.Invoke("info", "pairing timed out");
            return SetStatus(MakeStatus("needsPairing",
                error: "Pairing took too long. Check the PIN page on your PC and try again."));
        }

        var (ok, reason) = ParseResult(result);
        if (!ok)
        {
            _log?.Invoke("info", "pairing failed: " + (reason ?? "other"));
            return SetStatus(reason switch
            {
                "wrongPin" => MakeStatus("needsPairing", error: WrongPinSentence),
                "notPaired" => MakeStatus("needsPairing", error: NeedsPairingSentence),
                _ => MakeStatus("needsPairing",
                    error: "Pairing didn't work. Check that your PC shows the PIN page and try again.")
            });
        }

        return await StartCoreAsync(settings, token).ConfigureAwait(false);
    }

    private async Task<SecondDisplayStatus?> PrecheckAsync(CancellationToken token)
    {
        var state = _sessionState?.Invoke() ?? SessionState.Idle;
        if (state != SessionState.Streaming)
        {
            return MakeStatus("notReady", reason: "pcOff",
                error: "Your PC isn't running. Start your stream first.");
        }

        if (_linkConnected is { } connected && !connected())
        {
            return MakeStatus("notReady", reason: "linkOff",
                error: "The link to your PC isn't connected yet. Give it a moment and try again.");
        }

        if (!await IsServerUpAsync(token).ConfigureAwait(false))
        {
            if (token.IsCancellationRequested)
            {
                throw new OperationCanceledException(token);
            }

            return MakeStatus("notReady", reason: "noServer", error: NoServerSentence);
        }

        return null;
    }

    private async Task<(SecondDisplayStatus? Failure, bool Ok)> RunListAsync(CancellationToken token)
    {
        var (timedOut, result) = await RunCommandAsync(
            SecondDisplayCommandLine.List(), ListTimeout, token).ConfigureAwait(false);
        if (token.IsCancellationRequested)
        {
            throw new OperationCanceledException(token);
        }

        if (timedOut)
        {
            return (MakeStatus("notReady", reason: "noServer",
                error: "The second display isn't answering on your PC. Try again in a moment."), false);
        }

        var (ok, reason) = ParseResult(result);
        if (ok)
        {
            return (null, true);
        }

        return (reason switch
        {
            "notPaired" => MakeStatus("needsPairing", error: NeedsPairingSentence),
            "wrongPin" => MakeStatus("needsPairing", error: WrongPinSentence),
            "noHost" => MakeStatus("notReady", reason: "noServer", error: NoServerSentence),
            _ => MakeStatus("notReady", reason: "noServer",
                error: "The second display didn't answer. Try again in a moment.")
        }, false);
    }

    private async Task<SecondDisplayStatus> EarlyExitAsync(
        ISecondDisplayStreamProcess client, CancellationToken token)
    {
        bool hadStream;
        lock (_gate)
        {
            if (ReferenceEquals(_client, client))
            {
                _client = null;
            }

            hadStream = _apolloStarted;
        }

        var quitOk = true;
        if (hadStream && !client.AnotherAppRunning)
        {
            try
            {
                quitOk = await QuitAsync(token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                lock (_gate)
                {
                    _apolloStarted = true;
                }

                throw;
            }
        }

        lock (_gate)
        {
            _apolloStarted = false;
        }

        if (token.IsCancellationRequested)
        {
            throw new OperationCanceledException(token);
        }

        var error = quitOk ? NoPictureSentence : NoPictureSentence + " " + QuitNotConfirmedSentence;
        if (client.AnotherAppRunning) error = AnotherAppSentence;
        return SetStatus(MakeStatus("notReady", reason: "noPicture", error: error));
    }

    private async Task MonitorAsync(ISecondDisplayStreamProcess client, Task exitTask)
    {
        await exitTask.ConfigureAwait(false);
        lock (_gate)
        {
            if (_disposed || _stopRequested || _stopTask is { IsCompleted: false } ||
                !ReferenceEquals(_client, client))
            {
                return;
            }
        }

        await RequestStopAsync(WindowClosedSentence).ConfigureAwait(false);
    }

    private Task<SecondDisplayStatus> RequestStopAsync(string? closedMessage)
    {
        CancellationTokenSource? operation;
        Task<SecondDisplayStatus> pending;
        lock (_gate)
        {
            if (_stopTask is { IsCompleted: false })
            {
                return _stopTask;
            }

            _stopRequested = true;
            operation = _operationCts;
            var tcs = new TaskCompletionSource<SecondDisplayStatus>(
                TaskCreationOptions.RunContinuationsAsynchronously);
            _stopTask = tcs.Task;
            pending = tcs.Task;
            _ = Task.Run(async () =>
            {
                try
                {
                    tcs.TrySetResult(await StopCoreAsync(closedMessage).ConfigureAwait(false));
                }
                catch
                {
                    tcs.TrySetResult(Status);
                }
            });
        }

        if (operation is not null)
        {
            try { operation.Cancel(); } catch { }
        }

        return pending;
    }

    private async Task<SecondDisplayStatus> StopCoreAsync(string? closedMessage)
    {
        CancellationTokenSource? operation;
        Task? operationDone;
        bool changed;
        lock (_gate)
        {
            _stopRequested = true;
            operation = _operationCts;
            operationDone = _operationDone;
            var active = _operation != OperationKind.None || _client is not null || _apolloStarted ||
                         _status.State is not ("idle" or "notReady" or "needsPairing");
            if (active && _status.State != "stopping")
            {
                var pid = _client?.Pid;
                changed = SetStatusLocked(MakeStatus("stopping", pid: pid,
                    address: pid is null ? null : SecondDisplayCommandLine.Host));
            }
            else
            {
                changed = false;
            }
        }

        RaiseIfChanged(changed);
        if (operation is not null)
        {
            try { operation.Cancel(); } catch { }
        }

        if (operationDone is not null)
        {
            try { await operationDone.ConfigureAwait(false); } catch { }
        }

        ISecondDisplayStreamProcess? client;
        bool hadStream;
        lock (_gate)
        {
            client = _client;
            hadStream = _apolloStarted;
        }

        if (client is not null)
        {
            await EndClientAsync(client).ConfigureAwait(false);
            lock (_gate)
            {
                if (ReferenceEquals(_client, client))
                {
                    _client = null;
                }
            }
        }

        var quitOk = true;
        if (hadStream && client?.AnotherAppRunning != true)
        {
            quitOk = await QuitAsync(CancellationToken.None).ConfigureAwait(false);
        }

        string? error;
        if (!quitOk)
        {
            error = closedMessage is null
                ? "The second display closed, but your PC didn't confirm it removed the extra screen."
                : "The second display window closed, but your PC didn't confirm it removed the extra screen.";
        }
        else
        {
            error = client?.AnotherAppRunning == true ? AnotherAppSentence : closedMessage;
        }

        lock (_gate)
        {
            _client = null;
            _apolloStarted = false;
            _stopRequested = false;
            changed = SetStatusLocked(MakeStatus("idle", error: error));
        }

        RaiseIfChanged(changed);
        return Status;
    }

    private async Task EndClientAsync(ISecondDisplayStreamProcess client)
    {
        if (SafeHasExited(client))
        {
            return;
        }

        try { client.Terminate(); } catch { }
        if (SafeHasExited(client))
        {
            return;
        }

        using var waitCts = new CancellationTokenSource();
        var exitTask = WaitForExitQuietlyAsync(client);
        var delayTask = _clock.DelayAsync(TerminateWait, waitCts.Token);
        var winner = await Task.WhenAny(exitTask, delayTask).ConfigureAwait(false);
        if (winner == exitTask)
        {
            waitCts.Cancel();
            try { await delayTask.ConfigureAwait(false); } catch { }
            return;
        }

        try { client.Kill(); } catch { }
    }

    private async Task<bool> IsServerUpAsync(CancellationToken token)
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(token);
        Task<HttpResponseMessage> request;
        try
        {
            request = _http.GetAsync(ServerInfoUrl, HttpCompletionOption.ResponseHeadersRead, limit.Token);
        }
        catch
        {
            return false;
        }

        var delayTask = _clock.DelayAsync(ServerCheckTimeout, limit.Token);
        var winner = await Task.WhenAny(request, delayTask).ConfigureAwait(false);
        if (winner == request && !delayTask.IsCompleted)
        {
            limit.Cancel();
            try { await delayTask.ConfigureAwait(false); } catch { }
            if (token.IsCancellationRequested)
            {
                try { await request.ConfigureAwait(false); } catch { }
                throw new OperationCanceledException(token);
            }

            try
            {
                using var response = await request.ConfigureAwait(false);
                return response.IsSuccessStatusCode;
            }
            catch
            {
                return false;
            }
        }

        limit.Cancel();
        try { await request.ConfigureAwait(false); } catch { }
        if (token.IsCancellationRequested)
        {
            throw new OperationCanceledException(token);
        }

        try
        {
            using var response = await request.ConfigureAwait(false);
            return response.IsSuccessStatusCode;
        }
        catch
        {
            return false;
        }
    }

    private async Task<(bool TimedOut, SecondDisplayRunResult Result)> RunCommandAsync(
        IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(token);
        var runTask = _runner.RunAsync(arguments, limit.Token);
        var delayTask = _clock.DelayAsync(timeout, limit.Token);
        var winner = await Task.WhenAny(runTask, delayTask).ConfigureAwait(false);
        if (winner == runTask && !delayTask.IsCompleted)
        {
            limit.Cancel();
            try { await delayTask.ConfigureAwait(false); } catch { }
            try
            {
                var result = await runTask.ConfigureAwait(false);
                if (token.IsCancellationRequested)
                {
                    throw new OperationCanceledException(token);
                }

                return (false, result);
            }
            catch (OperationCanceledException) when (!token.IsCancellationRequested)
            {
                return (true, new SecondDisplayRunResult(-1, string.Empty, Canceled: true));
            }
        }

        if (runTask.IsCompletedSuccessfully && !token.IsCancellationRequested)
        {
            limit.Cancel();
            try { await delayTask.ConfigureAwait(false); } catch { }
            return (false, runTask.Result);
        }

        limit.Cancel();
        try
        {
            await runTask.ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            // The command was stopped with the timeout or the operation.
        }
        catch when (!token.IsCancellationRequested)
        {
            throw;
        }

        if (token.IsCancellationRequested)
        {
            throw new OperationCanceledException(token);
        }

        return (true, new SecondDisplayRunResult(-1, string.Empty, Canceled: true));
    }

    private async Task<bool> QuitAsync(CancellationToken token)
    {
        for (var attempt = 0; attempt < 2; attempt++)
        {
            var (timedOut, result) = await RunCommandAsync(
                SecondDisplayCommandLine.Quit(), QuitTimeout, token).ConfigureAwait(false);
            if (token.IsCancellationRequested)
            {
                throw new OperationCanceledException(token);
            }

            if (!timedOut && result.ExitCode == 0 && ParseResult(result).Ok)
            {
                return true;
            }
        }

        return false;
    }

    private static async Task WaitForExitQuietlyAsync(ISecondDisplayStreamProcess client)
    {
        try
        {
            await client.WaitForExitAsync(CancellationToken.None).ConfigureAwait(false);
        }
        catch
        {
            // Gone or the handle went away: treat as ended.
        }
    }

    private static bool SafeHasExited(ISecondDisplayStreamProcess client)
    {
        try
        {
            return client.HasExited;
        }
        catch
        {
            return true;
        }
    }

    private static (bool Ok, string? Reason) ParseResult(SecondDisplayRunResult result)
    {
        foreach (var raw in result.Output.Split('\n'))
        {
            var line = raw.Trim();
            if (line.Length < 2 || line[0] != '{' || line[^1] != '}')
            {
                continue;
            }

            try
            {
                using var document = JsonDocument.Parse(line);
                var root = document.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    continue;
                }

                var ok = root.TryGetProperty("ok", out var okValue) &&
                         okValue.ValueKind == JsonValueKind.True;
                var reason = root.TryGetProperty("reason", out var reasonValue) &&
                             reasonValue.ValueKind == JsonValueKind.String
                    ? reasonValue.GetString()
                    : null;
                if (ok)
                {
                    return (true, null);
                }

                return (false, reason ?? "other");
            }
            catch (JsonException)
            {
                return (false, "other");
            }
        }

        return (false, "other");
    }

    private static SecondDisplayStatus MakeStatus(
        string state,
        bool running = false,
        int? pid = null,
        string? address = null,
        string? error = null,
        string? pin = null,
        string? reason = null)
        => new()
        {
            Running = running,
            Pid = pid,
            Address = address,
            Error = error,
            State = state,
            Pin = pin,
            Reason = reason
        };

    private bool SetStatusLocked(SecondDisplayStatus next)
    {
        if (_status == next)
        {
            return false;
        }

        _status = next;
        return true;
    }

    private SecondDisplayStatus SetStatus(SecondDisplayStatus next)
    {
        bool changed;
        lock (_gate)
        {
            changed = SetStatusLocked(next);
        }

        RaiseIfChanged(changed);
        return Status;
    }

    private void RaiseIfChanged(bool changed)
    {
        if (!changed)
        {
            return;
        }

        SecondDisplayStatus snapshot;
        lock (_gate)
        {
            snapshot = _status;
        }

        Changed?.Invoke(this, snapshot);
    }

    private void KillLocalClientNow()
    {
        ISecondDisplayStreamProcess? client;
        lock (_gate)
        {
            client = _client;
        }

        if (client is null)
        {
            return;
        }

        try
        {
            if (!SafeHasExited(client))
            {
                client.Kill();
            }
        }
        catch
        {
            // Best effort.
        }
    }
}
