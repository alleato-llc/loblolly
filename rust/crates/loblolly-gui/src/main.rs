//! `loblolly-gui`: what the library leaves to a real machine. File dialogs,
//! threads, the clipboard and the window.

#![cfg_attr(all(windows, not(debug_assertions)), windows_subsystem = "windows")]

use iced::futures::channel::oneshot;
use iced::widget::operation;
use iced::widget::scrollable::RelativeOffset;
use iced::{event, keyboard, window, Event, Subscription, Task, Theme};
use loblolly_gui::view::{self, BREAKDOWN_LIST};
use loblolly_gui::WindowAction;
use loblolly_gui::{icon, keys, preferences, shot, theme, App, Dialogs, Effect, Job, Message};
use std::path::PathBuf;

const DOCK_ICON: u32 = 512;

struct NativeDialogs;

impl Dialogs for NativeDialogs {
    fn open(&self) -> Option<PathBuf> {
        rfd::FileDialog::new()
            .set_title("Choose an EXPLAIN (FORMAT JSON) file")
            .pick_file()
    }

    fn save(&self, suggested: &str) -> Option<PathBuf> {
        rfd::FileDialog::new()
            .set_title("Save the plan and its query")
            .set_file_name(suggested)
            .add_filter("JSON", &["json"])
            .save_file()
    }
}

fn boot() -> (App, Task<Message>) {
    let file = preferences::file();
    let saved = file
        .as_ref()
        .and_then(|path| std::fs::read_to_string(path).ok())
        .unwrap_or_default();
    let mut app = App::new(Box::new(NativeDialogs), file, &saved);
    // `loblolly-gui plan.json`
    let opened = std::env::args_os().nth(1).map(PathBuf::from);
    let open = opened.map_or_else(Task::none, |path| update(&mut app, Message::OpenFile(path)));
    let appearance = iced::system::theme().map(appearance);
    let rules = update(&mut app, Message::ReadRules);
    (app, Task::batch([appearance, rules, open]))
}

fn appearance(mode: iced::theme::Mode) -> Message {
    Message::SystemIsDark(mode != iced::theme::Mode::Light)
}

fn update(app: &mut App, message: Message) -> Task<Message> {
    let dock_icon = match &message {
        // `window::run` is on the main thread, which AppKit insists on.
        Message::WindowOpened(id) => window::run(*id, |_| {
            if let Some(png) = icon::png(DOCK_ICON) {
                rime::native::set_dock_icon(&png);
            }
        })
        .discard(),
        _ => Task::none(),
    };
    let picture = match (&message, shot::path()) {
        (Message::WindowOpened(id), Some(path)) => picture(*id, path),
        _ => Task::none(),
    };
    let effects = app.step(message).into_iter().map(perform);
    Task::batch(effects.chain([dock_icon, picture]))
}

/// See [`shot`].
fn picture(id: window::Id, path: PathBuf) -> Task<Message> {
    let (sender, receiver) = oneshot::channel();
    std::thread::spawn(move || {
        std::thread::sleep(shot::WAIT);
        let _ = sender.send(());
    });
    let run = if shot::runs_query() {
        Task::done(Message::Explain { analyze: true })
    } else {
        Task::none()
    };
    let picture = Task::future(receiver)
        .then(move |_| window::screenshot(id))
        .then(move |taken| {
            if let Err(error) = shot::save(&path, &taken) {
                eprintln!("{}: {error}", path.display());
            }
            iced::exit()
        });
    Task::batch([run, picture])
}

fn perform(effect: Effect) -> Task<Message> {
    match effect {
        Effect::Job(job) => Task::future(run(job)).and_then(Task::done),
        Effect::ReadClipboard => iced::clipboard::read().map(|text| {
            Message::PlanText(text.ok_or_else(|| "There is no text on the clipboard.".into()))
        }),
        Effect::RevealRow(place) => {
            operation::snap_to(BREAKDOWN_LIST, RelativeOffset { x: 0.0, y: place })
        }
        Effect::Window(id, WindowAction::Drag) => window::drag(id),
        Effect::Window(id, WindowAction::Close) => window::close(id),
        Effect::Window(id, WindowAction::Minimize) => window::minimize(id, true),
        Effect::Window(id, WindowAction::Zoom) => window::toggle_maximize(id),
    }
}

/// On a thread of its own, so that a slow query does not freeze the window.
async fn run(job: Job) -> Option<Message> {
    let (sender, receiver) = oneshot::channel();
    std::thread::spawn(move || {
        let _ = sender.send(job.run());
    });
    receiver.await.ok().flatten()
}

fn subscription(_: &App) -> Subscription<Message> {
    Subscription::batch([
        iced::system::theme_changes().map(appearance),
        window::open_events().map(Message::WindowOpened),
        event::listen_with(|event, status, _| match event {
            Event::Window(window::Event::FileDropped(path)) => Some(Message::OpenFile(path)),
            Event::Window(window::Event::Focused) => Some(Message::ReadRules),
            // The editor has handled those that were pressed in it.
            Event::Keyboard(keyboard::Event::KeyPressed { key, modifiers, .. })
                if status == event::Status::Ignored =>
            {
                keys::shortcut(&key, modifiers)
            }
            _ => None,
        }),
    ])
}

fn main() -> iced::Result {
    let size = iced::Size::new(1440.0, 900.0);
    iced::application(boot, update, view::view)
        .title("Loblolly")
        .theme(|app: &App| -> Theme {
            theme::for_rime(&app.palette()).surface_theme(app.theme_name.as_str())
        })
        .subscription(subscription)
        .font(rime::icons::FONT_BYTES)
        .window(window::Settings {
            min_size: Some(iced::Size::new(1000.0, 600.0)),
            // Opaque: a theme's background is part of the theme.
            ..rime::native::window_settings(size, icon::window_icon(), true)
        })
        .run()
}
