import SwiftUI

/// The colours a folder or a label can take. The raw value is what the library's lists store, so a case is never renamed.
enum LibraryTint: String, CaseIterable, Identifiable {
    case blue
    case teal
    case green
    case yellow
    case orange
    case red
    case pink
    case purple
    case graphite

    var id: String { rawValue }

    /// An unknown name, from a newer build or a hand edit, draws as no colour.
    init?(stored: String?) {
        guard let stored, let tint = LibraryTint(rawValue: stored) else { return nil }
        self = tint
    }

    var pair: BrandPalette.Pair {
        switch self {
        case .blue: BrandPalette.Pair(light: 0x2F6FC4, dark: 0x6AA2EC)
        case .teal: BrandPalette.Pair(light: 0x177F86, dark: 0x4DB8BE)
        case .green: BrandPalette.Pair(light: 0x3F7F3A, dark: 0x7DBB72)
        case .yellow: BrandPalette.Pair(light: 0x9A7400, dark: 0xD9B13E)
        case .orange: BrandPalette.Pair(light: 0xB85A12, dark: 0xEE9152)
        case .red: BrandPalette.Pair(light: 0xB83A3A, dark: 0xEC7B76)
        case .pink: BrandPalette.Pair(light: 0xB13D7C, dark: 0xE680B6)
        case .purple: BrandPalette.Pair(light: 0x7048B8, dark: 0xA88AEA)
        case .graphite: BrandPalette.Pair(light: 0x5E636B, dark: 0x9CA1A9)
        }
    }

    var name: LocalizedStringKey {
        switch self {
        case .blue: "Blue"
        case .teal: "Teal"
        case .green: "Green"
        case .yellow: "Yellow"
        case .orange: "Orange"
        case .red: "Red"
        case .pink: "Pink"
        case .purple: "Purple"
        case .graphite: "Graphite"
        }
    }
}
