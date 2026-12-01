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
                                LiveTurnRow(paragraph: paragraph, color: paragraph.speaker.map(colorOf) ?? DS.Color.primaryText, serif: serif)
                                    .equatable()
                            }
                            LivePartialRow(model: model, serif: serif)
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
                    .onChange(of: model.livePartialText) { _, _ in follow(proxy) }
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
        .buttonStyle(.plain)
        .glassEffect(.regular, in: Capsule())
        .padding(.bottom, 12 + (model.recording?.liveBehind == true ? 28 : 0))
        .axLeaf("Button.BackToLive")
    }

    @ViewBuilder
    private func footer(_ take: RecordingSession) -> some View {
        if take.state == .finishing {
            strip(Text("Finishing…"), symbol: "hourglass")
        } else if take.liveBehind {
            strip(Text("Live text is running behind. The full transcript comes when you stop."), symbol: "hourglass")
        }
    }

    private func strip(_ text: Text, symbol: String) -> some View {
        Label { text } icon: { Image(systemName: symbol) }
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.secondaryText)
            .frame(maxWidth: .infinity, minHeight: 28)
            .background(DS.Palette.surface)
    }

    private func follow(_ proxy: ScrollViewProxy) {
        guard atBottom else { return }
        proxy.scrollTo(Self.endID, anchor: .bottom)
    }

    private func announceNewestTurn() {
        guard isOnScreen, let last = LiveParagraphs.make(from: model.liveSegments).last else { return }
        announce([last.speaker, last.text].compactMap { $0 }.joined(separator: ", "), priority: .medium)
    }

    private func copyAll() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.liveTranscriptPlainText(), forType: .string)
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
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.liveTranscriptPlainText(), forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.plain)
            .help("Copy All")
            .accessibilityLabel("Copy All")
            .axLeaf("Button.CopyAll")
            Button { model.toggleLiveTranscriptPin() } label: {
                Image(systemName: model.liveTranscriptPinned ? "pin.fill" : "pin")
                    .foregroundStyle(model.liveTranscriptPinned ? DS.Color.accentInk : DS.Color.secondaryText)
            }
            .buttonStyle(.plain)
            .help("Keep on Top")
            .accessibilityLabel("Keep on Top")
            .accessibilityValue(model.liveTranscriptPinned ? "On" : "Off")
            .axLeaf("Button.KeepOnTop")
            Button { model.closeLiveTranscript() } label: {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .foregroundStyle(DS.Color.secondaryText)
            }
            .buttonStyle(.plain)
            .help("Hide Live Transcript")
            .accessibilityLabel("Hide Live Transcript")
            .axLeaf("Button.HideLiveTranscript")
            Button { TakeRemote.stopOrCancel(model, cancels: take.isArming) } label: { DS.Floating.takeStop }
                .buttonStyle(.plain)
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

/// One turn: the speaker's name in their colour with the time it started, then the words. Clicking the name names the speaker.
struct LiveTurnRow: View, Equatable {
    let paragraph: LiveParagraph
    let color: Color
    let serif: Bool
    @State private var naming = false

    nonisolated static func == (lhs: LiveTurnRow, rhs: LiveTurnRow) -> Bool {
        lhs.paragraph == rhs.paragraph && lhs.color == rhs.color && lhs.serif == rhs.serif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let speaker = paragraph.speaker {
                HStack {
                    Button { naming = true } label: {
                        Text(verbatim: speaker)
                            .font(DS.Font.bodyStrong)
                            .foregroundStyle(color)
                    }
                    .buttonStyle(.plain)
                    .help("Name This Speaker")
                    .popover(isPresented: $naming, arrowEdge: .bottom) { AssignSpeakerPopover(liveLabel: speaker) }
                    .axLeaf("Button.NameSpeaker")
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
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: [paragraph.speaker, paragraph.text].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAction(named: "Name This Speaker") { if paragraph.speaker != nil { naming = true } }
        .contextMenu {
            Button("Copy Line") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(paragraph.text, forType: .string)
            }
        }
    }
}

/// The only view that reads the unsettled tail, so a partial redraws one row.
private struct LivePartialRow: View {
    let model: AppModel
    let serif: Bool

    var body: some View {
        if !model.livePartialText.isEmpty {
            Text(verbatim: model.livePartialText)
                .font(DS.Font.transcriptCompact(serif: serif))
                .foregroundStyle(DS.Color.liveTail)
                .padding(.leading, DS.Spacing.transcriptLeadingCompact)
        }
    }
}
