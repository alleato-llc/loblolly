import Foundation

/// Renders a value in Postgres's binary wire format as the text `psql` shows.
///
/// The driver asks for the binary format for every column, so the bytes of a
/// `jsonb` or an `interval` are not text and must not be shown as if they were.
/// Where the app can, it has the server do the conversion (see the reader in
/// the app); this covers the statements it cannot rewrite, such as
/// `INSERT ... RETURNING`.
///
/// Lives in the engine because it is pure byte-to-text work, and a wrong answer
/// here is a wrong number on screen.
public enum PostgresBinaryText {

    /// OIDs of the types the app reads without the server's help.
    public static let exactTypes: Set<UInt32> = [
        16, 18, 19, 20, 21, 23, 25, 26, 114, 1042, 1043, 2950,
        // `inet::text` always prints the mask; psql leaves off a full-length one.
        869,
    ]

    /// The value as text, or a marker naming the type when it is one this does
    /// not decode. Never raw bytes, and never a guess.
    public static func text(type oid: UInt32, bytes: [UInt8]) -> String {
        decode(oid, bytes) ?? "<type \(oid), \(bytes.count) bytes: cast to text to read>"
    }

    // swiftlint:disable:next cyclomatic_complexity
    private static func decode(_ oid: UInt32, _ bytes: [UInt8]) -> String? {
        var reader = ByteReader(bytes)
        switch oid {
        case 16:  return bytes.first.map { $0 == 0 ? "f" : "t" }
        case 17:  return "\\x" + bytes.map { String(format: "%02x", $0) }.joined()
        case 20:  return reader.int(Int64.self).map(String.init)
        case 21:  return reader.int(Int16.self).map(String.init)
        case 23:  return reader.int(Int32.self).map(String.init)
        case 26, 28, 29: return reader.int(UInt32.self).map(String.init)
        case 700: return reader.int(UInt32.self).map { float(Float(bitPattern: $0)) }
        case 701: return reader.int(UInt64.self).map { float(Double(bitPattern: $0)) }
        case 18, 19, 25, 114, 142, 705, 1042, 1043:
            return String(validatingUTF8Bytes: bytes)
        case 2278: return ""
        case 3802:
            // jsonb: a version byte, then the text.
            return bytes.first == 1 ? String(validatingUTF8Bytes: Array(bytes.dropFirst())) : nil
        case 869, 650: return address(&reader)
        case 1082: return reader.int(Int32.self).map(date)
        case 1083: return reader.int(Int64.self).map(time)
        case 1114: return reader.int(Int64.self).map { timestamp($0, zone: "") }
        case 1184: return reader.int(Int64.self).map { timestamp($0, zone: "+00") }
        case 1186: return interval(&reader)
        case 1700: return numeric(&reader)
        case 2950: return uuid(bytes)
        default:
            if arrayTypes.contains(oid) { return array(&reader) }
            // Enums, citext and domains over text all send text. An extension
            // type that does not is caught by its control bytes.
            guard oid >= 16_384, let text = String(validatingUTF8Bytes: bytes),
                  !text.unicodeScalars.contains(where: { $0.value < 9 })
            else { return nil }
            return text
        }
    }

    // MARK: - Numbers

    private static func float<T: BinaryFloatingPoint & CustomStringConvertible>(
        _ value: T
    ) -> String {
        if value.isNaN { return "NaN" }
        if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
        let text = value.description
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }

    /// Base-10000 digits, a weight, and a display scale. Assembled as text
    /// because no native type holds what `numeric` can.
    private static func numeric(_ reader: inout ByteReader) -> String? {
        guard let count = reader.int(Int16.self), let weight = reader.int(Int16.self),
              let sign = reader.int(UInt16.self), let scale = reader.int(Int16.self)
        else { return nil }
        switch sign {
        case 0xC000: return "NaN"
        case 0xD000: return "Infinity"
        case 0xF000: return "-Infinity"
        default: break
        }

        var digits: [Int] = []
        for _ in 0..<max(0, Int(count)) {
            guard let digit = reader.int(Int16.self) else { return nil }
            digits.append(Int(digit))
        }
        func group(_ position: Int) -> Int {
            digits.indices.contains(position) ? digits[position] : 0
        }

        var whole = weight < 0 ? "0" : String(group(0))
        if weight > 0 {
            for position in 1...Int(weight) { whole += String(format: "%04d", group(position)) }
        }
        var fraction = ""
        var position = Int(weight) + 1
        while fraction.count < Int(scale) {
            fraction += String(format: "%04d", group(position))
            position += 1
        }
        let sized = fraction.prefix(Int(scale))
        return (sign == 0x4000 ? "-" : "") + whole + (sized.isEmpty ? "" : "." + sized)
    }

    // MARK: - Dates and times

    private static let microsPerDay: Int64 = 86_400_000_000

    /// Days since 2000-01-01, by the proleptic Gregorian calendar Postgres uses.
    private static func date(_ days: Int32) -> String {
        if days == .max { return "infinity" }
        if days == .min { return "-infinity" }
        let (text, isBC) = civil(Int64(days))
        return text + (isBC ? " BC" : "")
    }

    private static func timestamp(_ micros: Int64, zone: String) -> String {
        if micros == .max { return "infinity" }
        if micros == .min { return "-infinity" }
        var days = micros / microsPerDay
        var rest = micros % microsPerDay
        if rest < 0 { rest += microsPerDay; days -= 1 }
        let (text, isBC) = civil(days)
        return "\(text) \(time(rest))\(zone)" + (isBC ? " BC" : "")
    }

