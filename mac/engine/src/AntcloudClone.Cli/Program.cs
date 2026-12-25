using System.Text.Json;
using System.Text.Json.Serialization;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Api;
using AntcloudClone.Infrastructure.Client;
using AntcloudClone.Infrastructure.Socket;
using AntcloudClone.Infrastructure.Storage;
using AntcloudClone.Infrastructure.Tailscale;

// How long a PC that was given to us may take to start. Usually 1 to 2 minutes, but
// giving up early throws away a PC that may have taken a long wait in line to get.
var StartLimit = TimeSpan.FromMinutes(10);

var command = args.Length == 0 ? "help" : args[0].ToLowerInvariant();

var jsonOutput = new JsonSerializerOptions
{
    WriteIndented = true,
    Converters = { new JsonStringEnumConverter() }
};

string? Option(string name)
{
    var index = Array.IndexOf(args, name);
    return index >= 0 && index + 1 < args.Length ? args[index + 1] : null;
}

bool HasFlag(string name) => Array.IndexOf(args, name) >= 0;

using var cts = new CancellationTokenSource();
Console.CancelKeyPress += (_, e) =>
{
    e.Cancel = true;
    cts.Cancel();
};

try
{
    return command switch
    {
        "help" or "--help" or "-h" => Help(),
        "version" or "--version" => Version(),
        "doctor" => await DoctorAsync(HasFlag("--deep"), cts.Token),
        "login" => await LoginAsync(Option("--email"), Option("--phone"), Option("--password-env"), cts.Token),
        "logout" => await LogoutAsync(cts.Token),
        "me" => await MeAsync(cts.Token),
        "keepalive" => await KeepAliveAsync(Option("--preset"), Option("--minutes"), cts.Token),
        "connect" => await ConnectAsync(Option("--preset"), Option("--app"), Option("--client"), Option("--minutes"), HasFlag("--windowed"), cts.Token),
        _ => Unknown(command)
    };
}
catch (OperationCanceledException)
{
    Console.Error.WriteLine("Cancelled.");
    return 130;
}
catch (Exception ex)
{
    Console.Error.WriteLine("ERROR: " + Redactor.Redact(ex.Message));
    return 1;
}

static int Help()
{
    Console.WriteLine("""
AntcloudClone backend harness

Usage: AntcloudClone.Cli <command> [options]

Commands:
  doctor [--deep]                 Check token, client, service version, VPN, plan.
  login                           Sign in. Asks for everything it needs.
  login --email <email>           Sign in. Asks for the password without showing it
                                  (or set ANTCLOUD_PASSWORD, or --password-env NAME).
  login --phone <number>          Sign in with a code sent to your phone.
  logout                          Sign out and remove the saved sign-in from the Keychain.
  me                              Refresh the token and print plan details.
  keepalive [--preset p] [--minutes n]
                                  Start the VM and keep it alive without a streaming client.
  connect [--preset p] [--app a] [--client p] [--windowed] [--minutes n]
                                  Start, pair and launch the streaming client.

Presets: Custom, LowLatency, Balanced, Quality, FourKHdr, Competitive.
The stream window is found inside the app, or by --client.
Ctrl+C at any time stops the cloud PC and quits.
""");
    return 0;
}

static int Version()
{
    Console.WriteLine("AntcloudClone backend 0.1.0");
    return 0;
}

static int Unknown(string command)
{
    Console.Error.WriteLine($"Unknown command: {command}");
    return 2;
}

async Task<int> DoctorAsync(bool deep, CancellationToken ct)
{
    var tokens = new KeychainTokenStore();
    var clientPath = ResolveClientPath(null);
    ClientProbeResult? probe = null;
    if (clientPath is not null)
    {
        try
        {
            probe = await ClientProbe.InspectAsync(clientPath, ct);
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine("Client probe failed: " + Redactor.Redact(ex.Message));
        }
    }

    var api = CreateApi();
    ServiceVersion? service = null;
    MaintenanceStatus? maintenance = null;
    try
    {
        service = await api.GetVersionAsync(ct);
        maintenance = await api.GetMaintenanceAsync(ct);
    }
    catch (Exception ex)
    {
        Console.Error.WriteLine("Service check failed: " + Redactor.Redact(ex.Message));
    }

    bool hasToken;
    try
    {
        hasToken = await tokens.LoadRefreshTokenAsync(ct) is not null;
    }
    catch (Exception ex)
    {
        Console.Error.WriteLine("Token read failed: " + Redactor.Redact(ex.Message));
        hasToken = false;
    }

    PlanSnapshot? plan = null;
    if (deep && hasToken)
    {
        var controller = BuildController(api, new SocketIoSession(), clientPath, new KeychainTokenStore(), new SystemClock());
        try
        {
            plan = await controller.LoginWithRefreshAsync(ct);
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine("Login check failed: " + Redactor.Redact(ex.Message));
        }
    }

    var network = NetworkProbe.Inspect(NetworkProbe.Collect());
    var update = probe is not null && service is not null
        ? UpdateMonitor.Evaluate(service.Version, KnownVersions.Api, probe.FileVersion, KnownVersions.Client, true)
        : UpdateMonitor.Evaluate(null, KnownVersions.Api, null, KnownVersions.Client, true);

    var report = new
    {
        service,
        maintenance,
        tokenPresent = hasToken,
        plan,
        client = probe,
        clientPath,
        network,
        update,
        generatedAt = DateTimeOffset.UtcNow
    };

    Console.WriteLine(JsonSerializer.Serialize(report, jsonOutput));
    return 0;
}

