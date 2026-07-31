import Foundation
import Testing
@testable import LoblollyEngine

@Suite("Hex colour")
struct HexColorTests {

    @Test("Parses both lengths, and rejects anything else")
    func parsing() {
        let red = HexColor(hex: "#FF0000")
        #expect(red?.red == 1)
        #expect(red?.green == 0)
        #expect(red?.alpha == 1)

        #expect(HexColor(hex: "#0000FF80")?.alpha ?? 1 < 0.51)
        // Leading # optional, whitespace tolerated.
        #expect(HexColor(hex: "  00FF00 ")?.green == 1)

        for bad in ["", "#", "#FFF", "#GGGGGG", "#FF00", "not a colour"] {
            #expect(HexColor(hex: bad) == nil, "accepted \(bad)")
        }
    }

    @Test("Round-trips through encode and decode")
    func roundTrip() throws {
        for hex in ["#282A36", "#FDF6E3", "#5DFF8A"] {
            let original = try #require(HexColor(hex: hex))
            let data = try JSONEncoder().encode(original)
            let decoded = try JSONDecoder().decode(HexColor.self, from: data)
            #expect(decoded == original)
            #expect(original.hexString == hex)
        }
    }

    @Test("Blending is bounded and ordered")
    func blending() throws {
        let black = try #require(HexColor(hex: "#000000"))
        let white = try #require(HexColor(hex: "#FFFFFF"))

        #expect(black.blended(with: white, amount: 0) == black)
        #expect(black.blended(with: white, amount: 1) == white)
        #expect(black.blended(with: white, amount: 0.5).luminance > black.luminance)
        // Out-of-range amounts clamp rather than overshoot.
        #expect(black.blended(with: white, amount: 5) == white)
        #expect(black.blended(with: white, amount: -3) == black)
    }
}

@Suite("Theme catalog")
struct ThemeCatalogTests {

    @Test("All ten themes ship and decode")
    func bundledThemesLoad() {
        let palettes = Fixtures.palettes()
        #expect(palettes.count == 10, "found \(palettes.map(\.name).sorted())")

        // The eight from the sibling Rust project, by name.
        let expected = [
            "Dracula", "Nord", "Gruvbox Dark", "Solarized Dark", "Solarized Light",
            "GitHub Light", "Neon Nights", "Phosphor",
        ]
        let names = Set(palettes.map(\.name))
        for name in expected {
            #expect(names.contains(name), "missing \(name)")
        }
        #expect(names.contains("Loblolly Dark"))
        #expect(names.contains("Loblolly Light"))
    }

    @Test("Names are unique — a duplicate would silently shadow a theme")
    func namesUnique() {
        let names = Fixtures.palettes().map(\.name)
        #expect(Set(names).count == names.count)
    }

    /// A picker with no options is a dead end, so each appearance needs at
    /// least one palette. This is the reason Loblolly Light exists: only two of
    /// the eight upstream themes are light.
    @Test("Both appearances have options")
    func bothAppearancesCovered() {
        let catalog = ThemeCatalog(palettes: Fixtures.palettes())
        #expect(!catalog.lightPalettes.isEmpty)
        #expect(!catalog.darkPalettes.isEmpty)
        #expect(catalog.darkPalettes.count >= 6)
    }

    @Test("isDark matches the upstream classification")
    func darkFlags() {
        let byName = Dictionary(
            uniqueKeysWithValues: Fixtures.palettes().map { ($0.name, $0.isDark) })
        for name in ["Dracula", "Nord", "Gruvbox Dark", "Solarized Dark",
                     "Neon Nights", "Phosphor", "Loblolly Dark"] {
            #expect(byName[name] == true, "\(name) should be dark")
        }
        for name in ["Solarized Light", "GitHub Light", "Loblolly Light"] {
            #expect(byName[name] == false, "\(name) should be light")
        }
    }

    @Test("An unknown or deleted theme name falls back instead of failing")
    func lookupFallsBack() {
        let catalog = ThemeCatalog(palettes: Fixtures.palettes())
        // A theme file the user deleted between launches.
        #expect(catalog.palette(named: "Nonexistent", isDark: true).isDark)
        #expect(!catalog.palette(named: "Nonexistent", isDark: false).isDark)
        #expect(catalog.palette(named: "Dracula", isDark: true).name == "Dracula")
    }

    @Test("An empty catalog still yields usable palettes")
    func emptyCatalogHasFallbacks() {
        let catalog = ThemeCatalog(palettes: [])
        #expect(!catalog.palettes.isEmpty)
        #expect(!catalog.lightPalettes.isEmpty)
        #expect(!catalog.darkPalettes.isEmpty)
    }

    @Test("Duplicate names collapse to the first")
    func duplicatesDeduped() {
        let catalog = ThemeCatalog(palettes: [.builtInDark, .builtInDark, .builtInLight])
        #expect(catalog.palettes.count == 2)
    }

