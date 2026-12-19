// swift-tools-version: 6.0
import PackageDescription

let domains = ["Core", "Intelligence", "Notes", "Persistence", "Settings", "GoogleCalendar"]

let package = Package(
    name: "ScribeKit",
    platforms: [.macOS("14.2")],
    products: (domains + ["Fixtures"]).map { .library(name: $0, targets: [$0]) },
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    ],
    targets: [
        .target(name: "Core"),
        .target(name: "Intelligence", dependencies: ["Core"]),
        .target(name: "Notes", dependencies: ["Core"]),
        .target(name: "Persistence", dependencies: ["Core", .product(name: "GRDB", package: "GRDB.swift")]),
        .target(name: "Settings", dependencies: ["Core"]),
        .target(name: "GoogleCalendar", dependencies: ["Core"]),
        // Synthetic LLM for the app's UI-testing mode. No domain depends on it.
        .target(name: "Fixtures", dependencies: ["Core"]),

        .executableTarget(
            name: "scribe",
            dependencies: [
                "Core", "Intelligence", "Persistence", "Settings",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            path: "Tools/ScribeCLI"),

        .testTarget(name: "CoreTests", dependencies: ["Core"]),
        .testTarget(name: "IntelligenceTests", dependencies: ["Core", "Intelligence"]),
        .testTarget(name: "NotesTests", dependencies: ["Core", "Notes"]),
        .testTarget(name: "PersistenceTests", dependencies: ["Core", "Persistence"]),
        .testTarget(name: "SettingsTests", dependencies: ["Core", "Settings"]),
        .testTarget(name: "GoogleCalendarTests", dependencies: ["GoogleCalendar"]),
    ]
)
