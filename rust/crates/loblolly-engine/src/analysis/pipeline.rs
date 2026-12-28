use crate::model::document::ExplainDocument;

/// The steps a statement goes through on the server.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Step {
    Parse,
    Analyse,
    Rewrite,
    Plan,
    Execute,
}

impl Step {
    pub const ALL: [Self; 5] = [
        Self::Parse,
        Self::Analyse,
        Self::Rewrite,
        Self::Plan,
        Self::Execute,
    ];

    pub fn name(self) -> &'static str {
        match self {
            Self::Parse => "parse",
            Self::Analyse => "analyse",
            Self::Rewrite => "rewrite",
            Self::Plan => "plan",
            Self::Execute => "execute",
        }
    }
}

impl Step {
    pub fn label(self) -> &'static str {
        match self {
            Self::Parse => "Parse",
            Self::Analyse => "Analyse",
            Self::Rewrite => "Rewrite",
            Self::Plan => "Plan",
            Self::Execute => "Execute",
        }
    }

    pub fn explanation(self) -> &'static str {
        match self {
            Self::Parse => {
                "Checks the syntax and turns the text into a tree. No table is looked at."
            }
            Self::Analyse => {
                "Looks up every table, column, type and function the statement names. Unknown names \
                 fail here."
            }
            Self::Rewrite => {
                "Expands views and applies rules and row-level security policies."
            }
            Self::Plan => {
                "Works out ways to run the statement, estimates the cost of each from the table \
                 statistics, and keeps the cheapest."
            }
            Self::Execute => {
                "Runs the chosen plan. The Nodes and Stages views take this step apart."
            }
        }
    }
}

/// How long each step took, where that is known.
///
/// Planning and execution come with the plan. The three before them come only
/// from the server's `log_parser_stats`, which is why they are often missing.
#[derive(Clone, Debug, PartialEq)]
pub struct QueryPipeline {
    /// Milliseconds for each step, in order.
    pub entries: Vec<(Step, Option<f64>)>,
    /// Where the first three times came from, or why there are none.
    pub note: String,
}

impl QueryPipeline {
    pub fn new(document: &ExplainDocument, statistics: &ServerStatistics) -> Self {
        let mut before = [None; 3];
        let note = match statistics {
            ServerStatistics::Measured {
                parse,
                analyse,
                rewrite,
            } => {
                before = [Some(*parse), Some(*analyse), Some(*rewrite)];
                "Parse, analyse and rewrite were measured in a separate session, so they are not \
                 part of this run's total."
            }
            ServerStatistics::Unavailable(reason) => reason,
            ServerStatistics::NotCollected => {
                "A saved plan records planning and execution only. Run the query against a server \
                 to time the steps before them."
            }
        };
        let [parse, analyse, rewrite] = before;
        let times = [
            parse,
            analyse,
            rewrite,
            document.planning_time,
            document.execution_time,
        ];
        Self {
            entries: Step::ALL.into_iter().zip(times).collect(),
            note: note.into(),
        }
    }
}

impl QueryPipeline {
    /// A step's share of the time that was measured.
    pub fn share(&self, time: Option<f64>) -> f64 {
        let total: f64 = self.entries.iter().filter_map(|(_, time)| *time).sum();
        if total > 0.0 {
            time.unwrap_or(0.0) / total
        } else {
            0.0
        }
    }
}

/// A message a server sent beside a result.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ServerNotice {
    pub message: String,
    pub detail: String,
}

/// What the server said about the steps before planning.
#[derive(Clone, Debug, PartialEq)]
pub enum ServerStatistics {
    /// Milliseconds for each.
    Measured {
        parse: f64,
        analyse: f64,
        rewrite: f64,
    },
    /// Asked for, and not given.
    Unavailable(String),
    /// Never asked for, as with a plan from a file.
    NotCollected,
}

impl ServerStatistics {
    /// Reads what a server sends with `log_parser_stats` on while it runs a
    /// `PREPARE` of the statement.
    ///
    /// `PREPARE` is itself a statement, analysed and rewritten first, and the one
    /// inside it second. So the last message of each kind is the one that counts.
    pub fn from_notices(notices: &[ServerNotice]) -> Self {
        let last = |title: &str| {
            let notice = notices
                .iter()
                .rev()
                .find(|notice| notice.message == title)?;
            elapsed(&notice.detail)
        };
        let times = (
            last("PARSER STATISTICS"),
            last("PARSE ANALYSIS STATISTICS"),
            last("REWRITER STATISTICS"),
        );
        match times {
            (Some(parse), Some(analyse), Some(rewrite)) => Self::Measured {
                parse,
                analyse,
                rewrite,
            },
            _ => Self::Unavailable(
                "The server did not report times for parse, analyse and rewrite.".into(),
            ),
        }
    }
}

/// The figure in `0.000147 s user, 0.000147 s system, 0.000294 s elapsed`, in
/// milliseconds.
fn elapsed(detail: &str) -> Option<f64> {
    let (before, _) = detail.split_once(" s elapsed")?;
    let start = before
        .rfind(|c: char| !c.is_ascii_digit() && c != '.')
        .map_or(0, |index| index + 1);
    // Never past the end, but possibly inside a character that is not ASCII.
    let seconds: f64 = before.get(start..)?.parse().ok()?;
    Some(seconds * 1_000.0)
}
