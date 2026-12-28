import Foundation
import Observation
import LoblollyEngine

/// The rules' settings, in the file the command-line tools read too.
///
/// `~/.config/loblolly/` is the one place in the home directory the sandbox lets
/// the app into, by an exception in `project.yml`.
@MainActor
@Observable
final class RulesModel {
    private(set) var settings = RuleSettings()
    /// What is wrong with the file. The defaults apply then.
    private(set) var problem: String?
    /// Why the last change could not be kept. What was there still applies.
    private(set) var saveProblem: String?

    let file: URL?
    static let displayPath = "~/.config/loblolly/rules.json"

    init(file: URL? = RulesModel.usualFile) {
        self.file = file
        load()
    }

    /// In the real home directory. The one `FileManager` gives a sandboxed app is
    /// its container.
    static var usualFile: URL? {
        guard let entry = getpwuid(getuid()), let home = entry.pointee.pw_dir else { return nil }
        return URL(fileURLWithPath: String(cString: home), isDirectory: true)
            .appendingPathComponent(".config/loblolly/rules.json")
    }

    func load() {
        guard let file else { return }
        do {
            let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            adopt(try RuleSettings(json: text), problem: nil)
        } catch let error as RuleSettingsError {
            adopt(RuleSettings(), problem: error.message)
        } catch CocoaError.fileReadNoSuchFile {
            // The same as a file that changes nothing.
            adopt(RuleSettings(), problem: nil)
        } catch {
            adopt(RuleSettings(), problem: "It could not be read: \(error.localizedDescription)")
        }
    }

    func save(_ new: RuleSettings) {
        guard let file else { return }
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(new.json.utf8).write(to: file)
            adopt(new, problem: nil)
            saveProblem = nil
        } catch {
            saveProblem = "The change could not be saved: \(error.localizedDescription)"
        }
    }

    /// What to know about the findings, when they do not go by the defaults or are
    /// not the ones asked for.
    var note: String? {
        problem.map { "\(Self.displayPath): \($0)" } ?? settings.note
    }

    /// Only what differs, or everything that watches this would be drawn again
    /// each time the app comes to the front.
    private func adopt(_ new: RuleSettings, problem newProblem: String?) {
        if settings != new { settings = new }
        if problem != newProblem { problem = newProblem }
    }
}
