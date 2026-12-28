import Foundation

/// Text on its way to a terminal.
enum PlainText {
    /// Takes out control characters. Plans and queries come from elsewhere, and
    /// an escape sequence in one would be obeyed by the terminal, not shown.
    static func clean(_ text: String, keepingLines: Bool = false) -> String {
        String(text.map { isControl($0) && !(keepingLines && $0.isNewline) ? " " : $0 })
    }

    static func isControl(_ character: Character) -> Bool {
        character.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// Breaks at spaces, and inside a word only when it is wider than the line.
    static func wrap(_ text: String, width: Int) -> [String] {
        guard width > 0 else { return [] }
        var lines: [String] = []
        var line = ""
        for word in text.split(whereSeparator: \.isWhitespace) {
            var word = String(word)
            if !line.isEmpty, line.count + 1 + word.count > width {
                lines.append(line)
                line = ""
            }
            while word.count > width {
                lines.append(String(word.prefix(width)))
                word = String(word.dropFirst(width))
            }
            line += line.isEmpty ? word : " " + word
        }
        if !line.isEmpty || lines.isEmpty { lines.append(line) }
        return lines
    }

    static func left(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
    }

    static func right(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
    }

    /// The lines drawn in front of each node, from the depths in plan order.
    static func treePrefixes(depths: [Int]) -> [String] {
        // Whether a later row continues each level, worked out from the bottom.
        var continues: [Bool] = []
        var prefixes: [String] = []
        for depth in depths.reversed() {
            while continues.count <= depth { continues.append(false) }
            var prefix = ""
            if depth > 0 {
                for level in 1..<depth { prefix += continues[level] ? "│  " : "   " }
                prefix += continues[depth] ? "├─ " : "└─ "
            }
            prefixes.append(prefix)
            continues[depth] = true
            continues.removeSubrange((depth + 1)...)
        }
        return prefixes.reversed()
    }
}
