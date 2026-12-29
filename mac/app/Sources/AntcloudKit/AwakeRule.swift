/// Whether the Mac has to stay awake for the cloud PC. The PC turns itself off
/// about a minute after this Mac stops answering, so a Mac that falls asleep
/// by itself would end the session.
public enum AwakeRule {
    public static let event = "session.snapshotChanged"

    private static let statesWithMachineOn: Set<String> = [
        "Starting", "Booting", "Ready", "Connecting", "Streaming", "KeepAlive",
    ]

    public static func needsAwake(snapshot: JSONValue) -> Bool {
        guard let state = snapshot["state"]?.stringValue else { return false }
        // A start that waits for the last session to end goes on by itself.
        return statesWithMachineOn.contains(state) || snapshot["startWaits"]?.boolValue == true
    }
}