async Task<int> LoginAsync(string? email, string? phone, string? passwordEnv, CancellationToken ct)
{
    if (string.IsNullOrWhiteSpace(email) && string.IsNullOrWhiteSpace(phone) && !Console.IsInputRedirected)
    {
        Console.Write("Antcloud email or phone number: ");
        var typed = Console.ReadLine()?.Trim();
        (email, phone) = typed?.Contains('@') == true ? (typed, (string?)null) : ((string?)null, typed);
    }

    if (string.IsNullOrWhiteSpace(email) == string.IsNullOrWhiteSpace(phone))
    {
        Console.Error.WriteLine("Use either --email or --phone.");
        return 2;
    }

    var controller = BuildController(CreateApi(), new SocketIoSession(), null, new KeychainTokenStore(), new SystemClock());
    PlanSnapshot plan;
    if (!string.IsNullOrWhiteSpace(phone))
    {
        if (Console.IsInputRedirected)
        {
            Console.Error.WriteLine("Run this in a terminal window, so the code can be typed in.");
            return 2;
        }

        await controller.SendOtpAsync(phone, ct);
        var code = ReadHidden("Code: ", ct);
        if (string.IsNullOrWhiteSpace(code))
        {
            Console.Error.WriteLine("No code entered.");
            return 2;
        }

        plan = await controller.LoginWithOtpAsync(phone, code.Trim(), ct);
    }
    else
    {
        var password = Environment.GetEnvironmentVariable(
            string.IsNullOrWhiteSpace(passwordEnv) ? "ANTCLOUD_PASSWORD" : passwordEnv);
        if (string.IsNullOrEmpty(password))
        {
            if (Console.IsInputRedirected)
            {
                Console.Error.WriteLine("Run this in a terminal window, so the password can be typed in.");
                return 2;
            }

            password = ReadHidden("Password: ", ct);
        }

        if (string.IsNullOrEmpty(password))
        {
            Console.Error.WriteLine("No password entered.");
            return 2;
        }

        plan = await controller.LoginAsync(email!, password, ct);
    }

    Console.WriteLine("Signed in. The sign-in is saved in your Mac's Keychain.");
    Console.WriteLine(JsonSerializer.Serialize(plan, jsonOutput));
    return 0;
}

async Task<int> LogoutAsync(CancellationToken ct)
{
    var controller = BuildController(CreateApi(), new SocketIoSession(), null, new KeychainTokenStore(), new SystemClock());
    await controller.LogoutAsync(ct);
    Console.WriteLine("Signed out.");
    return 0;
}

static string ReadHidden(string prompt, CancellationToken ct)
{
    Console.Write(prompt);
    var typed = new System.Text.StringBuilder();
    while (true)
    {
        // Polling keeps Ctrl+C working while nothing is typed.
        while (!Console.KeyAvailable)
        {
            ct.ThrowIfCancellationRequested();
            Thread.Sleep(20);
        }

        var key = Console.ReadKey(intercept: true);
        if (key.Key == ConsoleKey.Enter)
        {
            Console.WriteLine();
            return typed.ToString();
        }

        if (key.Key == ConsoleKey.Backspace)
        {
            typed.Length = Math.Max(0, typed.Length - 1);
        }
        else if (!char.IsControl(key.KeyChar))
        {
            typed.Append(key.KeyChar);
        }
    }
}

async Task<int> MeAsync(CancellationToken ct)
{
    var api = CreateApi();
    var controller = BuildController(api, new SocketIoSession(), ResolveClientPath(null), new KeychainTokenStore(), new SystemClock());
    var plan = await controller.LoginWithRefreshAsync(ct);
    Console.WriteLine(JsonSerializer.Serialize(plan, jsonOutput));
    return 0;
}

