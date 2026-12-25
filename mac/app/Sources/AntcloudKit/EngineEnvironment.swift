/// The environment the engine process is started with: what a .NET program
/// needs for its home and locale, never loader or runtime overrides that came
/// from outside the app.
public enum EngineEnvironment {
    private static let needed: Set<String> = [
        "HOME", "PATH", "TMPDIR", "USER", "LOGNAME",
        "LANG", "LC_ALL", "LC_CTYPE", "SHELL", "__CF_USER_TEXT_ENCODING",
    ]

    /// Keeps the allowed inherited variables, adds whatever the app sets
    /// itself, and turns engine diagnostics off.
    public static func filter(
        _ environment: [String: String],
        adding additions: [String: String] = [:]
    ) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in environment where isAllowed(key, asAddition: false) {
            result[key] = value
        }
        for (key, value) in additions where isAllowed(key, asAddition: true) {
            result[key] = value
        }
        result["DOTNET_EnableDiagnostics"] = "0"
        return result
    }

    private static func isAllowed(_ key: String, asAddition: Bool) -> Bool {
        if key.hasPrefix("DYLD_") || key.hasPrefix("DOTNET_") || key.hasPrefix("CORECLR_") {
            return false
        }
        #if DEBUG
        if key.hasPrefix("ANTCLOUD_") { return true }
        #else
        if key.hasPrefix("ANTCLOUD_") { return false }
        #endif
        return asAddition || needed.contains(key)
    }
}
