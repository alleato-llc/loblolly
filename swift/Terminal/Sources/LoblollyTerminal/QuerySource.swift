import Foundation
import LoblollyEngine

/// One thing a command line asks to look at.
struct QuerySource {
    enum Kind {
        /// EXPLAIN's JSON.
        case plan(String)
        case query(SQLStatement)
        /// From a report saved before.
        case report(QueryReport)
    }

    let name: String
    let kind: Kind

    var isReport: Bool {
        if case .report = kind { return true }
        return false
    }

    /// Throws for a file that cannot be read or that has nothing in it.
    static func all(in source: Invocation.Source) throws -> [QuerySource] {
        let paths: [String]
        let isSQL: Bool
        switch source {
        case .sql(let text): return queries(in: text, from: "query")
        case .plans(let given): (paths, isSQL) = (given, false)
        case .sqlFiles(let given): (paths, isSQL) = (given, true)
        }
        let files = try paths.flatMap { try expanded($0, extension: isSQL ? "sql" : "json") }
        // The name of a file is enough, unless two in different places share one.
        let areDistinct = Set(files.map(shortName)).count == files.count
        let sources = try files.flatMap { path -> [QuerySource] in
            let name = areDistinct ? shortName(path) : path
            let text = try contents(of: path)
            if isSQL { return queries(in: text, from: name) }
            guard AuditFile.isAudit(text) else {
                return [QuerySource(name: name, kind: .plan(text))]
            }
            do {
                return try AuditFile.read(text).map {
                    QuerySource(name: $0.name, kind: .report($0))
                }
            } catch let error as AuditFileError {
                throw SourceError(message: "\(name): \(error.message)")
            }
        }
        guard !sources.isEmpty else {
            throw SourceError(message: "There is nothing in there to look at.")
        }
        return sources
    }

    /// The statements in a text, each by its own name, or by where it came from and
    /// its place in there.
    private static func queries(in text: String, from origin: String) -> [QuerySource] {
        let statements = SQLStatement.all(in: text)
        return statements.enumerated().map { index, statement in
            let place = statements.count == 1 ? origin : "\(origin)#\(index + 1)"
            return QuerySource(name: statement.name ?? place, kind: .query(statement))
        }
    }

    /// A file as it is, or the files with this extension in a directory.
    private static func expanded(_ path: String, extension: String) throws -> [String] {
        var isDirectory: ObjCBool = false
        guard path != "-", FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return [path] }
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: path)
        } catch {
            throw SourceError(message: "\(path) could not be read: \(error.localizedDescription)")
        }
        let base = path.hasSuffix("/") ? path : path + "/"
        let files = names.filter { ($0 as NSString).pathExtension == `extension` }
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            .map { base + $0 }
            .filter {
                FileManager.default.fileExists(atPath: $0, isDirectory: &isDirectory)
                    && !isDirectory.boolValue
            }
        guard !files.isEmpty else {
            throw SourceError(message: "\(path) has no .\(`extension`) files in it.")
        }
        return files
    }

    private static func shortName(_ path: String) -> String {
        path == "-" ? "stdin" : (path as NSString).lastPathComponent
    }

    /// A file, or standard input for `-`.
    static func contents(of path: String) throws -> String {
        if path == "-" {
            return String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        }
        do {
            return String(
                decoding: try Data(contentsOf: URL(fileURLWithPath: path)), as: UTF8.self)
        } catch {
            throw SourceError(message: "\(path) could not be read: \(error.localizedDescription)")
        }
    }
}

struct SourceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
