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
    Role,
    Session,
}

pub struct ConnectionForm {
    pub host: String,
    pub port: String,
    pub database: String,
    pub username: String,
    /// Kept in memory only, and never in a message.
    pub password: SecretHandle,
    pub tls: TlsMode,
    /// The role to run a query as. Empty stays the user.
    pub role: String,
    /// `name=value`, with commas between them, to set before a query.
    pub session: String,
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
            role: String::new(),
            session: String::new(),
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
            Field::Role => &mut self.role,
            Field::Session => &mut self.session,
        } = text;
    }

    pub fn target(&self) -> String {
        format!("{}:{}/{}", self.host, self.port, self.database)
    }

    /// What to connect with, or what is wrong with the form.
    pub fn settings(&self) -> Result<ConnectionSettings, String> {
        let host = self.host.trim();
        if host.is_empty() {
            return Err(
                "Give the host a name, an address, or the directory of a Unix socket.".into(),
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
        let session = self.session.split(',').map(str::trim);
        let session_settings: Result<Vec<_>, String> = session
            .filter(|setting| !setting.is_empty())
            .map(|setting| match setting.split_once('=') {
                Some((name, value)) if !name.trim().is_empty() => {
                    Ok((name.trim().into(), value.trim().into()))
                }
                _ => Err(format!("{setting:?} is not a name=value setting.")),
            })
            .collect();
        let role = self.role.trim();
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
            session_settings: session_settings?,
            role: (!role.is_empty()).then(|| role.into()),
        })
    }
}
