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

/// How far View ▸ Bigger and Smaller have moved the reading size from today's 17 pt, along the reading ramp.
struct TranscriptTextStep: Equatable, Sendable {
    static let range = -2...3
    static let regularPoints: CGFloat = 17
    private static let points: [CGFloat] = [13, 15, 17, 19, 22, 26]
    private static let leadings: [CGFloat] = [2, 3, 5, 6, 7, 8]

    let value: Int

    init(_ value: Int) {
        self.value = Self.clamped(value)
    }

    static func clamped(_ value: Int) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }

    var points: CGFloat { Self.points[value - Self.range.lowerBound] }
    var leading: CGFloat { Self.leadings[value - Self.range.lowerBound] }
    var scale: CGFloat { points / Self.regularPoints }
    var canGrow: Bool { value < Self.range.upperBound }
    var canShrink: Bool { value > Self.range.lowerBound }

    func scaled(_ points: CGFloat) -> CGFloat { points * scale }
}

extension DS.Font {
    static func transcript(step: TranscriptTextStep, serif: Bool) -> SwiftUI.Font {
        SwiftUI.Font.system(size: step.points, design: serif ? .serif : .default)
    }

    static func transcriptLabel(step: TranscriptTextStep) -> SwiftUI.Font {
        SwiftUI.Font.system(size: step.scaled(13), weight: .medium)
    }

    static func transcriptTimestamp(step: TranscriptTextStep, monospaced: Bool) -> SwiftUI.Font {
        monospaced
            ? SwiftUI.Font.system(size: step.scaled(12), design: .monospaced).monospacedDigit()
            : SwiftUI.Font.system(size: step.scaled(12))
    }

    static func transcriptBadge(step: TranscriptTextStep) -> SwiftUI.Font {
        SwiftUI.Font.system(size: step.scaled(11), weight: .medium)
    }
}

extension DS.Layout {
    static func readingColumn(_ step: TranscriptTextStep) -> CGFloat {
        (DS.Size.readingWidth * step.scale).rounded()
    }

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
