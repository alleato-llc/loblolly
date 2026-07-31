import Foundation

/// Compact formatters shared by the canvas, the summary and the inspector.
///
/// Node cards are small, so these bias hard toward brevity: three significant
/// figures at most, and units that keep the number under four characters
/// wherever possible.
public enum Fmt {
    /// `1.2M`, `48.3k`, `912`
    public static func rows(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        let magnitude = abs(value)
        switch magnitude {
        case 0..<1 where magnitude > 0:
            return String(format: "%.2f", value)
        case 0..<1_000:
            return String(Int(value.rounded()))
        case 1_000..<1_000_000:
            return trim(value / 1_000) + "k"
        case 1_000_000..<1_000_000_000:
            return trim(value / 1_000_000) + "M"
        default:
            return trim(value / 1_000_000_000) + "B"
        }
    }

    /// Milliseconds in, human units out: `430 µs`, `12.4 ms`, `1.83 s`.
    public static func duration(_ milliseconds: Double?) -> String {
        guard let milliseconds, milliseconds.isFinite else { return "—" }
        if milliseconds < 0.001 { return "0 ms" }
        if milliseconds < 1 {
            return trim(milliseconds * 1_000) + " µs"
        }
        if milliseconds < 1_000 {
            return trim(milliseconds) + " ms"
        }
        if milliseconds < 60_000 {
            return trim(milliseconds / 1_000) + " s"
        }
        let minutes = Int(milliseconds / 60_000)
        let seconds = (milliseconds - Double(minutes) * 60_000) / 1_000
        return "\(minutes)m \(trim(seconds))s"
    }

    /// Postgres reports block counts; 8kB per block is the near-universal default.
    public static func blocks(_ count: Int) -> String {
        bytes(Double(count) * 8_192)
    }

    public static func bytes(_ value: Double) -> String {
        let units = ["B", "kB", "MB", "GB", "TB"]
        var remaining = value
        var index = 0
        while remaining >= 1_024, index < units.count - 1 {
            remaining /= 1_024
            index += 1
        }
        return trim(remaining) + " " + units[index]
    }

    /// Kilobytes in (what `Sort Space Used` reports), human units out.
    public static func kilobytes(_ value: Double) -> String {
        bytes(value * 1_024)
    }

    /// A share of a plan, with precision that adapts to magnitude.
    ///
    /// Small shares need a decimal to stay distinguishable -- "0%" for three
    /// different nodes tells you nothing -- while large ones read better whole.
    public static func share(_ fraction: Double) -> String {
        percent(fraction, decimals: fraction < 0.1 ? 1 : 0)
    }

    /// `0.42` -> `42%`
    public static func percent(_ fraction: Double, decimals: Int = 0) -> String {
        String(format: "%.\(decimals)f%%", fraction * 100)
    }

    /// Estimation error, phrased as a multiplier: `60x`, `1.4x`.
    public static func factor(_ value: Double) -> String {
        value >= 10 ? "\(Int(value.rounded()))x" : trim(value) + "x"
    }

    /// Three significant figures, without a trailing `.0`.
    private static func trim(_ value: Double) -> String {
        let magnitude = abs(value)
        let text: String
        if magnitude >= 100 {
            text = String(format: "%.0f", value)
        } else if magnitude >= 10 {
            text = String(format: "%.1f", value)
        } else {
            text = String(format: "%.2f", value)
        }
        // Strip a trailing ".00" / ".0" so cards read "12 ms" not "12.00 ms".
        if text.contains(".") {
            var trimmed = text
            while trimmed.hasSuffix("0") { trimmed.removeLast() }
            if trimmed.hasSuffix(".") { trimmed.removeLast() }
            return trimmed
        }
        return text
    }
}
