import Foundation
import Testing
@testable import LoblollyEngine

@Suite("Parallel subtree detection")
struct ParallelSubtreeTests {

    @Test("Marks everything below a Gather, but not the Gather itself")
    func marksParallelSubtree() throws {
        let document = try Fixtures.document("sample-plan-limit")

        let gather = try #require(document.allNodes.first { $0.kind == .gather })
        // The Gather runs in the leader and collects; its own loops are ordinary.
        #expect(!document.parallelSubtreeNodeIDs.contains(gather.id))

        for node in gather.flattened where node.id != gather.id {
            #expect(document.parallelSubtreeNodeIDs.contains(node.id),
                    "\(node.title) is below the Gather and should be marked")
        }
        // Nothing above the Gather is parallel.
        let limit = try #require(document.allNodes.first { $0.kind == .limit })
        #expect(!document.parallelSubtreeNodeIDs.contains(limit.id))
    }

    @Test("A serial plan has no parallel subtree")
    func serialPlanIsEmpty() throws {
        let document = try Fixtures.document("sample-plan-spill")
        #expect(!document.usedParallelWorkers)
        #expect(document.parallelSubtreeNodeIDs.isEmpty)
    }

    @Test("Recursive re-execution is not mistaken for parallelism")
    func recursiveIsNotParallel() throws {
        let document = try Fixtures.document("sample-plan-recursive")
        // This plan has nodes with loops > 1 that are genuine re-executions.
        let looped = document.allNodes.filter { $0.metrics.actualLoops > 1 }
        #expect(!looped.isEmpty)
        for node in looped {
            #expect(!document.parallelSubtreeNodeIDs.contains(node.id),
                    "\(node.title) loops from recursion, not from workers")
        }
    }
}

@Suite("Metric guide")
struct MetricGuideTests {

    static let allFixtures = [
        "sample-plan-spill", "sample-plan-misestimate",
        "sample-plan-recursive", "sample-plan-partitions", "sample-plan-limit",
    ]