async Task<int> KeepAliveAsync(string? preset, string? minutesRaw, CancellationToken ct)
{
    var settings = ParsePreset(preset);
    var minutes = int.TryParse(minutesRaw, out var parsed) ? Math.Max(1, parsed) : 5;
    var api = CreateApi();
    var socket = new SocketIoSession();
    var controller = BuildController(api, socket, ResolveClientPath(null), new KeychainTokenStore(), new SystemClock());
    BindOutput(controller);
    using var heartbeat = new Timer(_ =>
    {
        if (controller.Snapshot.State is SessionState.Booting or SessionState.KeepAlive)
        {
            Console.WriteLine($"[{DateTime.Now:HH:mm:ss}]   . connection {(socket.IsConnected ? "open" : "closed")}, last heartbeat {socket.SinceHeartbeat?.TotalSeconds.ToString("0") ?? "never"} s ago");
        }
    }, null, TimeSpan.FromSeconds(15), TimeSpan.FromSeconds(15));

    await controller.LoginWithRefreshAsync(ct);
    try
    {
        await controller.StartAsync(new StartSessionOptions { Settings = settings, KeepAlive = true }, ct);

        if (!await WaitForStateAsync(controller, s => s is SessionState.KeepAlive or SessionState.Error, StartLimit, ct))
        {
            Console.Error.WriteLine("Timed out waiting for the cloud PC to become ready.");
            return 1;
        }

        if (controller.Snapshot.State == SessionState.Error)
        {
            Console.Error.WriteLine("ERROR: " + Redactor.Redact(controller.Snapshot.Error));
            return 1;
        }

        Console.WriteLine($"The cloud PC is on, and stays on for {minutes} minutes. Plan minutes left: {controller.Snapshot.TimeLeftMinutes?.ToString() ?? "unknown"}.");
        await Task.Delay(TimeSpan.FromMinutes(minutes), ct);
        return 0;
    }
    finally
    {
        await StopPcAsync(controller);
    }
}

async Task<int> ConnectAsync(string? preset, string? app, string? clientArg, string? minutesRaw, bool windowed, CancellationToken ct)
{
    var settings = ParsePreset(preset);
    if (windowed)
    {
        settings = settings with { DisplayMode = DisplayMode.Windowed };
    }
    var clientPath = ResolveClientPath(clientArg);
    if (clientPath is null)
    {
        Console.Error.WriteLine("Streaming client not found. Use --client or ANTCLOUD_CLIENT_PATH.");
        return 2;
    }

    var appName = string.IsNullOrWhiteSpace(app) ? "Desktop" : app;
    var api = CreateApi();
    var controller = BuildController(api, new SocketIoSession(), clientPath, new KeychainTokenStore(), new SystemClock(), appName);
    BindOutput(controller);

    await controller.LoginWithRefreshAsync(ct);
    try
    {
        await controller.StartAsync(new StartSessionOptions { Settings = settings }, ct);

        if (!await WaitForStateAsync(controller, s => s is SessionState.Ready or SessionState.Error, StartLimit, ct))
        {
            Console.Error.WriteLine("Timed out waiting for the cloud PC to become ready.");
            return 1;
        }

        if (controller.Snapshot.State == SessionState.Error)
        {
            Console.Error.WriteLine("ERROR: " + Redactor.Redact(controller.Snapshot.Error));
            return 1;
        }

        await controller.ConnectAsync(settings, ct);
        Console.WriteLine("Streaming. Press Ctrl+C to stop.");

        var autoStop = int.TryParse(minutesRaw, out var minutes) && minutes > 0
            ? DateTimeOffset.UtcNow.AddMinutes(minutes)
            : DateTimeOffset.MaxValue;

        while (controller.Snapshot.State is SessionState.Streaming or SessionState.Connecting &&
               DateTimeOffset.UtcNow < autoStop)
        {
            await Task.Delay(500, ct);
        }

        if (controller.Snapshot.State != SessionState.Error)
        {
            return 0;
        }

        Console.Error.WriteLine("ERROR: " + Redactor.Redact(controller.Snapshot.Error));
        return 1;
    }
    finally
    {
        await StopPcAsync(controller);
    }
}

