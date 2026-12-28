// swift-tools-version: 6.2
import PackageDescription

// The terminal front end: `loblolly` prints a plan, `loblolly --tui` explores
// one. A second host for the engine, beside the app, so it decides nothing
// about what a plan means.
//
// A package of its own so that only this needs the sibling `tint` checkout. The
// engine and the app build without it.
let package = Package(
    name: "LoblollyTerminal",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "loblolly", targets: ["loblolly"]),
        .library(name: "LoblollyTerminal", targets: ["LoblollyTerminal"]),
    ],
    dependencies: [
        .package(path: "../Engine"),
        .package(path: "../Postgres"),
        .package(path: "../../../tint"),
    ],
    targets: [
        .target(
            name: "LoblollyTerminal",
            dependencies: [
                .product(name: "LoblollyEngine", package: "Engine"),
                .product(name: "LoblollyPostgres", package: "Postgres"),
                .product(name: "Tint", package: "tint"),
            ]),
        .executableTarget(name: "loblolly", dependencies: ["LoblollyTerminal"]),
        .testTarget(
            name: "LoblollyTerminalTests",
            dependencies: [
                "LoblollyTerminal",
                .product(name: "LoblollyEngine", package: "Engine"),
                .product(name: "LoblollyPostgres", package: "Postgres"),
                .product(name: "Tint", package: "tint"),
            ]),
    ])
