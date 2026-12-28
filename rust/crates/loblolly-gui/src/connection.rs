//! The form a connection is described in.

use loblolly_postgres::{ConnectionSettings, TlsMode, TEST_PASSWORD};
use rime::widgets::SecretHandle;

const TIMEOUT_SECONDS: u32 = 60;

/// TLS modes as the form names them.
pub const TLS: [(&str, TlsMode); 3] = [
    ("Off", TlsMode::Disable),
    ("If offered", TlsMode::Prefer),
    ("Required", TlsMode::Require),
];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Field {
    Host,
    Port,
    Database,
    Username,
}

pub struct ConnectionForm {
    pub host: String,
    pub port: String,
    pub database: String,
    pub username: String,
    /// Kept in memory only, and never in a message.
    pub password: SecretHandle,
    pub tls: TlsMode,
}

impl ConnectionForm {
    /// The container in `docker/`.
    pub fn test_database() -> Self {
        let test = ConnectionSettings::test_database();
        let password = SecretHandle::new();
        password.push_str(TEST_PASSWORD);
        Self {
            host: test.host,
            port: test.port.to_string(),
            database: test.database,
            username: test.username,
            password,
            tls: test.tls_mode,
        }
    }

    pub fn is_test_database(&self) -> bool {
        let test = ConnectionSettings::test_database();
        self.host == test.host
            && self.port == test.port.to_string()
            && self.database == test.database
            && self.username == test.username
    }

    pub fn edit(&mut self, field: Field, text: String) {
        *match field {
            Field::Host => &mut self.host,
            Field::Port => &mut self.port,
            Field::Database => &mut self.database,
            Field::Username => &mut self.username,
        } = text;
    }

    pub fn target(&self) -> String {
        format!("{}:{}/{}", self.host, self.port, self.database)
    }

    /// What to connect with, or what is wrong with the form.
    pub fn settings(&self) -> Result<ConnectionSettings, String> {
        let host = self.host.trim();
        if host.is_empty() || host.starts_with('/') {
            return Err(
                "Give the host a name or an address. Unix sockets are not supported.".into(),
            );
        }
        let username = self.username.trim();
        if username.is_empty() {
            return Err("Give a user name.".into());
        }
        let port = self.port.trim().parse().ok().filter(|&port: &u16| port > 0);
        let port = port.ok_or_else(|| format!("{:?} is not a port number.", self.port))?;
        let database = match self.database.trim() {
            // As psql does.
            "" => username,
            database => database,
        };
        let password = self
            .password
            .with_bytes(|bytes| String::from_utf8_lossy(bytes).into_owned());
        Ok(ConnectionSettings {
            host: host.into(),
            port,
            database: database.into(),
            username: username.into(),
            password: (!password.is_empty()).then_some(password),
            tls_mode: self.tls,
            statement_timeout_seconds: TIMEOUT_SECONDS,
            // Its tables are in a schema that is not looked in by itself.
            search_path: self
                .is_test_database()
                .then(|| ConnectionSettings::test_database().search_path)
                .flatten(),
        })
    }
}
