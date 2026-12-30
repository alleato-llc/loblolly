//! Statements in files, their parameters, and reports on many of them.

mod common;
use common::{finding, fixture, node, plan, rule_plan};
use loblolly_engine::audit::{self, Comparison, Order, QueryReport};
use loblolly_engine::sql::statements::parameter_count;
use loblolly_engine::sql::{statements, Parameters};
use loblolly_engine::{diagnose, ExplainDocument, ForeignKey, RuleId, RuleSettings, Severity};

fn report(name: &str, document: &ExplainDocument) -> QueryReport {
    QueryReport::new(name, document, &diagnose(document))
}

#[test]
fn statements_are_split_outside_of_strings_and_comments() {
    let sql = "-- one; two\nSELECT ';' AS a, $$;$$;\n;; /* ; */ SELECT 2 -- end";
    let found: Vec<String> = statements(sql).into_iter().map(|it| it.sql).collect();
    assert_eq!(found, ["SELECT ';' AS a, $$;$$", "SELECT 2"]);
    // One alone keeps its comments, so that positions in it stay right.
    assert_eq!(statements("-- hi\nSELECT 1;")[0].sql, "-- hi\nSELECT 1;");
    assert!(statements(" -- nothing\n;").is_empty());
}

#[test]
fn sqlc_names_and_parameters() {
    let sql = "-- name: Get :one\n-- what it does\nSELECT sqlc.embed(n), $1 FROM n \
               WHERE a = @status AND b <@ @tags AND c = sqlc.narg('a_b') AND d=@status \
               AND e @> '{}' AND f = '@no';\n/* name: Other :exec */ DELETE FROM n";
    let found = statements(sql);
    assert_eq!(found[0].name.as_deref(), Some("Get"));
    assert_eq!(
        found[0].sql,
        "SELECT n.*, $1 FROM n WHERE a = $2 AND b <@ $3 AND c = $4 AND d=$2 \
         AND e @> '{}' AND f = '@no'"
    );
    let names = [(2, "status"), (3, "tags"), (4, "a_b")].map(|(n, name)| (n, name.to_string()));
    assert_eq!(found[0].parameters, names);
    assert_eq!(found[1].name.as_deref(), Some("Other"));
    // Without a name it is not a file for sqlc, and @ is an operator.
    assert_eq!(statements("SELECT @x")[0].sql, "SELECT @x");
}

#[test]
fn parameters_are_counted_where_they_are_ones() {
    assert_eq!(
        parameter_count("SELECT $2::int, $10, '$99', $a$ $98 $a$ -- $97"),
        10
    );
    assert_eq!(parameter_count("SELECT 1"), 0);
}

#[test]
fn values_for_parameters() {
    let file = r#"{ "tenant": 7, "status": "all", "Get": { "status": "open", "2": null },
                    "ids": [1, "a\"b", null, [true]] }"#;
    let mut parameters = Parameters::from_json(file).unwrap();
    let values = |parameters: &Parameters, query: &str, sql: &str| {
        let sql = format!("-- name: {query} :one\n{sql}");
        parameters.values(query, &statements(&sql)[0])
    };
    let some = |text: &str| Some(text.to_string());
    let sql = "SELECT @status, @tenant, @ids";
    assert_eq!(
        values(&parameters, "Get", sql),
        // $2 is named here, and its number still counts.
        Ok(vec![
            some("open"),
            None,
            some(r#"{"1","a\"b",NULL,{"true"}}"#)
        ])
    );
    assert_eq!(
        values(&parameters, "Other", "SELECT @status"),
        Ok(vec![some("all")])
    );
    let missing = values(&parameters, "Other", "SELECT $1, @nope").unwrap_err();
    assert!(missing.starts_with("There is no value for $1, nope. Give one with --param 1=VALUE"));
    parameters.set("1", some("x"));
    parameters.set("nope", None);
    assert_eq!(
        values(&parameters, "Other", "SELECT $1, @nope"),
        Ok(vec![some("x"), None])
    );

    for mistake in ["", "[]", r#"{"a": {"b": {}}}"#, r#"{"a": [{}]}"#] {
        assert!(Parameters::from_json(mistake).is_err(), "{mistake}");
    }
}

