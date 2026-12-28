//! The plan as a graph: rows flow up from the scans to the result.

use super::{pane, rule, View};
use crate::app::{App, Loaded, Message, Origin};
use crate::keys::spelled;
use crate::theme::color;
use iced::widget::{column, container, row, Space};
use iced::{gradient, Alignment, Color, Length, Point, Radians, Rectangle, Size};
use loblolly_engine::format::{duration, factor, rows};
use loblolly_engine::layout::{Flow, NODE_HEIGHT, NODE_WIDTH};
use loblolly_engine::palette::Palette;
use loblolly_engine::PlanNode;
use rime::typography::text;
use rime::widgets::graph::{graph, Card, Edge};
use rime::widgets::{button, empty_state, trimmed};

pub fn view<'a>(app: &'a App, palette: &Palette) -> View<'a> {
    const TITLE: &str = "Plan";
    let Some(loaded) = &app.loaded else {
        let hint = format!(
            "Or open a plan from a file: press Open, drop it here, or paste it with {}.",
            spelled("⇧V")
        );
        let run = Message::Explain { analyze: false };
        let nothing = empty_state("No plan yet")
            .blurb("Write a query, and see what Postgres would do with it.")
            .action(button::primary("Explain", run))
            .hint(hint);
        return pane(TITLE, "", nothing);
    };
    let document = &loaded.plan.document;
    let is_faded = |id: usize| {
        let selected = app.selected;
        selected.is_some_and(|selected| !document.is_on_path(id, selected))
    };
    let cards = document
        .nodes
        .iter()
        .map(|node| card(loaded, palette, node, is_faded(node.id)));
    let edges = loaded.layout.flows.iter().map(|flow| {
        let is_faded = is_faded(flow.child) || is_faded(flow.parent);
        edge(loaded, palette, flow, is_faded)
    });
    let size = Size::new(loaded.layout.width as f32, loaded.layout.height as f32);
    let graph = graph(cards.collect(), edges.collect(), size)
        .view(app.look)
        .on_view(Message::Look)
        .selected(app.selected)
        .on_select(|id| Message::Select(Origin::Graph, id))
        .hovered(app.hovered)
        .on_hover(Message::Hover);
    let background = color(palette.bg);
    pane(
        TITLE,
        legend(palette, document.has_actuals()),
        column![
            container(graph)
                .height(Length::Fill)
                .style(move |_| container::background(background)),
            rule(color(palette.hairline)),
            container(trimmed(
                facts(app, loaded),
                11.0,
                color(palette.text_secondary()),
            ))
            .padding([5, 12]),
        ],
    )
}

fn at(loaded: &Loaded, id: usize) -> Rectangle {
    let (x, y) = loaded.layout.corners[id];
    Rectangle::new(
        Point::new(x as f32, y as f32),
        Size::new(NODE_WIDTH as f32, NODE_HEIGHT as f32),
    )
}

/// The stripe and the bar say how much of the work a node is. The outline says
/// something else: that something is wrong with it. A node can be either, or both.
fn card(loaded: &Loaded, palette: &Palette, node: &PlanNode, is_faded: bool) -> Card {
    let document = &loaded.plan.document;
    let metrics = &node.metrics;
    let impact = document.impact(node);
    let heat = color(palette.heat(impact));
    let (cost, count) = if document.has_actuals() {
        (duration(metrics.exclusive_time), metrics.total_actual_rows)
    } else {
        (
            format!("cost {}", rows(metrics.total_cost)),
            Some(metrics.plan_rows),
        )
    };
    let badge = document.estimate_severity(node).map(|severity| {
        let direction = if metrics.estimate_was_low {
            "low"
        } else {
            "high"
        };
        let off = factor(metrics.estimation_factor.unwrap_or(1.0));
        (
            format!("{off} {direction}"),
            color(palette.severity(severity)),
        )
    });
    let severity = loaded.plan.worst_severity_on(node.id);
    Card {
        id: node.id,
        bounds: at(loaded, node.id),
        title: node.title(),
        subtitle: node.subject().unwrap_or_default(),
        readouts: vec![
            (cost, heat),
            (
                format!("{} rows", rows(count)),
                color(palette.text_secondary()),
            ),
        ],
        badge,
        tint: heat,
        outline: severity.map(|severity| color(palette.severity(severity))),
        level: impact as f32,
        faded: is_faded,
    }
}

fn edge(loaded: &Loaded, palette: &Palette, flow: &Flow, is_faded: bool) -> Edge {
    let document = &loaded.plan.document;
    let (child, parent) = (at(loaded, flow.child), at(loaded, flow.parent));
    let heat = palette.heat(document.impact(&document.nodes[flow.child]));
    // The more rows, the wider and the stronger.
    let strength = 0.45 + 0.35 * flow.weight;
    Edge {
        from: Point::new(child.center_x(), child.y),
        to: Point::new(parent.center_x(), parent.y + parent.height),
        width: (1.2 + 5.5 * flow.weight) as f32,
        color: color(palette.bg.blend(heat, strength)),
        dashed: flow.is_subplan,
        label: (flow.rows > 0.0).then(|| rows(flow.rows)),
        faded: is_faded,
    }
}

/// What is under the pointer, or else what the picture says.
fn facts(app: &App, loaded: &Loaded) -> String {
    let document = &loaded.plan.document;
    let node = app.hovered.and_then(|id| document.nodes.get(id));
    let Some(node) = node else {
        let measured = if document.has_actuals() {
            ""
        } else {
            "estimated "
        };
        return format!(
            "The wider a line, the more {measured}rows it carries. An outline marks a finding."
        );
    };
    let metrics = &node.metrics;
    let mut facts = vec![node.label()];
    if let Some(time) = metrics.exclusive_time {
        facts.push(format!("{} in this node", duration(time)));
    }
    if let Some(count) = metrics.total_actual_rows {
        facts.push(format!("{} rows", rows(count)));
    }
    match loaded.plan.findings_on(node.id).count() {
        0 => {}
        1 => facts.push("1 finding".into()),
        count => facts.push(format!("{count} findings")),
    }
    facts.join("  ·  ")
}

fn legend<'a>(palette: &Palette, has_actuals: bool) -> View<'a> {
    let quiet = color(palette.text_tertiary());
    let label = |words: &'a str| text(words).size(11).color(quiet);
    // A gradient takes eight stops at most.
    let stops: Vec<(f32, Color)> = (0..8)
        .map(|step| f64::from(step) / 7.0)
        .map(|share| (share as f32, color(palette.heat(share))))
        .collect();
    let ramp = gradient::Linear::new(Radians(std::f32::consts::FRAC_PI_2));
    let ramp = stops
        .into_iter()
        .fold(ramp, |ramp, (at, color)| ramp.add_stop(at, color));
    row![
        label("cheap"),
        container(Space::new().width(90).height(5)).style(move |_| container::Style {
            background: Some(ramp.into()),
            border: iced::border::rounded(3),
            ..Default::default()
        }),
        label(if has_actuals {
            "most of the runtime"
        } else {
            "most of the cost"
        }),
    ]
    .spacing(6)
    .align_y(Alignment::Center)
    .into()
}
