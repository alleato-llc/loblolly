use loblolly_engine::palette::{Color, Palette};
use loblolly_engine::Severity;

/// Every theme the implementations share.
fn themes() -> Vec<Palette> {
    let directory = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../themes");
    let themes: Vec<Palette> = std::fs::read_dir(directory)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .map(|path| {
            let text = std::fs::read_to_string(&path).unwrap();
            Palette::from_json(&text).unwrap_or_else(|| panic!("{} is not valid", path.display()))
        })
        .collect();
    assert!(themes.len() >= 10);
    themes
}

#[test]
fn text_is_readable_and_keeps_its_order_on_every_theme() {
    for theme in themes() {
        let contrast = |color: Color| color.contrast(theme.surface);
        let primary = contrast(theme.text_primary());
        let secondary = contrast(theme.text_secondary());
        let tertiary = contrast(theme.text_tertiary());
        // The search stops within a hair of its target.
        assert!(primary > 5.49, "{}: {primary}", theme.name);
        assert!(secondary > 3.84, "{}: {secondary}", theme.name);
        assert!(tertiary > 2.74, "{}: {tertiary}", theme.name);
        assert!(
            primary > secondary && secondary > tertiary,
            "{}",
            theme.name
        );
    }
}

#[test]
fn severities_differ_on_every_theme() {
    let levels = [
        Severity::Info,
        Severity::Low,
        Severity::Moderate,
        Severity::High,
        Severity::Critical,
    ];
    for theme in themes() {
        for (index, &level) in levels.iter().enumerate() {
            for &other in &levels[index + 1..] {
                let (a, b) = (theme.severity(level).bytes(), theme.severity(other).bytes());
                assert_ne!(a, b, "{}: {level:?} and {other:?}", theme.name);
            }
        }
    }
}

#[test]
fn heat_passes_through_the_palettes_own_colors() {
    for theme in themes() {
        for (share, expected) in [
            (0.30, theme.success),
            (0.62, theme.warn),
            (1.0, theme.danger),
            (7.0, theme.danger),
        ] {
            assert_eq!(
                theme.heat(share).bytes(),
                expected.bytes(),
                "{} {share}",
                theme.name
            );
        }
        assert_eq!(theme.heat(-1.0), theme.heat(0.0));
    }
}

#[test]
fn what_is_not_a_color_is_refused() {
    assert_eq!(
        Color::from_hex("#64A0FF").map(Color::bytes),
        Some([100, 160, 255])
    );
    for text in ["64A0FF", "#64A0F", "#64A0FG", "#+64A0F", "#é4A0F", ""] {
        assert_eq!(Color::from_hex(text), None, "{text}");
    }
}
