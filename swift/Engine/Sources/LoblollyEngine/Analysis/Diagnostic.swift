import Foundation

/// How much a finding should worry you. Ordering matters: the summary, the
/// canvas colouring and the findings list all sort by this.
public enum Severity: Int, Comparable, Sendable, CaseIterable, Codable {
    case info = 0
    case low
    case moderate
    case high
    case critical

    public static func < (lhs: Severity, rhs: Severity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .info:     return "Note"
        case .low:      return "Low"
        case .moderate: return "Moderate"
        case .high:     return "High"
        case .critical: return "Critical"
        }
    }

    /// The label in small letters, as a report in JSON and a command line spell it.
    public var name: String { label.lowercased() }

    public init?(name: String) {
        guard let severity = Self.allCases.first(where: { $0.name == name }) else { return nil }
        self = severity
    }

    public var symbolName: String {
        switch self {
        case .info:     return "info.circle.fill"
        case .low:      return "circle.fill"
        case .moderate: return "exclamationmark.triangle.fill"
        case .high:     return "exclamationmark.octagon.fill"
        case .critical: return "flame.fill"
        }
    }
}

/// Identifies which rule produced a finding, so findings stay stable across
/// re-analysis and the UI can group or suppress by rule.
public enum RuleID: String, Sendable, Codable, CaseIterable {
    case hotspot
    case rowMisestimate
    case sequentialScan
    case growingScan
    case diskSort
    case hashSpill
    case tempFiles
    case heapFetches
    case lossyBitmap
    case nestedLoopBlowup
    case filterDiscard
    case joinFilterDiscard
    case parallelShortfall
    case ioBound
    case memoizeIneffective
    case planningDominates
    case triggerOverhead
    case jitOverhead
    case noAnalyze
}

/// One observation about a plan, optionally anchored to a node.
public struct Diagnostic: Identifiable, Sendable, Hashable {
    public let rule: RuleID
    public let severity: Severity
    /// Short enough for a list row.
    public let title: String
    /// What was actually measured.
    public let detail: String
    /// What to do about it. `nil` when the finding is purely descriptive.
    public let recommendation: String?
    /// A `CREATE INDEX` worth trying, ready to copy.
    public var suggestedIndex: String?
    /// The node this is about, if it is about one node.
    public let nodeID: Int?
    /// A single headline number, shown as a badge (`60x`, `68%`, `12 MB`).
    public let metric: String?
    /// How much of the plan's work this finding is about, 0...1. Decides the
    /// order among findings of equal severity.
    public var share: Double = 0
    /// Every node the finding covers. More than `nodeID` only when the same
    /// thing was found on several partitions of one table.
    public var affectedNodeIDs: [Int] = []

    public var id: String { "\(rule.rawValue)#\(nodeID.map(String.init) ?? "plan")" }
}
