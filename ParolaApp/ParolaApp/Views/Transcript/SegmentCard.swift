import SwiftUI
import ParolaCore

/// How a click on a row reaches the list: it plays, it adds to the selection, or it extends it.
enum SegmentPick {
    case plain
    case toggle
    case extend
}

struct SegmentCard: View {
    @Environment(\.serifTranscript) private var serif
    @Environment(\.transcriptTextStep) private var textStep
    let segment: TranscriptSegment
    let isCurrent: Bool
    var hoveredSpeaker: Binding<String?> = .constant(nil)
    var scrollHover = ScrollHover()
    var confidenceBucket: SegmentConfidence.Bucket? = nil
    var qcIssues: [SubtitleQC.Issue] = []
    let translation: String?
    let translationSideBySide: Bool
    /// The width of each column when the translation sits beside its original; nil stacks it.
    var pairColumn: CGFloat? = nil
    var reading: ReadingHighlight.Marks?
    let isFavorite: Bool
    let note: String?
    let speakerColor: Color?
    let speakerHasPerson: Bool
    let matches: [TranscriptMatch]
    let currentMatchID: TranscriptMatch.ID?
    let isHighlighting: Bool
    let hasPlayer: Bool
    let isLast: Bool
    let entryID: LibraryEntry.ID?
    let monospacedTimestamps: Bool
    var timestamps = TranscriptTimestamps()
    let karaoke: Bool
    let themeRevision: Int
    let isEditable: Bool
    let pendingEdit: Bool
    var isSelected = false
    var isKeyFocused = false
    let playback: TranscriptPlayback
    let onEditAttempt: (() -> Void)?
    var onPick: ((SegmentPick) -> Void)? = nil
    var seeksOnDoubleClick = false

    @Environment(AppModel.self) private var model
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var hovering: Bool = false
    @State private var inlineEdit = InlineEdit()
    @State private var editedLine: EditedLine?
    @State private var draftText: String = ""
    @State private var renamingSpeaker: Bool = false
    @State private var draftSpeakerName: String = ""
    @State private var assigningSpeaker: Bool = false
    @State private var assigningPerson: Bool = false
    @State private var draftAssignSpeakerName: String = ""
    @State private var copied = false
    @State private var copiedReset: Task<Void, Never>?
    @State private var stripShown = false
    @FocusState private var editingFocus: Bool

    private let radius: CGFloat = DS.Radius.regular

    private var isEditing: Bool { inlineEdit.isEditing }

    var body: some View {
        BodyProbe.hit("SegmentCard", model)
        return VStack(alignment: .leading, spacing: DS.Spacing.snug) {
            topLine
            contentRow
            if isEditing {
                Text("Return to save · Esc to cancel")
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.secondaryText)
            }
            if let note, !note.isEmpty {
                noteRow(text: note)
            }
        }
        .padding(.horizontal, DS.Spacing.medium)
        .padding(.vertical, DS.Spacing.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if readingWashesCard {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(ReadingHighlightStyle.wash(increasedContrast: contrast == .increased))
            }
        }
        .rowChrome(
            selected: isSelected || isCurrent,
            hovered: hovering,
            radius: radius,
            selection: .wash(fill: isSelected ? DS.Color.selectionWash : DS.Color.nowWash)
        )
        .overlay(alignment: .leading) {
            if isCurrent {
                Capsule()
                    .fill(DS.Color.highlightInk)
                    .frame(width: 3)
                    .padding(.vertical, 10)
                    .padding(.leading, DS.Spacing.snug)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .overlay { rim }
        .overlay(alignment: .bottom) { hairline }
        .simultaneousGesture(TapGesture().onEnded { seekFromCard() })
        .simultaneousGesture(
            TapGesture(count: 2).onEnded { seeksOnDoubleClick ? seekFromCard(clicks: 2) : onEditAttempt?() },
            including: onEditAttempt == nil && !seeksOnDoubleClick ? .subviews : .all
        )
        .accessibilityElement(children: .contain)
        .menuAccessibility(deferred: { menuGroups })
        .contextMenu { DeferredMenuActionGroups { menuGroups }.menuIcons() }
        .draggable(PersonalDataHider.drag(draggablePayload, of: model.transcript, from: model))
        .onHover { inside in
            scrollHover.report(inside, on: .card, of: segment.id) { lit in
                hovering = lit
                if lit, !stripShown { stripShown = true }
            }
        }
        .onChange(of: pendingEdit, initial: true) { _, pending in
            guard pending, isEditable else { return }
            model.pendingSegmentEditID = nil
            beginEditing()
        }
        .onTranscriptReplaced {
            endEditing(.commit)
            renamingSpeaker = false
            assigningSpeaker = false
            assigningPerson = false
            timingPopoverOpen = false
        }
        .modifier(SegmentCardAlerts(
            isEditable: isEditable,
            speaker: segment.speaker,
            segmentID: segment.id,
            renamingSpeaker: $renamingSpeaker,
            draftSpeakerName: $draftSpeakerName,
            assigningSpeaker: $assigningSpeaker,
            draftAssignSpeakerName: $draftAssignSpeakerName
        ))
    }

    /// The keyboard ring, and under Increase Contrast a rim on the row under the playhead, which its wash alone would not set apart.
    @ViewBuilder
    private var rim: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if isKeyFocused {
            shape.strokeBorder(DS.Color.accentInk, lineWidth: 2).allowsHitTesting(false)
        } else if isCurrent, contrast == .increased {
            shape.strokeBorder(DS.Color.accentInk, lineWidth: 1).allowsHitTesting(false)
        }
    }

