import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Parola

@Suite("Theme color model")
struct ThemeTests {

    @Test("parses #RRGGBB into normalized components", arguments: [
        ("#000000", RGBA(0, 0, 0, 1)),
        ("#FFFFFF", RGBA(1, 1, 1, 1)),
        ("#FF0000", RGBA(1, 0, 0, 1)),
        ("#00FF00", RGBA(0, 1, 0, 1)),
        ("#0000FF", RGBA(0, 0, 1, 1)),
    ])
    func parsesSixDigitHex(input: String, expected: RGBA) throws {
        let parsed = try #require(RGBA(hex: input))
        #expect(parsed == expected)
    }

    @Test("parses #RRGGBBAA including the alpha channel")
    func parsesEightDigitHex() throws {
        let opaque = try #require(RGBA(hex: "#112233FF"))
        #expect(opaque.a == 1)
        #expect(opaque.r == Double(0x11) / 255)
        #expect(opaque.g == Double(0x22) / 255)
        #expect(opaque.b == Double(0x33) / 255)

        let half = try #require(RGBA(hex: "#11223380"))
        #expect(half.a == Double(0x80) / 255)
    }

    @Test("accepts hex with no leading hash")
    func parsesWithoutHash() throws {
        let withHash = try #require(RGBA(hex: "#3366CC"))
        let without = try #require(RGBA(hex: "3366CC"))
        #expect(withHash == without)
    }

    @Test("is case-insensitive")
    func parsesLowercase() throws {
        let upper = try #require(RGBA(hex: "#AABBCC"))
        let lower = try #require(RGBA(hex: "#aabbcc"))
        #expect(upper == lower)
    }

    @Test("trims surrounding whitespace before parsing")
    func parsesWithWhitespace() throws {
        let trimmed = try #require(RGBA(hex: "  #ABCDEF  "))
        let direct = try #require(RGBA(hex: "#ABCDEF"))
        #expect(trimmed == direct)
    }

    @Test("rejects malformed input", arguments: [
        "",
        "#",
        "#FFF",
        "#FFFFF",
        "#FFFFFFF",
        "#GGGGGG",
        "#12345G",
        "not a color",
        "#FFFFFFFFF",
    ])
    func rejectsBadHex(input: String) {
        #expect(RGBA(hex: input) == nil)
    }

    @Test("hex emits an uppercase six-digit string and drops alpha")
    func hexString() {
        #expect(RGBA(0, 0, 0).hex == "#000000")
        #expect(RGBA(1, 1, 1).hex == "#FFFFFF")
        #expect(RGBA(1, 0, 0).hex == "#FF0000")
        #expect(RGBA(0.2, 0.4, 0.6, 0.5).hex == "#336699")
    }

    @Test("hex rounds component values to the nearest byte")
    func hexRounds() {
        let nearlyOne = RGBA(254.6 / 255, 0, 0)
        #expect(nearlyOne.hex == "#FF0000")
    }

    @Test("six-digit hex survives a parse then re-encode round-trip", arguments: [
        "#000000", "#FFFFFF", "#123456", "#ABCDEF", "#778899",
    ])
    func hexRoundTrip(input: String) throws {
        let parsed = try #require(RGBA(hex: input))
        #expect(parsed.hex == input)
    }
}

@Suite("Theme palette and presets")
struct ThemePaletteTests {

    @Test("every preset carries a non-empty label and a stable id")
    func presetLabelsAndIds() {
        for preset in ThemePreset.allCases {
            #expect(preset.label.isEmpty == false)
            #expect(preset.id == preset.rawValue)
        }
    }

    @Test("preset labels map to the marketing names")
    func presetLabelMapping() {
        #expect(ThemePreset.slate.label == "Slate")
        #expect(ThemePreset.terracotta.label == "Terracotta")
        #expect(ThemePreset.blue.label == "Ocean")
        #expect(ThemePreset.teal.label == "Sea")
        #expect(ThemePreset.sage.label == "Sage")
        #expect(ThemePreset.indigo.label == "Indigo")
        #expect(ThemePreset.mint.label == "Forest")
        #expect(ThemePreset.graphite.label == "Mono")
    }