    private static func civil(_ daysSince2000: Int64) -> (String, isBC: Bool) {
        // Howard Hinnant's days-to-civil, shifted from 1970 to 2000.
        let z = daysSince2000 + 10_957 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524
            - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shifted = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shifted + 2) / 5 + 1
        let month = shifted < 10 ? shifted + 3 : shifted - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        // There is no year zero: 0 is 1 BC.
        let shown = year > 0 ? year : 1 - year
        return (String(format: "%04lld-%02lld-%02lld", shown, month, day), year <= 0)
    }

    private static func time(_ micros: Int64) -> String {
        let seconds = micros / 1_000_000
        var text = String(format: "%02lld:%02lld:%02lld",
                          seconds / 3_600, seconds / 60 % 60, seconds % 60)
        let fraction = micros % 1_000_000
        if fraction > 0 {
            text += "." + String(format: "%06lld", fraction)
            while text.hasSuffix("0") { text.removeLast() }
        }
        return text
    }

    private static func interval(_ reader: inout ByteReader) -> String? {
        guard let micros = reader.int(Int64.self), let days = reader.int(Int32.self),
              let months = reader.int(Int32.self) else { return nil }
        if micros == .max, days == .max, months == .max { return "infinity" }
        if micros == .min, days == .min, months == .min { return "-infinity" }

        var parts: [String] = []
        // Postgres signs a positive part that follows a negative one.
        var afterNegative = false
        for (value, unit) in [(months / 12, "year"), (months % 12, "mon"), (days, "day")]
        where value != 0 {
            parts.append((afterNegative && value > 0 ? "+" : "")
                + "\(value) \(unit)\(value == 1 ? "" : "s")")
            afterNegative = value < 0
        }
        if micros != 0 || parts.isEmpty {
            let sign = micros < 0 ? "-" : (afterNegative ? "+" : "")
            parts.append(sign + time(micros == .min ? .max : abs(micros)))
        }
        return parts.joined(separator: " ")
    }

    // MARK: - Everything else

    private static func uuid(_ bytes: [UInt8]) -> String? {
        guard bytes.count == 16 else { return nil }
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        var text = ""
        for (index, character) in hex.enumerated() {
            if [8, 12, 16, 20].contains(index) { text += "-" }
            text.append(character)
        }
        return text
    }

    private static func address(_ reader: inout ByteReader) -> String? {
        guard let family = reader.int(UInt8.self), let bits = reader.int(UInt8.self),
              let isCIDR = reader.int(UInt8.self), reader.int(UInt8.self) != nil
        else { return nil }
        let bytes = reader.remaining
        let isV4 = family == 2
        guard bytes.count == (isV4 ? 4 : 16) else { return nil }

        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(isV4 ? AF_INET : AF_INET6, bytes, &buffer, socklen_t(buffer.count)) != nil
        else { return nil }
        let text = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)),
                          as: UTF8.self)
        let showsMask = isCIDR != 0 || Int(bits) != bytes.count * 8
        return showsMask ? "\(text)/\(bits)" : text
    }

    /// Array types whose elements `decode` handles. The element's own OID is in
    /// the value, so this only has to recognise the container.
    private static let arrayTypes: Set<UInt32> = [
        199, 651, 1000, 1001, 1002, 1003, 1005, 1007, 1009, 1014, 1015, 1016, 1021,
        1022, 1028, 1041, 1115, 1182, 1183, 1185, 1187, 1231, 2951, 3807,
    ]

    private static func array(_ reader: inout ByteReader) -> String? {
        guard let dimensions = reader.int(Int32.self), (0...6).contains(dimensions),
              reader.int(Int32.self) != nil, let element = reader.int(UInt32.self)
        else { return nil }
        var sizes: [Int] = []
        for _ in 0..<dimensions {
            guard let size = reader.int(Int32.self), size >= 0,
                  reader.int(Int32.self) != nil else { return nil }
            sizes.append(Int(size))
        }
        return sizes.isEmpty ? "{}" : elements(of: element, sizes: sizes[...], from: &reader)
    }

    private static func elements(
        of oid: UInt32,
        sizes: ArraySlice<Int>,
        from reader: inout ByteReader
    ) -> String? {
        guard let size = sizes.first else {
            guard let length = reader.int(Int32.self) else { return nil }
            if length < 0 { return "NULL" }
            guard let bytes = reader.take(Int(length)), let text = decode(oid, bytes)
            else { return nil }
            return quotedElement(text)
        }
        var parts: [String] = []
        for _ in 0..<size {
            guard let part = elements(of: oid, sizes: sizes.dropFirst(), from: &reader)
            else { return nil }
            parts.append(part)
        }
        return "{" + parts.joined(separator: ",") + "}"
    }

    private static func quotedElement(_ text: String) -> String {
        let needsQuotes = text.isEmpty || text.lowercased() == "null"
            || text.contains { "{},\"\\".contains($0) || $0.isWhitespace }
        guard needsQuotes else { return text }
        let escaped = text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}

/// Reads big-endian integers off the front of a byte array.
private struct ByteReader {
    private var bytes: ArraySlice<UInt8>

    init(_ bytes: [UInt8]) { self.bytes = bytes[...] }

    var remaining: [UInt8] { Array(bytes) }

    mutating func take(_ count: Int) -> [UInt8]? {
        guard count >= 0, bytes.count >= count else { return nil }
        defer { bytes = bytes.dropFirst(count) }
        return Array(bytes.prefix(count))
    }

    mutating func int<T: FixedWidthInteger>(_ type: T.Type) -> T? {
        take(MemoryLayout<T>.size)?.reduce(T.zero) { ($0 << 8) | T(truncatingIfNeeded: $1) }
    }
}

private extension String {
    init?(validatingUTF8Bytes bytes: [UInt8]) {
        guard let text = String(bytes: bytes, encoding: .utf8) else { return nil }
        self = text
    }
}
