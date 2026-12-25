namespace AntcloudClone.Core.Models;

/// <summary>What happens to the VM when the user leaves the stream with Ctrl+F9.</summary>
public enum StreamLeaveAction
{
    /// <summary>Hide the stream, keep the VM, and ask.</summary>
    Ask,
    /// <summary>Hide the stream and keep the VM running.</summary>
    Keep,
    /// <summary>End the session and stop the VM.</summary>
    Stop
}
