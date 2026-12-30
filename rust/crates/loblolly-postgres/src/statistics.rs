use crate::{assume_role, bare_statement, begin, ConnectionSettings, Error};
use loblolly_engine::{ServerNotice, ServerStatistics};
use postgres::error::SqlState;
use std::sync::{Arc, Mutex, PoisonError};

/// Times the steps before planning, by having the server `PREPARE` the statement
/// with its parser statistics on. The statement is not run.
///
/// On a connection of its own: preparing a statement fills the session's catalog
/// caches, which would flatter the planning time of an `EXPLAIN` after it, and
/// after one it would be flattered itself.
///
/// Not an error when it fails. The plan is what was asked for, and is still good
/// without this.
pub fn pipeline_statistics(sql: &str, settings: &ConnectionSettings) -> ServerStatistics {
    collect(bare_statement(sql), settings).unwrap_or_else(|error| {
        ServerStatistics::Unavailable(format!(
            "Parse, analyse and rewrite could not be timed. {error}"
        ))
    })
}

fn collect(statement: &str, settings: &ConnectionSettings) -> Result<ServerStatistics, Error> {
    let notices = Arc::new(Mutex::new(Vec::new()));
    let sink = Arc::clone(&notices);
    let mut client = begin(settings, "READ ONLY", move |notice| {
        sink.lock()
            .unwrap_or_else(PoisonError::into_inner)
            .push(ServerNotice {
                message: notice.message().into(),
                detail: notice.detail().unwrap_or_default().into(),
            });
    })?;
    let mut run = |sql: &str| {
        client
            .execute(sql, &[])
            .map_err(|error| Error::running(&error, 0))
    };

    if let Err(error) = run("SET LOCAL log_parser_stats = on") {
        if error.has_code(&SqlState::INSUFFICIENT_PRIVILEGE) {
            return Ok(ServerStatistics::Unavailable(
                "Timing parse, analyse and rewrite needs a superuser, or GRANT SET ON PARAMETER \
                 log_parser_stats (Postgres 15 and later)."
                    .into(),
            ));
        }
        return Err(error);
    }
    run("SET LOCAL client_min_messages = log")?;
    assume_role(&mut client, settings)?;
    let prepared = client
        .execute(&format!("PREPARE loblolly_pipeline AS {statement}"), &[])
        .map_err(|error| Error::running(&error, 0));
    if let Err(error) = prepared {
        // The same text has just been explained, so what is wrong is the kind of
        // statement: EXPLAIN takes a few that PREPARE does not.
        if error.has_code(&SqlState::SYNTAX_ERROR) {
            return Ok(ServerStatistics::Unavailable(
                "Postgres cannot time parse, analyse and rewrite for this kind of statement."
                    .into(),
            ));
        }
        return Err(error);
    }
    // Before anything else is sent, whose own messages would come last.
    let notices = notices.lock().unwrap_or_else(PoisonError::into_inner);
    Ok(ServerStatistics::from_notices(&notices))
}
