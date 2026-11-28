import AppKit
import SwiftUI
import ParolaCore

enum DS {
    enum Spacing {
        static let hair: CGFloat = 2
        static let tight: CGFloat = 4
        static let snug: CGFloat = 6
        static let small: CGFloat = 8
        static let regular: CGFloat = 12
        static let medium: CGFloat = 16
        static let large: CGFloat = 24
        static let xlarge: CGFloat = 36
        /// Leading for every transcript reading surface, so one line-height rule covers them all.
        static let transcriptLeading: CGFloat = 5
        /// The same rule for the compact tier, tighter so compact mode still buys the rows it promises.
        static let transcriptLeadingCompact: CGFloat = 3
        static let transcriptLeadingLarge: CGFloat = 6
        static let transcriptLeadingExtraLarge: CGFloat = 7
    }

    enum Layout {
        static let listColumn: CGFloat = 820
        static let listGutter: CGFloat = 24
        static let stageColumn: CGFloat = 720
        /// From the header band's hairline to the top of a page's title block.
        static let pageTop: CGFloat = 24
        static let inspectorWidth: CGFloat = 300
        static let inspectorMinWidth: CGFloat = 260
        static let inspectorMaxWidth: CGFloat = 360
        static let inspectorPadding = EdgeInsets(top: 16, leading: 16, bottom: 24, trailing: 16)
        static let mediaBand: CGFloat = 52
        static let transcriptBand: CGFloat = 36
        static let findBand: CGFloat = 44
        static let replaceRow: CGFloat = 36
        static let toastHeight: CGFloat = 44
        static let toastMinWidth: CGFloat = 300
        static let toastMaxWidth: CGFloat = 600
        static let sheetMargin: CGFloat = 20
        static let popoverPadding: CGFloat = 12
        static let popoverMinWidth: CGFloat = 260
        static let popoverMaxWidth: CGFloat = 340
    }

    enum Radius {
        static let small: CGFloat = 6
        static let regular: CGFloat = 12
        static let large: CGFloat = 14
        /// A kind's tile, in a row or on the shelf.
        static let tile: CGFloat = 8
        /// Chat bubbles and the chat composer, on both platforms.
        static let bubble: CGFloat = 18

        /// An icon tile's corner: a quarter of its side, so 30 and 32 pt tiles take `tile`.
        static func forTile(side: CGFloat) -> CGFloat { (side / 4).rounded() }
    }

    /// Durations for chrome that moves on its own; every site pairs these with `accessibilityReduceMotion`.
    enum Motion {
        static let route = SwiftUI.Animation.easeInOut(duration: 0.2)
        static let rowState = SwiftUI.Animation.easeOut(duration: 0.12)
        static let listRows = SwiftUI.Animation.easeOut(duration: 0.22)
        static let progress = SwiftUI.Animation.easeOut(duration: 0.5)
        static let resize = SwiftUI.Animation.easeOut(duration: 0.25)
        static let followSegment = SwiftUI.Animation.easeInOut(duration: 0.2)
        static let follow = SwiftUI.Animation.smooth(duration: 0.35)
        static let nowMarker = SwiftUI.Animation.smooth(duration: 0.25)
        static let toastIn = SwiftUI.Animation.spring(duration: 0.35, bounce: 0.15)
        static let toastOut = SwiftUI.Animation.easeOut(duration: 0.2)

        static func follow(reduceMotion: Bool) -> SwiftUI.Animation? { reduceMotion ? nil : followSegment }
    }

    /// One reading of "you can't press this", so two disabled controls never sit side by side at different weights.
    enum Opacity {
        static let disabled = 0.4
    }

    enum Size {
        static let progressBarHeight: CGFloat = 6
        static let liveTranscriptMinHeight: CGFloat = 180
        static let demoTranscriptMinHeight: CGFloat = 220
        static let readingWidth: CGFloat = 720
    }

    /// Letter-spacing for the display tiers; SwiftUI takes tracking as a view modifier, so the call site pairs the two.
    enum Tracking {
        static let wordmark: CGFloat = -1.5
        static let hero: CGFloat = -1.0
        static let display: CGFloat = -0.5
    }

