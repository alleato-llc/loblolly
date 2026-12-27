import Foundation
import Testing
@testable import LoblollyEngine

/// The console decides whether a write gets a transaction by consulting this
/// state, so a wrong answer here is a `DELETE` that cannot be undone.
@Suite("Console transactions")
struct ConsoleTransactionTests {

    private func state(after statements: [String]) -> ConsoleTransactionState {
        var state = ConsoleTransactionState.none
        for sql in statements { state.succeeded(SQLInspector.transactionEffect(sql)) }
        return state
    }

    @Test("Statements are counted, and ending the transaction clears it")
    func counting() {
        #expect(state(after: ["BEGIN", "DELETE FROM t", "SELECT 1"]) == .open(statements: 2))
        #expect(state(after: ["BEGIN", "DELETE FROM t", "COMMIT"]) == .none)
        #expect(state(after: ["DELETE FROM t"]) == .none)
        // Only a warning to Postgres, so the count must survive it.
        #expect(state(after: ["BEGIN", "DELETE FROM t", "BEGIN"]) == .open(statements: 1))
    }

    @Test("AND CHAIN leaves a new transaction open", arguments: [
        "COMMIT AND CHAIN", "ROLLBACK AND CHAIN", "COMMIT WORK AND CHAIN",
    ])
    func chaining(sql: String) {
        #expect(state(after: ["BEGIN", "DELETE FROM t", sql]) == .open(statements: 0))
    }

    @Test("AND NO CHAIN is an ordinary ending")
    func notChaining() {
        #expect(SQLInspector.transactionEffect("COMMIT AND NO CHAIN") == .commits)
    }

    @Test("Noise words do not turn a rewind into a rollback", arguments: [
        "ROLLBACK WORK TO SAVEPOINT s", "ROLLBACK TRANSACTION TO s", "ABORT WORK TO s",
    ])
    func noiseWords(sql: String) {
        #expect(SQLInspector.transactionEffect(sql) == .none)
    }

    @Test("PREPARE TRANSACTION ends this session's transaction, PREPARE does not")
    func preparing() {
        #expect(SQLInspector.transactionEffect("PREPARE TRANSACTION 'x'") == .commits)
        #expect(SQLInspector.transactionEffect("PREPARE q AS SELECT 1") == .none)
    }

    /// A failed `COMMIT` ends the transaction; a failed `SELECT` aborts it. The
    /// console cannot tell which from here, so it has to ask.
    @Test("A failure inside a transaction has to be confirmed with the server")
    func confirmation() {
        let open = ConsoleTransactionState.open(statements: 1)
        #expect(open.needsConfirmation(after: .commits, failed: true))
        #expect(open.needsConfirmation(after: .none, failed: true))
        #expect(!open.needsConfirmation(after: .none, failed: false))
        // Success in a transaction believed dead is a savepoint recovery.
        #expect(ConsoleTransactionState.aborted.needsConfirmation(after: .none, failed: false))
        #expect(!ConsoleTransactionState.none.needsConfirmation(after: .none, failed: true))
    }

    @Test("The server's answer wins, and agreement keeps the count")
    func reconciling() {
        var state = ConsoleTransactionState.aborted
        state.reconcile(with: .none)
        #expect(state == .none)
        state = .open(statements: 3)
        state.reconcile(with: .open)
        #expect(state == .open(statements: 3))
        state.reconcile(with: .aborted)
        #expect(state == .aborted)
        state.reconcile(with: .open)
        #expect(state == .open(statements: 0))
    }

    @Test("The savepoint probe is read by SQLSTATE")
    func probe() {
        #expect(ServerTransactionStatus(savepointErrorCode: nil) == .open)
        #expect(ServerTransactionStatus(savepointErrorCode: "25P01") == ServerTransactionStatus.none)
        #expect(ServerTransactionStatus(savepointErrorCode: "25P02") == .aborted)
        #expect(ServerTransactionStatus(savepointErrorCode: "57P01") == nil)
    }

