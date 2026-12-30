import Foundation

/// Values for the parameters of one query or of many.
public struct QueryParameters: Sendable, Hashable {
    /// By number or name. Nil is NULL.
    private typealias Values = [String: String?]

    private var everywhere: Values = [:]
    private var byQuery: [String: Values] = [:]

    public init() {}

    /// Reads a file of values. A query's name leads to its own; any other name is a
    /// parameter, for whichever query has it:
    ///
    /// `{ "tenant": 7, "GetOrder": { "1": 42, "status": "open" } }`
    public init(json: String) throws {
        var text = json
        if text.unicodeScalars.first == "\u{feff}" { text.unicodeScalars.removeFirst() }
        guard let parsed = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else {
            throw QueryParametersError("It is not valid JSON.")
        }
        guard case .object(let file) = parsed else {
            throw QueryParametersError("It has to be a JSON object.")
        }
        // In the order of their names, so that the same mistake is always the one
        // that is reported.
        for (key, value) in Self.sorted(file) {
            guard case .object(let own) = value else {
                everywhere[key] = .some(try Self.literal(key, value))
                continue
            }
            var values: Values = [:]
            for (name, value) in Self.sorted(own) {
                values[name] = .some(try Self.literal("\(key).\(name)", value))
            }
            byQuery[key] = values
        }
    }

    /// Gives a value to every query that has a parameter by this number or name.
    public mutating func set(_ name: String, to value: String?) {
        everywhere[name] = .some(value)
    }

    /// The values a statement needs, in order.
    public func values(for statement: SQLStatement, called query: String) throws -> [String?] {
        let given = [byQuery[query], everywhere].compactMap { $0 }
        var values: [String?] = []
        var missing: [String] = []
        let count = SQLStatement.parameterCount(in: statement.sql)
        for number in 1..<(count + 1) {
            let name = statement.parameters[number]
            let keys = [name, "\(number)"].compactMap { $0 }
            let found = given.lazy
                .compactMap { source in keys.lazy.compactMap { source[$0] }.first }.first
            if let value = found { values.append(value) } else { missing.append(name ?? "$\(number)") }
        }
        guard let first = missing.first else { return values }
        let name = first.hasPrefix("$") ? String(first.dropFirst()) : first
        throw QueryParametersError(
            "There is no value for \(missing.joined(separator: ", ")). "
            + "Give one with --param \(name)=VALUE, or in a --params file.")
    }

    private static func sorted(_ object: [String: JSONValue]) -> [(String, JSONValue)] {
        object.sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
            .map { ($0.key, $0.value) }
    }

    /// A value as Postgres reads it from a string.
    private static func literal(_ name: String, _ value: JSONValue) throws -> String? {
        switch value {
        case .null:
            return nil
        case .array:
            guard let text = array(value) else {
                throw QueryParametersError(
                    "\(name) has something in its list that is not a plain value.")
            }
            return text
        case .object:
            throw QueryParametersError(
                "\(name) is an object. Write JSON for a query as a string.")
        default:
            return value.stringValue
        }
    }

    /// `{"a","b"}`, which is how an array is written. Quoted throughout, so that a
    /// comma or a brace inside one is only itself.
    private static func array(_ value: JSONValue) -> String? {
        switch value {
        case .null:
            return "NULL"
        case .array(let items):
            let items = items.map(array)
            return items.contains(nil) ? nil : "{\(items.compactMap { $0 }.joined(separator: ","))}"
        case .object:
            return nil
        default:
            return value.stringValue.map {
                "\"" + $0.replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"") + "\""
            }
        }
    }
}

public struct QueryParametersError: LocalizedError, Equatable {
    public let message: String
    init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
