//! What a command line asks to look at, as a list of queries and plans.

use crate::args::Args;
use loblolly_engine::audit::{self, QueryReport};
use loblolly_engine::sql::{statements, Statement};
use std::collections::HashSet;
use std::io::{self, Read};
use std::path::{Path, PathBuf};

pub struct Source {
    pub name: String,
    pub kind: Kind,
}

pub enum Kind {
    /// EXPLAIN's JSON.
    Plan(String),
    Query(Statement),
    /// From a report saved before.
    Report(Box<QueryReport>),
}

/// The error is a file that could not be read or that has nothing in it.
pub fn sources(args: &Args) -> Result<Vec<Source>, String> {
    if let Some(sql) = &args.command {
        return Ok(queries("query", sql));
    }
    let from_stdin = ["-".to_string()];
    let (paths, extension) = match (&args.file[..], &args.plan[..]) {
        ([], []) => (&from_stdin[..], "json"),
        ([], plans) => (plans, "json"),
        (files, _) => (files, "sql"),
    };
    let mut files = Vec::new();
    for path in paths {
        files.extend(expanded(path, extension)?);
    }

    // The name of a file is enough, unless two in different places share one.
    let mut seen = HashSet::new();
    let are_distinct = files.iter().all(|path| seen.insert(short_name(path)));
    let mut sources = Vec::new();
    for path in &files {
        let name = if are_distinct {
            short_name(path)
        } else {
            path.display().to_string()
        };
        let text = contents(path)?;
        if extension == "sql" {
            sources.extend(queries(&name, &text));
        } else if audit::is_audit(&text) {
            let reports = audit::read(&text).map_err(|error| format!("{name}: {error}"))?;
            sources.extend(reports.into_iter().map(|report| Source {
                name: report.name.clone(),
                kind: Kind::Report(Box::new(report)),
            }));
        } else {
            sources.push(Source {
                name,
                kind: Kind::Plan(text),
            });
        }
    }
    if sources.is_empty() {
        return Err("There is nothing in there to look at.".into());
    }
    Ok(sources)
}

/// The statements in a text, each by its own name, or by where it came from and its
/// place in there.
fn queries(origin: &str, text: &str) -> Vec<Source> {
    let statements = statements(text);
    let is_alone = statements.len() == 1;
    let named = statements
        .into_iter()
        .enumerate()
        .map(|(index, statement)| {
            let place = || match is_alone {
                true => origin.to_string(),
                false => format!("{origin}#{}", index + 1),
            };
            Source {
                name: statement.name.clone().unwrap_or_else(place),
                kind: Kind::Query(statement),
            }
        });
    named.collect()
}

/// A file as it is, or the files with this extension in a directory.
fn expanded(path: &str, extension: &str) -> Result<Vec<PathBuf>, String> {
    let directory = Path::new(path);
    if path == "-" || !directory.is_dir() {
        return Ok(vec![path.into()]);
    }
    let unreadable = |error: io::Error| format!("{path} could not be read: {error}");
    let mut files = Vec::new();
    for entry in std::fs::read_dir(directory).map_err(unreadable)? {
        let file = entry.map_err(unreadable)?.path();
        if file.is_file() && file.extension().is_some_and(|it| it == extension) {
            files.push(file);
        }
    }
    files.sort();
    if files.is_empty() {
        return Err(format!("{path} has no .{extension} files in it."));
    }
    Ok(files)
}

fn short_name(path: &Path) -> String {
    if path == Path::new("-") {
        return "stdin".into();
    }
    let name = path.file_name().unwrap_or(path.as_os_str());
    name.to_string_lossy().into_owned()
}

/// A file, or standard input for `-`.
pub fn contents(path: &Path) -> Result<String, String> {
    let mut bytes = Vec::new();
    let read = if path == Path::new("-") {
        io::stdin().read_to_end(&mut bytes).map(|_| ())
    } else {
        std::fs::read(path).map(|read| bytes = read)
    };
    read.map_err(|error| format!("{} could not be read: {error}", path.display()))?;
    Ok(String::from_utf8_lossy(&bytes).into_owned())
}
