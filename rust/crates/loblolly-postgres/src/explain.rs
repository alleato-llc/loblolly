use crate::{bare_statement, begin, ConnectionSettings, Error};
use postgres::types::{FromSql, Type};
use std::error::Error as StdError;

/// Runs `EXPLAIN` on a statement and returns the JSON.
///
/// With `analyze` the statement really runs, so all of it happens in a
/// transaction that is never committed. That is what makes an `UPDATE` or a
/// `DELETE` safe to measure.
pub fn explain(sql: &str, analyze: bool, settings: &ConnectionSettings) -> Result<String, Error> {
    let statement = bare_statement(sql);
    if statement.is_empty() {
        return Err(Error::EmptyStatement);
    }
    let options = if analyze {
        "ANALYZE, VERBOSE, BUFFERS, SETTINGS, FORMAT JSON"
    } else {
        // SUMMARY is what reports the planning time, and comes by itself only
        // with ANALYZE.
        "VERBOSE, BUFFERS, SETTINGS, SUMMARY, FORMAT JSON"
    };
    let prefix = format!("EXPLAIN ({options}) ");

    // Positions are reported in the text as typed, which may have started with an
    // EXPLAIN that was taken off.
    let typed = sql
        .find(statement)
        .map_or(0, |at| sql[..at].chars().count());
    let offset = prefix.chars().count() as i64 - typed as i64;

    let mut client = begin(settings, "READ WRITE", |_| {})?;
    // Prepared, not sent as plain text: the server then refuses more than one
    // statement, and `SELECT 1; COMMIT; DROP TABLE t` cannot leave the
    // transaction.
    let prepared = client
        .prepare(&format!("{prefix}{statement}"))
        .map_err(|error| Error::running(&error, offset))?;
    if !prepared.params().is_empty() {
        return Err(Error::Parameters(prepared.params().len()));
    }
    let rows = client
        .query(&prepared, &[])
        .map_err(|error| Error::running(&error, offset))?;
    let json: Vec<String> = rows
        .iter()
        .filter_map(|row| row.try_get(0).ok())
        .map(|RawText(text)| text)
        .collect();

    // Closing the connection would do the same.
    let _ = client.batch_execute("ROLLBACK");
    if json.is_empty() {
        return Err(Error::NoResult);
    }
    Ok(json.join("\n"))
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
