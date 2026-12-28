//! Compact figures: three significant digits at most.

const DASH: &str = "—";

/// `1.2M`, `48.3k`, `912`
pub fn rows(value: impl Into<Option<f64>>) -> String {
    let Some(value) = value.into().filter(|v| v.is_finite()) else {
        return DASH.into();
    };
    // The boundaries sit where rounding would otherwise carry into the next unit
    // and print "1000k".
    match value.abs() {
        m if m > 0.0 && m < 1.0 => format!("{value:.2}"),
        m if m < 999.5 => format!("{}", value.round() as i64),
        m if m < 999_500.0 => trim(value / 1e3) + "k",
        m if m < 999_500_000.0 => trim(value / 1e6) + "M",
        _ => trim(value / 1e9) + "B",
    }
}

/// Milliseconds in, human units out: `430 µs`, `12.4 ms`, `1.83 s`.
pub fn duration(milliseconds: impl Into<Option<f64>>) -> String {
    let Some(ms) = milliseconds.into().filter(|v| v.is_finite()) else {
        return DASH.into();
    };
    if ms < 0.001 {
        return "0 ms".into();
    }
    if ms < 0.9995 {
        return trim(ms * 1e3) + " µs";
    }
    if ms < 999.5 {
        return trim(ms) + " ms";
    }
    if ms < 59_950.0 {
        return trim(ms / 1e3) + " s";
    }
    // Round to the tenth shown before splitting, so 1m 59.99s becomes 2m 0s and
    // not 1m 60s.
    let tenths = (ms / 100.0).round();
    let minutes = (tenths / 600.0).floor();
    format!(
        "{}m {}s",
        minutes as i64,
        trim((tenths - minutes * 600.0) / 10.0)
    )
}

/// Postgres reports block counts; 8kB per block is the near-universal default.
pub fn blocks(count: i64) -> String {
    bytes(count as f64 * 8_192.0)
}

pub fn bytes(value: f64) -> String {
    let units = ["B", "kB", "MB", "GB", "TB"];
    let mut remaining = value;
    let mut index = 0;
    while remaining >= 1_023.5 && index < units.len() - 1 {
        remaining /= 1_024.0;
        index += 1;
    }
    format!("{} {}", trim(remaining), units[index])
}

/// Kilobytes in, which is what `Sort Space Used` reports.
pub fn kilobytes(value: f64) -> String {
    bytes(value * 1_024.0)
}

/// A share of a plan. Small ones keep a decimal: "0%" for three different nodes
/// says nothing.
pub fn share(fraction: f64) -> String {
    let decimals = usize::from(fraction < 0.1);
    format!("{:.decimals$}%", fraction * 100.0)
}

/// `0.42` -> `42%`
pub fn percent(fraction: f64) -> String {
    format!("{:.0}%", fraction * 100.0)
}

/// Estimation error as a multiplier: `60x`, `1.4x`.
pub fn factor(value: f64) -> String {
    if value >= 10.0 {
        format!("{}x", value.round() as i64)
    } else {
        trim(value) + "x"
    }
}

/// Three significant figures, without trailing zeros.
fn trim(value: f64) -> String {
    let decimals = match value.abs() {
        m if m >= 100.0 => 0,
        m if m >= 10.0 => 1,
        _ => 2,
    };
    let text = format!("{value:.decimals$}");
    if text.contains('.') {
        text.trim_end_matches('0').trim_end_matches('.').into()
    } else {
        text
    }
}
