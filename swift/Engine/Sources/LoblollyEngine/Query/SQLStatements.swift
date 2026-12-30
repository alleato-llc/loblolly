import Foundation

/// One statement of several in a text.
///
/// Reads plain SQL files, and query files written for sqlc: a query's name from
/// its `-- name: GetOrder :one`, and named parameters turned into the numbered
/// ones that Postgres takes.
public struct SQLStatement: Sendable, Hashable {
    /// From an sqlc annotation.
    public let name: String?
    public let sql: String
    /// The names of the parameters that had one, by their numbers.
    public let parameters: [Int: String]

    public init(name: String? = nil, sql: String, parameters: [Int: String] = [:]) {
        self.name = name
        self.sql = sql
        self.parameters = parameters
    }

    /// The statements in a text, without the semicolons between them.
    ///
    /// A text that is one plain statement comes back as it was, comments and all,
    /// so that a position in it stays where it is.
    public static func all(in text: String) -> [SQLStatement] {
        let source = text as NSString
        var found: [(name: String?, sql: String)] = []
        var name: String?
        // Where the statement being read starts, and where its last token ends.
        var open: (start: Int, end: Int)?
        func close() {
            guard let (start, end) = open else { return }
            found.append((name, source.substring(with: NSRange(location: start, length: end - start))))
            name = nil
            open = nil
        }
        for token in SQLTokenizer.tokenize(text) {
            if token.kind == .comment {
                if open == nil { name = annotatedName(token.text) ?? name }
            } else if token.kind == .punctuation, token.text == ";" {
                close()
            } else {
                open = (open?.start ?? token.range.location, token.range.upperBound)
            }
        }
        close()
        if found.count == 1, found[0].name == nil { return [SQLStatement(sql: text)] }
        return found.map { name, sql in
            // `@name` is only a parameter to sqlc. Elsewhere @ is an operator.
            guard name != nil else { return SQLStatement(sql: sql) }
            let numbered = SQLParameterNames.numbered(sql)
            return SQLStatement(name: name, sql: numbered.sql, parameters: numbered.names)
        }
    }

    /// `GetOrder` from `-- name: GetOrder :one`.
    private static func annotatedName(_ comment: String) -> String? {
        guard comment.hasPrefix("--") || comment.hasPrefix("/*") else { return nil }
        let text = comment.unicodeScalars.dropFirst(2)
            .drop { CharacterSet.whitespacesAndNewlines.contains($0) }
        guard String(text).hasPrefix("name:") else { return nil }
        let words = text.dropFirst(5)
            .split { CharacterSet.whitespacesAndNewlines.contains($0) }.map(String.init)
        guard words.count >= 2, words[1].hasPrefix(":") else { return nil }
        return words[0]
    }

    /// The highest number among parameters like `$2`.
    public static func parameterCount(in sql: String) -> Int {
        let tokens = SQLTokenizer.tokenize(sql)
        return zip(tokens, tokens.dropFirst()).compactMap { dollar, number -> Int? in
            guard dollar.kind == .op, dollar.text == "$", number.kind == .number,
                  dollar.range.upperBound == number.range.location,
                  // Postgres takes no more than this, and a number to loop to
                  // should have an end.
                  let value = Int(number.text), value <= 65_535
            else { return nil }
            return value
        }.max() ?? 0
    }
}

/// Puts numbers in place of sqlc's `@name`, `sqlc.arg(name)`, `sqlc.narg(name)` and
/// `sqlc.slice(name)`, and spells out `sqlc.embed(table)`.
enum SQLParameterNames {

    static func numbered(_ sql: String) -> (sql: String, names: [Int: String]) {
        let source = sql as NSString
        let tokens = SQLTokenizer.tokenize(sql)
        let first = SQLStatement.parameterCount(in: sql) + 1
        var known: [String] = []
        func number(of name: String) -> String {
            if let index = known.firstIndex(of: name) { return "$\(first + index)" }
            known.append(name)
            return "$\(first + known.count - 1)"
        }

        var output = ""
        var copied = 0
        var index = 0
        while index < tokens.count {
            let length: Int
            let replacement: String
            if let (function, argument) = call(tokens[index...]) {
                length = 6
                replacement = function == "embed" ? "\(argument).*" : number(of: argument)
            } else if let name = atName(tokens, at: index) {
                length = 2
                replacement = number(of: name)
            } else {
                index += 1
                continue
            }
            let start = tokens[index].range.location
            output += source.substring(with: NSRange(location: copied, length: start - copied))
            output += replacement
            index += length
            copied = tokens[index - 1].range.upperBound
        }
        output += source.substring(from: copied)
        let names = known.enumerated().map { (first + $0.offset, $0.element) }
        return (output, Dictionary(uniqueKeysWithValues: names))
    }

    /// `sqlc.arg(name)`, as `arg` and `name`.
    private static func call(_ tokens: ArraySlice<SQLToken>) -> (String, String)? {
        let text = tokens.prefix(6).map(\.text)
        guard text.count == 6, text[0] == "sqlc", text[1] == ".", text[3] == "(", text[5] == ")",
              ["arg", "narg", "slice", "embed"].contains(text[2])
        else { return nil }
        let name = text[4].trimmingCharacters(in: CharacterSet(charactersIn: "'"))
        return name.isEmpty ? nil : (text[2], name)
    }

    /// The name in `@name`, unless the @ is the end of an operator such as `<@`.
    private static func atName(_ tokens: [SQLToken], at index: Int) -> String? {
        guard tokens[index].text == "@", index + 1 < tokens.count else { return nil }
        let (at, name) = (tokens[index], tokens[index + 1])
        guard name.kind == .identifier || name.kind == .keyword,
              at.range.upperBound == name.range.location else { return nil }
        if index > 0 {
            let before = tokens[index - 1]
            if before.range.upperBound == at.range.location,
               "<>@~!|&?#-+*/%^".contains(before.text) { return nil }
        }
        return name.text
    }
}
