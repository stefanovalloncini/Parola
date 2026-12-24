import AppKit
import SwiftUI
import ParolaCore

/// The floating Live Transcript: the take's words by speaker, following the newest line.
struct LiveTranscriptPanelView: View {
    let model: AppModel
    @State private var isOnScreen = true
    @State private var atBottom = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.serifTranscript) private var serif

    private static let followSlack: CGFloat = 24
    static let loadingLine: LocalizedStringKey = "Recording. Live text starts once the model has loaded."
    private static let endID = "end"

    var body: some View {
        VStack(spacing: 0) {
            if isOnScreen, let take = model.recording, model.liveTranscriptTakeIsOn {
                LiveTranscriptHeader(model: model, take: take, ticks: take.state == .recording)
                Divider()
                transcript(take)
                    .overlay(alignment: .top) { CatchMeUpCard().environment(model) }
            } else if isOnScreen, let notice = model.takeSavedNotice {
                LiveTranscriptSaved(model: model, notice: notice)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(DS.Palette.surface)
        .overlay { if contrast == .increased { Rectangle().strokeBorder(.primary.opacity(0.5), lineWidth: 1) } }
        .background(WindowShownReader { isOnScreen = $0 })
        .axBranch("LiveTranscript")
    }

    @ViewBuilder
    private func transcript(_ take: RecordingSession) -> some View {
        let paragraphs = LiveParagraphs.make(from: model.liveSegments)
        let colorOf = LiveTurns.colors(for: model.liveSegments, in: model)
        ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                if paragraphs.isEmpty && model.livePartialText.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(paragraphs) { paragraph in
                                LiveTurnRow(
                                    paragraph: paragraph, color: paragraph.speaker.map(colorOf) ?? DS.Color.primaryText, serif: serif,
                                    isEditing: model.liveNaming?.rowID == paragraph.id, model: model
                                )
                                .equatable()
                            }
                            LivePartialRow(model: model, serif: serif) { follow(proxy) }
                            Color.clear.frame(height: 1).id(Self.endID)
                        }
                        .padding(.horizontal, DS.Spacing.large)
                        .padding(.vertical, DS.Spacing.regular)
                    }
                    .onScrollGeometryChange(for: CGFloat.self) { geometry in
                        geometry.contentSize.height - geometry.contentOffset.y - geometry.containerSize.height
                    } action: { _, distance in
                        atBottom = distance <= Self.followSlack
                    }
                    .onChange(of: model.liveSegments.last?.text) { _, _ in follow(proxy) }
                    .onChange(of: model.liveNaming == nil) { _, ended in if ended { follow(proxy) } }
                    .onChange(of: model.liveSegments.count) { _, _ in announceNewestTurn() }
                }
                if !atBottom { backToLive(proxy) }
                footer(take)
            }
        }
        .contextMenu { Button("Copy All") { copyAll() } }
    }

    private var emptyState: some View {
        VStack(spacing: DS.Spacing.small) {
            Image(systemName: "waveform")
                .font(.system(size: 28))
                .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
                .accessibilityHidden(true)
            Text(model.recording?.liveTextNote == .loading ? Self.loadingLine : "Waiting for speech…")
                .font(DS.Font.body)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, DS.Spacing.large)
        .foregroundStyle(DS.Color.secondaryText)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func backToLive(_ proxy: ScrollViewProxy) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : DS.Motion.transcriptFollow) { proxy.scrollTo(Self.endID, anchor: .bottom) }
        } label: {
            Label("Back to Live", systemImage: "arrow.down")
                .font(DS.Font.secondary)
                .padding(.horizontal, DS.Spacing.regular)
                .frame(height: 28)
        }
        .buttonStyle(WashOverButtonStyle(tinted: false))
        .glassEffect(.regular, in: Capsule())
        .padding(.bottom, 12 + (model.recording.map { Self.footerNote(for: $0, micMuted: model.takeMicMuted) != nil } == true ? 28 : 0))
        .axLeaf("Button.BackToLive")
    }

    enum FooterNote: Equatable {
        case finishing
        case micMuted
        case stopped
        case behind
    }

    /// The one line under the words: the take finishing, else your microphone muted, else live text stopped or running behind.
    nonisolated static func footerNote(for take: RecordingSession, micMuted: Bool) -> FooterNote? {
        if take.state == .finishing { return .finishing }
        if micMuted, take.isCapturing { return .micMuted }
        if take.liveTextNote == .stopped { return .stopped }
        return take.liveBehind ? .behind : nil
    }

    @ViewBuilder
    private func footer(_ take: RecordingSession) -> some View {
        switch Self.footerNote(for: take, micMuted: model.takeMicMuted) {
        case .finishing:
            strip(Text("Finishing…"), symbol: "hourglass")
        case .micMuted:
            strip(Text("Microphone muted"), symbol: "mic.slash")
        case .stopped:
            strip(Text("Live text stopped."), symbol: "text.badge.xmark")
        case .behind:
            strip(Text("Live text is running behind. The full transcript comes when you stop."), symbol: "hourglass")
        case nil:
            EmptyView()
        }
    }

    private func strip(_ text: Text, symbol: String) -> some View {
        Label { text } icon: { Image(systemName: symbol) }
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.secondaryText)
            .frame(maxWidth: .infinity, minHeight: 28)
            .background(DS.Palette.surface)
    }

    /// A name being typed holds the panel where it is, so its row stays under the field.
    nonisolated static func follows(atBottom: Bool, naming: Bool) -> Bool {
        atBottom && !naming
    }

    private func follow(_ proxy: ScrollViewProxy) {
        guard Self.follows(atBottom: atBottom, naming: model.liveNaming != nil) else { return }
        proxy.scrollTo(Self.endID, anchor: .bottom)
    }

    private func announceNewestTurn() {
        guard isOnScreen, let last = LiveParagraphs.make(from: model.liveSegments).last else { return }
        announce([last.speaker, last.text].compactMap { $0 }.joined(separator: ", "), priority: .medium)
    }

    private func copyAll() {
        PersonalDataHider.copy(model.liveTranscriptPlainText(), from: model)
    }
}

