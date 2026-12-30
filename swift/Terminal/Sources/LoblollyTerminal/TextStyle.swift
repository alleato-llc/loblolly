import LoblollyEngine

/// How text is laid out and colored.
struct TextStyle {
    let width: Int
    let color: Bool

    /// A color, as the terminal's code for it.
    enum Ink: String {
        case plain = "", heading = "1", faint = "2"
        case good = "32", mild = "36", warning = "33", bad = "31", worst = "1;31"

        init(_ severity: Severity) {
            switch severity {
            case .info:     self = .plain
            case .low:      self = .mild
            case .moderate: self = .warning
            case .high:     self = .bad
            case .critical: self = .worst
            }
        }
    }

    func wrapped(_ text: String, _ style: Ink = .plain, indent: Int = 0) -> [String] {
        let margin = String(repeating: " ", count: indent)
        // Long lines are hard to follow, however wide the window is.
        return PlainText.wrap(text, width: max(20, min(width, 100) - indent))
            .map { margin + ink($0, style) }
    }

    func ink(_ text: String, _ style: Ink) -> String {
        let text = PlainText.clean(text)
        return color && style != .plain ? "\u{1b}[\(style.rawValue)m\(text)\u{1b}[0m" : text
    }

    /// On a line of its own however long, to be copied.
    func index(_ statement: String?, indent: Int) -> [String] {
        statement.map { [ink(String(repeating: " ", count: indent) + "Index: \($0)", .good)] } ?? []
    }
}
