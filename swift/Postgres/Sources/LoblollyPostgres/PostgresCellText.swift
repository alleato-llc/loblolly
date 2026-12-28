import Foundation
import NIOCore
import PostgresNIO
import LoblollyEngine

/// Rendering Postgres values, and Postgres failures, as text.
///
/// Shared by the one-shot service and the console session: two surfaces
/// that show the same server's answers must not disagree about how a
/// `numeric` looks or what an error says.
enum PostgresCellText {

    /// One cell as text, or nil for SQL NULL.
    ///
    /// The bytes cannot simply be read as a string: PostgresNIO asks for the
    /// binary wire format for every column. `PostgresBinaryText` does the
    /// decoding, in the engine where it can be tested.
    static func text(from cell: PostgresCell) -> String? {
        guard let buffer = cell.bytes else { return nil }
        return PostgresBinaryText.text(
            type: cell.dataType.rawValue, bytes: Array(buffer.readableBytesView))
    }

    /// The server's own words for a failure, or nil if it never sent any.
    ///
    /// `PSQLError.localizedDescription` is the useless generic "operation
    /// couldn't be completed (error 1)"; everything that matters sits in
    /// fields that have to be read out explicitly.
    ///
    /// `positionOffset` is how many characters the app put in front of the
    /// statement. The server counts from the start of what it was sent, which
    /// is not what the person typed.
    static func serverMessage(for error: PSQLError, positionOffset: Int = 0) -> String? {
        guard let info = error.serverInfo else { return nil }
        var parts: [String] = []
        if let severity = info[.severity] { parts.append(severity + ":") }
        if let message = info[.message] { parts.append(message) }
        if let detail = info[.detail] { parts.append("— " + detail) }
        if let hint = info[.hint] { parts.append("Hint: " + hint) }
        if let position = info[.position].flatMap({ Int($0) }), position > positionOffset {
            parts.append("(at character \(position - positionOffset))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    static func message(for error: Error, positionOffset: Int = 0) -> String {
        if let shifted = error as? ShiftedPostgresError {
            return message(for: shifted.underlying, positionOffset: shifted.offset)
        }
        guard let psql = error as? PSQLError else {
            return (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
        if let text = serverMessage(for: psql, positionOffset: positionOffset) { return text }
        var text = "\(psql.code)"
        if let underlying = psql.underlying { text += " (\(underlying))" }
        return text
    }
}

/// A failure in a statement the app had put text in front of, carrying how much
/// so the reported position can be corrected.
struct ShiftedPostgresError: Error {
    let underlying: Error
    let offset: Int
}
