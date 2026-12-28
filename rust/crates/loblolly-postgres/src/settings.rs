/// How to negotiate TLS. Once it is in use, certificates are always checked.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TlsMode {
    Disable,
    /// Use it if the server offers it.
    Prefer,
    Require,
}

/// Everything needed to reach a server.
#[derive(Clone, PartialEq, Eq)]
pub struct ConnectionSettings {
    pub host: String,
    pub port: u16,
    pub database: String,
    pub username: String,
    pub password: Option<String>,
    pub tls_mode: TlsMode,
    /// So that a runaway query cannot hang the tool.
    pub statement_timeout_seconds: u32,
    /// None leaves the server's own. Put into SQL as it is, so it is not for
    /// text from outside.
    pub search_path: Option<&'static str>,
}

/// The password in `docker/docker-compose.yml`, for that throwaway container.
pub const TEST_PASSWORD: &str = "loblolly";

impl ConnectionSettings {
    /// The container in `docker/`.
    pub fn test_database() -> Self {
        Self {
            host: "localhost".into(),
            port: 55432,
            database: "loblolly".into(),
            username: "loblolly".into(),
            password: Some(TEST_PASSWORD.into()),
            tls_mode: TlsMode::Disable,
            statement_timeout_seconds: 60,
            search_path: Some("shop, public"),
        }
    }

    pub fn display_target(&self) -> String {
        format!("{}:{}/{}", self.host, self.port, self.database)
    }
}

/// Leaves the password out, so that logging one of these is harmless.
impl std::fmt::Debug for ConnectionSettings {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "{}@{} ({:?})",
            self.username,
            self.display_target(),
            self.tls_mode
        )
    }
}
