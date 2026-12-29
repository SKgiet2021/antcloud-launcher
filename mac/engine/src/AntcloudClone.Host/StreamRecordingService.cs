using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using AntcloudClone.Infrastructure.Client;
using AntcloudClone.Infrastructure.Host;

[assembly: InternalsVisibleTo("AntcloudClone.Integration.Tests")]

namespace AntcloudClone.Host;

/// <summary>
/// Recording control for the Mac host. The stream window does the capture and
/// this service drives it over its local socket and reports its state.
/// </summary>
public sealed class StreamRecordingService : IRecordingService
{
    private const string Idle = "Idle";
    private const string Recording = "Recording";
    private const string Paused = "Paused";
    private const string Finalizing = "Finalizing";
    private const string Error = "Error";

    private const string StopCommand = "{\"cmd\":\"record.stop\"}";
    private const string NoClientMessage = "The streaming window is not open. Start a stream first.";
    private const string ConnectionDroppedMessage =
        "The stream window closed before the video was saved. The recording file may be incomplete.";

    private const long StartRoomBytes = 1_000_000_000;
    private const long StopRoomBytes = 500_000_000;
    private const int WarnMinutes = 5;
    private const string NoRoomMessage =
        "There isn't enough room on this Mac to record. Free some space and try again.";
    private const string LittleRoomMessage =
        "This Mac has room for less than 5 minutes of recording. Free some space, or it stops by itself.";
    private const string StoppedForRoomMessage = UiRecordingStatus.StoppedForRoom;

    private readonly Func<int?> _clientProcessId;
    private readonly string _outputDirectory;
    private readonly Func<int, string> _pipeName;
    private readonly Action<string>? _log;
    private readonly Action<string>? _note;

    private readonly object _gate = new();
    private readonly object _logGate = new();
    private readonly SemaphoreSlim _startGate = new(1, 1);
    private readonly SemaphoreSlim _writeGate = new(1, 1);

    internal TimeSpan ConnectTimeout { get; set; } = TimeSpan.FromSeconds(3);
    internal TimeSpan StartReplyTimeout { get; set; } = TimeSpan.FromSeconds(6);
    internal TimeSpan ScreenshotReplyTimeout { get; set; } = TimeSpan.FromSeconds(5);
    internal TimeSpan DisposeTimeout { get; set; } = TimeSpan.FromSeconds(10);
    internal TimeSpan ReplayConfigureBudget { get; set; } = TimeSpan.FromSeconds(5);
    internal TimeSpan ReplayRetryDelay { get; set; } = TimeSpan.FromMilliseconds(150);
    internal TimeSpan ReplayReplyTimeout { get; set; } = TimeSpan.FromSeconds(3);
    internal string OutputDirectory => _outputDirectory;

    /// <summary>Free bytes where the videos go; null when that is unknown.</summary>
    internal Func<string, long?> FreeSpace { get; set; } = ReadFreeSpace;

    private Timer? _ticker;
    private string _state = Idle;
    private string? _filePath;
    private string? _error;
    private string? _warning;
    private string? _roomWarning;
    private string _audioMode = "none";
    private int _width;
    private int _height;
    private int _fps = 60;
    private int _bitrateKbps = 20_000;
    private bool _hardware = true;
    private DateTimeOffset? _startedAt;
    private DateTimeOffset? _pausedAt;
    private DateTimeOffset? _stoppedAt;
    private TimeSpan _pausedTotal;
    private string _screenshotFormat = "PNG";
    private int? _clientPid;
    private long _lastCpuTicks;
    private double _cpuPercent;
    private DateTimeOffset _lastCpuAt = DateTimeOffset.MinValue;

    private NamedPipeClientStream? _connection;
    private CancellationTokenSource? _connectionCts;
    private int _connectionGeneration;
    private bool _awaitingStart;
    private bool _disposed;
    private TaskCompletionSource<bool> _signal = NewSignal();
    private TaskCompletionSource<bool>? _completion;

    public StreamRecordingService(
        Func<int?> clientProcessId,
        string? outputDirectory = null,
        Func<int, string>? pipeName = null,
        Action<string>? log = null,
        Action<string>? note = null)
    {
        _clientProcessId = clientProcessId ?? throw new ArgumentNullException(nameof(clientProcessId));
        if (!string.IsNullOrWhiteSpace(outputDirectory))
        {
            _outputDirectory = outputDirectory;
        }
        else
        {
            var videos = Environment.GetFolderPath(Environment.SpecialFolder.MyVideos);
            if (string.IsNullOrWhiteSpace(videos))
            {
                videos = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Movies");
            }

            _outputDirectory = Path.Combine(videos, "Antcloud");
        }

        _pipeName = pipeName ?? QtClientHandshake.PipeName;
        _log = log;
        _note = note;
    }

