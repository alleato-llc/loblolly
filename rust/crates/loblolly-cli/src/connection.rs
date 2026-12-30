//! Where to connect, worked out as `psql` does: options first, then the URL, then
//! the environment, then the defaults.

use crate::args::Args;
use loblolly_postgres::{ConnectionSettings, TlsMode};

/// The error is a mistake in what was asked for, in words.
pub fn settings(
    args: &Args,
    environment: impl Fn(&str) -> Option<String>,
) -> Result<ConnectionSettings, String> {
    let session_settings = args.settings.iter().map(|setting| {
        let (name, value) = setting.split_once('=')?;
        (!name.is_empty()).then(|| (name.to_string(), value.to_string()))
    });
    let session_settings = session_settings
        .collect::<Option<Vec<_>>>()
        .ok_or("--set needs a name and a value, as in --set app.tenant=7.")?;
    if args.test_db {
        return Ok(ConnectionSettings {
            statement_timeout_seconds: args.timeout,
            session_settings,
            role: args.role.clone(),
            ..ConnectionSettings::test_database()
        });
    }
    let environment = |name: &str| environment(name).filter(|value| !value.is_empty());

    let mut url = Url::default();
    let mut database = args.dbname.clone();
    if let Some(rest) = args.dbname.as_deref().and_then(|text| {
        text.strip_prefix("postgres://")
            .or_else(|| text.strip_prefix("postgresql://"))
    }) {
        url = Url::parse(rest).ok_or("That connection URL could not be read.")?;
        database = url.database.take();
    }

    let host = args
        .host
        .clone()
        .or(url.host)
        .or_else(|| environment("PGHOST"))
        .unwrap_or_else(|| "localhost".into());
    let port = args
        .port
        .clone()
        .or(url.port)
        .or_else(|| environment("PGPORT"))
        .unwrap_or_else(|| "5432".into());
    let username = args
        .username
        .clone()
        .or(url.user)
        .or_else(|| environment("PGUSER"))
        .or_else(|| environment("USER"))
        .or_else(|| environment("USERNAME"))
        .ok_or("Give a user name with -U.")?;

    Ok(ConnectionSettings {
        host,
        port: port
            .parse()
            .ok()
            .filter(|&number| number > 0)
            .ok_or_else(|| format!("{port} is not a port number."))?,
        database: database
            .or_else(|| environment("PGDATABASE"))
            .unwrap_or_else(|| username.clone()),
        username,
        password: url.password.or_else(|| environment("PGPASSWORD")),
        tls_mode: tls_mode(url.ssl_mode.or_else(|| environment("PGSSLMODE")).as_deref())?,
        statement_timeout_seconds: args.timeout,
        search_path: None,
        session_settings,
        role: args.role.clone(),
    })
}

/// Certificates are always checked once TLS is in use, so the stricter modes are
/// all `Require` here.
fn tls_mode(name: Option<&str>) -> Result<TlsMode, String> {
    match name {
        Some("disable") => Ok(TlsMode::Disable),
        None | Some("allow" | "prefer") => Ok(TlsMode::Prefer),
        Some("require" | "verify-ca" | "verify-full") => Ok(TlsMode::Require),
        Some(other) => Err(format!("{other} is not an sslmode.")),
    }
}

/// The parts of `user:password@host:port/database?sslmode=...`.
#[derive(Default)]
struct Url {
    user: Option<String>,
    password: Option<String>,
    host: Option<String>,
    port: Option<String>,
    database: Option<String>,
    ssl_mode: Option<String>,
}

impl Url {
    fn parse(rest: &str) -> Option<Self> {
        let (rest, query) = rest.split_once('?').unwrap_or((rest, ""));
        let (authority, database) = rest.split_once('/').unwrap_or((rest, ""));
        // The last one, for a password that holds an @ it should have escaped.
        let (login, address) = authority.rsplit_once('@').unwrap_or(("", authority));
        let (user, password) = match login.split_once(':') {
            Some((user, password)) => (user, Some(password)),
            None => (login, None),
        };
        // An IPv6 address has colons of its own, and brackets to say so.
        let (host, port) = match address.strip_prefix('[') {
            Some(address) => {
                let (host, after) = address.split_once(']')?;
                (host, after.strip_prefix(':').unwrap_or(after))
            }
            None => address.split_once(':').unwrap_or((address, "")),
        };

        let some = |text: &str| -> Option<Option<String>> {
            let text = decode(text)?;
            Some((!text.is_empty()).then_some(text))
        };
        let mut url = Self {
            user: some(user)?,
            password: password
                .map(decode)
                .map_or(Some(None), |text| text.map(Some))?,
            host: some(host)?,
            port: some(port)?,
            database: some(database)?,
            ssl_mode: None,
        };
        for (name, value) in query.split('&').filter_map(|pair| pair.split_once('=')) {
            if name == "sslmode" {
                url.ssl_mode = some(value)?;
            }
            // How a URL names a socket, which has slashes of its own.
            if name == "host" {
                url.host = some(value)?;
            }
        }
        Some(url)
    }
}

/// Undoes percent-encoding. None if it is malformed.
fn decode(text: &str) -> Option<String> {
    let mut bytes = Vec::with_capacity(text.len());
    let mut rest = text.bytes();
    while let Some(byte) = rest.next() {
        bytes.push(if byte == b'%' {
            let mut digit = || char::from(rest.next()?).to_digit(16);
            u8::try_from(digit()? * 16 + digit()?).ok()?
        } else {
            byte
        });
    }
    String::from_utf8(bytes).ok()
}

#[cfg(test)]
mod tests;
