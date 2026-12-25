namespace AntcloudClone.Desktop;

/// <summary>A window position in device-independent units.</summary>
public readonly record struct WindowBounds(double Left, double Top, double Width, double Height);

/// <summary>
/// Keeps the launcher on screen. A full-screen stream can switch the monitor to
/// a lower resolution, which used to leave the launcher hanging off the edge.
/// </summary>
public static class WindowFit
{
    public static bool Fits(WindowBounds window, WindowBounds area) =>
        window.Left >= area.Left && window.Top >= area.Top &&
        window.Left + window.Width <= area.Left + area.Width &&
        window.Top + window.Height <= area.Top + area.Height;

    /// <summary>Move the window into the area, shrinking it only when it is larger than the area.</summary>
    public static WindowBounds Into(WindowBounds window, WindowBounds area)
    {
        var width = Math.Min(window.Width, area.Width);
        var height = Math.Min(window.Height, area.Height);
        return new WindowBounds(
            Math.Clamp(window.Left, area.Left, area.Left + area.Width - width),
            Math.Clamp(window.Top, area.Top, area.Top + area.Height - height),
            width,
            height);
    }
}
