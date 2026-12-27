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
    @Environment(PanelLayout.self) private var layout

    @AppStorage("dev.loblolly.breakdownOrder")
    private var orderRaw = PlanBreakdown.Order.planOrder.rawValue

    private var order: PlanBreakdown.Order {
        PlanBreakdown.Order(rawValue: orderRaw) ?? .planOrder
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !layout.isCollapsed(.breakdown) {
                Divider()
                content
            }
        }
        .background(theme.panel)
    }

    // MARK: - Header

    private var header: some View {
        PanelHeader(panel: .breakdown) {
            if !layout.isCollapsed(.breakdown), model.document != nil {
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
    }

    // MARK: - Rows

    @ViewBuilder
    private var content: some View {
        if let document = model.document {
            let rows = PlanBreakdown.rows(for: document, order: order)
            let maxShare = PlanBreakdown.maxShare(rows)

            let indent = BreakdownRowView.indentStep(maxDepth: rows.map(\.depth).max() ?? 0)

            ScrollViewReader { proxy in
                // Vertical only. Rows used to be as wide as their longest label
                // and the pane scrolled sideways, which put the figures -- what
                // the pane is for -- out of sight on any deep plan.
                ScrollView(.vertical) {
                    VStack(spacing: 1) {
                        ForEach(rows) { row in
                            BreakdownRowView(
                                row: row,
                                fraction: PlanBreakdown.barFraction(
                                    row, maxShare: maxShare),
                                indent: order == .planOrder ? indent : 0,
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
    /// Points of indentation per level of depth.
    let indent: CGFloat
    let hasActuals: Bool
    let severity: Severity?
    let isSelected: Bool
    let isHovered: Bool

    /// Nine points a level, squeezed once a plan is deep enough that the
    /// indentation would leave no room for the names it is indenting.
    static func indentStep(maxDepth: Int) -> CGFloat {
        min(9, 90 / CGFloat(max(1, maxDepth)))
    }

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
            // row without dictating its size.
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
            Spacer().frame(width: CGFloat(row.depth) * indent)

            Image(systemName: Theme.symbol(for: row.kind))
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 12)

            // The widest form that fits. The name gives way, never the figures:
            // the schema goes first, and only then is anything cut off.
            ViewThatFits(in: .horizontal) {
                name(subject: row.subject).fixedSize()
                name(subject: row.shortSubject).fixedSize()
                name(subject: row.shortSubject)
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help([row.title, row.subject].compactMap { $0 }.joined(separator: " on "))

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

    private func name(subject: String?) -> some View {
        HStack(spacing: 5) {
            Text(row.title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(theme.textPrimary)
                .layoutPriority(1)

            if let subject {
                // Secondary rather than tertiary: this text is drawn over the
                // heat bar, which spends contrast the panel would otherwise
                // give it. The quietest grey is for text on a plain surface.
                Text(subject)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(theme.textSecondary)
            }
        }
    }
}
