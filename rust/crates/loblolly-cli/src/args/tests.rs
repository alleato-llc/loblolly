use super::*;
use clap::CommandFactory;

fn parse(arguments: &[&str]) -> Result<Args, clap::Error> {
    Args::try_parse_from([&["loblolly"], arguments].concat())
}

#[test]
fn the_definition_is_consistent() {
    Args::command().debug_assert();
}

#[test]
fn plans_and_queries() {
    assert_eq!(
        parse(&["plan.json", "b.json"]).unwrap().plan,
        ["plan.json", "b.json"]
    );
    assert_eq!(parse(&["-"]).unwrap().plan, ["-"]);
    assert_eq!(
        parse(&["--file=q.sql", "-f", "r.sql"]).unwrap().file,
        ["q.sql", "r.sql"]
    );
    assert_eq!(parse(&["-f", "-"]).unwrap().file, ["-"]);
    let query = "-- hi\nSELECT 1";
    assert_eq!(
        parse(&["-c", query]).unwrap().command.as_deref(),
        Some(query)
    );
}

#[test]
fn options() {
    let args = parse(&[
        "--estimate",
        "--timeout",
        "5",
        "--only",
        "stages,plan",
        "x.json",
    ])
    .unwrap();
    assert!(args.estimate);
    assert!(!args.tui);
    assert!(parse(&["-i", "x.json"]).unwrap().tui);
    assert_eq!(args.timeout, 5);
    assert_eq!(args.sections(), [Section::Stages, Section::Plan]);
    assert_eq!(parse(&["x.json"]).unwrap().sections().len(), 5);
    // As in psql, not help.
    assert_eq!(parse(&["-h", "db"]).unwrap().host.as_deref(), Some("db"));
}

#[test]
fn mistakes() {
    for arguments in [
        &["--nope"][..],
        &["-c"],
        &["--fail-on", "awful", "a.json"],
        &["--json", "--tui", "a.json"],
        &["--nested", "--estimate", "-c", "SELECT 1"],
        &["--foreign-keys", "a.json"],
        &["a.json", "-c", "SELECT 1"],
        &["-f", "q.sql", "-c", "SELECT 1"],
        &["--only", "plan,everything"],
        &["--timeout", "0"],
    ] {
        assert!(parse(arguments).is_err(), "{arguments:?}");
    }
}