    /// The library rows' rule: a hairline inset from both sides that leaves a row the pointer, the playhead or a selection holds.
    @ViewBuilder
    private var hairline: some View {
        if !(isLast || hovering || isCurrent || isSelected || isKeyFocused) {
            DS.Palette.divider
                .frame(height: 1 / displayScale)
                .padding(.horizontal, DS.Spacing.medium)
                .allowsHitTesting(false)
        }
    }

    /// A pair shows two columns when the layout leaves room for them, and the translation under its original otherwise.
    @ViewBuilder
    private var contentRow: some View {
        if let translation, !isEditing, let pairColumn {
            HStack(alignment: .top, spacing: DS.Layout.readingPairGutter) {
                content
                    .frame(width: pairColumn, alignment: .leading)
                translationText(translation)
                    .frame(width: pairColumn, alignment: .leading)
            }
            .overlay { PairDivider() }
        } else {
            VStack(alignment: .leading, spacing: DS.Spacing.snug) {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let translation, !isEditing {
                    translationText(translation)
                        .padding(.leading, DS.Spacing.regular)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(DS.Palette.divider).frame(width: 2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var readingWash: Color { ReadingHighlightStyle.wash(increasedContrast: contrast == .increased) }

    /// Word and synthetic karaoke draw the text themselves, so under them the whole card carries the reading wash.
    private var readingWashesCard: Bool {
        guard reading?.original != nil, !isEditing else { return false }
        return showsWordKaraoke || (isCurrent && karaoke && hasPlayer)
    }

    private func translationText(_ text: String) -> some View {
        cardText(translationAttributed(text), color: DS.Color.secondaryText, leaf: "Card.Text.Translation")
    }

    private func cardText(
        _ text: AttributedString, color: Color = DS.Color.primaryText, leaf: String = "Card.Text", karaoke: TranscriptKaraoke? = nil
    ) -> some View {
        TranscriptTextView(text: text, color: color, leaf: leaf, handlers: textHandlers, karaoke: karaoke)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Clicks on the text reach the card as they would anywhere else on it; the text view keeps them from the card's own gestures.
    private var textHandlers: TranscriptTextHandlers {
        TranscriptTextHandlers(
            menu: { context in textMenu(context) },
            onClick: { url, modifiers in
                let picks = isEditable && !modifiers.isDisjoint(with: [.command, .shift])
                if !picks, let url, url.scheme == "parola-seek-time",
                   let seconds = url.host(percentEncoded: false).flatMap(Double.init) {
                    playback.seekAndPlay(seconds: seconds)
                } else {
                    seekFromCard(modifiers, clicks: seeksOnDoubleClick && !picks ? 2 : 1)
                }
            },
            onDoubleClick: onEditAttempt,
            seeksOnDoubleClick: seeksOnDoubleClick,
            takesModifiedClicks: isEditable,
            listsMenuAsActions: false,
            copying: .hiding(of: { [model] in model.transcript }, from: model)
        )
    }

    /// With text selected, Copy and Look Up act on it; the card's own items follow.
    private func textMenu(_ context: TranscriptTextMenuContext) -> [[MenuActionItem]] {
        guard let selected = context.selectedText else { return menuGroups }
        var selection = [
            MenuActionItem(id: "copySelection", title: Text("Copy"), symbol: "doc.on.doc", leaf: "Card.MenuItem.CopySelection") {
                PersonalDataHider.copy(selected, of: model.transcript, from: model)
            },
        ]
        if let lookUp = context.lookUp {
            selection.append(MenuActionItem(
                id: "lookUp", title: Text(verbatim: TranscriptPasteboard.lookUpTitle(selected)), symbol: "character.book.closed",
                leaf: "Card.MenuItem.LookUp", perform: lookUp
            ))
        }
        return [selection] + menuGroups
    }

    private func translationAttributed(_ text: String) -> AttributedString {
        guard let range = reading?.translation else { return AttributedString(Self.displayText(text)) }
        return ReadingHighlightStyle.attributed(text, extent: .range(range), wash: readingWash)
    }

    private var labelledSpeaker: (raw: String, label: String)? {
        guard let raw = segment.speaker, let label = Self.speakerLabel(for: raw) else { return nil }
        return (raw, label)
    }

    private var topLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
            if let speaker = labelledSpeaker {
                speakerChip(raw: speaker.raw, label: speaker.label)
            }
            if let time = timestamps.text(segment.start) { timestampButton(time) }
            Spacer(minLength: DS.Spacing.small)
            trailingSlot
        }
    }

    static let slotWidth: CGFloat = 112
    static let slotHeight: CGFloat = 24
    private static let slotOverhang: CGFloat = 5
    nonisolated private static let slotBaselineBelowCentre: CGFloat = 4.5

    private var showsHoverControls: Bool {
        Self.showsActionStrip(hovering: hovering, timingPopoverOpen: timingPopoverOpen, isEditing: isEditing)
    }

    /// Fixed in size, so the state glyphs and the hover controls trade places without moving the line. The controls are built the first time they show and from then on only fade: inserting and removing them under a resting pointer during playback looped hover into animations until the main thread spun.
    private var trailingSlot: some View {
        ZStack(alignment: .trailing) {
            restGlyphs
                .opacity(showsHoverControls ? 0 : 1)
            if Self.buildsActionStrip(shownBefore: stripShown, shows: showsHoverControls) {
                hoverControls
                    .opacity(showsHoverControls ? 1 : 0)
                    .allowsHitTesting(showsHoverControls)
                    .accessibilityHidden(true, isEnabled: !showsHoverControls)
            }
        }
        .frame(width: Self.slotWidth, height: Self.slotHeight, alignment: .trailing)
        // The buttons overhang the line, so the slot adds no air above the time; its baseline centres the time on them.
        .alignmentGuide(.firstTextBaseline) { $0.height / 2 + Self.slotBaselineBelowCentre }
        .padding(.vertical, -Self.slotOverhang)
        .animation(reduceMotion ? nil : DS.Motion.rowState, value: showsHoverControls)
    }

    private var restGlyphs: some View {
        HStack(spacing: DS.Spacing.snug) {
            if isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(DS.Color.accentInk)
                    .accessibilityLabel("Favorite")
                    .axLeaf("Card.Badge.Favorite")
            }
            if let note = Self.confidenceNote(confidenceBucket) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(DS.Color.warningText)
                    .help(note)
                    .accessibilityLabel(note)
                    .axLeaf("Card.Badge.LowConfidence")
            } else if confidenceBucket == .medium {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(DS.Color.secondaryText)
                    .help("Medium confidence")
                    .accessibilityLabel("Medium confidence")
                    .axLeaf("Card.Badge.MediumConfidence")
            }
            if !qcIssues.isEmpty {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 11))
                    .foregroundStyle(DS.Color.secondaryText)
                    .help(Self.qcHelpText(qcIssues))
                    .accessibilityLabel("Subtitle warnings")
                    .axLeaf("Card.Badge.SubtitleQC")
            }
        }
    }

