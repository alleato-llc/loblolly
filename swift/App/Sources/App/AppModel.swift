import Foundation
import Observation
import LoblollyEngine
import LoblollyPostgres

/// Central state for the window: the query, the plan derived from it, and the
/// current selection.
///
/// Everything downstream of a plan (findings, summary, layout, query links) is
/// recomputed in one place by `apply(_:)`, so the views never have to know how
/// or when to derive anything -- they just read.
@MainActor
@Observable
final class AppModel {

    enum RunState: Sendable, Equatable {
        case idle
        case running
        case failed(String)

        var isRunning: Bool { self == .running }
    }

    // MARK: Query input

    var queryText: String = ""

    // MARK: Derived plan state

    private(set) var document: ExplainDocument?
    private(set) var findings: [Diagnostic] = []
    private(set) var summary: PlanSummary?
    private(set) var layout: PlanLayout = .empty
    private(set) var linkIndex: QueryLinkIndex = .empty
    /// Tooltips for the figures shown on each node card, precomputed once per
    /// plan. The canvas asks for these on every frame, and building the prose
    /// is string work, so it must not happen during rendering.
    private(set) var cardTooltips: [Int: [MetricKind: String]] = [:]
    /// Worst severity attached to each node, for colouring the canvas.
    private(set) var severityByNode: [Int: Severity] = [:]
    private(set) var findingsByNode: [Int: [Diagnostic]] = [:]
    /// The query text the current plan was produced from. Kept separate from
    /// `queryText` so editing the query does not silently invalidate the links.
    private(set) var linkedQueryText: String = ""
    /// The plan exactly as Postgres returned it, kept so it can be saved
    /// byte-for-byte rather than reconstructed from the parsed model.
    private(set) var planJSON: String?
    /// Rows the statement returned, when they were collected.
    private(set) var queryResult: QueryResult?
    /// Why `queryResult` is nil or empty, so the results tab can say something
    /// more useful than "no rows".
    private(set) var resultAbsence: QueryResultAbsence = .noRun
    /// Whether the plan on screen came from a run that executed the statement.
    /// A plain EXPLAIN has estimates only, which changes what the pane can say.
    private(set) var lastRunUsedAnalyze = false

    /// The plan as Postgres returned it, reformatted for reading.
    var planJSONForDisplay: String? {
        planJSON.map(PlanArchive.prettyPrinted)
    }

    /// The same document as a foldable tree. Built once per plan rather than
    /// per redraw: it is a full walk of the document, and the outline view
    /// reads it on every frame.
    private(set) var planOutline: JSONOutlineNode?

    /// Whether there is anything on screen that discarding would lose.
    var hasResults: Bool { document != nil }

    // MARK: Selection

    var selectedNodeID: Int? {
        didSet { recomputeFocus() }
    }
    var hoveredNodeID: Int?
    private(set) var focusedNodeIDs: Set<Int> = []

    // MARK: Connection

    var settings: ConnectionSettings {
        didSet { persistSettings() }
    }
    var password: String = ""
    var options = ExplainOptions()
    private(set) var serverInfo: ServerInfo?
    private(set) var slowQueries: [SlowQuery] = []

    /// Which rules the findings go by. The plan on screen is judged again when
    /// they change, and stays as it is otherwise.
    var rules = RuleSettings() {
        didSet {
            guard rules != oldValue, let document else { return }
            judge(document)
        }
    }

    // MARK: Run state

    private(set) var runState: RunState = .idle
    private(set) var lastRunWasRolledBack = false
    var samples: [SampleQuery] = []

    private let service = PostgresService()
    private static let settingsKey = "dev.loblolly.connection"

