use clap::{ArgAction, Parser, ValueEnum};

const USAGE: &str = "\
loblolly [OPTIONS] plan.json      a saved plan (EXPLAIN ... FORMAT JSON)
       loblolly [OPTIONS] < plan.json    the same, from standard input
       loblolly [OPTIONS] -c SQL         run a query and explain it
       loblolly [OPTIONS] -f query.sql   the same, from a file, or - for stdin";

const NOTES: &str = "\
Connection settings not given come from PGHOST, PGPORT, PGUSER, PGPASSWORD,
PGDATABASE and PGSSLMODE.

A query is run to be measured, inside a transaction that is always rolled back.
That undoes its changes to tables, not to sequences.";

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
    /// A saved plan, or - for standard input
    #[arg(conflicts_with_all = ["command", "file"])]
    pub plan: Option<String>,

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

    /// Run the query in this file, or - for standard input
    #[arg(short, long, value_name = "PATH", allow_hyphen_values = true)]
    pub file: Option<String>,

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

    /// Use the test database in docker/
    #[arg(long, help_heading = "Connection")]
    pub test_db: bool,

    /// Show this
    #[arg(long, short = '?', action = ArgAction::Help)]
    pub help: Option<bool>,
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
