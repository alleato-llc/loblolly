import Foundation

/// One metric, ready to render.
public struct MetricPresentation: Identifiable, Sendable, Hashable {
    public let kind: MetricKind
    /// Plain-language name, e.g. "Time in this node".
    public let label: String
    /// The EXPLAIN vocabulary this comes from, so a reader can map it back to
    /// psql output and the Postgres documentation.
    public let rawKey: String
    public let value: String
    /// Node-aware prose. Shown as the tooltip.
    public let explanation: String
    /// True when the number is real but carries no signal for this node type --
    /// a `Limit`'s self time, for instance. Rendered dimmed.
    public let isStructural: Bool
    public let severity: Severity?

    public var id: String { kind.rawValue }

    /// The full tooltip: raw key first, then the explanation.
    public var tooltip: String { "\(rawKey)\n\n\(explanation)" }
}
