// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Antcloud",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AntcloudKit", targets: ["AntcloudKit"]),
        .executable(name: "Antcloud", targets: ["Antcloud"]),
    ],
    targets: [
        .target(
            name: "AntcloudKit",
            path: "Sources/AntcloudKit"
        ),
        .executableTarget(
            name: "Antcloud",
            dependencies: ["AntcloudKit"],
            path: "Sources/Antcloud",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("WebKit"),
                .linkedFramework("UserNotifications"),
            ]
        ),
        .testTarget(
            name: "AntcloudKitTests",
            dependencies: ["AntcloudKit"],
            path: "Tests/AntcloudKitTests"
        ),
    ]
)
