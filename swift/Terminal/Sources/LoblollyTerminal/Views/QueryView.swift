import Foundation
import LoblollyEngine
import Tint

/// The statement, with the part the selected node answers for lit up.
struct QueryView: Widget {
    let explorer: Explorer
    let query: String
    let theme: ExplorerTheme

    func lineCount(width: Int) -> Int { lines(width: width).count }

    func render(area: Rect, buffer: inout Buffer) {
        let lines = lines(width: area.width)
        // Start a line above the first lit one, or the whole thing if it fits.
        let lit = lines.firstIndex { $0.isLit } ?? 0
        let start = min(max(0, lit - 1), max(0, lines.count - area.height))
        Text(lines: lines.dropFirst(start).map(\.text)).render(area: area, buffer: &buffer)
    }

    private struct Line {
        var spans: [StyledSpan] = []
        var width = 0
        var isLit = false
        var text: TextLine { TextLine(spans) }
    }

    private func lines(width: Int) -> [Line] {
        let ranges = explorer.plan.links
            .ranges(for: explorer.selectedNodeID, in: query).map(\.range)
        var lines = [Line()]
        var offset = 0
        for character in query {
            // Links count in UTF-16, as the editor that first used them does.
            let isLit = ranges.contains { NSLocationInRange(offset, $0) }
            offset += character.utf16.count
            if character.isNewline {
                lines.append(Line())
                continue
            }
            if lines[lines.count - 1].width >= max(1, width - 1) { lines.append(Line()) }
            lines[lines.count - 1].spans.append(StyledSpan(
                String(character), style: isLit ? theme.linked : theme.secondary))
            lines[lines.count - 1].width += 1
            lines[lines.count - 1].isLit = lines[lines.count - 1].isLit || isLit
        }
        return lines
    }
}
