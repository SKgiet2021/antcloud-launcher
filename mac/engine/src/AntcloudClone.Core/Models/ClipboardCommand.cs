namespace AntcloudClone.Core.Models;

public sealed record ClipboardCommand
{
    public string Hotkey { get; init; } = "Ctrl+Alt+Shift+V";
    public string? Text { get; init; }
}
