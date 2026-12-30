//! What the plan means: as a whole, what is wrong with it, and node by node.

use super::{dot, nothing_yet, pane, View, MONO};
use crate::app::{App, Loaded, Message, Tab, FIELDS_SECTION, SETTINGS_SECTION};
use crate::theme::color;
use iced::widget::{column, container, mouse_area, row, scrollable, Column, Space};
use iced::{mouse, Alignment, Color, Length};
use loblolly_engine::analysis::{metrics, node_guide};
use loblolly_engine::palette::Palette;
use loblolly_engine::{Diagnostic, Metric, Plan, PlanNode, Severity, Stat};
use rime::typography::{heading, text};
use rime::widgets::{disclosure, pill, segmented, tooltip, TooltipPosition};

pub fn view<'a>(app: &'a App, palette: &Palette) -> View<'a> {
    const TITLE: &str = "Analysis";
    let Some(loaded) = &app.loaded else {
        let line = "What the plan means will be explained here.";
        return pane(TITLE, "", nothing_yet(palette, line));
    };
    let findings = format!("Findings {}", loaded.plan.findings.len());
    let tabs = segmented(
        &[
            ("Summary", Tab::Summary),
            (&findings, Tab::Findings),
            ("Node", Tab::Node),
        ],
        app.tab,
        Message::Tab,
    );
    let sheet = Sheet {
        app,
        plan: &loaded.plan,
        palette,
    };
    let content = match app.tab {
        Tab::Summary => sheet.summary(loaded),
        Tab::Findings => match app.rules_note() {
            Some(note) => {
                let note = text(note).size(11).color(sheet.tertiary());
                column![sheet.findings(), note].spacing(14).into()
            }
            None => sheet.findings(),
        },
        Tab::Node => match app.selected {
            Some(id) => sheet.node(&loaded.plan.document.nodes[id]),
            None => {
                let line =
                    "Click a node in the graph, or a table in the query: its alias, if it has one.";
                return pane(TITLE, tabs, nothing_yet(palette, line));
            }
        },
    };
    // Room on the right for the scrollbar, which is drawn over the content.
    let content = container(content)
        .padding(iced::Padding::from(14).right(22))
        .width(Length::Fill);
    pane(TITLE, tabs, scrollable(content).height(Length::Fill))
}

struct Sheet<'a, 'p> {
    app: &'a App,
    plan: &'a Plan,
    palette: &'p Palette,
}

