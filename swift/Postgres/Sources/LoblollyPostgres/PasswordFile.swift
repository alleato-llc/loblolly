import Foundation

/// The password file that `psql` reads, `~/.pgpass`.
public enum PasswordFile {

    /// Why a file that is there was not read. Worth telling the user: the server
    /// only says that a password is missing.
    public struct Problem: LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// The password saved for a connection, if there is one.
    public static func password(
        for settings: ConnectionSettings, environment: [String: String]
    ) throws -> String? {
        func variable(_ name: String) -> String? {
            environment[name].flatMap { $0.isEmpty ? nil : $0 }
        }
        guard let path = variable("PGPASSFILE") ?? variable("HOME").map({ $0 + "/.pgpass" })
        else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        // Postgres will not read a file like that either.
        let mode = try? FileManager.default
            .attributesOfItem(atPath: (path as NSString).resolvingSymlinksInPath)[.posixPermissions]
        if let mode = mode as? NSNumber, mode.intValue & 0o077 != 0 {
            throw Problem(message:
                "\(path) was not used, because others can read it. Run chmod 600 on it.")
        }
        guard let data = FileManager.default.contents(atPath: path) else {
            throw Problem(message: "\(path) could not be read.")
        }
        return find(in: String(decoding: data, as: UTF8.self), for: settings)
    }

    /// The password on the first line that matches. Each is
    /// `host:port:database:user:password`, where `*` matches anything and a
    /// backslash goes before a colon or a backslash that is meant as itself.
    static func find(in file: String, for settings: ConnectionSettings) -> String? {
        // A socket in the usual place goes by this name, as in libpq.
        let usual = ["/tmp", "/var/run/postgresql", "/run/postgresql"]
        let host = usual.contains(settings.host) ? "localhost" : settings.host
        let wanted = [host, "\(settings.port)", settings.database, settings.username]
        // By scalars, since a carriage return and a newline are one character.
        for line in file.unicodeScalars.split(separator: "\n") where line.first != "#" {
            var line = line
            if line.last == "\r" { line.removeLast() }
            let fields = fields(of: line)
            guard fields.count > wanted.count, !fields[wanted.count].text.isEmpty,
                  zip(fields, wanted).allSatisfy({ $0.isWildcard || $0.text == $1 })
            else { continue }
            return fields[wanted.count].text
        }
        return nil
    }

    private static func fields(
        of line: String.UnicodeScalarView.SubSequence
    ) -> [(text: String, isWildcard: Bool)] {
        var fields: [(text: String, isWildcard: Bool)] = []
        var text = String.UnicodeScalarView()
        var isEscaped = false
        var hasEscape = false
        func close() {
            fields.append((String(text), String(text) == "*" && !hasEscape))
            text = String.UnicodeScalarView()
            hasEscape = false
        }
        for scalar in line {
            if isEscaped {
                text.append(scalar)
                isEscaped = false
            } else if scalar == "\\" {
                isEscaped = true
                hasEscape = true
            } else if scalar == ":" {
                close()
            } else {
                text.append(scalar)
            }
        }
        if isEscaped { text.append("\\") }
        close()
        return fields
    }
}
