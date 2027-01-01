using System.Text.Json;

namespace AntcloudClone.Infrastructure.Host;

public sealed class UiStreamSettings
{
    public string Preset { get; set; } = "Balanced";
    public string Resolution { get; set; } = "P1080";
    public string AspectRatio { get; set; } = "R16x9";
    public int CustomWidth { get; set; } = 1920;
    public int CustomHeight { get; set; } = 1080;
    public int Fps { get; set; } = 60;
    public int BitrateKbps { get; set; } = 20000;
    public string Codec { get; set; } = "Auto";
    public string Decoder { get; set; } = "Auto";
    public bool Hdr { get; set; }
    public bool Yuv444 { get; set; }
    public string Audio { get; set; } = "Stereo";
    public bool AudioOnHost { get; set; }
    public string DisplayMode { get; set; } = "Fullscreen";
    public bool Vsync { get; set; }
    public bool FramePacing { get; set; } = true;
    public int PacketSize { get; set; } = 1392;
    public int MinimumLatencyMs { get; set; } = 5;
    public string CaptureSystemKeys { get; set; } = "Fullscreen";
    public bool KeepAwake { get; set; } = true;
    public bool QuitAfter { get; set; }
    public bool MuteOnFocusLoss { get; set; } = true;
    public bool BackgroundGamepad { get; set; }
    public bool MultiController { get; set; } = true;
    public bool AbsoluteMouse { get; set; } = true;
    public bool MouseButtonsSwap { get; set; }
    public bool TouchscreenTrackpad { get; set; } = true;
    public bool GameOptimizations { get; set; } = true;
    public bool ReverseScrollDirection { get; set; }
    public bool SwapGamepadButtons { get; set; }
    /// <summary>The left Command key works as Ctrl for shortcuts on the cloud PC.</summary>
    public bool CommandShortcuts { get; set; } = true;
    public bool NightMode { get; set; }
    public bool ShowPerformanceOverlay { get; set; }
    public bool AutoPair { get; set; } = true;
    public bool AutoFallback { get; set; } = true;
    public bool RecommendProfile { get; set; } = true;
    /// <summary>Lowers the picture by itself for a while when the connection stays weak. Off: only offers.</summary>
    public bool AutoQuality { get; set; }
    // UI preferences that live in the same persisted settings file.
    public bool OpenAtLogin { get; set; } = true;
    public bool Preflight { get; set; } = true;
    public bool ResumePreset { get; set; } = true;
    public bool ConfirmStop { get; set; }
    public bool ReduceMotion { get; set; }
    public int RecordFps { get; set; } = 60;
    public int RecordBitrateKbps { get; set; } = 20000;
    public bool RecordHardware { get; set; } = true;
    public bool RecordSystemAudio { get; set; } = true;
    public bool RecordMic { get; set; } = true;
    public string ScreenshotFormat { get; set; } = "PNG";
    /// <summary>Save the last 30, 60 or 120 seconds of the stream from memory.</summary>
    public bool InstantReplay { get; set; }
    public int InstantReplaySeconds { get; set; } = 60;
    /// <summary>What Ctrl+F9 does to the VM: "Ask", "Keep" or "Stop".</summary>
    public string LeaveAction { get; set; } = "Ask";
    /// <summary>Two-way text clipboard sync with the VM agent.</summary>
    // Off until the person turns it on: it sends everything they copy, passwords too.
    public bool ClipboardSync { get; set; }
    /// <summary>Send this PC's microphone to the cloud PC while a stream is on screen.</summary>
    public bool MicOn { get; set; }
    /// <summary>Bring files from the cloud PC's To Mac folder to this Mac.</summary>
    public bool FilesFromPc { get; set; } = true;
    /// <summary>Let this Mac reach the programs on the cloud PC's graphics card through the link.</summary>
    public bool GpuShare { get; set; }
}

