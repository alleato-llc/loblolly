import Foundation

/// A trigger that fired during execution, reported alongside the plan.
public struct TriggerReport: Identifiable, Sendable, Hashable {
    public var id: String { name + relation }
    public let name: String
    /// The constraint it checks, for one that belongs to a constraint.
    public let constraint: String?
    public let relation: String
    public let time: Double
    public let calls: Double
}
