import Foundation
import LoblollyEngine

/// Where the rules' settings come from.
enum RulesFile {
    /// Throws for a mistake in the file, which stops the program: findings that
    /// are not the ones asked for are worse than none.
    static func settings(
        _ source: Invocation.RulesSource, environment: [String: String]
    ) throws -> RuleSettings {
        let path: String
        switch source {
        case .defaults: return RuleSettings()
        case .file(let given): path = given
        case .usualFile:
            guard let usual = usualPath(environment),
                  FileManager.default.fileExists(atPath: usual) else { return RuleSettings() }
            path = usual
        }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw RulesFileError("\(path) could not be read: \(error.localizedDescription)")
        }
        do {
            return try RuleSettings(json: String(decoding: data, as: UTF8.self))
        } catch let error as RuleSettingsError {
            throw RulesFileError(
                "\(path): \(error.message)\nUse --default-rules to go without this file.")
        }
    }

    /// In `$XDG_CONFIG_HOME`, or else in `~/.config`.
    static func usualPath(_ environment: [String: String]) -> String? {
        // One that is not absolute is to be ignored, by the standard.
        let config = environment["XDG_CONFIG_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil }
            ?? environment["HOME"].map { $0 + "/.config" }
        return config.map { $0 + "/loblolly/rules.json" }
    }
}

struct RulesFileError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
