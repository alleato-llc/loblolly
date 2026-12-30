//! The `loblolly` command.

mod args;
mod batch;
mod connection;
mod plan;
mod report;
mod rules;
mod sources;
mod text;
mod tui;

use args::Args;
use clap::{CommandFactory, Parser};
use loblolly_engine::audit::{self, Comparison, QueryReport};
use loblolly_engine::sql::{Parameters, Statement};
use loblolly_engine::{parse, ForeignKey, Plan, RuleSettings, ServerStatistics, Severity};
use loblolly_postgres::{ConnectionSettings, Request};
use report::{Report, Style};
use sources::{Kind, Source};
use std::error::Error;
use std::io::{self, IsTerminal, Write};
use std::path::Path;
use std::process::ExitCode;

/// Longer lines are hard to follow, however wide the window is.
const WIDEST: usize = 100;

/// How a run ended that got to its end.
enum Outcome {
    Fine,
    /// Some of several queries could not be explained.
    SomeFailed,
    /// Something was found that `--fail-on` asked about.
    Reached,
}

fn main() -> ExitCode {
    let args = Args::parse();
    let has_source = !args.plan.is_empty()
        || args.command.is_some()
        || !args.file.is_empty()
        || args.foreign_keys;
    if !has_source && io::stdin().is_terminal() {
        usage("Give a plan to read, or a query with -c.");
    }
    match run(&args) {
        Ok(Outcome::Fine) => ExitCode::SUCCESS,
        Ok(Outcome::SomeFailed) => ExitCode::FAILURE,
        Ok(Outcome::Reached) => ExitCode::from(3),
        Err(error) => {
            complain(&error.to_string());
            ExitCode::FAILURE
        }
    }
}

/// The message can quote a server or a file, neither of which gets to send the
/// terminal escape sequences.
fn complain(message: &str) {
    let message: Vec<String> = message.lines().map(text::clean).collect();
    eprintln!("loblolly: {}", message.join("\n"));
}

/// Ends the program with status 2, as clap does for the mistakes it finds.
fn usage(message: &str) -> ! {
    Args::command()
        .error(clap::error::ErrorKind::ValueValidation, message)
        .exit()
}

fn run(args: &Args) -> Result<Outcome, Box<dyn Error>> {
    let is_terminal = io::stdout().is_terminal();
    if args.tui && !is_terminal {
        usage("--tui needs a terminal to draw on.");
    }
    let style = Style {
        width: match crossterm::terminal::size() {
            Ok((columns, _)) if is_terminal && columns > 0 => WIDEST.min(columns.into()),
            _ => WIDEST,
        },
        color: is_terminal && !args.no_color && std::env::var_os("NO_COLOR").is_none(),
    };
    // First, so that a mistake in a file is not found out after a long query.
    let mut runner = Runner {
        args,
        rules: rules::settings(args, |name| std::env::var(name).ok())?,
        parameters: parameters(args)?,
        connection: None,
    };
    if args.foreign_keys {
        let keys = loblolly_postgres::unindexed_foreign_keys(runner.connection())?;
        print(&if args.json {
            audit::foreign_keys_json(&keys)
        } else {
            style.foreign_keys(&keys)
        })?;
        return Ok(Outcome::Fine);
    }
    let baseline = match &args.baseline {
        Some(path) => Some(runner.baseline(path)?),
        None => None,
    };
    let mut sources = sources::sources(args)?;

    let is_one = sources.len() == 1 && !matches!(sources[0].kind, Kind::Report(_));
    if is_one && !args.json && baseline.is_none() {
        let (plan, nested) = runner.plan(&sources.remove(0))?;
        if args.tui {
            tui::run(&plan, !args.light)?;
            return Ok(Outcome::Fine);
        }
        let report = Report { plan: &plan, style };
        let mut text = report.text(&args.sections());
        if args.nested {
            text += "\n\n";
            text += &style.nested(&nested);
        }
        print(&text)?;
        let mut report = QueryReport::of("", &plan);
        report.nested = nested;
        return Ok(outcome(args.fail_on, &[report], None));
    }
    if args.tui {
        usage("--tui shows one plan, and there are several here.");
    }
    if !args.only.is_empty() {
        usage("--only is for the report on one plan, and there are several here.");
    }

    let mut reports = Vec::new();
    for source in sources {
        reports.push(runner.report(source)?);
    }
    audit::sort(&mut reports, args.sort.into());
    let comparison = baseline.map(|before| Comparison::new(&before, &reports));
    let mut text = match &comparison {
        _ if args.json => audit::json(&reports, comparison.as_ref()),
        Some(comparison) => style.comparison(comparison),
        None => style.batch(&reports),
    };
    if let Some(note) = runner.rules.note().filter(|_| !args.json) {
        text += "\n\n";
        text += &style.wrapped(&note, report::FAINT, 0).join("\n");
    }
    print(&text)?;
    Ok(outcome(args.fail_on, &reports, comparison.as_ref()))
}

