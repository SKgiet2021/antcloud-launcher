using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using AntcloudClone.Core.Models;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.Infrastructure.Tailscale;

namespace AntcloudClone.Infrastructure.Gpu;

public sealed record UiGpuCard(
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("memoryMB")] long MemoryMB,
    [property: JsonPropertyName("usedMB")] double? UsedMB,
    [property: JsonPropertyName("busyPercent")] double? BusyPercent);

public sealed record UiGpuProgram(
    [property: JsonPropertyName("id")] string Id,
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("running")] bool Running,
    [property: JsonPropertyName("web")] bool Web,
    [property: JsonPropertyName("models")] IReadOnlyList<string> Models,
    [property: JsonPropertyName("address")] string? Address,
    [property: JsonPropertyName("error")] string? Error);

public sealed record UiGpuStatus(
    [property: JsonPropertyName("on")] bool On,
    [property: JsonPropertyName("state")] string State,
    [property: JsonPropertyName("busy")] bool Busy,
    [property: JsonPropertyName("gpus")] IReadOnlyList<UiGpuCard> Gpus,
    [property: JsonPropertyName("programs")] IReadOnlyList<UiGpuProgram> Programs);

/// <summary>
/// Lets this Mac reach the programs on the cloud PC through the private link while the
/// owner switched it on. The switch is the file gpu-on in the link's folder; the link
/// writes what it did to gpu.json. Everything is refused while the switch is off.
/// </summary>
public sealed class GpuShareService : IDisposable
{
    public const string SwitchFileName = "gpu-on";
    public const string LocalFileName = "gpu.json";
    private const int MaxLocalBytes = 64 * 1024;
    private const int MaxModels = 30;
    private const string PortTaken = "portTaken";
    private const string LocalPrefix = "http://127.0.0.1:";

    private static readonly UiGpuStatus OffRecord = new(false, "off", false, [], []);

    private sealed record SharedProgram(string Id, bool Web);

    // The same fixed list as mac/link/share_ports.go: nothing else is ever opened.
    private static readonly SharedProgram[] SharedPrograms =
    [
        new("ollama", false),
        new("lmstudio", false),
        new("comfyui", true),
        new("webui", true),
        new("jupyter", true)
    ];

    internal sealed record LocalProgram(string Id, int LocalPort, string? Error);

    private sealed record LocalSnapshot(
        bool Busy,
        IReadOnlyList<LocalProgram> Programs,
        DateTime? Mtime,
        string Signature)
    {
        public static readonly LocalSnapshot Empty = new(false, [], null, string.Empty);
    }

    private readonly IGpuLink _link;
    private readonly string _folder;
    private readonly Action<string>? _log;
    private readonly object _gate = new();
    private readonly SemaphoreSlim _fetchGate = new(1, 1);
    private CancellationTokenSource? _loopCts;
    private bool _disposed;
    private SessionState _state = SessionState.LoggedOut;
    private GpuFetchResult? _answer;
    private long _answerAt;
    private LocalSnapshot _local = LocalSnapshot.Empty;
    private string _lastRaised = Serialize(OffRecord);

    public GpuShareService(IGpuLink link, Action<string>? log = null, string? folder = null)
    {
        _link = link ?? throw new ArgumentNullException(nameof(link));
        _log = log;
        _folder = folder ?? DefaultFolder();
    }

    /// <summary>Shows a plain sentence to the user. Set by the bridge.</summary>
    public Action<string>? Note { get; set; }

    /// <summary>Opens a page in the Mac's browser. Set by the bridge.</summary>
    public Action<string>? OpenUrl { get; set; }

    public event EventHandler<UiGpuStatus>? Changed;

    internal TimeSpan AnswerReuse { get; set; } = TimeSpan.FromSeconds(3);
    internal TimeSpan BackgroundEvery { get; set; } = TimeSpan.FromSeconds(30);
    internal TimeSpan BusyPollEvery { get; set; } = TimeSpan.FromSeconds(5);
    internal TimeSpan RequestLimit { get; set; } = TimeSpan.FromSeconds(6);
    internal TimeSpan PortProbeTimeout { get; set; } = TimeSpan.FromMilliseconds(400);
    internal Func<int, Task<bool>>? PortProbe { get; set; }
    internal TimeSpan LinkGrace { get; set; } = TimeSpan.FromSeconds(60);
    private long _connectedAt;

