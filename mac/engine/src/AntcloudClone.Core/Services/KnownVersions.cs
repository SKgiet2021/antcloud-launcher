namespace AntcloudClone.Core.Services;

public static class KnownVersions
{
    /// <summary>
    /// API schema this build was written against. Not an app/launcher version:
    /// never use it as the baseline for deciding whether the user must update.
    /// </summary>
    public const string Api = "0.017";

    /// <summary>
    /// Launcher/app version. The update gate compares against this baseline;
    /// keep it in sync with the installer's ProductVersion.
    /// </summary>
    public const string App = "0.17.6";

    public const string Client = "6.1.0";
}
