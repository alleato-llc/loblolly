//! Where to connect.

use super::View;
use crate::app::{App, Message};
use crate::connection::{Field, TLS};
use iced::widget::{column, row, Space};
use iced::{Alignment, Length};
use rime::typography::text;

use rime::widgets::{button, labeled, modal, section, secure_input, segmented, text_field};

pub fn over<'a>(base: impl Into<View<'a>>, app: &'a App) -> View<'a> {
    let colors = rime::theme::tokens();
    let form = &app.connection;
    let field = |label: &'a str, hint: &'a str, value: &'a str, field: Field| {
        let input = text_field(hint, value, move |text| {
            Message::ConnectionEdit(field, text)
        });
        labeled(label, input)
    };
    let (outcome, outcome_color) = match &app.connection_result {
        _ if app.is_testing => ("Connecting…", colors.muted),
        Some(Ok(())) => ("Connected.", colors.success),
        Some(Err(error)) => (error.as_str(), colors.danger),
        None => (
            "The password is not saved. Left empty, it comes from ~/.pgpass.",
            colors.muted,
        ),
    };
    let test = Message::TestConnection;
    let content = column![
        section("Connection"),
        row![
            iced::widget::container(field("Host", "localhost", &form.host, Field::Host))
                .width(Length::FillPortion(3)),
            iced::widget::container(field("Port", "5432", &form.port, Field::Port))
                .width(Length::FillPortion(1)),
        ]
        .spacing(10),
        field(
            "Database",
            "the user's name",
            &form.database,
            Field::Database
        ),
        field("User", "postgres", &form.username, Field::Username),
        labeled(
            "Password",
            secure_input(
                "",
                &form.password,
                Message::PasswordEdit,
                Message::TestConnection,
            ),
        ),
        row![
            iced::widget::container(field("Run as role", "the user", &form.role, Field::Role))
                .width(Length::FillPortion(1)),
            iced::widget::container(field(
                "Session settings",
                "app.tenant=7, …",
                &form.session,
                Field::Session
            ))
            .width(Length::FillPortion(2)),
        ]
        .spacing(10),
        labeled("TLS", segmented(&TLS, form.tls, Message::Tls)),
        text(outcome).size(12).color(outcome_color),
        row![
            button::ghost("Use the test database", Message::UseTestDatabase),
            Space::new().width(Length::Fill),
            button::bordered("Test", test.clone())
                .on_press_maybe((!app.is_testing).then_some(test)),
            button::primary("Done", Message::CloseConnection),
        ]
        .spacing(8)
        .align_y(Alignment::Center),
    ]
    .spacing(12);
    modal(base, content, Message::CloseConnection)
}
