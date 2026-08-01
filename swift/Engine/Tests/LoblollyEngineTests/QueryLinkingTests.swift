import Foundation
import Testing
@testable import LoblollyEngine

@Suite("SQL tokenizer")
struct SQLTokenizerTests {

    @Test("Separates keywords from identifiers")
    func classifiesWords() {
        let tokens = SQLTokenizer.tokenize("SELECT count(*) FROM shop.orders o")
        #expect(tokens.first?.kind == .keyword)

        let names = tokens.filter(\.isNameLike).map(\.text)
        #expect(names == ["count", "shop", "orders", "o"])
    }

    @Test("Handles quoted identifiers, stripping the quotes")
    func quotedIdentifiers() {
        let tokens = SQLTokenizer.tokenize("SELECT \"Order Id\", \"a\"\"b\" FROM t")
        let quoted = tokens.filter { $0.kind == .quotedIdentifier }.map(\.text)
        #expect(quoted == ["Order Id", "a\"b"])
    }

    @Test("Does not mistake string or comment contents for identifiers")
    func stringsAndComments() {
        let sql = """
            SELECT 'orders' -- orders
            /* orders */, x FROM t
            """
        let names = SQLTokenizer.tokenize(sql).filter(\.isNameLike).map(\.text)
        #expect(names == ["x", "t"])
        #expect(!names.contains("orders"))
    }

    @Test("Handles dollar-quoted bodies")
    func dollarQuotes() {
        let tokens = SQLTokenizer.tokenize("SELECT $tag$ FROM secret $tag$, real")
        #expect(tokens.contains { $0.kind == .string && $0.text.contains("secret") })
        let names = tokens.filter(\.isNameLike).map(\.text)
        #expect(names == ["real"])
    }

    @Test("Ranges are valid NSRanges into the original string")
    func rangesAreValid() {
        let sql = "SELECT ünïcödé, x FROM t WHERE a = 'é'"
        let length = (sql as NSString).length
        for token in SQLTokenizer.tokenize(sql) {
            #expect(token.range.location >= 0)
            #expect(NSMaxRange(token.range) <= length)
        }
        // A non-ASCII identifier must still be extracted correctly.
        let names = SQLTokenizer.tokenize(sql).filter(\.isNameLike).map(\.text)
        #expect(names.contains("ünïcödé"))
    }

    @Test("Numbers and operators do not swallow following tokens")
    func numbersAndOperators() {
        let names = SQLTokenizer.tokenize("SELECT 1.5e-3 + a FROM t")
            .filter(\.isNameLike).map(\.text)
        #expect(names == ["a", "t"])
    }
}

@Suite("Statement classification")
struct StatementClassificationTests {

    @Test("Reads plain SELECTs as read-only")
    func readOnly() {
        #expect(SQLInspector.classify("SELECT 1").isMutating == false)
        #expect(SQLInspector.classify("  -- note\n SELECT * FROM t").isMutating == false)
        #expect(SQLInspector.classify("WITH a AS (SELECT 1) SELECT * FROM a").isMutating == false)
    }