fn outcome(
    threshold: Option<Severity>,
    reports: &[QueryReport],
    comparison: Option<&Comparison>,
) -> Outcome {
    if reports.iter().any(|report| report.error.is_some()) {
        return Outcome::SomeFailed;
    }
    let Some(threshold) = threshold else {
        return Outcome::Fine;
    };
    let is_reached = match comparison {
        // A query that was not there before has nothing but new findings.
        Some(comparison) => {
            let mut added = comparison.pairs.iter().flat_map(|pair| &pair.added);
            let is_new = |report: &&QueryReport| comparison.new.contains(&report.name);
            added.any(|finding| finding.severity >= threshold)
                || reports
                    .iter()
                    .filter(is_new)
                    .any(|it| it.reaches(threshold))
        }
        None => reports.iter().any(|report| report.reaches(threshold)),
    };
    if !is_reached {
        return Outcome::Fine;
    }
    complain(&format!(
        "There are {}findings of severity {} or worse.",
        if comparison.is_some() { "new " } else { "" },
        threshold.name()
    ));
    Outcome::Reached
}

fn parameters(args: &Args) -> Result<Parameters, String> {
    let mut parameters = match &args.params {
        Some(path) => Parameters::from_json(&sources::contents(Path::new(path))?)
            .map_err(|mistake| format!("{path}: {mistake}"))?,
        None => Parameters::default(),
    };
    for given in &args.param {
        match given.split_once('=') {
            Some((name, value)) => parameters.set(name, Some(value.into())),
            None => parameters.set(given, None),
        }
    }
    Ok(parameters)
}

fn print(text: &str) -> io::Result<()> {
    match io::stdout().write_all(format!("{text}\n").as_bytes()) {
        // Whoever was reading, `head` say, has seen enough.
        Err(error) if error.kind() == io::ErrorKind::BrokenPipe => Ok(()),
        result => result,
    }
}

/// Turns what was asked for into plans.
struct Runner<'a> {
    args: &'a Args,
    rules: RuleSettings,
    parameters: Parameters,
    /// Worked out when the first query needs it, since a saved plan needs none.
    connection: Option<ConnectionSettings>,
}

