using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Tests;

public class AutoQualityPolicyTests
{
    private static readonly StreamStatus Bad = new()
    {
        NetworkDropPercent = 10,
        JitterDropPercent = 10,
        ConnectionStatus = 1
    };

    private static readonly StreamStatus Good = new()
    {
        NetworkDropPercent = 0,
        JitterDropPercent = 0,
        ConnectionStatus = 0
    };

    private sealed class Clock
    {
        public DateTimeOffset Now { get; set; } = new(2026, 12, 26, 12, 0, 0, TimeSpan.Zero);
        public void Advance(double seconds) => Now = Now.AddSeconds(seconds);
    }

    private static AutoQualityPolicy Started(Clock clock, int ceilingKbps = 20000, bool auto = false)
    {
        var policy = new AutoQualityPolicy();
        policy.BeginStream(clock.Now, ceilingKbps, auto);
        // Past the 30 second warm-up, with one good sample to start clean.
        clock.Advance(30);
        policy.Observe(Good, clock.Now);
        return policy;
    }

    private static QualityDecision[] Feed(AutoQualityPolicy policy, Clock clock, StreamStatus status, int seconds)
    {
        var outcomes = new List<QualityDecision>();
        for (var i = 0; i < seconds; i++)
        {
            clock.Advance(1);
            outcomes.Add(policy.Observe(status, clock.Now));
        }

        return outcomes.ToArray();
    }

    [Fact]
    public void Trouble_right_after_connecting_does_not_count()
    {
        var clock = new Clock();
        var policy = new AutoQualityPolicy();
        policy.BeginStream(clock.Now, 20000, autoQuality: true);

        // Twenty five seconds of trouble inside the first 30 seconds.
        var early = Feed(policy, clock, Bad, 25);
        Assert.All(early, d => Assert.Equal(QualityOutcome.None, d.Outcome));
        Assert.Null(policy.LoweredKbps);
        Assert.False(policy.Offer);
    }

    [Fact]
    public void A_full_window_of_trouble_offers_once_and_asking_lower_comes_from_the_user()
    {
        var clock = new Clock();
        var policy = Started(clock);

        // Thirteen bad samples out of the first twenty are not enough.
        Feed(policy, clock, Bad, 13);
        var rest = Feed(policy, clock, Good, 7);
        Assert.All(rest, d => Assert.Equal(QualityOutcome.None, d.Outcome));
        Assert.False(policy.Offer);

        var outcomes = Feed(policy, clock, Bad, 25);
        var decision = Assert.Single(outcomes, d => d.Outcome != QualityOutcome.None);
        Assert.Equal(QualityOutcome.Offer, decision.Outcome);
        Assert.True(policy.Offer);
        Assert.Null(policy.LoweredKbps);
    }

    [Theory]
    [InlineData(5, 0, null)]
    [InlineData(0, 5, null)]
    [InlineData(0, 0, 1)]
    public void Any_one_bad_number_counts_as_trouble(int drop, int jitter, int? connectionStatus)
    {
        var clock = new Clock();
        var policy = Started(clock);
        var bad = new StreamStatus
        {
            NetworkDropPercent = drop,
            JitterDropPercent = jitter,
            ConnectionStatus = connectionStatus
        };

        var outcomes = Feed(policy, clock, bad, 20);
        Assert.Equal(QualityOutcome.Offer, Assert.Single(outcomes, d => d.Outcome == QualityOutcome.Offer).Outcome);
    }

    [Fact]
    public void A_gap_without_numbers_clears_the_window()
    {
        var clock = new Clock();
        var policy = Started(clock);

        Feed(policy, clock, Bad, 15);
        clock.Advance(6); // the Mac was asleep or no numbers arrived
        Feed(policy, clock, Bad, 5);
        Assert.False(policy.Offer);

        Feed(policy, clock, Bad, 15);
        Assert.True(policy.Offer);
    }