    private var hoverControls: some View {
        HStack(spacing: DS.Spacing.hair) {
            if hasPlayer {
                glyphButton("play.fill", help: "Play from here") { playback.play(from: segment) }
                    .axLeaf("Card.Button.Play")
            }
            if isEditable {
                glyphButton(
                    isFavorite ? "star.fill" : "star",
                    help: isFavorite ? "Remove from favorites" : "Add to favorites",
                    tint: isFavorite ? DS.Color.accentInk : DS.Color.secondaryText,
                    unavailableReason: libraryOnlyReason
                ) {
                    model.toggleSegmentFavorite(segment.id)
                }
                .axLeaf("Card.Button.Favorite")
                glyphButton("pencil", help: "Edit") { beginEditing() }
                    .axLeaf("Card.Button.Edit")
            }
            moreMenu
        }
    }

    private func glyphButton(
        _ systemName: String,
        help: LocalizedStringKey,
        tint: Color = DS.Color.secondaryText,
        unavailableReason: LocalizedStringKey? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13))
        }
        .buttonStyle(GlyphButtonStyle())
        .foregroundStyle(tint)
        .opacity(unavailableReason == nil ? 1 : DS.Opacity.disabled)
        .disabled(unavailableReason != nil)
        .help(unavailableReason ?? help)
        .accessibilityLabel(help)
    }

    private func timestampButton(_ time: String) -> some View {
        Button {
            playback.play(from: segment)
        } label: {
            Text(verbatim: time)
                .font(DS.Font.transcriptTimestamp(step: textStep, monospaced: monospacedTimestamps))
                .foregroundStyle(isCurrent ? DS.Color.highlightInk : DS.Color.secondaryText)
        }
        .buttonStyle(.plain)
        .help("Play from here")
        .axLeaf("Card.Button.SeekTimestamp")
    }

    @ViewBuilder
    private func speakerChip(raw: String, label: String) -> some View {
        let name = Text(label)
            .font(DS.Font.transcriptLabel(step: textStep))
            .foregroundStyle(speakerColor ?? DS.Color.primaryText)
        if isEditable {
            Button {
                assigningPerson = true
            } label: {
                name
            }
            .buttonStyle(.plain)
            .help(!speakerHasPerson
                ? String(localized: "Unknown speaker, click to assign")
                : String(localized: "Click to reassign this speaker"))
            .onHover { speakerHovered($0, raw: raw) }
            .popover(isPresented: $assigningPerson, arrowEdge: .bottom) {
                AssignSpeakerPopover(label: raw, turnAt: segment.id) {
                    draftSpeakerName = label
                    renamingSpeaker = true
                }
                .environment(model)
            }
            .contextMenu {
                Group {
                    Button("Rename \(label)…", systemImage: "pencil") {
                        draftSpeakerName = label
                        renamingSpeaker = true
                    }
                    assignSegmentMenu
                }
                .menuIcons()
            }
            .axLeaf("Card.Button.Speaker")
        } else {
            name
                .onHover { speakerHovered($0, raw: raw) }
                .axLeaf("Card.Label.Speaker")
        }
    }

    private func speakerHovered(_ inside: Bool, raw: String) {
        scrollHover.report(inside, on: .speaker, of: segment.id) { lit in
            hoveredSpeaker.wrappedValue = lit ? raw : nil
        }
    }

    @ViewBuilder
    private func noteRow(text: String) -> some View {
        let body = HStack(alignment: .top, spacing: DS.Spacing.small) {
            Capsule()
                .fill(DS.Color.secondaryText.opacity(0.4))
                .frame(width: 2)
            Text(text)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.secondaryText)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, DS.Spacing.hair)
        if isEditable, entryID != nil {
            Button { model.beginEditingNote(for: segment) } label: { body }
                .buttonStyle(.plain)
                .help("Edit note")
        } else {
            body
        }
    }

    /// The stripe is colour alone, so a low segment also says so in a glyph that VoiceOver reads.
    nonisolated static func confidenceNote(_ bucket: SegmentConfidence.Bucket?) -> String? {
        bucket == .low ? String(localized: "Low confidence") : nil
    }

    @ViewBuilder
    private var content: some View {
        if isEditing {
            TextField("Segment text", text: $draftText, axis: .vertical)
                .textFieldStyle(.plain)
                .font(DS.Font.transcript(step: textStep, serif: serif))
                .lineSpacing(textStep.leading)
                .lineLimit(1...20)
                .padding(DS.Spacing.snug)
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.small + 2, style: .continuous)
                        .strokeBorder(DS.Color.accentInk, lineWidth: 1.5)
                )
                .padding(-DS.Spacing.snug)
                .writingToolsBehavior(.complete)
                .focused($editingFocus)
                .onChange(of: editingFocus) { _, focused in
                    if !focused { endEditing(.commit) }
                }
                .onSubmit { endEditing(.commit) }
                .onKeyPress(.escape) {
                    endEditing(.cancel)
                    return .handled
                }
                .onDisappear { endEditing(.commit) }
        } else {
            let shown = shownText
            cardText(shown.text, karaoke: shown.karaoke)
        }
    }

    /// One text view whatever the card shows, so turning current and back changes its text in place: no view fades out still following the clock.
    private var shownText: (text: AttributedString, karaoke: TranscriptKaraoke?) {
        if isHighlighting { return (highlightedText, nil) }
        if let line = currentKaraoke { return (line.text, line.karaoke) }
        return (ReadingHighlightStyle.attributed(segment.text, extent: reading?.original, wash: readingWash), nil)
    }

    /// The current card's text under karaoke, and the wash the clock moves over it without this card running again.
    private var currentKaraoke: (text: AttributedString, karaoke: TranscriptKaraoke)? {
        if showsWordKaraoke, let words = segment.words {
            let line = Self.karaokeLine(words: words)
            return (line.text, TranscriptKaraoke(clock: playback, wash: DS.Color.nowWordWash) { clock in
                clock.watchedWordID.flatMap { line.ranges[$0] }
            })
        }
        guard isCurrent, karaoke, hasPlayer else { return nil }
        let line = Self.syntheticKaraokeLine(tokens: Self.syntheticKaraokeTokens(segment.text))
        guard !line.ranges.isEmpty else { return nil }
        let start = segment.start
        let span = max(0.001, segment.end - segment.start)
        return (line.text, TranscriptKaraoke(clock: playback, wash: DS.Color.nowWordWash) { clock in
            let progress = max(0, clock.watchedTime - start) / span
            return line.ranges[Self.syntheticKaraokeIndex(cumulativeChars: line.cumulativeChars, progress: progress)]
        })
    }

    /// A plain click picks the row; it plays on the click count the setting names.
    private func seekFromCard(_ modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags, clicks: Int = 1) {
        // The pointer is on the chip, which opens its popover instead.
        guard !isEditing, !(isEditable && scrollHover.isOnSpeaker) else { return }
        if isEditable, modifiers.contains(.command) {
            if clicks == 1 { onPick?(.toggle) }
        } else if isEditable, modifiers.contains(.shift) {
            if clicks == 1 { onPick?(.extend) }
        } else {
            if clicks == 1 { onPick?(.plain) }
            if clicks == (seeksOnDoubleClick ? 2 : 1) { playback.choose(segment) }
        }
    }

    private var showsWordKaraoke: Bool {
        !isEditing
            && !isHighlighting
            && isCurrent
            && karaoke
            && segment.words?.isEmpty == false
    }

    static func displayText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func qcHelpText(_ issues: [SubtitleQC.Issue]) -> String {
        issues.map { issue in
            switch issue {
            case .lineTooLong(let limit):
                return "Line longer than \(limit) characters"
            case .tooFast(let charactersPerSecond):
                return "\(charactersPerSecond) characters per second"
            case .tooShort:
                return "Shorter than \(SubtitleQC.minimumDuration) seconds"
            }
        }.joined(separator: "\n")
    }

    nonisolated static func speakerLabel(for speaker: String?) -> String? {
        TranscriptParagraphRule.speakerLabel(for: speaker)
    }

    @State private var timingPopoverOpen = false

    /// The strip holds the timing popover's anchor, so it outlives the hover while the popover is open.
    static func showsActionStrip(hovering: Bool, timingPopoverOpen: Bool, isEditing: Bool) -> Bool {
        (hovering || timingPopoverOpen) && !isEditing
    }

    /// A card scrolled past under no pointer never builds its strip; one that has shown it keeps it.
    static func buildsActionStrip(shownBefore: Bool, shows: Bool) -> Bool {
        shownBefore || shows
    }

    /// The slot's `…` capsule; it carries everything the context menu does.
    private var moreMenu: some View {
        Menu {
            DeferredMenuActionGroups { menuGroups }.menuIcons()
        } label: {
            RowActionGlyph(systemImage: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More actions")
        .accessibilityLabel("More actions")
        .axLeaf("Card.Menu.More")
        .popover(isPresented: $timingPopoverOpen, arrowEdge: .top) {
            SegmentTimingPopover(segment: segment)
                .environment(model)
        }
        // A popover follows its anchor out of the scroll view and past the window's edge.
        .onScrollVisibilityChange { visible in
            if !visible { timingPopoverOpen = false }
        }
    }

    /// Everything the slot's `…` offers, for a right-click and VoiceOver too; a viewer offers what leaves the document alone.
    private var menuGroups: [[MenuActionItem]] {
        BodyProbe.hit("SegmentCard.menu", model)
        let libraryOnly = libraryOnlyReason != nil
        var start: [MenuActionItem] = []
        if hasPlayer {
            start.append(MenuActionItem(id: "play", title: Text("Play from Here"), symbol: "play", leaf: "Card.MenuItem.Play") {
                playback.play(from: segment)
            })
        }
        guard isEditable else {
            return [start, copyItems]
        }
        let model = model
        start.append(MenuActionItem(
            id: "readFromHere", title: Text("Read Aloud from Here"), symbol: DS.Symbol.readAloud,
            isEnabled: { model.readingBlockedReason == nil }, leaf: "Card.MenuItem.ReadFromHere"
        ) { readFromHere() })
        start += MarkMenuItems.items(at: segment, hasEntry: !libraryOnly, model: model, leafPrefix: "Card")
        let edit = [
            MenuActionItem(id: "edit", title: Text("Edit Segment"), symbol: "pencil", leaf: "Card.MenuItem.Edit") { beginEditing() },
            MenuActionItem(
                id: "note", title: note?.isEmpty == false ? Text("Edit Note…") : Text("Add Note…"), symbol: "note.text",
                isEnabled: { !libraryOnly }, leaf: "Card.MenuItem.Note"
            ) {
                model.beginEditingNote(for: segment)
            },
            MenuActionItem(
                id: "favorite", title: Text(isFavorite ? "Unfavorite" : "Favorite"), symbol: isFavorite ? "star.slash" : "star",
                isEnabled: { !libraryOnly }, leaf: "Card.MenuItem.Favorite"
            ) { model.toggleSegmentFavorite(segment.id) },
        ]
        let isLast = isLast
        let reshape = [
            MenuActionItem(id: "timing", title: Text("Nudge Timing…"), symbol: "arrow.left.and.right", leaf: "Card.MenuItem.Timing") {
                stripShown = true
                timingPopoverOpen = true
            },
            MenuActionItem(id: "split", title: Text("Split Segment"), symbol: "scissors", leaf: "Card.MenuItem.Split") { splitSegment() },
            MenuActionItem(
                id: "merge", title: Text("Merge with Next Segment"), symbol: "arrow.triangle.merge", isEnabled: { !isLast },
                leaf: "Card.MenuItem.Merge"
            ) { model.mergeSegmentWithNext(id: segment.id) },
            MenuActionItem(id: "addBelow", title: Text("Add Segment Below"), symbol: "plus", leaf: "Card.MenuItem.AddBelow") {
                model.addSegment(after: segment.id)
            },
        ]
        let assign = MenuActionItem(
            id: "assign", title: Text("Assign This Segment to"), symbol: "person.crop.circle",
            submenu: AnyView(assignItems.environment(model))
        )
        let delete = MenuActionItem(
            id: "delete", title: Text("Delete Segment"), symbol: "trash", isDestructive: true, leaf: "Card.MenuItem.Delete"
        ) { model.deleteSegment(id: segment.id) }
        var speakerAndPhrase = [assign]
        if model.ruleLists.offersIgnorePhrase(segment) {
            speakerAndPhrase.append(MenuActionItem(
                id: "ignorePhrase", title: Text("Ignore This Phrase…"), symbol: "eye.slash", leaf: "Card.MenuItem.IgnorePhrase"
            ) { model.ruleLists.beginIgnoringPhrase(of: segment) })
        }
        return [start, edit, copyItems, reshape, speakerAndPhrase, [delete]]
    }

    private var copyItems: [MenuActionItem] {
        let hasEntry = entryID != nil
        return [
            MenuActionItem(id: "copy", title: Text("Copy Segment"), symbol: "doc.on.doc", leaf: "Card.MenuItem.Copy") { copySegment() },
            MenuActionItem(id: "copyTimestamp", title: Text("Copy Timestamp"), symbol: "clock", leaf: "Card.MenuItem.CopyTimestamp") {
                model.copyTimestamp(of: segment)
            },
            MenuActionItem(
                id: "copyLink", title: Text("Copy Link to This Segment"), symbol: "link", isEnabled: { hasEntry },
                leaf: "Card.MenuItem.CopyLink"
            ) { copyDeeplink() },
        ]
    }

    /// Notes and favorites are kept on the library entry, so a batch result, fetched subtitles or a restored take has nowhere to put them.
    private var libraryOnlyReason: LocalizedStringKey? {
        entryID == nil ? "Save the transcript to the library first" : nil
    }

    private var assignSegmentMenu: some View {
        Menu("Assign This Segment to", systemImage: "person.crop.circle") { assignItems }
    }

    private var assignItems: some View {
        SegmentAssignItems(segment: segment) {
            draftAssignSpeakerName = ""
            assigningSpeaker = true
        }
        .equatable()
    }

    private func splitSegment() {
        model.splitAtPlayingWord(segment)
    }

    private func readFromHere() {
        Task { await model.readAloud(ReadAloudRequest(kind: .transcript, fromSegment: segment.id)) }
    }

    private func beginEditing() {
        draftText = segment.text
        editedLine = EditedLine(transcript: model.openTranscriptID, segment: segment)
        inlineEdit.begin()
        Task { @MainActor in editingFocus = true }
    }

    /// How an inline edit ends: Return and focus loss keep the draft, Escape throws it away.
    enum EditEnding {
        case commit
        case cancel

        /// The text to write back, or nil when the transcript stays as it is.
        func textToWrite(draft: String, original: String) -> String? {
            guard self == .commit, draft != original else { return nil }
            return draft
        }
    }

    /// Tracks whether an edit is open, so the focus loss that follows Return or Escape writes nothing the second time.
    struct InlineEdit {
        private(set) var isEditing = false

        mutating func begin() {
            isEditing = true
        }

        mutating func end(_ ending: EditEnding, draft: String, original: String) -> String? {
            guard isEditing else { return nil }
            isEditing = false
            return ending.textToWrite(draft: draft, original: original)
        }
    }

    /// The line an edit was opened on: when another transcript opens, the card can hold that one's line before the edit ends.
    private struct EditedLine {
        let transcript: OpenTranscriptID
        let segment: TranscriptSegment
    }

    private func endEditing(_ ending: EditEnding) {
        guard let line = editedLine,
              let text = inlineEdit.end(ending, draft: draftText, original: line.segment.text) else { return }
        model.editSegment(id: line.segment.id, newText: text, openedOn: line.transcript)
    }

    nonisolated static func syntheticKaraokeTokens(_ text: String) -> [String] {
        text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
    }

    nonisolated static func syntheticKaraokeIndex(cumulativeChars: [Int], progress: Double) -> Int {
        guard let total = cumulativeChars.last, total > 0 else { return cumulativeChars.count - 1 }
        let target = Int((min(1.0, max(0, progress)) * Double(total)).rounded())
        return cumulativeChars.firstIndex { $0 >= target } ?? cumulativeChars.count - 1
    }

    /// The tokens spaced as the card shows them; each token's wash takes the space after it.
    static func syntheticKaraokeLine(tokens: [String]) -> (text: AttributedString, ranges: [NSRange], cumulativeChars: [Int]) {
        var ranges: [NSRange] = []
        var cumulativeChars: [Int] = []
        var location = 0
        var characters = 0
        for (index, token) in tokens.enumerated() {
            let piece = index == tokens.count - 1 ? token : token + " "
            ranges.append(NSRange(location: location, length: piece.utf16.count))
            location += piece.utf16.count
            characters += token.count
            cumulativeChars.append(characters)
        }
        return (AttributedString(tokens.joined(separator: " ")), ranges, cumulativeChars)
    }

    private var highlightedText: AttributedString {
        TranscriptSearchHighlight.attributed(
            segment.text,
            matches: matches,
            currentMatchID: currentMatchID,
            reading: reading?.original.flatMap { ReadingHighlightStyle.bodyRange(of: $0, in: segment.text) },
            readingWash: readingWash
        )
    }

    /// The words as the card shows them, each linked to its start time, and where each one sits for its wash.
    static func karaokeLine(words: [WordTiming]) -> (text: AttributedString, ranges: [WordTiming.ID: NSRange]) {
        var attr = AttributedString()
        var ranges: [WordTiming.ID: NSRange] = [:]
        var location = 0
        for (index, word) in words.enumerated() {
            if index > 0, word.word.first != "'", word.word.first != "\u{2019}" {
                attr.append(AttributedString(" "))
                location += 1
            }
            var piece = AttributedString(word.word)
            piece.link = URL(string: "parola-seek-time://\(word.start)")
            piece.foregroundColor = DS.Color.primaryText
            attr.append(piece)
            ranges[word.id] = NSRange(location: location, length: word.word.utf16.count)
            location += word.word.utf16.count
        }
        return (attr, ranges)
    }

    private func copySegment() {
        let copy = PersonalDataHider.copy(draggablePayload, of: model.transcript, from: model)
        copiedReset?.cancel()
        copiedReset = Task {
            guard await copy.value, !Task.isCancelled else { return }
            copied = true
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }

    private func copyDeeplink() {
        guard let entryID, let url = TranscriptPasteboard.link(entryID: entryID, seconds: segment.start) else { return }
        TranscriptPasteboard.write(url.absoluteString)
    }

    private var draggablePayload: String {
        let stamp = Timecode.format(segment.start)
        let body = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let speaker = Self.speakerLabel(for: segment.speaker) {
            return "\(stamp)  \(speaker): \(body)"
        }
        return "\(stamp)  \(body)"
    }
}

extension SegmentCard: Equatable {
    nonisolated static func == (lhs: SegmentCard, rhs: SegmentCard) -> Bool {
        lhs.segment == rhs.segment
            && lhs.isCurrent == rhs.isCurrent
            && lhs.confidenceBucket == rhs.confidenceBucket
            && lhs.qcIssues == rhs.qcIssues
            && lhs.translation == rhs.translation
            && lhs.translationSideBySide == rhs.translationSideBySide
            && lhs.pairColumn == rhs.pairColumn
            && lhs.reading == rhs.reading
            && lhs.isFavorite == rhs.isFavorite
            && lhs.note == rhs.note
            && lhs.speakerColor == rhs.speakerColor
            && lhs.speakerHasPerson == rhs.speakerHasPerson
            && lhs.matches == rhs.matches
            && lhs.currentMatchID == rhs.currentMatchID
            && lhs.isHighlighting == rhs.isHighlighting
            && lhs.hasPlayer == rhs.hasPlayer
            && lhs.isLast == rhs.isLast
            && lhs.entryID == rhs.entryID
            && lhs.monospacedTimestamps == rhs.monospacedTimestamps
            && lhs.timestamps == rhs.timestamps
            && lhs.karaoke == rhs.karaoke
            && lhs.themeRevision == rhs.themeRevision
            && lhs.isEditable == rhs.isEditable
            && lhs.pendingEdit == rhs.pendingEdit
            && lhs.isSelected == rhs.isSelected
            && lhs.isKeyFocused == rhs.isKeyFocused
            && lhs.playback === rhs.playback
    }
}

/// The two alerts the speaker chip and the assign menu raise; a viewer never opens them, so it never builds them.
private struct SegmentCardAlerts: ViewModifier {
    let isEditable: Bool
    let speaker: String?
    let segmentID: TranscriptSegment.ID
    @Binding var renamingSpeaker: Bool
    @Binding var draftSpeakerName: String
    @Binding var assigningSpeaker: Bool
    @Binding var draftAssignSpeakerName: String

    @Environment(AppModel.self) private var model

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEditable {
            content
                .alert("Rename speaker", isPresented: $renamingSpeaker, presenting: speaker) { current in
                    TextField("Name", text: $draftSpeakerName)
                    Button("Cancel", role: .cancel) {}
                    Button("Rename") {
                        let trimmed = draftSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines)
                        model.peopleController.renameSpeakerLabel(current, to: trimmed)
                    }
                }
                .alert("Assign speaker", isPresented: $assigningSpeaker) {
                    TextField("Name", text: $draftAssignSpeakerName)
                    Button("Cancel", role: .cancel) {}
                    Button("Assign") {
                        let trimmed = draftAssignSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task { await model.peopleController.assignSegment(segmentID, toNewPersonNamed: trimmed) }
                    }
                }
        } else {
            content
        }
    }
}

