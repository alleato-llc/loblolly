//! The list for whichever view is open.

use super::explorer::{Explorer, View};
use super::theme::Theme;
use crate::text::{clean, fit, tree_prefixes, width};
use loblolly_engine::format::{duration, share};
use ratatui::style::Style;
use ratatui::text::{Line, Span};

pub fn title(explorer: &Explorer) -> &'static str {
    match explorer.view {
        View::Nodes if explorer.is_slowest_first => "Plan, slowest first",
        View::Nodes => "Plan",
        View::Stages => "Stages, in the order they finish",
        View::Pipeline => "From text to rows",
        View::Findings => "Findings",
    }
}

pub fn lines(explorer: &Explorer, theme: &Theme, columns: usize) -> Vec<Line<'static>> {
    let list = Rows {
        explorer,
        theme,
        columns,
    };
    match explorer.view {
        View::Nodes => list.nodes(),
        View::Stages => list.stages(),
        View::Pipeline => list.steps(),
        View::Findings => list.findings(),
    }
}

struct Rows<'a> {
    explorer: &'a Explorer<'a>,
    theme: &'a Theme,
    columns: usize,
}

/// The figures at the end of a row.
struct Figures {
    share: Option<f64>,
    /// The share that fills the bar. Bars are compared with each other, since at
    /// true scale most would be stubs.
    full: f64,
    time: Option<f64>,
}

impl Rows<'_> {
    fn nodes(&self) -> Vec<Line<'static>> {
        let (plan, theme) = (self.explorer.plan, self.theme);
        let document = &plan.document;
        let nodes = || self.explorer.rows.iter().map(|&id| &document.nodes[id]);
        let depths: Vec<usize> = nodes()
            .map(|node| {
                if self.explorer.is_slowest_first {
                    0
                } else {
                    node.depth
                }
            })
            .collect();
        let full = nodes()
            .map(|node| document.impact(node))
            .fold(0.0, f64::max);
        nodes()
            .zip(tree_prefixes(&depths))
            .map(|(node, prefix)| {
                let title = if document.is_trivial(node) {
                    theme.secondary()
                } else {
                    theme.strong()
                };
                let mut name = vec![(prefix, theme.border()), (node.title(), title)];
                if let Some(severity) = plan.worst_severity_on(node.id) {
                    name.push((" ●".into(), theme.severity(severity)));
                }
                if let Some(subject) = node.subject() {
                    name.push((format!(" {subject}"), theme.accent()));
                }
                let figures = Figures {
                    share: Some(document.impact(node)),
                    full,
                    time: node.metrics.exclusive_time,
                };
                self.row(name, &figures)
            })
            .collect()
    }

    fn stages(&self) -> Vec<Line<'static>> {
        let theme = self.theme;
        let stages = &self.explorer.plan.stages;
        let full = stages.iter().map(|stage| stage.share).fold(0.0, f64::max);
        stages
            .iter()
            .map(|stage| {
                let title = if stage.was_executed {
                    theme.strong()
                } else {
                    theme.faint()
                };
                let name = vec![
                    (format!("{:>2}  ", stage.number), theme.faint()),
                    (stage.title.clone(), title),
                ];
                let figures = Figures {
                    share: Some(stage.share),
                    full,
                    time: stage.work,
                };
                self.row(name, &figures)
            })
            .collect()
    }

    fn steps(&self) -> Vec<Line<'static>> {
        let pipeline = &self.explorer.plan.pipeline;
        let shares = pipeline
            .entries
            .iter()
            .map(|&(_, time)| pipeline.share(time));
        let full = shares.fold(0.0, f64::max);
        pipeline
            .entries
            .iter()
            .map(|&(step, time)| {
                let style = if time.is_some() {
                    self.theme.strong()
                } else {
                    self.theme.faint()
                };
                let share = time.map(|_| pipeline.share(time));
                self.row(
                    vec![(step.label().into(), style)],
                    &Figures { share, full, time },
                )
            })
            .collect()
    }

    fn findings(&self) -> Vec<Line<'static>> {
        let findings = &self.explorer.plan.findings;
        if findings.is_empty() {
            return vec![Line::styled("Nothing to report.", self.theme.good())];
        }
        findings
            .iter()
            .map(|finding| {
                Line::from(vec![
                    Span::styled("● ", self.theme.severity(finding.severity)),
                    Span::styled(clean(&finding.title), self.theme.strong()),
                ])
            })
            .collect()
    }

    /// A name, then a bar and figures in columns. The name gives way when there
    /// is not room for both; the figures never do.
    fn row(&self, name: Vec<(String, Style)>, figures: &Figures) -> Line<'static> {
        let bar = if self.columns >= 60 { 10 } else { 0 };
        let numbers = format!(
            " {:>5} {:>8} ",
            figures.share.map(share).unwrap_or_default(),
            duration(figures.time)
        );
        // One goes to the mark beside the selected row.
        let room = self.columns.saturating_sub(1 + bar + width(&numbers));

        let mut spans = Vec::new();
        let mut left = room;
        for (text, style) in name {
            // One short, so that a long name never touches the bar.
            let text = clean(&text);
            let text = fit(&text, left.saturating_sub(1)).to_string();
            left -= width(&text);
            spans.push(Span::styled(text, style));
        }
        spans.push(Span::styled(" ".repeat(left), self.theme.base()));
        if bar > 0 {
            let part = figures.share.unwrap_or(0.0);
            let fraction = if figures.full > 0.0 {
                part / figures.full
            } else {
                0.0
            };
            let filled = ((fraction * bar as f64).round() as usize).min(bar);
            spans.push(Span::styled("█".repeat(filled), self.theme.heat(part)));
            spans.push(Span::styled("░".repeat(bar - filled), self.theme.border()));
        }
        spans.push(Span::styled(numbers, self.theme.secondary()));
        Line::from(spans)
    }
}
