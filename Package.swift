// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IPMenubar",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "IPMenubar",
            path: "Sources/IPMenubar",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Network"),
                .linkedFramework("Security"),
            ]
        ),
    ]
)
