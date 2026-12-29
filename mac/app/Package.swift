// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Antcloud",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "AntcloudKit", targets: ["AntcloudKit"]),
        .executable(name: "Antcloud", targets: ["Antcloud"]),
    ],
    targets: [
        .target(
            name: "AntcloudKit",
            path: "Sources/AntcloudKit"
        ),
        // Vega, the helper that uses the PC. VegaKit thinks and talks; Vega is what is on the screen.
        .target(name: "VegaKit", path: "Sources/VegaKit"),
        .target(name: "Vega", dependencies: ["VegaKit"], path: "Sources/Vega"),
        .executableTarget(
            name: "Antcloud",
            dependencies: ["AntcloudKit", "Vega", "VegaKit"],
            path: "Sources/Antcloud",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("WebKit"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("AppIntents"),
                .linkedFramework("WidgetKit"),
            ]
        ),
        .testTarget(
            name: "AntcloudKitTests",
            dependencies: ["AntcloudKit"],
            path: "Tests/AntcloudKitTests"
        ),
        .testTarget(name: "VegaKitTests", dependencies: ["VegaKit"], path: "Tests/VegaKitTests"),
        .testTarget(name: "VegaTests", dependencies: ["Vega", "VegaKit"], path: "Tests/VegaTests"),
    ]
)
