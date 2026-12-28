//! Which rules apply, and from where.

use super::View;
use crate::app::{App, Message};
use crate::rules::RulesForm;
use iced::widget::{column, container, row, scrollable, Column, Space};
use iced::{Alignment, Length};
use loblolly_engine::{RuleId, RuleLimit};
use rime::typography::text;
use rime::widgets::{button, modal_sized, section, text_field, toggle};

const WIDTH: f32 = 600.0;
const LIST_HEIGHT: f32 = 480.0;

pub fn over<'a>(base: impl Into<View<'a>>, app: &'a App, form: &'a RulesForm) -> View<'a> {
    let colors = rime::theme::tokens();
    let mut list = column![field(
        "Say nothing about shares of the run on runs shorter than",
        "ms",
        &form.short_query,
        form.short_query_mistake(),
        Message::ShortQueryEdit,
    )]
    .spacing(10);
    for rule in RuleId::ALL {
        let is_on = !form.is_off(rule);
        let mut entry = column![toggle(rule.title(), is_on, Message::ToggleRule(rule))].spacing(6);
        if is_on {
            entry = RuleLimit::of(rule).fold(entry, |entry, limit| {
                entry.push(field(
                    limit.label(),
                    limit.unit(),
                    form.text(limit),
                    form.mistake(limit),
                    move |text| Message::LimitEdit(limit, text),
                ))
            });
        }
        list = list.push(entry);
    }
    // Room on the right for the scrollbar, which is drawn over the content.
    let list = container(list).padding(iced::Padding::ZERO.right(14));

    let (line, line_color) = match &app.rules_problem {
        Some(problem) => (
            format!("{problem}\nThe defaults apply. Saving replaces the file."),
            colors.danger,
        ),
        None => (
            "Kept in rules.json, which the command-line tools read too.".into(),
            colors.muted,
        ),
    };
    let can_save = form.settings().is_some();
    let content = column![
        section("Rules"),
        text(line).size(12).color(line_color),
        scrollable(list).height(Length::Fixed(LIST_HEIGHT)),
        row![
            button::ghost("Reset to defaults", Message::ResetRules),
            Space::new().width(Length::Fill),
            button::ghost("Cancel", Message::CloseRules),
            button::primary("Save", Message::SaveRules)
                .on_press_maybe(can_save.then_some(Message::SaveRules)),
        ]
        .spacing(8)
        .align_y(Alignment::Center),
    ]
    .spacing(12);
    modal_sized(base, content, Message::CloseRules, WIDTH)
}

fn field<'a>(
    label: &'a str,
    unit: &'a str,
    value: &'a str,
    mistake: Option<&'static str>,
    on_input: impl Fn(String) -> Message + 'a,
) -> View<'a> {
    let colors = rime::theme::tokens();
    let entry = row![
        text(label).size(12).color(colors.muted).width(Length::Fill),
        text_field("", value, on_input)
            .size(12)
            .padding([4, 8])
            .width(90),
        text(unit).size(12).color(colors.muted).width(24),
    ]
    .spacing(8)
    .align_y(Alignment::Center);
    let mistake = mistake.map(|mistake| text(mistake).size(11).color(colors.danger).into());
    Column::with_children([Some(entry.into()), mistake].into_iter().flatten())
        .spacing(3)
        .padding(iced::Padding::ZERO.left(16))
        .into()
}