    private string SwitchPath => Path.Combine(_folder, SwitchFileName);
    private string LocalPath => Path.Combine(_folder, LocalFileName);

    /// <summary>The file the link reads: the switch is on only while it is there.</summary>
    public bool IsOn
    {
        get
        {
            try
            {
                return File.Exists(SwitchPath);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException)
            {
                return false;
            }
        }
    }

    /// <summary>True while the cards are in use. The turn-off guards look at this.</summary>
    public bool Busy
    {
        get
        {
            if (!IsOn || !IsLive(CurrentState))
            {
                return false;
            }

            // One missed answer of the link is no end of the work: the last word counts for a moment.
            if (!Connected())
            {
                var seen = Interlocked.Read(ref _connectedAt);
                if (seen == 0 || Environment.TickCount64 - seen > (long)LinkGrace.TotalMilliseconds)
                {
                    return false;
                }
            }

            RefreshLocal();
            lock (_gate)
            {
                return _local.Busy && Fresh(_local.Mtime);
            }
        }
    }

    // The first turn-off check may fall in a brief gap between link answers.
    private bool Connected()
    {
        if (!_link.IsConnected) return false;
        Interlocked.Exchange(ref _connectedAt, Environment.TickCount64);
        return true;
    }

    private SessionState CurrentState
    {
        get
        {
            lock (_gate)
            {
                return _state;
            }
        }
    }

