using AntcloudClone.Core.Models;

namespace AntcloudClone.Core.Tests;

public sealed class GameOverridesTests
{
    [Fact]
    public void Nothing_set_keeps_every_normal_choice()
    {
        var normal = new StreamSettings
        {
            Resolution = ResolutionTier.P1440,
            Fps = 120,
            BitrateKbps = 30000,
            AbsoluteMouse = true,
            Aspect = AspectRatio.R21x9,
            Codec = VideoCodec.Hevc
        };

        var result = GameOverrides.Apply(normal, new GameOverrides());

        Assert.Equal(normal, result);
    }

    [Fact]
    public void Each_choice_changes_only_itself()
    {
        var normal = new StreamSettings
        {
            Resolution = ResolutionTier.P1440,
            Fps = 120,
            BitrateKbps = 30000,
            AbsoluteMouse = true
        };

        Assert.Equal(normal with { Resolution = ResolutionTier.P720 },
            GameOverrides.Apply(normal, new GameOverrides { Resolution = ResolutionTier.P720 }));
        Assert.Equal(normal with { Fps = 90 },
            GameOverrides.Apply(normal, new GameOverrides { Fps = 90 }));
        Assert.Equal(normal with { BitrateKbps = 45000 },
            GameOverrides.Apply(normal, new GameOverrides { BitrateKbps = 45000 }));
        Assert.Equal(normal with { AbsoluteMouse = false },
            GameOverrides.Apply(normal, new GameOverrides { Mouse = GameMouseMode.Locked }));
        Assert.Equal(normal with { AbsoluteMouse = true },
            GameOverrides.Apply(normal, new GameOverrides { Mouse = GameMouseMode.Free }));
    }

    [Fact]
    public void All_choices_together_replace_all_four()
    {
        var normal = new StreamSettings
        {
            Resolution = ResolutionTier.P1440,
            Fps = 120,
            BitrateKbps = 30000,
            AbsoluteMouse = true,
            VSync = true,
            GameOptimizations = true
        };
        var game = new GameOverrides
        {
            Resolution = ResolutionTier.P2160,
            Fps = 60,
            BitrateKbps = 50000,
            Mouse = GameMouseMode.Locked
        };

        var result = GameOverrides.Apply(normal, game);

        Assert.Equal(ResolutionTier.P2160, result.Resolution);
        Assert.Equal(60, result.Fps);
        Assert.Equal(50000, result.BitrateKbps);
        Assert.False(result.AbsoluteMouse);
        Assert.True(result.VSync);
        Assert.True(result.GameOptimizations);
        Assert.Equal(ResolutionTier.P1440, normal.Resolution);
        Assert.Equal(120, normal.Fps);
        Assert.Equal(30000, normal.BitrateKbps);
        Assert.True(normal.AbsoluteMouse);
    }

    [Theory]
    [InlineData("P360")]
    [InlineData("P720")]
    [InlineData("P1080")]
    [InlineData("P1440")]
    [InlineData("P2160")]
    public void Standard_resolutions_are_allowed(string resolution)
    {
        var value = Enum.Parse<ResolutionTier>(resolution);
        Assert.True(new GameOverrides { Resolution = value }.IsValid);
    }

    [Fact]
    public void Custom_resolution_is_not_allowed_for_a_game()
    {
        var overrides = new GameOverrides { Resolution = ResolutionTier.Custom };
        Assert.False(overrides.IsValid);
        Assert.Null(overrides.Sanitized().Resolution);
    }

    [Theory]
    [InlineData(30)]
    [InlineData(60)]
    [InlineData(90)]
    [InlineData(120)]
    [InlineData(144)]
    [InlineData(240)]
    public void The_six_frame_rates_are_allowed(int fps)
    {
        Assert.True(new GameOverrides { Fps = fps }.IsValid);
    }

    [Theory]
    [InlineData(0)]
    [InlineData(29)]
    [InlineData(59)]
    [InlineData(100)]
    [InlineData(480)]
    public void Other_frame_rates_are_not_allowed(int fps)
    {
        var overrides = new GameOverrides { Fps = fps };
        Assert.False(overrides.IsValid);
        Assert.Null(overrides.Sanitized().Fps);
    }

    [Theory]
    [InlineData(1000)]
    [InlineData(5000)]
    [InlineData(100000)]
    public void Bitrates_from_one_to_hundred_megabits_in_half_steps_are_allowed(int bitrate)
    {
        Assert.True(new GameOverrides { BitrateKbps = bitrate }.IsValid);
    }

    [Theory]
    [InlineData(0)]
    [InlineData(500)]
    [InlineData(999)]
    [InlineData(1500 + 250)]
    [InlineData(100500)]
    public void Other_bitrates_are_not_allowed(int bitrate)
    {
        var overrides = new GameOverrides { BitrateKbps = bitrate };
        Assert.False(overrides.IsValid);
        Assert.Null(overrides.Sanitized().BitrateKbps);
    }

    [Fact]
    public void An_undefined_mouse_mode_is_not_allowed()
    {
        var overrides = new GameOverrides { Mouse = (GameMouseMode)99 };
        Assert.False(overrides.IsValid);
        Assert.Null(overrides.Sanitized().Mouse);
    }

    [Fact]
    public void Sanitizing_keeps_the_good_fields_and_drops_only_bad_ones()
    {
        var dirty = new GameOverrides
        {
            Resolution = ResolutionTier.P720,
            Fps = 75,
            BitrateKbps = 20000,
            Mouse = (GameMouseMode)99
        };

        var clean = dirty.Sanitized();

        Assert.Equal(ResolutionTier.P720, clean.Resolution);
        Assert.Null(clean.Fps);
        Assert.Equal(20000, clean.BitrateKbps);
        Assert.Null(clean.Mouse);
    }
}
