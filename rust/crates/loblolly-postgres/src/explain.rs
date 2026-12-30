use crate::{assume_role, bare_statement, begin, quoted, ConnectionSettings, Error};
use loblolly_engine::sql::statements::parameter_count;
use postgres::error::SqlState;
use postgres::types::{FromSql, Type};
use postgres::{Client, Statement};
use std::error::Error as StdError;
use std::sync::{Arc, Mutex, PoisonError};

/// What to explain, and how.
#[derive(Clone, Copy, Debug)]
pub struct Request<'a> {
    pub sql: &'a str,
    /// Run it, and not only plan it.
    pub analyze: bool,
    /// Values for `$1` and on, as Postgres reads them from a string. None is NULL.
    pub parameters: &'a [Option<String>],
    /// Have the server report on the statements inside functions too. It slows the
    /// run down, and needs the right to load `auto_explain`.
    pub nested: bool,
}

impl<'a> Request<'a> {
    pub fn new(sql: &'a str, analyze: bool) -> Self {
        Self {
            sql,
            analyze,
            parameters: &[],
            nested: false,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Explained {
    pub json: String,
    /// What `auto_explain` said, when it was asked. For `loblolly_engine::audit::nested`.
    pub messages: Vec<String>,
}

/// Has `auto_explain` send its reports to this session, whatever it is set to do.
const AUTO_EXPLAIN: &str = "\
SET LOCAL auto_explain.log_min_duration = 0; SET LOCAL auto_explain.log_analyze = on; \
SET LOCAL auto_explain.log_buffers = on; SET LOCAL auto_explain.log_verbose = on; \
SET LOCAL auto_explain.log_triggers = on; SET LOCAL auto_explain.log_format = json; \
SET LOCAL auto_explain.log_nested_statements = on; SET LOCAL auto_explain.sample_rate = 1; \
SET LOCAL auto_explain.log_level = notice; SET LOCAL client_min_messages = notice";

/// Runs `EXPLAIN` on a statement and returns the JSON.
///
/// With `analyze` the statement really runs, so all of it happens in a
/// transaction that is never committed. That is what makes an `UPDATE` or a
/// `DELETE` safe to measure.
pub fn explain(request: &Request, settings: &ConnectionSettings) -> Result<Explained, Error> {
    let sql = request.sql;
    let statement = bare_statement(sql);
    if statement.is_empty() {
        return Err(Error::EmptyStatement);
    }
    let count = parameter_count(statement);
    if count != request.parameters.len() {
        return Err(Error::Parameters(count));
    }
    let options = if request.analyze {
        "ANALYZE, VERBOSE, BUFFERS, SETTINGS, FORMAT JSON"
    } else {
        // SUMMARY is what reports the planning time, and comes by itself only
        // with ANALYZE.
        "VERBOSE, BUFFERS, SETTINGS, SUMMARY, FORMAT JSON"
    };

    // Positions are reported in the text as typed, which may have started with an
    // EXPLAIN that was taken off.
    let typed = sql
        .find(statement)
        .map_or(0, |at| sql[..at].chars().count());
    let offset = |prefix: &str| prefix.chars().count() as i64 - typed as i64;

    let messages = Arc::new(Mutex::new(Vec::new()));
    let sink = Arc::clone(&messages);
    let mut client = begin(settings, "READ WRITE", move |notice| {
        sink.lock()
            .unwrap_or_else(PoisonError::into_inner)
            .push(notice.message().to_string());
    })?;
    if request.nested {
        load_auto_explain(&mut client)?;
    }
    assume_role(&mut client, settings)?;

    // Prepared, not sent as plain text: the server then refuses more than one
    // statement, and `SELECT 1; COMMIT; DROP TABLE t` cannot leave the
    // transaction.
    let explain = if count == 0 {
        let prefix = format!("EXPLAIN ({options}) ");
        let offset = offset(&prefix);
        let prepared = client
            .prepare(&format!("{prefix}{statement}"))
            .map_err(|error| Error::running(&error, offset))?;
        (prepared, offset)
    } else {
        // The values are for this plan, as they are for an application's prepared
        // statement the first times that it runs.
        let prefix = "PREPARE loblolly_query AS ";
        client
            .execute(&format!("{prefix}{statement}"), &[])
            .map_err(|error| Error::running(&error, offset(prefix)))?;
        client
            .batch_execute("SET LOCAL plan_cache_mode = force_custom_plan")
            .map_err(|error| Error::running(&error, 0))?;
        let values: Vec<String> = request.parameters.iter().map(literal).collect();
        let sql = format!(
            "EXPLAIN ({options}) EXECUTE loblolly_query({})",
            values.join(", ")
        );
        // A position in this is not one in what was typed.
        let past_the_end = sql.chars().count() as i64 + 1;
        let prepared = client
            .prepare(&sql)
            .map_err(|error| Error::running(&error, past_the_end))?;
        (prepared, past_the_end)
    };
    let json = text_cells(&mut client, &explain.0, explain.1)?;

    // Closing the connection would do the same.
    let _ = client.batch_execute("ROLLBACK");
    if json.is_empty() {
        return Err(Error::NoResult);
    }
    let messages = messages.lock().unwrap_or_else(PoisonError::into_inner);
    Ok(Explained {
        json: json.join("\n"),
        messages: messages.clone(),
    })
}

fn load_auto_explain(client: &mut Client) -> Result<(), Error> {
    let result = client.batch_execute(&format!("LOAD 'auto_explain'; {AUTO_EXPLAIN}"));
    result.map_err(|error| {
        let error = Error::running(&error, 0);
        if error.has_code(&SqlState::INSUFFICIENT_PRIVILEGE) {
            return Error::AutoExplain;
        }
        error
    })
}

fn literal(value: &Option<String>) -> String {
    match value {
        Some(text) => quoted(text, '\''),
        None => "NULL".into(),
    }
}

/// The first column of what a statement returns.
pub(crate) fn text_cells(
    client: &mut Client,
    statement: &Statement,
    offset: i64,
) -> Result<Vec<String>, Error> {
    let rows = client
        .query(statement, &[])
        .map_err(|error| Error::running(&error, offset))?;
    Ok(rows
        .iter()
        .filter_map(|row| row.try_get(0).ok())
        .map(|RawText(text)| text)
        .collect())
}

/// A cell whose bytes are its text. True of `json`, which has no binary form of
/// its own, and not of most types.
struct RawText(String);

impl<'a> FromSql<'a> for RawText {
    fn from_sql(_: &Type, raw: &'a [u8]) -> Result<Self, Box<dyn StdError + Sync + Send>> {
        Ok(Self(std::str::from_utf8(raw)?.to_string()))
    }

    fn accepts(kind: &Type) -> bool {
        *kind == Type::JSON || *kind == Type::TEXT
    }
}
