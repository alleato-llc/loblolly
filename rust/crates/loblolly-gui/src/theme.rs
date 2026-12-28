//! The shared themes, for rime to draw with. Both have the same nine roles.

use loblolly_engine::palette::{Color, Palette};
use std::sync::LazyLock;

/// Follow the system between Loblolly Dark and Loblolly Light.
pub const SYSTEM: &str = "System";

macro_rules! theme_files {
    ($($name:literal),* $(,)?) => {
        [$(include_str!(concat!("../../../../themes/", $name, ".json"))),*]
    };
}

/// All of `themes/`, compiled in.
static THEMES: LazyLock<Vec<Palette>> = LazyLock::new(|| {
    theme_files![
        "loblolly-dark",
        "loblolly-light",
        "dracula",
        "github-light",
        "gruvbox-dark",
        "neon-nights",
        "nord",
        "phosphor",
        "solarized-dark",
        "solarized-light",
    ]
    .into_iter()
    .filter_map(Palette::from_json)
    .collect()
});

/// What the picker offers.
pub fn names() -> Vec<&'static str> {
    let themes = THEMES.iter().map(|theme| theme.name.as_str());
    std::iter::once(SYSTEM).chain(themes).collect()
}

/// The theme by that name, or the one that suits the system.
pub fn named(name: &str, system_is_dark: bool) -> Palette {
    let found = THEMES.iter().find(|theme| theme.name == name);
    found
        .cloned()
        .unwrap_or_else(|| Palette::built_in(system_is_dark))
}

pub fn color(color: Color) -> iced::Color {
    let [red, green, blue] = color.bytes();
    iced::Color::from_rgb8(red, green, blue)
}

pub fn for_rime(palette: &Palette) -> rime::theme::Palette {
    rime::theme::Palette {
        bg: color(palette.bg),
        surface: color(palette.surface),
        ink: color(palette.text_primary()),
        muted: color(palette.text_secondary()),
        hairline: color(palette.hairline),
        accent: color(palette.accent),
        success: color(palette.success),
        warn: color(palette.warn),
        danger: color(palette.danger),
    }
}