    @Test("Non-theme JSON is skipped, not fatal")
    func nonThemeJSONIgnored() {
        // The app bundles fixtures and themes side by side, so the loader is
        // routinely handed JSON that is not a palette. Feed it the real
        // offenders rather than a synthetic one.
        let notThemes = [
            Fixtures.repositoryRoot.appendingPathComponent("fixtures/queries.json"),
            Fixtures.plansDirectory.appendingPathComponent("sample-plan-limit.json"),
        ]
        for url in notThemes {
            #expect(FileManager.default.fileExists(atPath: url.path),
                    "expected \(url.lastPathComponent) to exist")
        }
        #expect(ThemeCatalog.decode(notThemes).isEmpty)

        // Mixed in with a real theme, only the theme survives.
        let mixed = notThemes
            + [Fixtures.themesDirectory.appendingPathComponent("dracula.json")]
        #expect(ThemeCatalog.decode(mixed).map(\.name) == ["Dracula"])
    }
}

@Suite("Derived palette roles")
struct PaletteDerivationTests {

    /// Text has to be readable on its background in *every* palette, including
    /// the awkward ones. Phosphor is nearly monochrome green and Solarized
    /// Light is low-contrast by design, so this is the assertion most likely to
    /// catch a bad derivation.
    @Test("Text separates from its background on every palette")
    func textContrast() {
        for palette in Fixtures.palettes() {
            let gap = abs(palette.textPrimary.luminance - palette.canvasBase.luminance)
            #expect(gap > 0.25, "\(palette.name): textPrimary vs canvasBase gap \(gap)")

            let secondary = abs(palette.textSecondary.luminance - palette.canvasBase.luminance)
            #expect(secondary > 0.08, "\(palette.name): textSecondary gap \(secondary)")

            // Tertiary is quieter than secondary, but must not vanish.
            let tertiary = abs(palette.textTertiary.luminance - palette.canvasBase.luminance)
            #expect(tertiary > 0.03, "\(palette.name): textTertiary gap \(tertiary)")
            #expect(tertiary <= secondary + 0.001, "\(palette.name): tertiary louder than secondary")
        }
    }

    @Test("The five severity levels stay visually distinct")
    func severityDistinct() {
        for palette in Fixtures.palettes() {
            let colours = SeverityLevel.allCases.map { palette.severityColor($0) }
            #expect(Set(colours).count == colours.count,
                    "\(palette.name): two severity levels share a colour")

            // .high is interpolated between warn and danger, so confirm it
            // actually lands between them rather than on top of one.
            let high = palette.severityColor(.high)
            #expect(high != palette.warn)
            #expect(high != palette.danger)
        }
    }

    /// The ramp must read cool-to-hot. Phosphor's roles are almost all green,
    /// which is exactly the case that could flatten it.
    @Test("The heat ramp progresses across its whole range")
    func heatRampProgresses() {
        for palette in Fixtures.palettes() {
            let samples = stride(from: 0.0, through: 1.0, by: 0.1).map { palette.heat($0) }
            #expect(Set(samples).count > 5, "\(palette.name): heat ramp barely varies")

            // Ends must differ substantially, or "cheap" and "hot" look alike.
            let ends = samples.first!.blended(with: samples.last!, amount: 0)
            #expect(ends == samples.first!)
            let distance = abs(samples.first!.red - samples.last!.red)
                + abs(samples.first!.green - samples.last!.green)
                + abs(samples.first!.blue - samples.last!.blue)
            #expect(distance > 0.3, "\(palette.name): heat ends too similar (\(distance))")
        }
    }

    @Test("Heat is clamped outside 0...1")
    func heatClamped() {
        let palette = Palette.builtInDark
        #expect(palette.heat(-1) == palette.heat(0))
        #expect(palette.heat(5) == palette.heat(1))
    }

    @Test("Syntax colours differ from each other and from the editor background")
    func syntaxColours() {
        for palette in Fixtures.palettes() {
            let colours = [
                palette.syntaxKeyword, palette.syntaxString,
                palette.syntaxNumber, palette.syntaxComment,
            ]
            #expect(Set(colours).count == colours.count,
                    "\(palette.name): two token kinds share a colour")
            for colour in colours {
                let gap = abs(colour.luminance - palette.panel.luminance)
                #expect(gap > 0.04, "\(palette.name): a syntax colour vanishes into the panel")
            }
        }
    }

    @Test("Surfaces are layered, not identical")
    func surfacesDiffer() {
        for palette in Fixtures.palettes() {
            // The vignette darkens the canvas edge; if it matched, the depth
            // effect would disappear.
            #expect(palette.canvasVignette != palette.canvasBase, "\(palette.name)")
            #expect(palette.cardFillRaised != palette.cardFill, "\(palette.name)")
            #expect(palette.panelAlt != palette.panel, "\(palette.name)")
        }
    }

    /// `Model` cannot see `Analysis`, so `SeverityLevel` mirrors `Severity`.
    /// If one gains a case the other must too.
    @Test("SeverityLevel and Severity stay in step")
    func severityEnumsMatch() {
        #expect(SeverityLevel.allCases.count == Severity.allCases.count)
        #expect(SeverityLevel.allCases.map(\.rawValue)
                == Severity.allCases.map(\.rawValue))
    }
}
