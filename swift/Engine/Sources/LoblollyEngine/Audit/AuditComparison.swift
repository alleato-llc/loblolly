import Foundation

/// Two runs of the same queries, side by side.
public struct AuditComparison: Sendable, Hashable {
    public struct Pair: Sendable, Hashable {
        public let before: QueryReport
        public let after: QueryReport
        /// Findings of the first run that the second does not have.
        public let fixed: [FindingReport]
        public let added: [FindingReport]

        init(before: QueryReport, after: QueryReport) {
            self.before = before
            self.after = after
            // Without a plan on both sides nothing can be said to have come or gone.
            let isComparable = before.error == nil && after.error == nil
            let old = isComparable ? AuditComparison.problems(before) : []
            let new = isComparable ? AuditComparison.problems(after) : []
            fixed = AuditComparison.only(in: old, notIn: new)
            added = AuditComparison.only(in: new, notIn: old)
        }

        var pagesGained: Double { (after.pages ?? 0) - (before.pages ?? 0) }
    }

    /// The queries in both. Ones with a new finding come first, and then those that
    /// gained the most pages.
    public let pairs: [Pair]
    /// Names of queries that are in one run only.
    public let gone: [String]
    public let new: [String]

    /// Queries are matched by name. Two runs of one query each need no name to go
    /// by.
    public init(before: [QueryReport], after: [QueryReport]) {
        if before.count == 1, after.count == 1 {
            pairs = [Pair(before: before[0], after: after[0])]
            gone = []
            new = []
            return
        }
        var pairs: [Pair] = []
        var new: [String] = []
        for report in after {
            if let other = before.first(where: { $0.name == report.name }) {
                pairs.append(Pair(before: other, after: report))
            } else {
                new.append(report.name)
            }
        }
        self.pairs = pairs.enumerated().sorted { a, b in
            let (left, right) = (a.element, b.element)
            if left.added.isEmpty != right.added.isEmpty { return right.added.isEmpty }
            if left.pagesGained != right.pagesGained { return left.pagesGained > right.pagesGained }
            return a.offset < b.offset
        }.map(\.element)
        self.new = new
        let names = Set(after.map(\.name))
        gone = before.map(\.name).filter { !names.contains($0) }
    }

    private static func problems(_ report: QueryReport) -> [FindingReport] {
        report.problems + report.nested.flatMap(problems)
    }

    /// The findings of one list that the other has nothing like. Alike is the same
    /// rule on the same table, or on the same kind of node where there is no table:
    /// the figures in a finding change with every run, and so may its place in the
    /// plan.
    private static func only(
        in findings: [FindingReport], notIn others: [FindingReport]
    ) -> [FindingReport] {
        func key(_ finding: FindingReport) -> [String?] {
            [finding.rule, finding.table ?? finding.node]
        }
        var others = others.map(key)
        return findings.filter { finding in
            guard let index = others.firstIndex(of: key(finding)) else { return true }
            others.remove(at: index)
            return false
        }
    }
}
