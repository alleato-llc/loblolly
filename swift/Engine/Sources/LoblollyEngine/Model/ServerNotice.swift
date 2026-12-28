import Foundation

/// A message the server sent beside a result: `NOTICE`, `WARNING`, `LOG`.
public struct ServerNotice: Sendable, Hashable {
    public let severity: String
    public let message: String
    public let detail: String

    public init(severity: String, message: String, detail: String) {
        self.severity = severity
        self.message = message
        self.detail = detail
    }
}

/// Picks the notices out of the bytes a server sends.
///
/// PostgresNIO reads these messages and drops them, so whoever wants one has to
/// look at the stream itself. The framing is the wire protocol's and has not
/// changed since version 3: one byte of type, four of length counting
/// themselves, then the body. Bytes arrive cut anywhere, so an unfinished
/// message is kept for the next call.
public struct NoticeScanner: Sendable {
    private var pending: [UInt8] = []
    /// What is left of a message being skipped, so that a large result is
    /// passed over rather than collected.
    private var skipping = 0

    public init() {}

    public mutating func scan(_ bytes: some Collection<UInt8>) -> [ServerNotice] {
        var input = Array(bytes)[...]
        var notices: [ServerNotice] = []

        while true {
            let skipped = min(skipping, input.count)
            input = input.dropFirst(skipped)
            skipping -= skipped
            guard skipping == 0, !(pending.isEmpty && input.isEmpty) else { break }

            // The five bytes that say what this is and how long.
            take(&input, upTo: 5)
            guard pending.count >= 5 else { break }
            let length = pending[1...4].reduce(0) { $0 << 8 | Int($1) }
            let body = max(0, length - 4)

            guard pending[0] == UInt8(ascii: "N") else {
                pending = []
                skipping = body
                continue
            }
            take(&input, upTo: 5 + body)
            guard pending.count == 5 + body else { break }
            notices.append(Self.notice(in: pending.dropFirst(5)))
            pending = []
        }
        return notices
    }

    private mutating func take(_ input: inout ArraySlice<UInt8>, upTo count: Int) {
        let taken = input.prefix(max(0, count - pending.count))
        pending += taken
        input = input.dropFirst(taken.count)
    }

    /// The body is a list of fields, each a type byte and a string ending in a
    /// zero byte.
    private static func notice(in body: ArraySlice<UInt8>) -> ServerNotice {
        var fields: [UInt8: String] = [:]
        for field in body.split(separator: 0) {
            guard let type = field.first else { continue }
            fields[type] = String(decoding: field.dropFirst(), as: UTF8.self)
        }
        return ServerNotice(
            severity: fields[UInt8(ascii: "V")] ?? fields[UInt8(ascii: "S")] ?? "",
            message: fields[UInt8(ascii: "M")] ?? "",
            detail: fields[UInt8(ascii: "D")] ?? "")
    }
}