/// Where the take went, in place of the words, for as long as the saved-take notice lasts.
private struct LiveTranscriptSaved: View {
    let model: AppModel
    let notice: TakeSavedNotice

    var body: some View {
        VStack(spacing: DS.Spacing.regular) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 28))
                .foregroundStyle(DS.Color.successText)
                .accessibilityHidden(true)
            Text(verbatim: TakeSavedToast.message(title: notice.title, category: notice.category, folder: notice.folderName))
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.primaryText)
                .multilineTextAlignment(.center)
            HStack(spacing: DS.Spacing.small) {
                Button("Open") {
                    model.bringMainWindowForward()
                    if model.libraryEntry(id: notice.entryID) != nil { _ = model.loadEntry(notice.entryID) } else { model.goHome() }
                    model.dismissTakeSaved()
                }
                .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                .axLeaf("Button.Open")
                Button("Copy") { Task { await model.copySavedTake(notice.entryID) } }
                    .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                    .help("Copy Transcript")
                    .axLeaf("Button.Copy")
            }
        }
        .padding(DS.Spacing.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowShownReader { if $0 { model.takeSavedCameOnScreen() } }.id(notice.id))
        .onHover { model.holdTakeSaved($0) }
        .onDisappear { model.holdTakeSaved(false) }
        .axBranch("LiveTranscriptSaved")
    }
}

private struct LiveTranscriptHeader: View {
    let model: AppModel
    let take: RecordingSession
    let ticks: Bool

