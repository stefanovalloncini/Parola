import SwiftUI

/// The four reading sizes of a transcript; the default is `regular`.
enum TranscriptTextSize: String, CaseIterable, Sendable {
    case small
    case regular
    case large
    case extraLarge

    var points: CGFloat {
        switch self {
        case .small: 15
        case .regular: 17
        case .large: 19
        case .extraLarge: 22
        }
    }

    var leading: CGFloat {
        switch self {
        case .small: DS.Spacing.transcriptLeadingCompact
        case .regular: DS.Spacing.transcriptLeading
        case .large: DS.Spacing.transcriptLeadingLarge
        case .extraLarge: DS.Spacing.transcriptLeadingExtraLarge
        }
    }
}

extension DS.Layout {
    static func readingMeasure(_ size: TranscriptTextSize) -> CGFloat {
        switch size {
        case .small: 530
        case .regular: 600
        case .large: 670
        case .extraLarge: 776
        }
    }

    /// One column of a side-by-side translation; the pair stacks when a column would be narrower than `readingPairStackBelow`.
    static func readingPairColumn(_ size: TranscriptTextSize) -> CGFloat {
        (readingMeasure(size) * 0.73).rounded()
    }

    static let readingPairGutter: CGFloat = 40
    static let readingPairStackBelow: CGFloat = 340
}

extension DS.Color {
    static var highlightInk: SwiftUI.Color { DS.resolved.highlightInk }
    static var nowWash: SwiftUI.Color { DS.resolved.nowWash }
    static var nowWordWash: SwiftUI.Color { DS.resolved.nowWordWash }

    /// Every match Find marks; primary text stays on it.
    static let findMatch = ThemePalette.sharedNeutrals.findMatch.color
    /// The match the caret is on: solid, with near-black ink.
    static let findCurrent = ThemePalette.sharedNeutrals.findCurrent.color
    static let findCurrentInk = SwiftUI.Color(red: BrandPalette.findInk.r, green: BrandPalette.findInk.g, blue: BrandPalette.findInk.b)
}