    /// Fixed tiers, ours rather than the system text styles, so a tier means the same thing
    /// on every surface. Pick by role — page title, section heading, row title, meta line, caption.
    /// SF throughout, SF Rounded for the clocks. The transcript reading surface can switch to New York:
    /// pass `serif:` to `transcript`.
    enum Font {
        /// The brand lockup on the first-run stage, nowhere else.
        static let wordmark = SwiftUI.Font.system(size: 56, weight: .bold)
        static let hero = SwiftUI.Font.system(size: 40, weight: .bold)
        static let display = SwiftUI.Font.system(size: 28, weight: .bold)
        static let title = SwiftUI.Font.system(size: 22, weight: .semibold)
        /// One step above `heading`, so a sheet's title still leads the sections inside it.
        static let sheetTitle = SwiftUI.Font.system(size: 17, weight: .bold)
        static let heading = SwiftUI.Font.system(size: 15, weight: .semibold)
        /// Group and section headers: `SectionCaption` level 1.
        static let sectionHeader = SwiftUI.Font.system(size: 13, weight: .semibold)
        static let body = SwiftUI.Font.system(size: 13)
        static let bodyStrong = SwiftUI.Font.system(size: 13, weight: .medium)
        static let bodyDigits = SwiftUI.Font.system(size: 13).monospacedDigit()
        static let secondary = SwiftUI.Font.system(size: 12)
        static let secondaryDigits = SwiftUI.Font.system(size: 12).monospacedDigit()
        static let caption = SwiftUI.Font.system(size: 11, weight: .medium)
        static let mono = SwiftUI.Font.system(size: 12, design: .monospaced).monospacedDigit()
        static let transcript = SwiftUI.Font.system(size: 17)
        static let transcriptCompact = SwiftUI.Font.system(size: 15)
        private static let serifTranscript = SwiftUI.Font.system(size: 17, design: .serif)
        private static let serifTranscriptCompact = SwiftUI.Font.system(size: 15, design: .serif)

        static func transcript(serif: Bool) -> SwiftUI.Font { serif ? serifTranscript : transcript }
        static func transcriptCompact(serif: Bool) -> SwiftUI.Font { serif ? serifTranscriptCompact : transcriptCompact }
        static let excerpt = SwiftUI.Font.system(size: 14)

        static func transcript(size: TranscriptTextSize, serif: Bool) -> SwiftUI.Font {
            SwiftUI.Font.system(size: size.points, design: serif ? .serif : .default)
        }
    }

    /// The active palette every element color funnels through. AppModel.applyTheme() sets it on the main actor.
    @MainActor static var theme: ThemePalette {
        get { activeTheme }
        set {
            guard newValue != activeTheme else { return }
            activeTheme = newValue
            resolved = Resolved(newValue)
        }
    }

    @MainActor private static var activeTheme = ThemePreset.defaultPreset.palette
    @MainActor private(set) static var resolved = Resolved(ThemePreset.defaultPreset.palette)

    /// One instance per palette, so repeated reads compare equal and SwiftUI can skip redraws; a dynamic NSColor re-runs its provider per draw, so the cached instance still follows the appearance.
    struct Resolved {
        let accent: SwiftUI.Color
        let accentFill: SwiftUI.Color
        let accentInk: SwiftUI.Color
        let accentWash: SwiftUI.Color
        let dangerText: SwiftUI.Color
        let warningText: SwiftUI.Color
        let dangerOnDark: SwiftUI.Color
        let successText: SwiftUI.Color
        let highlight: SwiftUI.Color
        let highlightInk: SwiftUI.Color
        let nowWash: SwiftUI.Color
        let nowWordWash: SwiftUI.Color
        let primaryText: SwiftUI.Color
        let secondaryText: SwiftUI.Color
        let surface: SwiftUI.Color
        let surfaceElevated: SwiftUI.Color
        let raisedCard: SwiftUI.Color
        let divider: SwiftUI.Color
        let danger: SwiftUI.Color
        let onAccent: SwiftUI.Color
        let canvas: SwiftUI.Color
        let success: SwiftUI.Color
        let warning: SwiftUI.Color
        let warningChip: (fill: SwiftUI.Color, text: SwiftUI.Color)
        let successChip: (fill: SwiftUI.Color, text: SwiftUI.Color)
        let neutralChip: (fill: SwiftUI.Color, text: SwiftUI.Color)

