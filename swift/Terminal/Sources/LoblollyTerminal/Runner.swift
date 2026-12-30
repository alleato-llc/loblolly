import Foundation
import LoblollyEngine
import LoblollyPostgres

/// Turns what was asked for into plans.
final class Runner {
    private let invocation: Invocation
    private let environment: [String: String]
    private let rules: RuleSettings
    private let parameters: QueryParameters
    /// Worked out when the first query needs it, since a saved plan needs none.
    private var known: Connection?
    private let service = PostgresService()

    init(_ invocation: Invocation, environment: [String: String], rules: RuleSettings) throws {
        self.invocation = invocation
        self.environment = environment
        self.rules = rules
        var parameters = QueryParameters()
        if let path = invocation.parametersFile {
            do {
                parameters = try QueryParameters(json: QuerySource.contents(of: path))
            } catch let error as QueryParametersError {
                throw SourceError(message: "\(path): \(error.message)")
            }
        }
        for given in invocation.parameters { parameters.set(given.name, to: given.value) }
        self.parameters = parameters
    }

    private func connection() throws -> Connection {
        if let known { return known }
        var connection = try Connection(
            options: invocation.connection, environment: environment,
            timeoutSeconds: invocation.timeoutSeconds)
        if connection.password == nil {
            do {
                connection.password = try PasswordFile.password(
                    for: connection.settings, environment: environment)
            } catch {
                CommandLineTool.complain(CommandLineTool.message(for: error))
            }
        }
        known = connection
        return connection
    }

    // MARK: - Plans

    /// An earlier run: a report, or a plan to make one of.
    func baseline(_ path: String) throws -> [QueryReport] {
        let text = try QuerySource.contents(of: path)
        do {
            if AuditFile.isAudit(text) { return try AuditFile.read(text) }
            return [try LoadedPlan(json: text, rules: rules).report(name: path)]
        } catch {
            throw SourceError(message: "\(path): \(CommandLineTool.message(for: error))")
        }
    }

    /// The plan of a source, with the statements that functions ran.
    func plan(_ source: QuerySource) throws -> (LoadedPlan, [QueryReport]) {
        switch source.kind {
        case .plan(let json): return (try LoadedPlan(json: json, rules: rules), [])
        case .query(let statement):
            return try explain(statement, called: source.name, withPipeline: true)
        case .report: throw SourceError(message: "That is a report, and not a plan.")
        }
    }

    /// Throws what ends the whole run. What goes wrong with one query is in its
    /// report.
    func report(_ source: QuerySource) throws -> QueryReport {
        let name = source.name
        switch source.kind {
        case .report(let report):
            return report
        case .plan(let json):
            do {
                return try LoadedPlan(json: json, rules: rules).report(name: name)
            } catch {
                return .failed(name: name, query: nil, error: CommandLineTool.message(for: error))
            }
        case .query(let statement):
            do {
                let (plan, nested) = try explain(statement, called: name, withPipeline: false)
                var report = plan.report(name: name)
                report.nested = nested
                return report
            } catch let error as UsageError {
                throw error
            } catch PostgresServiceError.unreachable(let message) {
                // The next query would find the server no better.
                throw PostgresServiceError.unreachable(message)
            } catch PostgresServiceError.autoExplain {
                throw PostgresServiceError.autoExplain
            } catch {
                return .failed(
                    name: name,
                    query: statement.sql.trimmingCharacters(in: .whitespacesAndNewlines),
                    error: CommandLineTool.message(for: error))
            }
        }
    }

    // MARK: - The server

    func foreignKeys() throws -> [ForeignKey] {
        let connection = try connection()
        let service = service
        return try Self.waiting {
            try await service.unindexedForeignKeys(
                settings: connection.settings, password: connection.password)
        }
    }

    /// `withPipeline` also times the steps before planning, which takes another
    /// connection and which only the report on one query shows.
    private func explain(
        _ statement: SQLStatement, called name: String, withPipeline: Bool
    ) throws -> (LoadedPlan, [QueryReport]) {
        let sql = statement.sql
        let values = try parameters.values(for: statement, called: name)
        let connection = try connection()
        let (settings, password) = (connection.settings, connection.password)
        var options = ExplainOptions()
        options.analyze = invocation.analyze
        let (service, rules, nested) = (service, rules, invocation.nested)

        return try Self.waiting { [options] in
            // One after the other: the second would take processor time from the
            // query being measured.
            let run = try await service.explain(
                sql: sql, options: options, settings: settings, password: password,
                parameters: values, nested: nested)
            let statistics = withPipeline
                ? await service.pipelineStatistics(sql: sql, settings: settings, password: password)
                : .notCollected
            var document = try ExplainParser.parse(
                json: run.json, query: sql.trimmingCharacters(in: .whitespacesAndNewlines))
            if !document.triggers.isEmpty {
                // Not an error when they cannot be had. The finding they would add
                // to is still good without them.
                document.unindexedForeignKeys = (try? await service.unindexedForeignKeys(
                    settings: settings, password: password)) ?? []
            }
            return (
                LoadedPlan(document: document, rules: rules, statistics: statistics),
                QueryReport.nested(in: run.messages, rules: rules))
        }
    }

    /// Runs async work to completion from synchronous code. Safe here because
    /// the work never needs the main thread this blocks.
    private static func waiting<T: Sendable>(
        _ body: @escaping @Sendable () async throws -> T
    ) throws -> T {
        let box = ResultBox<T>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do { box.result = .success(try await body()) } catch { box.result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try box.result!.get()
    }
}

/// Written once before the semaphore is signalled and read once after.
private final class ResultBox<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}