impl<'a> Sheet<'a, '_> {
    fn primary(&self) -> Color {
        color(self.palette.text_primary())
    }

    fn secondary(&self) -> Color {
        color(self.palette.text_secondary())
    }

    fn tertiary(&self) -> Color {
        color(self.palette.text_tertiary())
    }

    fn severity(&self, severity: Severity) -> Color {
        color(self.palette.severity(severity))
    }

    /// A part that can be folded away, and stays so for every plan and node.
    fn section(
        &self,
        title: &'static str,
        count: Option<usize>,
        content: impl Into<View<'a>>,
    ) -> View<'a> {
        let is_open = self.app.is_open(title);
        let content = container(content).padding([4, 0]);
        let section = disclosure(title, is_open, Message::Fold(title), content);
        match count {
            Some(count) => section
                .trailing(text(count.to_string()).size(11).color(self.tertiary()))
                .into(),
            None => section.into(),
        }
    }

    // --- Summary ---

    fn summary(&self, loaded: &'a Loaded) -> View<'a> {
        let summary = &self.plan.summary;
        let verdict = row![
            container(dot(self.severity(summary.verdict_severity), 8.0)).padding([5, 0]),
            text(summary.verdict).size(13).color(self.secondary()),
        ]
        .spacing(8);
        let mut content = column![
            heading(summary.headline.as_str())
                .size(18)
                .color(self.primary()),
            verdict,
            self.section("At a glance", None, self.stats(&summary.stats)),
        ];
        if loaded.was_rolled_back {
            content = content.push(
                text("Ran inside a transaction that was rolled back: no data was changed.")
                    .size(12)
                    .color(self.severity(Severity::Low)),
            );
        }
        let paragraphs = summary.paragraphs.iter();
        let paragraphs = paragraphs.map(|words| {
            text(words.as_str())
                .size(13)
                .color(self.primary())
                .line_height(1.45)
                .into()
        });
        content = content.push(self.section(
            "What happened",
            None,
            Column::with_children(paragraphs).spacing(11),
        ));
        let settings = &self.plan.document.settings;
        if !settings.is_empty() {
            let rows = settings
                .iter()
                .map(|(name, value)| self.pair(name, value.clone(), self.primary()));
            let rows = Column::with_children(rows).spacing(3);
            content = content.push(self.section(SETTINGS_SECTION, Some(settings.len()), rows));
        }
        content.spacing(12).into()
    }

    fn stats(&self, stats: &'a [Stat]) -> View<'a> {
        let rows = stats.chunks(2).map(|pair| {
            let tiles = pair.iter().map(|stat| self.tile(stat));
            let mut tiles: Vec<View<'a>> = tiles.collect();
            if tiles.len() == 1 {
                tiles.push(Space::new().width(Length::Fill).into());
            }
            iced::widget::Row::with_children(tiles).spacing(8).into()
        });
        Column::with_children(rows).spacing(8).into()
    }

    fn tile(&self, stat: &'a Stat) -> View<'a> {
        let value = match stat.severity {
            Some(severity) => self.severity(severity),
            None => self.primary(),
        };
        let caption = stat.caption.as_deref().unwrap_or(" ");
        let words = column![
            text(stat.label).size(11).color(self.tertiary()),
            rime::widgets::trimmed(stat.value.as_str(), 15.0, value).heading(),
            rime::widgets::trimmed(caption, 11.0, self.tertiary()),
        ]
        .spacing(2);
        let tile = container(words)
            .padding([7, 9])
            .width(Length::Fill)
            .style(self.inset(color(self.palette.hairline)));
        let tile = tooltip(tile, stat.explanation, TooltipPosition::Bottom);
        container(tile).width(Length::Fill).into()
    }

    /// A box a little apart from the pane it is in.
    fn inset(&self, border: Color) -> impl Fn(&iced::Theme) -> container::Style + 'static {
        let background = color(self.palette.surface.blend(self.palette.bg, 0.6));
        move |_| container::Style {
            background: Some(background.into()),
            border: iced::border::rounded(7).color(border).width(1),
            ..Default::default()
        }
    }

    // --- Findings ---

    fn findings(&self) -> View<'a> {
        let findings = &self.plan.findings;
        if findings.is_empty() {
            return column![
                heading("No findings").size(14).color(self.primary()),
                text("Nothing in this plan tripped any of the rules.")
                    .size(12)
                    .color(self.secondary()),
            ]
            .spacing(6)
            .into();
        }
        let rows = findings
            .iter()
            .enumerate()
            .map(|(index, finding)| self.finding(index, finding));
        Column::with_children(rows).spacing(8).into()
    }

    fn finding(&self, index: usize, finding: &'a Diagnostic) -> View<'a> {
        let severity = self.severity(finding.severity);
        let mut words = column![row![
            text(finding.title.as_str())
                .size(13)
                .color(self.primary())
                .width(Length::Fill),
            pill(finding.severity.label(), severity),
        ]
        .spacing(8)]
        .spacing(7);
        if self.app.expanded.contains(&index) {
            words = words.push(
                text(finding.detail.as_str())
                    .size(12)
                    .color(self.secondary()),
            );
            if let Some(advice) = &finding.recommendation {
                words = words.push(text(advice.as_str()).size(12).color(self.primary()));
            }
            if let Some(index) = &finding.suggested_index {
                words = words.push(
                    text(index.as_str())
                        .size(12)
                        .color(color(self.palette.accent)),
                );
            }
        }
        let is_about_selected = self
            .app
            .selected
            .is_some_and(|id| finding.affected_node_ids.contains(&id));
        let border = if is_about_selected {
            color(self.palette.accent)
        } else {
            color(self.palette.hairline)
        };
        let row = container(words)
            .padding(9)
            .width(Length::Fill)
            .style(self.inset(border));
        mouse_area(row)
            .on_press(Message::ExpandFinding(index))
            .interaction(mouse::Interaction::Pointer)
            .into()
    }

    // --- One node ---

    fn node(&self, node: &'a PlanNode) -> View<'a> {
        let document = &self.plan.document;
        let mut content = column![self.node_heading(node)].spacing(10);

        let guide = node_guide::explain(node);
        let beat = |title: &'static str, words: String| {
            column![
                text(title).size(11).color(self.tertiary()),
                text(words).size(12).color(self.secondary()),
            ]
            .spacing(2)
        };
        let guide = column![
            text(guide.what_it_is).size(12).color(self.primary()),
            beat("Why this was chosen", guide.why_chosen),
            beat("Watch for", guide.what_to_watch),
        ]
        .spacing(8);
        content = content.push(self.section("What this node does", None, guide));

        for (group, figures) in metrics::metrics(node, document) {
            let rows = figures.into_iter().map(|figure| self.metric(figure));
            let rows = Column::with_children(rows).spacing(3);
            content = content.push(self.section(group.title(), None, rows));
        }

        let conditions = node.conditions();
        if !conditions.is_empty() {
            let rows = conditions
                .into_iter()
                .map(|(label, words)| self.code(Some(label), words));
            let rows = Column::with_children(rows).spacing(6);
            content = content.push(self.section("Conditions", None, rows));
        }

        let findings: Vec<_> = self
            .plan
            .findings
            .iter()
            .enumerate()
            .filter(|(_, finding)| finding.affected_node_ids.contains(&node.id))
            .map(|(index, finding)| self.finding(index, finding))
            .collect();
        if !findings.is_empty() {
            let count = Some(findings.len());
            let rows = Column::with_children(findings).spacing(8);
            content = content.push(self.section("Findings on this node", count, rows));
        }

        let output = node.output();
        if !output.is_empty() {
            let words = self.code(None, output.join(", "));
            content = content.push(self.section("Output columns", None, words));
        }

        let others = metrics::other_fields(node);
        if !others.is_empty() {
            let count = Some(others.len());
            let rows = others
                .into_iter()
                .map(|(name, value)| self.pair(name, value, self.primary()));
            let rows = Column::with_children(rows).spacing(3);
            content = content.push(self.section(FIELDS_SECTION, count, rows));
        }
        content.into()
    }

    fn node_heading(&self, node: &PlanNode) -> View<'a> {
        let heat = self.palette.heat(self.plan.document.impact(node));
        let mut words = column![row![
            dot(color(heat), 10.0),
            heading(node.title()).size(17).color(self.primary()),
        ]
        .spacing(8)
        .align_y(Alignment::Center)]
        .spacing(4);
        if let Some(subject) = node.subject() {
            words = words.push(text(subject).size(12).font(MONO).color(self.secondary()));
        }
        if let Some(relationship) = &node.parent_relationship {
            let line = format!("{relationship} child of its parent");
            words = words.push(text(line).size(11).color(self.tertiary()));
        }
        words.into()
    }

    fn metric(&self, metric: Metric) -> View<'a> {
        let value = match metric.severity {
            Some(severity) => self.severity(severity),
            // True, and says nothing on this kind of node.
            None if metric.is_structural => self.tertiary(),
            None => self.primary(),
        };
        let pair = self.pair(metric.label, metric.value, value);
        let explanation = format!("{}\n\n{}", metric.source, metric.explanation);
        tooltip(pair, &explanation, TooltipPosition::Bottom)
    }

    /// A name on the left and its value on the right.
    fn pair(&self, name: &str, value: String, value_color: Color) -> View<'a> {
        row![
            text(name.to_string()).size(12).color(self.secondary()),
            text(value)
                .size(12)
                .color(value_color)
                .width(Length::Fill)
                .align_x(Alignment::End),
        ]
        .spacing(10)
        .into()
    }

    fn code(&self, label: Option<&'static str>, words: String) -> View<'a> {
        let mut lines = column![].spacing(3);
        if let Some(label) = label {
            lines = lines.push(text(label).size(11).color(self.tertiary()));
        }
        lines = lines.push(text(words).size(12).font(MONO).color(self.primary()));
        container(lines)
            .padding(8)
            .width(Length::Fill)
            .style(self.inset(color(self.palette.hairline)))
            .into()
    }
}
