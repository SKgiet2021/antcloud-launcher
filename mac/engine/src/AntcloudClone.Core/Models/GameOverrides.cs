namespace AntcloudClone.Core.Models;

public enum GameMouseMode
{
    Locked,
    Free
}

/// <summary>The picture and mouse choices that belong to one game. Null means "same as always".</summary>
public sealed record GameOverrides
{
    public static readonly IReadOnlyList<int> FrameRates = [30, 60, 90, 120, 144, 240];

    public ResolutionTier? Resolution { get; init; }
    public int? Fps { get; init; }
    public int? BitrateKbps { get; init; }
    public GameMouseMode? Mouse { get; init; }

    public bool IsEmpty => Resolution is null && Fps is null && BitrateKbps is null && Mouse is null;

    public bool IsValid =>
        (Resolution is null || IsAllowedResolution(Resolution.Value)) &&
        (Fps is null || IsAllowedFps(Fps.Value)) &&
        (BitrateKbps is null || IsAllowedBitrate(BitrateKbps.Value)) &&
        (Mouse is null || Enum.IsDefined(Mouse.Value));

    /// <summary>Drops anything that could not have come from the dialog; a bad field inherits.</summary>
    public GameOverrides Sanitized() => new()
    {
        Resolution = Resolution is { } resolution && IsAllowedResolution(resolution) ? resolution : null,
        Fps = Fps is { } fps && IsAllowedFps(fps) ? fps : null,
        BitrateKbps = BitrateKbps is { } bitrate && IsAllowedBitrate(bitrate) ? bitrate : null,
        Mouse = Mouse is { } mouse && Enum.IsDefined(mouse) ? mouse : null
    };

    public StreamSettings ApplyTo(StreamSettings normal)
    {
        var result = normal;
        if (Resolution is { } resolution)
        {
            result = result with { Resolution = resolution };
        }

        if (Fps is { } fps)
        {
            result = result with { Fps = fps };
        }

        if (BitrateKbps is { } bitrate)
        {
            result = result with { BitrateKbps = bitrate };
        }

        if (Mouse is { } mouse)
        {
            result = result with { AbsoluteMouse = mouse == GameMouseMode.Free };
        }

        return result;
    }

    public static StreamSettings Apply(StreamSettings normal, GameOverrides? overrides)
        => (overrides ?? new GameOverrides()).ApplyTo(normal);

    public static bool IsAllowedResolution(ResolutionTier resolution)
        => Enum.IsDefined(resolution) && resolution != ResolutionTier.Custom;

    public static bool IsAllowedFps(int fps) => FrameRates.Contains(fps);

    public static bool IsAllowedBitrate(int bitrateKbps)
        => bitrateKbps is >= 1000 and <= 100000 && bitrateKbps % 500 == 0;
}