    @Test("Writes get a transaction", arguments: [
        "DELETE FROM t", "SELECT * INTO made FROM t", "CREATE TABLE t (a int)",
        "EXPLAIN ANALYZE DELETE FROM t", "EXPLAIN (ANALYZE, BUFFERS) DELETE FROM t",
        "WITH a AS (SELECT 1) SELECT * INTO made FROM a", "DROP DATABASE d",
    ])
    func needsBegin(sql: String) {
        let none = ConsoleTransactionState.none
        #expect(none.needsBegin(before: sql, mode: .manual))
        #expect(!none.needsBegin(before: sql, mode: .autocommit))
        #expect(!ConsoleTransactionState.open(statements: 0).needsBegin(before: sql, mode: .manual))
    }

    @Test("Reads, settings and the statements that cannot have one do not", arguments: [
        "SELECT 1", "(SELECT 1)", "SHOW work_mem", "SET work_mem = '8MB'",
        "EXPLAIN DELETE FROM t", "EXPLAIN (ANALYZE false) DELETE FROM t",
        "EXPLAIN ANALYZE SELECT 1", "VACUUM t", "VACUUM (ANALYZE) t",
        "CREATE INDEX CONCURRENTLY i ON t (a)", "CREATE UNIQUE INDEX CONCURRENTLY i ON t (a)",
        "REINDEX TABLE CONCURRENTLY t", "BEGIN",
    ])
    func needsNoBegin(sql: String) {
        #expect(!ConsoleTransactionState.none.needsBegin(before: sql, mode: .manual))
    }

    /// The analyzer strips a typed `EXPLAIN` and adds its own with ANALYZE, so
    /// what is harmless at a console deletes rows there.
    @Test("The analyzer judges the statement inside an EXPLAIN")
    func classifyForAnalysis() {
        #expect(!SQLInspector.classify("EXPLAIN DELETE FROM t").isMutating)
        #expect(SQLInspector.classifyForAnalysis("EXPLAIN DELETE FROM t").isMutating)
        #expect(!SQLInspector.classifyForAnalysis("EXPLAIN SELECT 1").isMutating)
    }

    @Test("Only plain queries are read through a cursor")
    func cursors() {
        #expect(SQLInspector.supportsCursor("SELECT 1"))
        #expect(SQLInspector.supportsCursor("WITH a AS (SELECT 1) SELECT * FROM a"))
        #expect(!SQLInspector.supportsCursor("SHOW work_mem"))
        #expect(!SQLInspector.supportsCursor("SELECT * INTO made FROM t"))
        #expect(!SQLInspector.supportsCursor("INSERT INTO t VALUES (1) RETURNING a"))
    }

    @Test("A keyword beside a dot is a name")
    func qualifiedKeywords() {
        let tokens = SQLTokenizer.tokenize("SELECT o.key, first.id FROM t ORDER BY o.index")
        #expect(tokens.filter(\.isNameLike).map(\.text)
            == ["o", "key", "first", "id", "t", "o", "index"])
        #expect(!SQLInspector.classify("WITH a AS (SELECT 1) SELECT a.delete FROM a").isMutating)
        // On its own it is still a keyword.
        #expect(SQLTokenizer.tokenize("PRIMARY KEY").allSatisfy { $0.kind == .keyword })
    }

    @Test("A backslash in an E string escapes the quote after it")
    func escapeStrings() {
        let tokens = SQLTokenizer.tokenize(#"SELECT E'it\'s; DELETE' FROM t"#)
        #expect(tokens.filter { $0.kind == .string }.map(\.text) == [#"E'it\'s; DELETE'"#])
        // Without the E a backslash is an ordinary character.
        #expect(SQLTokenizer.tokenize(#"SELECT 'a\' FROM t"#).contains { $0.text == "FROM" })
    }
}