        init(_ palette: ThemePalette) {
            accent = palette.accent.color
            accentFill = palette.accentFill.color
            accentInk = palette.accentInk.color
            accentWash = palette.accentWash.color
            dangerText = palette.dangerText.color
            warningText = palette.warningText.color
            dangerOnDark = palette.dangerOnDark.color
            successText = palette.successText.color
            highlight = palette.highlight.color
            highlightInk = palette.highlightInk.color
            nowWash = palette.nowWash.color
            nowWordWash = palette.nowWordWash.color
            primaryText = palette.textPrimary.color
            secondaryText = palette.textSecondary.color
            surface = palette.surface.color
            surfaceElevated = palette.surfaceElevated.color
            raisedCard = palette.raisedCard.color
            divider = palette.divider.color
            danger = palette.danger.color
            onAccent = palette.onAccent.color
            canvas = palette.canvas.color
            success = palette.success.color
            warning = palette.warning.color
            let chips = [palette.warning, palette.success, palette.textSecondary].map {
                let pair = palette.statusChip($0)
                return (fill: pair.fill.color, text: pair.text.color)
            }
            warningChip = chips[0]
            successChip = chips[1]
            neutralChip = chips[2]
        }
    }

    enum Color {
        @MainActor static var accent: SwiftUI.Color { DS.resolved.accent }

        /// The opaque fill every surface draws under `onAccent` text or glyphs; solved per preset and appearance so `onAccent` clears AA on it.
        @MainActor static var accentFill: SwiftUI.Color { DS.resolved.accentFill }

        @MainActor static var highlight: SwiftUI.Color { DS.resolved.highlight }
        @MainActor static var primaryText: SwiftUI.Color { DS.resolved.primaryText }
        @MainActor static var secondaryText: SwiftUI.Color { DS.resolved.secondaryText }
        @MainActor static var surface: SwiftUI.Color { DS.resolved.surface }
        @MainActor static var surfaceElevated: SwiftUI.Color { DS.resolved.surfaceElevated }
        @MainActor static var separator: SwiftUI.Color { DS.resolved.divider }
        @MainActor static var danger: SwiftUI.Color { DS.resolved.danger }

        /// The ink `accentFill` was solved for — white unless that cost too much of the accent's value.
        @MainActor static var onAccent: SwiftUI.Color { DS.resolved.onAccent }

        /// The second text tier on an accent fill — the same ink as `onAccent`, at full strength: macOS ranks a selected row's secondary text by weight and size, not by dimming it.
        @MainActor static var onAccentSecondary: SwiftUI.Color { DS.resolved.onAccent }

        /// The backing a badge, tile or glyph keeps when it sits on an accent fill.
        @MainActor static var onAccentWash: SwiftUI.Color { DS.resolved.onAccent.opacity(0.18) }

        /// The accent as small text or a glyph set directly on a surface, darkened or lightened until it clears AA.
        @MainActor static var accentInk: SwiftUI.Color { DS.resolved.accentInk }

        /// The soft accent fill a live readout sits on; `accentInk` is legible on it.
        @MainActor static var accentWash: SwiftUI.Color { DS.resolved.accentWash }

        /// What a selected content row or card carries, where a solid accent would swallow its text.
        @MainActor static var selectionWash: SwiftUI.Color { DS.resolved.accent.opacity(selectionWashTint) }

        /// The wash's strength on its own, for the contrast tests that blend it themselves.
        static let selectionWashTint = 0.12

        /// What a chosen sidebar row, menu row or preset chip is filled with; `onAccent` is its ink.
        @MainActor static var selectionProminent: SwiftUI.Color { DS.resolved.accentFill }

        /// `danger` / `success` as small text, adjusted until they clear AA on the card fill.
        @MainActor static var dangerText: SwiftUI.Color { DS.resolved.dangerText }
        @MainActor static var successText: SwiftUI.Color { DS.resolved.successText }
        @MainActor static var warningText: SwiftUI.Color { DS.resolved.warningText }

