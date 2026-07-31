import SwiftUI
import LoblollyEngine

/// A bar per plan node, showing how the query's work divides up.
///
/// The canvas shows the same quantity as a heat stripe, but comparing two nodes
/// there means hunting across a zoomable graph. Here every node is one row, so
/// the shape of the plan's cost is readable in a glance — and it doubles as a
/// compact map of a plan too large to fit on screen.
///
/// The row *is* the bar: a heat-coloured fill behind the text rather than a
/// separate bar column, because after indentation a 380pt pane has no room for
/// both.
struct BreakdownPane: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    @AppStorage("dev.loblolly.breakdownOrder")
    private var orderRaw = PlanBreakdown.Order.planOrder.rawValue
    @AppStorage("dev.loblolly.breakdownExpanded") private var isExpanded = true

    private var order: PlanBreakdown.Order {
        PlanBreakdown.Order(rawValue: orderRaw) ?? .planOrder
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if isExpanded {
                Divider()
                content
            }
        }
        .background(theme.panel)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                    Text("BREAKDOWN")
                        .font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(theme.textTertiary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            if isExpanded, model.document != nil {
                Picker("", selection: Binding(
                    get: { order },
                    set: { orderRaw = $0.rawValue })
                ) {
                    ForEach(PlanBreakdown.Order.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    // MARK: - Rows

    @ViewBuilder
    private var content: some View {
        if let document = model.document {
            let rows = PlanBreakdown.rows(for: document, order: order)
            let maxShare = PlanBreakdown.maxShare(rows)

            GeometryReader { viewport in
              ScrollViewReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    // A plain VStack, not Lazy: the stack has to measure every
                    // row to adopt the width of the widest one. Without that,
                    // rows would size independently, the right-hand columns
                    // would not line up, and bars of equal share would render
                    // at different lengths. Plans are small enough that
                    // measuring them all is free.
                    VStack(spacing: 1) {
                        ForEach(rows) { row in
                            BreakdownRowView(
                                row: row,
                                fraction: PlanBreakdown.barFraction(
                                    row, maxShare: maxShare),
                                indented: order == .planOrder,
                                hasActuals: document.hasActuals,
                                severity: model.severity(for: row.nodeID),
                                isSelected: model.selectedNodeID == row.nodeID,
                                isHovered: model.hoveredNodeID == row.nodeID)
                                .id(row.nodeID)
                                .onTapGesture {
                                    model.selectedNodeID =
                                        model.selectedNodeID == row.nodeID
                                        ? nil : row.nodeID
                                }
                                .onHover { inside in
                                    if inside {
                                        model.hoveredNodeID = row.nodeID
                                    } else if model.hoveredNodeID == row.nodeID {
                                        // Same guard as the canvas: the next
                                        // row's enter fires before this row's
                                        // exit, so clearing unconditionally
                                        // would discard the newer value.
                                        model.hoveredNodeID = nil
                                    }
                                }
                        }
                    }
                    // Fill the pane when the content is narrower than it, so
                    // bars still span the full width instead of hugging the
                    // longest label.
                    .frame(minWidth: viewport.size.width, alignment: .leading)
                    .padding(.vertical, 4)
                }
                .scrollBounceBehavior(.basedOnSize)
                // Selecting on the canvas should reveal the row here too.
                .onChange(of: model.selectedNodeID) { _, id in
                    guard let id else { return }
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
              }
            }

            footer(document: document)
        } else {
            VStack {
                Spacer()
                Text("Run a query to see where its time goes.")
                    .font(.system(size: 11))
                    .foregroundStyle(theme.textTertiary)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func footer(document: ExplainDocument) -> some View {
        HStack(spacing: 4) {
            Image(systemName: document.hasActuals ? "clock" : "gauge.medium")
                .font(.system(size: 8.5))
            Text(document.hasActuals
                 ? "share of measured work"
                 : "share of estimated cost")
                .font(.system(size: 10))
            Spacer()
        }
        .foregroundStyle(theme.textTertiary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .overlay(alignment: .top) { Divider() }
    }
}

/// One row: an indented label over a proportional heat fill.
private struct BreakdownRowView: View {
    @Environment(\.theme) private var theme
    let row: BreakdownRow
    /// Bar width as a fraction of the track, already normalised to the
    /// heaviest node in the plan.
    let fraction: Double
    let indented: Bool
    let hasActuals: Bool
    let severity: Severity?
    let isSelected: Bool
    let isHovered: Bool

    private var tint: Color { theme.heat(row.share) }

    /// Opaque, and mixed by the palette rather than by an alpha here: the row's
    /// text sits on top of this, so how strongly it tints is a legibility
    /// decision and belongs where it can be tested.
    private var fill: Color {
        theme.heatFill(
            row.share,
            strength: row.isTrivial ? Palette.HeatFill.recessed : Palette.HeatFill.normal)
    }

    var body: some View {
        label
            .frame(height: 22)
            // The bar lives in a background so its GeometryReader measures the
            // row without dictating its width -- a GeometryReader in the layout
            // path would swallow all available space and stop the row sizing to
            // its own content, which is what horizontal scrolling depends on.
            .background {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(fill)
                            .frame(width: max(2, geometry.size.width * fraction))

                        if isSelected {
                            RoundedRectangle(cornerRadius: 3)
                                .strokeBorder(theme.accent, lineWidth: 1.5)
                        } else if isHovered {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(theme.textPrimary.opacity(0.06))
                        }
                    }
                }
            }
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        // Trivial rows stay present -- removing them would break the tree that
        // the indentation exists to show -- but recede.
        .opacity(row.isTrivial && !isSelected ? 0.55 : 1)
    }

    private var label: some View {
        HStack(spacing: 5) {
            if indented {
                Spacer().frame(width: CGFloat(row.depth) * 9)
            }

            Image(systemName: Theme.symbol(for: row.kind))
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 12)

            Text(row.title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(theme.textPrimary)
                .fixedSize()

            if let subject = row.subject {
                // Deliberately not truncated. A middle-elided
                // "shop…items" is unreadable, and at depth 4 the indent leaves
                // little room, so the row is allowed to grow and the pane
                // scrolls horizontally instead.
                // Secondary rather than tertiary: this text is drawn over the
                // heat bar, which spends contrast the panel would otherwise
                // give it. The quietest grey is for text on a plain surface.
                Text(subject)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize()
            }

            // Keeps the numbers off the label even when the row is at its
            // natural width and nothing is stretching it.
            Spacer(minLength: 14)

            if let severity, severity >= .moderate {
                Image(systemName: severity.symbolName)
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(theme.color(for: severity))
            }

            Text(Fmt.share(row.share))
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(theme.textSecondary)
                .frame(width: 40, alignment: .trailing)

            if hasActuals {
                Text(Fmt.duration(row.selfTime))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 52, alignment: .trailing)
            }
        }
        .padding(.horizontal, 5)
    }
}
