//! The app's icon: the landing page's, so that the two cannot drift apart.

use iced::widget::image;
use iced::window;
use std::sync::LazyLock;

const SVG: &[u8] = include_bytes!("../../../../site/public/favicon.svg");

pub fn window_icon() -> Option<window::Icon> {
    rime::app_icon::window_icon(SVG)
}

/// As AppKit takes it for the Dock.
pub fn png(size: u32) -> Option<Vec<u8>> {
    rime::app_icon::png(SVG, size)
}

/// For the title bar. Kept, because every new handle is a new upload.
pub fn mark() -> Option<image::Handle> {
    static MARK: LazyLock<Option<image::Handle>> =
        LazyLock::new(|| rime::app_icon::handle(SVG, rime::widgets::title_bar::ICON));
    MARK.clone()
}