    [Fact]
    public void Automatic_lowering_takes_one_step_and_never_changes_settings()
    {
        var clock = new Clock();
        var policy = Started(clock, 20000, auto: true);

        var outcomes = Feed(policy, clock, Bad, 20);
        var decision = Assert.Single(outcomes, d => d.Outcome != QualityOutcome.None);
        Assert.Equal(QualityOutcome.Lower, decision.Outcome);
        Assert.Equal(12000, decision.BitrateKbps);
        Assert.Equal(12000, policy.LoweredKbps);
        Assert.Equal(20000, policy.CeilingKbps);
        Assert.False(policy.Offer);
    }

    [Theory]
    [InlineData(20000, 12000)]
    [InlineData(12000, 7000)]
    [InlineData(7000, 4000)]
    [InlineData(6000, 3500)]
    [InlineData(4000, 2000)]
    [InlineData(3000, 2000)]
    [InlineData(2500, null)]
    [InlineData(2000, null)]
    public void Steps_never_go_below_the_floor_or_drop_less_than_a_thousand(int ceiling, int? expected)
    {
        var clock = new Clock();
        var policy = Started(clock, ceiling, auto: true);

        var outcome = Assert.Single(Feed(policy, clock, Bad, 20), d => d.Outcome != QualityOutcome.None);
        if (expected is null)
        {
            Assert.Equal(QualityOutcome.Lowest, outcome.Outcome);
            Assert.Null(policy.LoweredKbps);
        }
        else
        {
            Assert.Equal(QualityOutcome.Lower, outcome.Outcome);
            Assert.Equal(expected, outcome.BitrateKbps);
        }
    }

    [Fact]
    public void The_same_lowered_stream_is_not_changed_again_within_three_minutes()
    {
        var clock = new Clock();
        var policy = Started(clock, 20000, auto: true);
        Assert.Equal(QualityOutcome.Lower, Assert.Single(Feed(policy, clock, Bad, 20), d => d.Outcome != QualityOutcome.None).Outcome);
        var changedAt = clock.Now;
        policy.RestartAfterChange(changedAt);

        clock.Advance(30);
        var early = Feed(policy, clock, Bad, 20);
        Assert.All(early, d => Assert.Equal(QualityOutcome.None, d.Outcome));
        Assert.Equal(12000, policy.LoweredKbps);

        // Past the three minutes, a new window lowers one more step.
        clock.Advance((changedAt.AddMinutes(3) - clock.Now).TotalSeconds + 1);
        var later = Feed(policy, clock, Bad, 20);
        Assert.Equal(QualityOutcome.Lower, Assert.Single(later, d => d.Outcome != QualityOutcome.None).Outcome);
        Assert.Equal(7000, policy.LoweredKbps);
    }

    [Fact]
    public void Recording_blocks_automatic_and_asking_lowering_then_the_next_number_looks_again()
    {
        var clock = new Clock();
        var policy = Started(clock, 20000, auto: true);
        policy.SetRecording(true);

        var blocked = Assert.Single(Feed(policy, clock, Bad, 20), d => d.Outcome != QualityOutcome.None);
        Assert.Equal(QualityOutcome.BlockedRecording, blocked.Outcome);
        Assert.Null(policy.LoweredKbps);
        Assert.Equal(QualityOutcome.BlockedRecording, policy.RequestLower(clock.Now.AddSeconds(1)).Outcome);

        policy.SetRecording(false);
        var afterRecording = Assert.Single(Feed(policy, clock, Bad, 2), d => d.Outcome != QualityOutcome.None);
        Assert.Equal(QualityOutcome.Lower, afterRecording.Outcome);
        Assert.Equal(12000, policy.LoweredKbps);
    }

    [Fact]
    public void While_recording_an_offer_is_still_a_question_without_lowering()
    {
        var clock = new Clock();
        var policy = Started(clock);
        policy.SetRecording(true);

        var decision = Assert.Single(Feed(policy, clock, Bad, 20), d => d.Outcome != QualityOutcome.None);
        Assert.Equal(QualityOutcome.Offer, decision.Outcome);
        Assert.Equal(QualityOutcome.BlockedRecording, policy.RequestLower(clock.Now.AddSeconds(1)).Outcome);
        Assert.Null(policy.LoweredKbps);
    }