public sealed class UiRecordingRequest
{
    public int? Width { get; set; }
    public int? Height { get; set; }
    public int? Fps { get; set; }
    public int? BitrateKbps { get; set; }
    public bool? Hardware { get; set; }
    public bool? IncludeMic { get; set; }
    public bool? IncludeSystemAudio { get; set; }
    public string? ScreenshotFormat { get; set; }
}

public sealed class UiRecordingStatus
{
    /// <summary>The warning of a recording that ended by itself.</summary>
    public const string StoppedForRoom = "The recording stopped because this Mac is almost out of space.";

    public string State { get; set; } = "Idle";
    public string? FilePath { get; set; }
    public long ElapsedMs { get; set; }
    public int Width { get; set; }
    public int Height { get; set; }
    public int Fps { get; set; }
    public int BitrateKbps { get; set; }
    public bool Hardware { get; set; }
    public string Audio { get; set; } = "none";
    public string? Warning { get; set; }
    public string? Error { get; set; }
    public double ProcessCpuPercent { get; set; }
    public long WorkingSetBytes { get; set; }
    public long DiskFreeBytes { get; set; }
    /// <summary>Size of the video so far, 0 when unknown.</summary>
    public long FileBytes { get; set; }
}

public sealed class UiScreenshotResult
{
    public bool Ok { get; set; }
    public string? Path { get; set; }
    public string? Error { get; set; }
}

public sealed class UiPlan
{
    public string? AccountName { get; set; }
    public string? AccountLastName { get; set; }
    public string? AccountEmail { get; set; }
    public string? AccountLocation { get; set; }
    public bool EmailVerified { get; set; }
    public bool AccountInactive { get; set; }
    public long? VmId { get; set; }
    public string PlanName { get; set; } = "Unknown plan";
    public string? SubscriptionStatus { get; set; }
    public string? RenewDate { get; set; }
    public int TotalMinutes { get; set; }
    public int UsedMinutes { get; set; }
    public int LeftMinutes { get; set; }
    public int DaysLeft { get; set; }
    public bool IsNightPlan { get; set; }
    public bool IsBasic { get; set; }
    public bool IsPaid { get; set; }
}

public sealed class UiSessionSnapshot
{
    public string State { get; set; } = "LoggedOut";
    public string? VmIp { get; set; }
    public int? QueuePosition { get; set; }
    /// <summary>Automatic capacity probes run so far while waiting.</summary>
    public int? QueueAttempt { get; set; }
    /// <summary>When the next automatic probe is due (ISO-8601).</summary>
    public string? QueueNextAttemptAt { get; set; }
    /// <summary>Last probe result, e.g. "all hosts busy".</summary>
    public string? QueueLastResult { get; set; }
    public int? TimeLeftMinutes { get; set; }
    /// <summary>When the PC began booting, ISO-8601, or null while it is off.</summary>
    public string? OnSince { get; set; }
    public string? Error { get; set; }
    public bool KeepAliveEnabled { get; set; }
    public bool ReconnectOffered { get; set; }
    /// <summary>The stream was hidden by Ctrl+F9 and the user must choose keep or stop.</summary>
    public bool LeavePrompt { get; set; }
    /// <summary>The held VM has no stream attached and may shut down within about a minute.</summary>
    public bool HoldAtRisk { get; set; }
    /// <summary>A start is waiting for the previous session to release its lease.</summary>
    public bool StartWaits { get; set; }
    /// <summary>Only the small hidden stream is holding the PC while it is kept on.</summary>
    public bool HoldIsSmall { get; set; }
    /// <summary>No stream is open at all, not even a hidden one: only the app keeps the PC on.</summary>
    public bool HoldHasNoStream { get; set; }
    /// <summary>The stream window is the small floating watching window.</summary>
    public bool MiniStream { get; set; }
    /// <summary>Why the last stream ended: no-video, weak-network, host, encoder, lost, unreachable or format.</summary>
    public string? StreamFailure { get; set; }
    public string? UpdatedAt { get; set; }
}

