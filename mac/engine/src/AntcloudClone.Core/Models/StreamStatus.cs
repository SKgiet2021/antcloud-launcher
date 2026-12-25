namespace AntcloudClone.Core.Models;

public sealed record StreamStatus
{
    public double? IncomingFps { get; init; }
    public double? DecodingFps { get; init; }
    public double? LatencyMs { get; init; }
    public double? LatencyVarianceMs { get; init; }
    public int? BitrateKbps { get; init; }
    public int? AudioChannels { get; init; }
    public int? VideoWidth { get; init; }
    public int? VideoHeight { get; init; }
    public int? VideoFps { get; init; }
    public bool FirstVideoPacket { get; init; }
    public int? ConnectionStatus { get; init; }
    public double? PingMs { get; init; }
    public int? NetworkKbps { get; init; }
    public double? NetworkDropPercent { get; init; }
    public double? JitterDropPercent { get; init; }
    public double? DecodeTimeMs { get; init; }
    public string? RawLine { get; init; }
}
