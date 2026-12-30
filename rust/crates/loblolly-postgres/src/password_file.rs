//! The password file that `psql` reads, `~/.pgpass`.

use crate::ConnectionSettings;
use std::path::{Path, PathBuf};

/// The password saved for a connection, if there is one. The error says why a file
/// that is there was not read, for telling the user: the server only says that a
/// password is missing.
pub fn saved_password(
    settings: &ConnectionSettings,
    environment: impl Fn(&str) -> Option<String>,
) -> Result<Option<String>, String> {
    let Some(path) = location(environment) else {
        return Ok(None);
    };
    if !path.is_file() {
        return Ok(None);
    }
    if is_open_to_others(&path) {
        return Err(format!(
            "{} was not used, because others can read it. Run chmod 600 on it.",
            path.display()
        ));
    }
    match std::fs::read(&path) {
        Ok(bytes) => Ok(find(&String::from_utf8_lossy(&bytes), settings)),
        Err(error) => Err(format!("{} could not be read: {error}", path.display())),
    }
}

fn location(environment: impl Fn(&str) -> Option<String>) -> Option<PathBuf> {
    let set = |name| environment(name).filter(|value: &String| !value.is_empty());
    if let Some(path) = set("PGPASSFILE") {
        return Some(path.into());
    }
    if cfg!(windows) {
        return Some(PathBuf::from(set("APPDATA")?).join("postgresql/pgpass.conf"));
    }
    Some(PathBuf::from(set("HOME")?).join(".pgpass"))
}

/// Postgres will not read such a file either.
#[cfg(unix)]
fn is_open_to_others(path: &Path) -> bool {
    use std::os::unix::fs::PermissionsExt;
    std::fs::metadata(path).is_ok_and(|it| it.permissions().mode() & 0o077 != 0)
}

#[cfg(not(unix))]
fn is_open_to_others(_: &Path) -> bool {
    false
}

/// The password on the first line that matches. Each is
/// `host:port:database:user:password`, where `*` matches anything and a backslash
/// goes before a colon or a backslash that is meant as itself.
pub(crate) fn find(file: &str, settings: &ConnectionSettings) -> Option<String> {
    let port = settings.port.to_string();
    // A socket in the usual place goes by this name, as in libpq.
    let host = match settings.host.as_str() {
        "/tmp" | "/var/run/postgresql" | "/run/postgresql" => "localhost",
        host => host,
    };
    let wanted = [host, &port, &settings.database, &settings.username];
    file.lines()
        .filter(|line| !line.starts_with('#'))
        .find_map(|line| {
            let mut rest = line;
            for wanted in wanted {
                let (field, after) = field(rest)?;
                if field != "*" && unescaped(field) != wanted {
                    return None;
                }
                rest = after;
            }
            // An unescaped colon ends the password too.
            let password = field(rest).map_or(rest, |(password, _)| password);
            (!password.is_empty()).then(|| unescaped(password))
        })
}

/// Up to the next colon that is not escaped, and what is after it.
fn field(text: &str) -> Option<(&str, &str)> {
    let mut is_escaped = false;
    for (index, character) in text.char_indices() {
        match character {
            _ if is_escaped => is_escaped = false,
            '\\' => is_escaped = true,
            ':' => return Some((&text[..index], &text[index + 1..])),
            _ => {}
        }
    }
    None
}

fn unescaped(text: &str) -> String {
    let mut output = String::new();
    let mut characters = text.chars();
    while let Some(character) = characters.next() {
        output.push(match character {
            '\\' => characters.next().unwrap_or('\\'),
            other => other,
        });
    }
    output
}

#[cfg(test)]
mod tests;
