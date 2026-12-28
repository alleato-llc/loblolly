import Foundation
import LoblollyEngine
import Tint

/// Runs the explorer on the real terminal.
enum TerminalApp {
    static func run(_ plan: LoadedPlan, light: Bool) throws {
        try takeKeyboard()

        let app = Application()
        let screen = ExplorerScreen(theme: ExplorerTheme(light ? .builtInLight : .builtInDark))
        // Tint renders and delivers keys on the main queue, one at a time.
        nonisolated(unsafe) var explorer = Explorer(plan: plan)
        app.run(
            render: { area, buffer in screen.render(explorer, area: area, buffer: &buffer) },
            onKey: { key in
                if explorer.handle(key) == .quit { app.quit() }
            })
    }

    /// Keys come from standard input. When a plan was piped in that is the pipe,
    /// already at its end, so the terminal is opened in its place.
    private static func takeKeyboard() throws {
        guard isatty(STDOUT_FILENO) == 1, let name = ttyname(STDOUT_FILENO) else {
            throw UsageError("--tui needs a terminal to draw on.")
        }
        guard isatty(STDIN_FILENO) == 0 else { return }
        // By its own name and not /dev/tty, which macOS will not wait on for
        // input.
        let terminal = open(String(cString: name), O_RDONLY)
        guard terminal >= 0, dup2(terminal, STDIN_FILENO) >= 0 else {
            throw UsageError("The terminal could not be opened for keys.")
        }
        close(terminal)
    }
}
