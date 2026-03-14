// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CalendarSync",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "CalendarSyncCore",
            targets: ["CalendarSyncCore"]
        )
    ],
    targets: [
        // Core library with testable utilities
        .target(
            name: "CalendarSyncCore",
            path: "Sources/Core"
        ),
        // Main executable
        .executableTarget(
            name: "CalendarSync",
            dependencies: ["CalendarSyncCore"],
            path: "Sources/App",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("EventKit")
            ]
        ),
        // Tests using Swift Testing framework
        .testTarget(
            name: "CalendarSyncTests",
            dependencies: ["CalendarSyncCore", "CalendarSync"]
        )
    ]
)
