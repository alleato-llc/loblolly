use clap::{ArgAction, Parser, ValueEnum};
use loblolly_engine::audit::Order;
use loblolly_engine::Severity;

const USAGE: &str = "\
loblolly [OPTIONS] plan.json      a saved plan (EXPLAIN ... FORMAT JSON)
       loblolly [OPTIONS] < plan.json    the same, from standard input
       loblolly [OPTIONS] -c SQL         run a query and explain it
       loblolly [OPTIONS] -f query.sql   the same, from a file, or - for stdin
       loblolly [OPTIONS] --foreign-keys list the foreign keys that have no index

Several plans or files, directories of them, and files with several statements give
a summary with the worst first.";

const NOTES: &str = "\
Connection settings not given come from PGHOST, PGPORT, PGUSER, PGPASSWORD,
PGDATABASE and PGSSLMODE, and a password from ~/.pgpass. A host that starts with a
slash is the directory of a Unix socket.

A query is run to be measured, inside a transaction that is always rolled back.
That undoes its changes to tables, not to sequences.

Ends with 0, or 1 if something failed, 2 for a mistake in the command line, and 3
if --fail-on found something.";

/// Read a Postgres query plan in the terminal
#[derive(Debug, Default, Parser)]
#[command(
    name = "loblolly",
    version,
    override_usage = USAGE,
    after_help = NOTES,
    // -h is the host, as in psql.
    disable_help_flag = true
)]
pub struct Args {
    /// Saved plans, or reports written with --json, or - for standard input
    #[arg(conflicts_with_all = ["command", "file"])]
    pub plan: Vec<String>,

    /// Run this query and explain it
    // A query may start with a comment, and so look like an option.
    #[arg(
        short,
        long,
        value_name = "SQL",
        allow_hyphen_values = true,
        conflicts_with = "file"
    )]
    pub command: Option<String>,

    /// Run the queries in this file, or - for standard input. May be repeated
    // One at a time, so that a path after it is not taken for another.
    #[arg(short, long, value_name = "PATH", allow_hyphen_values = true,
          action = ArgAction::Append, num_args = 1)]
    pub file: Vec<String>,

    /// A value for $1, or for sqlc's @NAME. Without the = it is NULL. May be repeated
    #[arg(long, value_name = "NAME=VALUE", allow_hyphen_values = true)]
    pub param: Vec<String>,

    /// Take values from this file: {"GetOrder": {"1": 42}, "tenant": 7}
    #[arg(long, value_name = "PATH")]
    pub params: Option<String>,

    /// Report on the statements inside functions too. Needs a superuser, and slows
    /// the query down
    #[arg(long, conflicts_with = "estimate")]
    pub nested: bool,

    /// List the foreign keys that have no index, and what would make one
    #[arg(long, conflicts_with_all = ["plan", "command", "file", "tui", "baseline"])]
    pub foreign_keys: bool,

    /// Print JSON
    #[arg(long, conflicts_with_all = ["tui", "only"])]
    pub json: bool,

    /// Compare with an earlier run: a report written with --json, or a plan
    #[arg(long, value_name = "PATH", conflicts_with_all = ["tui", "only"])]
    pub baseline: Option<String>,

    /// End with status 3 on a finding this bad or worse. With --baseline, only on a
    /// new one
    #[arg(long, value_name = "SEVERITY", value_parser = severity)]
    pub fail_on: Option<Severity>,

    /// What puts one query of several before another
    #[arg(long, value_name = "BY", value_enum, default_value = "severity")]
    pub sort: SortBy,

    /// Explore the plan instead of printing it
    #[arg(short = 'i', long)]
    pub tui: bool,

    /// Use the light theme in --tui
    #[arg(long)]
    pub light: bool,

    /// Print only these sections, in this order
    #[arg(long, value_name = "LIST", value_delimiter = ',')]
    pub only: Vec<Section>,

    /// Plan the query without running it
    #[arg(long)]
    pub estimate: bool,

    /// Give up on a query after this many seconds
    #[arg(long, value_name = "N", default_value_t = 60,
          value_parser = clap::value_parser!(u32).range(1..=2_000_000))]
    pub timeout: u32,

    /// Print plain text (also with NO_COLOR, or when piped)
    #[arg(long)]
    pub no_color: bool,

    /// Take the rules' settings from this file, and not from
    /// ~/.config/loblolly/rules.json
    #[arg(long, value_name = "PATH", conflicts_with = "default_rules")]
    pub rules: Option<String>,

    /// Apply the rules as they come, whatever a file says
    #[arg(long)]
    pub default_rules: bool,

    /// Server to connect to
    #[arg(short = 'h', long, help_heading = "Connection")]
    pub host: Option<String>,

    #[arg(short, long, help_heading = "Connection", help = "Port of the server")]
    pub port: Option<String>,

    /// User to connect as
    #[arg(short = 'U', long, value_name = "USER", help_heading = "Connection")]
    pub username: Option<String>,

    /// Database name, or a postgres:// URL
    #[arg(short, long, value_name = "DATABASE", help_heading = "Connection")]
    pub dbname: Option<String>,

    /// Run the query as this role, with SET ROLE
    #[arg(long, help_heading = "Connection")]
    pub role: Option<String>,

    /// Set this before the query, for its transaction only. May be repeated
    #[arg(long = "set", value_name = "NAME=VALUE", help_heading = "Connection")]
    pub settings: Vec<String>,

    /// Use the test database in docker/
    #[arg(long, help_heading = "Connection")]
    pub test_db: bool,

    /// Show this
    #[arg(long, short = '?', action = ArgAction::Help)]
    pub help: Option<bool>,
}

fn severity(name: &str) -> Result<Severity, String> {
    Severity::named(name).ok_or_else(|| {
        let names: Vec<_> = Severity::ALL.iter().map(|it| it.name()).collect();
        format!("Choose from {}.", names.join(", "))
    })
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, ValueEnum)]
pub enum SortBy {
    #[default]
    Severity,
    Pages,
    Time,
}

impl From<SortBy> for Order {
    fn from(by: SortBy) -> Self {
        match by {
            SortBy::Severity => Self::Severity,
            SortBy::Pages => Self::Pages,
            SortBy::Time => Self::Time,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, ValueEnum)]
pub enum Section {
    Summary,
    Pipeline,
    Plan,
    Stages,
    Findings,
}

impl Args {
    /// The sections to print. All of them unless some were chosen.
    pub fn sections(&self) -> Vec<Section> {
        if self.only.is_empty() {
            Section::value_variants().to_vec()
        } else {
            self.only.clone()
        }
    }
}

#[cfg(test)]
mod tests;