    // MARK: - Init

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let stored = try? JSONDecoder().decode(ConnectionSettings.self, from: data) {
            settings = stored
        } else {
            settings = .testDatabase
        }
        // The bundled test container deliberately never touches the Keychain.
        //
        // Its password is a constant sitting in docker-compose.yml, so storing
        // it buys nothing -- and it costs a lot. Keychain items are bound to
        // the code identity that created them, this app is ad-hoc signed, and
        // an ad-hoc signature changes on every rebuild. Reading a stored item
        // at launch therefore makes macOS prompt for the login keychain
        // password after each build, which is intolerable in a dev loop.
        // Real servers still get proper Keychain storage.
        password = settings.matchesBundledTestDatabase
            ? ConnectionSettings.testPassword
            : (PasswordStore.load(account: settings.keychainAccount) ?? "")

        samples = SampleQuery.loadBundled()
        queryText = samples.first?.sql ?? "SELECT 1;"
    }


    private func persistSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
    }

    func savePassword() {
        // See init: the throwaway test container is never written to the
        // Keychain. Clear anything an earlier build left behind.
        guard !settings.matchesBundledTestDatabase else {
            PasswordStore.delete(account: settings.keychainAccount)
            return
        }
        if password.isEmpty {
            PasswordStore.delete(account: settings.keychainAccount)
        } else {
            PasswordStore.save(password, account: settings.keychainAccount)
        }
    }

    // MARK: - Running

    /// Whether running this statement would modify data if it were not rolled
    /// back. Surfaced in the UI so the safety net is visible, not implicit.
    var statementIsMutating: Bool {
        SQLInspector.classifyForAnalysis(queryText).isMutating
    }

    /// Runs the query.
    ///
    /// `analyze` overrides the options menu for this run only, which is what
    /// the split Explain / Explain Analyze buttons use. Nil means "whatever the
    /// options say", the single-button behaviour.
    func runExplain(analyze: Bool? = nil, collectingRows: Int? = nil) async {
        guard !runState.isRunning else { return }
        let sql = queryText
        guard !sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            runState = .failed("There is no query to run.")
            return
        }

        var options = self.options
        if let analyze { options.analyze = analyze }

        // Rows come from a second execution of the statement, so they are only
        // available when it was going to run anyway, and never for a statement
        // that writes -- see `QueryResultAbsence`.
        let rowLimit = options.analyze && !statementIsMutating ? collectingRows : nil
        resultAbsence = Self.absence(
            requestedRows: collectingRows != nil,
            analyze: options.analyze,
            isMutating: statementIsMutating)

        runState = .running
        do {
            let run = try await service.explain(
                sql: sql,
                options: options,
                settings: settings,
                password: password.isEmpty ? nil : password,
                collectingRows: rowLimit)
            var parsed = try ExplainParser.parse(json: run.json, query: sql)
            if !parsed.triggers.isEmpty {
                // The finding these add to is still good without them.
                parsed.unindexedForeignKeys = (try? await service.unindexedForeignKeys(
                    settings: settings, password: password.isEmpty ? nil : password)) ?? []
            }
            apply(parsed, queryText: sql, json: run.json)
            queryResult = run.result
            if let result = run.result, result.isEmpty {
                resultAbsence = .noRows
            }
            lastRunWasRolledBack = options.analyze
            lastRunUsedAnalyze = options.analyze
            runState = .idle
        } catch {
            runState = .failed(describe(error))
        }
    }

    /// Which explanation the results tab should give when it has no rows.
    private static func absence(
        requestedRows: Bool,
        analyze: Bool,
        isMutating: Bool
    ) -> QueryResultAbsence {
        if !analyze { return .notExecuted }
        if !requestedRows { return .notRequested }
        if isMutating { return .statementWrites }
        return .noRows
    }

    func testConnection() async {
        runState = .running
        do {
            serverInfo = try await service.testConnection(
                settings, password: password.isEmpty ? nil : password)
            runState = .idle
        } catch {
            serverInfo = nil
            runState = .failed(describe(error))
        }
    }

    func loadSlowQueries() async {
        do {
            slowQueries = try await service.slowQueries(
                settings: settings, password: password.isEmpty ? nil : password)
        } catch {
            runState = .failed(describe(error))
        }
    }

    /// Loads a plan the user pasted or opened from disk.
    ///
    /// A saved plan carries the statement it came from, so it brings its own
    /// query rather than being linked against whatever is in the editor -- see
    /// `PlanArchive`. Only a plan with no embedded statement falls back to the
    /// editor's text.
    func loadPlan(json: String, query: String? = nil) {
        let embedded = PlanArchive.queryText(in: json)
        let text = query ?? embedded ?? queryText
        do {
            let parsed = try ExplainParser.parse(json: json, query: text)
            if embedded != nil, query == nil {
                queryText = text
            }
            apply(parsed, queryText: text, json: json)
            // A pasted plan brings no rows with it, whether or not it was
            // produced with ANALYZE.
            queryResult = nil
            resultAbsence = parsed.hasActuals ? .notRequested : .notExecuted
            lastRunUsedAnalyze = parsed.hasActuals
            lastRunWasRolledBack = false
            runState = .idle
        } catch {
            runState = .failed(describe(error))
        }
    }

    // MARK: - Replacing and saving results

    /// Loads a sample, discarding whatever is on screen.
    ///
    /// The results are dropped rather than left in place: they describe the
    /// previous statement, and a plan shown next to a query it did not come
    /// from is worse than no plan -- every figure in the inspector invites
    /// being read against the wrong text.
    func loadSample(_ sample: SampleQuery) {
        queryText = sample.sql
        clearResults()
    }

    /// Drops the plan and everything derived from it, keeping the query.
    func clearResults() {
        document = nil
        planJSON = nil
        planOutline = nil
        queryResult = nil
        resultAbsence = .noRun
        lastRunUsedAnalyze = false
        findings = []
        summary = nil
        layout = .empty
        linkIndex = .empty
        linkedQueryText = ""
        cardTooltips = [:]
        severityByNode = [:]
        findingsByNode = [:]
        selectedNodeID = nil
        hoveredNodeID = nil
        lastRunWasRolledBack = false
        recomputeFocus()
    }

    /// The current plan as a self-contained document: the plan JSON with the
    /// statement embedded, so reopening it restores the pairing.
    func archivedPlan() -> String? {
        guard let planJSON else { return nil }
        return try? PlanArchive.archive(planJSON: planJSON, query: linkedQueryText)
    }

    /// A filename for the save panel, derived from the plan itself.
    var suggestedPlanFilename: String {
        document.map(PlanArchive.suggestedFilename(for:)) ?? "explain-plan.json"
    }

    func clearError() {
        if case .failed = runState { runState = .idle }
    }

    // MARK: - Deriving everything from a plan

    private func apply(_ document: ExplainDocument, queryText: String, json: String) {
        judge(document)
        self.planJSON = json
        self.planOutline = JSONOutline.build(json: json)
        layout = PlanLayoutEngine.layout(document)
        linkedQueryText = queryText
        linkIndex = queryText.isEmpty
            ? .empty
            : QueryLinkIndex.build(document: document, query: queryText)

        selectedNodeID = nil
        hoveredNodeID = nil
        recomputeFocus()
    }

    /// Derives what depends on the rules.
    private func judge(_ unjudged: ExplainDocument) {
        var document = unjudged
        document.rules = rules
        self.document = document
        let findings = DiagnosticEngine.analyze(document)
        self.findings = findings

        var byNode: [Int: [Diagnostic]] = [:]
        var severities: [Int: Severity] = [:]
        for finding in findings {
            for nodeID in finding.affectedNodeIDs {
                byNode[nodeID, default: []].append(finding)
                severities[nodeID] = max(severities[nodeID] ?? .info, finding.severity)
            }
        }
        findingsByNode = byNode
        severityByNode = severities

        // Only the metrics a card can display; the inspector builds its own
        // full set on demand for the single selected node.
        let cardKinds: [MetricKind] = [
            .selfTime, .rowsProduced, .totalRows,
            .estimatedCost, .estimatedRows, .estimateError,
        ]
        cardTooltips = Dictionary(
            uniqueKeysWithValues: document.allNodes.map { node in
                let entries = cardKinds.compactMap { kind -> (MetricKind, String)? in
                    guard let presented = MetricGuide.present(kind, for: node, in: document)
                    else { return nil }
                    return (kind, presented.tooltip)
                }
                return (node.id, Dictionary(uniqueKeysWithValues: entries))
            })

        summary = PlanSummary.build(document: document, findings: findings)
    }

    // MARK: - Selection and focus

    /// The set of nodes that stay in focus: the selected node, its ancestors,
    /// and its whole subtree. That is exactly the data path that produces the
    /// selected node's output, which is what a person is asking about when they
    /// click one.
    private func recomputeFocus() {
        guard let document, let selected = selectedNodeID else {
            focusedNodeIDs = []
            return
        }
        var focused = Set(document.root.ancestryPath(to: selected) ?? [])
        if let node = document.root.node(withID: selected) {
            focused.formUnion(node.flattened.map(\.id))
        }
        focusedNodeIDs = focused
    }

    func focusState(for nodeID: Int) -> NodeFocus {
        guard selectedNodeID != nil else { return .neutral }
        if nodeID == selectedNodeID { return .selected }
        return focusedNodeIDs.contains(nodeID) ? .related : .receded
    }

    func severity(for nodeID: Int) -> Severity? {
        severityByNode[nodeID]
    }

    func tooltips(for node: PlanNode) -> [MetricKind: String] {
        cardTooltips[node.id] ?? [:]
    }

    func node(_ id: Int) -> PlanNode? {
        document?.root.node(withID: id)
    }

    var selectedNode: PlanNode? {
        selectedNodeID.flatMap { node($0) }
    }

    /// Selects whichever node claims the given offset in the query text. When
    /// several nodes share a name, prefers the one doing the most work.
    func selectNode(atQueryOffset offset: Int) {
        let candidates = linkIndex.nodes(at: offset, in: queryText)
        guard let document, !candidates.isEmpty else { return }
        let best = candidates
            .compactMap { document.root.node(withID: $0) }
            .max { document.impact(of: $0) < document.impact(of: $1) }
        selectedNodeID = best?.id ?? candidates.first
    }

    /// Query ranges to highlight for the current selection or hover, each
    /// tagged with how strongly it belongs to the node.
    var highlightedQueryRanges: [LinkedRange] {
        // Selection wins over hover, not the other way round. Hover is a
        // preview for when nothing is committed yet; once a node has been
        // clicked the highlight has to stay put, or moving the pointer toward
        // the editor swaps it for whatever card it crosses on the way. It also
        // keeps this in step with the inspector, which follows selection only.
        // Passing the *current* text is what makes an edited query safe: the
        // index holds offsets into the text it was built from and returns
        // nothing for any other, rather than painting spans over characters
        // that have since moved.
        guard let target = selectedNodeID ?? hoveredNodeID else { return [] }
        return linkIndex.ranges(for: target, in: queryText)
    }

    /// True when the query has been edited since the plan was produced, so the
    /// links no longer necessarily line up.
    var queryDivergedFromPlan: Bool {
        document != nil && queryText != linkedQueryText
    }

    // MARK: - Errors

    private func describe(_ error: Error) -> String {
        if let parseError = error as? ExplainParseError {
            return parseError.errorDescription ?? "\(parseError)"
        }
        if let serviceError = error as? PostgresServiceError {
            return serviceError.errorDescription ?? "\(serviceError)"
        }
        // PostgresNIO surfaces server errors with a lot of connection detail;
        // the message field is the part a person needs.
        let text = String(describing: error)
        if let range = text.range(of: "message: \"") {
            let rest = text[range.upperBound...]
            if let end = rest.firstIndex(of: "\"") {
                return String(rest[..<end])
            }
        }
        return error.localizedDescription
    }
}
