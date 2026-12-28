//! The window, drawn from [`App`]. Nothing is decided here: what a figure means
//! is the engine's to say, and what is shown is the app's.

mod analysis;
mod breakdown;
mod connection;
mod diagram;
mod query;
mod rules;

use crate::app::{App, Divider, Message, Sample, WindowAction};
use crate::keys::spelled;
use crate::theme;
use iced::widget::{column, container, row, Space};
use iced::{Alignment, Color, Element, Font, Length};
use loblolly_engine::palette::Palette;
use rime::typography::{heading, text};
use rime::widgets::{
    button, dialog, notice, select, split, title_bar, tooltip, Axis, Fixed, IconPlace, Tone,
    TooltipPosition,
};

pub const MONO: Font = if cfg!(target_os = "macos") {
    Font::with_name("Menlo")
} else {
    Font::MONOSPACE
};

pub use breakdown::LIST as BREAKDOWN_LIST;

pub type View<'a> = Element<'a, Message>;

pub fn view(app: &App) -> View<'_> {
    let palette = app.palette();
    let colors = theme::for_rime(&palette);
    // The parts of rime below take their colors from here.
    let _scope = rime::theme::enter(colors);

    let mut window = column![];
    // Where the system's title bar is hidden.
    if cfg!(target_os = "macos") {
        let mut bar = title_bar("Loblolly").system_buttons(true);
        if let Some(icon) = crate::icon::mark() {
            bar = bar.icon(icon).icon_place(IconPlace::End);
        }
        window = window.push(
            bar.on_drag(Message::Window(WindowAction::Drag))
                .on_close(Message::Window(WindowAction::Close))
                .on_minimize(Message::Window(WindowAction::Minimize))
                .on_zoom(Message::Window(WindowAction::Zoom)),
        );
    }
    window = window.push(toolbar(app));
    if let Some(error) = &app.error {
        window = window.push(notice(
            Tone::Error,
            &error.lines().collect::<Vec<_>>(),
            Message::DismissError,
        ));
    }

    let left = split(
        query::view(app, &palette),
        breakdown::view(app, &palette),
        Axis::Vertical,
    )
    .size(Fixed::First, app.query_height)
    .range(120.0, 700.0)
    .on_drag(|size| Message::Resize(Divider::Query, size));
    let right = split(
        diagram::view(app, &palette),
        analysis::view(app, &palette),
        Axis::Horizontal,
    )
    .size(Fixed::Second, app.right_width)
    .range(280.0, 620.0)
    .on_drag(|size| Message::Resize(Divider::Right, size));
    let panes = split(left, right, Axis::Horizontal)
        .size(Fixed::First, app.left_width)
        .range(280.0, 700.0)
        .on_drag(|size| Message::Resize(Divider::Left, size));

    let window = container(window.push(panes))
        .width(Length::Fill)
        .height(Length::Fill)
        .style(move |_| container::background(colors.bg));
    if app.is_connection_shown {
        connection::over(window, app)
    } else if let Some(form) = &app.rules_form {
        rules::over(window, app, form)
    } else if app.waiting_sample.is_some() {
        replace_question(window)
    } else {
        window.into()
    }
}

fn toolbar(app: &App) -> View<'_> {
    let colors = rime::theme::tokens();
    let is_idle = app.running.is_none();
    let light = if app.has_reached_server() {
        colors.success
    } else {
        colors.hairline
    };
    let connection = row![
        dot(light, 8.0),
        button::ghost(&app.connection.target(), Message::ShowConnection).padding([6, 8]),
    ]
    .align_y(Alignment::Center);

    let run = |label: &str, analyze: bool, keys: String, does: &str| {
        let message = Message::Explain { analyze };
        let button = if analyze {
            button::primary(label, message.clone())
        } else {
            button::bordered(label, message.clone())
        };
        tooltip(
            button.on_press_maybe(is_idle.then_some(message)),
            &format!("{does} ({keys})"),
            TooltipPosition::Bottom,
        )
    };
    let names = theme::names();
    let current = names
        .iter()
        .copied()
        .find(|name| *name == app.theme_name)
        .unwrap_or(theme::SYSTEM);

    let bar = row![
        connection,
        select(app.samples.as_slice(), None::<Sample>, Message::PickSample)
            .text_size(13)
            .placeholder("Samples")
            .width(150),
        button::ghost("Open…", Message::OpenPlan).padding([6, 8]),
        tooltip(
            button::ghost("Paste plan", Message::PastePlan).padding([6, 8]),
            &format!(
                "Reads EXPLAIN (FORMAT JSON) output from the clipboard ({})",
                spelled("⇧V")
            ),
            TooltipPosition::Bottom,
        ),
        button::ghost("Save…", Message::SavePlan)
            .padding([6, 8])
            .on_press_maybe(app.loaded.is_some().then_some(Message::SavePlan)),
        button::ghost("Rules…", Message::ShowRules).padding([6, 8]),
        Space::new().width(Length::Fill),
        text(if is_idle { "" } else { "Running…" })
            .size(12)
            .color(colors.muted),
        select(names, Some(current), Message::Theme)
            .text_size(13)
            .width(170),
        run(
            "Explain",
            false,
            spelled("↩"),
            "Plans the statement and does not run it",
        ),
        run(
            "Explain Analyze",
            true,
            spelled("⇧↩"),
            "Runs the statement, in a transaction that is rolled back",
        ),
    ]
    .spacing(8)
    .align_y(Alignment::Center);
    container(bar)
        .padding([8, 12])
        .width(Length::Fill)
        .style(move |_| container::background(colors.surface))
        .into()
}

fn replace_question<'a>(base: impl Into<View<'a>>) -> View<'a> {
    dialog(
        base,
        "Replace the current plan?",
        "Loading a different query clears the plan on screen. Saving keeps the plan and its query \
         together in one file, which you can open again later.",
        vec![
            button::ghost("Cancel", Message::KeepPlan).into(),
            button::danger("Discard", Message::Replace).into(),
            button::primary("Save Plan…", Message::SaveThenReplace).into(),
        ],
        Message::KeepPlan,
    )
}

// --- Pieces the panes share ---

/// A pane: its name, what goes beside that, and what it holds.
fn pane<'a>(title: &'a str, beside: impl Into<View<'a>>, content: impl Into<View<'a>>) -> View<'a> {
    let colors = rime::theme::tokens();
    let header = row![
        heading(title).size(13).color(colors.ink),
        Space::new().width(Length::Fill),
        beside.into(),
    ]
    .height(26)
    .align_y(Alignment::Center);
    let content = column![
        container(header).padding([5, 12]),
        rule(colors.hairline),
        container(content).height(Length::Fill),
    ];
    container(content)
        .width(Length::Fill)
        .height(Length::Fill)
        .style(move |_| container::background(colors.surface))
        .into()
}

fn rule<'a>(color: Color) -> View<'a> {
    container(Space::new().width(Length::Fill).height(1))
        .style(move |_| container::background(color))
        .into()
}

fn dot<'a>(color: Color, size: f32) -> View<'a> {
    container(Space::new().width(size).height(size))
        .style(move |_| container::Style {
            background: Some(color.into()),
            border: iced::border::rounded(size / 2.0),
            ..Default::default()
        })
        .into()
}

/// What stands in for a pane's content before there is a plan.
fn nothing_yet<'a>(palette: &Palette, line: &'a str) -> View<'a> {
    let color = theme::color(palette.text_tertiary());
    container(text(line).size(12).color(color).center())
        .center(Length::Fill)
        .padding(24)
        .into()
}
