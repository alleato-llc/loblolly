//! What is remembered between runs: the theme and the connection, without its
//! password.

use crate::connection::{ConnectionForm, TLS};
use crate::theme::SYSTEM;
use serde_json::{json, Value};
use std::path::PathBuf;

/// `loblolly/window.json` in `$XDG_CONFIG_HOME` or `~/.config`.
pub fn file() -> Option<PathBuf> {
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .or_else(|| Some(PathBuf::from(std::env::var_os("HOME")?).join(".config")))?;
    Some(base.join("loblolly/window.json"))
}

pub fn to_json(theme: &str, connection: &ConnectionForm) -> String {
    let tls = TLS.iter().find(|(_, mode)| *mode == connection.tls);
    let value = json!({
        "theme": theme,
        "host": connection.host,
        "port": connection.port,
        "database": connection.database,
        "username": connection.username,
        "role": connection.role,
        "session": connection.session,
        "tls": tls.map(|(name, _)| name),
    });
    format!("{value:#}\n")
}

/// The theme and the connection. Whatever is missing or strange is as it would be
/// the first time.
pub fn from_json(text: &str) -> (String, ConnectionForm) {
    let saved: Value = serde_json::from_str(text).unwrap_or_default();
    let read = |key: &str| saved.get(key).and_then(Value::as_str).map(str::to_string);
    let theme = read("theme").unwrap_or_else(|| SYSTEM.into());
    let mut connection = ConnectionForm::test_database();
    let (Some(host), Some(port), Some(database), Some(username)) = (
        read("host"),
        read("port"),
        read("database"),
        read("username"),
    ) else {
        return (theme, connection);
    };
    connection.host = host;
    connection.port = port;
    connection.database = database;
    connection.username = username;
    connection.role = read("role").unwrap_or_default();
    connection.session = read("session").unwrap_or_default();
    if let Some(tls) = read("tls") {
        let mode = TLS.iter().find(|(name, _)| *name == tls);
        connection.tls = mode.map_or(connection.tls, |(_, mode)| *mode);
    }
    if !connection.is_test_database() {
        connection.password.clear();
    }
    (theme, connection)
}