public sealed class UiStreamStatus
{
    public double? IncomingFps { get; set; }
    public double? DecodingFps { get; set; }
    public double? LatencyMs { get; set; }
    public double? LatencyVarianceMs { get; set; }
    public int? BitrateKbps { get; set; }
    public int? AudioChannels { get; set; }
    public int? VideoWidth { get; set; }
    public int? VideoHeight { get; set; }
    public int? VideoFps { get; set; }
    public bool FirstVideoPacket { get; set; }
    public int? ConnectionStatus { get; set; }
    public double? PingMs { get; set; }
    public int? NetworkKbps { get; set; }
    public double? NetworkDropPercent { get; set; }
    public double? JitterDropPercent { get; set; }
    public double? DecodeTimeMs { get; set; }
}

public sealed class UiStreamQuality
{
    /// <summary>The connection stayed weak for 20 seconds and the user has not answered.</summary>
    public bool Offer { get; set; }
    /// <summary>This stream runs at a lowered bitrate until the next connect.</summary>
    public bool Lowered { get; set; }
    /// <summary>The lowered bitrate, or null when not lowered.</summary>
    public int? BitrateKbps { get; set; }
    /// <summary>The bitrate in the user's settings.</summary>
    public int CeilingKbps { get; set; }
    /// <summary>Recording is on, so the offer has no lowering button.</summary>
    public bool Recording { get; set; }
}

public sealed record UiHeldSpan(DateTimeOffset Start, DateTimeOffset End);

public sealed class UiSessionRecord
{
    public string Id { get; set; } = string.Empty;
    public string Start { get; set; } = string.Empty;
    public int Minutes { get; set; }
    public int Held { get; set; }
    [System.Text.Json.Serialization.JsonIgnore(Condition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull)]
    public UiHeldSpan[]? HeldSpans { get; set; }
    public string Ended { get; set; } = "you";
    public string Kind { get; set; } = "stream";

    /// <summary>Bytes the stream pulled down during this session (metered).</summary>
    public long BytesDown { get; set; }

    /// <summary>Bytes the stream pushed up during this session (metered).</summary>
    public long BytesUp { get; set; }

    /// <summary>Average ping across the session; null when none was measured.</summary>
    public int? AvgPingMs { get; set; }

    /// <summary>Stream settings in force for this session.</summary>
    public UiSessionSettings? Settings { get; set; }

    /// <summary>Mapped error code when the session ended badly; null when clean.</summary>
    public string? Error { get; set; }
}

/// <summary>The handful of stream settings worth keeping beside a finished session.</summary>
public sealed class UiSessionSettings
{
    public string Resolution { get; set; } = string.Empty;
    public int Fps { get; set; }
    public int BitrateKbps { get; set; }
    public string Codec { get; set; } = string.Empty;
    public int PacketSize { get; set; }
    public bool Yuv444 { get; set; }
    public bool Hdr { get; set; }
}

public sealed class UiLogLine
{
    public string? T { get; set; }
    public string Level { get; set; } = "info";
    public string Msg { get; set; } = string.Empty;
}

public sealed class UiMachine
{
    public string Name { get; set; } = "Unknown";
    public string Region { get; set; } = "Unknown";
    public int RttMs { get; set; }
    public string Ip { get; set; } = "—";
    public string Spec { get; set; } = "Unknown";
}

public sealed class UiCaps
{
    public bool H264 { get; set; }
    public bool Hevc { get; set; }
    public bool Av1 { get; set; }
    public bool Hdr { get; set; }
    public bool Yuv444 { get; set; }
    public int MaxFps { get; set; }
    public int MaxWidth { get; set; }
}

public sealed class UiClient
{
    public string Version { get; set; } = "Unknown";
    public string Path { get; set; } = "Unknown";
    public string Hash { get; set; } = "—";
}

public sealed class UiEnvironment
{
    public UiMachine? Machine { get; set; }
    public UiCaps? Caps { get; set; }
    public UiClient? Client { get; set; }
    public string? LauncherVersion { get; set; }
    public string? LatestVersion { get; set; }
    public int? UpdateProgress { get; set; }
    public bool Updating { get; set; }
    public string? Maintenance { get; set; }
    public string? MaintenanceMessage { get; set; }
    public string? MaintenanceStartTime { get; set; }
    public bool? MaintenanceShowOnApp { get; set; }
    public bool? WindowsTest { get; set; }
    public string? ServerTime { get; set; }
}

