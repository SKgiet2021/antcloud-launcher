namespace AntcloudClone.Desktop;

internal static class ClipboardSyncRules
{
    internal static bool IsActive(bool enabled, int generation, int currentGeneration)
        => enabled && generation == currentGeneration;

    internal static bool ShouldSyncText(
        bool enabled,
        int generation,
        int currentGeneration,
        string? text,
        string lastText)
        => IsActive(enabled, generation, currentGeneration) &&
           !string.IsNullOrEmpty(text) &&
           !string.Equals(text, lastText, StringComparison.Ordinal);
}