    /// The Customization pane draws `allCases` in order, so declaration order is the swatch order: the default first.
    @Test("sage is the default and leads the swatch row")
    func defaultPresetLeadsTheRow() {
        #expect(ThemePreset.defaultPreset == .sage)
        #expect(ThemePreset.allCases.map(\.rawValue) == [
            "sage", "slate", "terracotta", "blue", "teal", "indigo",
            "mint", "purple", "pink", "yellow", "graphite",
        ])
    }

    @Test("the accents the owner picked keep the values they were shot with")
    func pinnedAccentValues() throws {
        let expected: [ThemePreset: (light: RGBA, dark: RGBA)] = [
            .slate: (RGBA(0.33, 0.45, 0.62), RGBA(0.52, 0.64, 0.80)),
            .terracotta: (RGBA(0.78, 0.42, 0.25), RGBA(0.93, 0.58, 0.41)),
            .teal: (RGBA(0.13, 0.52, 0.58), RGBA(0.33, 0.70, 0.76)),
            .sage: (RGBA(0.36, 0.53, 0.42), RGBA(0.55, 0.72, 0.60)),
            .indigo: (RGBA(0.35, 0.34, 0.84), RGBA(0.49, 0.48, 0.93)),
        ]
        for (preset, values) in expected {
            guard case .dynamic(let light, let dark) = preset.accent else {
                Issue.record("\(preset.rawValue) is expected to be a dynamic color")
                continue
            }
            #expect(light == values.light, "\(preset.rawValue) light")
            #expect(dark == values.dark, "\(preset.rawValue) dark")
        }
    }

    /// A custom palette seeded from Sage never keeps its brand fill and ink once its own accent moves on — they're matched by the live accent value, never stored on the palette.
    @Test("Sage's brand fill and ink don't outlive a palette's own accent")
    func sageOverrideDoesNotOutliveItsAccent() {
        var palette = ThemePreset.sage.palette
        #expect(palette.accentFill == ThemePreset.sage.palette.accentFill)
        #expect(palette.accentInk == ThemePreset.sage.palette.accentInk)

        palette.accent = ThemePreset.teal.accent
        #expect(palette.accentFill != ThemePreset.sage.palette.accentFill)
        #expect(palette.accentInk != ThemePreset.sage.palette.accentInk)
        #expect(palette.accentFill == ThemePreset.teal.palette.accentFill)
    }

    @Test("a preset palette uses the system primary color and the shared neutrals")
    func presetPaletteShape() {
        let palette = ThemePreset.blue.palette
        #expect(palette.textPrimary == .system(.primary))
        #expect(palette.textSecondary == ThemePalette.sharedNeutrals.textSecondary)
        #expect(palette.danger == ThemePalette.sharedNeutrals.danger)
        #expect(palette.canvas == ThemePalette.sharedNeutrals.canvas)
        #expect(palette.surface == ThemePalette.sharedNeutrals.surface)
        #expect(palette.accent == ThemePreset.blue.accent)
    }

    @Test("uniform builds a dynamic color with matching light and dark values")
    func uniformColor() {
        let rgba = RGBA(0.1, 0.2, 0.3)
        #expect(ThemeColor.uniform(rgba) == .dynamic(light: rgba, dark: rgba))
    }

    @Test("custom palette wraps every editable color as a uniform token")
    func customPalette() {
        let palette = ThemePalette.custom(
            accent: .red, canvas: .white, surface: .white, surfaceElevated: .gray,
            divider: .black, textPrimary: .black, textSecondary: .gray
        )
        #expect(palette.accent.isUniform)
        #expect(palette.canvas.isUniform)
        #expect(palette.textPrimary.isUniform)
        #expect(palette.success == ThemePalette.sharedNeutrals.success)
        #expect(palette.warning == ThemePalette.sharedNeutrals.warning)
        #expect(palette.danger == ThemePalette.sharedNeutrals.danger)
    }

    /// What the build before the Increase Contrast case wrote to the defaults; a user's palette has to keep decoding.
    @Test("a custom palette saved before the Increase Contrast case still decodes")
    func palettesSavedBeforeIncreasedContrastDecode() throws {
        let saved = #"{"accent":{"dynamic":{"dark":{"a":1,"b":0.6,"g":0.4,"r":0.2},"light":{"a":1,"b":0.6,"g":0.4,"r":0.2}}},"canvas":{"dynamic":{"dark":{"a":1,"b":0.098,"g":0.098,"r":0.098},"light":{"a":1,"b":0.97,"g":0.972,"r":0.972}}},"danger":{"dynamic":{"dark":{"a":1,"b":0.271,"g":0.259,"r":1},"light":{"a":1,"b":0.235,"g":0.22,"r":1}}},"divider":{"dynamic":{"dark":{"a":0.08,"b":1,"g":1,"r":1},"light":{"a":0.08,"b":0,"g":0,"r":0}}},"success":{"dynamic":{"dark":{"a":1,"b":0.42,"g":0.74,"r":0.32},"light":{"a":1,"b":0.42,"g":0.74,"r":0.32}}},"surface":{"dynamic":{"dark":{"a":1,"b":0.157,"g":0.157,"r":0.157},"light":{"a":1,"b":1,"g":1,"r":1}}},"surfaceElevated":{"dynamic":{"dark":{"a":1,"b":0.196,"g":0.196,"r":0.196},"light":{"a":1,"b":0.945,"g":0.945,"r":0.945}}},"textPrimary":{"system":{"_0":"primary"}},"textSecondary":{"dynamic":{"dark":{"a":1,"b":0.63,"g":0.63,"r":0.63},"light":{"a":1,"b":0.412,"g":0.412,"r":0.412}}},"warning":{"dynamic":{"dark":{"a":1,"b":0.2,"g":0.66,"r":0.95},"light":{"a":1,"b":0.2,"g":0.66,"r":0.95}}}}"#
        let palette = try JSONDecoder().decode(ThemePalette.self, from: Data(saved.utf8))
        #expect(palette.accent == .uniform(RGBA(0.2, 0.4, 0.6)))
        #expect(palette.textPrimary == .system(.primary))
        #expect(palette.divider == .dynamic(light: RGBA(0, 0, 0, 0.08), dark: RGBA(1, 1, 1, 0.08)))

        let preset = ThemePreset.slate.palette
        #expect(try JSONDecoder().decode(ThemePalette.self, from: JSONEncoder().encode(preset)) == preset)
    }

    @Test("a custom palette seeded from a preset keeps the divider's and primary text's transparency")
    func seededPaletteKeepsAlpha() {
        let preset = ThemePreset.slate.palette
        let palette = ThemePalette.custom(
            accent: .red, canvas: .white, surface: .white, surfaceElevated: .gray,
            divider: preset.divider.editableColor(dark: true),
            textPrimary: preset.textPrimary.editableColor(dark: true),
            textSecondary: .gray
        )
        #expect(abs(palette.divider.appearanceVariants.dark.a - 0.08) < 0.001)
        #expect(palette.textPrimary.appearanceVariants.dark.a < 0.9)
    }

    @Test("an editor well's colour round-trips with its transparency")
    func wellRoundTripKeepsAlpha() {
        var palette = ThemePreset.slate.palette
        palette.divider = .uniform(RGBA(1, 1, 1, 0.08))

        let unchanged = palette.setting(\.divider, to: palette.divider.editableColor)
        #expect(abs(unchanged.divider.appearanceVariants.light.a - 0.08) < 0.001)
        #expect(abs(unchanged.divider.appearanceVariants.dark.a - 0.08) < 0.001)

        let picked = Color(nsColor: NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 0.3))
        let edited = palette.setting(\.divider, to: picked)
        #expect(abs(edited.divider.appearanceVariants.light.a - 0.3) < 0.001)
        #expect(edited.divider.appearanceVariants.light.hex == RGBA(0.2, 0.4, 0.6).hex)
        #expect(edited.accent == palette.accent)
    }

    @Test("a colour well edits opacity exactly when a preset draws its token translucent")
    @MainActor
    func wellsEditOpacityWhereTokensAreTranslucent() {
        for well in CustomPaletteWell.all {
            let translucent = ThemePreset.allCases.contains { preset in
                let variants = preset.palette[keyPath: well.keyPath].appearanceVariants
                return variants.light.a < 1 || variants.dark.a < 1
            }
            #expect(well.supportsOpacity == translucent, "\(well.label)")
        }
        #expect(CustomPaletteWell.all.filter(\.supportsOpacity).map(\.label) == ["Divider", "Primary text"])
    }

    @Test("selection resolves a preset case to that preset's palette")
    func selectionPreset() {
        let selection = ThemeSelection.preset(.mint)
        #expect(selection.palette == ThemePreset.mint.palette)
        #expect(selection.isCustom == false)
    }

    @Test("selection passes a custom palette through untouched")
    func selectionCustom() {
        let palette = ThemePreset.purple.palette
        let selection = ThemeSelection.custom(palette)
        #expect(selection.palette == palette)
        #expect(selection.isCustom)
    }

    @Test("legible foreground picks whichever ink wins the direct contrast comparison, not a fixed luminance line")
    func legibleForegroundPicksTheHigherContrastInk() throws {
        guard case .dynamic(let amberLight, _) = ThemePreset.yellow.accent,
              case .dynamic(_, let terracottaDark) = ThemePreset.terracotta.accent,
              case .dynamic(_, let graphiteDark) = ThemePreset.graphite.accent,
              case .dynamic(_, let slateDark) = ThemePreset.slate.accent else {
            Issue.record("preset accents are expected to be dynamic colors")
            return
        }
        let white = RGBA(1, 1, 1)
        let black = RGBA(0.08, 0.08, 0.08)
        for (name, rgba) in [("amber light", amberLight), ("terracotta dark", terracottaDark), ("graphite dark", graphiteDark)] {
            let chosen = rgba.legibleForeground
            let alternative = chosen.hex == white.hex ? black : white
            #expect(chosen.contrast(against: rgba) >= alternative.contrast(against: rgba), "\(name)")
        }

        // Slate-dark's luminance (~0.356) sits above the true white/black crossover (~0.195 for #141414).
        #expect(slateDark.relativeLuminance < 0.55)
        #expect(slateDark.legibleForeground.hex == black.hex)
        #expect(slateDark.legibleForeground.contrast(against: slateDark) >= 4.5)
    }

    /// Terracotta light's raw contrast is white 3.75 / black 4.90 — `legibleForeground` must pick the higher one.
    @Test("light terracotta's raw accent takes a dark foreground, clearing full text AA")
    func lightTerracottaTakesADarkForeground() throws {
        guard case .dynamic(let terracottaLight, _) = ThemePreset.terracotta.accent else {
            Issue.record("terracotta's accent is expected to be a dynamic color")
            return
        }
        let chosen = terracottaLight.legibleForeground
        #expect(chosen.hex == RGBA(0.08, 0.08, 0.08).hex)
        #expect(chosen.contrast(against: terracottaLight) >= 4.5)
    }

    @Test("the default accent keeps a white foreground on the fill a chosen row draws")
    func defaultPresetKeepsWhiteForeground() throws {
        guard case .dynamic(let fillLight, let fillDark) = ThemePreset.defaultPreset.palette.accentFill else {
            Issue.record("the default accent fill is expected to be a dynamic color")
            return
        }
        #expect(fillLight.hex == "#4A7056")
        #expect(fillDark.hex == "#5F7D68")
        #expect(fillLight.contrast(against: RGBA(1, 1, 1)) >= 4.5)
        #expect(fillDark.contrast(against: RGBA(1, 1, 1)) >= 4.5)
    }

    @Test("a palette round-trips through Codable")
    func paletteCodableRoundTrip() throws {
        let palette = ThemePreset.terracotta.palette
        let data = try JSONEncoder().encode(palette)
        let decoded = try JSONDecoder().decode(ThemePalette.self, from: data)
        #expect(decoded == palette)
    }

    @Test("a custom palette round-trips through Codable")
    func customPaletteCodableRoundTrip() throws {
        let palette = ThemePalette.custom(
            accent: .red, canvas: .white, surface: .white, surfaceElevated: .gray,
            divider: .black, textPrimary: .black, textSecondary: .gray
        )
        let data = try JSONEncoder().encode(palette)
        let decoded = try JSONDecoder().decode(ThemePalette.self, from: data)
        #expect(decoded == palette)
    }

    @Test("ThemeColor round-trips both dynamic and system cases through Codable")
    func themeColorCodableRoundTrip() throws {
        let dynamic = ThemeColor.dynamic(light: RGBA(0.1, 0.2, 0.3), dark: RGBA(0.4, 0.5, 0.6, 0.7))
        let system = ThemeColor.system(.secondary)
        for color in [dynamic, system] {
            let data = try JSONEncoder().encode(color)
            let decoded = try JSONDecoder().decode(ThemeColor.self, from: data)
            #expect(decoded == color)
        }
    }
}

