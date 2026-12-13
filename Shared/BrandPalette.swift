import Foundation

/// The numbers the Mac and iOS apps both paint with. Foundation only: each app wraps them in its own colour type, so the two can't drift.
enum BrandPalette {
    struct Shade: Sendable, Hashable {
        let r: Double
        let g: Double
        let b: Double
        let a: Double

        init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
            self.r = r; self.g = g; self.b = b; self.a = a
        }

        init(hex: UInt32) {
            self.init(
                Double((hex >> 16) & 0xFF) / 255,
                Double((hex >> 8) & 0xFF) / 255,
                Double(hex & 0xFF) / 255
            )
        }
    }

    struct Pair: Sendable, Hashable {
        let light: Shade
        let dark: Shade

        init(light: Shade, dark: Shade) {
            self.light = light
            self.dark = dark
        }

        init(light: UInt32, dark: UInt32) {
            self.init(light: Shade(hex: light), dark: Shade(hex: dark))
        }
    }

    static let accent = Pair(light: Shade(0.36, 0.53, 0.42), dark: Shade(0.55, 0.72, 0.60))
    /// The opaque fill under `onAccent` ink: 5.6:1 and 4.6:1 with white.
    static let accentFill = Pair(light: Shade(0.290, 0.439, 0.337), dark: Shade(0.373, 0.490, 0.408))
    static let accentInk = Pair(light: Shade(0.247, 0.376, 0.282), dark: Shade(0.663, 0.761, 0.651))

    /// Sage's playing-segment ink and the washes under the current row and the karaoke word.
    static let highlightInk = Pair(light: 0x51775F, dark: 0x8CB899)
    static let nowWash = Pair(light: 0xEFF3F0, dark: 0x2D342F)
    static let nowWordWash = Pair(light: 0xC3D3C8, dark: 0x4F6455)

    /// Words a live take has not settled yet: 5.07:1 on white, 5.46:1 on the dark window.
    static let liveTail = Pair(light: Shade(0.431, 0.431, 0.451), dark: Shade(0.596, 0.596, 0.616))
    /// A take's Stop and the Record dot; white on it clears 4.5:1 in both appearances.
    static let recordingFill = Pair(light: Shade(0.769, 0.137, 0.165), dark: Shade(0.839, 0.208, 0.184))

    /// The system yellow as AppKit resolves it, which Find paints its matches with; near-black ink sits on the solid one.
    static let findYellow = Pair(light: Shade(1.0, 0.8, 0.0), dark: Shade(1.0, 0.839, 0.0))
    static let findInk = Shade(0.08, 0.08, 0.08)

    /// One pair per hue, each clearing 5.0 on the elevated surface and 3.2-4.7 on the segment card.
    static let speakerTints: [Pair] = [
        Pair(light: Shade(0.267, 0.401, 0.654), dark: Shade(0.494, 0.636, 0.895)),  // blue
        Pair(light: Shade(0.567, 0.353, 0.199), dark: Shade(0.826, 0.581, 0.414)),  // apricot
        Pair(light: Shade(0.034, 0.439, 0.550), dark: Shade(0.327, 0.678, 0.792)),  // cyan
        Pair(light: Shade(0.568, 0.325, 0.467), dark: Shade(0.829, 0.551, 0.708)),  // rose
        Pair(light: Shade(0.448, 0.362, 0.597), dark: Shade(0.678, 0.595, 0.835)),  // violet
        Pair(light: Shade(0.473, 0.397, 0.150), dark: Shade(0.717, 0.628, 0.349)),  // gold
        Pair(light: Shade(0.193, 0.442, 0.432), dark: Shade(0.391, 0.684, 0.672)),  // teal
    ]

    /// The foot of each kind's tile; a white glyph clears 3:1 on it and on the lighter top.
    enum KindTile {
        /// How far the tile's top is lightened toward white.
        static let highlight = 0.14
        static let audio = Pair(light: Shade(0.14, 0.56, 0.56), dark: Shade(0.12, 0.52, 0.54))
        static let meeting = Pair(light: Shade(0.31, 0.36, 0.82), dark: Shade(0.40, 0.44, 0.90))
        static let dictation = Pair(light: Shade(0.74, 0.42, 0.14), dark: Shade(0.72, 0.41, 0.14))
        static let video = Pair(light: Shade(0.55, 0.32, 0.80), dark: Shade(0.60, 0.38, 0.85))
        static let web = Pair(light: Shade(0.20, 0.50, 0.78), dark: Shade(0.22, 0.50, 0.80))
    }
}