public sealed class UiDiagnostics
{
    public string GeneratedAt { get; set; } = string.Empty;
    public List<UiLogLine> Lines { get; set; } = new();
    public string Text { get; set; } = string.Empty;
}

public sealed class UiUpdateDownload
{
    public bool Ok { get; set; }
    public string? Path { get; set; }
    public string? Error { get; set; }
}

public sealed class UiDiagnosticsExport
{
    public bool Ok { get; set; }
    public string? Path { get; set; }
    public string? Error { get; set; }
}

public sealed class UiUpdateCheck
{
    public bool Available { get; set; }

    /// <summary>
    /// Advertised launcher/app version. Only set when <see cref="Available"/> is
    /// true, so the UI's blocking gate cannot render on a schema-only bump.
    /// </summary>
    public string? LatestVersion { get; set; }

    public string? DownloadUrl { get; set; }
    public string? Error { get; set; }
    public string? Sha256 { get; set; }
    public int? Progress { get; set; }
}

public sealed class UiClipboardResult
{
    public bool Ok { get; set; }
    public string? Message { get; set; }
}

public sealed class UiScheduleState
{
    public bool Enabled { get; set; }
    public string Mode { get; set; } = "once";
    /// <summary>Local wall-clock time, HH:mm.</summary>
    public string Time { get; set; } = "20:00";
    /// <summary>Local date YYYY-MM-DD when Mode is "once".</summary>
    public string? Date { get; set; }
    /// <summary>Days of the week, 0 = Sunday through 6 = Saturday, when Mode is "weekly".</summary>
    public int[] Days { get; set; } = Array.Empty<int>();
    public int LeadMinutes { get; set; } = 10;
    public int UnusedMinutes { get; set; } = 20;
    /// <summary>ISO-8601 with local offset, null when off, ended or no day is picked.</summary>
    public string? NextStartAt { get; set; }
    /// <summary>ISO-8601 with local offset, null when off, ended or no day is picked.</summary>
    public string? NextReadyAt { get; set; }
    /// <summary>The PC that is on now was started by the timer and nobody has used it yet.</summary>
    public bool StartedByTimer { get; set; }
}

public interface INovaEventSink
{
    void Emit(string eventName, object? payload);
}

public interface INativeShell
{
    void OpenPlans();
    void OpenSignup();
    void OpenSupport();
    void OpenUpdate();
    void OpenLinkSignIn(string url);
    /// <summary>Windows' own page for microphone access, or for choosing the microphone.</summary>
    void OpenMicSettings(bool access);
    /// <summary>Bring the stream window in front of this app.</summary>
    void ShowStream();
    /// <summary>Opens the folder of a file with the file selected.</summary>
    void ShowInFolder(string path);
    void Minimize();
    void Maximize();
    void Close();
    Task<UiClipboardResult> PasteClipboardAsync(string? text, CancellationToken ct = default);
    /// <summary>Shows a system notification. False when the system did not accept it.</summary>
    Task<bool> NotifyAsync(string kind, CancellationToken ct = default) => Task.FromResult(DesktopAlerts.Show(kind));

    /// <summary>Shows a system notification with the given words. Falls back to the fixed words for the kind.</summary>
    Task<bool> NotifyAsync(string kind, string title, string body, CancellationToken ct = default)
        => NotifyAsync(kind, ct);
}

public sealed class NovaBridgeException : Exception
{
    public NovaBridgeException(string code, string message) : base(message)
    {
        Code = code;
    }

    public string Code { get; }
}

public static class HostJson
{
    public static readonly JsonSerializerOptions Options = new(JsonSerializerDefaults.Web)
    {
        PropertyNameCaseInsensitive = true
    };
}
