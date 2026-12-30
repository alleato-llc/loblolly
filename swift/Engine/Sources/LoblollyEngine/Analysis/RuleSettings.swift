import Foundation

/// What a rule needs to see before it speaks.
public enum RuleLimit: CaseIterable, Sendable, Hashable {
    case hotspotShare, hotspotTime
    case misestimateFactor, misestimateRows
    case seqScanRows, seqScanDiscarded
    case growingScanRows, growingScanDiscarded
    case tempMegabytes
    case heapFetches, heapFetchShare
    case nestedLoopRepeats
    case filterRows, filterDiscarded
    case joinFilterRows
    case ioBlocks, ioShare
    case memoizeLookups, memoizeHitRatio
    case planningTime, planningExecution
    case triggerShare
    case jitShare

    /// Its rule, its name in the file and its default.
    var definition: (rule: RuleID, name: String, standard: Double) {
        switch self {
        case .hotspotShare:      return (.hotspot, "minShare", 0.25)
        // Or a trivial plan reports "100% of the work" for an index lookup.
        case .hotspotTime:       return (.hotspot, "minMs", 1)
        case .misestimateFactor: return (.rowMisestimate, "minFactor", 10)
        // 20x off on five rows is noise.
        case .misestimateRows:   return (.rowMisestimate, "minRows", 100)
        case .seqScanRows:       return (.sequentialScan, "minRows", 10_000)
        case .seqScanDiscarded:  return (.sequentialScan, "minDiscardedShare", 0.90)
        // For every run of the scan: a table of five rows read a thousand times
        // is not one that grows.
        case .growingScanRows:   return (.growingScan, "minRows", 1_000)
        case .growingScanDiscarded: return (.growingScan, "minDiscardedShare", 0.99)
        case .tempMegabytes:     return (.tempFiles, "minMegabytes", 1)
        case .heapFetches:       return (.heapFetches, "minFetches", 1_000)
        case .heapFetchShare:    return (.heapFetches, "minShare", 0.10)
        case .nestedLoopRepeats: return (.nestedLoopBlowup, "minRepeats", 10_000)
        case .filterRows:        return (.filterDiscard, "minRows", 10_000)
        case .filterDiscarded:   return (.filterDiscard, "minDiscardedShare", 0.90)
        case .joinFilterRows:    return (.joinFilterDiscard, "minRows", 10_000)
        case .ioBlocks:          return (.ioBound, "minBlocks", 1_000)
        case .ioShare:           return (.ioBound, "minShare", 0.30)
        case .memoizeLookups:    return (.memoizeIneffective, "minLookups", 1_000)
        case .memoizeHitRatio:   return (.memoizeIneffective, "maxHitShare", 0.50)
        case .planningTime:      return (.planningDominates, "minMs", 5)
        // Against less than this, any planning at all is the longer of the two.
        case .planningExecution: return (.planningDominates, "minExecutionMs", 1)
        case .triggerShare:      return (.triggerOverhead, "minShare", 0.10)
        case .jitShare:          return (.jitOverhead, "minShare", 0.20)
        }
    }

    /// The limits of a rule. None for one that can only be turned off.
    public static func of(_ rule: RuleID) -> [RuleLimit] {
        allCases.filter { $0.definition.rule == rule }
    }

    public var isShare: Bool { definition.name.hasSuffix("Share") }

    func allows(_ number: Double) -> Bool {
        number.isFinite && number > 0 && (!isShare || number <= 1)
    }
}

/// Which rules are on, and from where they start to fire: the defaults, but for
/// what somebody changed.
///
/// Only that is anyone's to choose. How severe a finding is stays the same for
/// everybody, or "High" would mean something else in each report. The format is
/// in `docs/ARCHITECTURE.md`.
public struct RuleSettings: Sendable, Hashable {
    private var off: Set<RuleID> = []
    private var changed: [RuleLimit: Double] = [:]
    private var changedShortQuery: Double?

    private static let offKey = "off"
    private static let shortQueryKey = "shortQueryMs"
    private static let standardShortQuery = 10.0

    public init() {}

    /// Reads the file. A mistake in it is an error: one that was passed over
    /// would look like a rule that does not work.
    public init(json: String) throws {
        let parsed: JSONValue
        do {
            parsed = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        } catch {
            throw RuleSettingsError("It is not valid JSON: \(Self.reason(for: error))")
        }
        guard case .object(let file) = parsed else {
            throw RuleSettingsError("It has to be a JSON object.")
        }
        // In the order of their names, so that which mistake is reported first
        // does not change from run to run.
        for (key, value) in Self.sorted(file) {
            if key == Self.offKey {
                off = try Self.rulesOff(value)
            } else if key == Self.shortQueryKey {
                // Zero says that no query is too short.
                guard let time = Self.number(value), time >= 0 else {
                    throw RuleSettingsError("\(key) has to be a number, 0 or more.")
                }
                setShortQuery(time)
            } else if let rule = RuleID(rawValue: key) {
                try change(rule, value)
            } else {
                throw RuleSettingsError("There is no rule or setting called \"\(key)\".")
            }
        }
    }