private extension ThemeColor {
    var isUniform: Bool {
        if case .dynamic(let light, let dark) = self { return light == dark }
        return false
    }
}

/// Main-actor and free of awaits so the shared DS.theme can't be swapped mid-test by another suite.
@Suite("Themed color cache")
@MainActor
struct ThemedColorCacheTests {

    @Test("reading a themed color twice yields the same value")
    func repeatedReadsAreEqual() {
        let previous = DS.theme
        defer { DS.theme = previous }

        DS.theme = ThemePreset.blue.palette
        #expect(DS.Color.accent == DS.Color.accent)
        #expect(DS.Color.highlight == DS.Color.highlight)
        #expect(DS.Color.onAccent == DS.Color.onAccent)
        #expect(DS.Palette.canvas == DS.Palette.canvas)
        #expect(DS.Palette.divider == DS.Palette.divider)
    }

    @Test("a new palette replaces the cached colors")
    func themeChangeInvalidatesCache() {
        let previous = DS.theme
        defer { DS.theme = previous }

        DS.theme = ThemePreset.blue.palette
        let blueAccent = DS.Color.accent
        let blueHighlight = DS.Color.highlight

        DS.theme = ThemePreset.pink.palette
        #expect(DS.Color.accent != blueAccent)
        #expect(DS.Color.highlight != blueHighlight)
        #expect(DS.Color.accent == DS.Color.accent)
    }

