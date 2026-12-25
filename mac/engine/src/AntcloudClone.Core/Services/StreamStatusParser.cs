using System.Globalization;
using System.Text.RegularExpressions;
using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Services;

public static class StreamStatusParser
{
    private static readonly Regex IncomingFps = new(@"Incoming frame rate from network:\s*([0-9.]+)\s*FPS", RegexOptions.Compiled | RegexOptions.IgnoreCase);
    private static readonly Regex DecodingFps = new(@"Decoding frame rate:\s*([0-9.]+)\s*FPS", RegexOptions.Compiled | RegexOptions.IgnoreCase);
    private static readonly Regex Latency = new(@"Average network latency:\s*([0-9.]+)\s*ms\s*\(variance:\s*([0-9.]+)\s*ms\)", RegexOptions.Compiled | RegexOptions.IgnoreCase);
    private static readonly Regex Bitrate = new(@"Video bitrate:\s*(\d+)\s*kbps", RegexOptions.Compiled | RegexOptions.IgnoreCase);
    private static readonly Regex AudioChannels = new(@"Audio channel count:\s*(\d+)", RegexOptions.Compiled | RegexOptions.IgnoreCase);
    private static readonly Regex VideoStream = new(@"Video stream(?:\s+is|:)\s*(\d+)x(\d+)(?:x|\s+)([0-9.]+)", RegexOptions.Compiled | RegexOptions.IgnoreCase);
    private static readonly Regex FirstVideoPacket = new(@"Received first video packet after\s*(\d+)\s*ms", RegexOptions.Compiled | RegexOptions.IgnoreCase);
    private static readonly Regex ConnectionStatus = new(@"Connection status update:\s*(\d+)", RegexOptions.Compiled | RegexOptions.IgnoreCase);
    private static readonly Regex NetworkDrop = new(@"Frames dropped by your network connection:\s*([0-9.]+)%", RegexOptions.Compiled | RegexOptions.IgnoreCase);
    private static readonly Regex JitterDrop = new(@"Frames dropped due to network jitter:\s*([0-9.]+)%", RegexOptions.Compiled | RegexOptions.IgnoreCase);
    private static readonly Regex DecodeTime = new(@"Average decoding time:\s*([0-9.]+)\s*ms", RegexOptions.Compiled | RegexOptions.IgnoreCase);

    public static bool TryParse(string? line, out StreamStatus status)
    {
        status = new StreamStatus();
        if (string.IsNullOrWhiteSpace(line))
        {
            return false;
        }

        var matched = false;
        var builder = new StatusBuilder { RawLine = line };

        var match = IncomingFps.Match(line);
        if (match.Success)
        {
            builder.IncomingFps = ParseDouble(match.Groups[1].Value);
            matched = true;
        }

        match = DecodingFps.Match(line);
        if (match.Success)
        {
            builder.DecodingFps = ParseDouble(match.Groups[1].Value);
            matched = true;
        }

        match = Latency.Match(line);
        if (match.Success)
        {
            builder.LatencyMs = ParseDouble(match.Groups[1].Value);
            builder.LatencyVarianceMs = ParseDouble(match.Groups[2].Value);
            matched = true;
        }

        match = Bitrate.Match(line);
        if (match.Success)
        {
            builder.BitrateKbps = ParseInt(match.Groups[1].Value);
            matched = true;
        }

        match = AudioChannels.Match(line);
        if (match.Success)
        {
            builder.AudioChannels = ParseInt(match.Groups[1].Value);
            matched = true;
        }

        match = VideoStream.Match(line);
        if (match.Success)
        {
            builder.VideoWidth = ParseInt(match.Groups[1].Value);
            builder.VideoHeight = ParseInt(match.Groups[2].Value);
            builder.VideoFps = (int?)ParseDouble(match.Groups[3].Value);
            matched = true;
        }

        match = FirstVideoPacket.Match(line);
        if (match.Success)
        {
            builder.FirstVideoPacket = true;
            matched = true;
        }

        match = ConnectionStatus.Match(line);
        if (match.Success)
        {
            builder.ConnectionStatus = ParseInt(match.Groups[1].Value);
            matched = true;
        }

        match = NetworkDrop.Match(line);
        if (match.Success)
        {
            builder.NetworkDropPercent = ParseDouble(match.Groups[1].Value);
            matched = true;
        }

        match = JitterDrop.Match(line);
        if (match.Success)
        {
            builder.JitterDropPercent = ParseDouble(match.Groups[1].Value);
            matched = true;
        }

        match = DecodeTime.Match(line);
        if (match.Success)
        {
            builder.DecodeTimeMs = ParseDouble(match.Groups[1].Value);
            matched = true;
        }

        if (!matched)
        {
            return false;
        }

        status = builder.ToStatus();
        return true;
    }

