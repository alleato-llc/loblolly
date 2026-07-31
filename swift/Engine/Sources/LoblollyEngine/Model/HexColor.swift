import Foundation

/// An sRGB colour that round-trips through `"#RRGGBB"` or `"#RRGGBBAA"`.
///
/// Ported from the sibling `soroban` project so a theme file written for either
/// app reads the same way. Deliberately not a SwiftUI `Color`: keeping the model
/// free of SwiftUI is what lets the derivation below be unit-tested, since the
/// test target compiles `Model`/`Analysis`/`Layout`/`Query` only.
public struct HexColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6 || text.count == 8,
              let value = UInt64(text, radix: 16) else { return nil }
        let channel: (Int) -> Double = { Double((value >> $0) & 0xFF) / 255 }
        if text.count == 8 {
            self.init(red: channel(24), green: channel(16),
                      blue: channel(8), alpha: channel(0))
        } else {
            self.init(red: channel(16), green: channel(8), blue: channel(0))
        }
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let parsed = HexColor(hex: text) else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "expected #RRGGBB or #RRGGBBAA, got '\(text)'"))
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hexString)
    }

    public var hexString: String {
        let byte: (Double) -> String = { String(format: "%02X", Int(($0 * 255).rounded())) }
        var text = "#" + byte(red) + byte(green) + byte(blue)
        if alpha < 1 { text += byte(alpha) }
        return text
    }

    /// Perceived brightness, 0...1, using the Rec. 601 weighting.
    ///
    /// Used to check that derived colours stay far enough apart to read, which
    /// is the thing most likely to break on an unusual palette.
    public var luminance: Double {
        0.299 * red + 0.587 * green + 0.114 * blue
    }

    /// Relative luminance as WCAG defines it: sRGB channels linearised, then
    /// weighted for human sensitivity.
    ///
    /// Not the same thing as `luminance` above, which is the cheap Rec. 601
    /// approximation and is fine for "is this colour light or dark" but wrong
    /// for "can this be read". Gamma matters: two colours 0.1 apart in Rec. 601
    /// can be comfortably readable at one end of the range and invisible at the
    /// other.
    public var relativeLuminance: Double {
        let linear: (Double) -> Double = { channel in
            channel <= 0.03928
                ? channel / 12.92
                : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG contrast ratio against another colour, 1 (identical) to 21
    /// (black on white).
    ///
    /// The reference points: 4.5 is the minimum for body text, 3.0 for large
    /// text and UI elements. Anything under about 2 is decoration, not text.
    public func contrast(with other: HexColor) -> Double {
        let a = relativeLuminance
        let b = other.relativeLuminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Blends toward `destination` until contrast against `background` falls to
    /// `target`, and no further.
    ///
    /// This is how the text greys are derived. Picking a blend *fraction*
    /// instead -- 45% of the way to the panel, say -- produces a different
    /// amount of contrast on every palette, which is exactly the bug this
    /// replaces: the same fraction that read as "quiet" on GitHub Light was
    /// invisible on Solarized Light.
    public func blended(
        toward destination: HexColor,
        untilContrast target: Double,
        against background: HexColor
    ) -> HexColor {
        guard contrast(with: background) > target else { return self }

        // Contrast falls monotonically as we approach the background, so a
        // bisection lands on the fraction that hits the target. 24 steps is
        // finer than 8-bit colour can represent.
        var low = 0.0
        var high = 1.0
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if blended(with: destination, amount: mid).contrast(with: background) > target {
                low = mid
            } else {
                high = mid
            }
        }
        return blended(with: destination, amount: high)
    }

    /// Linear interpolation toward another colour. `amount` 0 returns self.
    public func blended(with other: HexColor, amount: Double) -> HexColor {
        let t = min(max(amount, 0), 1)
        return HexColor(
            red: red + (other.red - red) * t,
            green: green + (other.green - green) * t,
            blue: blue + (other.blue - blue) * t,
            alpha: alpha + (other.alpha - alpha) * t)
    }

    /// Moves toward black. Used for the canvas vignette.
    public func darkened(_ amount: Double) -> HexColor {
        blended(with: HexColor(red: 0, green: 0, blue: 0), amount: amount)
    }
}
