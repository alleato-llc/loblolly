//! The Loblolly window, on iced by way of the sibling `rime` kit.
//!
//! [`App::step`](app::App::step) is all of the behavior: it changes the state and
//! returns the work to do as [`Effect`](app::Effect)s, so a test can run a whole
//! session without a window. `main.rs` does the work, and `view` draws the state.
//! What a plan means is asked of `loblolly-engine`.

pub mod app;
pub mod connection;
pub mod icon;
pub mod keys;
pub mod preferences;
pub mod rules;
pub mod shot;
pub mod theme;
pub mod view;

pub use app::{App, Dialogs, Effect, Job, Message, WindowAction};
