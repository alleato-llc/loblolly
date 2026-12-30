import Foundation
import PostgresNIO
import LoblollyEngine

extension PostgresService {
    /// Times the steps before planning, by asking the server to `PREPARE` the
    /// statement with its parser statistics on. The statement is not run.
    ///
    /// On a connection of its own. Preparing a statement fills the session's
    /// catalog caches, which would flatter the planning time of an `EXPLAIN`
    /// that came after it; and after one, it would be flattered itself.
    ///
    /// Never throws. The plan is what was asked for, and it is still good when
    /// this extra is not to be had.
    public func pipelineStatistics(
        sql: String, settings: ConnectionSettings, password: String?
    ) async -> ServerStatistics {
        let statement = Self.bareStatement(sql)
        do {
            let channel = try await settings.openChannel()
            return try await withConnection(
                settings, password: password, channel: channel
            ) { connection in
                let reader = reader(connection)
                try await reader.begin("READ ONLY", settings)
                do {
                    try await reader.run("SET LOCAL log_parser_stats = on")
                } catch let error as PSQLError
                    where error.serverInfo?[.sqlState] == "42501" {
                    return .unavailable(
                        "Timing parse, analyse and rewrite needs a superuser, or "
                        + "GRANT SET ON PARAMETER log_parser_stats (Postgres 15 and later).")
                }
                try await reader.run("SET LOCAL client_min_messages = log")
                try await reader.assumeRole(settings)

                let collector = try await NoticeCollector.attach(to: channel)
                do {
                    try await reader.run("PREPARE loblolly_pipeline AS \(statement)")
                } catch let error as PSQLError
                    where error.serverInfo?[.sqlState] == "42601" {
                    // The same text has just been explained, so what is wrong is
                    // the kind of statement: EXPLAIN takes a few PREPARE does not.
                    return .unavailable(
                        "Postgres cannot time parse, analyse and rewrite for this kind of statement.")
                }
                let notices = try await collector.take(on: channel)
                try await reader.run("ROLLBACK")
                return ServerStatistics(notices: notices)
            }
        } catch {
            return .unavailable(
                "Parse, analyse and rewrite could not be timed. "
                + PostgresCellText.message(for: error))
        }
    }

    /// The database's foreign keys with no index, the largest table first.
    ///
    /// Partial indexes do not count, since the check looks at every row, and a key
    /// that a partition inherited is reported once, on the table it was declared
    /// on. The names come out quoted where they have to be.
    public func unindexedForeignKeys(
        settings: ConnectionSettings, password: String?
    ) async throws -> [ForeignKey] {
        try await withConnection(settings, password: password) { connection in
            let reader = reader(connection)
            try await reader.begin("READ ONLY", settings)
            let rows = try await reader.read("""
                SELECT coalesce(json_agg(json_build_object(
                    'name', c.conname,
                    'table', format('%I.%I', n.nspname, r.relname),
                    'columns', (SELECT json_agg(quote_ident(a.attname) ORDER BY k.place)
                                FROM unnest(c.conkey) WITH ORDINALITY AS k(attnum, place)
                                JOIN pg_attribute a
                                  ON a.attrelid = c.conrelid AND a.attnum = k.attnum),
                    'references', format('%I.%I', fn.nspname, f.relname),
                    'rows', r.reltuples)), '[]')::text
                FROM pg_constraint c
                JOIN pg_class r ON r.oid = c.conrelid
                JOIN pg_namespace n ON n.oid = r.relnamespace
                JOIN pg_class f ON f.oid = c.confrelid
                JOIN pg_namespace fn ON fn.oid = f.relnamespace
                WHERE c.contype = 'f' AND c.conparentid = 0
                  AND NOT EXISTS (
                    SELECT 1
                    FROM pg_index i
                    JOIN pg_class ic ON ic.oid = i.indexrelid
                    JOIN pg_am am ON am.oid = ic.relam
                    WHERE i.indrelid = c.conrelid AND i.indisvalid AND i.indpred IS NULL
                      AND am.amname IN ('btree', 'hash')
                      AND i.indnkeyatts >= cardinality(c.conkey)
                      AND (i.indkey::int2[])[0:cardinality(c.conkey) - 1] @> c.conkey)
                """, limit: 1).rows
            return ForeignKey.list(json: rows.first?.first.flatMap { $0 } ?? "[]")
        }
    }
}
