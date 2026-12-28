//! Runs `EXPLAIN` against a live server.
//!
//! Decides nothing about what a plan means; that is `loblolly-engine`.

mod error;
mod explain;
mod settings;
mod statistics;

pub use error::Error;
pub use explain::explain;
pub use settings::{ConnectionSettings, TlsMode, TEST_PASSWORD};
pub use statistics::pipeline_statistics;

use native_tls::TlsConnector;
use postgres::config::SslMode;
use postgres::error::DbError;
use postgres::{Client, Config};
use postgres_native_tls::MakeTlsConnector;
use std::time::Duration;

/// Opens a connection and a transaction with the limits every statement here
/// runs under. Dropping the client closes the connection, and the server rolls
/// back whatever was left open.
fn begin(
    settings: &ConnectionSettings,
    access: &str,
    on_notice: impl Fn(DbError) + Send + Sync + 'static,
) -> Result<Client, Error> {
    let mut config = Config::new();
    config
        .host(&settings.host)
        .port(settings.port)
        .user(&settings.username)
        .dbname(&settings.database)
        .application_name("loblolly")
        .connect_timeout(Duration::from_secs(10))
        .ssl_mode(match settings.tls_mode {
            TlsMode::Disable => SslMode::Disable,
            TlsMode::Prefer => SslMode::Prefer,
            TlsMode::Require => SslMode::Require,
        })
        .notice_callback(on_notice);
    if let Some(password) = &settings.password {
        config.password(password);
    }

    let tls = TlsConnector::new().map_err(|error| Error::Tls(error.to_string()))?;
    let mut client = config
        .connect(MakeTlsConnector::new(tls))
        .map_err(|error| Error::connecting(&error, settings))?;

    let mut setup = format!(
        "BEGIN {access}; SET LOCAL statement_timeout = '{}s'",
        settings.statement_timeout_seconds.max(1)
    );
    if let Some(path) = settings.search_path {
        setup += &format!("; SET LOCAL search_path = {path}");
    }
    client
        .batch_execute(&setup)
        .map_err(|error| Error::running(&error, 0))?;
    Ok(client)
}

/// The statement alone: no `EXPLAIN` of its own, and no semicolon, which is fine
/// when typed but not inside another `EXPLAIN`.
fn bare_statement(sql: &str) -> &str {
    loblolly_engine::sql::strip_explain(sql)
        .trim_start()
        .trim_end_matches(|c: char| c == ';' || c.is_whitespace())
}
