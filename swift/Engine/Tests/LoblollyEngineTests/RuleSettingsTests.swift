import Foundation
import Testing
@testable import LoblollyEngine

@Suite("Rule settings")
struct RuleSettingsTests {

    private func fires(_ rule: RuleID, in document: ExplainDocument, _ json: String) throws -> Bool {
        var document = document
        document.rules = try RuleSettings(json: json)
        return DiagnosticEngine.analyze(document).contains { $0.rule == rule }
    }

    @Test("An empty file, or one that says what is already so, changes nothing", arguments: [
        "{}", #"{"off": [], "shortQueryMs": 10, "heapFetches": {"minFetches": 1000}}"#
    ])
    func nothingChanged(json: String) throws {
        #expect(try RuleSettings(json: json) == RuleSettings())
        #expect(try RuleSettings(json: json).note == nil)
    }

    @Test("What is not as usual is said")
    func note() throws {
        let rules = try RuleSettings(json: """
            {"off": ["jitOverhead", "diskSort"], "shortQueryMs": 0,
             "tempFiles": {"minMegabytes": 5}, "heapFetches": {"minShare": 0.5}}
            """)
        #expect(rules.note == "Changed limits: tempFiles, heapFetches, shortQueryMs. "
            + "Turned off: diskSort, jitOverhead.")
        #expect(rules[.heapFetchShare] == 0.5)
        #expect(rules[.heapFetches] == 1_000)
    }

    @Test("Mistakes are not passed over", arguments: [
        ("[]", "It has to be a JSON object."),
        (#"{"heapFetch": {}}"#, #"There is no rule or setting called "heapFetch"."#),
        (#"{"off": "hotspot"}"#, "off has to be a list of rules' names."),
        (#"{"off": ["hotspot", 1]}"#, "off has to be a list of rules' names."),
        (#"{"off": ["Hotspot"]}"#, #"There is no rule called "Hotspot"."#),
        (#"{"shortQueryMs": -1}"#, "shortQueryMs has to be a number, 0 or more."),
        (#"{"shortQueryMs": "5"}"#, "shortQueryMs has to be a number, 0 or more."),
        (#"{"diskSort": {}}"#, "diskSort has no limits. It can only be turned off."),
        (#"{"hotspot": 5}"#, "hotspot has to be an object with its limits."),
        (#"{"hotspot": {"minMS": 5}}"#,
         #"hotspot has no limit called "minMS". It has minShare and minMs."#),
        (#"{"hotspot": {"minMs": 0}}"#, "hotspot.minMs has to be a number above 0."),
        (#"{"hotspot": {"minMs": true}}"#, "hotspot.minMs has to be a number above 0."),
        (#"{"hotspot": {"minShare": 25}}"#,
         "hotspot.minShare has to be a number above 0 and at most 1.")
    ])
    func mistakes(json: String, message: String) {
        #expect(throws: RuleSettingsError(message)) { try RuleSettings(json: json) }
    }

    @Test("Every rule can be turned off", arguments: RuleID.allCases)
    func off(rule: RuleID) throws {
        let document = try Fixtures.rulePlan(rule, fires: true)
        #expect(try !fires(rule, in: document, #"{"off": ["\#(rule.rawValue)"]}"#))
    }

    /// Set to where it silences the rule on the plan captured for it. The three
    /// left out are a share that is all there can be on those plans, and
    /// `scripts/parity.py` varies them.
    @Test("Each limit is the one its rule goes by",
          arguments: RuleLimit.allCases.filter {
              ![.triggerShare, .heapFetchShare, .filterDiscarded].contains($0)
          })
    func limits(limit: RuleLimit) throws {
        let (rule, name, _) = limit.definition
        let value = name.hasPrefix("max") ? 0.01
            : name == "minDiscardedShare" ? 1 : name.hasSuffix("Share") ? 0.99 : 1e9
        let document = try Fixtures.rulePlan(rule, fires: true)
        #expect(try fires(rule, in: document, "{}"))
        #expect(try !fires(rule, in: document, #"{"\#(rule.rawValue)": {"\#(name)": \#(value)}}"#))
    }

    @Test("A short query is not told where its time went")
    func shortQuery() throws {
        func fires(after time: Double, _ json: String) throws -> Bool {
            try self.fires(.jitOverhead, in: ExplainParser.parse(json: """
                [{"Plan": {"Node Type": "Result", "Actual Total Time": 1, "Actual Rows": 1,
                  "Actual Loops": 1}, "Execution Time": \(time),
                  "JIT": {"Functions": 3, "Timing": {"Total": \(time)}}}]
                """), json)
        }
        #expect(try !fires(after: 9.9, "{}"))
        #expect(try fires(after: 10, "{}"))
        #expect(try fires(after: 9.9, #"{"shortQueryMs": 0}"#))
        #expect(try !fires(after: 10, #"{"shortQueryMs": 11}"#))
    }

    /// The badge, the finding and the prose go by one limit.
    @Test("Nothing disagrees with the findings")
    func consistent() throws {
        var document = try Fixtures.rulePlan(.rowMisestimate, fires: true)
        document.rules = try RuleSettings(json: #"{"off": ["rowMisestimate"]}"#)
        #expect(document.allNodes.allSatisfy { document.estimateSeverity(for: $0) == nil })
        let prose = PlanSummary.build(
            document: document, findings: DiagnosticEngine.analyze(document)).paragraphs.joined()
        #expect(!prose.contains("estimates are unreliable"))
        // Nor does it vouch for estimates that nobody looked at.
        #expect(!prose.contains("estimates track reality"))
    }

    /// As the Rust implementation writes it too.
    @Test("What is written is what is read")
    func roundTrip() throws {
        let file = """
            {
              "off": ["diskSort", "jitOverhead"],
              "shortQueryMs": 50,
              "hotspot": { "minShare": 0.07, "minMs": 2.5 },
              "heapFetches": { "minFetches": 5000 }
            }

            """
        #expect(try RuleSettings(json: file).json == file)
        #expect(RuleSettings().json == "{}\n")
    }

    @Test("A form takes percentages and refuses the rest")
    func form() {
        var rules = RuleSettings()
        func accepts(_ edit: (inout RuleSettings) -> Bool) -> Bool { edit(&rules) }
        let start = rules
        // Putting back what a field shows changes nothing.
        for limit in RuleLimit.allCases {
            #expect(accepts { $0.enter(start.entry(for: limit), for: limit) })
        }
        #expect(accepts { $0.enterShortQuery(start.shortQueryEntry) })
        #expect(rules == RuleSettings())

        #expect(accepts { $0.enter(" 7 ", for: .hotspotShare) })
        #expect(rules[.hotspotShare] == 0.07)
        #expect(rules.entry(for: .hotspotShare) == "7")
        #expect(accepts { $0.enterShortQuery("0") })
        for text in ["", "0", "101", "-5", "1,5", "1e1", "inf", "."] {
            #expect(!accepts { $0.enter(text, for: .hotspotShare) }, "\(text)")
        }
        #expect(rules[.hotspotShare] == 0.07)
        #expect(!accepts { $0.enterShortQuery("-1") })
        #expect(rules.shortQuery == 0)
    }
}