impl Runner<'_> {
    fn connection(&mut self) -> &ConnectionSettings {
        let args = self.args;
        self.connection.get_or_insert_with(|| {
            let environment = |name: &str| std::env::var(name).ok();
            let mut settings =
                connection::settings(args, environment).unwrap_or_else(|mistake| usage(&mistake));
            if settings.password.is_none() {
                match loblolly_postgres::saved_password(&settings, environment) {
                    Ok(password) => settings.password = password,
                    Err(problem) => complain(&problem),
                }
            }
            settings
        })
    }

    /// An earlier run: a report, or a plan to make one of.
    fn baseline(&self, path: &str) -> Result<Vec<QueryReport>, Box<dyn Error>> {
        let text = sources::contents(Path::new(path))?;
        if audit::is_audit(&text) {
            return Ok(audit::read(&text).map_err(|error| format!("{path}: {error}"))?);
        }
        let plan = self
            .saved(&text)
            .map_err(|error| format!("{path}: {error}"))?;
        Ok(vec![QueryReport::of(path, &plan)])
    }

    fn saved(&self, json: &str) -> Result<Plan, Box<dyn Error>> {
        let mut document = parse(json, None)?;
        document.rules = self.rules.clone();
        Ok(Plan::new(document, &ServerStatistics::NotCollected))
    }

    /// The plan of a source, with the statements that functions ran.
    fn plan(&mut self, source: &Source) -> Result<(Plan, Vec<QueryReport>), Box<dyn Error>> {
        match &source.kind {
            Kind::Plan(json) => Ok((self.saved(json)?, Vec::new())),
            Kind::Query(statement) => {
                let (plan, nested) = self.explain(&source.name, statement, true)?;
                Ok((plan, nested))
            }
            Kind::Report(_) => Err("That is a report, and not a plan.".into()),
        }
    }

    /// The error ends the whole run. What goes wrong with one query is in its report.
    fn report(&mut self, source: Source) -> Result<QueryReport, Box<dyn Error>> {
        let name = source.name;
        match source.kind {
            Kind::Report(report) => Ok(*report),
            Kind::Plan(json) => Ok(match self.saved(&json) {
                Ok(plan) => QueryReport::of(&name, &plan),
                Err(error) => QueryReport::failed(&name, None, &error.to_string()),
            }),
            Kind::Query(statement) => match self.explain(&name, &statement, false) {
                Ok((plan, nested)) => {
                    let mut report = QueryReport::of(&name, &plan);
                    report.nested = nested;
                    Ok(report)
                }
                // The next query would find the server no better.
                Err(error) if is_connection(&*error) => Err(error),
                Err(error) => {
                    let sql = statement.sql.trim();
                    Ok(QueryReport::failed(&name, Some(sql), &error.to_string()))
                }
            },
        }
    }

    /// `with_pipeline` also times the steps before planning, which takes another
    /// connection and which only the report on one query shows.
    fn explain(
        &mut self,
        name: &str,
        statement: &Statement,
        with_pipeline: bool,
    ) -> Result<(Plan, Vec<QueryReport>), Box<dyn Error>> {
        let sql = &statement.sql;
        let parameters = self.parameters.values(name, statement)?;
        let request = Request {
            parameters: &parameters,
            nested: self.args.nested,
            ..Request::new(sql, !self.args.estimate)
        };
        let settings = self.connection().clone();
        // One after the other: the second would take processor time from the query
        // being measured.
        let explained = loblolly_postgres::explain(&request, &settings)?;
        let statistics = if with_pipeline {
            loblolly_postgres::pipeline_statistics(sql, &settings)
        } else {
            ServerStatistics::NotCollected
        };
        let mut document = parse(&explained.json, Some(sql.trim()))?;
        if !document.triggers.is_empty() {
            document.unindexed_foreign_keys = foreign_keys(&settings);
        }
        document.rules = self.rules.clone();
        let nested = audit::nested(&explained.messages, &self.rules);
        Ok((Plan::new(document, &statistics), nested))
    }
}

/// Not an error when they cannot be had. The finding they would add to is still good
/// without them.
fn foreign_keys(settings: &ConnectionSettings) -> Vec<ForeignKey> {
    loblolly_postgres::unindexed_foreign_keys(settings).unwrap_or_default()
}

fn is_connection(error: &(dyn Error + 'static)) -> bool {
    use loblolly_postgres::Error::{AutoExplain, Connection, Tls};
    matches!(
        error.downcast_ref(),
        Some(Connection(_) | Tls(_) | AutoExplain)
    )
}
