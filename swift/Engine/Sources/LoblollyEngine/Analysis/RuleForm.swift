import Foundation

// The rules' settings as a form: what each rule and limit is called, and limits as
// people type them. Shares are percentages here and fractions in the file.

extension RuleID {
    /// What it looks for.
    public var title: String {
        switch self {
        case .hotspot: return "One node does much of the work"
        case .rowMisestimate: return "The row estimate is far off"
        case .sequentialScan: return "A sequential scan throws away most of what it reads"
        case .growingScan: return "A scan of a small table that will slow down as it grows"
        case .diskSort: return "A sort spills to disk"
        case .hashSpill: return "A hash spills to disk"
        case .tempFiles: return "A node writes temporary files"
        case .heapFetches: return "An index-only scan still visits the table"
        case .lossyBitmap: return "A bitmap runs out of memory"
        case .nestedLoopBlowup: return "A nested loop repeats its inner side many times"
        case .filterDiscard: return "A filter throws away most of what it is given"
        case .joinFilterDiscard: return "A join filter throws away many rows"
        case .parallelShortfall: return "Fewer parallel workers start than planned"
        case .ioBound: return "A node waits for the disk"
        case .memoizeIneffective: return "A Memoize cache seldom helps"
        case .planningDominates: return "Planning takes longer than running"
        case .triggerOverhead: return "Triggers take much of the run"
        case .jitOverhead: return "JIT compilation takes much of the run"
        case .noAnalyze: return "The plan has estimates only"
        }
    }
}

extension RuleLimit {
    public var label: String {
        switch self {
        case .hotspotShare: return "Share of the plan's work, at least"
        case .hotspotTime: return "Time of its own, at least"
        case .misestimateFactor: return "Off by a factor of at least"
        case .misestimateRows: return "Rows, at least"
        case .seqScanRows: return "Rows read, at least"
        case .seqScanDiscarded: return "Share thrown away, at least"
        case .growingScanRows: return "Rows read in one run, at least"
        case .growingScanDiscarded: return "Share thrown away, at least"
        case .tempMegabytes: return "Written, at least"
        case .heapFetches: return "Visits, at least"
        case .heapFetchShare: return "Visits as a share of rows, at least"
        case .nestedLoopRepeats: return "Repeats, at least"
        case .filterRows: return "Rows thrown away, at least"
        case .filterDiscarded: return "Share thrown away, at least"
        case .joinFilterRows: return "Rows thrown away, at least"
        case .ioBlocks: return "Blocks read, at least"
        case .ioShare: return "Share of its time spent waiting, at least"
        case .memoizeLookups: return "Lookups, at least"
        case .memoizeHitRatio: return "Share answered from the cache, below"
        case .planningTime: return "Planning time, more than"
        case .planningExecution: return "Execution time, at least"
        case .triggerShare: return "Share of the run, at least"
        case .jitShare: return "Share of the run, at least"
        }
    }

    /// What goes behind the number. Empty for one that has no unit.
    public var unit: String {
        switch self {
        case _ where isShare:             return "%"
        case .hotspotTime, .planningTime, .planningExecution: return "ms"
        case .tempMegabytes:              return "MB"
        default:                          return ""
        }
    }

    /// What a number typed for it has to be.
    public var requirement: String {
        isShare ? "This has to be a number above 0 and at most 100."
            : "This has to be a number above 0."
    }
}

extension RuleSettings {
    public static let shortQueryRequirement = "This has to be a number, 0 or more."

    /// A limit as a field shows it.
    public func entry(for limit: RuleLimit) -> String {
        Self.shown(self[limit] * (limit.isShare ? 100 : 1))
    }

    /// Takes what was typed. False, and nothing changed, if it will not do.
    public mutating func enter(_ text: String, for limit: RuleLimit) -> Bool {
        guard let number = Self.typed(text) else { return false }
        return setLimit(limit, to: number / (limit.isShare ? 100 : 1))
    }

    public var shortQueryEntry: String { Self.shown(shortQuery) }

    public mutating func enterShortQuery(_ text: String) -> Bool {
        guard let time = Self.typed(text) else { return false }
        setShortQuery(time)
        return true
    }

    /// Without the tail that a fraction times a hundred can have.
    private static func shown(_ number: Double) -> String {
        let rounded = (number * 1e6).rounded() / 1e6
        // One too small for that is better long than shown as 0.
        return written(rounded > 0 ? rounded : number)
    }

    /// Digits and a point: a comma is a thousand to some and a tenth to others.
    private static func typed(_ text: String) -> Double? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
              let number = Double(text), number.isFinite else { return nil }
        return number
    }
}
