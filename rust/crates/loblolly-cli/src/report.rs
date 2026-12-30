use crate::args::Section;
use crate::plan::{node_name, step_time};
use crate::text::{clean, tree_prefixes, wrap};
use loblolly_engine::format::{duration, factor, rows, share};
use loblolly_engine::Plan;
use loblolly_engine::{PlanStage, Severity};

/// A plan as text: what `EXPLAIN` says, with the parts that decide something
/// first and the parts that do not left out.
pub struct Report<'a> {
    pub plan: &'a Plan,
    pub style: Style,
}

/// How text is laid out and colored.
#[derive(Clone, Copy)]
pub struct Style {
    pub width: usize,
    pub color: bool,
}

/// How a piece of text is colored, as the terminal's code for it.
#[derive(Clone, Copy)]
pub struct Ink(&'static str);

pub const PLAIN: Ink = Ink("");
pub const HEADING: Ink = Ink("1");
pub const FAINT: Ink = Ink("2");
pub const GOOD: Ink = Ink("32");
pub const MILD: Ink = Ink("36");

impl From<Severity> for Ink {
    fn from(severity: Severity) -> Self {
        match severity {
            Severity::Info => PLAIN,
            Severity::Low => MILD,
            Severity::Moderate => Ink("33"),
            Severity::High => Ink("31"),
            Severity::Critical => Ink("1;31"),
        }
    }
}

impl Report<'_> {
    pub fn text(&self, sections: &[Section]) -> String {
        let sections: Vec<String> = sections
            .iter()
            .map(|section| match section {
                Section::Summary => self.summary(),
                Section::Pipeline => self.pipeline(),
                Section::Plan => self.tree(),
                Section::Stages => self.stages(),
                Section::Findings => self.findings(),
            })
            .map(|lines| lines.join("\n"))
            .collect();
        let mut text = sections.join("\n\n");
        if let Some(note) = self.plan.document.rules.note() {
            text += "\n\n";
            text += &self.wrapped(&note, FAINT, 0).join("\n");
        }
        text
    }

    // --- Sections, as lines ---

    fn summary(&self) -> Vec<String> {
        let summary = &self.plan.summary;
        let mut lines = vec![self.ink(&summary.headline, HEADING)];
        lines.extend(self.wrapped(summary.verdict, summary.verdict_severity.into(), 0));
        lines
    }

    fn pipeline(&self) -> Vec<String> {
        let pipeline = &self.plan.pipeline;
        let steps: Vec<String> = pipeline
            .entries
            .iter()
            .map(|&(step, time)| format!("{} {}", step.name(), step_time(step, time, self.plan)))
            .collect();
        let mut lines = vec![self.ink("PIPELINE", HEADING)];
        lines.extend(self.wrapped(&steps.join(" → "), PLAIN, 0));
        lines.extend(self.wrapped(&pipeline.note, FAINT, 0));
        lines
    }

    fn tree(&self) -> Vec<String> {
        let document = &self.plan.document;
        let measured = document.has_actuals();
        let depths: Vec<usize> = document.nodes.iter().map(|node| node.depth).collect();
        let columns = if measured {
            " work      time    rows  node"
        } else {
            " cost    rows  node"
        };
        let mut lines = vec![self.ink("PLAN", HEADING), self.ink(columns, FAINT)];

        for (node, prefix) in document.nodes.iter().zip(tree_prefixes(&depths)) {
            let metrics = &node.metrics;
            let part = share(document.impact(node));
            let figures = if measured {
                let time = duration(metrics.exclusive_time);
                format!(
                    "{part:>5}  {time:>8}  {:>6}  ",
                    rows(metrics.total_actual_rows)
                )
            } else {
                format!("{part:>5}  {:>6}  ", rows(metrics.plan_rows))
            };
            let (figure_ink, title_ink) = if document.is_trivial(node) {
                (FAINT, PLAIN)
            } else {
                (PLAIN, HEADING)
            };

            let mut line = self.ink(&figures, figure_ink)
                + &self.ink(&prefix, FAINT)
                + &self.ink(&node.title(), title_ink);
            if let Some(subject) = node.subject() {
                line += " ";
                line += &self.ink(&subject, MILD);
            }
            if !metrics.was_executed() {
                line += &self.ink("  never ran", FAINT);
            }
            if let (Some(severity), Some(off)) =
                (document.estimate_severity(node), metrics.estimation_factor)
            {
                let direction = if metrics.estimate_was_low {
                    "low"
                } else {
                    "high"
                };
                let text = format!("  estimate {} too {direction}", factor(off));
                line += &self.ink(&text, severity.into());
            }
            lines.push(line);
        }
        lines
    }

    fn stages(&self) -> Vec<String> {
        let digits = self.plan.stages.len().to_string().len();
        let mut lines = vec![self.ink("STAGES", HEADING)];
        for stage in &self.plan.stages {
            lines.push(format!(
                "{:>digits$}  {}  {}",
                stage.number,
                self.ink(&stage.title, HEADING),
                stage_figures(stage)
            ));
            // From the bottom up, which is the way rows move.
            let members: Vec<String> = stage
                .node_ids
                .iter()
                .rev()
                .map(|&id| &self.plan.document.nodes[id])
                .map(node_name)
                .collect();
            lines.extend(self.wrapped(&members.join(", "), FAINT, digits + 2));
        }
        lines
    }

    fn findings(&self) -> Vec<String> {
        let mut lines = vec![self.ink("FINDINGS", HEADING)];
        if self.plan.findings.is_empty() {
            lines.push("None.".into());
        }
        for finding in &self.plan.findings {
            lines.push(format!(
                "{}  {}",
                self.ink(finding.severity.label(), finding.severity.into()),
                self.ink(&finding.title, HEADING)
            ));
            lines.extend(self.wrapped(&finding.detail, PLAIN, 2));
            if let Some(advice) = &finding.recommendation {
                lines.extend(self.wrapped(&format!("Try: {advice}"), GOOD, 2));
            }
            if let Some(index) = &finding.suggested_index {
                // On a line of its own however long, to be copied.
                lines.push(self.ink(&format!("  Index: {index}"), GOOD));
            }
        }
        lines
    }

    fn wrapped(&self, text: &str, ink: Ink, indent: usize) -> Vec<String> {
        self.style.wrapped(text, ink, indent)
    }

    fn ink(&self, text: &str, ink: Ink) -> String {
        self.style.ink(text, ink)
    }
}

impl Style {
    pub fn wrapped(&self, text: &str, ink: Ink, indent: usize) -> Vec<String> {
        wrap(text, self.width.saturating_sub(indent).max(20))
            .iter()
            .map(|line| " ".repeat(indent) + &self.ink(line, ink))
            .collect()
    }

    pub fn clean(&self, text: &str) -> String {
        clean(text)
    }

    pub fn ink(&self, text: &str, Ink(code): Ink) -> String {
        let text = clean(text);
        if self.color && !code.is_empty() {
            format!("\u{1b}[{code}m{text}\u{1b}[0m")
        } else {
            text
        }
    }
}

pub fn stage_figures(stage: &PlanStage) -> String {
    if !stage.was_executed {
        return "never ran".into();
    }
    let mut parts = vec![share(stage.share)];
    parts.extend(stage.work.map(duration));
    parts.extend(stage.rows.map(|count| format!("{} rows", rows(count))));
    parts.extend(
        stage
            .repeats
            .map(|count| format!("ran {} times", rows(count))),
    );
    parts.join(", ")
}
