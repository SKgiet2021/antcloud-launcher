using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Services;

public sealed record AutoQualityOptions
{
    /// <summary>Trouble right after a stream opens is not counted.</summary>
    public TimeSpan Warmup { get; init; } = TimeSpan.FromSeconds(30);

    /// <summary>No numbers for this long (Mac asleep, stalled client) clears the windows.</summary>
    public TimeSpan MaxGap { get; init; } = TimeSpan.FromSeconds(5);

    public int SampleWindow { get; init; } = 20;
    public int BadSamplesNeeded { get; init; } = 14;
    public double BadLossPercent { get; init; } = 5;
    public int FloorKbps { get; init; } = 2000;
    public double StepFactor { get; init; } = 0.6;
    public int MinStepKbps { get; init; } = 1000;
    public TimeSpan ChangeSpacing { get; init; } = TimeSpan.FromMinutes(3);
    public TimeSpan OfferSpacing { get; init; } = TimeSpan.FromMinutes(5);
}

public enum QualityOutcome
{
    None,
    Offer,
    Lower,
    BlockedRecording,
    BlockedCooling,
    Lowest
}

public sealed record QualityDecision(QualityOutcome Outcome, int? BitrateKbps = null);

/// <summary>
/// Decides when a weak connection is worth lowering the picture for. Pure
/// state: every call carries the time, so tests and sleep behave the same.
/// Only lowers; the owner's own bitrate comes back at the next connect.
/// </summary>
public sealed class AutoQualityPolicy
{
    private readonly AutoQualityOptions _options;
    private readonly Queue<bool> _samples = new();
    private DateTimeOffset? _streamingSince;
    private DateTimeOffset? _lastSampleAt;
    private DateTimeOffset? _lastOfferAt;
    private DateTimeOffset? _lastChangeAt;
    private int _ceilingKbps;
    private int? _loweredKbps;
    private bool _autoQuality;
    private bool _recording;
    private bool _offer;
    private bool _declined;
    private bool _troubleActive;
    private (int? Kbps, DateTimeOffset? At) _beforeLower;

    public AutoQualityPolicy(AutoQualityOptions? options = null) => _options = options ?? new AutoQualityOptions();

    public int CeilingKbps => _ceilingKbps;
    public int? LoweredKbps => _loweredKbps;
    public int CurrentKbps => _loweredKbps ?? _ceilingKbps;
    public bool AutoQuality => _autoQuality;
    public bool Recording => _recording;
    public bool Offer => _offer;
    public bool Declined => _declined;

    /// <summary>A new stream starts at the user's setting with fresh timers.</summary>
    public void BeginStream(DateTimeOffset now, int ceilingKbps, bool autoQuality)
    {
        _ceilingKbps = ceilingKbps;
        _autoQuality = autoQuality;
        _loweredKbps = null;
        _offer = false;
        _declined = false;
        _troubleActive = false;
        _lastOfferAt = null;
        _lastChangeAt = null;
        _samples.Clear();
        _lastSampleAt = null;
        _streamingSince = now;
    }

    /// <summary>After a quality change the reopened stream has its own 30 second warm-up.</summary>
    public void RestartAfterChange(DateTimeOffset now)
    {
        _samples.Clear();
        _lastSampleAt = null;
        _troubleActive = false;
        _offer = false;
        _streamingSince = now;
    }

    public void EndStream()
    {
        _loweredKbps = null;
        _offer = false;
        _declined = false;
        _troubleActive = false;
        _samples.Clear();
        _lastSampleAt = null;
        _lastOfferAt = null;
        _lastChangeAt = null;
        _streamingSince = null;
    }

    public void SetRecording(bool recording)
    {
        if (_recording == recording)
        {
            return;
        }

        _recording = recording;
        if (!recording)
        {
            // The next number looks again now that recording no longer blocks it.
            _troubleActive = false;
        }
    }

    public void Decline()
    {
        _offer = false;
        _declined = true;
    }

