import SwiftUI
import LoblollyEngine

/// The plan graph.
///
/// Root at the top, scans at the bottom, data flowing upward along edges whose
/// thickness is the number of rows that travelled them. Selecting a node throws
/// everything off its data path out of focus, which turns a dense tree into a
/// single readable path.
struct PlanCanvasView: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    @State private var zoom: CGFloat = 1
    @State private var committedZoom: CGFloat = 1
    @State private var showsRowLabels = true

    private let minZoom: CGFloat = 0.3
    private let maxZoom: CGFloat = 2.0

    var body: some View {
        GeometryReader { viewport in
            ZStack {
                background

                if model.document != nil {
                    planScroll(viewport: viewport.size)
                } else {
                    EmptyPlanView()
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let document = model.document {
                    CanvasLegend(hasActuals: document.hasActuals).padding(14)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if model.document != nil {
                    zoomControls(viewport: viewport.size).padding(14)
                }
            }
        }
    }

    // MARK: - Background

    private var background: some View {
        ZStack {
            theme.canvasBase
            // A vignette pushes the edges of the canvas back, so cards read as
            // floating above a recessed surface rather than pasted on a flat one.
            RadialGradient(
                colors: [.clear, theme.canvasVignette.opacity(0.75)],
                center: .center,
                startRadius: 120,
                endRadius: 900)
        }
        .ignoresSafeArea()
    }

    // MARK: - Plan

    private func planScroll(viewport: CGSize) -> some View {
        ScrollView([.horizontal, .vertical]) {
            planContent
                .frame(
                    width: model.layout.contentSize.width * zoom,
                    height: model.layout.contentSize.height * zoom,
                    alignment: .topLeading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .gesture(magnification)
        .onAppear { fit(to: viewport) }
    }

    private var planContent: some View {
        ZStack(alignment: .topLeading) {
            EdgeLayer(
                layout: model.layout,
                focusFor: { model.focusState(for: $0) },
                impactFor: impact(of:),
                showsLabels: showsRowLabels && zoom >= 0.7)

            ForEach(model.layout.nodes) { placed in
                if let node = model.node(placed.id) {
                    PlanNodeCard(
                        node: node,
                        impact: impact(of: placed.id),
                        severity: model.severity(for: placed.id),
                        focus: model.focusState(for: placed.id),
                        isHovered: model.hoveredNodeID == placed.id,
                        hasActuals: model.document?.hasActuals ?? false,
                        estimateSeverity: model.document?.estimateSeverity(for: node),
                        tooltips: model.tooltips(for: node))
                        .frame(width: placed.frame.width, height: placed.frame.height)
                        .position(x: placed.frame.midX, y: placed.frame.midY)
                        .onHover { inside in
                            if inside {
                                model.hoveredNodeID = placed.id
                            } else if model.hoveredNodeID == placed.id {
                                // Only retract our own hover. Moving between
                                // adjacent cards fires the new card's enter
                                // before this card's exit, so clearing
                                // unconditionally would wipe out the newer
                                // value and leave nothing hovered.
                                model.hoveredNodeID = nil
                            }
                        }
                        .onTapGesture {
                            model.selectedNodeID =
                                model.selectedNodeID == placed.id ? nil : placed.id
                        }
                        .help(tooltip(for: node))
                    }
            }
        }
        .frame(
            width: model.layout.contentSize.width,
            height: model.layout.contentSize.height,
            alignment: .topLeading)
        .scaleEffect(zoom, anchor: .topLeading)
    }

    private func impact(of nodeID: Int) -> Double {
        guard let document = model.document, let node = model.node(nodeID) else { return 0 }
        return document.impact(of: node)
    }

    private func tooltip(for node: PlanNode) -> String {
        // Facts first -- someone hovering a specific card usually wants the
        // numbers -- then what this kind of node actually is, for when they do
        // not recognise the name.
        var facts: [String] = []
        if let subject = node.subject { facts.append("on \(subject)") }
        if let time = node.metrics.exclusiveTime {
            facts.append("self time \(Fmt.duration(time))")
        }
        if let rows = node.metrics.totalActualRows {
            facts.append("\(Fmt.rows(rows)) rows")
        }
        if let findings = model.findingsByNode[node.id], !findings.isEmpty {
            facts.append("\(findings.count) finding\(findings.count == 1 ? "" : "s")")
        }

        let explanation = NodeGuide.explain(node)
        var text = explanation.title
        if !facts.isEmpty { text += " · " + facts.joined(separator: " · ") }
        text += "\n\n\(explanation.whatItIs)"
        text += "\n\nWatch for: \(explanation.whatToWatch)"
        return text
    }

    // MARK: - Zoom

    private var magnification: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                zoom = clampZoom(committedZoom * value.magnification)
            }
            .onEnded { _ in committedZoom = zoom }
    }

    private func clampZoom(_ value: CGFloat) -> CGFloat {
        min(max(value, minZoom), maxZoom)
    }

    private func fit(to viewport: CGSize) {
        let content = model.layout.contentSize
        guard content.width > 0, content.height > 0 else { return }
        let scale = min(
            viewport.width / content.width,
            viewport.height / content.height)
        // Never auto-zoom past 1:1 -- blowing a two-node plan up to fill a
        // 27-inch display looks broken.
        zoom = clampZoom(min(scale, 1))
        committedZoom = zoom
    }

    private func zoomControls(viewport: CGSize) -> some View {
        HStack(spacing: 2) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) { setZoom(zoom - 0.15) }
            } label: { Image(systemName: "minus") }
                .disabled(zoom <= minZoom)

            Text("\(Int(zoom * 100))%")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(theme.textSecondary)
                .frame(width: 40)

            Button {
                withAnimation(.easeOut(duration: 0.18)) { setZoom(zoom + 0.15) }
            } label: { Image(systemName: "plus") }
                .disabled(zoom >= maxZoom)

            Divider().frame(height: 14)

            Button {
                withAnimation(.easeOut(duration: 0.22)) { fit(to: viewport) }
            } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .help("Fit plan to window")

            Button {
                withAnimation(.easeOut(duration: 0.18)) { setZoom(1) }
            } label: { Image(systemName: "1.square") }
                .help("Actual size")

            Button {
                showsRowLabels.toggle()
            } label: {
                Image(systemName: showsRowLabels ? "tag.fill" : "tag")
            }
            .help("Toggle row counts on edges")
        }
        .buttonStyle(.borderless)
        .font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(theme.separator, lineWidth: 0.5))
    }

    private func setZoom(_ value: CGFloat) {
        zoom = clampZoom(value)
        committedZoom = zoom
    }
}