    [Fact]
    public void Offers_are_at_most_one_in_five_minutes_and_none_after_keep_it_as_it_is()
    {
        var clock = new Clock();
        var policy = Started(clock);
        Assert.Equal(QualityOutcome.Offer, Assert.Single(Feed(policy, clock, Bad, 20), d => d.Outcome != QualityOutcome.None).Outcome);
        var firstOffer = clock.Now;

        // The connection turns good, which withdraws the open question.
        Feed(policy, clock, Good, 20);
        Assert.False(policy.Offer);

        // Trouble again two minutes later: no second offer.
        clock.Advance(120);
        Assert.All(Feed(policy, clock, Bad, 20), d => Assert.Equal(QualityOutcome.None, d.Outcome));
        Assert.False(policy.Offer);

        // After five minutes a new trouble window offers again.
        Feed(policy, clock, Good, 20);
        clock.Advance((firstOffer.AddMinutes(5) - clock.Now).TotalSeconds + 1);
        Assert.Equal(QualityOutcome.Offer, Assert.Single(Feed(policy, clock, Bad, 20), d => d.Outcome != QualityOutcome.None).Outcome);
        Assert.True(policy.Offer);

        policy.Decline();
        Assert.False(policy.Offer);

        // "Keep it as it is" ends offers for this stream, however long it runs.
        Feed(policy, clock, Good, 20);
        clock.Advance(600);
        Assert.All(Feed(policy, clock, Bad, 20), d => Assert.Equal(QualityOutcome.None, d.Outcome));
        Assert.False(policy.Offer);
        Assert.Null(policy.LoweredKbps);
    }

    [Fact]
    public void Asking_lower_waits_three_minutes_after_a_change_and_works_at_the_floor_told_as_lowest()
    {
        var clock = new Clock();
        var policy = Started(clock, 20000, auto: true);
        Assert.Equal(QualityOutcome.Lower, Assert.Single(Feed(policy, clock, Bad, 20), d => d.Outcome != QualityOutcome.None).Outcome);

        Assert.Equal(QualityOutcome.BlockedCooling, policy.RequestLower(clock.Now.AddSeconds(30)).Outcome);

        var later = clock.Now.AddMinutes(3).AddSeconds(1);
        var second = policy.RequestLower(later);
        Assert.Equal(QualityOutcome.Lower, second.Outcome);
        Assert.Equal(7000, second.BitrateKbps);

        // 7 to 4 to 2 Mbps, then there is nothing lower to go.
        Assert.Equal(4000, policy.RequestLower(later.AddMinutes(3)).BitrateKbps);
        Assert.Equal(2000, policy.RequestLower(later.AddMinutes(6)).BitrateKbps);
        Assert.Equal(QualityOutcome.Lowest, policy.RequestLower(later.AddMinutes(9)).Outcome);
        Assert.Equal(2000, policy.LoweredKbps);
    }

    [Fact]
    public void Nothing_is_offered_or_done_outside_a_stream()
    {
        var clock = new Clock();
        var policy = new AutoQualityPolicy();

        Assert.All(Feed(policy, clock, Bad, 40), d => Assert.Equal(QualityOutcome.None, d.Outcome));
        Assert.Equal(QualityOutcome.None, policy.RequestLower(clock.Now).Outcome);
        Assert.False(policy.Offer);
    }

    [Fact]
    public void Ending_a_stream_forgets_the_lowered_rate_and_a_decision()
    {
        var clock = new Clock();
        var policy = Started(clock, 20000, auto: true);
        Feed(policy, clock, Bad, 20);
        Assert.Equal(12000, policy.LoweredKbps);

        policy.EndStream();
        Assert.Null(policy.LoweredKbps);
        Assert.False(policy.Offer);

        // The next stream starts at the user's own setting again.
        clock.Advance(60);
        policy.BeginStream(clock.Now, 20000, autoQuality: true);
        clock.Advance(30);
        Assert.Equal(20000, policy.CurrentKbps);
        Assert.Null(policy.LoweredKbps);
    }
}
