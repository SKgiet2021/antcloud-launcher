import Foundation

/// The warning before the PC turns off after downloads finish, and its button.
public enum TurnOffNotice {
    public static let kind = "turnoff"
    public static let categoryId = "antcloud.turnoff"
    public static let keepOnActionId = "keepOn"
    public static let keepOnTitle = "Keep it on"

    /// What the engine is asked when the notice's button is pressed.
    public static func engineMethod(actionIdentifier: String) -> String? {
        actionIdentifier == keepOnActionId ? "downloads.cancel" : nil
    }
}
