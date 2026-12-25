using AntcloudClone.Infrastructure.Client;

namespace AntcloudClone.Integration.Tests;

/// <summary>
/// V-7: the alpha-0 hold-client window is invisible but still hit-testable.
/// While hidden the SDL window (and the QML shell) must carry
/// WS_EX_TRANSPARENT | WS_EX_NOACTIVATE so clicks pass through and focus is not
/// stolen; when the client is resumed those bits must be cleared so
/// SetForegroundWindow can activate it.
/// </summary>
public class WindowExStyleTests
{
    // WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_APPWINDOW: what the SDL window
    // carries today before any hold-client styling.
    private const int Layered = 0x00080000;
    private const int TopMost = 0x00000008;
    private const int AppWindow = 0x00040000;

    private const int BaseStyle = Layered | TopMost | AppWindow;

    [Fact]
    public void Hidden_style_adds_click_through_and_no_activate()
    {
        var hidden = WindowExStyle.Hidden(BaseStyle);

        Assert.Equal(WindowExStyle.Transparent, hidden & WindowExStyle.Transparent);
        Assert.Equal(WindowExStyle.NoActivate, hidden & WindowExStyle.NoActivate);
        // The layered bit drives the alpha-0 rendering and must survive.
        Assert.Equal(Layered, hidden & Layered);
        Assert.Equal(TopMost | AppWindow, hidden & (TopMost | AppWindow));
    }

    [Fact]
    public void Visible_style_clears_click_through_and_no_activate()
    {
        var visible = WindowExStyle.Visible(WindowExStyle.Hidden(BaseStyle));

        Assert.Equal(0, visible & WindowExStyle.Transparent);
        Assert.Equal(0, visible & WindowExStyle.NoActivate);
        Assert.Equal(BaseStyle, visible);
    }

    [Fact]
    public void Style_roundtrip_restores_the_original_bits()
    {
        Assert.Equal(BaseStyle, WindowExStyle.Visible(WindowExStyle.Hidden(BaseStyle)));
        Assert.Equal(BaseStyle, WindowExStyle.Visible(WindowExStyle.Hidden(WindowExStyle.Hidden(BaseStyle))));
    }

    [Fact]
    public void Hidden_style_is_idempotent()
    {
        var once = WindowExStyle.Hidden(BaseStyle);
        Assert.Equal(once, WindowExStyle.Hidden(once));
    }

    [Fact]
    public void Visible_style_leaves_an_unstyled_window_untouched()
    {
        const int plain = 0x00000000;
        Assert.Equal(plain, WindowExStyle.Visible(plain));
    }
}