    /// <summary>Off = nothing is asked for, and the switch file is removed.</summary>
    public void SetEnabled(bool enabled)
    {
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }
        }

        SyncSwitch(enabled);
        if (!IsOn)
        {
            StopLoop();
            RaiseIfChanged(OffRecord);
            return;
        }

        StartLoopIfNeeded();
    }

    /// <summary>Called with every change of the session.</summary>
    public void OnState(SessionState state)
    {
        bool live;
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }

            _state = state;
            live = IsLive(state);
        }

        if (!live)
        {
            StopLoop();
            if (!IsOn)
            {
                RaiseIfChanged(OffRecord);
            }
            else
            {
                RaiseIfChanged(new UiGpuStatus(true, "pcOff", false, [], []));
            }

            return;
        }

        StartLoopIfNeeded();
    }

    /// <summary>The record for the page; asks the PC at most once every three seconds.</summary>
    public async Task<UiGpuStatus> StatusAsync(CancellationToken ct = default)
    {
        if (_disposed || !IsOn)
        {
            return OffRecord;
        }

        var state = CurrentState;
        if (!IsLive(state))
        {
            var off = new UiGpuStatus(true, "pcOff", false, [], []);
            RaiseIfChanged(off);
            return off;
        }

        if (!Connected())
        {
            var linkOff = new UiGpuStatus(true, "linkOff", false, [], []);
            RaiseIfChanged(linkOff);
            return linkOff;
        }

        RefreshLocal();
        var answer = await GetAnswerAsync(force: false, ct).ConfigureAwait(false);
        UiGpuStatus record;
        if (answer.Status == GpuFetchStatus.HelperOld)
        {
            record = new UiGpuStatus(true, "oldHelper", false, [], []);
        }
        else if (answer.Status != GpuFetchStatus.Ok || answer.Info is null)
        {
            record = new UiGpuStatus(true, "linkOff", false, [], []);
        }
        else
        {
            record = await BuildReadyAsync(answer.Info).ConfigureAwait(false);
        }

        return PublishAnswer(record);
    }

    private UiGpuStatus PublishAnswer(UiGpuStatus record)
    {
        // The switch, session or link can go away during the request or port checks.
        if (_disposed || !IsOn)
        {
            record = OffRecord;
        }
        else if (!IsLive(CurrentState))
        {
            record = new UiGpuStatus(true, "pcOff", false, [], []);
        }
        else if (!Connected())
        {
            record = new UiGpuStatus(true, "linkOff", false, [], []);
        }

        RaiseIfChanged(record);
        return record;
    }

    /// <summary>Opens a web program's page on this Mac. Only programs of the fixed list, running, with an open port.</summary>
    public async Task OpenAsync(string id, CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(id) ||
            SharedPrograms.FirstOrDefault(program => program.Id == id) is not { Web: true })
        {
            throw new NovaBridgeException("gpuOpenUnsupported", "That program does not have a page to open.");
        }

        if (!IsOn)
        {
            throw new NovaBridgeException("gpuOff", "Turn on \"Use my PC's graphics card\" first.");
        }

        var status = await StatusAsync(ct).ConfigureAwait(false);
        if (status.State != "ready")
        {
            var sentence = status.State switch
            {
                "pcOff" => "Start your PC first.",
                "linkOff" => "Your PC is not connected yet.",
                "oldHelper" => "Your PC's Antcloud is too old to open that page. Update it and try again.",
                _ => "Turn on \"Use my PC's graphics card\" first."
            };
            throw new NovaBridgeException("gpuNotReady", sentence);
        }

        var program = status.Programs.FirstOrDefault(item => item.Id == id);
        if (program is null || !program.Web || !program.Running)
        {
            throw new NovaBridgeException("gpuNotRunning", "That program is not running on your PC yet.");
        }

        if (program.Error == PortTaken)
        {
            throw new NovaBridgeException(
                "gpuPortTaken",
                "Another program on your Mac is using that page's port. Close it and try again.");
        }

        if (!TryLocalAddress(program.Address, out var address))
        {
            throw new NovaBridgeException("gpuNotReady", "That program's page is not ready yet.");
        }

        var opener = OpenUrl;
        if (opener is null)
        {
            throw new NovaBridgeException("gpuOpenUnavailable", "Opening a page is not available right now.");
        }

        try
        {
            opener(address);
        }
        catch (Exception ex)
        {
            _log?.Invoke("gpu: open " + Reason(ex));
            throw new NovaBridgeException("gpuOpenFailed", "That page could not be opened. Try again.");
        }
    }

    public void Dispose()
    {
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
        }

        StopLoop();
    }

    private void SyncSwitch(bool wanted)
    {
        try
        {
            if (wanted)
            {
                if (File.Exists(SwitchPath))
                {
                    return;
                }

                Directory.CreateDirectory(_folder);
                File.WriteAllText(SwitchPath, "on\n");
            }
            else
            {
                if (!File.Exists(SwitchPath))
                {
                    return;
                }

                File.Delete(SwitchPath);
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException
                                       or ArgumentException)
        {
            _log?.Invoke("gpu: switch file " + Reason(ex));
            var stillOn = IsOn;
            if (wanted && !stillOn)
            {
                Notify("Could not turn on your PC's graphics card. Try again later.");
            }
            else if (!wanted && stillOn)
            {
                Notify("Could not turn off your PC's graphics card. Restart Antcloud if it stays on.");
            }
        }
    }

    private void Notify(string text)
    {
        _log?.Invoke("gpu: " + text);
        try
        {
            Note?.Invoke(text);
        }
        catch
        {
            // A missing stream must never break the switch.
        }
    }

    private void StartLoopIfNeeded()
    {
        CancellationTokenSource? cts = null;
        lock (_gate)
        {
            if (_disposed || _loopCts is not null || !IsLive(_state) || !IsOn)
            {
                return;
            }

            cts = new CancellationTokenSource();
            _loopCts = cts;
        }

        _ = Task.Run(() => LoopAsync(cts));
    }

    private void StopLoop()
    {
        CancellationTokenSource? cts;
        lock (_gate)
        {
            cts = _loopCts;
            _loopCts = null;
        }

        if (cts is not null)
        {
            CancelQuietly(cts);
        }
    }

    private bool StillWanted()
    {
        lock (_gate)
        {
            return !_disposed && IsLive(_state) && IsOn;
        }
    }

    private async Task LoopAsync(CancellationTokenSource cts)
    {
        var ct = cts.Token;
        long nextFetchAt = 0;
        var lastKey = string.Empty;
        try
        {
            while (!ct.IsCancellationRequested)
            {
                if (!StillWanted())
                {
                    break;
                }

                var now = Environment.TickCount64;
                var connected = Connected();
                if (!connected)
                {
                    // Ask at once the next time the link is back.
                    nextFetchAt = 0;
                }
                else if (nextFetchAt == 0 || now >= nextFetchAt)
                {
                    await GetAnswerAsync(force: true, ct).ConfigureAwait(false);
                    nextFetchAt = Environment.TickCount64 + (long)BackgroundEvery.TotalMilliseconds;
                }

                RefreshLocal();
                var key = BuildKey(connected);
                if (!string.Equals(key, lastKey, StringComparison.Ordinal))
                {
                    var record = await BuildCurrentRecordAsync().ConfigureAwait(false);
                    lastKey = key;
                    PublishAnswer(record);
                }

                await Task.Delay(BusyPollEvery, ct).ConfigureAwait(false);
            }
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception ex)
        {
            _log?.Invoke("gpu: loop " + Reason(ex));
        }
        finally
        {
            lock (_gate)
            {
                if (ReferenceEquals(_loopCts, cts))
                {
                    _loopCts = null;
                }
            }
        }
    }

    private string BuildKey(bool connected)
    {
        lock (_gate)
        {
            return string.Join(
                "\u001F",
                _state.ToString(),
                connected ? "1" : "0",
                IsOn ? "1" : "0",
                _answer is null
                    ? "none"
                    : _answer.Status + ":" +
                      System.Runtime.CompilerServices.RuntimeHelpers.GetHashCode(_answer),
                _local.Signature);
        }
    }

    private async Task<UiGpuStatus> BuildCurrentRecordAsync()
    {
        if (!IsOn)
        {
            return OffRecord;
        }

        if (!IsLive(CurrentState))
        {
            return new UiGpuStatus(true, "pcOff", false, [], []);
        }

        if (!_link.IsConnected)
        {
            return new UiGpuStatus(true, "linkOff", false, [], []);
        }

        GpuFetchResult? answer;
        lock (_gate)
        {
            answer = _answer;
        }

        if (answer?.Status == GpuFetchStatus.HelperOld)
        {
            return new UiGpuStatus(true, "oldHelper", false, [], []);
        }

        if (answer?.Status != GpuFetchStatus.Ok || answer.Info is null)
        {
            return new UiGpuStatus(true, "linkOff", false, [], []);
        }

        return await BuildReadyAsync(answer.Info).ConfigureAwait(false);
    }

    private async Task<GpuFetchResult> GetAnswerAsync(bool force, CancellationToken ct)
    {
        await _fetchGate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            if (!force)
            {
                lock (_gate)
                {
                    if (_answer is not null &&
                        Environment.TickCount64 - _answerAt < (long)AnswerReuse.TotalMilliseconds)
                    {
                        return _answer;
                    }
                }
            }

            GpuFetchResult result;
            try
            {
                using var limit = CancellationTokenSource.CreateLinkedTokenSource(ct);
                limit.CancelAfter(RequestLimit);
                result = await _link.GetAsync(limit.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                throw;
            }
            catch (OperationCanceledException)
            {
                // Too slow: the PC did not answer within the limit.
                result = new GpuFetchResult(GpuFetchStatus.Failed);
            }
            catch (Exception ex)
            {
                _log?.Invoke("gpu: info " + Reason(ex));
                result = new GpuFetchResult(GpuFetchStatus.Failed);
            }

            lock (_gate)
            {
                _answer = result;
                _answerAt = Environment.TickCount64;
            }

            return result;
        }
        finally
        {
            _fetchGate.Release();
        }
    }

    private async Task<UiGpuStatus> BuildReadyAsync(GpuInfo info)
    {
        LocalSnapshot local;
        lock (_gate)
        {
            local = _local;
        }

        var state = CurrentState;
        var busy = IsOn && IsLive(state) && _link.IsConnected && local.Busy && Fresh(local.Mtime);
        var byId = new Dictionary<string, LocalProgram>(StringComparer.Ordinal);
        foreach (var program in Fresh(local.Mtime) ? local.Programs : [])
        {
            byId[program.Id] = program;
        }

        var ports = new Dictionary<int, bool>();
        foreach (var program in info.Programs)
        {
            if (byId.TryGetValue(program.Id, out var entry) &&
                program.Running &&
                entry.Error != PortTaken &&
                entry.LocalPort is > 0 and <= 65535 &&
                !ports.ContainsKey(entry.LocalPort))
            {
                ports[entry.LocalPort] = false;
            }
        }

        var probes = ports.Keys.Select(async port =>
        {
            var open = await PortIsOpenAsync(port).ConfigureAwait(false);
            return (Port: port, Open: open);
        }).ToArray();
        if (probes.Length > 0)
        {
            foreach (var (port, open) in await Task.WhenAll(probes).ConfigureAwait(false))
            {
                ports[port] = open;
            }
        }

        var programs = new List<UiGpuProgram>(info.Programs.Count);
        foreach (var program in info.Programs)
        {
            byId.TryGetValue(program.Id, out var entry);
            var error = entry?.Error == PortTaken ? PortTaken : null;
            string? address = null;
            if (program.Running &&
                error is null &&
                entry is { LocalPort: > 0 and <= 65535 } &&
                ports.GetValueOrDefault(entry.LocalPort))
            {
                address = LocalPrefix + entry.LocalPort.ToString(CultureInfo.InvariantCulture);
            }

            var models = program.Models.Count > MaxModels ? program.Models.Take(MaxModels).ToList() : program.Models;
            programs.Add(new UiGpuProgram(
                program.Id, program.Name, program.Running, program.Web, models, address, error));
        }

        var cards = info.Gpus
            .Select(card => new UiGpuCard(card.Name, card.MemoryMB, card.UsedMB, card.BusyPercent))
            .ToList();
        return new UiGpuStatus(true, "ready", busy, cards, programs);
    }

    private async Task<bool> PortIsOpenAsync(int port)
    {
        if (PortProbe is not null)
        {
            try
            {
                return await PortProbe(port).ConfigureAwait(false);
            }
            catch
            {
                return false;
            }
        }

        try
        {
            using var client = new TcpClient();
            using var limit = new CancellationTokenSource(PortProbeTimeout);
            await client.ConnectAsync(IPAddress.Loopback, port, limit.Token).ConfigureAwait(false);
            return client.Connected;
        }
        catch (Exception ex) when (ex is SocketException or OperationCanceledException or ObjectDisposedException
                                       or IOException or ArgumentException)
        {
            return false;
        }
    }

    /// <summary>Reads gpu.json afresh; anything wrong with it means "not open yet".</summary>
    private void RefreshLocal()
    {
        var local = ReadLocal();
        lock (_gate)
        {
            _local = local;
        }
    }

    private LocalSnapshot ReadLocal()
    {
        try
        {
            var info = new FileInfo(LocalPath);
            if (!info.Exists || info.Length > MaxLocalBytes)
            {
                return LocalSnapshot.Empty;
            }

            using var stream = new FileStream(
                LocalPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            if (stream.Length > MaxLocalBytes)
            {
                return LocalSnapshot.Empty;
            }

            using var memory = new MemoryStream();
            var buffer = new byte[4096];
            int read;
            while ((read = stream.Read(buffer, 0, buffer.Length)) > 0)
            {
                if (memory.Length + read > MaxLocalBytes)
                {
                    return LocalSnapshot.Empty;
                }

                memory.Write(buffer, 0, read);
            }

            var text = Encoding.UTF8.GetString(memory.GetBuffer(), 0, (int)memory.Length);
            var parsed = ParseLocal(text);
            if (parsed is null)
            {
                return LocalSnapshot.Empty;
            }

            var mtime = File.GetLastWriteTimeUtc(LocalPath);
            var signature = string.Join(
                "\u001F",
                parsed.Value.Busy ? "1" : "0",
                mtime.Ticks.ToString(CultureInfo.InvariantCulture),
                string.Join(
                    "\u001E",
                    parsed.Value.Programs
                        .OrderBy(program => program.Id, StringComparer.Ordinal)
                        .Select(program => program.Id + ":" +
                                           program.LocalPort.ToString(CultureInfo.InvariantCulture) + ":" +
                                           (program.Error ?? string.Empty))));
            return new LocalSnapshot(parsed.Value.Busy, parsed.Value.Programs, mtime, signature);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException
                                       or ArgumentException or DecoderFallbackException)
        {
            return LocalSnapshot.Empty;
        }
    }

    private static (bool Busy, IReadOnlyList<LocalProgram> Programs)? ParseLocal(string text)
    {
        try
        {
            using var document = JsonDocument.Parse(text, new JsonDocumentOptions { MaxDepth = 16 });
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                return null;
            }

            var busy = false;
            if (root.TryGetProperty("busy", out var busyElement))
            {
                if (busyElement.ValueKind is not (JsonValueKind.True or JsonValueKind.False))
                {
                    return null;
                }

                busy = busyElement.GetBoolean();
            }

            if (root.TryGetProperty("on", out var onElement) &&
                onElement.ValueKind is not (JsonValueKind.True or JsonValueKind.False))
            {
                return null;
            }

            var programs = new List<LocalProgram>();
            if (root.TryGetProperty("programs", out var programsElement))
            {
                if (programsElement.ValueKind != JsonValueKind.Array)
                {
                    return null;
                }

                foreach (var entry in programsElement.EnumerateArray())
                {
                    if (entry.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    if (!entry.TryGetProperty("id", out var idElement) || idElement.ValueKind != JsonValueKind.String)
                    {
                        continue;
                    }

                    var id = idElement.GetString();
                    if (string.IsNullOrWhiteSpace(id))
                    {
                        continue;
                    }

                    var localPort = 0;
                    if (entry.TryGetProperty("localPort", out var portElement) &&
                        portElement.ValueKind != JsonValueKind.Null)
                    {
                        if (portElement.ValueKind != JsonValueKind.Number ||
                            !portElement.TryGetInt32(out localPort) ||
                            localPort is < 0 or > 65535)
                        {
                            continue;
                        }
                    }

                    string? error = null;
                    if (entry.TryGetProperty("error", out var errorElement) &&
                        errorElement.ValueKind != JsonValueKind.Null)
                    {
                        if (errorElement.ValueKind != JsonValueKind.String)
                        {
                            continue;
                        }

                        error = errorElement.GetString();
                    }

                    programs.Add(new LocalProgram(id, localPort, error));
                }
            }

            return (busy, programs);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>What an earlier link left behind doesn't count.</summary>
    private bool Fresh(DateTime? mtime) => mtime is not null && mtime.Value >= _link.StartedAt;

    private static bool TryLocalAddress(string? text, out string address)
    {
        address = string.Empty;
        if (text is null || !text.StartsWith(LocalPrefix, StringComparison.Ordinal))
        {
            return false;
        }

        var portText = text[LocalPrefix.Length..];
        if (portText.Length == 0 ||
            !int.TryParse(portText, NumberStyles.None, CultureInfo.InvariantCulture, out var port) ||
            port is < 1 or > 65535 ||
            !string.Equals(portText, port.ToString(CultureInfo.InvariantCulture), StringComparison.Ordinal))
        {
            return false;
        }

        address = LocalPrefix + port.ToString(CultureInfo.InvariantCulture);
        return true;
    }

    private void RaiseIfChanged(UiGpuStatus record)
    {
        var json = Serialize(record);
        lock (_gate)
        {
            if (_disposed || string.Equals(json, _lastRaised, StringComparison.Ordinal))
            {
                return;
            }

            _lastRaised = json;
        }

        try
        {
            Changed?.Invoke(this, record);
        }
        catch (Exception ex)
        {
            _log?.Invoke("gpu: status " + Reason(ex));
        }
    }

    private static string Serialize(UiGpuStatus record) => JsonSerializer.Serialize(record, HostJson.Options);

    private static bool IsLive(SessionState state)
        => state is SessionState.Ready or SessionState.Connecting or
            SessionState.Streaming or SessionState.KeepAlive;

    private static string DefaultFolder()
        => Path.GetDirectoryName(AntcloudLinkStatus.DefaultPath) ?? string.Empty;

    private static string Reason(Exception ex) => ex.GetType().Name + " 0x" + ex.HResult.ToString("X8");

    private static void CancelQuietly(CancellationTokenSource source)
    {
        try
        {
            source.Cancel();
        }
        catch (ObjectDisposedException)
        {
        }
    }
}