    var body: some View {
        let now = model.takeClockNow(following: ticks)
        HStack(spacing: DS.Spacing.snug) {
            TakeLight(take: take, pulsesFrom: ticks ? take.clockOrigin : nil)
            Text(verbatim: TakeRemote.clock(for: take, now: now))
                .font(DS.Font.takeTimerCompact)
                .foregroundStyle(DS.Color.primaryText)
            Text(verbatim: take.title)
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: DS.Spacing.small)
            if model.features.isEnabled(.ai) {
                CatchMeUpButton().environment(model)
            }
            Button {
                PersonalDataHider.copy(model.liveTranscriptPlainText(), from: model)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(QuietButtonStyle(reach: CGSize(width: 3, height: 3)))
            .help("Copy All")
            .accessibilityLabel("Copy All")
            .axLeaf("Button.CopyAll")
            Button { model.toggleLiveTranscriptPin() } label: {
                Image(systemName: model.liveTranscriptPinned ? "pin.fill" : "pin")
                    .foregroundStyle(model.liveTranscriptPinned ? DS.Color.accentInk : DS.Color.secondaryText)
            }
            .buttonStyle(QuietButtonStyle(reach: CGSize(width: 3, height: 3)))
            .help("Keep on Top")
            .accessibilityLabel("Keep on Top")
            .accessibilityValue(model.liveTranscriptPinned ? "On" : "Off")
            .axLeaf("Button.KeepOnTop")
            Button { model.closeLiveTranscript() } label: {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .foregroundStyle(DS.Color.secondaryText)
            }
            .buttonStyle(QuietButtonStyle(reach: CGSize(width: 3, height: 3)))
            .help("Hide Live Transcript")
            .accessibilityLabel("Hide Live Transcript")
            .axLeaf("Button.HideLiveTranscript")
            Button { TakeRemote.stopOrCancel(model, cancels: take.isArming) } label: { DS.Floating.takeStop }
                .buttonStyle(WashOverButtonStyle(tinted: true))
                .disabled(take.state == .finishing)
                .help(take.isArming ? "Cancel the recording before it starts." : "Stop recording and transcribe.")
                .accessibilityLabel(Text(verbatim: TakeRemote.endTitle(for: take)))
                .axLeaf("Button.Stop")
        }
        .padding(.leading, 56)
        .padding(.trailing, DS.Spacing.regular)
        .frame(height: DS.Floating.capsuleHeight)
    }
}

/// One turn: the speaker's name in their colour with the time it started, then the words. Clicking the name types a new one in its place.
struct LiveTurnRow: View, Equatable {
    let paragraph: LiveParagraph
    let color: Color
    let serif: Bool
    let isEditing: Bool
    let model: AppModel

    enum NameMode: Equatable {
        case name
        case field
        case fieldWithPeople
    }

    nonisolated static func nameMode(row: Int, editing: LiveNamingEdit?, matches: Int) -> NameMode {
        guard editing?.rowID == row else { return .name }
        return matches > 0 ? .fieldWithPeople : .field
    }

    nonisolated static func == (lhs: LiveTurnRow, rhs: LiveTurnRow) -> Bool {
        lhs.paragraph == rhs.paragraph && lhs.color == rhs.color && lhs.serif == rhs.serif && lhs.isEditing == rhs.isEditing
    }

    private var canName: Bool { paragraph.speaker.map(AppModel.canNameLiveSpeaker) ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let speaker = paragraph.speaker {
                HStack(alignment: .firstTextBaseline) {
                    if isEditing {
                        LiveNameEditor(model: model, speaker: speaker)
                    } else if canName {
                        Button { model.beginLiveNaming(speaker, row: paragraph.id) } label: { name(speaker) }
                            .buttonStyle(QuietButtonStyle(reach: CGSize(width: 4, height: 1)))
                            .help("Name Speaker")
                            .axLeaf("Button.NameSpeaker")
                    } else {
                        name(speaker)
                    }
                    Spacer()
                    Text(verbatim: StageClock.text(seconds: Int(paragraph.start)))
                        .font(DS.Font.secondaryDigits)
                        .foregroundStyle(DS.Color.secondaryText)
                }
            }
            Text(verbatim: paragraph.text)
                .font(DS.Font.transcriptCompact(serif: serif))
                .foregroundStyle(DS.Color.primaryText)
                .padding(.leading, DS.Spacing.transcriptLeadingCompact)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: isEditing ? .contain : .combine)
        .accessibilityLabel(Text(verbatim: [paragraph.speaker, paragraph.text].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAction(named: "Name Speaker") {
            if let speaker = paragraph.speaker, canName { model.beginLiveNaming(speaker, row: paragraph.id) }
        }
        .contextMenu {
            Button("Copy Line") {
                PersonalDataHider.copy(paragraph.text, within: PersonalDataContent(texts: [model.liveTranscriptPlainText()]), from: model)
            }
        }
    }

    private func name(_ speaker: String) -> some View {
        Text(verbatim: speaker)
            .font(DS.Font.bodyStrong)
            .foregroundStyle(color)
    }
}

/// The field a live speaker's new name is typed in, inside the panel, with the matching people under it: arrows pick, Return accepts, Esc cancels.
private struct LiveNameEditor: View {
    let model: AppModel
    let speaker: String
    @FocusState private var focused: Bool
    @State private var hovered: Int?

