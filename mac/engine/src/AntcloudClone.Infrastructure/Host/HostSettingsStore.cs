using System.Reflection;
using System.Text.Json;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;

namespace AntcloudClone.Infrastructure.Host;

public sealed class HostSettingsStore
{
    private static readonly PropertyInfo[] SettingsProperties = typeof(UiStreamSettings)
        .GetProperties(BindingFlags.Public | BindingFlags.Instance)
        .Where(property => property.CanWrite)
        .ToArray();

    private readonly string _path;
    private readonly object _gate = new();
    private UiStreamSettings _current;

    /// <summary>Raised after a change has been saved successfully.</summary>
    public event EventHandler<UiStreamSettings>? Changed;

    public HostSettingsStore(string? path = null)
    {
        _path = path ?? AppPaths.Data("settings.json");
        _current = Load();
    }

    public UiStreamSettings Current
    {
        get
        {
            lock (_gate)
            {
                return Clone(_current);
            }
        }
    }

    public void Set(UiStreamSettings settings)
    {
        ArgumentNullException.ThrowIfNull(settings);
        UiStreamSettings snapshot;
        lock (_gate)
        {
            var candidate = Clone(settings);
            Normalize(candidate);
            Save(candidate);
            _current = candidate;
            snapshot = Clone(candidate);
        }

        Changed?.Invoke(this, snapshot);
    }

    public void ApplyPatch(JsonElement patch)
    {
        if (patch.ValueKind != JsonValueKind.Object)
        {
            return;
        }

        UiStreamSettings snapshot;
        lock (_gate)
        {
            var previous = _current;
            var candidate = Clone(_current);
            var setsPreset = ApplyObject(patch, candidate);
            Normalize(candidate);

            if (!setsPreset && PresetControlledFieldChanged(previous, candidate))
            {
                candidate.Preset = "Custom";
            }

            Save(candidate);
            _current = candidate;
            snapshot = Clone(candidate);
        }

        Changed?.Invoke(this, snapshot);
    }

    public void ApplyPreset(string preset)
    {
        if (!Enum.TryParse<StreamPreset>(preset, ignoreCase: true, out var parsed) ||
            !Enum.IsDefined(parsed))
        {
            return;
        }

        UiStreamSettings snapshot;
        lock (_gate)
        {
            var candidate = Clone(_current);
            if (parsed == StreamPreset.Custom)
            {
                candidate.Preset = "Custom";
            }
            else
            {
                var core = StreamPresets.Create(parsed);
                candidate.Preset = parsed.ToString();
                candidate.Resolution = core.Resolution.ToString();
                candidate.Fps = core.Fps;
                candidate.BitrateKbps = core.BitrateKbps;
                candidate.Codec = core.Codec.ToString();
                candidate.Decoder = core.Decoder.ToString();
                candidate.Vsync = core.VSync;
                candidate.FramePacing = core.FramePacing;
                candidate.Hdr = core.Hdr;
                candidate.Yuv444 = core.Yuv444;
            }

            Normalize(candidate);
            Save(candidate);
            _current = candidate;
            snapshot = Clone(candidate);
        }

        Changed?.Invoke(this, snapshot);
    }

    public StreamSettings ToCore() => HostStreamSettingsMapper.ToCore(Current);

    private UiStreamSettings Load()
    {
        try
        {
            if (!File.Exists(_path))
            {
                return new UiStreamSettings();
            }

            var json = File.ReadAllText(_path);
            try
            {
                using var document = JsonDocument.Parse(json);
                if (document.RootElement.ValueKind != JsonValueKind.Object)
                {
                    SaveBadCopy();
                    return new UiStreamSettings();
                }

                var loaded = new UiStreamSettings();
                ApplyObject(document.RootElement, loaded);
                Normalize(loaded);
                return loaded;
            }
            catch (JsonException)
            {
                SaveBadCopy();
                return new UiStreamSettings();
            }
        }
        catch
        {
            // An unreadable file must not prevent startup; defaults are safe.
            return new UiStreamSettings();
        }
    }

    private void SaveBadCopy()
    {
        try
        {
            File.Copy(_path, _path + ".bad", overwrite: true);
        }
        catch
        {
            // Preserving the bad file is best effort; defaults still apply.
        }
    }

    private static bool ApplyObject(JsonElement source, UiStreamSettings target)
    {
        var presetApplied = false;
        foreach (var property in source.EnumerateObject())
        {
            var targetProperty = SettingsProperties.FirstOrDefault(candidate =>
                string.Equals(candidate.Name, property.Name, StringComparison.OrdinalIgnoreCase));
            if (targetProperty is null)
            {
                continue;
            }

            if (!TryDeserialize(property.Value, targetProperty.PropertyType, out var value))
            {
                continue;
            }

            targetProperty.SetValue(target, value);
            if (string.Equals(targetProperty.Name, nameof(UiStreamSettings.Preset), StringComparison.Ordinal))
            {
                presetApplied = true;
            }
        }

        return presetApplied;
    }

    private static bool TryDeserialize(JsonElement element, Type type, out object? value)
    {
        value = null;
        if (element.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined)
        {
            return false;
        }

        try
        {
            value = JsonSerializer.Deserialize(element.GetRawText(), type, HostJson.Options);
            return value is not null;
        }
        catch (JsonException)
        {
            return false;
        }
        catch (NotSupportedException)
        {
            return false;
        }
        catch (InvalidOperationException)
        {
            return false;
        }
    }

