import Foundation

/// The set of palettes available to choose from.
///
/// Built-ins ship as JSON in the app bundle; users can add their own by
/// dropping files into Application Support. Loading is deliberately forgiving:
/// a corrupt or unreadable file is skipped rather than fatal, because nothing
/// about styling justifies refusing to start.
///
/// The loading shape follows the sibling `soroban` project so a theme file
/// written for either app behaves the same way here.
public struct ThemeCatalog: Sendable {
    /// Every palette, deduplicated by name and sorted for display.
    public let palettes: [Palette]

    public static let darkFallbackName = "Loblolly Dark"
    public static let lightFallbackName = "Loblolly Light"

    public init(palettes: [Palette]) {
        var seen = Set<String>()
        var unique: [Palette] = []
        for palette in palettes where !seen.contains(palette.name) {
            seen.insert(palette.name)
            unique.append(palette)
        }
        // Never empty: a picker with no options is worse than a wrong colour.
        self.palettes = unique.isEmpty
            ? [Palette.builtInDark, Palette.builtInLight]
            : unique.sorted { $0.name < $1.name }
    }

    // MARK: Lookup

    public var darkPalettes: [Palette] { palettes.filter(\.isDark) }
    public var lightPalettes: [Palette] { palettes.filter { !$0.isDark } }

    /// Resolves a stored name, falling back when it no longer exists — a theme
    /// file can be deleted between launches.
    public func palette(named name: String, isDark: Bool) -> Palette {
        if let match = palettes.first(where: { $0.name == name }) { return match }
        return defaultPalette(isDark: isDark)
    }

    public func defaultPalette(isDark: Bool) -> Palette {
        let preferred = isDark ? Self.darkFallbackName : Self.lightFallbackName
        if let named = palettes.first(where: { $0.name == preferred }) { return named }
        if let anyMatching = palettes.first(where: { $0.isDark == isDark }) {
            return anyMatching
        }
        return isDark ? .builtInDark : .builtInLight
    }

    // MARK: Loading

    /// Where users drop their own themes. Created on first access so the
    /// "Reveal Themes Folder" button always has somewhere to open.
    public static var userThemesDirectory: URL? {
        guard let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let directory = support.appendingPathComponent("Loblolly/Themes", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Built-ins from the bundle, then user themes. A user file whose name
    /// matches a built-in is ignored rather than overriding it, so a broken
    /// override cannot make a shipped theme disappear.
    public static func load(bundle: Bundle = .main) -> ThemeCatalog {
        var urls = bundle.urls(forResourcesWithExtension: "json", subdirectory: "themes") ?? []
        if urls.isEmpty {
            // XcodeGen can flatten a folder resource into the bundle root.
            urls = (bundle.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? [])
        }
        let userURLs = userThemesDirectory.flatMap {
            try? FileManager.default
                .contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        } ?? []

        return ThemeCatalog(palettes: decode(urls + userURLs))
    }

    /// Decodes what it can. Non-theme JSON in the bundle (the query samples,
    /// for one) simply fails to decode and is skipped.
    public static func decode(_ urls: [URL]) -> [Palette] {
        let decoder = JSONDecoder()
        return urls.compactMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(Palette.self, from: data)
        }
    }
}

// MARK: - Compiled-in safety net

extension Palette {
    /// Used when the bundle is missing or unreadable, and by previews.
    /// Mirrors `Themes/loblolly-dark.json`.
    public static let builtInDark = Palette(
        name: ThemeCatalog.darkFallbackName,
        isDark: true,
        bg: HexColor(hex: "#0E1116")!,
        surface: HexColor(hex: "#161A21")!,
        ink: HexColor(hex: "#E8ECF3")!,
        muted: HexColor(hex: "#98A1B0")!,
        hairline: HexColor(hex: "#2A303B")!,
        accent: HexColor(hex: "#64A0FF")!,
        success: HexColor(hex: "#5AB9F5")!,
        warn: HexColor(hex: "#F5C544")!,
        danger: HexColor(hex: "#FF4E6A")!)

    /// Mirrors `Themes/loblolly-light.json`.
    public static let builtInLight = Palette(
        name: ThemeCatalog.lightFallbackName,
        isDark: false,
        bg: HexColor(hex: "#EDEFF4")!,
        surface: HexColor(hex: "#FFFFFF")!,
        ink: HexColor(hex: "#14181F")!,
        muted: HexColor(hex: "#5A626F")!,
        hairline: HexColor(hex: "#D8DCE4")!,
        accent: HexColor(hex: "#2F6FEB")!,
        success: HexColor(hex: "#1F6FB2")!,
        warn: HexColor(hex: "#9A7400")!,
        danger: HexColor(hex: "#D1224B")!)
}
