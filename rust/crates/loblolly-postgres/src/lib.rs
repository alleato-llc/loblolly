//! Runs `EXPLAIN` against a live server.
//!
//! Decides nothing about what a plan means; that is `loblolly-engine`.

mod error;
mod explain;
mod foreign_keys;
mod password_file;
mod settings;
mod statistics;

pub use error::Error;
pub use explain::{explain, Explained, Request};
pub use foreign_keys::unindexed_foreign_keys;
pub use password_file::saved_password;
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
            // A socket leads to this machine, and Postgres offers no TLS on one.
            _ if settings.is_socket() => SslMode::Disable,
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
    for (name, value) in &settings.session_settings {
        let sql = format!(
            "SELECT set_config({}, {}, true)",
            quoted(name, '\''),
            quoted(value, '\'')
        );
        client
            .batch_execute(&sql)
            .map_err(|error| Error::running(&error, i64::MAX))?;
    }
    Ok(client)
}

/// Goes on as the role the settings name. Not part of `begin`, because some of what
/// comes before the statement needs the rights of the user who connected.
fn assume_role(client: &mut Client, settings: &ConnectionSettings) -> Result<(), Error> {
    let Some(role) = &settings.role else {
        return Ok(());
    };
    client
        .batch_execute(&format!("SET LOCAL ROLE {}", quoted(role, '"')))
        .map_err(|error| Error::running(&error, i64::MAX))
}

/// A string or a name for SQL, by which quote goes around it.
fn quoted(text: &str, quote: char) -> String {
    let doubled = text.replace(quote, &format!("{quote}{quote}"));
    if quote == '\'' {
        // E'' reads backslashes the same whatever the server's settings are.
        return format!("E'{}'", doubled.replace('\\', "\\\\"));
    }
    format!("{quote}{doubled}{quote}")
}

/// The statement alone: no `EXPLAIN` of its own, and no semicolon, which is fine
/// when typed but not inside another `EXPLAIN`.
fn bare_statement(sql: &str) -> &str {
    loblolly_engine::sql::strip_explain(sql)
        .trim_start()
        .trim_end_matches(|c: char| c == ';' || c.is_whitespace())
}
