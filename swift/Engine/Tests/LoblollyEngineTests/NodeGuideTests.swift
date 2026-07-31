import Foundation
import Testing
@testable import LoblollyEngine

@Suite("Node guide")
struct NodeGuideTests {

    /// Every node type must be genuinely explained. A stub or a copy of the
    /// node's own name would defeat the point of the feature.
    @Test("Every node kind has a real three-part explanation")
    func allKindsExplained() {
        for kind in NodeKind.allExplainable {
            let explanation = NodeGuide.explain(kind)

            #expect(!explanation.title.isEmpty)
            for part in [explanation.whatItIs, explanation.whyChosen,
                         explanation.whatToWatch] {
                // A real sentence, not a stub. Deliberately not a length
                // threshold: "The query used TABLESAMPLE." is a complete and
                // correct answer, and padding it out would be worse writing.
                #expect(part.split(separator: " ").count >= 4,
                        "\(kind) has a stub: \(part)")
                #expect(part.hasSuffix("."), "\(kind) is missing punctuation: \(part)")
                #expect(part.first?.isUppercase == true,
                        "\(kind) is not a sentence: \(part)")
                #expect(!part.contains("TODO"))
                #expect(!part.contains("Optional("))
            }
            // The description must not merely restate the title.
            #expect(!explanation.whatItIs.hasPrefix(explanation.title))
        }
    }

    @Test("Explanations are distinct, not boilerplate")
    func explanationsAreDistinct() {
        let bodies = NodeKind.allExplainable.map { NodeGuide.explain($0).whatItIs }
        #expect(Set(bodies).count == bodies.count, "two node kinds share a description")

        let titles = NodeKind.allExplainable.map { NodeGuide.explain($0).title }
        #expect(Set(titles).count == titles.count)
    }

    @Test("The glossary lists every explainable kind, sorted")
    func glossaryIsComplete() {
        let glossary = NodeGuide.glossary
        #expect(glossary.count == NodeKind.allExplainable.count)
        #expect(glossary.map(\.title) == glossary.map(\.title).sorted())
        // `other` is a fallback for unrecognised types, not something to browse.
        #expect(!glossary.contains { $0.kind == .other })
    }

    @Test("Unrecognised node types still get a usable explanation")
    func unknownKindIsHandled() {
        let explanation = NodeGuide.explain(.other)
        #expect(!explanation.whatItIs.isEmpty)
        #expect(explanation.whatToWatch.contains("raw fields"))
    }

    // MARK: Node-specific variants

    @Test("A parallel node is described as parallel")
    func parallelVariantDiffers() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let parallel = try #require(
            document.allNodes.first { $0.parallelAware && $0.kind == .hashJoin })

        let explained = NodeGuide.explain(parallel)
        #expect(explained.title == "Parallel Hash Join")
        #expect(explained.whatItIs.contains("worker processes"))
        // The per-worker caveat is the thing most likely to mislead a reader.
        #expect(explained.whatToWatch.contains("per-worker averages"))

        // A non-parallel node of the same kind must not claim parallelism.
        let serial = NodeGuide.explain(.hashJoin)
        #expect(serial.title == "Hash Join")
        #expect(!serial.whatItIs.contains("worker processes"))
    }

    @Test("Explanations match the node title shown elsewhere in the UI")
    func titlesMatchNodeTitles() throws {
        for name in ["sample-plan-limit", "sample-plan-recursive"] {
            let document = try Fixtures.document(name)
            for node in document.allNodes where node.kind != .other {
                let explained = NodeGuide.explain(node)
                // The card, the inspector header and the explanation must all
                // name the node the same way.
                #expect(explained.title == node.title,
                        "guide says \"\(explained.title)\", card says \"\(node.title)\"")
            }
        }
    }

    @Test("The Limit explanation warns that its own time means nothing")
    func limitExplanationMatchesMetricGuide() {
        // This must agree with MetricGuide's structural flag for self time, or
        // the two halves of the UI contradict each other.
        let explanation = NodeGuide.explain(.limit)
        #expect(explanation.whatToWatch.contains("near zero"))
        #expect(explanation.whatToWatch.contains("Sort"))
    }

    @Test("Every explanation renders as a usable tooltip")
    func tooltipsAreWellFormed() {
        for kind in NodeKind.allExplainable {
            let tooltip = NodeGuide.explain(kind).tooltip
            #expect(tooltip.hasPrefix(NodeGuide.explain(kind).title))
            #expect(tooltip.contains("Why this was chosen:"))
            #expect(tooltip.contains("Watch for:"))
        }
    }
}