    public event EventHandler<UiRecordingStatus>? Changed;

    public UiRecordingStatus Status
    {
        get
        {
            lock (_gate)
            {
                return BuildStatus();
            }
        }
    }

    public async Task<UiRecordingStatus> StartAsync(UiRecordingRequest? request, CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();
        await _startGate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            ct.ThrowIfCancellationRequested();

            lock (_gate)
            {
                if (_disposed)
                {
                    throw new ObjectDisposedException(nameof(StreamRecordingService));
                }

                if (_state is Recording or Paused or Finalizing)
                {
                    return BuildStatus();
                }
            }

            var pid = _clientProcessId();
            if (pid is null or <= 0)
            {
                throw new InvalidOperationException(NoClientMessage);
            }

            string path;
            try
            {
                Directory.CreateDirectory(_outputDirectory);
                path = RecordingRules.CreateUniqueRecordingPath(_outputDirectory, DateTime.Now);
            }
            catch (Exception ex)
            {
                SetStartFailure("Could not create the recording folder. " + ex.Message);
                RaiseChanged();
                return Status;
            }

            if (FreeSpace(_outputDirectory) < StartRoomBytes)
            {
                SetStartFailure(NoRoomMessage);
                RaiseChanged();
                return Status;
            }

            var fps = Math.Clamp(request?.Fps ?? 60, 1, 240);
            var bitrateKbps = Math.Clamp(request?.BitrateKbps ?? 20_000, 1_000, 200_000);
            var hardware = request?.Hardware ?? true;
            var systemAudio = request?.IncludeSystemAudio ?? true;
            var mic = request?.IncludeMic ?? true;

            lock (_gate)
            {
                if (_state is Recording or Paused or Finalizing)
                {
                    return BuildStatus();
                }

                if (!string.IsNullOrWhiteSpace(request?.ScreenshotFormat))
                {
                    _screenshotFormat = RecordingRules.ResolveScreenshotFormat(request.ScreenshotFormat, _screenshotFormat);
                }

                // An earlier failure must not be taken for the answer to this start.
                _state = Idle;
                _fps = fps;
                _bitrateKbps = bitrateKbps;
                _hardware = hardware;
                _width = 0;
                _height = 0;
                _audioMode = "none";
                _filePath = path;
                _error = null;
                _warning = null;
                _roomWarning = null;
                _startedAt = null;
                _pausedAt = null;
                _stoppedAt = null;
                _pausedTotal = TimeSpan.Zero;
                _clientPid = pid;
                _lastCpuTicks = 0;
                _lastCpuAt = DateTimeOffset.MinValue;
                _cpuPercent = 0;
                _completion = NewSignal();
                _awaitingStart = true;
                StopTickerLocked();
            }

            NamedPipeClientStream? pipe = null;
            try
            {
                pipe = new NamedPipeClientStream(".", _pipeName(pid.Value), PipeDirection.InOut, PipeOptions.Asynchronous);
                var connectMs = Math.Max(1, (int)ConnectTimeout.TotalMilliseconds);
                await pipe.ConnectAsync(connectMs, ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                pipe?.Dispose();
                CancelStart();
                throw;
            }
            catch (Exception ex)
            {
                pipe?.Dispose();
                Log("recording connect failed: " + ex.Message);
                SetStartFailure("Could not connect to the stream window.");
                RaiseChanged();
                return Status;
            }

            int generation;
            CancellationTokenSource connectionCts;
            bool abandon;
            lock (_gate)
            {
                abandon = _disposed || ct.IsCancellationRequested;
                if (abandon)
                {
                    generation = _connectionGeneration;
                    connectionCts = null!;
                }
                else
                {
                    _connectionGeneration++;
                    generation = _connectionGeneration;
                    connectionCts = new CancellationTokenSource();
                    _connection = pipe;
                    _connectionCts = connectionCts;
                }
            }

            if (abandon)
            {
                CloseConnectionObjects(pipe, null);
                CancelStart();
                ct.ThrowIfCancellationRequested();
                return Status;
            }

            _ = Task.Run(() => ReadLoopAsync(pipe, generation, connectionCts.Token));

            var startCommand = JsonSerializer.Serialize(new
            {
                cmd = "record.start",
                path,
                fps,
                bitrateKbps,
                hardware,
                systemAudio,
                mic
            });

            bool sent;
            try
            {
                sent = await SendAsync(pipe, startCommand, ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                CancelStart();
                throw;
            }

            if (!sent)
            {
                FailStart(generation, "Could not send the recording command to the stream window.");
                return Status;
            }

            var stopwatch = Stopwatch.StartNew();
            try
            {
                while (true)
                {
                    Task signal;
                    TimeSpan remaining;
                    lock (_gate)
                    {
                        if (_state is Recording or Error)
                        {
                            _awaitingStart = false;
                            return BuildStatus();
                        }

                        remaining = StartReplyTimeout - stopwatch.Elapsed;
                        if (remaining <= TimeSpan.Zero)
                        {
                            break;
                        }

                        signal = _signal.Task;
                    }

                    var delay = Task.Delay(remaining, ct);
                    await Task.WhenAny(signal, delay).ConfigureAwait(false);
                    ct.ThrowIfCancellationRequested();
                }
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                CancelStart();
                throw;
            }

            bool timedOut = false;
            NamedPipeClientStream? closePipe = null;
            CancellationTokenSource? closeCts = null;
            lock (_gate)
            {
                if (_state is Recording or Error)
                {
                    _awaitingStart = false;
                    return BuildStatus();
                }

                timedOut = true;
                SetErrorLocked("The stream window did not answer the recording request.");
                (closePipe, closeCts) = DetachConnectionLocked();
            }

            AbandonStart(closePipe, closeCts);
            if (timedOut)
            {
                RaiseChanged();
            }

            return Status;
        }
        finally
        {
            _startGate.Release();
        }
    }

    public UiRecordingStatus Pause()
    {
        NamedPipeClientStream? pipe = null;
        bool changed = false;
        lock (_gate)
        {
            if (_state != Recording)
            {
                return BuildStatus();
            }

            _state = Paused;
            _pausedAt = DateTimeOffset.UtcNow;
            pipe = _connection;
            changed = true;
        }

        if (changed)
        {
            if (pipe is not null)
            {
                SendToPipe(pipe, "{\"cmd\":\"record.pause\"}");
            }

            RaiseChanged();
        }

        return Status;
    }

    public UiRecordingStatus Resume()
    {
        NamedPipeClientStream? pipe = null;
        bool changed = false;
        lock (_gate)
        {
            if (_state != Paused)
            {
                return BuildStatus();
            }

            if (_pausedAt is not null)
            {
                _pausedTotal += DateTimeOffset.UtcNow - _pausedAt.Value;
            }

            _pausedAt = null;
            _state = Recording;
            pipe = _connection;
            changed = true;
        }

        if (changed)
        {
            if (pipe is not null)
            {
                SendToPipe(pipe, "{\"cmd\":\"record.resume\"}");
            }

            RaiseChanged();
        }

        return Status;
    }

    public UiRecordingStatus Stop()
    {
        NamedPipeClientStream? pipe = null;
        bool changed = false;
        lock (_gate)
        {
            if (_state is not (Recording or Paused))
            {
                return BuildStatus();
            }

            _stoppedAt = DateTimeOffset.UtcNow;
            _state = Finalizing;
            pipe = _connection;
            changed = true;
        }

        if (changed)
        {
            if (pipe is not null)
            {
                SendToPipe(pipe, StopCommand);
            }

            RaiseChanged();
        }

        return Status;
    }

    /// <summary>Stops a recording that is running and waits until its video is complete.</summary>
    public async Task FinishAsync()
    {
        Stop();
        Task? finished;
        lock (_gate)
        {
            finished = _state == Finalizing ? _completion?.Task : null;
        }

        if (finished is not null)
        {
            await finished.ConfigureAwait(false);
        }
    }

    public async Task ConfigureReplayAsync(bool enabled, int seconds, CancellationToken ct = default)
    {
        var pid = _clientProcessId();
        if (pid is null or <= 0)
        {
            return;
        }

        var command = JsonSerializer.Serialize(new
        {
            cmd = "replay.configure",
            enabled,
            seconds,
            folder = _outputDirectory
        });
        var deadline = Stopwatch.StartNew();
        while (!ct.IsCancellationRequested && deadline.Elapsed < ReplayConfigureBudget)
        {
            try
            {
                using var pipe = new NamedPipeClientStream(".", _pipeName(pid.Value), PipeDirection.InOut, PipeOptions.Asynchronous);
                var connectMs = Math.Max(1, (int)ConnectTimeout.TotalMilliseconds);
                await pipe.ConnectAsync(connectMs, ct).ConfigureAwait(false);
                if (await SendReplayAsync(pipe, command, ct).ConfigureAwait(false))
                {
                    return;
                }
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                throw;
            }
            catch (Exception ex)
            {
                Log("replay configure connect failed: " + ex.Message);
            }

            try
            {
                await Task.Delay(ReplayRetryDelay, ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                throw;
            }
        }

        ct.ThrowIfCancellationRequested();
        Log("replay configure was not delivered");
    }

    private async Task<bool> SendReplayAsync(Stream pipe, string command, CancellationToken ct)
    {
        await WriteLineAsync(pipe, command, ct).ConfigureAwait(false);
        await WriteLineAsync(pipe, "{\"cmd\":\"ping\"}", ct).ConfigureAwait(false);

        using var reader = new StreamReader(
            pipe, new UTF8Encoding(false), detectEncodingFromByteOrderMarks: false, bufferSize: 4096, leaveOpen: true);
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(ReplayReplyTimeout);
        while (!timeout.IsCancellationRequested)
        {
            string? line;
            try
            {
                line = await reader.ReadLineAsync(timeout.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                throw;
            }
            catch (OperationCanceledException)
            {
                break;
            }

            if (line is null)
            {
                break;
            }

            if (line.Contains("\"type\":\"pong\"", StringComparison.Ordinal))
            {
                return true;
            }
        }

        return false;
    }

    public UiScreenshotResult Screenshot(string? format = null)
    {
        string wantedFormat;
        lock (_gate)
        {
            _screenshotFormat = RecordingRules.ResolveScreenshotFormat(format, _screenshotFormat);
            wantedFormat = _screenshotFormat;
        }

        var pid = _clientProcessId();
        if (pid is null or <= 0)
        {
            return new UiScreenshotResult { Ok = false, Error = "The streaming window is not open." };
        }

        string path;
        try
        {
            Directory.CreateDirectory(_outputDirectory);
            var extension = wantedFormat == "JPEG" ? "jpg" : "png";
            path = Path.Combine(_outputDirectory, $"Antcloud-{DateTime.Now:yyyyMMdd-HHmmss-fff}.{extension}");
        }
        catch (Exception ex)
        {
            return new UiScreenshotResult { Ok = false, Error = ex.Message };
        }

        return TakeScreenshotAsync(pid.Value, path, wantedFormat).GetAwaiter().GetResult();
    }

    private async Task<UiScreenshotResult> TakeScreenshotAsync(int pid, string path, string wantedFormat)
    {
        var id = Guid.NewGuid().ToString("N");
        NamedPipeClientStream? pipe = null;
        try
        {
            pipe = new NamedPipeClientStream(".", _pipeName(pid), PipeDirection.InOut, PipeOptions.Asynchronous);
            var connectMs = Math.Max(1, (int)ConnectTimeout.TotalMilliseconds);
            try
            {
                await pipe.ConnectAsync(connectMs, CancellationToken.None).ConfigureAwait(false);
            }
            catch (Exception ex)
            {
                Log("screenshot connect failed: " + ex.Message);
                return new UiScreenshotResult { Ok = false, Error = "Could not connect to the stream window." };
            }

            var command = JsonSerializer.Serialize(new
            {
                cmd = "screenshot",
                id,
                path,
                format = wantedFormat
            });
            await WriteLineAsync(pipe, command, CancellationToken.None).ConfigureAwait(false);

            using var reader = new StreamReader(
                pipe, new UTF8Encoding(false), detectEncodingFromByteOrderMarks: false, bufferSize: 4096, leaveOpen: true);
            using var timeout = new CancellationTokenSource(ScreenshotReplyTimeout);
            while (!timeout.IsCancellationRequested)
            {
                string? line;
                try
                {
                    line = await reader.ReadLineAsync(timeout.Token).ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    break;
                }

                if (line is null)
                {
                    break;
                }

                if (line.Length == 0)
                {
                    continue;
                }

                try
                {
                    using var document = JsonDocument.Parse(line);
                    var root = document.RootElement;
                    if (root.ValueKind != JsonValueKind.Object ||
                        !string.Equals(GetString(root, "type"), "screenshot", StringComparison.Ordinal))
                    {
                        continue;
                    }

                    if (!string.Equals(GetString(root, "id"), id, StringComparison.Ordinal))
                    {
                        continue;
                    }

                    if (GetBool(root, "ok") == true)
                    {
                        var replyPath = GetString(root, "path");
                        return new UiScreenshotResult
                        {
                            Ok = true,
                            Path = string.IsNullOrWhiteSpace(replyPath) ? path : replyPath
                        };
                    }

                    var replyError = GetString(root, "error");
                    return new UiScreenshotResult
                    {
                        Ok = false,
                        Error = string.IsNullOrWhiteSpace(replyError) ? "The screenshot failed." : replyError
                    };
                }
                catch (JsonException)
                {
                    // Ignore a malformed line and keep waiting for our reply.
                }
            }

            return new UiScreenshotResult
            {
                Ok = false,
                Error = "The stream window did not answer the screenshot request."
            };
        }
        catch (Exception ex)
        {
            Log("screenshot failed: " + ex.Message);
            return new UiScreenshotResult { Ok = false, Error = ex.Message };
        }
        finally
        {
            try { pipe?.Dispose(); } catch { }
        }
    }

    private async Task ReadLoopAsync(NamedPipeClientStream pipe, int generation, CancellationToken ct)
    {
        StreamReader? reader = null;
        try
        {
            reader = new StreamReader(
                pipe, new UTF8Encoding(false), detectEncodingFromByteOrderMarks: false, bufferSize: 4096, leaveOpen: true);
            while (!ct.IsCancellationRequested)
            {
                var line = await reader.ReadLineAsync(ct).ConfigureAwait(false);
                if (line is null)
                {
                    break;
                }

                if (line.Length == 0)
                {
                    continue;
                }

                ApplyMessage(line, generation);
            }
        }
        catch (OperationCanceledException)
        {
            // The connection was closed by this service.
        }
        catch (ObjectDisposedException)
        {
            // The connection was closed by this service.
        }
        catch (Exception ex)
        {
            Log("recording read failed: " + ex.Message);
        }
        finally
        {
            try { reader?.Dispose(); } catch { }
        }

        if (!ct.IsCancellationRequested)
        {
            HandleConnectionClosed(pipe, generation);
        }
    }

    private void ApplyMessage(string line, int generation)
    {
        try
        {
            using var document = JsonDocument.Parse(line);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                return;
            }

            if (!string.Equals(GetString(root, "type"), "recording", StringComparison.Ordinal))
            {
                return;
            }

            var state = GetString(root, "state");
            var path = GetString(root, "path");
            var width = GetInt(root, "width");
            var height = GetInt(root, "height");
            var audio = GetString(root, "audio");
            var hardware = GetBool(root, "hardware");
            var warning = GetString(root, "warning");
            var error = GetString(root, "error");

            NamedPipeClientStream? closePipe = null;
            CancellationTokenSource? closeCts = null;
            TaskCompletionSource<bool>? completion = null;
            bool completedOk = false;

            lock (_gate)
            {
                if (generation != _connectionGeneration)
                {
                    return;
                }

                if (!string.IsNullOrWhiteSpace(path))
                {
                    _filePath = path;
                }

                if (width is int w)
                {
                    _width = w;
                }

                if (height is int h)
                {
                    _height = h;
                }

                if (hardware is bool hw)
                {
                    _hardware = hw;
                }

                if (!string.IsNullOrWhiteSpace(audio))
                {
                    _audioMode = audio.Trim();
                }

                _warning = string.IsNullOrWhiteSpace(warning) ? null : warning.Trim();

                var now = DateTimeOffset.UtcNow;
                switch (state)
                {
                    case Recording:
                        if (_state != Recording && _pausedAt is not null && _startedAt is not null)
                        {
                            _pausedTotal += now - _pausedAt.Value;
                            _pausedAt = null;
                        }

                        _state = Recording;
                        _startedAt ??= now;
                        _stoppedAt = null;
                        _error = null;
                        _awaitingStart = false;
                        EnsureTickerLocked();
                        break;

                    case Paused:
                        _state = Paused;
                        if (_startedAt is not null)
                        {
                            _pausedAt ??= now;
                        }

                        _awaitingStart = false;
                        EnsureTickerLocked();
                        break;

                    case Finalizing:
                        _state = Finalizing;
                        _stoppedAt ??= now;
                        _awaitingStart = false;
                        EnsureTickerLocked();
                        break;

                    case Idle:
                        _state = Idle;
                        _stoppedAt ??= now;
                        _warning = null;
                        if (_roomWarning != StoppedForRoomMessage)
                        {
                            _roomWarning = null;
                        }

                        _error = null;
                        _awaitingStart = false;
                        StopTickerLocked();
                        (closePipe, closeCts) = DetachConnectionLocked();
                        completion = _completion;
                        completedOk = true;
                        break;

                    case Error:
                        _state = Error;
                        _error = _startedAt is null
                            ? string.IsNullOrWhiteSpace(error) ? "Recording failed." : error.Trim()
                            : RecordingRules.DescribeFailure(error);
                        _startedAt = null;
                        _pausedAt = null;
                        _stoppedAt = null;
                        _pausedTotal = TimeSpan.Zero;
                        _awaitingStart = false;
                        StopTickerLocked();
                        (closePipe, closeCts) = DetachConnectionLocked();
                        completion = _completion;
                        completedOk = false;
                        break;

                    default:
                        if (error is not null && _state == Recording)
                        {
                            _error = RecordingRules.DescribeFailure(error);
                        }

                        break;
                }

                SignalLocked();
            }

            CloseConnectionObjects(closePipe, closeCts);
            completion?.TrySetResult(completedOk);
            RaiseChanged();
        }
        catch (JsonException)
        {
            Log("recording window sent invalid JSON");
        }
    }

    private void HandleConnectionClosed(NamedPipeClientStream pipe, int generation)
    {
        TaskCompletionSource<bool>? completion = null;
        CancellationTokenSource? cts = null;
        bool changed = false;
        lock (_gate)
        {
            if (generation != _connectionGeneration || !ReferenceEquals(_connection, pipe))
            {
                return;
            }

            cts = _connectionCts;
            _connection = null;
            _connectionCts = null;
            _connectionGeneration++;

            if (_state is Recording or Paused or Finalizing || _awaitingStart)
            {
                _state = Error;
                _error = _awaitingStart ? "The stream window closed before the recording started." : ConnectionDroppedMessage;
                _startedAt = null;
                _pausedAt = null;
                _stoppedAt = null;
                _pausedTotal = TimeSpan.Zero;
                _awaitingStart = false;
                StopTickerLocked();
                SignalLocked();
                completion = _completion;
                changed = true;
            }
        }

        try { cts?.Dispose(); } catch { }
        try { pipe.Dispose(); } catch { }

        if (changed)
        {
            completion?.TrySetResult(false);
            RaiseChanged();
        }
    }

    /// <summary>
    /// The window may still act on a start command it has not answered. A video
    /// that nobody can see or stop must not run on, so it is told to stop.
    /// </summary>
    private void AbandonStart(NamedPipeClientStream? pipe, CancellationTokenSource? cts)
    {
        if (pipe is not null)
        {
            SendToPipe(pipe, StopCommand);
        }

        CloseConnectionObjects(pipe, cts);
    }

    private void CancelStart()
    {
        NamedPipeClientStream? closePipe = null;
        CancellationTokenSource? closeCts = null;
        bool changed = false;
        lock (_gate)
        {
            _awaitingStart = false;
            if (_state is not Error)
            {
                _state = Idle;
                _error = null;
                _startedAt = null;
                _pausedAt = null;
                _stoppedAt = null;
                _pausedTotal = TimeSpan.Zero;
                StopTickerLocked();
                (closePipe, closeCts) = DetachConnectionLocked();
                SignalLocked();
                changed = true;
            }
            else
            {
                (closePipe, closeCts) = DetachConnectionLocked();
            }
        }

        AbandonStart(closePipe, closeCts);
        if (changed)
        {
            RaiseChanged();
        }
    }

    private void FailStart(int generation, string message)
    {
        NamedPipeClientStream? closePipe = null;
        CancellationTokenSource? closeCts = null;
        bool changed = false;
        TaskCompletionSource<bool>? completion = null;
        lock (_gate)
        {
            if (generation != _connectionGeneration)
            {
                if (_state != Error)
                {
                    SetErrorLocked(message);
                    changed = true;
                }
            }
            else
            {
                SetErrorLocked(message);
                (closePipe, closeCts) = DetachConnectionLocked();
                completion = _completion;
                changed = true;
            }
        }

        CloseConnectionObjects(closePipe, closeCts);
        if (changed)
        {
            completion?.TrySetResult(false);
            RaiseChanged();
        }
    }

    private void SetStartFailure(string message)
    {
        lock (_gate)
        {
            SetErrorLocked(message);
        }
    }

    private void SetErrorLocked(string message)
    {
        _state = Error;
        _error = message;
        _startedAt = null;
        _pausedAt = null;
        _stoppedAt = null;
        _pausedTotal = TimeSpan.Zero;
        _awaitingStart = false;
        StopTickerLocked();
        SignalLocked();
    }

    private (NamedPipeClientStream? pipe, CancellationTokenSource? cts) DetachConnectionLocked()
    {
        _connectionGeneration++;
        var pipe = _connection;
        var cts = _connectionCts;
        _connection = null;
        _connectionCts = null;
        return (pipe, cts);
    }

    private static void CloseConnectionObjects(Stream? pipe, CancellationTokenSource? cts)
    {
        try { cts?.Cancel(); } catch { }
        try { pipe?.Dispose(); } catch { }
        try { cts?.Dispose(); } catch { }
    }

    private async Task<bool> SendAsync(Stream pipe, string line, CancellationToken ct)
    {
        await _writeGate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            await WriteLineAsync(pipe, line, ct).ConfigureAwait(false);
            return true;
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception ex)
        {
            Log("recording command failed: " + ex.Message);
            return false;
        }
        finally
        {
            _writeGate.Release();
        }
    }

    private bool SendToPipe(Stream pipe, string line)
    {
        try
        {
            if (!_writeGate.Wait(TimeSpan.FromSeconds(2)))
            {
                return false;
            }
        }
        catch (ObjectDisposedException)
        {
            return false;
        }

        try
        {
            var bytes = Encoding.UTF8.GetBytes(line + "\n");
            pipe.Write(bytes, 0, bytes.Length);
            pipe.Flush();
            return true;
        }
        catch (Exception ex)
        {
            Log("recording command failed: " + ex.Message);
            return false;
        }
        finally
        {
            try { _writeGate.Release(); } catch (ObjectDisposedException) { }
        }
    }

    private static async Task WriteLineAsync(Stream stream, string line, CancellationToken ct)
    {
        var bytes = Encoding.UTF8.GetBytes(line + "\n");
        await stream.WriteAsync(bytes.AsMemory(), ct).ConfigureAwait(false);
        await stream.FlushAsync(ct).ConfigureAwait(false);
    }

    private void EnsureTickerLocked()
    {
        if (_disposed)
        {
            return;
        }

        _ticker ??= new Timer(
            _ => RaiseTick(),
            null,
            TimeSpan.FromMilliseconds(500),
            TimeSpan.FromMilliseconds(500));
    }

    private void StopTickerLocked()
    {
        _ticker?.Dispose();
        _ticker = null;
    }

    private void RaiseTick()
    {
        UiRecordingStatus status;
        string? before;
        string? warning;
        lock (_gate)
        {
            if (_disposed || _state is not (Recording or Paused or Finalizing))
            {
                return;
            }

            before = _roomWarning;
            if (_state != Finalizing)
            {
                _roomWarning = RoomWarning(FreeSpace(_outputDirectory));
            }

            warning = _roomWarning;
            status = BuildStatus();
        }

        // Someone inside the stream does not see the launcher.
        if (warning is not null && warning != before)
        {
            Log(warning);
            _note?.Invoke(warning);
            if (warning == StoppedForRoomMessage)
            {
                // While there is still room to complete the file.
                Stop();
                return;
            }
        }

        InvokeChanged(status);
    }

    private string? RoomWarning(long? free)
    {
        if (free is not { } bytes)
        {
            return null;
        }

        var bytesPerMinute = _bitrateKbps * 125L * 60;
        return bytes < StopRoomBytes ? StoppedForRoomMessage
            : bytes - StopRoomBytes < bytesPerMinute * WarnMinutes ? LittleRoomMessage
            : null;
    }

    private static long? ReadFreeSpace(string directory)
    {
        try
        {
            return new DriveInfo(directory).AvailableFreeSpace;
        }
        catch
        {
            return null;
        }
    }

    private void RaiseChanged()
    {
        UiRecordingStatus status;
        lock (_gate)
        {
            status = BuildStatus();
        }

        InvokeChanged(status);
    }

    private void InvokeChanged(UiRecordingStatus status)
    {
        try
        {
            Changed?.Invoke(this, status);
        }
        catch
        {
            // A dead UI must not break the recording.
        }
    }

    private UiRecordingStatus BuildStatus()
    {
        var now = DateTimeOffset.UtcNow;
        var elapsed = TimeSpan.Zero;
        if (_startedAt is not null)
        {
            elapsed = RecordingRules.ComputeElapsed(_startedAt.Value, _pausedAt, _pausedTotal, now, _stoppedAt);
        }

        long workingSet = 0;
        var pid = _clientPid;
        if (pid is > 0)
        {
            try
            {
                using var process = Process.GetProcessById(pid.Value);
                try
                {
                    workingSet = process.WorkingSet64;
                }
                catch
                {
                    // Process metrics are optional.
                }

                try
                {
                    // Two readings close together would give a wild figure.
                    var wall = (now - _lastCpuAt).TotalMilliseconds;
                    if (wall is < 0 or >= 400)
                    {
                        var cpu = process.TotalProcessorTime;
                        _cpuPercent = _lastCpuAt == DateTimeOffset.MinValue || wall < 0
                            ? 0
                            : Math.Max(
                                0,
                                (cpu.Ticks - _lastCpuTicks) / (double)TimeSpan.TicksPerMillisecond / wall / Environment.ProcessorCount * 100);
                        _lastCpuTicks = cpu.Ticks;
                        _lastCpuAt = now;
                    }
                }
                catch
                {
                    // Process metrics are optional.
                }
            }
            catch
            {
                // The stream window may have exited.
            }
        }

        long fileBytes = 0;
        try
        {
            fileBytes = _filePath is not null && File.Exists(_filePath) ? new FileInfo(_filePath).Length : 0;
        }
        catch
        {
            // The size is only for show.
        }

        return new UiRecordingStatus
        {
            State = _state,
            FilePath = _filePath,
            ElapsedMs = (long)Math.Max(0, elapsed.TotalMilliseconds),
            Width = _width,
            Height = _height,
            Fps = _fps,
            BitrateKbps = _bitrateKbps,
            Hardware = _hardware,
            Audio = _audioMode,
            Warning = _roomWarning ?? _warning,
            Error = _error,
            ProcessCpuPercent = Math.Round(_cpuPercent, 1),
            WorkingSetBytes = workingSet,
            DiskFreeBytes = FreeSpace(_outputDirectory) ?? 0,
            FileBytes = fileBytes
        };
    }

    private static string? GetString(JsonElement root, string name)
    {
        if (!root.TryGetProperty(name, out var value))
        {
            return null;
        }

        return value.ValueKind == JsonValueKind.String ? value.GetString() : null;
    }

    private static int? GetInt(JsonElement root, string name)
    {
        if (!root.TryGetProperty(name, out var value))
        {
            return null;
        }

        return value.ValueKind == JsonValueKind.Number && value.TryGetInt32(out var number) ? number : null;
    }

    private static bool? GetBool(JsonElement root, string name)
    {
        if (!root.TryGetProperty(name, out var value))
        {
            return null;
        }

        return value.ValueKind switch
        {
            JsonValueKind.True => true,
            JsonValueKind.False => false,
            _ => null
        };
    }

    private static TaskCompletionSource<bool> NewSignal()
        => new(TaskCreationOptions.RunContinuationsAsynchronously);

    private void SignalLocked()
    {
        _signal.TrySetResult(true);
        _signal = NewSignal();
    }

    private void Log(string message)
    {
        try
        {
            lock (_logGate)
            {
                _log?.Invoke(message);
            }
        }
        catch
        {
            // Diagnostics must never break recording.
        }
    }

    public void Dispose()
    {
        NamedPipeClientStream? closePipe = null;
        CancellationTokenSource? closeCts = null;
        NamedPipeClientStream? stopPipe = null;
        NamedPipeClientStream? abandonedPipe = null;
        CancellationTokenSource? abandonedCts = null;
        TaskCompletionSource<bool>? completion = null;
        bool raise = false;
        bool sendStop = false;
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            _ticker?.Dispose();
            _ticker = null;

            if (_state is Recording or Paused)
            {
                _stoppedAt = DateTimeOffset.UtcNow;
                _state = Finalizing;
                _awaitingStart = false;
                completion = _completion;
                stopPipe = _connection;
                sendStop = true;
                raise = true;
                SignalLocked();
            }
            else if (_state == Finalizing)
            {
                completion = _completion;
            }
            else if (_awaitingStart)
            {
                _awaitingStart = false;
                _state = Idle;
                _error = null;
                SignalLocked();
                (abandonedPipe, abandonedCts) = DetachConnectionLocked();
            }
        }

        AbandonStart(abandonedPipe, abandonedCts);

        if (sendStop)
        {
            if (stopPipe is not null)
            {
                SendToPipe(stopPipe, StopCommand);
            }
        }

        if (raise)
        {
            RaiseChanged();
        }

        if (completion is not null)
        {
            try
            {
                completion.Task.Wait(DisposeTimeout);
            }
            catch
            {
                // Best effort while shutting down.
            }
        }

        lock (_gate)
        {
            (closePipe, closeCts) = DetachConnectionLocked();
            StopTickerLocked();
        }

        CloseConnectionObjects(closePipe, closeCts);
    }
}
