import Foundation
import LoblollyEngine

/// A curated example query shipped with the app.
struct SampleQuery: Identifiable, Codable, Sendable, Hashable {
    var id: String { name }
    let name: String
    let summary: String
    /// What the plan is expected to show -- useful when demoing or testing.
    let expect: String
    let sql: String
}

private struct SampleQueryFile: Codable {
    let queries: [SampleQuery]
}

extension SampleQuery {
    /// The curated queries shipped in `Samples/queries.json`.
    ///
    /// Returns an empty list rather than throwing: missing samples make the
    /// menu shorter, they do not stop the app working.
    static func loadBundled(from bundle: Bundle = .main) -> [SampleQuery] {
        guard let url = bundle.url(
            forResource: "queries", withExtension: "json", subdirectory: "fixtures")
            ?? bundle.url(forResource: "queries", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(SampleQueryFile.self, from: data)
        else { return [] }
        return file.queries
    }
}

