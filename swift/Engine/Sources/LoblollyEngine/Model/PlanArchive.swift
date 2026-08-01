import Foundation

/// Saving a plan so it can be reopened later and still mean something.
///
/// A bare `EXPLAIN (FORMAT JSON)` dump is not enough on its own: half of what
/// this app shows -- which plan node corresponds to which part of the
/// statement -- comes from pairing the plan with the query it came from. Saved
/// without the query, a plan reopens against whatever happens to be in the
/// editor and links itself to the wrong text.
///
/// So the query travels with the plan, under the key `Query Text`. That is not
/// an invention: `auto_explain` emits exactly that key at the top level of its
/// JSON, which means a file written here is shaped like one Postgres itself
/// produces, and a log entry from `auto_explain` opens here with its query
/// already attached.
public enum PlanArchive {

    /// The top-level key holding the statement, as `auto_explain` writes it.
    public static let queryTextKey = "Query Text"

    /// Returns `planJSON` with `query` embedded, pretty-printed.
    ///
    /// An existing `Query Text` is left alone -- if the plan already carries a
    /// statement, that one is authoritative, not whatever is in the editor now.
    public static func archive(planJSON: String, query: String) throws -> String {
        let trimmed = planJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8) else {
            throw ExplainParseError.notJSON(underlying: "input was not valid UTF-8")
        }

        let value: JSONValue
        do {
            value = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw ExplainParseError.notJSON(underlying: error.localizedDescription)
        }

        let embedded = embed(query, into: value)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let text = String(data: try encoder.encode(embedded), encoding: .utf8) else {
            throw ExplainParseError.notJSON(underlying: "could not re-encode the plan")
        }
        return text
    }

    /// The statement a saved plan carries, if it has one.
    public static func queryText(in planJSON: String) -> String? {
        guard let data = planJSON.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return nil }
        return topLevelObject(of: value)?[queryTextKey]?.stringValue
    }

    /// The plan reformatted for reading, or the original text if it will not
    /// parse.
    ///
    /// Postgres returns `FORMAT JSON` on one enormous line. Falling back to the
    /// input rather than throwing is deliberate: this feeds a "here is exactly
    /// what the server said" view, and the case where the server said something
    /// unparseable is precisely when a person most needs to see it verbatim.
    public static func prettyPrinted(_ planJSON: String) -> String {
        guard let data = planJSON.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return planJSON }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let encoded = try? encoder.encode(value),
              let text = String(data: encoded, encoding: .utf8)
        else { return planJSON }
        return text
    }

    /// A filename that says what the plan is without opening it.
    ///
    /// Named after the relation the plan spent most of its time in, which is
    /// both the thing a person remembers a plan by and the thing they are most
    /// likely to be comparing across saved runs.
    public static func suggestedFilename(for document: ExplainDocument) -> String {
        let heaviest = document.nodesByExclusiveTime.lazy.compactMap(\.subject).first
        let subject = heaviest ?? document.root.nodeType
        let safe = subject
            .replacingOccurrences(of: ".", with: "-")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: " ", with: "-")
            .lowercased()
        return "\(safe.isEmpty ? "explain" : safe)-plan.json"
    }

    // MARK: - Shape handling

    /// `EXPLAIN` normally returns a one-element array; some tools hand back the
    /// object. Both are accepted on the way in, so both are preserved on the
    /// way out rather than silently normalised to one of them.
    private static func embed(_ query: String, into value: JSONValue) -> JSONValue {
        switch value {
        case .array(let items):
            guard let first = items.first, let object = first.objectValue else { return value }
            var rest = items
            rest[0] = .object(adding(query, to: object))
            return .array(rest)
        case .object(let object):
            return .object(adding(query, to: object))
        default:
            return value
        }
    }

    private static func adding(
        _ query: String,
        to object: [String: JSONValue]
    ) -> [String: JSONValue] {
        guard object[queryTextKey] == nil else { return object }
        var copy = object
        copy[queryTextKey] = .string(query)
        return copy
    }

    private static func topLevelObject(of value: JSONValue) -> [String: JSONValue]? {
        switch value {
        case .array(let items): return items.first?.objectValue
        case .object(let object): return object
        default: return nil
        }
    }
}
