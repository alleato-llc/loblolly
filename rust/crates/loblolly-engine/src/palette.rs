//! Colors, from the theme files every implementation shares. The rules are in
//! `docs/PALETTE.md`.

use crate::analysis::diagnostic::Severity;
use crate::sql::TokenKind;
use serde_json::Value;

/// Channels from 0 to 1.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Color([f64; 3]);

impl Color {
    /// `#RRGGBB`
    pub fn from_hex(text: &str) -> Option<Self> {
        let digits = text.strip_prefix('#')?;
        // Checked here because `from_str_radix` takes a sign.
        if digits.len() != 6 || !digits.bytes().all(|byte| byte.is_ascii_hexdigit()) {
            return None;
        }
        let value = u32::from_str_radix(digits, 16).ok()?;
        let [_, red, green, blue] = value.to_be_bytes();
        Some(Self([red, green, blue].map(|byte| f64::from(byte) / 255.0)))
    }

    pub fn bytes(self) -> [u8; 3] {
        self.0.map(|channel| (channel * 255.0).round() as u8)
    }

    /// Part of the way to another color: 0 is this one, 1 the other.
    pub fn blend(self, other: Self, amount: f64) -> Self {
        let mix = |index: usize| self.0[index] + (other.0[index] - self.0[index]) * amount;
        Self([mix(0), mix(1), mix(2)])
    }

    /// As WCAG defines it, which allows for how the eye sees.
    fn luminance(self) -> f64 {
        let [red, green, blue] = self.0.map(|channel| {
            if channel <= 0.03928 {
                channel / 12.92
            } else {
                ((channel + 0.055) / 1.055).powf(2.4)
            }
        });
        0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    /// WCAG contrast, from 1 to 21. Body text wants 4.5.
    pub fn contrast(self, other: Self) -> f64 {
        let (a, b) = (self.luminance(), other.luminance());
        (a.max(b) + 0.05) / (a.min(b) + 0.05)
    }

    /// The least blend towards `other` for which `enough` holds. It has to hold
    /// from some point on.
    fn blend_until(self, other: Self, enough: impl Fn(Self) -> bool) -> Self {
        if enough(self) {
            return self;
        }
        let (mut low, mut high) = (0.0, 1.0);
        // Finer than a byte per channel can show.
        for _ in 0..24 {
            let middle = (low + high) / 2.0;
            if enough(self.blend(other, middle)) {
                high = middle;
            } else {
                low = middle;
            }
        }
        self.blend(other, high)
    }
}

/// A theme's nine roles.
#[derive(Clone, Debug, PartialEq)]
pub struct Palette {
    pub name: String,
    pub is_dark: bool,
    pub bg: Color,
    pub surface: Color,
    pub ink: Color,
    pub muted: Color,
    pub hairline: Color,
    pub accent: Color,
    pub success: Color,
    pub warn: Color,
    pub danger: Color,
}

impl Palette {
    /// Reads a theme file. None if a role is missing or is not a color.
    pub fn from_json(text: &str) -> Option<Self> {
        let theme: Value = serde_json::from_str(text).ok()?;
        let color = |role: &str| Color::from_hex(theme.get(role)?.as_str()?);
        Some(Self {
            name: theme.get("name")?.as_str()?.into(),
            is_dark: theme.get("isDark")?.as_bool()?,
            bg: color("bg")?,
            surface: color("surface")?,
            ink: color("ink")?,
            muted: color("muted")?,
            hairline: color("hairline")?,
            accent: color("accent")?,
            success: color("success")?,
            warn: color("warn")?,
            danger: color("danger")?,
        })
    }

    /// Loblolly Dark or Loblolly Light.
    pub fn built_in(is_dark: bool) -> Self {
        let text = if is_dark {
            include_str!("../../../../themes/loblolly-dark.json")
        } else {
            include_str!("../../../../themes/loblolly-light.json")
        };
        // Compiled in, and a test reads every theme.
        Self::from_json(text).expect("the built-in themes are valid")
    }

    /// A surface that stands out from the rest: the selected row.
    pub fn raised(&self) -> Color {
        self.surface.blend(self.ink, 0.10)
    }

    // The greys aim for a contrast and not for a blend, which would look
    // different on every palette.

    /// The ink, pushed away from the surface if it is too close to read.
    pub fn text_primary(&self) -> Color {
        let is_light = self.surface.luminance() > 0.18;
        let pole = Color(if is_light { [0.0; 3] } else { [1.0; 3] });
        self.ink
            .blend_until(pole, |color| color.contrast(self.surface) >= 5.5)
    }

    pub fn text_secondary(&self) -> Color {
        self.recede(4.0, 0.70)
    }

    /// The quietest text there is.
    pub fn text_tertiary(&self) -> Color {
        self.recede(2.8, 0.50)
    }

    /// Primary text faded to `target`, or to `share` of what primary manages if
    /// that is lower, so that a soft palette keeps three greys.
    fn recede(&self, target: f64, share: f64) -> Color {
        let primary = self.text_primary();
        let target = target.min(primary.contrast(self.surface) * share);
        primary.blend_until(self.surface, |color| color.contrast(self.surface) <= target)
    }

    pub fn severity(&self, severity: Severity) -> Color {
        match severity {
            Severity::Info => self.muted,
            Severity::Low => self.success,
            Severity::Moderate => self.warn,
            Severity::High => self.warn.blend(self.danger, 0.55),
            Severity::Critical => self.danger,
        }
    }

    /// The bar behind a row of text that says what share of the work it is. Mixed
    /// here, because how strong it is decides whether the text can be read.
    pub fn heat_fill(&self, share: f64, is_trivial: bool) -> Color {
        let strength = if is_trivial { 0.12 } else { 0.20 };
        self.surface.blend(self.heat(share), strength)
    }

    /// The color for a piece of SQL. None for what is in the color of text.
    pub fn syntax(&self, kind: TokenKind) -> Option<Color> {
        Some(match kind {
            TokenKind::Keyword => self.accent,
            TokenKind::String => self.warn,
            // Not plain `success`, which in some themes is the accent too.
            TokenKind::Number => self.success.blend(self.warn, 0.40),
            TokenKind::Comment => self.text_tertiary(),
            TokenKind::QuotedName => self.success.blend(self.accent, 0.45),
            TokenKind::Symbol => self.muted,
            TokenKind::Name => return None,
        })
    }

    /// The color for a share of the work, from cheap to expensive. By way of
    /// `success` and `warn`, because straight from grey to red is mud.
    pub fn heat(&self, share: f64) -> Color {
        let cheap = self.muted.blend(self.success, 0.35);
        let between = |from: f64, to: f64| (share - from) / (to - from);
        match share {
            s if s <= 0.0 => cheap,
            s if s < 0.30 => cheap.blend(self.success, between(0.0, 0.30)),
            s if s < 0.62 => self.success.blend(self.warn, between(0.30, 0.62)),
            s if s < 1.0 => self.warn.blend(self.danger, between(0.62, 1.0)),
            _ => self.danger,
        }
    }
}
