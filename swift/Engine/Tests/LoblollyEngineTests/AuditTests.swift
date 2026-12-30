import Foundation
import Testing
@testable import LoblollyEngine

/// Statements in files, their parameters, and reports on many of them. The reports
/// themselves are held to the other implementation's by `scripts/parity.py`.
@Suite("Audits")
struct AuditTests {

    private func report(_ name: String, _ rule: RuleID, fires: Bool) throws -> QueryReport {
        let document = try Fixtures.rulePlan(rule, fires: fires)
        return QueryReport(
            name: name, document: document, findings: DiagnosticEngine.analyze(document))
    }

    // MARK: Statements

    @Test("Statements are split outside of strings and comments")
    func split() {
        let sql = "-- one; two\nSELECT ';' AS a, $$;$$;\n;; /* ; */ SELECT 2 -- end"
        #expect(SQLStatement.all(in: sql).map(\.sql) == ["SELECT ';' AS a, $$;$$", "SELECT 2"])
        // One alone keeps its comments, so that positions in it stay right.
        #expect(SQLStatement.all(in: "-- hi\nSELECT 1;").map(\.sql) == ["-- hi\nSELECT 1;"])
        #expect(SQLStatement.all(in: " -- nothing\n;").isEmpty)
    }

    @Test("sqlc's names and parameters")
    func sqlc() {
        let found = SQLStatement.all(in: """
            -- name: Get :one
            SELECT sqlc.embed(n), $1, 'é😀' FROM n WHERE a = @status AND b <@ @tags \
            AND c = sqlc.narg('a_b') AND d=@status AND e @> '{}' AND f = '@no';
            /* name: Other :exec */ DELETE FROM n
            """)
        #expect(found.map(\.name) == ["Get", "Other"])
        #expect(found[0].sql == "SELECT n.*, $1, 'é😀' FROM n WHERE a = $2 AND b <@ $3 "
            + "AND c = $4 AND d=$2 AND e @> '{}' AND f = '@no'")
        #expect(found[0].parameters == [2: "status", 3: "tags", 4: "a_b"])
        // Without a name it is not a file for sqlc, and @ is an operator.
        #expect(SQLStatement.all(in: "SELECT @x")[0].sql == "SELECT @x")
        #expect(SQLStatement.parameterCount(in: "SELECT $2::int, $10, '$99', $a$ $98 $a$") == 10)
    }

    @Test("Values for parameters")
    func values() throws {
        var parameters = try QueryParameters(json: #"""
            { "tenant": 7, "status": "all", "Get": { "status": "open", "2": null },
              "ids": [1, "a\"b", null, [true]] }
            """#)
        func values(_ query: String, _ sql: String) throws -> [String?] {
            let statement = SQLStatement.all(in: "-- name: \(query) :one\n\(sql)")[0]
            return try parameters.values(for: statement, called: query)
        }
        #expect(try values("Get", "SELECT @status, @tenant, @ids")
            == ["open", nil, #"{"1","a\"b",NULL,{"true"}}"#])
        #expect(try values("Other", "SELECT @status") == ["all"])
        #expect(throws: QueryParametersError(
            "There is no value for $1, nope. Give one with --param 1=VALUE, or in a --params file.")
        ) { try values("Other", "SELECT $1, @nope") }
        parameters.set("1", to: "x")
        parameters.set("nope", to: nil)
        #expect(try values("Other", "SELECT $1, @nope") == ["x", nil])
        for mistake in ["", "[]", #"{"a": {"b": {}}}"#, #"{"a": [{}]}"#] {
            #expect(throws: QueryParametersError.self) { try QueryParameters(json: mistake) }
        }
    }

    // MARK: Findings

    @Test("The index suggested for a real plan is the one that fixed it", arguments: [
        (RuleID.growingScan, "CREATE INDEX ON tenant (id);"),
        (.sequentialScan, "CREATE INDEX ON item (id);"),
        (.filterDiscard, "CREATE INDEX ON item (scattered, grp);"),
    ])
    func index(rule: RuleID, expected: String) throws {
        let found = DiagnosticEngine.analyze(try Fixtures.rulePlan(rule, fires: true))
        #expect(found.first { $0.rule == rule }?.suggestedIndex == expected)
    }

    @Test("The foreign key behind a slow trigger is named")
    func foreignKey() throws {
        var document = try Fixtures.rulePlan(.triggerOverhead, fires: true)
        document.unindexedForeignKeys = ForeignKey.list(json: """
            [{"name": "other", "table": "public.a", "columns": ["b"], "references": "c", "rows": -1},
             {"name": "child_parent_id_fkey", "table": "public.child", "columns": ["parent_id"],
              "references": "public.parent", "rows": 20000}]
            """)
        #expect(document.unindexedForeignKeys.map(\.rows) == [20_000, nil])
        let found = DiagnosticEngine.analyze(document).first { $0.rule == .triggerOverhead }
        #expect(found?.suggestedIndex == "CREATE INDEX ON child (parent_id);")
        #expect(found?.recommendation?.contains("child_parent_id_fkey has no index") == true)
    }

    // MARK: Reports

    @Test("A report reads back as it was written")
    func roundTrip() throws {
        let reports = [
            try report("one", .sequentialScan, fires: true),
            try report("two", .triggerOverhead, fires: true),
            QueryReport.failed(
                name: "three", query: "SELECT \"\u{1b}\\\r\n", error: "no\n\"such\" table"),
        ]
        let json = AuditFile.json(reports)
        #expect(AuditFile.isAudit(json))
        #expect(!json.contains("\u{1b}"))
        let read = try AuditFile.read(json)
        // Figures are rounded once, and then stay as they are.
        #expect(AuditFile.json(read) == json)
        #expect(read[2] == reports[2])
        #expect(throws: AuditFileError.self) { try AuditFile.read("[]") }
        #expect(throws: AuditFileError.self) {
            try AuditFile.read(#"{"loblolly": 2, "queries": []}"#)
        }
    }

    @Test("The worst comes first, and what failed last")
    func order() throws {
        func some(_ name: String, _ pages: Double, _ time: Double, fires: Bool) throws -> QueryReport {
            var report = try report(name, .sequentialScan, fires: fires)
            (report.pages, report.executionMs) = (pages, time)
            return report
        }
        let reports = [
            QueryReport.failed(name: "failed", query: nil, error: "no"),
            try some("slow", 1, 900, fires: false), try some("large", 9_000, 1, fires: false),
            try some("bad", 5, 5, fires: true),
        ]
        func names(_ order: QueryReport.Order) -> [String] {
            QueryReport.ranked(reports, by: order).map(\.name)
        }
        #expect(names(.severity) == ["bad", "large", "slow", "failed"])
        #expect(names(.pages) == ["large", "bad", "slow", "failed"])
        #expect(names(.time) == ["slow", "bad", "large", "failed"])
    }

    @Test("A comparison goes by rule and table")
    func comparison() throws {
        let before = [
            try report("a", .sequentialScan, fires: true),
            try report("b", .sequentialScan, fires: true),
            try report("gone", .hotspot, fires: true),
        ]
        let after = [
            try report("a", .sequentialScan, fires: false),
            try report("b", .sequentialScan, fires: true),
            try report("new", .hotspot, fires: true),
        ]
        let comparison = AuditComparison(before: before, after: after)
        let a = try #require(comparison.pairs.first { $0.after.name == "a" })
        let b = try #require(comparison.pairs.first { $0.after.name == "b" })
        #expect(a.fixed.map(\.rule) == ["sequentialScan"] && a.added.isEmpty)
        #expect(b.fixed.isEmpty && b.added.isEmpty)
        #expect(comparison.gone == ["gone"] && comparison.new == ["new"])

        // A query that failed has not had anything fixed.
        let failed = QueryReport.failed(name: "a", query: nil, error: "no")
        #expect(AuditComparison(before: [before[0]], after: [failed]).pairs[0].fixed.isEmpty)
    }

    @Test("Statements inside functions are added up")
    func nested() throws {
        func message(_ query: String, _ time: Int) -> String {
            """
            duration: \(time).0 ms  plan:
            {"Query Text": "\(query)", "Plan": {"Node Type": "Seq Scan", "Relation Name": "t", \
            "Alias": "t", "Plan Rows": 1, "Actual Rows": 1, "Actual Loops": 1, \
            "Actual Total Time": \(time), "Rows Removed by Filter": 50000, "Shared Hit Blocks": 10}}
            """
        }
        let found = QueryReport.nested(in: [
            message("SELECT  1\\n FROM t", 5), message("SELECT 2", 7),
            message("SELECT  1\\n FROM t", 6), message("EXPLAIN (ANALYZE) SELECT f()", 50),
            "duration: nothing", "some notice {",
        ], rules: RuleSettings())
        #expect(found.map(\.name) == ["SELECT 1 FROM t", "SELECT 2"])
        #expect(found[0].calls == 2 && found[0].executionMs == 11 && found[0].pages == 20)
        // What is wrong in there counts for the query that called it.
        var outer = try report("outer", .sequentialScan, fires: false)
        #expect(!outer.reaches(.moderate))
        outer.nested = found
        #expect(outer.reaches(.moderate))
    }
}