    private static void Normalize(UiStreamSettings settings)
    {
        // A number can be valid JSON but impossible for the stream launcher.
        var defaults = new UiStreamSettings();
        if (settings.Fps is < 10 or > 480) settings.Fps = defaults.Fps;
        if (settings.BitrateKbps is < 500 or > 500000) settings.BitrateKbps = defaults.BitrateKbps;
        if (settings.MinimumLatencyMs is < 0 or > 50) settings.MinimumLatencyMs = defaults.MinimumLatencyMs;
        if (settings.CustomWidth <= 0) settings.CustomWidth = defaults.CustomWidth;
        if (settings.CustomHeight <= 0) settings.CustomHeight = defaults.CustomHeight;
        settings.PacketSize = HostStreamSettingsMapper.NormalizePacketSize(settings.PacketSize);
        settings.InstantReplaySeconds = settings.InstantReplaySeconds is 30 or 60 or 120
            ? settings.InstantReplaySeconds
            : 60;
    }

    private static bool PresetControlledFieldChanged(UiStreamSettings before, UiStreamSettings after)
        => !string.Equals(before.Resolution, after.Resolution, StringComparison.Ordinal) ||
           before.Fps != after.Fps ||
           before.BitrateKbps != after.BitrateKbps ||
           !string.Equals(before.Codec, after.Codec, StringComparison.Ordinal) ||
           !string.Equals(before.Decoder, after.Decoder, StringComparison.Ordinal) ||
           before.Vsync != after.Vsync ||
           before.FramePacing != after.FramePacing ||
           before.Hdr != after.Hdr ||
           before.Yuv444 != after.Yuv444;

    private void Save(UiStreamSettings settings)
    {
        var directory = Path.GetDirectoryName(_path);
        var tempPath = Path.Combine(
            directory ?? string.Empty,
            "." + Path.GetFileName(_path) + "." + Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            if (!string.IsNullOrEmpty(directory))
            {
                Directory.CreateDirectory(directory);
            }

            var json = JsonSerializer.Serialize(settings, HostJson.Options);
            File.WriteAllText(tempPath, json);
            if (File.Exists(_path))
            {
                File.Replace(tempPath, _path, null, ignoreMetadataErrors: true);
            }
            else
            {
                File.Move(tempPath, _path);
            }
        }
        catch (Exception ex)
        {
            TryDelete(tempPath);
            throw new NovaBridgeException(
                "settingsNotSaved",
                "Settings could not be saved to disk: " + ex.Message);
        }
    }

    private static void TryDelete(string path)
    {
        try
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
        catch
        {
            // Cleanup of the temporary file is best effort.
        }
    }

    private static UiStreamSettings Clone(UiStreamSettings value) => new()
    {
        Preset = value.Preset,
        Resolution = value.Resolution,
        AspectRatio = value.AspectRatio,
        CustomWidth = value.CustomWidth,
        CustomHeight = value.CustomHeight,
        Fps = value.Fps,
        BitrateKbps = value.BitrateKbps,
        Codec = value.Codec,
        Decoder = value.Decoder,
        Hdr = value.Hdr,
        Yuv444 = value.Yuv444,
        Audio = value.Audio,
        AudioOnHost = value.AudioOnHost,
        DisplayMode = value.DisplayMode,
        Vsync = value.Vsync,
        FramePacing = value.FramePacing,
        PacketSize = value.PacketSize,
        MinimumLatencyMs = value.MinimumLatencyMs,
        CaptureSystemKeys = value.CaptureSystemKeys,
        KeepAwake = value.KeepAwake,
        QuitAfter = value.QuitAfter,
        MuteOnFocusLoss = value.MuteOnFocusLoss,
        BackgroundGamepad = value.BackgroundGamepad,
        MultiController = value.MultiController,
        AbsoluteMouse = value.AbsoluteMouse,
        MouseButtonsSwap = value.MouseButtonsSwap,
        TouchscreenTrackpad = value.TouchscreenTrackpad,
        GameOptimizations = value.GameOptimizations,
        ReverseScrollDirection = value.ReverseScrollDirection,
        SwapGamepadButtons = value.SwapGamepadButtons,
        CommandShortcuts = value.CommandShortcuts,
        NightMode = value.NightMode,
        ShowPerformanceOverlay = value.ShowPerformanceOverlay,
        AutoPair = value.AutoPair,
        AutoFallback = value.AutoFallback,
        RecommendProfile = value.RecommendProfile,
        OpenAtLogin = value.OpenAtLogin,
        Preflight = value.Preflight,
        ResumePreset = value.ResumePreset,
        ConfirmStop = value.ConfirmStop,
        ReduceMotion = value.ReduceMotion,
        RecordFps = value.RecordFps,
        RecordBitrateKbps = value.RecordBitrateKbps,
        RecordHardware = value.RecordHardware,
        RecordSystemAudio = value.RecordSystemAudio,
        RecordMic = value.RecordMic,
        ScreenshotFormat = value.ScreenshotFormat,
        InstantReplay = value.InstantReplay,
        InstantReplaySeconds = value.InstantReplaySeconds,
        LeaveAction = value.LeaveAction,
        ClipboardSync = value.ClipboardSync,
        MicOn = value.MicOn,
        FilesFromPc = value.FilesFromPc,
        GpuShare = value.GpuShare,
        AutoQuality = value.AutoQuality
    };
}
