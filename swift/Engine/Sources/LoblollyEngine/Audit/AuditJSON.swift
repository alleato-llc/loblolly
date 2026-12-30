import Foundation

/// JSON whose fields keep their order.
///
/// Written by hand and not by `JSONEncoder`: the implementations have to agree on
/// every byte, and libraries differ in how they write a number.
enum AuditJSON {
    case null
    case number(Double)
    case text(String)
    case list([AuditJSON])
    case object([(String, AuditJSON)])

    init(_ value: String?) { self = value.map(AuditJSON.text) ?? .null }
    init(_ value: Double?) { self = value.map(AuditJSON.number) ?? .null }

    var text: String {
        var output = ""
        write(depth: 0, to: &output)
        return output
    }

    private func write(depth: Int, to output: inout String) {
        func line(_ depth: Int) {
            output += "\n" + String(repeating: "  ", count: depth)
        }
        switch self {
        case .null:                                   output += "null"
        case .number(let number):                     output += Self.written(number)
        case .text(let text):                         Self.write(text, to: &output)
        case .list(let items) where items.isEmpty:    output += "[]"
        case .object(let fields) where fields.isEmpty: output += "{}"
        case .list(let items):
            output += "["
            for (index, item) in items.enumerated() {
                if index > 0 { output += "," }
                line(depth + 1)
                item.write(depth: depth + 1, to: &output)
            }
            line(depth)
            output += "]"
        case .object(let fields):
            output += "{"
            for (index, (name, value)) in fields.enumerated() {
                if index > 0 { output += "," }
                line(depth + 1)
                Self.write(name, to: &output)
                output += ": "
                value.write(depth: depth + 1, to: &output)
            }
            line(depth)
            output += "}"
        }
    }

    /// Four decimals at most, and none that are zeros. JSON has no infinity.
    private static func written(_ number: Double) -> String {
        guard number.isFinite else { return "null" }
        var text = String(format: "%.4f", number)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }

    /// Control characters are escaped, the ones above ASCII too: a query is
    /// somebody else's text, and this may be printed on a terminal.
    private static func write(_ text: String, to output: inout String) {
        output += "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            case _ where scalar.properties.generalCategory == .control:
                output += String(format: "\\u%04x", scalar.value)
            default: output.unicodeScalars.append(scalar)
            }
        }
        output += "\""
    }
}