    @Test("a cached color still picks its variant from the drawing appearance")
    func cachedColorStaysDynamic() throws {
        let previous = DS.theme
        defer { DS.theme = previous }

        DS.theme = ThemePreset.terracotta.palette
        let accent = DS.Color.accent
        let surface = DS.Palette.surface

        let light = try #require(NSAppearance(named: .aqua))
        let dark = try #require(NSAppearance(named: .darkAqua))
        var lightAccent = RGBA(0, 0, 0), darkAccent = RGBA(0, 0, 0)
        var lightSurface = RGBA(0, 0, 0), darkSurface = RGBA(0, 0, 0)
        light.performAsCurrentDrawingAppearance {
            lightAccent = RGBA(accent)
            lightSurface = RGBA(surface)
        }
        dark.performAsCurrentDrawingAppearance {
            darkAccent = RGBA(accent)
            darkSurface = RGBA(surface)
        }

        let variants = ThemePreset.terracotta.accent
        guard case .dynamic(let expectedLight, let expectedDark) = variants else {
            Issue.record("terracotta's accent is expected to be a dynamic color")
            return
        }
        #expect(lightAccent.hex == expectedLight.hex)
        #expect(darkAccent.hex == expectedDark.hex)
        #expect(lightSurface.relativeLuminance > darkSurface.relativeLuminance)
    }

    /// Terracotta's ink policy differs by appearance (light costs 10% and keeps white, dark costs 30% and takes near-black) — `DS.Color.onAccent` has to track it.
    @Test("onAccent resolves the ink the policy actually picked, per appearance")
    func onAccentStaysDynamicThroughAppearance() throws {
        let previous = DS.theme
        defer { DS.theme = previous }
        DS.theme = ThemePreset.terracotta.palette
        let onAccent = DS.Color.onAccent

        let light = try #require(NSAppearance(named: .aqua))
        let dark = try #require(NSAppearance(named: .darkAqua))
        var lightInk = RGBA(0, 0, 0), darkInk = RGBA(0, 0, 0)
        light.performAsCurrentDrawingAppearance { lightInk = RGBA(onAccent) }
        dark.performAsCurrentDrawingAppearance { darkInk = RGBA(onAccent) }

        #expect(lightInk.hex == RGBA(1, 1, 1).hex)
        #expect(darkInk.hex == RGBA(0.08, 0.08, 0.08).hex)
    }
}
