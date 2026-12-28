import Foundation
import Testing
@testable import LoblollyEngine

@Suite("Query pipeline")
struct QueryPipelineTests {

    /// Shaped as Postgres 17 sends it, for `PREPARE x AS SELECT ...`.
    private func notice(_ title: String, _ elapsed: String) -> ServerNotice {
        ServerNotice(severity: "LOG", message: title, detail: """
            ! system usage stats:
            !\t0.000147 s user, 0.000147 s system, \(elapsed) s elapsed
            !\t[0.000695 s user, 0.000695 s system total]
            !\t17176 kB max resident size
            """)
    }

    @Test("The statement inside the PREPARE is the one that is timed")
    func lastOfEachKind() {
        let statistics = ServerStatistics(notices: [
            notice("PARSER STATISTICS", "0.000026"),
            notice("PARSE ANALYSIS STATISTICS", "0.000002"),
            notice("REWRITER STATISTICS", "0.000002"),
            notice("PARSE ANALYSIS STATISTICS", "0.000294"),
            notice("REWRITER STATISTICS", "0.000007"),
        ])
        guard case .measured(let parse, let analyse, let rewrite) = statistics else {
            Issue.record("not measured: \(statistics)")
            return
        }
        #expect(abs(parse - 0.026) < 1e-9)
        #expect(abs(analyse - 0.294) < 1e-9)
        #expect(abs(rewrite - 0.007) < 1e-9)
    }

    @Test("Missing messages are reported as missing, not as zero")
    func incomplete() {
        let statistics = ServerStatistics(notices: [notice("PARSER STATISTICS", "0.000026")])
        guard case .unavailable = statistics else {
            Issue.record("should be unavailable")
            return
        }
    }

    @Test("A saved plan has two of the five steps, and says why")
    func savedPlan() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let pipeline = QueryPipeline(document: document)
        #expect(pipeline.entries.map(\.step) == [.parse, .analyse, .rewrite, .plan, .execute])
        #expect(pipeline.entries.map { $0.duration == nil } == [true, true, true, false, false])
        #expect(pipeline.note != nil)
        #expect(abs(pipeline.entries.map(\.share).reduce(0, +) - 1) < 1e-9)
    }

    // MARK: - Notices in the byte stream

    private func message(_ type: Character, _ body: [UInt8]) -> [UInt8] {
        let length = UInt32(body.count + 4)
        return [type.asciiValue!]
            + (0..<4).reversed().map { UInt8(truncatingIfNeeded: length >> ($0 * 8)) } + body
    }

    @Test("Notices are found however the bytes are cut up")
    func scanning() {
        let fields = "SLOG\0VLOG\0C00000\0MPARSER STATISTICS\0Dline one\nline two\0\0"
        let stream = message("D", Array(repeating: 78, count: 300))   // a row full of "N"
            + message("N", Array(fields.utf8))
            + message("1", [])
            + message("N", Array("VNOTICE\0Mhello\0\0".utf8))
            + message("Z", [73])
        let expected = [
            ServerNotice(severity: "LOG", message: "PARSER STATISTICS", detail: "line one\nline two"),
            ServerNotice(severity: "NOTICE", message: "hello", detail: ""),
        ]
        for size in [1, 2, 3, 7, 64, 301, stream.count] {
            var scanner = NoticeScanner()
            var found: [ServerNotice] = []
            for start in stride(from: 0, to: stream.count, by: size) {
                found += scanner.scan(stream[start..<min(start + size, stream.count)])
            }
            #expect(found == expected, "in pieces of \(size)")
        }
    }
}
