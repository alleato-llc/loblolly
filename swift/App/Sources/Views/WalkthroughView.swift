import SwiftUI
import LoblollyEngine

/// Tracks whether the intro has been seen.
///
/// Kept separate from the view so both the first-run trigger and the "show it
/// again" commands in Settings and the Help menu read the same flag.
enum Walkthrough {
    private static let key = "dev.loblolly.hasSeenWalkthrough"

    static var hasBeenSeen: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static func reset() { hasBeenSeen = false }
}

/// A short, skippable introduction shown once on first launch.
///
/// Deliberately a handful of screens rather than an interactive tour: it can be
/// dismissed at any point, it never blocks a second time, and it can be
/// replayed from Settings or the Help menu. Everything it covers is also
/// discoverable in place, so skipping it costs nothing.
struct WalkthroughView: View {
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0

    private struct Step: Identifiable {
        let id = UUID()
        let symbol: String
        let title: String
        let body: String
        let detail: String?
    }

    private let steps: [Step] = [
        Step(
            symbol: "point.3.filled.connected.trianglepath.dotted",
            title: "Read a query plan without decoding it first",
            body: "Loblolly runs EXPLAIN for you and turns the result into a graph, "
                + "a written explanation, and a set of findings. Everything is "
                + "explained in place — you should not need to know Postgres "
                + "internals to get something useful out of it.",
            detail: "Press ⌘↩ to run the query in the editor."),
        Step(
            symbol: "square.3.layers.3d",
            title: "Depth shows you where the trouble is",
            body: "Nodes that cost the most, or that have something wrong with them, "
                + "sit higher off the canvas — bigger shadow, and a glow when there "
                + "is a finding attached. The coloured stripe down the left of each "
                + "card is its share of the plan's work, cool to hot.",
            detail: "Edge thickness is how many rows flowed along it."),
        Step(
            symbol: "cursorarrow.rays",
            title: "Click a node to focus on it",
            body: "Selecting a node blurs everything off its data path, so the graph "
                + "collapses to just the route that produced it. At the same time the "
                + "query on the left lights up: the table it reads most strongly, the "
                + "columns and literals it tests next, and the columns it emits "
                + "faintest.",
            detail: "It works the other way too — click a table name in the query."),
        Step(
            symbol: "questionmark.circle",
            title: "Nothing is left unexplained",
            body: "Every metric has a tooltip saying what it means for that specific "
                + "node — the same number means different things on a Limit and a "
                + "Sort. The Node tab opens with a description of what that kind of "
                + "node does and what to watch for on it.",
            detail: "Help ▸ Node Type Glossary lists all of them, any time."),
        Step(
            symbol: "checkmark.shield",
            title: "Running a plan is safe",
            body: "EXPLAIN ANALYZE really executes the statement, so every run happens "
                + "inside a transaction that is always rolled back. That makes it safe "
                + "to analyze an UPDATE or DELETE: you get the real timings, and your "
                + "rows are left alone.",
            detail: "A statement timeout stops a runaway query wedging the app."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            content
            Divider()
            controls
        }
        .frame(width: 520, height: 400)
        // Seeing it through or skipping both count: it must not reappear.
        .onDisappear { Walkthrough.hasBeenSeen = true }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: steps[step].symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(theme.accent)
                .frame(height: 44)

            Text(steps[step].title)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Text(steps[step].body)
                .font(.system(size: 13))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)

            if let detail = steps[step].detail {
                HStack(spacing: 6) {
                    Image(systemName: "lightbulb.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(theme.color(for: .moderate))
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(26)
        .animation(.easeOut(duration: 0.18), value: step)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            // Always available, on every step -- the point is that it is optional.
            Button("Skip") { dismiss() }
                .buttonStyle(.plain)
                .foregroundStyle(theme.textTertiary)

            Spacer()

            HStack(spacing: 5) {
                ForEach(steps.indices, id: \.self) { index in
                    Circle()
                        .fill(index == step ? theme.accent : theme.separator)
                        .frame(width: 6, height: 6)
                }
            }

            Spacer()

            if step > 0 {
                Button("Back") {
                    withAnimation { step -= 1 }
                }
            }

            if step < steps.count - 1 {
                Button("Next") {
                    withAnimation { step += 1 }
                }
                .keyboardShortcut(.defaultAction)
            } else {
                Button("Get Started") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
    }
}
