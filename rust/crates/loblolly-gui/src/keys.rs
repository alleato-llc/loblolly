//! Keyboard shortcuts. ⌘ on macOS, Ctrl elsewhere.

use crate::app::Message;
use iced::keyboard::{key::Named, Key, Modifiers};

pub fn shortcut(key: &Key, modifiers: Modifiers) -> Option<Message> {
    if !modifiers.command() {
        return None;
    }
    match key.as_ref() {
        Key::Named(Named::Enter) => Some(Message::Explain {
            analyze: modifiers.shift(),
        }),
        Key::Character("v" | "V") if modifiers.shift() => Some(Message::PastePlan),
        Key::Character("o") => Some(Message::OpenPlan),
        Key::Character("s") => Some(Message::SavePlan),
        _ => None,
    }
}

/// As a button's tooltip spells it.
pub fn spelled(key: &str) -> String {
    if cfg!(target_os = "macos") {
        format!("⌘{key}")
    } else {
        format!("Ctrl+{key}")
    }
}
