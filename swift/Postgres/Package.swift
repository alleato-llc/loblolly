// swift-tools-version: 6.0
import PackageDescription

// The connection to a server: running EXPLAIN, reading rows, and the console
// session. Shared by the app and the terminal tool, so the promise that a run
// is always rolled back is written once.
//
// Separate from the engine because the engine has no dependencies and this has
// PostgresNIO. It decides nothing about what a plan means.
let package = Package(
    name: "LoblollyPostgres",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LoblollyPostgres", targets: ["LoblollyPostgres"])
    ],
    dependencies: [
        .package(path: "../Engine"),
        .package(url: "https://github.com/vapor/postgres-nio.git", from: "1.33.1"),
    ],
    targets: [
        .target(
            name: "LoblollyPostgres",
            dependencies: [
                .product(name: "LoblollyEngine", package: "Engine"),
                .product(name: "PostgresNIO", package: "postgres-nio"),
            ])
    ])
