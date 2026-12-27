import SwiftUI
import AppKit
import LoblollyEngine

/// A SQL text editor with syntax colouring and plan linking.
///
/// This is an `NSTextView` rather than a SwiftUI `TextEditor` because the
/// linking in both directions needs things SwiftUI does not expose: applying
/// attributes to arbitrary ranges, and turning a click into a character offset.
///
/// * Selecting a plan node highlights the table or alias it reads.
/// * Clicking a table or alias selects the node that read it.
struct SQLEditorView: NSViewRepresentable {
    @Binding var text: String
    /// Ranges to emphasise, driven by the current plan selection.
    var highlightRanges: [LinkedRange]
    var isEditable: Bool
    /// Called with a UTF-16 offset whenever the caret moves.
    var onCaretMove: (Int) -> Void
    /// Read here rather than in the Coordinator, which is not a View. Because
    /// this is a stored property, a theme change re-runs `updateNSView` and the
    /// editor restyles itself for free.
    @Environment(\.theme) private var theme

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false

        guard let textView = scrollView.documentView as? NSTextView else {
            return scrollView
        }

        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = Self.editorFont
        textView.textContainerInset = NSSize(width: 10, height: 12)
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        // Long SQL lines should wrap rather than scroll horizontally.
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true

        textView.string = text
        context.coordinator.applyStyling(to: textView, highlights: highlightRanges)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        context.coordinator.parent = self
        textView.isEditable = isEditable

        // Replacing the string resets the caret, so only do it when the text
        // actually changed underneath us (a sample was loaded, say).
        if textView.string != text {
            let selection = textView.selectedRange()
            textView.string = text
            let clamped = min(selection.location, (text as NSString).length)
            textView.setSelectedRange(NSRange(location: clamped, length: 0))
        }

        context.coordinator.applyStyling(to: textView, highlights: highlightRanges)
    }

    /// Base size for unhighlighted text. Linked ranges render up to
    /// `maxHighlightSize` so the selected node's footprint physically grows.
    static let baseSize: CGFloat = 12.5
    static let maxHighlightSize: CGFloat = baseSize + 1.5
    static let editorFont = NSFont.monospacedSystemFont(ofSize: baseSize, weight: .regular)

    // MARK: - Coordinator

    /// AppKit calls these delegate methods on the main thread, but the protocol
    /// itself is not actor-annotated, so the isolation has to be stated here for
    /// the text storage and font access below to be legal under Swift 6.
    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SQLEditorView
        /// Guards against re-entrancy: applying attributes mutates the text
        /// storage, which would otherwise re-trigger styling.
        private var isStyling = false
        private var lastStyledText = ""
        private var lastHighlights: [LinkedRange] = []
        private var lastTheme: Theme?

        init(_ parent: SQLEditorView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard !isStyling, let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            applyStyling(to: textView, highlights: parent.highlightRanges)
        }

        /// Reporting the caret rather than hooking `mouseDown` means arrow keys
        /// and clicks both drive the plan selection, which is what someone
        /// reading a query expects.
        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isStyling, let textView = notification.object as? NSTextView else { return }
            parent.onCaretMove(textView.selectedRange().location)
        }

        // MARK: Styling

        /// Indents the continuation of a wrapped line.
        ///
        /// Without this, the tail of a long `SELECT` list wraps to column 0 and
        /// reads as a new statement -- `AS units,` on its own line looks like
        /// SQL, not like the end of the line above it.
        private static let wrappingStyle: NSParagraphStyle = {
            let style = NSMutableParagraphStyle()
            style.headIndent = 22
            // Pinned rather than proportional. Highlighted ranges render a
            // little larger, which would otherwise make individual lines taller
            // and shove the rest of the query up and down every time the
            // selection changes. A fixed height sized for the largest
            // highlighted glyphs keeps the text vertically still.
            let lineHeight = (SQLEditorView.maxHighlightSize * 1.35).rounded(.up)
            style.minimumLineHeight = lineHeight
            style.maximumLineHeight = lineHeight
            return style
        }()

        func applyStyling(to textView: NSTextView, highlights: [LinkedRange]) {
            let source = textView.string
            // Re-tokenising on every keystroke is fine for query-sized text,
            // but skip the work when nothing relevant changed.
            guard source != lastStyledText || highlights != lastHighlights
                || parent.theme != lastTheme else { return }
            lastStyledText = source
            lastHighlights = highlights
            lastTheme = parent.theme

            guard let storage = textView.textStorage else { return }
            let full = NSRange(location: 0, length: (source as NSString).length)

            isStyling = true
            storage.beginEditing()

            storage.setAttributes([
                .font: SQLEditorView.editorFont,
                .foregroundColor: NSColor(parent.theme.textPrimary),
                .paragraphStyle: Self.wrappingStyle,
            ], range: full)

            for token in SQLTokenizer.tokenize(source) {
                guard let color = parent.theme.syntaxColor(for: token.kind) else { continue }
                guard NSMaxRange(token.range) <= full.length else { continue }
                storage.addAttribute(.foregroundColor, value: color, range: token.range)
                if token.kind == .keyword {
                    storage.addAttribute(
                        .font,
                        value: NSFont.monospacedSystemFont(
                            ofSize: SQLEditorView.baseSize, weight: .semibold),
                        range: token.range)
                }
            }

            // Linked ranges last so they win over syntax colours.
            //
            // All three roles share one hue, varying only in intensity. That
            // reads as a single spotlight on everything the selected node
            // touches -- strongest on the table it reads, faintest on the
            // columns it merely emits -- and avoids inventing new hues that
            // would collide with the syntax colours or the severity ramp.
            let accent = NSColor(parent.theme.accent)
            for link in highlights where NSMaxRange(link.range) <= full.length {
                // Four levers move together per role -- fill, size, weight and
                // underline -- so the tiers stay apart from each other even
                // once all of them are strong enough to notice.
                let fill: CGFloat
                let size: CGFloat
                let weight: NSFont.Weight
                let underline: NSUnderlineStyle?

                switch link.role {
                case .relation:
                    fill = 0.46
                    size = SQLEditorView.baseSize + 1.5
                    weight = .bold
                    underline = .thick
                case .condition:
                    fill = 0.30
                    size = SQLEditorView.baseSize + 1.0
                    weight = .semibold
                    underline = .single
                case .output:
                    fill = 0.15
                    size = SQLEditorView.baseSize
                    weight = .regular
                    underline = nil
                }

                storage.addAttribute(
                    .backgroundColor,
                    value: accent.withAlphaComponent(fill),
                    range: link.range)

                if size != SQLEditorView.baseSize || weight != .regular {
                    storage.addAttribute(
                        .font,
                        value: NSFont.monospacedSystemFont(ofSize: size, weight: weight),
                        range: link.range)
                }
                if let underline {
                    storage.addAttribute(
                        .underlineStyle, value: underline.rawValue, range: link.range)
                    storage.addAttribute(.underlineColor, value: accent, range: link.range)
                }
            }

            storage.endEditing()
            isStyling = false
        }

    }
}