    /// <summary>Called once per second with the merged status; only a loss line is a sample.</summary>
    public QualityDecision Observe(StreamStatus status, DateTimeOffset now)
    {
        if (_streamingSince is not { } since || status.NetworkDropPercent is not { } drop)
        {
            return new(QualityOutcome.None);
        }

        if (now - since < _options.Warmup)
        {
            return new(QualityOutcome.None);
        }

        if (_lastSampleAt is { } last && now - last > _options.MaxGap)
        {
            _samples.Clear();
            _troubleActive = false;
            _offer = false;
        }

        _lastSampleAt = now;
        var jitter = status.JitterDropPercent ?? 0;
        var bad = status.ConnectionStatus == 1 ||
                  drop >= _options.BadLossPercent ||
                  jitter >= _options.BadLossPercent;
        _samples.Enqueue(bad);
        while (_samples.Count > _options.SampleWindow)
        {
            _samples.Dequeue();
        }

        var badCount = 0;
        foreach (var sample in _samples)
        {
            if (sample)
            {
                badCount++;
            }
        }

        if (_samples.Count < _options.SampleWindow)
        {
            return new(QualityOutcome.None);
        }

        if (badCount < _options.BadSamplesNeeded)
        {
            _troubleActive = false;
            _offer = false;
            return new(QualityOutcome.None);
        }

        if (_troubleActive)
        {
            return new(QualityOutcome.None);
        }

        _troubleActive = true;
        if (_recording)
        {
            if (_autoQuality)
            {
                return new(QualityOutcome.BlockedRecording);
            }

            return TryOffer(now);
        }

        if (_autoQuality)
        {
            if (InCooldown(now))
            {
                // Look again on the next number, once the three minutes are over.
                _troubleActive = false;
                return new(QualityOutcome.None);
            }

            return LowerNow(now);
        }

        return TryOffer(now);
    }

    /// <summary>Button, key, or "Lower the picture quality" in the offer.</summary>
    public QualityDecision RequestLower(DateTimeOffset now)
    {
        _offer = false;
        if (_streamingSince is null)
        {
            return new(QualityOutcome.None);
        }

        if (_recording)
        {
            return new(QualityOutcome.BlockedRecording);
        }

        if (InCooldown(now))
        {
            return new(QualityOutcome.BlockedCooling);
        }

        return LowerNow(now);
    }

    private QualityDecision TryOffer(DateTimeOffset now)
    {
        if (_declined)
        {
            return new(QualityOutcome.None);
        }

        if (InCooldown(now))
        {
            _troubleActive = false;
            return new(QualityOutcome.None);
        }

        if (_lastOfferAt is { } offeredAt && now - offeredAt < _options.OfferSpacing)
        {
            // One offer in five minutes: look again after that.
            _troubleActive = false;
            return new(QualityOutcome.None);
        }

        if (NextStep() is null)
        {
            return new(QualityOutcome.Lowest);
        }

        _offer = true;
        _lastOfferAt = now;
        return new(QualityOutcome.Offer);
    }

    private QualityDecision LowerNow(DateTimeOffset now)
    {
        if (NextStep() is not { } next)
        {
            return new(QualityOutcome.Lowest);
        }

        _beforeLower = (_loweredKbps, _lastChangeAt);
        _loweredKbps = next;
        _lastChangeAt = now;
        _offer = false;
        _troubleActive = false;
        _samples.Clear();
        return new(QualityOutcome.Lower, next);
    }

    /// <summary>The change that was just decided did not happen: rate and waiting time are as before.</summary>
    public void TakeBackLower()
    {
        (_loweredKbps, _lastChangeAt) = _beforeLower;
        // Looked at again once the recording is over.
        _troubleActive = true;
    }

    private bool InCooldown(DateTimeOffset now) =>
        _lastChangeAt is { } changedAt && now - changedAt < _options.ChangeSpacing;

    private int? NextStep()
    {
        var current = CurrentKbps;
        if (current <= _options.FloorKbps)
        {
            return null;
        }

        var rounded = (int)Math.Round(current * _options.StepFactor) / 500 * 500;
        var next = Math.Max(_options.FloorKbps, rounded);
        if (next > current - _options.MinStepKbps)
        {
            next = current - _options.MinStepKbps;
        }

        return next < _options.FloorKbps ? null : next;
    }
}
