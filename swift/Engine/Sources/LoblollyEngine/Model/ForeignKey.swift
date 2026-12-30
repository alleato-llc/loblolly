import Foundation

/// A foreign key with no index on the columns that hold it. Deleting a row it
/// points to, or changing its key, then reads the whole table.
///
/// Names are spelled as SQL has to spell them.
public struct ForeignKey: Sendable, Hashable {
    public let name: String
    public let table: String
    public let columns: [String]
    /// The table it points to.
    public let references: String
    /// Rows in the table that holds it, by the planner's estimate. Nil if nobody
    /// has counted.
    public let rows: Double?

    /// Reads the list the hosts have the server write, with the largest table
    /// first.
    public static func list(json: String) -> [ForeignKey] {
        let parsed = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        let keys = (parsed?.arrayValue ?? []).compactMap(\.objectValue)
            .compactMap { object -> ForeignKey? in
                guard let columns = object["columns"]?.arrayValue,
                      let name = object["name"]?.stringValue,
                      let table = object["table"]?.stringValue,
                      let references = object["references"]?.stringValue
                else { return nil }
                return ForeignKey(
                    name: name, table: withoutPublic(table),
                    columns: columns.compactMap(\.stringValue),
                    references: withoutPublic(references),
                    rows: object["rows"]?.doubleValue.flatMap { $0 >= 0 ? $0 : nil })
            }
        return keys.sorted { a, b in
            let (left, right) = (a.rows ?? -1, b.rows ?? -1)
            if left != right { return left > right }
            if a.table != b.table { return a.table.utf8.lexicographicallyPrecedes(b.table.utf8) }
            return a.name.utf8.lexicographicallyPrecedes(b.name.utf8)
        }
    }

    public var index: String {
        "CREATE INDEX ON \(table) (\(columns.joined(separator: ", ")));"
    }

    /// As tables are named everywhere else.
    private static func withoutPublic(_ table: String) -> String {
        table.hasPrefix("public.") ? String(table.dropFirst(7)) : table
    }
}
