//! Many queries as text: a line for each with what was found on it, and what changed
//! since an earlier run.

use crate::report::{Style, FAINT, GOOD, HEADING, PLAIN};
use loblolly_engine::audit::{Comparison, FindingReport, Pair, QueryReport};
use loblolly_engine::format::{duration, rows};
use loblolly_engine::{ForeignKey, Severity};

impl Style {
    pub fn batch(&self, reports: &[QueryReport]) -> String {
        let count = |is: fn(&&QueryReport) -> bool| reports.iter().filter(is).count();
        let failed = count(|report| report.error.is_some());
        let mut title = format!(
            "{}, {} with findings",
            counted(reports.len(), "query", "queries"),
            count(|report| report.severity().is_some())
        );
        if failed > 0 {
            title += &format!(", {failed} failed");
        }
        let mut lines = vec![
            self.ink(&title, HEADING),
            self.ink("worst        pages      time  query", FAINT),
        ];
        for report in reports.iter().filter(|report| report.error.is_none()) {
            let worst = report.severity();
            let label = format!("{:<8}", worst.map_or("—", Severity::label));
            lines.push(format!(
                "{}  {:>8}  {:>8}  {}",
                self.ink(&label, worst.map_or(FAINT, Into::into)),
                rows(report.pages),
                duration(report.execution_ms),
                self.ink(&report.name, HEADING)
            ));
            lines.extend(self.problems(&report.findings, 2));
            for nested in report.nested.iter().filter(|it| it.severity().is_some()) {
                lines.push(self.ink(&format!("  in a function: {}", nested.name), FAINT));
                lines.extend(self.problems(&nested.findings, 4));
            }
        }
        if failed > 0 {
            lines.extend([String::new(), self.ink("FAILED", HEADING)]);
        }
        for report in reports {
            if let Some(error) = &report.error {
                lines.push(self.ink(&report.name, HEADING));
                lines.extend(self.wrapped(error, Severity::High.into(), 2));
            }
        }
        lines.join("\n")
    }

    /// The statements that functions ran for one query.
    pub fn nested(&self, reports: &[QueryReport]) -> String {
        let mut lines = vec![self.ink("INSIDE FUNCTIONS", HEADING)];
        if reports.is_empty() {
            lines.push("None that the server reported.".into());
        }
        for report in reports {
            let times = match report.calls {
                calls if calls > 1.0 => format!(", ran {} times", rows(calls)),
                _ => String::new(),
            };
            lines.push(format!(
                "{}, {} pages{times}",
                duration(report.execution_ms),
                rows(report.pages)
            ));
            lines.extend(self.wrapped(&report.name, FAINT, 2));
            lines.extend(self.problems(&report.findings, 2));
        }
        lines.join("\n")
    }

    pub fn comparison(&self, comparison: &Comparison) -> String {
        let pairs = &comparison.pairs;
        let fixed: usize = pairs.iter().map(|pair| pair.fixed.len()).sum();
        let added: usize = pairs.iter().map(|pair| pair.added.len()).sum();
        let title = format!(
            "{} compared: {} fixed, {added} new",
            counted(pairs.len(), "query", "queries"),
            counted(fixed, "finding", "findings")
        );
        let mut lines = vec![self.ink(&title, HEADING)];
        for pair in pairs {
            lines.push(self.ink(&pair.after.name, HEADING));
            lines.extend(self.pair(pair));
        }
        for (title, names) in [
            ("Only in the earlier run", &comparison.gone),
            ("Only in this run", &comparison.new),
        ] {
            if !names.is_empty() {
                lines.extend(self.wrapped(&format!("{title}: {}.", names.join(", ")), FAINT, 0));
            }
        }
        lines.join("\n")
    }

    fn pair(&self, pair: &Pair) -> Vec<String> {
        let (before, after) = (&pair.before, &pair.after);
        let errors = [("before", &before.error), ("now", &after.error)];
        let failed = errors.iter().filter_map(|(when, error)| {
            let error = error.as_ref()?;
            Some(self.wrapped(&format!("Failed {when}: {error}"), Severity::High.into(), 2))
        });
        let mut lines: Vec<String> = failed.flatten().collect();
        if !lines.is_empty() {
            return lines;
        }
        lines.push(format!(
            "  pages {} → {}{}",
            rows(before.pages),
            rows(after.pages),
            change(before.pages, after.pages)
        ));
        lines.push(format!(
            "  time {} → {}{}",
            duration(before.execution_ms),
            duration(after.execution_ms),
            change(before.execution_ms, after.execution_ms)
        ));
        for finding in &pair.fixed {
            lines.push(format!(
                "  {}  {}",
                self.ink("Fixed", GOOD),
                self.clean(&finding.title)
            ));
        }
        for finding in &pair.added {
            let new = self.ink("New", finding.severity.into());
            lines.push(format!("  {new}  {}", self.clean(&finding.title)));
            lines.extend(self.index(finding, 4));
        }
        lines
    }

    pub fn foreign_keys(&self, keys: &[ForeignKey]) -> String {
        let mut lines = vec![self.ink("FOREIGN KEYS WITH NO INDEX", HEADING)];
        if keys.is_empty() {
            lines.push("None.".into());
        }
        for key in keys {
            lines.push(format!(
                "{}  {} rows",
                self.ink(&key.table, HEADING),
                rows(key.rows)
            ));
            let detail = format!("{} refers to {}.", key.name, key.references);
            lines.extend(self.wrapped(&detail, PLAIN, 2));
            lines.push(self.ink(&format!("  Index: {}", key.index()), GOOD));
        }
        lines.join("\n")
    }

    /// Only what is wrong, by its title: what to do about each is a run of that query
    /// alone away.
    fn problems(&self, findings: &[FindingReport], indent: usize) -> Vec<String> {
        let margin = " ".repeat(indent);
        let mut lines = Vec::new();
        for finding in findings.iter().filter(|finding| finding.is_problem()) {
            let label = self.ink(finding.severity.label(), finding.severity.into());
            lines.push(format!("{margin}{label}  {}", self.clean(&finding.title)));
            lines.extend(self.index(finding, indent + 2));
        }
        lines
    }

    fn index(&self, finding: &FindingReport, indent: usize) -> Option<String> {
        let index = finding.index.as_ref()?;
        Some(self.ink(&format!("{}Index: {index}", " ".repeat(indent)), GOOD))
    }
}

fn counted(count: usize, one: &str, many: &str) -> String {
    format!("{count} {}", if count == 1 { one } else { many })
}

/// ` (-42%)`, or nothing when there is nothing to take a share of.
fn change(before: Option<f64>, after: Option<f64>) -> String {
    let (Some(before), Some(after)) = (before, after) else {
        return String::new();
    };
    if before <= 0.0 {
        return String::new();
    }
    let percent = ((after - before) / before * 100.0).round();
    if percent == 0.0 {
        return " (the same)".into();
    }
    format!(" ({percent:+.0}%)")
}