    var body: some View {
        let highlighted = model.liveNaming?.highlighted
        let matches = model.liveNamingMatches
        VStack(alignment: .leading, spacing: 2) {
            TextField(
                text: Binding(get: { model.liveNaming?.text ?? "" }, set: { model.setLiveNamingText($0) }),
                prompt: Text(verbatim: speaker)
            ) {
                Text("Name for \(speaker)")
            }
            .textFieldStyle(.plain)
            .font(DS.Font.bodyStrong)
            .focused($focused)
            .fieldChrome(focused: focused)
            .onSubmit { model.commitLiveNaming() }
            .onKeyPress(.upArrow) {
                model.moveLiveNamingHighlight(by: -1)
                return .handled
            }
            .onKeyPress(.downArrow) {
                model.moveLiveNamingHighlight(by: 1)
                return .handled
            }
            .onExitCommand { model.endLiveNaming() }
            .onChange(of: focused) { _, now in if !now { model.endLiveNaming() } }
            .onAppear { focused = true }
            .accessibilityLabel(Text("Name for \(speaker)"))
            .axLeaf("TextField.SpeakerName")
            ForEach(Array(matches.enumerated()), id: \.element.id) { index, choice in
                Button { model.pickLiveNaming(choice) } label: {
                    HStack(spacing: DS.Spacing.small) {
                        PersonAvatar(
                            name: choice.name, colorIndex: choice.person?.colorIndex ?? 0, side: 16,
                            photo: choice.person.flatMap { model.peopleController.personPhotos[$0.id] }
                        )
                        Text(verbatim: choice.name)
                            .font(DS.Font.body)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if choice.fromCalendar {
                            Text("From the calendar")
                                .font(DS.Font.caption)
                                .opacity(0.7)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, DS.Spacing.small)
                    .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                }
                .buttonStyle(.plain)
                .rowChrome(
                    selected: highlighted == index, hovered: hovered == index, radius: DS.Radius.small,
                    selection: .prominent(fill: DS.Color.accentFill, foreground: DS.Color.onAccent)
                )
                .onHover { inside in
                    if inside { hovered = index } else if hovered == index { hovered = nil }
                }
                .accessibilityAddTraits(highlighted == index ? .isSelected : [])
                .axLeaf("Button.SpeakerName.Person.\(choice.name)")
            }
        }
        .frame(maxWidth: 260, alignment: .leading)
    }
}

/// The only view that reads the unsettled tail, so a partial redraws one row.
private struct LivePartialRow: View {
    let model: AppModel
    let serif: Bool
    let onChange: () -> Void

    var body: some View {
        Group {
            if !model.livePartialText.isEmpty {
                Text(verbatim: model.livePartialText)
                    .font(DS.Font.transcriptCompact(serif: serif))
                    .foregroundStyle(DS.Color.liveTail)
                    .padding(.leading, DS.Spacing.transcriptLeadingCompact)
            }
        }
        .onChange(of: model.livePartialText) { _, _ in onChange() }
    }
}