/// Its own view so the people lists are read when the menu is built, not on every pass of the card.
private struct SegmentAssignItems: View, Equatable {
    let segment: TranscriptSegment
    let onNewPerson: () -> Void

    nonisolated static func == (lhs: SegmentAssignItems, rhs: SegmentAssignItems) -> Bool {
        lhs.segment == rhs.segment
    }

    @Environment(AppModel.self) private var model

    var body: some View {
        let choices = model.peopleController.segmentSpeakerChoices(peopleLimit: 10)
        ForEach(choices.speakers, id: \.self) { name in
            Toggle(isOn: Binding(
                get: { name == segment.speaker },
                set: { _ in model.assignSpeaker(name, toSegmentID: segment.id) }
            )) {
                Text(verbatim: name)
            }
            .axLeaf("Card.MenuItem.AssignSpeaker.\(name)")
        }
        if !choices.speakers.isEmpty { Divider() }
        ForEach(choices.people.top) { person in
            Button(person.name) { model.assignSpeaker(person.name, toSegmentID: segment.id) }
                .axLeaf("Card.MenuItem.AssignPerson.\(person.name)")
        }
        MorePeopleMenu(people: choices.people.more) { model.assignSpeaker($0.name, toSegmentID: segment.id) }
        Button("New Person…", action: onNewPerson)
            .axLeaf("Card.MenuItem.AssignNewPerson")
        if segment.speaker != nil {
            Divider()
            Button("No Speaker") { model.assignSpeaker(nil, toSegmentID: segment.id) }
                .axLeaf("Card.MenuItem.NoSpeaker")
        }
    }
}
