import Foundation

/// Buffer accounting for a single node, as reported by `EXPLAIN (BUFFERS)`.
public struct BufferUsage: Sendable, Hashable {
    public var sharedHit = 0
    public var sharedRead = 0
    public var sharedDirtied = 0
    public var sharedWritten = 0
    public var localHit = 0
    public var localRead = 0
    public var localDirtied = 0
    public var localWritten = 0
    public var tempRead = 0
    public var tempWritten = 0

    public var isEmpty: Bool {
        self == BufferUsage()
    }

    /// Blocks that had to come from outside shared buffers.
    public var totalRead: Int { sharedRead + localRead }

    /// Temp block traffic in both directions. A spill writes its data and reads
    /// it back, so this is about twice the size of what spilled; `tempWritten`
    /// is that size.
    public var totalTemp: Int { tempRead + tempWritten }

    public var cacheHitRatio: Double? {
        let touched = sharedHit + sharedRead
        guard touched > 0 else { return nil }
        return Double(sharedHit) / Double(touched)
    }

    public static func - (lhs: BufferUsage, rhs: BufferUsage) -> BufferUsage {
        BufferUsage(
            sharedHit: max(0, lhs.sharedHit - rhs.sharedHit),
            sharedRead: max(0, lhs.sharedRead - rhs.sharedRead),
            sharedDirtied: max(0, lhs.sharedDirtied - rhs.sharedDirtied),
            sharedWritten: max(0, lhs.sharedWritten - rhs.sharedWritten),
            localHit: max(0, lhs.localHit - rhs.localHit),
            localRead: max(0, lhs.localRead - rhs.localRead),
            localDirtied: max(0, lhs.localDirtied - rhs.localDirtied),
            localWritten: max(0, lhs.localWritten - rhs.localWritten),
            tempRead: max(0, lhs.tempRead - rhs.tempRead),
            tempWritten: max(0, lhs.tempWritten - rhs.tempWritten))
    }

    public static func + (lhs: BufferUsage, rhs: BufferUsage) -> BufferUsage {
        BufferUsage(
            sharedHit: lhs.sharedHit + rhs.sharedHit,
            sharedRead: lhs.sharedRead + rhs.sharedRead,
            sharedDirtied: lhs.sharedDirtied + rhs.sharedDirtied,
            sharedWritten: lhs.sharedWritten + rhs.sharedWritten,
            localHit: lhs.localHit + rhs.localHit,
            localRead: lhs.localRead + rhs.localRead,
            localDirtied: lhs.localDirtied + rhs.localDirtied,
            localWritten: lhs.localWritten + rhs.localWritten,
            tempRead: lhs.tempRead + rhs.tempRead,
            tempWritten: lhs.tempWritten + rhs.tempWritten)
    }
}
