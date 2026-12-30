use crate::ConnectionSettings;
use postgres::error::{DbError, ErrorPosition, SqlState};
use std::error::Error as _;
use std::fmt;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Error {
    EmptyStatement,
    NoResult,
    /// The statement has this many placeholders like `$1`, and was given another
    /// number of values.
    Parameters(usize),
    AutoExplain,
    Tls(String),
    /// The server answered, and refused.
    Server {
        code: String,
        message: String,
    },
    /// There was no usable answer.
    Connection(String),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::EmptyStatement => write!(f, "There is no statement to explain."),
            Self::NoResult => write!(f, "The server ran EXPLAIN but returned no rows."),
            Self::Parameters(count) => write!(
                f,
                "The query has {count} parameter(s), such as $1. Put values in their place to \
                 explain it."
            ),
            Self::AutoExplain => write!(
                f,
                "Plans inside functions come from auto_explain, which only a superuser may set up. \
                 Connect as one, and use --role to run the query as somebody else."
            ),
            Self::Tls(message) => write!(f, "TLS could not be set up: {message}"),
            Self::Server { message, .. } | Self::Connection(message) => write!(f, "{message}"),
        }
    }
}

impl std::error::Error for Error {}

impl Error {
    pub(crate) fn connecting(error: &postgres::Error, settings: &ConnectionSettings) -> Self {
        match error.as_db_error() {
            Some(refusal) => Self::server(refusal, 0),
            None => Self::Connection(format!(
                "Could not reach {}: {}. Check that the server is running, and that the user, \
                 database and password are correct.",
                settings.display_target(),
                with_cause(error)
            )),
        }
    }

    /// `offset` is how many characters were put in front of what was typed. The
    /// server counts from the start of what it was sent.
    pub(crate) fn running(error: &postgres::Error, offset: i64) -> Self {
        match error.as_db_error() {
            Some(refusal) => Self::server(refusal, offset),
            None => Self::Connection(with_cause(error)),
        }
    }

    fn server(error: &DbError, offset: i64) -> Self {
        let mut parts = vec![format!("{}: {}", error.severity(), error.message())];
        parts.extend(error.detail().map(|detail| format!("— {detail}")));
        parts.extend(error.hint().map(|hint| format!("Hint: {hint}")));
        if let Some(ErrorPosition::Original(position)) = error.position() {
            let typed = i64::from(*position) - offset;
            if typed > 0 {
                parts.push(format!("(at character {typed})"));
            }
        }
        Self::Server {
            code: error.code().code().into(),
            message: parts.join(" "),
        }
    }

    pub(crate) fn has_code(&self, state: &SqlState) -> bool {
        matches!(self, Self::Server { code, .. } if code == state.code())
    }
}

/// The driver's message, and what lies behind it when the message leaves that
/// out.
fn with_cause(error: &postgres::Error) -> String {
    let text = error.to_string();
    match error.source().map(ToString::to_string) {
        Some(cause) if !text.contains(&cause) => format!("{text}: {cause}"),
        _ => text,
    }
}
