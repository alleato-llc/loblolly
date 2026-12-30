use super::*;

fn password(file: &str, host: &str) -> Option<String> {
    let settings = ConnectionSettings {
        host: host.into(),
        port: 5432,
        database: "shop".into(),
        username: "me".into(),
        ..ConnectionSettings::test_database()
    };
    find(file, &settings)
}

#[test]
fn the_first_line_that_matches_wins() {
    let file = "# db:5432:shop:me:comment\nother:5432:shop:me:no\ndb:5432:*:me:yes\n*:*:*:*:late";
    assert_eq!(password(file, "db").as_deref(), Some("yes"));
    assert_eq!(password(file, "elsewhere").as_deref(), Some("late"));
    assert_eq!(password("db:5433:shop:me:no", "db"), None);
    assert_eq!(password("db:5432:shop:me:", "db"), None);
    assert_eq!(password("nonsense", "db"), None);
}

#[test]
fn colons_and_backslashes_are_escaped() {
    assert_eq!(
        password(r"\:\:1:5432:shop:me:a\:b\\c", "::1").as_deref(),
        Some(r"a:b\c")
    );
}

#[test]
fn a_socket_in_the_usual_place_is_localhost() {
    let file = "localhost:*:*:*:usual\n/srv/pg:*:*:*:own";
    assert_eq!(password(file, "/tmp").as_deref(), Some("usual"));
    assert_eq!(password(file, "/srv/pg").as_deref(), Some("own"));
}

#[cfg(unix)]
#[test]
fn a_file_others_can_read_is_refused() {
    use std::os::unix::fs::PermissionsExt;
    let path = std::env::temp_dir().join(format!("loblolly-pgpass-{}", std::process::id()));
    std::fs::write(&path, "*:*:*:*:secret").unwrap();
    let read = |mode| {
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(mode)).unwrap();
        saved_password(&ConnectionSettings::test_database(), |name| {
            (name == "PGPASSFILE").then(|| path.to_string_lossy().into_owned())
        })
    };
    assert_eq!(read(0o600), Ok(Some("secret".into())));
    assert!(read(0o644).unwrap_err().contains("chmod 600"));
    std::fs::remove_file(&path).unwrap();
    assert_eq!(
        saved_password(&ConnectionSettings::test_database(), |_| None),
        Ok(None)
    );
}