/// What a scan with this filter gets suggested.
fn suggestion(fields: &str) -> Option<String> {
    let removed = r#""Actual Rows": 1, "Rows Removed by Filter": 50000"#;
    let document = plan(&node("Seq Scan", &format!("{removed}, {fields}")), "");
    finding(&document, RuleId::SequentialScan)
        .unwrap()
        .suggested_index
}

#[test]
fn an_index_is_suggested_for_what_one_can_serve() {
    let index = |filter: &str| suggestion(&format!(r#""Filter": {}"#, serde_json::json!(filter)));
    let on_t = |columns: &str| Some(format!("CREATE INDEX ON t ({columns});"));
    assert_eq!(index("(t.id = 5)"), on_t("id"));
    assert_eq!(index("((id)::text = 'x AND y'::text)"), on_t("id"));
    // Equalities first, and one range after them.
    assert_eq!(
        index("((t.a > 1) AND (t.b < now()) AND (t.c = ANY ('{1,2}'::int[])) AND (t.a <= 9))"),
        on_t("c, a")
    );
    assert_eq!(index(r#"(t."Odd ""name" = $1)"#), on_t(r#""Odd ""name""#));
    assert_eq!(index("(t.id = other.id)"), on_t("id"));
    assert_eq!(index("(id = CURRENT_USER)"), on_t("id"));
    for filter in [
        "((t.a = 1) OR (t.b = 2))",
        "(lower(t.a) = 'x'::text)",
        "((t.a)::date = '2025-01-01'::date)",
        "(t.a <> 1)",
        "(t.a = t.b)",
        "(a = b)",
        "(t.a = (t.b + 1))",
        "t.is_open",
        "(t.ctid = '(0,1)'::tid)",
        "(",
        "",
    ] {
        assert_eq!(index(filter), None, "{filter}");
    }
    // Names are quoted only where they have to be.
    let fields = r#""Filter": "(t.id = 5)", "Relation Name": "Order", "Schema": "user""#;
    assert_eq!(
        suggestion(fields).as_deref(),
        Some(r#"CREATE INDEX ON "user"."Order" (id);"#)
            .map(|it| it.replace("\"user\"", "user"))
            .as_deref()
    );
}

#[test]
fn the_index_suggested_for_a_real_plan_is_the_one_that_fixed_it() {
    let index = |rule: RuleId| {
        let found = finding(&rule_plan(rule.name(), "fires"), rule).unwrap();
        found.suggested_index.unwrap()
    };
    // See scripts/capture_rules.py for the ones it made.
    assert_eq!(index(RuleId::GrowingScan), "CREATE INDEX ON tenant (id);");
    assert_eq!(index(RuleId::SequentialScan), "CREATE INDEX ON item (id);");
    assert_eq!(
        index(RuleId::FilterDiscard),
        "CREATE INDEX ON item (scattered, grp);"
    );
}

#[test]
fn a_partition_gets_no_index_of_its_own() {
    let found = diagnose(&fixture("rule-partition-discard"));
    assert!(found.iter().any(|it| it.rule == RuleId::SequentialScan));
    assert!(found.iter().all(|it| it.suggested_index.is_none()));
}

#[test]
fn the_foreign_key_behind_a_slow_trigger_is_named() {
    let mut document = rule_plan("triggerOverhead", "fires");
    let advice = |document: &ExplainDocument| finding(document, RuleId::TriggerOverhead).unwrap();
    assert_eq!(advice(&document).suggested_index, None);
    document.unindexed_foreign_keys = ForeignKey::list(
        r#"[{"name": "other", "table": "public.a", "columns": ["b"], "references": "c", "rows": -1},
            {"name": "child_parent_id_fkey", "table": "public.child", "columns": ["parent_id"],
             "references": "public.parent", "rows": 20000}]"#,
    );
    assert_eq!(
        document.unindexed_foreign_keys[0].name,
        "child_parent_id_fkey"
    );
    assert_eq!(document.unindexed_foreign_keys[1].rows, None);
    let found = advice(&document);
    assert_eq!(
        found.suggested_index.as_deref(),
        Some("CREATE INDEX ON child (parent_id);")
    );
    assert!(found
        .recommendation
        .unwrap()
        .contains("child_parent_id_fkey has no index"));
}

#[test]
fn a_small_table_is_judged_by_what_it_throws_away() {
    let severity = |returned: u32, removed: u32, loops: u32| {
        let fields = format!(
            r#""Actual Rows": {returned}, "Rows Removed by Filter": {removed}, "Actual Loops": {loops}"#
        );
        finding(&plan(&node("Seq Scan", &fields), ""), RuleId::GrowingScan).map(|it| it.severity)
    };
    assert_eq!(severity(1, 7_999, 1), Some(Severity::Low));
    assert_eq!(severity(10, 990, 1), Some(Severity::Low));
    assert_eq!(severity(11, 989, 1), None);
    assert_eq!(severity(1, 998, 1), None);
    // Five rows a thousand times are still five rows.
    assert_eq!(severity(0, 5, 1_000), None);
    // The rule for large scans has this one, and it is not said twice.
    assert_eq!(severity(1, 9_999, 1), None);
}

#[test]
fn an_estimate_is_not_called_wrong_for_what_it_could_not_know() {
    let is_wrong = |document: &ExplainDocument| finding(document, RuleId::RowMisestimate).is_some();
    let over = r#""Plan Rows": 5000, "Actual Rows": 0"#;
    // Nothing found, by a query and by a write.
    assert!(!is_wrong(&plan(&node("Seq Scan", over), "")));
    let write = |child: &str| {
        node(
            "ModifyTable",
            &format!(r#""Actual Rows": 0, "Plans": [{child}]"#),
        )
    };
    assert!(!is_wrong(&plan(&write(&node("Seq Scan", over)), "")));
    // Rows came out in the end, so this branch was expected to have some.
    let join = format!(
        r#""Plans": [{}, {}]"#,
        node("Seq Scan", ""),
        node("Hash", over)
    );
    assert!(is_wrong(&plan(&node("Hash Join", &join), "")));

    // One row is all that is read of these.
    let one = r#""Plan Rows": 5000, "Actual Rows": 1"#;
    let inner = node(
        "Index Scan",
        &format!(r#"{one}, "Parent Relationship": "Inner""#),
    );
    let nested = |fields: &str| {
        let plans = format!(r#"{fields}, "Plans": [{}, {inner}]"#, node("Seq Scan", ""));
        plan(&node("Nested Loop", &plans), "")
    };
    assert!(!is_wrong(&nested(r#""Join Type": "Semi""#)));
    assert!(!is_wrong(&nested(
        r#""Join Type": "Inner", "Inner Unique": true"#
    )));
    assert!(is_wrong(&nested(
        r#""Join Type": "Inner", "Inner Unique": false"#
    )));
    let init = |width: u32| {
        let fields = format!(r#"{one}, "Plan Width": {width}, "Parent Relationship": "InitPlan""#);
        plan(
            &node(
                "Result",
                &format!(r#""Plans": [{}]"#, node("Seq Scan", &fields)),
            ),
            "",
        )
    };
    assert!(!is_wrong(&init(0)), "EXISTS");
    assert!(is_wrong(&init(4)), "a scalar subquery");
}

#[test]
fn a_function_is_not_told_to_analyze() {
    let advice = |fields: &str| {
        let own = r#""Plan Rows": 1000, "Actual Rows": 3, "Relation Name": null"#;
        let scan = node("Function Scan", &format!("{own}, {fields}"));
        finding(&plan(&scan, ""), RuleId::RowMisestimate)
            .unwrap()
            .recommendation
            .unwrap()
    };
    let own = advice(r#""Function Name": "f", "Schema": "app""#);
    assert!(own.ends_with("ALTER FUNCTION app.f ROWS 3;"), "{own}");
    let builtin = advice(r#""Function Name": "unnest", "Schema": "pg_catalog""#);
    assert!(builtin.ends_with("ANALYZE cannot help."), "{builtin}");
}

#[test]
fn planning_is_not_compared_with_next_to_nothing() {
    let fires = |execution: &str| {
        let times = format!(r#""Planning Time": 20, "Execution Time": {execution}"#);
        finding(
            &plan(&node("Result", ""), &times),
            RuleId::PlanningDominates,
        )
        .is_some()
    };
    assert!(fires("1"));
    assert!(!fires("0.99"));
}

#[test]
fn a_report_reads_back_as_it_was_written() {
    let reports = [
        report("one", &rule_plan("sequentialScan", "fires")),
        report("two", &rule_plan("triggerOverhead", "fires")),
        QueryReport::failed("three", Some("SELECT \"\u{1b}\\"), "no\n\"such\" table"),
    ];
    let json = audit::json(&reports, None);
    assert!(audit::is_audit(&json));
    assert!(!json.contains('\u{1b}'));
    let read = audit::read(&json).unwrap();
    // Figures are rounded once, and then stay as they are.
    assert_eq!(audit::json(&read, None), json);
    assert_eq!(read[2], reports[2]);

    assert!(audit::read("[]").is_err());
    assert!(audit::read(r#"{"loblolly": 2, "queries": []}"#).is_err());
}

#[test]
fn the_worst_comes_first() {
    let some = |name: &str, pages: f64, time: f64, state: &str| QueryReport {
        pages: Some(pages),
        execution_ms: Some(time),
        ..report(name, &rule_plan("sequentialScan", state))
    };
    let mut reports = vec![
        QueryReport::failed("failed", None, "no"),
        some("slow", 1.0, 900.0, "quiet"),
        some("large", 9_000.0, 1.0, "quiet"),
        some("bad", 5.0, 5.0, "fires"),
    ];
    let mut names = |order| {
        audit::sort(&mut reports, order);
        reports
            .iter()
            .map(|it| it.name.clone())
            .collect::<Vec<_>>()
            .join(" ")
    };
    assert_eq!(names(Order::Severity), "bad large slow failed");
    assert_eq!(names(Order::Pages), "large bad slow failed");
    assert_eq!(names(Order::Time), "slow bad large failed");
}

#[test]
fn a_comparison_goes_by_rule_and_table() {
    let before = [
        report("a", &rule_plan("sequentialScan", "fires")),
        report("b", &rule_plan("sequentialScan", "fires")),
        report("gone", &rule_plan("hotspot", "fires")),
    ];
    let after = [
        report("a", &rule_plan("sequentialScan", "quiet")),
        report("b", &rule_plan("sequentialScan", "fires")),
        report("new", &rule_plan("hotspot", "fires")),
    ];
    let comparison = Comparison::new(&before, &after);
    let pair = |name: &str| {
        comparison
            .pairs
            .iter()
            .find(|it| it.after.name == name)
            .unwrap()
    };
    assert_eq!(pair("a").fixed.len(), 1);
    assert!(pair("a").added.is_empty());
    assert!(pair("b").fixed.is_empty() && pair("b").added.is_empty());
    assert_eq!(
        (&comparison.gone[..], &comparison.new[..]),
        (&["gone".to_string()][..], &["new".to_string()][..])
    );

    // One of each needs no name, and what is new comes out.
    let back = Comparison::new(&after[..1], &before[1..2]);
    assert_eq!(back.pairs[0].added[0].rule, "sequentialScan");
    // A query that failed has not had anything fixed.
    let failed = [QueryReport::failed("a", None, "no")];
    assert!(Comparison::new(&before[..1], &failed).pairs[0]
        .fixed
        .is_empty());
}

#[test]
fn statements_inside_functions_are_added_up() {
    let message = |query: &str, time: u32| {
        let scan = node(
            "Seq Scan",
            &format!(
                r#""Actual Total Time": {time}, "Actual Rows": 1, "Rows Removed by Filter": 50000,
                        "Shared Hit Blocks": 10"#
            ),
        );
        format!("duration: {time}.0 ms  plan:\n{{\"Query Text\": \"{query}\", \"Plan\": {scan}}}")
    };
    let messages = [
        message("SELECT  1\\n FROM t", 5),
        message("SELECT 2", 7),
        message("SELECT  1\\n FROM t", 6),
        message("EXPLAIN (ANALYZE) SELECT f()", 50),
        "duration: nothing".into(),
        "some notice {".into(),
    ];
    let found = audit::nested(&messages, &RuleSettings::default());
    assert_eq!(found.len(), 2);
    assert_eq!(found[0].name, "SELECT 1 FROM t");
    assert_eq!(
        (found[0].calls, found[0].execution_ms, found[0].pages),
        (2.0, Some(11.0), Some(20.0))
    );
    // What is wrong in there counts for the query that called it.
    let mut outer = report("outer", &rule_plan("sequentialScan", "quiet"));
    assert!(!outer.reaches(Severity::Moderate));
    outer.nested = found;
    assert!(outer.reaches(Severity::Moderate));
}