static void BindOutput(SessionController controller)
{
    var lastState = controller.Snapshot.State;
    var lastTimeLeft = controller.Snapshot.TimeLeftMinutes;
    var lastAttempt = controller.Snapshot.QueueAttempt;
    var lastResult = controller.Snapshot.QueueLastResult;
    controller.SnapshotChanged += (_, snapshot) =>
    {
        if (snapshot.QueueAttempt != lastAttempt || snapshot.QueueLastResult != lastResult)
        {
            lastAttempt = snapshot.QueueAttempt;
            lastResult = snapshot.QueueLastResult;
            if (lastResult is not null)
            {
                Console.WriteLine($"[{DateTime.Now:HH:mm:ss}] In line: {lastResult} (try {lastAttempt ?? 0})");
            }
        }

        if (snapshot.State != lastState || snapshot.TimeLeftMinutes != lastTimeLeft)
        {
            lastState = snapshot.State;
            lastTimeLeft = snapshot.TimeLeftMinutes;
            Console.WriteLine($"[{DateTime.Now:HH:mm:ss}] {snapshot.State}" +
                              (snapshot.TimeLeftMinutes.HasValue ? $" timeLeft={snapshot.TimeLeftMinutes}m" : string.Empty) +
                              (snapshot.QueuePosition.HasValue ? $" queue={snapshot.QueuePosition}" : string.Empty) +
                              (string.IsNullOrWhiteSpace(snapshot.Error) ? string.Empty : $" error={Redactor.Redact(snapshot.Error)}"));
        }
    };

    controller.Diagnostic += (_, message) => Console.WriteLine($"[{DateTime.Now:HH:mm:ss}]   . {Redactor.Redact(message)}");
    controller.TimeLeftWarning += (_, minutes) => Console.WriteLine($"[{DateTime.Now:HH:mm:ss}] WARNING: {minutes} minutes left.");

    var lastLatency = double.NaN;
    controller.StreamStatusChanged += (_, status) =>
    {
        if (status.LatencyMs.HasValue && Math.Abs(status.LatencyMs.Value - lastLatency) > 5)
        {
            lastLatency = status.LatencyMs.Value;
            Console.WriteLine($"[{DateTime.Now:HH:mm:ss}] stream latency={status.LatencyMs}ms fps={status.IncomingFps} bitrate={status.BitrateKbps}");
        }
    };
}

static async Task<bool> WaitForStateAsync(SessionController controller, Func<SessionState, bool> predicate, TimeSpan limit, CancellationToken ct)
{
    var until = DateTimeOffset.UtcNow + limit;
    while (DateTimeOffset.UtcNow < until)
    {
        var snapshot = controller.Snapshot;
        if (predicate(snapshot.State))
        {
            return true;
        }

        // Waiting in Antcloud's line can take long and is not a failure,
        // so the limit only counts once a PC has been given.
        if (snapshot.QueuePosition.HasValue)
        {
            until = DateTimeOffset.UtcNow + limit;
        }

        await Task.Delay(200, ct);
    }

    return predicate(controller.Snapshot.State);
}

// Never takes the Ctrl+C token: the PC has to be stopped especially then.
static async Task StopPcAsync(SessionController controller)
{
    Console.WriteLine("Stopping the cloud PC...");
    try
    {
        await controller.StopAsync(CancellationToken.None);
        Console.WriteLine("Stopped.");
    }
    catch (Exception ex)
    {
        Console.Error.WriteLine("Could not confirm that the cloud PC stopped: " + Redactor.Redact(ex.Message));
    }
}

static AntcloudApiClient CreateApi()
{
    var http = new HttpClient { Timeout = TimeSpan.FromSeconds(30) };
    return new AntcloudApiClient(http);
}

static SessionController BuildController(
    IAntcloudApi api,
    ISocketSession socket,
    string? clientPath,
    ITokenStore tokens,
    IClock clock,
    string appName = "Desktop")
{
    IClientLauncher launcher = clientPath is null
        ? new NoClientLauncher()
        : new QtClientLauncher(clientPath);
    return new SessionController(api, socket, launcher, tokens, clock, new SessionControllerOptions { AppName = appName },
        addressResolver: new TailscaleVmAddressResolver(new TailscaleLocator()));
}

static StreamSettings ParsePreset(string? preset)
{
    if (string.IsNullOrWhiteSpace(preset))
    {
        return StreamPresets.Create(StreamPreset.Balanced);
    }

    if (!Enum.TryParse<StreamPreset>(preset, ignoreCase: true, out var parsed))
    {
        throw new ArgumentException($"Unknown preset '{preset}'. Use Custom, LowLatency, Balanced, Quality, FourKHdr or Competitive.");
    }

    return StreamPresets.Create(parsed);
}

static string? ResolveClientPath(string? explicitPath)
{
    var candidates = new List<string>();
    if (!string.IsNullOrWhiteSpace(explicitPath))
    {
        candidates.Add(explicitPath);
    }

    candidates.AddRange(QtClientLocator.DefaultCandidates());
    return QtClientLocator.Find(candidates);
}

internal sealed class NoClientLauncher : IClientLauncher
{
    public string ClientPath => string.Empty;

    public Task<IClientProcess> LaunchAsync(string vmIp, string appName, StreamSettings settings, int pin, bool hidden, CancellationToken ct = default)
        => throw new InvalidOperationException("Streaming client is not configured.");

    public IClientProcess? TryAttachRunning() => null;

    public void KillRunningClients()
    {
        // The CLI does not own a streaming client.
    }
}
