//! The explorer: a plan to walk around in.

mod detail;
mod explorer;
mod lists;
mod query;
mod screen;
mod theme;

use crossterm::event::{self, DisableMouseCapture, EnableMouseCapture, Event, KeyEventKind};
use crossterm::execute;
use explorer::Explorer;
use loblolly_engine::palette::Palette;
use loblolly_engine::Plan;
use screen::Screen;
use std::io::{self, stdout};
use std::ops::ControlFlow;
use theme::Theme;

/// Shows the explorer until it is told to stop.
pub fn run(plan: &Plan, is_dark: bool) -> io::Result<()> {
    // Goes before ratatui's own, which puts the rest of the terminal back.
    let report = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |panic| {
        let _ = execute!(stdout(), DisableMouseCapture);
        report(panic);
    }));

    let mut terminal = ratatui::try_init()?;
    // For the wheel. Not having it is no reason to stop.
    let _ = execute!(stdout(), EnableMouseCapture);
    let result = show(&mut terminal, plan, is_dark);
    let _ = execute!(stdout(), DisableMouseCapture);
    ratatui::restore();
    result
}

fn show(terminal: &mut ratatui::DefaultTerminal, plan: &Plan, is_dark: bool) -> io::Result<()> {
    let mut screen = Screen::new(Theme::new(
        Palette::built_in(is_dark),
        theme::has_true_color(),
    ));
    let mut explorer = Explorer::new(plan);
    loop {
        terminal.draw(|frame| screen.render(&explorer, frame.area(), frame.buffer_mut()))?;
        // Take everything that is waiting before drawing again: a wheel sends
        // events faster than they are worth drawing.
        loop {
            let outcome = match event::read()? {
                Event::Key(key) if key.kind != KeyEventKind::Release => explorer.press(key),
                Event::Mouse(mouse) => {
                    explorer.wheel(mouse.kind);
                    ControlFlow::Continue(())
                }
                _ => ControlFlow::Continue(()),
            };
            if outcome.is_break() {
                return Ok(());
            }
            if !event::poll(std::time::Duration::ZERO)? {
                break;
            }
        }
    }
}

#[cfg(test)]
mod tests;