    /// Every metric that applies to any node must be fully populated. A blank
    /// label or an empty tooltip is a silent hole in the UI.
    @Test("Every presented metric is complete and readable", arguments: allFixtures)
    func metricsAreComplete(name: String) throws {
        let document = try Fixtures.document(name)

        for node in document.allNodes {
            for kind in MetricKind.allCases {
                guard let presented = MetricGuide.present(kind, for: node, in: document)
                else { continue }

                #expect(!presented.label.isEmpty)
                #expect(!presented.rawKey.isEmpty)
                #expect(!presented.value.isEmpty)
                #expect(!presented.explanation.isEmpty)

                for text in [presented.label, presented.value, presented.explanation] {
                    #expect(!text.contains("Optional("),
                            "\(kind) on \(node.title): \(text)")
                    #expect(!text.contains("nil"), "\(kind) on \(node.title): \(text)")
                }
                // Multi-line literals must be reflowed, or tooltips wrap to the
                // source file's line breaks rather than to their container.
                #expect(!presented.explanation.contains("\n"),
                        "\(kind) explanation was not reflowed")
                #expect(!presented.explanation.contains("  "),
                        "\(kind) explanation has leftover indentation")
            }
        }
    }

    @Test("Grouping covers every presented metric exactly once", arguments: allFixtures)
    func groupingIsComplete(name: String) throws {
        let document = try Fixtures.document(name)
        for node in document.allNodes {
            let flat = MetricGuide.metrics(for: node, in: document)
            let grouped = MetricGuide.groupedMetrics(for: node, in: document)
                .flatMap(\.metrics)
            #expect(Set(flat.map(\.kind)) == Set(grouped.map(\.kind)))
            #expect(flat.count == grouped.count)
            // No empty sections.
            for (_, items) in MetricGuide.groupedMetrics(for: node, in: document) {
                #expect(!items.isEmpty)
            }
        }
    }

    // MARK: The two cases that prompted this feature

    /// A Limit's self time is arithmetically real but diagnostically empty --
    /// it can only ever be near zero, because a Limit does no work of its own.
    @Test("A Limit's self time is flagged as structural and explained")
    func limitSelfTimeIsStructural() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let limit = try #require(document.allNodes.first { $0.kind == .limit })

        let presented = try #require(
            MetricGuide.present(.selfTime, for: limit, in: document))

        #expect(presented.isStructural)
        #expect(presented.label == "Time in this node")
        let text = presented.explanation.lowercased()
        #expect(text.contains("counts rows and stops"))
        // It must point at where the time actually went.
        #expect(text.contains("child") || text.contains("underneath"))
    }

    /// A Sort's self time, by contrast, is real work and must not be dimmed.
    @Test("A Sort's self time is real work, not structural")
    func sortSelfTimeIsReal() throws {
        let document = try Fixtures.document("sample-plan-spill")
        let sort = try #require(document.allNodes.first { $0.kind == .sort })

        let presented = try #require(
            MetricGuide.present(.selfTime, for: sort, in: document))
        #expect(!presented.isStructural)
        #expect(presented.explanation.lowercased().contains("comparing"))
    }

    /// The headline case: `Loops: 3` under a Gather means three processes, not
    /// three repetitions, and the explanation must say so.
    @Test("Loops under a Gather is explained as processes, not repetitions")
    func parallelLoopsExplained() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let node = try #require(document.allNodes.first {
            $0.metrics.actualLoops > 1 && document.parallelSubtreeNodeIDs.contains($0.id)
        })

        let presented = try #require(
            MetricGuide.present(.timesExecuted, for: node, in: document))
        let text = presented.explanation.lowercased()

        #expect(text.contains("processes"))
        #expect(text.contains("worker"))
        #expect(text.contains("leader"))
        // Must actively correct the wrong reading.
        #expect(text.contains("did not run"))
        #expect(!text.contains("once per row"))
    }

    /// The same number under a Recursive Union means the opposite.
    @Test("Loops under a Recursive Union is explained as re-execution")
    func recursiveLoopsExplained() throws {
        let document = try Fixtures.document("sample-plan-recursive")
        let node = try #require(document.allNodes.first {
            $0.metrics.actualLoops > 1 && $0.parentRelationship != "Inner"
        })

        let presented = try #require(
            MetricGuide.present(.timesExecuted, for: node, in: document))
        let text = presented.explanation.lowercased()

        #expect(text.contains("separate times") || text.contains("re-run")
                || text.contains("re-executed"))
        // Crucially, it must NOT claim parallelism.
        #expect(!text.contains("worker"))
        #expect(!text.contains("leader"))
    }

    @Test("Rows under a Gather are described as a per-process average")
    func parallelRowsExplained() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let node = try #require(document.allNodes.first {
            $0.metrics.actualLoops > 1 && document.parallelSubtreeNodeIDs.contains($0.id)
        })
        let presented = try #require(
            MetricGuide.present(.rowsProduced, for: node, in: document))
        #expect(presented.explanation.lowercased().contains("average"))
        #expect(presented.explanation.lowercased().contains("not the total"))
    }

    // MARK: Consistency with the rest of the analysis

    @Test("Estimate accuracy defers to estimateErrorIsGenuine")
    func estimateAccuracyMatchesAnalysis() throws {
        let document = try Fixtures.document("sample-plan-limit")

        let sort = try #require(document.allNodes.first { $0.kind == .sort })
        let sortMetric = try #require(
            MetricGuide.present(.estimateError, for: sort, in: document))
        // Suppressed by the LIMIT rule, so it must be flagged structural, and
        // the reason belongs in the tooltip rather than crammed into the value.
        #expect(sortMetric.isStructural)
        #expect(sortMetric.value == "not comparable here")
        #expect(sortMetric.explanation.contains("LIMIT"))

        let hashJoin = try #require(
            document.allNodes.first { $0.kind == .hashJoin && $0.parallelAware })
        let joinMetric = try #require(
            MetricGuide.present(.estimateError, for: hashJoin, in: document))
        #expect(!joinMetric.isStructural)
    }

    /// Regression test for a label/value polarity clash.
    ///
    /// "Estimate accuracy: none — estimate matched" parsed as *zero accuracy*,
    /// the exact opposite of the intended "no error", because the label was
    /// positively framed and the value negatively framed. Labels must stay
    /// neutral nouns so the value alone carries the verdict.
    @Test("A metric label never contradicts its own value", arguments: allFixtures)
    func labelAndValueDoNotContradict(name: String) throws {
        let document = try Fixtures.document(name)
        // Words that flip meaning depending on how the label is framed.
        let negations = ["none", "n/a", "no error", "zero"]

        for node in document.allNodes {
            for kind in MetricKind.allCases {
                guard let presented = MetricGuide.present(kind, for: node, in: document)
                else { continue }
                let label = presented.label.lowercased()
                let value = presented.value.lowercased()

                let labelIsPositive = label.contains("accuracy") || label.contains("accurate")
                let valueIsNegative = negations.contains { value.hasPrefix($0) }
                #expect(!(labelIsPositive && valueIsNegative),
                        "\"\(presented.label): \(presented.value)\" reads as its own opposite")
            }
        }
    }

    @Test("A perfect estimate reads as good news, and shows both numbers")
    func exactEstimateReadsClearly() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let limit = try #require(document.allNodes.first { $0.kind == .limit })

        let presented = try #require(
            MetricGuide.present(.estimateError, for: limit, in: document))

        #expect(presented.label == "Row estimate")
        #expect(presented.value == "accurate")
        // The verdict must be checkable, not just asserted. Case-insensitive:
        // the sentence is capitalised.
        let text = presented.explanation.lowercased()
        #expect(text.contains("predicted"))
        #expect(text.contains("actual"))
    }

    @Test("Cost explanation warns that units are not milliseconds")
    func costUnitsAreExplained() throws {
        let document = try Fixtures.document("sample-plan-spill")
        let presented = try #require(
            MetricGuide.present(.estimatedCost, for: document.root, in: document))
        let text = presented.explanation.lowercased()
        #expect(text.contains("not milliseconds"))
    }

    /// The raw dump and the modelled metrics have to partition the node's keys
    /// between them. Overlap shows a field twice; a gap loses one silently.
    @Test("Unmodelled fields are exactly what is not shown elsewhere",
          arguments: allFixtures)
    func unmodelledFieldsPartitionTheKeys(name: String) throws {
        let document = try Fixtures.document(name)

        for node in document.allNodes {
            let extras = MetricGuide.unmodelledFields(of: node)
            let keys = extras.map(\.key)

            #expect(keys == keys.sorted(), "\(node.title): raw fields are unordered")
            #expect(Set(keys).count == keys.count, "\(node.title): duplicate key")

            for key in keys {
                #expect(!MetricGuide.keysShownElsewhere.contains(key),
                        "\(node.title): \(key) is already displayed elsewhere")
                #expect(node.raw[key] != nil)
            }

            // Nothing Postgres reported may be dropped on the floor.
            let accounted = Set(keys).union(MetricGuide.keysShownElsewhere)
            #expect(Set(node.raw.keys).subtracting(accounted).isEmpty,
                    "\(node.title): reported keys nobody renders")
        }
    }

    @Test("Tooltip leads with the raw EXPLAIN key")
    func tooltipIncludesRawKey() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let limit = try #require(document.allNodes.first { $0.kind == .limit })
        let presented = try #require(
            MetricGuide.present(.selfTime, for: limit, in: document))
        #expect(presented.tooltip.hasPrefix(presented.rawKey))
        #expect(presented.tooltip.contains(presented.explanation))
    }
}
