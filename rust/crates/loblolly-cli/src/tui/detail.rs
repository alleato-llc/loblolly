//! The right-hand pane: everything about the selected thing, as wrapped lines.

use super::explorer::{Explorer, View};
use super::theme::Theme;
use crate::plan::{node_name, step_time};
use crate::report::stage_figures;
use crate::text::{clean, fit, width, wrap};
use loblolly_engine::analysis::{metrics, node_guide};
use loblolly_engine::format::{rows, share};
use loblolly_engine::{Diagnostic, PlanNode, PlanStage, Step};
use ratatui::style::Style;
use ratatui::text::{Line, Span};

pub fn title(explorer: &Explorer) -> String {
    match explorer.view {
        View::Nodes => "Node".into(),
        View::Stages => {
            let count = explorer.plan.stages.len();
            format!("Stage {} of {count}", explorer.stage().number)
        }
        View::Pipeline => "Step".into(),
        View::Findings => "Finding".into(),
    }
}

pub fn lines(explorer: &Explorer, theme: &Theme, columns: usize) -> Vec<Line<'static>> {
    let mut page = Page {
        explorer,
        theme,
        columns,
        lines: Vec::new(),
    };
    match explorer.view {
        View::Nodes => page.node(explorer.node()),
        View::Stages => page.stage(explorer.stage()),
        View::Pipeline => page.step(explorer.step()),
        View::Findings => match explorer.finding() {
            Some(finding) => {
                page.finding(finding);
                page.blank();
                page.rules_note();
            }
            None => page.overview(),
        },
    }
    page.lines
}

struct Page<'a> {
    explorer: &'a Explorer<'a>,
    theme: &'a Theme,
    columns: usize,
    lines: Vec<Line<'static>>,
}

impl Page<'_> {
    fn node(&mut self, node: &PlanNode) {
        let (plan, theme) = (self.explorer.plan, self.theme);
        let guide = node_guide::explain(node);
        self.text(&node.title(), theme.strong());
        if let Some(subject) = node.subject() {
            self.text(&subject, theme.accent());
        }
        self.blank();
        self.text(&guide.what_it_is, theme.secondary());

        for finding in plan.findings_on(node.id) {
            self.blank();
            self.finding(finding);
        }
        for (group, metrics) in metrics::metrics(node, &plan.document) {
            self.heading(group.title());
            for metric in metrics {
                let style = match metric.severity {
                    Some(severity) => theme.severity(severity),
                    None if metric.is_structural => theme.faint(),
                    None => theme.base(),
                };
                self.pair(metric.label, &metric.value, style);
            }
        }
        let conditions = node.conditions();
        if !conditions.is_empty() {
            self.heading("Conditions");
            for (label, condition) in conditions {
                self.text(label, theme.faint());
                self.text(&condition, theme.base());
            }
        }
        if let Some(stage) = plan.stage_of(node.id).map(|index| &plan.stages[index]) {
            self.heading("Stage");
            let place = format!("{} of {}: {}", stage.number, plan.stages.len(), stage.title);
            self.text(&place, theme.base());
        }
        self.heading("Why the planner chose it");
        self.text(&guide.why_chosen, theme.secondary());
        self.heading("What to watch");
        self.text(&guide.what_to_watch, theme.secondary());
    }

    fn stage(&mut self, stage: &PlanStage) {
        let (plan, theme) = (self.explorer.plan, self.theme);
        let name = |stage: &PlanStage| format!("Stage {}: {}", stage.number, stage.title);
        self.text(&stage.title, theme.strong());
        self.text(&stage_figures(stage), theme.accent());
        self.blank();
        self.text(stage.ending.explanation(), theme.secondary());
        if let Some(repeats) = stage.repeats {
            self.blank();
            let text = format!(
                "This stage ran {} times, each time the one that uses it came back for more.",
                rows(repeats)
            );
            self.text(&text, theme.secondary());
        }
        if let Some(next) = stage.feeds {
            self.heading("Goes to");
            self.text(&name(&plan.stages[next - 1]), theme.base());
        }
        let mut sources = plan
            .stages
            .iter()
            .filter(|other| other.feeds == Some(stage.number))
            .peekable();
        if sources.peek().is_some() {
            self.heading("Comes from");
            for source in sources {
                self.text(&name(source), theme.base());
            }
        }
        self.heading("Nodes");
        for &id in &stage.node_ids {
            let node = &plan.document.nodes[id];
            self.pair(
                &node_name(node),
                &share(plan.document.impact(node)),
                theme.base(),
            );
        }
    }

    fn step(&mut self, (step, time): (Step, Option<f64>)) {
        let (plan, theme) = (self.explorer.plan, self.theme);
        self.text(step.label(), theme.strong());
        self.text(&step_time(step, time, plan), theme.accent());
        self.blank();
        self.text(step.explanation(), theme.secondary());
        self.blank();
        self.text(&plan.pipeline.note, theme.faint());
    }

    fn finding(&mut self, finding: &Diagnostic) {
        let title = format!("● {}: {}", finding.severity.label(), finding.title);
        self.text(&title, self.theme.severity(finding.severity));
        self.text(&finding.detail, self.theme.base());
        if let Some(advice) = &finding.recommendation {
            self.text(advice, self.theme.good());
        }
        if let Some(index) = &finding.suggested_index {
            self.text(index, self.theme.accent());
        }
    }

    /// For a plan with nothing wrong.
    fn overview(&mut self) {
        for paragraph in &self.explorer.plan.summary.paragraphs {
            self.text(paragraph, self.theme.secondary());
            self.blank();
        }
        self.rules_note();
    }

    /// Why the findings may not be the ones somebody else sees.
    fn rules_note(&mut self) {
        if let Some(note) = self.explorer.plan.document.rules.note() {
            self.text(&note, self.theme.faint());
        }
    }

    // --- Lines ---

    fn blank(&mut self) {
        self.lines.push(Line::default());
    }

    fn text(&mut self, text: &str, style: Style) {
        let lines = wrap(&clean(text), self.columns);
        self.lines
            .extend(lines.into_iter().map(|line| Line::styled(line, style)));
    }

    fn heading(&mut self, title: &str) {
        self.blank();
        self.text(title, self.theme.heading());
    }

    /// A label, and its value at the right-hand edge.
    fn pair(&mut self, label: &str, value: &str, style: Style) {
        let room = self.columns.saturating_sub(width(value) + 1);
        let label = clean(label);
        let label = fit(&label, room);
        let gap = " ".repeat(room - width(label) + 1);
        self.lines.push(Line::from(vec![
            Span::styled(format!("{label}{gap}"), self.theme.secondary()),
            Span::styled(value.to_string(), style),
        ]));
    }
}
