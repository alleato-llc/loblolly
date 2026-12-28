import Foundation
import Testing
@testable import LoblollyEngine

/// Loads the shared test vectors from the repo root.
///
/// The fixtures live at `<repo>/fixtures/`, outside this package, because every
/// implementation should validate against byte-identical inputs — they are
/// genuine `EXPLAIN (ANALYZE, BUFFERS, VERBOSE, SETTINGS, FORMAT JSON)` output
/// captured from the Docker database, not hand-written.
///
/// Resolved from `#filePath` rather than copied in as SwiftPM resources,
/// because a package cannot declare resources outside its own directory.
/// Duplicating them into the package would mean two copies drifting apart, and
/// the whole point is that there is one set.
enum Fixtures {

    /// `<repo>/`, walked up from this file:
    /// `swift/Engine/Tests/LoblollyEngineTests/Fixtures.swift`.
    static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // -> LoblollyEngineTests/
            .deletingLastPathComponent()   // -> Tests/
            .deletingLastPathComponent()   // -> Engine/
            .deletingLastPathComponent()   // -> swift/
            .deletingLastPathComponent()   // -> repo root
    }

    static var plansDirectory: URL {
        repositoryRoot.appendingPathComponent("fixtures/plans", isDirectory: true)
    }

    static var themesDirectory: URL {
        repositoryRoot.appendingPathComponent("themes", isDirectory: true)
    }

    static func plan(_ name: String) throws -> String {
        let url = plansDirectory.appendingPathComponent("\(name).json")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw FixtureError.missing(url.path)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The plan captured for a rule, with its problem or after the remedy. See
    /// `scripts/capture_rules.py`.
    static func rulePlan(_ rule: RuleID, fires: Bool) throws -> ExplainDocument {
        let name = "\(rule.rawValue).\(fires ? "fires" : "quiet").json"
        let url = repositoryRoot.appendingPathComponent("fixtures/rules/\(name)")
        return try ExplainParser.parse(json: String(contentsOf: url, encoding: .utf8))
    }

    static func document(_ name: String, query: String? = nil) throws -> ExplainDocument {
        try ExplainParser.parse(json: plan(name), query: query)
    }

    /// Every bundled palette, loaded the way the app loads them.
    static func palettes() -> [Palette] {
        let urls = (try? FileManager.default
            .contentsOfDirectory(at: themesDirectory, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
        return ThemeCatalog.decode(urls)
    }

    enum FixtureError: Error, CustomStringConvertible {
        case missing(String)
        var description: String {
            switch self {
            case .missing(let path): return "fixture not found: \(path)"
            }
        }
    }
}