        /// `dangerText` for chrome drawn on its own dark scrim rather than on an app surface.
        @MainActor static var dangerOnDark: SwiftUI.Color { DS.resolved.dangerOnDark }

        /// A status chip on a card: its soft fill and the label colour that clears AA on that fill.
        @MainActor static var warningChip: (fill: SwiftUI.Color, text: SwiftUI.Color) { DS.resolved.warningChip }
        @MainActor static var successChip: (fill: SwiftUI.Color, text: SwiftUI.Color) { DS.resolved.successChip }
        @MainActor static var neutralChip: (fill: SwiftUI.Color, text: SwiftUI.Color) { DS.resolved.neutralChip }
    }

    /// One outline symbol per action or concept, wherever it's offered; a surface that draws filled glyphs adds `.symbolVariant(.fill)`.
    enum Symbol {
        static let openFiles = "doc.badge.plus"
        static let microphone = "mic"
        static let systemAudio = "speaker.wave.2"
        static let readAloud = "speaker.wave.2.bubble"
        static let readAloudActive = "speaker.wave.2.bubble.fill"
        static let voice = "person.wave.2"
        static let people = "person.2"
        static let summary = "text.line.3.summary"
        static let translation = "translate"
        static let speechModel = "cpu"
        static let queue = "square.stack.3d.up"
        static let export = "arrow.up.doc"
        static let update = "arrow.down.circle"
        static let keyboardShortcuts = "command"
    }

    enum Palette {
        @MainActor static var canvas: SwiftUI.Color { DS.resolved.canvas }
        @MainActor static var surface: SwiftUI.Color { DS.resolved.surface }
        @MainActor static var surfaceElevated: SwiftUI.Color { DS.resolved.surfaceElevated }
        static let surfaceHover = ThemePalette.sharedNeutrals.surfaceHover.color
        static let subtleFill = ThemePalette.sharedNeutrals.subtleFill.color
        @MainActor static var divider: SwiftUI.Color { DS.resolved.divider }
        static let pillFill = ThemePalette.sharedNeutrals.pillFill.color
        /// What AppKit paints behind a text field, so ours sit at the same depth as the system ones.
        static let fieldFill = SwiftUI.Color(nsColor: .textBackgroundColor)
        static let pillFillHover = ThemePalette.sharedNeutrals.pillFillHover.color
        @MainActor static var success: SwiftUI.Color { DS.resolved.success }
        @MainActor static var warning: SwiftUI.Color { DS.resolved.warning }
    }

    /// Traffic-light tint shared by every confidence indicator (segment stripes + the overall dot).
    @MainActor static func confidenceColor(for bucket: SegmentConfidence.Bucket) -> SwiftUI.Color {
        switch bucket {
        case .high:   return Palette.success
        case .medium: return Palette.warning
        case .low:    return Color.danger
        }
    }

    /// One pair per hue, each clearing 5.0 on `surfaceElevated` and 3.2-4.7 on the segment card — see `SpeakerPaletteTests`.
    static let speakerTints: [ThemeColor] = BrandPalette.speakerTints.map(ThemeColor.brand)

    static let speakerPalette: [SwiftUI.Color] = speakerTints.map(\.color)

    /// The same choice `speakerColor` makes, as the theme colour an avatar derives its fills from.
    static func speakerTint(for label: String, colorIndex: Int?) -> ThemeColor {
        if let colorIndex, speakerTints.indices.contains(colorIndex) { return speakerTints[colorIndex] }
        return speakerTints[speakerHashIndex(for: label)]
    }

    private static func speakerHashIndex(for label: String) -> Int {
        let key = label.trimmingCharacters(in: .whitespacesAndNewlines)
        var hash: UInt64 = 0xcbf29ce484222325
        for scalar in key.unicodeScalars {
            hash = (hash ^ UInt64(scalar.value)) &* 0x100000001b3
        }
        return Int(hash % UInt64(speakerTints.count))
    }

    /// A `List` fills a selected row with the accent only while it holds focus; anywhere else the selection is a grey wash.
    static func onAccent(isSelected: Bool, prominence: BackgroundProminence) -> Bool {
        isSelected && prominence == .increased
    }

