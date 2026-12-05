// swift-tools-version:5.9
import PackageDescription

// Package.swift exposes the Core library only. The macOS app target is owned
// by `Alfos.xcodeproj` (Sources/AlfosApp is referenced directly from the
// Xcode project, not from SPM, so signing / entitlements / Info.plist are
// configured in one place). The local SPM library plugs into Xcode as a
// regular package dependency named "AlfosCore": same shape as GRDB,
// Alamofire, etc. The test entry point is `scripts/test.sh`.
let package = Package(
    name: "AlfosCore",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AlfosCore", targets: ["AlfosCore"]),
        // OSAScript action harness CLI. Tool registry → guardrails (audit +
        // pending approvals) → osascript against native Mac apps. The autonomous
        // identity launchd execs; embedded in the app at Contents/Helpers/alfos.
        .executable(name: "alfos", targets: ["AlfosCLI"]),
        // Thin MCP shim: exposes the SAME AlfosCore Tools over MCP stdio for
        // GUI agents (Claude Desktop / ChatGPT), routed through the
        // SAME HarnessRunner (YOLO gate + approval queue + audit). Self-contained
        // stdio transport over the harness: no socket, no running app required.
        // Embedded in the app at Contents/Helpers/alfos-mcp.
        .executable(name: "alfos-mcp", targets: ["AlfosMCP"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "6.29.0"),
    ],
    targets: [
        .target(
            name: "AlfosCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            path: "Sources/AlfosCore",
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "AlfosCLI",
            dependencies: ["AlfosCore"],
            path: "Sources/AlfosCLI",
            exclude: ["Info.plist"],
            // Embed the calendar usage description into the binary's
            // __TEXT,__info_plist section: EventKit (cal.find) is auto-denied
            // without it. Relative path resolves from the package root, where
            // `swift build` runs. unsafeFlags is fine for a local executable.
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/AlfosCLI/Info.plist",
                ])
            ]
        ),
        .executableTarget(
            name: "AlfosMCP",
            dependencies: ["AlfosCore"],
            path: "Sources/AlfosMCP",
            exclude: ["Info.plist"],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/AlfosMCP/Info.plist",
                ])
            ]
        ),
        // Fresh post-pivot tests: currently the pure policy logic (the A.2
        // precedence matrix). Harness tests (OSAScript/Tools/PendingStore) TBD.
        .testTarget(
            name: "AlfosCoreTests",
            dependencies: [
                "AlfosCore",
            ],
            path: "Tests/AlfosCoreTests"
        ),
    ]
)
