import SwiftUI

/// The four sizes the Text Size menu names, each one a step of `TranscriptTextStep`; Bigger and Smaller reach the two steps beyond them.
enum TranscriptTextSize: CaseIterable, Sendable {
    case small
    case regular
    case large
    case extraLarge

    var step: Int {
        switch self {
        case .small: -1
        case .regular: 0
        case .large: 1
        case .extraLarge: 2
        }
    }

    var points: CGFloat { TranscriptTextStep(step).points }
    var leading: CGFloat { TranscriptTextStep(step).leading }

    static func named(for step: Int) -> TranscriptTextSize? {
        allCases.first { $0.step == step }
    }
}

/// How far View ▸ Bigger and Smaller have moved the reading size from today's 17 pt, along the reading ramp.
struct TranscriptTextStep: Equatable, Sendable {
    static let range = -2...3
    static let regularPoints: CGFloat = 17
    private static let points: [CGFloat] = [13, 15, 17, 19, 22, 26]
    private static let leadings: [CGFloat] = [2, 3, 5, 6, 7, 8]
    private static let measures: [CGFloat] = [460, 530, 600, 670, 776, 918]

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
    /// How wide a line of text runs at this size: about 35 characters of its own width per em, so every step reads at one density.
    var measure: CGFloat { Self.measures[value - Self.range.lowerBound] }
    /// One column of a translation shown beside its original.
    var pairColumn: CGFloat { (measure * 11 / 15).rounded() }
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

    static func transcriptChapter(step: TranscriptTextStep) -> SwiftUI.Font {
        SwiftUI.Font.system(size: step.scaled(20), weight: .semibold)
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
    static func readingColumn(_ step: TranscriptTextStep) -> CGFloat { step.measure }

    /// From the header hairline to the title, on every page of a transcript.
    static let transcriptTop: CGFloat = 28
    /// From the meta line to the first content; Segments' filter chips sit closer.
    static let transcriptTitleGap: CGFloat = 24
    static let transcriptChipsGap: CGFloat = 20

    /// Between one speaker's turn and the next in Paragraphs.
    static let turnGap: CGFloat = 20
    /// How far the now-bar sits left of the text it marks.
    static let nowBarGap: CGFloat = 14

    static let readingPairGutter: CGFloat = 40
    static let readingPairStackBelow: CGFloat = 340

    /// The width of each column when a translation sits beside its original in `available` points, or nil when a column would fall under `readingPairStackBelow` and the pair stacks.
    static func readingPairColumn(_ step: TranscriptTextStep, available: CGFloat) -> CGFloat? {
        let column = min(step.pairColumn, ((available - readingPairGutter) / 2).rounded(.down))
        return column >= readingPairStackBelow ? column : nil
    }
}

extension DS.Color {
    @MainActor static var highlightInk: SwiftUI.Color { DS.resolved.highlightInk }
    @MainActor static var nowWash: SwiftUI.Color { DS.resolved.nowWash }
    @MainActor static var nowWordWash: SwiftUI.Color { DS.resolved.nowWordWash }

    /// Every match Find marks; primary text stays on it.
    static let findMatch = ThemePalette.sharedNeutrals.findMatch.color
    /// The match the caret is on: solid, with near-black ink.
    static let findCurrent = ThemePalette.sharedNeutrals.findCurrent.color
    static let findCurrentInk = SwiftUI.Color(red: BrandPalette.findInk.r, green: BrandPalette.findInk.g, blue: BrandPalette.findInk.b)
}

/// How wide the reading column runs: one measure, or two columns with a gutter when a translation sits beside its original and both fit.
struct ReadingLayout: Equatable {
    let measure: CGFloat
    let pairColumn: CGFloat?

    /// `available` is the room the column may use; infinite while the view's width is still unknown.
    init(step: TranscriptTextStep, sideBySide: Bool, available: CGFloat) {
        measure = step.measure
        pairColumn = sideBySide ? DS.Layout.readingPairColumn(step, available: available) : nil
    }

    var width: CGFloat {
        pairColumn.map { 2 * $0 + DS.Layout.readingPairGutter } ?? measure
    }
}
