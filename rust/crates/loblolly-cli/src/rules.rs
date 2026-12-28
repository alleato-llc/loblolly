//! Where the rules' settings come from.

use crate::args::Args;
use loblolly_engine::RuleSettings;
use std::io::ErrorKind;
use std::path::PathBuf;

/// The error is what is wrong with the file, in words. A mistake in it stops the
/// program: findings that are not the ones asked for are worse than none.
pub fn settings(
    args: &Args,
    environment: impl Fn(&str) -> Option<String>,
) -> Result<RuleSettings, String> {
    let (path, was_asked_for) = match &args.rules {
        _ if args.default_rules => return Ok(RuleSettings::default()),
        Some(path) => (PathBuf::from(path), true),
        None => match usual_file(environment) {
            Some(path) => (path, false),
            None => return Ok(RuleSettings::default()),
        },
    };
    let name = path.display();
    let text = match std::fs::read(&path) {
        Ok(bytes) => String::from_utf8_lossy(&bytes).into_owned(),
        Err(error) if error.kind() == ErrorKind::NotFound && !was_asked_for => {
            return Ok(RuleSettings::default())
        }
        Err(error) => return Err(format!("{name} could not be read: {error}")),
    };
    RuleSettings::from_json(&text).map_err(|mistake| {
        format!("{name}: {mistake}\nUse --default-rules to go without this file.")
    })
}

/// In `$XDG_CONFIG_HOME`, or else in `~/.config`.
fn usual_file(environment: impl Fn(&str) -> Option<String>) -> Option<PathBuf> {
    let directory = environment("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        // One that is not absolute is to be ignored, by the standard.
        .filter(|path| path.is_absolute())
        .or_else(|| Some(PathBuf::from(environment("HOME")?).join(".config")))?;
    Some(directory.join("loblolly/rules.json"))
}

#[cfg(test)]
mod tests;
