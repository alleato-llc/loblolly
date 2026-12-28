//! The `loblolly` command.

mod args;
mod connection;
mod report;
mod text;

use args::Args;
use clap::{CommandFactory, Parser};
use loblolly_engine::{parse, ServerStatistics};
use report::{Plan, Report};
use std::error::Error;
use std::io::{self, IsTerminal, Read, Write};
use std::process::{Command, ExitCode, Stdio};

/// Also the width of the report when there is no terminal to ask.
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
    let plan = load(args)?;
    let is_terminal = io::stdout().is_terminal();
    let report = Report {
        plan: &plan,
        width: if is_terminal {
            terminal_width().min(WIDEST)
        } else {
            WIDEST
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

fn load(args: &Args) -> Result<Plan, Box<dyn Error>> {
    let sql = match (&args.command, &args.file) {
        (Some(sql), _) => sql.clone(),
        (_, Some(path)) => contents(path)?,
        _ => {
            let json = contents(args.plan.as_deref().unwrap_or("-"))?;
            return Ok(Plan::new(
                parse(&json, None)?,
                &ServerStatistics::NotCollected,
            ));
        }
    };
    let settings = connection::settings(args, |name| std::env::var(name).ok())
        .unwrap_or_else(|mistake| usage(&mistake));
    // One after the other: the second would take processor time from the query
    // being measured.
    let json = loblolly_postgres::explain(&sql, !args.estimate, &settings)?;
    let statistics = loblolly_postgres::pipeline_statistics(&sql, &settings);
    Ok(Plan::new(parse(&json, Some(sql.trim()))?, &statistics))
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

/// The standard library has no way to ask, so `stty` does. It looks at its
/// standard input, which has to be the terminal and may not be ours.
fn terminal_width() -> usize {
    let ask = || {
        let terminal = std::fs::File::open("/dev/tty").ok()?;
        let output = Command::new("stty")
            .arg("size")
            .stdin(terminal)
            .stderr(Stdio::null())
            .output()
            .ok()?;
        let size = String::from_utf8(output.stdout).ok()?;
        size.split_whitespace().nth(1)?.parse().ok()
    };
    ask().filter(|&columns| columns > 0).unwrap_or(WIDEST)
}
