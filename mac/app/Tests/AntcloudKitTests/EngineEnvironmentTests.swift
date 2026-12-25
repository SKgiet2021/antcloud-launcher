import Testing
@testable import AntcloudKit

struct EngineEnvironmentTests {
    private let needed = [
        "HOME", "PATH", "TMPDIR", "USER", "LOGNAME",
        "LANG", "LC_ALL", "LC_CTYPE", "SHELL", "__CF_USER_TEXT_ENCODING",
    ]

    @Test func theEngineGetsOnlyWhatItNeeds() {
        var environment: [String: String] = [:]
        for key in needed {
            environment[key] = "value-\(key)"
        }
        environment["DYLD_INSERT_LIBRARIES"] = "/evil.dylib"
        environment["DYLD_LIBRARY_PATH"] = "/evil"
        environment["DOTNET_ROOT"] = "/evil"
        environment["DOTNET_STARTUP_HOOKS"] = "/evil.dll"
        environment["DOTNET_EnableDiagnostics"] = "1"
        environment["CORECLR_ENABLE_PROFILING"] = "1"
        environment["CORECLR_PROFILER"] = "/evil"
        environment["ANTCLOUD_ENGINE"] = "/tmp/engine"
        environment["ANTCLOUD_WEB_DIR"] = "/tmp/web"
        environment["SECRET_TOKEN"] = "leak"

        let result = EngineEnvironment.filter(environment)

        for key in needed {
            #expect(result[key] == "value-\(key)")
        }
        #expect(result["DOTNET_EnableDiagnostics"] == "0")
        #if DEBUG
        #expect(result["ANTCLOUD_ENGINE"] == "/tmp/engine")
        #expect(result["ANTCLOUD_WEB_DIR"] == "/tmp/web")
        #else
        #expect(result["ANTCLOUD_ENGINE"] == nil)
        #expect(result["ANTCLOUD_WEB_DIR"] == nil)
        #endif
        #expect(result["DYLD_INSERT_LIBRARIES"] == nil)
        #expect(result["DYLD_LIBRARY_PATH"] == nil)
        #expect(result["DOTNET_ROOT"] == nil)
        #expect(result["DOTNET_STARTUP_HOOKS"] == nil)
        #expect(result["CORECLR_ENABLE_PROFILING"] == nil)
        #expect(result["CORECLR_PROFILER"] == nil)
        #expect(result["SECRET_TOKEN"] == nil)
    }

    @Test func appAdditionsAreKeptButUnsafeOnesNeverPass() {
        let additions = [
            "ANTCLOUD_CLIENT_PATH": "/tmp/client",
            "CUSTOM_SETTING": "on",
            "DYLD_INSERT_LIBRARIES": "/evil.dylib",
            "DOTNET_ROOT": "/evil",
            "DOTNET_EnableDiagnostics": "1",
            "CORECLR_ENABLE_PROFILING": "1",
        ]

        let result = EngineEnvironment.filter(["HOME": "/Users/me"], adding: additions)

        #expect(result["HOME"] == "/Users/me")
        #expect(result["CUSTOM_SETTING"] == "on")
        #if DEBUG
        #expect(result["ANTCLOUD_CLIENT_PATH"] == "/tmp/client")
        #else
        #expect(result["ANTCLOUD_CLIENT_PATH"] == nil)
        #endif
        #expect(result["DYLD_INSERT_LIBRARIES"] == nil)
        #expect(result["DOTNET_ROOT"] == nil)
        #expect(result["DOTNET_EnableDiagnostics"] == "0")
        #expect(result["CORECLR_ENABLE_PROFILING"] == nil)
    }
}
