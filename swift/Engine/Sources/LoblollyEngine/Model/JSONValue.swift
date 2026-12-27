import Foundation

/// A loss-free representation of arbitrary JSON.
///
/// `EXPLAIN (FORMAT JSON)` emits a different key set for every node type, and
/// the set grows with each Postgres release. Rather than model every key as an
/// optional property and silently drop whatever we did not anticipate, each
/// node keeps its original dictionary. Typed accessors pull out the fields the
/// analyzer understands; the inspector can still show everything else.
public enum JSONValue: Sendable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    /// A whole number too large for `Double` to hold exactly. Smaller ones are
    /// `.number`; this exists because `Query Identifier` is a full 64-bit hash
    /// and rounding it produces a different identifier.
    case integer(Int64)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            // Past 2^53 a Double skips integers, so read those again exactly.
            if abs(value) >= 9_007_199_254_740_992,
               let exact = try? container.decode(Int64.self) {
                self = .integer(exact)
            } else {
                self = .number(value)
            }
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Unrecognised JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:                try container.encodeNil()
        case .bool(let value):     try container.encode(value)
        case .number(let value):   try container.encode(value)
        case .integer(let value):  try container.encode(value)
        case .string(let value):   try container.encode(value)
        case .array(let value):    try container.encode(value)
        case .object(let value):   try container.encode(value)
        }
    }
}

// MARK: - Typed access

extension JSONValue {
    public var doubleValue: Double? {
        switch self {
        case .number(let value): return value
        case .integer(let value): return Double(value)
        // Postgres emits a few numeric-looking fields as strings depending on
        // the release, so accept those too rather than losing the metric.
        case .string(let value): return Double(value)
        case .bool(let value):   return value ? 1 : 0
        default:                 return nil
        }
    }

    public var intValue: Int? {
        if case .integer(let value) = self { return Int(value) }
        // `exactly` because converting an out-of-range Double traps, and the
        // input is whatever somebody pasted.
        guard let double = doubleValue else { return nil }
        return Int(exactly: double.rounded())
    }

    public var stringValue: String? {
        switch self {
        case .string(let value): return value
        case .number(let value):
            return Int(exactly: value).map(String.init) ?? String(value)
        case .integer(let value): return String(value)
        case .bool(let value):   return value ? "true" : "false"
        default:                 return nil
        }
    }

    public var boolValue: Bool? {
        switch self {
        case .bool(let value):   return value
        case .number(let value): return value != 0
        case .integer(let value): return value != 0
        case .string(let value):
            switch value.lowercased() {
            case "true", "t", "yes", "on", "1":  return true
            case "false", "f", "no", "off", "0": return false
            default:                             return nil
            }
        default: return nil
        }
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    /// Flattens a value into something printable in a single inspector row.
    public var displayString: String {
        switch self {
        case .null:
            return "null"
        case .array(let values):
            return values.map(\.displayString).joined(separator: ", ")
        case .object(let values):
            return values
                .sorted { $0.key < $1.key }
                .map { "\($0.key): \($0.value.displayString)" }
                .joined(separator: ", ")
        default:
            return stringValue ?? ""
        }
    }
}
