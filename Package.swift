// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CalendarSync",
    platforms: [
        .macOS(.v13)
    ],
    targets: [
        .executableTarget(
            name: "CalendarSync",
            path: "Sources",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("EventKit")
            ]
        )
    ]
)