    public static StreamStatus Merge(StreamStatus? current, StreamStatus update)
    {
        current ??= new StreamStatus();
        ArgumentNullException.ThrowIfNull(update);

        return new StreamStatus
        {
            IncomingFps = update.IncomingFps ?? current.IncomingFps,
            DecodingFps = update.DecodingFps ?? current.DecodingFps,
            LatencyMs = update.LatencyMs ?? current.LatencyMs,
            LatencyVarianceMs = update.LatencyVarianceMs ?? current.LatencyVarianceMs,
            BitrateKbps = update.BitrateKbps ?? current.BitrateKbps,
            AudioChannels = update.AudioChannels ?? current.AudioChannels,
            VideoWidth = update.VideoWidth ?? current.VideoWidth,
            VideoHeight = update.VideoHeight ?? current.VideoHeight,
            VideoFps = update.VideoFps ?? current.VideoFps,
            FirstVideoPacket = update.FirstVideoPacket || current.FirstVideoPacket,
            ConnectionStatus = update.ConnectionStatus ?? current.ConnectionStatus,
            PingMs = update.PingMs ?? current.PingMs,
            NetworkKbps = update.NetworkKbps ?? current.NetworkKbps,
            NetworkDropPercent = update.NetworkDropPercent ?? current.NetworkDropPercent,
            JitterDropPercent = update.JitterDropPercent ?? current.JitterDropPercent,
            DecodeTimeMs = update.DecodeTimeMs ?? current.DecodeTimeMs,
            RawLine = update.RawLine ?? current.RawLine
        };
    }

    private static int? ParseInt(string value)
        => int.TryParse(value, NumberStyles.Integer, CultureInfo.InvariantCulture, out var result) ? result : null;

    private static double? ParseDouble(string value)
        => double.TryParse(value, NumberStyles.Float, CultureInfo.InvariantCulture, out var result) ? result : null;

    private sealed class StatusBuilder
    {
        public double? IncomingFps;
        public double? DecodingFps;
        public double? LatencyMs;
        public double? LatencyVarianceMs;
        public int? BitrateKbps;
        public int? AudioChannels;
        public int? VideoWidth;
        public int? VideoHeight;
        public int? VideoFps;
        public bool FirstVideoPacket;
        public int? ConnectionStatus;
        public double? NetworkDropPercent;
        public double? JitterDropPercent;
        public double? DecodeTimeMs;
        public string? RawLine;

        public StreamStatus ToStatus() => new()
        {
            IncomingFps = IncomingFps,
            DecodingFps = DecodingFps,
            LatencyMs = LatencyMs,
            LatencyVarianceMs = LatencyVarianceMs,
            BitrateKbps = BitrateKbps,
            AudioChannels = AudioChannels,
            VideoWidth = VideoWidth,
            VideoHeight = VideoHeight,
            VideoFps = VideoFps,
            FirstVideoPacket = FirstVideoPacket,
            ConnectionStatus = ConnectionStatus,
            NetworkDropPercent = NetworkDropPercent,
            JitterDropPercent = JitterDropPercent,
            DecodeTimeMs = DecodeTimeMs,
            RawLine = RawLine
        };
    }
}
