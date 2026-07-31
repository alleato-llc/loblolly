// swift-tools-version: 6.0
import PackageDescription

// The analysis engine: EXPLAIN parsing, the plan model, the diagnostic rules,
// the metric and node vocabularies, tidy-tree layout, and the SQL lexer.
//
// Deliberately Foundation-only. No SwiftUI, no AppKit, no PostgresNIO — the app
// supplies the UI and the connection, and this decides what a plan means. That
// boundary existed informally before this was a package (the old test target
// compiled exactly these four directories), and `swift test` now enforces it:
// if anything here grew a UI dependency, the package would stop building.
//
// It is also the line a port in another language would draw. Everything under
// `Sources/LoblollyEngine` has a direct equivalent in any implementation;
// everything in `../App` does not.
let package = Package(
    name: "LoblollyEngine",
    platforms: [
        // Matches the app. Nothing here needs it — the engine would build for
        // older releases — but keeping them equal avoids a second answer to
        // "what does Loblolly support?".
        .macOS(.v14)
    ],
    products: [
        .library(name: "LoblollyEngine", targets: ["LoblollyEngine"])
    ],
    targets: [
        .target(name: "LoblollyEngine"),
        .testTarget(
            name: "LoblollyEngineTests",
            dependencies: ["LoblollyEngine"]),
    ])
