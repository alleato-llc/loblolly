//! The `loblolly` command.

mod args;
mod connection;
mod plan;
mod report;
mod rules;
mod text;
mod tui;

use args::Args;
use clap::{CommandFactory, Parser};
use loblolly_engine::Plan;
use loblolly_engine::{parse, RuleSettings, ServerStatistics};
use report::Report;
use std::error::Error;
use std::io::{self, IsTerminal, Read, Write};
use std::process::ExitCode;

/// Longer lines are hard to follow, however wide the window is.
const WIDEST: usize = 100;

fn main() -> ExitCode {
    let args = Args::parse();
    let has_source = args.plan.is_some() || args.command.is_some() || args.file.is_some();
    if !has_source && io::stdin().is_terminal() {
        usage("Give a plan to read, or a query with -c.");
    }
    match run(&args) {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            // The message can quote a server or a file, neither of which gets to
            // send the terminal escape sequences.
            let message: Vec<String> = error.to_string().lines().map(text::clean).collect();
            eprintln!("loblolly: {}", message.join("\n"));
            ExitCode::FAILURE
        }
    }
}

/// Ends the program with status 2, as clap does for the mistakes it finds.
fn usage(message: &str) -> ! {
    Args::command()
        .error(clap::error::ErrorKind::ValueValidation, message)
        .exit()
}

fn run(args: &Args) -> Result<(), Box<dyn Error>> {
    let is_terminal = io::stdout().is_terminal();
    if args.tui && !is_terminal {
        usage("--tui needs a terminal to draw on.");
    }
    // First, so that a mistake in the file is not found out after a long query.
    let rules = rules::settings(args, |name| std::env::var(name).ok())?;
    let plan = load(args, rules)?;
    if args.tui {
        return Ok(tui::run(&plan, !args.light)?);
    }
    let report = Report {
        plan: &plan,
        width: match crossterm::terminal::size() {
            Ok((columns, _)) if is_terminal && columns > 0 => WIDEST.min(columns.into()),
            _ => WIDEST,
        },
        color: is_terminal && !args.no_color && std::env::var_os("NO_COLOR").is_none(),
    };
    let text = report.text(&args.sections()) + "\n";
    match io::stdout().write_all(text.as_bytes()) {
        // Whoever was reading, `head` say, has seen enough.
        Err(error) if error.kind() == io::ErrorKind::BrokenPipe => Ok(()),
        result => Ok(result?),
    }
}

fn load(args: &Args, rules: RuleSettings) -> Result<Plan, Box<dyn Error>> {
    let sql = match (&args.command, &args.file) {
        (Some(sql), _) => sql.clone(),
        (_, Some(path)) => contents(path)?,
        _ => {
            let json = contents(args.plan.as_deref().unwrap_or("-"))?;
            let mut document = parse(&json, None)?;
            document.rules = rules;
            return Ok(Plan::new(document, &ServerStatistics::NotCollected));
        }
    };
    let settings = connection::settings(args, |name| std::env::var(name).ok())
        .unwrap_or_else(|mistake| usage(&mistake));
    // One after the other: the second would take processor time from the query
    // being measured.
    let json = loblolly_postgres::explain(&sql, !args.estimate, &settings)?;
    let statistics = loblolly_postgres::pipeline_statistics(&sql, &settings);
    let mut document = parse(&json, Some(sql.trim()))?;
    document.rules = rules;
    Ok(Plan::new(document, &statistics))
}

/// A file, or standard input for `-`.
fn contents(path: &str) -> Result<String, String> {
    let mut bytes = Vec::new();
    let read = match path {
        "-" => io::stdin().read_to_end(&mut bytes).map(|_| ()),
        _ => std::fs::read(path).map(|read| bytes = read),
    };
    read.map_err(|error| format!("{path} could not be read: {error}"))?;
    Ok(String::from_utf8_lossy(&bytes).into_owned())
}
