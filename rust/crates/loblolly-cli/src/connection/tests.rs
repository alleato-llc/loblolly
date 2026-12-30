use super::*;
use clap::Parser;

fn connect(arguments: &[&str], environment: &[(&str, &str)]) -> Result<ConnectionSettings, String> {
    let args = Args::try_parse_from([&["loblolly"], arguments].concat()).unwrap();
    settings(&args, |name| {
        environment
            .iter()
            .find(|(key, _)| *key == name)
            .map(|(_, value)| value.to_string())
    })
}

#[test]
fn options_beat_the_url_which_beats_the_environment() {
    let url = "postgres://url:se%40cret@url.example:6000/urldb?channel_binding=x&sslmode=require";
    let settings = connect(
        &["-d", url, "-p", "7000"],
        &[
            ("PGHOST", "env.example"),
            ("PGPORT", "1"),
            ("PGUSER", "env"),
            ("PGPASSWORD", "env"),
        ],
    )
    .unwrap();
    assert_eq!(settings.display_target(), "url.example:7000/urldb");
    assert_eq!(settings.username, "url");
    assert_eq!(settings.tls_mode, TlsMode::Require);
    assert_eq!(settings.password.as_deref(), Some("se@cret"));
}

#[test]
fn environment_and_defaults() {
    let environment = [
        ("PGHOST", "h"),
        ("PGUSER", "u"),
        ("PGPASSWORD", "p"),
        ("USER", "me"),
    ];
    let settings = connect(&[], &environment).unwrap();
    assert_eq!(settings.display_target(), "h:5432/u");
    assert_eq!(settings.password.as_deref(), Some("p"));

    let bare = connect(&[], &[("USER", "me"), ("PGHOST", "")]).unwrap();
    assert_eq!(bare.display_target(), "localhost:5432/me");
    assert_eq!(bare.tls_mode, TlsMode::Prefer);
    assert_eq!(bare.password, None);
    // Only the test database gets its schema put on the path.
    assert_eq!(bare.search_path, None);
}

#[test]
fn urls() {
    let target = |url| {
        connect(&["-d", url], &[("USER", "me")])
            .unwrap()
            .display_target()
    };
    assert_eq!(target("postgresql://h"), "h:5432/me");
    assert_eq!(target("postgres://u@h/"), "h:5432/u");
    assert_eq!(target("postgres://u@[::1]:6000/d"), "::1:6000/d");
    assert_eq!(target("postgres:///d"), "localhost:5432/d");
    assert_eq!(target("postgres:///d?host=/tmp"), "/tmp:5432/d");
    assert_eq!(target("postgres://%2Ftmp/d"), "/tmp:5432/d");
    // Not a URL, so a name.
    assert_eq!(target("shop"), "localhost:5432/shop");
}

#[test]
fn the_session() {
    let arguments = ["--role", "api", "--set", "app.tenant=7", "--set", "a.b=c=d"];
    for with in [&arguments[..], &[&arguments[..], &["--test-db"]].concat()] {
        let settings = connect(with, &[("USER", "me")]).unwrap();
        assert_eq!(settings.role.as_deref(), Some("api"));
        let expected = [("app.tenant", "7"), ("a.b", "c=d")];
        let expected = expected.map(|(name, value)| (name.into(), value.into()));
        assert_eq!(settings.session_settings, expected);
    }
}

#[test]
fn mistakes() {
    for arguments in [
        ["-p", "99999"],
        ["-p", "0"],
        ["-p", "x"],
        ["--set", "novalue"],
        ["--set", "=x"],
        ["-d", "postgres://h/d?sslmode=maybe"],
        ["-d", "postgres://h/%zz"],
        ["-d", "postgres://[::1/d"],
    ] {
        assert!(
            connect(&arguments, &[("USER", "me")]).is_err(),
            "{arguments:?}"
        );
    }
}

#[test]
fn the_password_is_not_in_the_debug_output() {
    assert!(!format!(
        "{:?}",
        connect(&[], &[("PGUSER", "u"), ("PGPASSWORD", "hush")])
    )
    .contains("hush"));
}