    private mutating func change(_ rule: RuleID, _ value: JSONValue) throws {
        let name = rule.rawValue
        let known = RuleLimit.of(rule)
        guard !known.isEmpty else {
            throw RuleSettingsError("\(name) has no limits. It can only be turned off.")
        }
        guard case .object(let given) = value else {
            throw RuleSettingsError("\(name) has to be an object with its limits.")
        }
        for (key, value) in Self.sorted(given) {
            guard let limit = known.first(where: { $0.definition.name == key }) else {
                let names = known.map(\.definition.name).joined(separator: " and ")
                throw RuleSettingsError(
                    "\(name) has no limit called \"\(key)\". It has \(names).")
            }
            guard let number = Self.number(value), setLimit(limit, to: number) else {
                let range = limit.isShare ? "above 0 and at most 1" : "above 0"
                throw RuleSettingsError("\(name).\(key) has to be a number \(range).")
            }
        }
    }

    public func isOff(_ rule: RuleID) -> Bool { off.contains(rule) }

    public subscript(limit: RuleLimit) -> Double {
        changed[limit] ?? limit.definition.standard
    }

    /// Runs shorter than this, in milliseconds, are not told where their time
    /// went: a large share of nothing is nothing.
    public var shortQuery: Double { changedShortQuery ?? Self.standardShortQuery }

    public mutating func setOff(_ rule: RuleID, _ isOff: Bool) {
        if isOff { off.insert(rule) } else { off.remove(rule) }
    }

    /// False, and nothing changed, for a number the limit cannot be.
    public mutating func setLimit(_ limit: RuleLimit, to number: Double) -> Bool {
        guard limit.allows(number) else { return false }
        changed[limit] = number == limit.definition.standard ? nil : number
        return true
    }

    /// In milliseconds, and not below zero.
    public mutating func setShortQuery(_ time: Double) {
        changedShortQuery = time == Self.standardShortQuery ? nil : time
    }

    /// The file for these settings: only what is not as it comes, so that a
    /// default that gets better reaches everybody who never touched it.
    public var json: String {
        var entries: [String] = []
        let names = RuleID.allCases.filter(off.contains).map { "\"\($0.rawValue)\"" }
        if !names.isEmpty {
            entries.append("\"\(Self.offKey)\": [\(names.joined(separator: ", "))]")
        }
        if let time = changedShortQuery {
            entries.append("\"\(Self.shortQueryKey)\": \(Self.written(time))")
        }
        for rule in RuleID.allCases {
            let limits = RuleLimit.of(rule).compactMap { limit in
                changed[limit].map { "\"\(limit.definition.name)\": \(Self.written($0))" }
            }
            if !limits.isEmpty {
                entries.append("\"\(rule.rawValue)\": { \(limits.joined(separator: ", ")) }")
            }
        }
        return entries.isEmpty ? "{}\n" : "{\n  \(entries.joined(separator: ",\n  "))\n}\n"
    }

    /// Whole numbers without a point.
    static func written(_ number: Double) -> String {
        number == number.rounded() && number < 1e15 ? String(Int64(number)) : "\(number)"
    }

    /// A line on what is not as it comes, so that two people who see different
    /// findings on one plan can see why. `nil` when all of it is.
    public var note: String? {
        let limited = Set(changed.keys.map(\.definition.rule)).subtracting(off)
        var names = RuleID.allCases.filter(limited.contains).map(\.rawValue)
        if changedShortQuery != nil { names.append(Self.shortQueryKey) }
        let offNames = RuleID.allCases.filter(off.contains).map(\.rawValue)
        let parts = [("Changed limits", names), ("Turned off", offNames)]
            .filter { !$0.1.isEmpty }
            .map { "\($0.0): \($0.1.joined(separator: ", "))." }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    // MARK: - Reading

    private static func sorted(_ object: [String: JSONValue]) -> [(String, JSONValue)] {
        object.sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
            .map { ($0.key, $0.value) }
    }

    /// Only a number. `JSONValue.doubleValue` also takes text and booleans, as
    /// `EXPLAIN` calls for, and here those are mistakes.
    private static func number(_ value: JSONValue) -> Double? {
        switch value {
        case .number(let number):   return number
        case .integer(let integer): return Double(integer)
        default:                    return nil
        }
    }

    private static func rulesOff(_ value: JSONValue) throws -> Set<RuleID> {
        let names = value.arrayValue?.map { item -> String? in
            if case .string(let name) = item { return name }
            return nil
        }
        guard let names, !names.contains(nil) else {
            throw RuleSettingsError("\(offKey) has to be a list of rules' names.")
        }
        return try Set(names.compactMap { $0 }.map { name in
            guard let rule = RuleID(rawValue: name) else {
                throw RuleSettingsError("There is no rule called \"\(name)\".")
            }
            return rule
        })
    }

    private static func reason(for error: Error) -> String {
        guard case DecodingError.dataCorrupted(let context) = error else {
            return error.localizedDescription
        }
        // The useful half, "Unexpected character on line 3", is in here.
        let cause = context.underlyingError as NSError?
        return cause?.userInfo[NSDebugDescriptionErrorKey] as? String ?? context.debugDescription
    }
}

/// What is wrong with a settings file, in words.
public struct RuleSettingsError: LocalizedError, Equatable {
    public let message: String
    init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
