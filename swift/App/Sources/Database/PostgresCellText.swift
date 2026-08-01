import Foundation
import NIOCore
import PostgresNIO

/// Rendering Postgres values, and Postgres failures, as text.
///
/// Shared by the one-shot service and the console session: two surfaces
/// that show the same server's answers must not disagree about how a
/// `numeric` looks or what an error says.
enum PostgresCellText {

    /// One cell as text, or nil for SQL NULL.
    ///
    /// The bytes cannot simply be read as a string. PostgresNIO asks for the
    /// *binary* wire format wherever a type supports it, so a `bigint` arrives
    /// as eight raw bytes and rendering them as characters produces mojibake --
    /// which is exactly what the first version of this did to every numeric
    /// column. Each type therefore has to be decoded as itself.
    ///
    /// `EXPLAIN (FORMAT JSON)` is unaffected and keeps its own reader: `json`
    /// has no binary format, so those bytes really are text.
    static func text(from cell: PostgresCell) -> String? {
        guard cell.bytes != nil else { return nil }

        switch cell.dataType {
        case .int2:
            return (try? cell.decode(Int16.self)).map(String.init)
        case .int4:
            return (try? cell.decode(Int32.self)).map(String.init)
        case .int8:
            return (try? cell.decode(Int64.self)).map(String.init)
        case .float4:
            return (try? cell.decode(Float.self)).map { "\($0)" }
        case .float8:
            return (try? cell.decode(Double.self)).map { "\($0)" }
        case .numeric:
            return (try? cell.decode(Decimal.self)).map { "\($0)" }
        case .bool:
            // `t` / `f`, as psql prints them.
            return (try? cell.decode(Bool.self)).map { $0 ? "t" : "f" }
        case .uuid:
            return (try? cell.decode(UUID.self))?.uuidString.lowercased()
        case .date, .timestamp, .timestamptz:
            // Formatted here rather than through a shared formatter: an
            // ISO8601DateFormatter is not Sendable, and this runs off the main
            // actor.
            return (try? cell.decode(Date.self)).map {
                $0.formatted(.iso8601.year().month().day()
                    .dateTimeSeparator(.space)
                    .time(includingFractionalSeconds: false))
            }
        case .bytea:
            return (try? cell.decode([UInt8].self))
                .map { "\\x" + $0.map { String(format: "%02x", $0) }.joined() }
        default:
            // Text, varchar, json, enums, arrays, and anything the server sends
            // in text format because it has no binary encoding.
            guard var buffer = cell.bytes else { return nil }
            return buffer.readString(length: buffer.readableBytes)
        }
    }

    /// The server's own words for a failure.
    ///
    /// `PSQLError.localizedDescription` is the useless generic "operation
    /// couldn't be completed (error 1)"; everything that matters sits in
    /// fields that have to be read out explicitly.
    static func message(for error: Error) -> String {
        guard let psql = error as? PSQLError else {
            return (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
        if let info = psql.serverInfo {
            var parts: [String] = []
            if let severity = info[.severity] { parts.append(severity + ":") }
            if let message = info[.message] { parts.append(message) }
            if let detail = info[.detail] { parts.append("— " + detail) }
            if let hint = info[.hint] { parts.append("Hint: " + hint) }
            if let position = info[.position] { parts.append("(at character \(position))") }
            if !parts.isEmpty { return parts.joined(separator: " ") }
        }
        var text = "\(psql.code)"
        if let underlying = psql.underlying { text += " (\(underlying))" }
        return text
    }
}
