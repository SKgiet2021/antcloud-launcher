using AntcloudClone.Desktop;

namespace AntcloudClone.Integration.Tests;

public sealed class DesktopRulesTests
{
    private static readonly DateTimeOffset T0 = new(2026, 12, 1, 10, 0, 0, TimeSpan.Zero);

    [Fact]
    public void Recording_names_never_reuse_an_existing_file()
    {
        var taken = new HashSet<string>();
        string Next() => RecordingRules.CreateUniqueRecordingPath("c", T0.DateTime, taken.Contains);
        taken.Add(Next());
        taken.Add(Next());
        Assert.EndsWith("-100000-3.mp4", Next());
    }

    [Fact]
    public void Paused_time_is_not_counted_even_when_stopped_while_paused()
    {
        var elapsed = RecordingRules.ComputeElapsed(
            T0, T0.AddSeconds(30), TimeSpan.FromSeconds(5), T0.AddSeconds(90), T0.AddSeconds(60));
        Assert.Equal(TimeSpan.FromSeconds(25), elapsed);
    }

    [Fact]
    public void Screenshot_format_follows_the_request_then_the_last_choice()
    {
        Assert.Equal("JPEG", RecordingRules.ResolveScreenshotFormat("jpeg", "PNG"));
        Assert.Equal("JPEG", RecordingRules.ResolveScreenshotFormat(null, "JPEG"));
        Assert.Equal("PNG", RecordingRules.ResolveScreenshotFormat("PNG", "JPEG"));
    }

    [Fact]
    public void Stream_window_is_chosen_over_the_shell_and_the_second_display()
    {
        ClientWindow Window(int handle, int pid, string type, string title) => new(handle, pid, @"C:\a\Antcloud.exe", type, title);
        var windows = new[]
        {
            Window(1, 10, "Qt", "Antcloud"),
            Window(2, 20, "SDL_app", "VM - Antcloud"),
            Window(3, 10, "SDL_app", "VM - Antcloud"),
        };
        Assert.Equal((IntPtr)3, ClientWindowFinder.ChooseStreamWindow(windows, 99, @"C:\a\Antcloud.exe", new HashSet<int> { 20 }));
        Assert.Equal(IntPtr.Zero, ClientWindowFinder.ChooseStreamWindow(windows, 99, @"C:\b\Antcloud.exe"));
    }

    [Fact]
    public void Clipboard_text_is_not_sent_when_sync_is_off_or_was_restarted()
    {
        Assert.True(ClipboardSyncRules.ShouldSyncText(true, 2, 2, "new", "old"));
        Assert.False(ClipboardSyncRules.ShouldSyncText(false, 2, 2, "new", "old"));
        Assert.False(ClipboardSyncRules.ShouldSyncText(true, 1, 2, "new", "old"));
        Assert.False(ClipboardSyncRules.ShouldSyncText(true, 2, 2, "old", "old"));
    }

    [Fact]
    public void Window_moves_back_on_screen_when_the_stream_lowers_the_resolution()
    {
        // Centred on a 2560x1440 desktop, then the monitor switches to 1920x1080.
        var window = new WindowBounds(560, 235, 1440, 940);
        var small = new WindowBounds(0, 0, 1920, 1050);

        Assert.False(WindowFit.Fits(window, small));
        Assert.Equal(new WindowBounds(480, 110, 1440, 940), WindowFit.Into(window, small));
        Assert.True(WindowFit.Fits(window, new WindowBounds(0, 0, 2560, 1410)));
        Assert.Equal(new WindowBounds(0, 0, 1280, 680), WindowFit.Into(window, new WindowBounds(0, 0, 1280, 680)));
    }
}