    @Test("Catches writes, including inside a CTE")
    func mutating() {
        #expect(SQLInspector.classify("UPDATE t SET a = 1").isMutating)
        #expect(SQLInspector.classify("DELETE FROM t").isMutating)
        #expect(SQLInspector.classify("CREATE INDEX i ON t (a)").isMutating)
        // The dangerous case: it starts with WITH but writes.
        #expect(SQLInspector.classify(
            "WITH gone AS (DELETE FROM t RETURNING *) SELECT * FROM gone").isMutating)
    }

    @Test("Recognises the statements that open and close a transaction",
          arguments: [
            ("BEGIN", TransactionEffect.begins),
            ("begin transaction", .begins),
            ("START TRANSACTION", .begins),
            ("COMMIT", .commits),
            ("END", .commits),
            ("ROLLBACK", .rollsBack),
            ("ABORT", .rollsBack),
            ("SELECT 1", .none),
            ("UPDATE t SET a = 1", .none),
            ("", .none),
          ])
    func transactionEffects(sql: String, expected: TransactionEffect) {
        #expect(SQLInspector.transactionEffect(sql) == expected)
    }

    /// Three statements that read like the end of a transaction and are not.
    /// Treating them as one would leave the console offering Commit for a
    /// transaction that is no longer open, or hiding it for one that is.
    @Test("The lookalikes do not end the transaction", arguments: [
        "ROLLBACK TO SAVEPOINT before_the_mess",
        "ROLLBACK TO before_the_mess",
        "COMMIT PREPARED 'someone-elses'",
        "ROLLBACK PREPARED 'someone-elses'",
    ])
    func transactionLookalikes(sql: String) {
        #expect(SQLInspector.transactionEffect(sql) == .none)
    }

    @Test("A leading comment does not hide the effect")
    func transactionEffectPastComments() {
        #expect(SQLInspector.transactionEffect("-- here we go\nCOMMIT") == .commits)
    }

    @Test("Strips an existing EXPLAIN prefix in both spellings")
    func stripsExplain() {
        #expect(SQLInspector.strippingExplain("EXPLAIN SELECT 1") == "SELECT 1")
        #expect(SQLInspector.strippingExplain("EXPLAIN ANALYZE SELECT 1") == "SELECT 1")
        #expect(SQLInspector.strippingExplain(
            "EXPLAIN (ANALYZE, FORMAT JSON) SELECT 1") == "SELECT 1")
        // Leaves an ordinary statement alone.
        #expect(SQLInspector.strippingExplain("SELECT 1") == "SELECT 1")
    }
}

@Suite("Query linking")
struct QueryLinkingTests {

    /// The query the misestimate fixture was captured from.
    static let misestimateSQL = """
        SELECT o.order_id, o.placed_at, r.rating, r.title FROM shop.orders o
        JOIN shop.reviews r ON r.customer_id = o.customer_id WHERE o.status = 'refunded';
        """

