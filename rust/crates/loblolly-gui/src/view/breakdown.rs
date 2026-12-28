//! A row for each node, over a bar as long as its share of the work.

use super::{nothing_yet, pane, rule, View, MONO};
use crate::app::{App, Message, Order, Origin};
use crate::theme::color;
use iced::widget::{column, container, mouse_area, row, scrollable, stack, Column, Space};
use iced::{mouse, Alignment, Length};
use loblolly_engine::format::{duration, share};
use loblolly_engine::palette::Palette;
use loblolly_engine::{Plan, PlanNode, Severity};
use rime::typography::text;
use rime::widgets::{segmented, trimmed};

/// The list, to scroll it by.
pub const LIST: &str = "loblolly-breakdown";
const ROW: f32 = 23.0;

pub fn view<'a>(app: &'a App, palette: &Palette) -> View<'a> {
    const TITLE: &str = "Breakdown";
    let Some(plan) = app.plan() else {
        let line = "Run a query to see where its time goes.";
        return pane(TITLE, "", nothing_yet(palette, line));
    };
    let document = &plan.document;
    let ids = match app.order {
        Order::Plan => (0..document.nodes.len()).collect(),
        Order::SlowestFirst => document.slowest_first(),
    };
    // Against the largest and not against 100%: that one is seldom near it, and
    // bars that are all stubs cannot be compared.
    let shares = document.nodes.iter().map(|node| document.impact(node));
    let largest = shares.fold(0.0, f64::max);
    let deepest = document.nodes.iter().map(|node| node.depth).max();
    let indent = match app.order {
        // Less for each level of a plan so deep that no room would be left.
        Order::Plan => (90.0 / deepest.unwrap_or(0).max(1) as f32).min(9.0),
        Order::SlowestFirst => 0.0,
    };
    let rows = ids.into_iter().map(|id| {
        let node = &document.nodes[id];
        let length = if largest > 0.0 {
            document.impact(node) / largest
        } else {
            0.0
        };
        line(app, plan, palette, node, length, node.depth as f32 * indent)
    });
    let rows = Column::with_children(rows).padding([4, 6]);

    let basis = if document.has_actuals() {
        "share of measured work"
    } else {
        "share of estimated cost"
    };
    let quiet = color(palette.text_tertiary());
    pane(
        TITLE,
        segmented(
            &[
                ("Plan order", Order::Plan),
                ("Slowest first", Order::SlowestFirst),
            ],
            app.order,
            Message::Order,
        ),
        column![
            scrollable(rows)
                .id(LIST)
                .width(Length::Fill)
                .height(Length::Fill),
            rule(color(palette.hairline)),
            container(text(basis).size(11).color(quiet)).padding([5, 12]),
        ],
    )
}

fn line<'a>(
    app: &App,
    plan: &Plan,
    palette: &Palette,
    node: &PlanNode,
    length: f64,
    indent: f32,
) -> View<'a> {
    let document = &plan.document;
    let impact = document.impact(node);
    let is_trivial = document.is_trivial(node);
    let is_selected = app.selected == Some(node.id);
    let is_hovered = app.hovered == Some(node.id);

    let fill = color(palette.heat_fill(impact, is_trivial));
    // Parts of a thousand, and never nothing.
    let filled = (length.clamp(0.0, 1.0) * 1000.0).round().max(4.0) as u16;
    let bar = row![
        container(Space::new())
            .width(Length::FillPortion(filled))
            .height(Length::Fill)
            .style(move |_| container::Style {
                background: Some(fill.into()),
                border: iced::border::rounded(3),
                ..Default::default()
            }),
        Space::new().width(Length::FillPortion((1000 - filled.min(1000)).max(1))),
    ];

    let quiet = color(if is_trivial {
        palette.text_tertiary()
    } else {
        palette.text_secondary()
    });
    let name = if is_trivial {
        quiet
    } else {
        color(palette.text_primary())
    };
    let label = match node.subject() {
        Some(subject) => format!("{}  {}", node.title(), unqualified(&subject)),
        None => node.title(),
    };
    let severity = plan
        .worst_severity_on(node.id)
        .filter(|&severity| severity >= Severity::Moderate);
    let mut words = row![Space::new().width(indent), trimmed(label, 12.0, name),];
    if let Some(severity) = severity {
        words = words.push(super::dot(color(palette.severity(severity)), 7.0));
    }
    let figure = |words: String, width: f32| {
        text(words)
            .size(11)
            .font(MONO)
            .color(quiet)
            .width(width)
            .align_x(Alignment::End)
    };
    words = words.push(figure(share(impact), 44.0));
    if document.has_actuals() {
        words = words.push(figure(duration(node.metrics.exclusive_time), 62.0));
    }
    let words = words
        .spacing(5)
        .height(Length::Fill)
        .align_y(Alignment::Center);

    let outline = if is_selected {
        color(palette.accent)
    } else if is_hovered {
        color(palette.muted)
    } else {
        iced::Color::TRANSPARENT
    };
    let framed = container(words)
        .padding([0, 6])
        .style(move |_| container::Style {
            border: iced::border::rounded(3).color(outline).width(1.5),
            ..Default::default()
        });
    let hover = |id| Message::Hover(id);
    container(
        mouse_area(stack![bar, framed].height(ROW - 1.0))
            .on_press(Message::Select(Origin::Breakdown, Some(node.id)))
            .on_enter(hover(Some(node.id)))
            .on_exit(hover(None))
            .interaction(mouse::Interaction::Pointer),
    )
    .height(ROW)
    .into()
}

/// The schema is the first thing to go when there is little room.
fn unqualified(subject: &str) -> &str {
    subject.rsplit('.').next().unwrap_or(subject)
}
