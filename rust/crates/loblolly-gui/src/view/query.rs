//! The query, with the parts the selected node answers for marked.

use super::{pane, rule, View, MONO};
use crate::app::{App, Message};
use crate::keys::shortcut;
use crate::theme::color;
use iced::widget::text_editor::Binding;
use iced::widget::{column, container};
use iced::Length;
use loblolly_engine::palette::Palette;
use loblolly_engine::sql::{tokenize, LinkRole, TokenKind};
use loblolly_engine::Severity;
use rime::widgets::code_editor::{Ink, Mark};
use rime::widgets::{code_editor, trimmed};

pub fn view<'a>(app: &'a App, palette: &Palette) -> View<'a> {
    let inks = tokenize(&app.query_text).into_iter().filter_map(|token| {
        Some(Ink {
            range: token.range,
            color: color(palette.syntax(token.kind)?),
            bold: token.kind == TokenKind::Keyword,
        })
    });
    let editor = code_editor(&app.query)
        .inks(inks.collect())
        .marks(marks(app, palette))
        .font(MONO)
        .size(12.5)
        .placeholder("Write a query")
        .on_action(Message::Edit)
        .key_binding(|press| match shortcut(&press.key, press.modifiers) {
            Some(message) => Some(Binding::Custom(message)),
            None => Binding::from_key_press(press),
        });
    let (status, status_color) = status(app, palette);
    let hairline = color(palette.hairline);
    pane(
        "Query",
        "",
        column![
            container(editor).height(Length::Fill),
            rule(hairline),
            container(trimmed(status, 11.0, status_color)).padding([5, 12]),
        ],
    )
}

/// One hue, in three strengths: strongest for the table a node reads, faintest
/// for the columns it only passes on. In the accent, because the colors of the
/// severities are taken.
fn marks(app: &App, palette: &Palette) -> Vec<Mark> {
    if app.is_query_edited() {
        return Vec::new();
    }
    let links = app.plan().and_then(|plan| plan.links.as_ref());
    let Some((links, node)) = links.zip(app.marked_node()) else {
        return Vec::new();
    };
    let ranges = links.ranges(node).iter();
    ranges
        .map(|link| Mark {
            range: link.range.clone(),
            color: color(palette.surface.blend(
                palette.accent,
                match link.role {
                    LinkRole::Relation => 0.46,
                    LinkRole::Condition => 0.30,
                    LinkRole::Output => 0.15,
                },
            )),
        })
        .collect()
}

fn status(app: &App, palette: &Palette) -> (String, iced::Color) {
    let quiet = color(palette.text_tertiary());
    let warning = color(palette.severity(Severity::Moderate));
    let linked = app
        .plan()
        .and_then(|plan| plan.links.as_ref())
        .map_or(0, |links| links.linked_nodes());
    if app.is_query_edited() {
        (
            "Query edited since this plan: its links are stale".into(),
            warning,
        )
    } else if linked > 0 {
        (format!("{linked} nodes linked to the query"), quiet)
    } else if app.is_query_writing() {
        (
            "Modifies data: will run in a transaction that is rolled back".into(),
            warning,
        )
    } else {
        (
            "Explain it, then click a table (its alias, if it has one) to find its node".into(),
            quiet,
        )
    }
}
