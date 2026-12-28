use loblolly_engine::palette::{Color, Palette};
use loblolly_engine::Severity;
use ratatui::style::{Color as Ink, Style, Stylize};

/// The palette as terminal styles.
pub struct Theme {
    palette: Palette,
    is_true_color: bool,
}

/// Terminals that show 24-bit color say so. One that does not may still, but to
/// one that cannot, such a color is garbage.
pub fn has_true_color() -> bool {
    let support = std::env::var("COLORTERM").unwrap_or_default();
    ["truecolor", "24bit"].contains(&support.to_lowercase().as_str())
}

impl Theme {
    pub fn new(palette: Palette, is_true_color: bool) -> Self {
        Self {
            palette,
            is_true_color,
        }
    }

    pub fn base(&self) -> Style {
        self.text(self.palette.text_primary())
    }
    pub fn strong(&self) -> Style {
        self.base().bold()
    }
    pub fn secondary(&self) -> Style {
        self.text(self.palette.text_secondary())
    }
    pub fn faint(&self) -> Style {
        self.text(self.palette.text_tertiary())
    }
    pub fn accent(&self) -> Style {
        self.text(self.palette.accent)
    }
    pub fn heading(&self) -> Style {
        self.accent().bold()
    }
    pub fn border(&self) -> Style {
        self.text(self.palette.hairline)
    }
    pub fn good(&self) -> Style {
        self.text(self.palette.success)
    }
    pub fn heat(&self, share: f64) -> Style {
        self.text(self.palette.heat(share))
    }
    pub fn severity(&self, severity: Severity) -> Style {
        self.text(self.palette.severity(severity))
    }
    /// Only a background, so a selected row keeps its colors.
    pub fn selection(&self) -> Style {
        Style::new().bg(self.ink(self.palette.raised()))
    }
    /// The current tab, and the part of the query the selected node answers for.
    /// The accent and not a severity: it says where, and nothing about how bad.
    pub fn marked(&self) -> Style {
        Style::new()
            .fg(self.ink(self.palette.surface))
            .bg(self.ink(self.palette.accent))
            .bold()
    }

    fn text(&self, color: Color) -> Style {
        Style::new()
            .fg(self.ink(color))
            .bg(self.ink(self.palette.surface))
    }

    fn ink(&self, color: Color) -> Ink {
        let [red, green, blue] = color.bytes();
        if self.is_true_color {
            Ink::Rgb(red, green, blue)
        } else {
            Ink::Indexed(nearest_indexed(color.bytes()))
        }
    }
}

/// The closest of the 256 colors: 16 to 231 are a 6x6x6 cube, 232 to 255 greys.
fn nearest_indexed(color: [u8; 3]) -> u8 {
    const LEVELS: [u8; 6] = [0, 95, 135, 175, 215, 255];
    let distance = |other: [u8; 3]| -> u32 {
        let pairs = color.iter().zip(other);
        pairs.map(|(&a, b)| u32::from(a.abs_diff(b)).pow(2)).sum()
    };
    let cube = (0..216u8).map(|index| {
        let level = |step: u8| LEVELS[usize::from(index / step % 6)];
        (16 + index, [level(36), level(6), level(1)])
    });
    let greys = (0..24u8).map(|step| (232 + step, [8 + step * 10; 3]));
    cube.chain(greys)
        .min_by_key(|&(_, other)| distance(other))
        .map_or(0, |(index, _)| index)
}