    @Test("Links scan nodes to their alias in the query text")
    func linksScansToAliases() throws {
        let document = try Fixtures.document("sample-plan-misestimate")
        let index = QueryLinkIndex.build(document: document, query: Self.misestimateSQL)

        #expect(!index.isEmpty)

        // Every relation scan in the plan should find its alias in the SQL.
        let scans = document.allNodes.filter { $0.kind.isScan && $0.relationName != nil }
        #expect(!scans.isEmpty)
        for scan in scans {
            #expect(!index.ranges(for: scan.id, in: Self.misestimateSQL).isEmpty,
                    "\(scan.nodeType) on \(scan.relationName ?? "?") was not linked")
        }
    }

    @Test("Clicking an alias in the text finds the node that read it")
    func reverseLookup() throws {
        let document = try Fixtures.document("sample-plan-misestimate")
        let index = QueryLinkIndex.build(document: document, query: Self.misestimateSQL)

        // Locate the standalone alias `r` in "shop.reviews r".
        let nsString = Self.misestimateSQL as NSString
        let aliasRange = nsString.range(of: "shop.reviews r")
        #expect(aliasRange.location != NSNotFound)
        let offsetOfAlias = NSMaxRange(aliasRange) - 1

        let hits = index.nodes(at: offsetOfAlias, in: Self.misestimateSQL)
        #expect(!hits.isEmpty)

        // Whatever it resolves to must be a node that reads `reviews`.
        let resolved = hits.compactMap { document.root.node(withID: $0) }
        #expect(resolved.contains { $0.relationName == "reviews" || $0.alias == "r" })
    }

    @Test("Offsets outside any linked token resolve to nothing")
    func missesAreEmpty() throws {
        let document = try Fixtures.document("sample-plan-misestimate")
        let index = QueryLinkIndex.build(document: document, query: Self.misestimateSQL)
        #expect(index.nodes(at: 0, in: Self.misestimateSQL).isEmpty)          // "SELECT"
        #expect(index.nodes(at: 100_000, in: Self.misestimateSQL).isEmpty)    // past the end
    }

    /// Every range in the index is a character offset. Ask for them against a
    /// query that has since been edited and they address text that has moved --
    /// which is how loading a second sample while a plan was on screen ended up
    /// highlighting `c.cust`, a bare `AS`, and a couple of empty spans. The
    /// index refuses instead.
    @Test("An index answers only for the text it was built from")
    func staleQueryYieldsNothing() throws {
        let document = try Fixtures.document("sample-plan-misestimate")
        let index = QueryLinkIndex.build(document: document, query: Self.misestimateSQL)

        let linked = try #require(index.linkedNodeIDs.first)
        #expect(!index.ranges(for: linked, in: Self.misestimateSQL).isEmpty)
        #expect(index.matches(Self.misestimateSQL))

        // A different statement entirely: what loading another sample does.
        #expect(!index.matches(Self.limitSQL))
        #expect(index.ranges(for: linked, in: Self.limitSQL).isEmpty)
        #expect(index.nodes(at: 30, in: Self.limitSQL).isEmpty)

        // And a single edited character, which is the subtler case: the text
        // still looks right, so nothing else would notice.
        let edited = Self.misestimateSQL + " "
        #expect(!index.matches(edited))
        #expect(index.ranges(for: linked, in: edited).isEmpty)
    }

    @Test("Distinguishes two aliases of the same table in a self-join")
    func selfJoinAliases() throws {
        // A hand-built plan is the clearest way to exercise this: the same
        // relation twice, under different aliases.
        let json = """
            [{"Plan": {
              "Node Type": "Hash Join", "Startup Cost": 0, "Total Cost": 10,
              "Plan Rows": 1, "Plan Width": 4,
              "Plans": [
                {"Node Type": "Seq Scan", "Relation Name": "orders", "Alias": "a",
                 "Startup Cost": 0, "Total Cost": 5, "Plan Rows": 1, "Plan Width": 4},
                {"Node Type": "Seq Scan", "Relation Name": "orders", "Alias": "b",
                 "Startup Cost": 0, "Total Cost": 5, "Plan Rows": 1, "Plan Width": 4}
              ]}}]
            """
        let document = try ExplainParser.parse(json: json)
        let sql = "SELECT * FROM orders a JOIN orders b ON b.id = a.parent_id"
        let index = QueryLinkIndex.build(document: document, query: sql)

        let scanA = try #require(document.allNodes.first { $0.alias == "a" })
        let scanB = try #require(document.allNodes.first { $0.alias == "b" })

        // Compare only the relation role: both scans legitimately reference
        // the same columns, so their condition/output ranges do overlap.
        let rangesA = index.ranges(for: scanA.id, in: sql).filter { $0.role == .relation }
        let rangesB = index.ranges(for: scanB.id, in: sql).filter { $0.role == .relation }
        #expect(!rangesA.isEmpty)
        #expect(!rangesB.isEmpty)
        // The two scans must not claim the same table text.
        #expect(Set(rangesA.map(\.range.location))
            .isDisjoint(with: Set(rangesB.map(\.range.location))))
    }

    /// The query the limit fixture was captured from.
    static let limitSQL = """
        SELECT p.name, sum(oi.quantity) AS units,
               sum(oi.quantity * oi.unit_price_cents) / 100.0 AS revenue
        FROM shop.order_items oi
        JOIN shop.products p ON p.product_id = oi.product_id
        JOIN shop.orders   o ON o.order_id   = oi.order_id
        WHERE o.status = 'delivered' AND o.placed_at >= timestamptz '2025-06-01'
        GROUP BY p.name ORDER BY revenue DESC LIMIT 20;
        """

    @Test("A join node highlights the columns in its join condition")
    func linksJoinConditions() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let index = QueryLinkIndex.build(document: document, query: Self.limitSQL)
        let text = Self.limitSQL as NSString

        // Hash Cond: (oi.order_id = o.order_id)
        let join = try #require(document.allNodes.first {
            $0.conditions.contains { $0.value.contains("oi.order_id") }
        })
        let conditions = index.ranges(for: join.id, in: Self.limitSQL).filter { $0.role == .condition }
        #expect(!conditions.isEmpty)

        let highlighted = Set(conditions.map { text.substring(with: $0.range) })
        #expect(highlighted.contains("oi.order_id"))
        #expect(highlighted.contains("o.order_id"))
    }

    @Test("A filtered scan highlights its predicate columns and literals")
    func linksFilterPredicates() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let index = QueryLinkIndex.build(document: document, query: Self.limitSQL)
        let text = Self.limitSQL as NSString

        let scan = try #require(document.allNodes.first {
            $0.raw["Filter"]?.stringValue?.contains("o.status") == true
        })
        let highlighted = Set(
            index.ranges(for: scan.id, in: Self.limitSQL)
                .filter { $0.role == .condition }
                .map { text.substring(with: $0.range) })

        #expect(highlighted.contains("o.status"))
        #expect(highlighted.contains("o.placed_at"))
        // Literals survive the round trip when Postgres does not rewrite them.
        #expect(highlighted.contains("'delivered'"))
    }

    /// Postgres normalises some literals, so they cannot be found in the user's
    /// text. Not matching is the correct outcome -- guessing would highlight
    /// the wrong thing.
    @Test("A literal Postgres rewrote is simply not matched")
    func rewrittenLiteralsAreSkipped() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let scan = try #require(document.allNodes.first {
            $0.raw["Filter"]?.stringValue?.contains("placed_at") == true
        })
        let filter = try #require(scan.raw["Filter"]?.stringValue)
        // The plan carries a full timestamp; the query says only the date.
        #expect(filter.contains("2025-06-01 00:00:00"))
        #expect(!Self.limitSQL.contains("2025-06-01 00:00:00"))

        let index = QueryLinkIndex.build(document: document, query: Self.limitSQL)
        let text = Self.limitSQL as NSString
        let highlighted = index.ranges(for: scan.id, in: Self.limitSQL).map { text.substring(with: $0.range) }
        // Nothing bogus got highlighted in its place.
        #expect(!highlighted.contains { $0.contains("00:00:00") })
    }

    @Test("Output columns link at the weakest strength")
    func linksOutputColumns() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let index = QueryLinkIndex.build(document: document, query: Self.limitSQL)
        let text = Self.limitSQL as NSString

        // Seq Scan on products, Output: ['p.name', 'p.product_id']
        let scan = try #require(document.allNodes.first {
            $0.kind == .seqScan && $0.relationName == "products"
        })
        let outputs = index.ranges(for: scan.id, in: Self.limitSQL).filter { $0.role == .output }
        #expect(!outputs.isEmpty)
        #expect(Set(outputs.map { text.substring(with: $0.range) }).contains("p.name"))
    }

    @Test("A stronger role wins when two roles claim the same text")
    func rolesDoNotDuplicate() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let index = QueryLinkIndex.build(document: document, query: Self.limitSQL)

        for node in document.allNodes {
            let ranges = index.ranges(for: node.id, in: Self.limitSQL)
            // One entry per starting location, or the editor would paint the
            // same span twice at different strengths.
            let locations = ranges.map(\.range.location)
            #expect(Set(locations).count == locations.count,
                    "\(node.title) claims a location more than once")
            // Sorted, so styling is applied deterministically.
            #expect(locations == locations.sorted())
        }
    }

    @Test("Highlight ranges stay within the query text")
    func rangesAreInBounds() throws {
        let document = try Fixtures.document("sample-plan-limit")
        let index = QueryLinkIndex.build(document: document, query: Self.limitSQL)
        let length = (Self.limitSQL as NSString).length

        for node in document.allNodes {
            for link in index.ranges(for: node.id, in: Self.limitSQL) {
                #expect(link.range.location >= 0)
                #expect(NSMaxRange(link.range) <= length)
                #expect(link.range.length > 0)
            }
        }
    }

    @Test("An empty or unrelated query links nothing rather than crashing")
    func degradesGracefully() throws {
        let document = try Fixtures.document("sample-plan-spill")
        #expect(QueryLinkIndex.build(document: document, query: "").isEmpty)
        #expect(QueryLinkIndex.build(document: document, query: "SELECT 1").isEmpty)
    }
}