    /// The one symbol table for entry categories: sidebar, library empty states and Recently Deleted.
    static func categorySymbol(for category: EntryCategory) -> String {
        switch category {
        case .transcription: return "waveform"
        case .meeting: return "person.2.wave.2"
        case .dictation: return "keyboard"
        }
    }

    static func categoryTint(for category: EntryCategory) -> SwiftUI.Color {
        switch category {
        case .transcription: return KindTile.audio.color
        case .meeting: return KindTile.meeting.color
        case .dictation: return KindTile.dictation.color
        }
    }

    /// One system colour per Settings sidebar group, as System Settings tints its tiles; never red, which means "recording now".
    static func settingsGroupTint(for groupID: String) -> SwiftUI.Color {
        switch groupID {
        case "start": return .gray
        case "capture": return .indigo
        case "dictation": return .orange
        case "sources": return .blue
        case "transcription": return .teal
        case "export": return .green
        case "ai": return .purple
        case "automation": return .cyan
        default: return .gray
        }
    }

    static func mediaTint(for kind: BatchMediaKind) -> SwiftUI.Color {
        switch kind {
        case .video: return KindTile.video.color
        case .audio: return KindTile.audio.color
        }
    }

    /// The one table of kind colours: the solid tile a row leads with is this colour at its foot, lightened by `highlight` at its top. A white glyph clears 3:1 on both ends in both appearances (`KindTileTests`).
    enum KindTile {
        static let highlight = BrandPalette.KindTile.highlight

        /// The lighter top of the tile, blended in sRGB like the contrast test reads it.
        static func top(of foot: ThemeColor) -> ThemeColor {
            guard case .dynamic(let light, let dark) = foot else { return foot }
            return .dynamic(
                light: light.blended(toward: .white, amount: highlight),
                dark: dark.blended(toward: .white, amount: highlight)
            )
        }
        static let audio = ThemeColor.brand(BrandPalette.KindTile.audio)
        static let meeting = ThemeColor.brand(BrandPalette.KindTile.meeting)
        static let dictation = ThemeColor.brand(BrandPalette.KindTile.dictation)
        static let video = ThemeColor.brand(BrandPalette.KindTile.video)
        static let web = ThemeColor.brand(BrandPalette.KindTile.web)
    }

    /// A label assigned to a person wears that person's colour; an unassigned one keeps its hash.
    static func speakerColor(for label: String, colorIndex: Int?) -> SwiftUI.Color {
        guard let colorIndex, speakerPalette.indices.contains(colorIndex) else {
            return speakerColor(for: label)
        }
        return speakerPalette[colorIndex]
    }

    private static func speakerColor(for label: String) -> SwiftUI.Color {
        speakerPalette[speakerHashIndex(for: label)]
    }
}

extension View {
    /// A live readout that must hold the accent on video: a soft wash rather than a solid pill.
    func accentPill(font: SwiftUI.Font = DS.Font.secondaryDigits) -> some View {
        self.font(font)
            .foregroundStyle(DS.Color.accentInk)
            .padding(.horizontal, DS.Spacing.small)
            .padding(.vertical, DS.Spacing.hair)
            .background(Capsule(style: .continuous).fill(DS.Color.accentWash))
    }

    /// A text field's border and focus ring, drawn by us — AppKit's own ring ignores the palette.
    func fieldChrome(focused: Bool) -> some View {
        padding(.horizontal, DS.Spacing.small)
            .padding(.vertical, DS.Spacing.snug)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                    .fill(DS.Palette.fieldFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                    .strokeBorder(focused ? DS.Color.accent : DS.Palette.divider, lineWidth: focused ? 2 : 1)
            )
    }

    /// Secondary chrome (inspector, media bar). A material, not a token fill, so it keeps the hue of
    /// the window materials it abuts instead of reading as a detached neutral slab.
    func chromeSurface() -> some View {
        background(.regularMaterial)
    }

    func inspectorPanel() -> some View {
        background(DS.Palette.surface)
            .overlay(alignment: .leading) {
                DS.Palette.divider.frame(width: 1)
            }
    }
}
