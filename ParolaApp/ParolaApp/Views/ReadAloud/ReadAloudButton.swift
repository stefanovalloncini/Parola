import SwiftUI
import ParolaCore

/// What the read button shows and does for the reading's state, the entry it is on and the recording around it.
struct ReadAloudButtonStatus: Equatable {
    enum Action: Equatable {
        case start
        case pause
        case resume
        case retry
        case none
    }

    var action: Action
    var symbol: String
    var titleKey: String
    var isEnabled: Bool
    var blockedMessage: String?
    var failureMessage: String?
    var waitingMessage: String?

    static func resolve(
        state: ReadAloudController.State,
        readsThis: Bool,
        blocked: ReadAloudController.BlockedReason?,
        hasContent: Bool
    ) -> ReadAloudButtonStatus {
        let effective: ReadAloudController.State = readsThis ? state : .idle
        let action: Action
        let symbol: String
        let key: String
        var failure: String?
        var waiting: String?
        switch effective {
        case .reading:
            (action, symbol, key) = (.pause, DS.Symbol.readAloudActive, "Pause reading")
        case .paused:
            (action, symbol, key) = (.resume, DS.Symbol.readAloudActive, "Resume reading")
        case .waiting:
            (action, symbol, key) = (.resume, DS.Symbol.readAloudActive, "Resume reading")
            waiting = String(localized: "This voice can't keep up at this speed.")
        case .preparing:
            (action, symbol, key) = (.none, DS.Symbol.readAloudActive, "Preparing…")
        case .failed(let message):
            (action, symbol, key) = (.retry, DS.Symbol.readAloud, "Try again")
            failure = message
        case .idle, .noVoice:
            (action, symbol, key) = (.start, DS.Symbol.readAloud, "Read aloud")
        }
        let needsFreeOutput = action == .start || action == .resume || action == .retry
        let isBlocked = needsFreeOutput && blocked != nil
        return ReadAloudButtonStatus(
            action: action,
            symbol: symbol,
            titleKey: key,
            isEnabled: action != .none && !isBlocked && (hasContent || action == .pause || action == .resume),
            blockedMessage: isBlocked ? blocked?.message : nil,
            failureMessage: failure,
            waitingMessage: waiting
        )
    }
}

extension AppModel {
    var readButtonEntryID: String {
        selectedEntryID ?? Self.unsavedReadingID
    }

    func hasReadableContent(_ kind: ReadAloudRequest.Kind) -> Bool {
        switch kind {
        case .transcript, .translation: hasTranscript && !transcriptIsEmpty
        case .summary: transcript?.summary != nil
        }
    }

    func readButtonStatus(for kind: ReadAloudRequest.Kind) -> ReadAloudButtonStatus {
        ReadAloudButtonStatus.resolve(
            state: readAloud.state,
            readsThis: readAloud.reads(entryID: readButtonEntryID, inPane: kind),
            blocked: readingBlockedReason,
            hasContent: hasReadableContent(kind)
        )
    }
}

/// Reads what the pane shows: the transcript, or the summary. The Chat pane has nothing to read.
struct ReadAloudButton: View {
    let source: AppModel.TranscriptPaneMode

    @Environment(AppModel.self) private var model

    var body: some View {
        if let kind {
            let status = model.readButtonStatus(for: kind)
            ToolbarSplit(
                action: { if status.isEnabled { perform(status.action, kind: kind) } },
                title: LocalizedStringKey(status.titleKey),
                help: (status.blockedMessage ?? status.failureMessage ?? status.waitingMessage).map { Text($0) } ?? Text(LocalizedStringKey(status.titleKey)),
                leaf: "Toolbar.Transcript.Button.ReadAloud",
                menuHelp: "Reading options",
                menuLeaf: "Toolbar.Transcript.Menu.ReadAloud"
            ) {
                Image(systemName: status.symbol)
                    .contentTransition(.symbolEffect(.replace))
            } menu: {
                ReadAloudMenuItems(kind: kind)
            }
            .disabled(!status.isEnabled && status.action != .none && model.readAloud.item == nil)
        }
    }

    private var kind: ReadAloudRequest.Kind? {
        source.readKind
    }

    private func perform(_ action: ReadAloudButtonStatus.Action, kind: ReadAloudRequest.Kind) {
        Self.perform(action, kind: kind, model: model)
    }

    fileprivate static func perform(_ action: ReadAloudButtonStatus.Action, kind: ReadAloudRequest.Kind, model: AppModel) {
        switch action {
        case .start: Task { await model.readAloud(ReadAloudRequest(kind: kind)) }
        case .pause: Task { await model.pauseReading() }
        case .resume: Task { await model.resumeReading() }
        case .retry: Task { await model.retryReading() }
        case .none: break
        }
    }
}

/// The read button as a submenu of More, for the width where the toolbar has no room for it.
struct ReadAloudMoreItem: View {
    let source: AppModel.TranscriptPaneMode

    @Environment(AppModel.self) private var model

    var body: some View {
        if let kind = source.readKind {
            let status = model.readButtonStatus(for: kind)
            Menu {
                Button {
                    if status.isEnabled { ReadAloudButton.perform(status.action, kind: kind, model: model) }
                } label: {
                    Label(LocalizedStringKey(status.titleKey), systemImage: status.symbol)
                }
                .disabled(!status.isEnabled)
                Divider()
                ReadAloudMenuItems(kind: kind)
            } label: {
                Label("Read Aloud", systemImage: DS.Symbol.readAloud)
            }
            .axLeaf("Toolbar.Transcript.Menu.ReadAloudMore")
        }
    }
}

extension AppModel.TranscriptPaneMode {
    var readKind: ReadAloudRequest.Kind? {
        switch self {
        case .transcript: .transcript
        case .summary: .summary
        case .chat, .notes: nil
        }
    }
}

/// The read button's menu, shared with the Now Reading item that takes its place while the shown entry is read.
struct ReadAloudMenuItems: View {
    let kind: ReadAloudRequest.Kind
    var forReadingItem = false

    @Environment(AppModel.self) private var model

    var body: some View {
        let _ = BodyProbe.hit("ReadAloudMenuItems", model)
        let blocked = model.readingBlockedReason != nil
        let status = model.readButtonStatus(for: kind)
        Group {
            if !forReadingItem, let failure = status.failureMessage {
                Button(failure) {}
                    .disabled(true)
                    .axLeaf("Toolbar.Transcript.MenuItem.FailureReason")
                Button { Task { await model.retryReading() } } label: { Label("Try Again", systemImage: "arrow.clockwise") }
                    .disabled(blocked)
                    .axLeaf("Toolbar.Transcript.MenuItem.TryAgain")
                Divider()
            }
            if !forReadingItem, let waiting = status.waitingMessage {
                Button(waiting) {}
                    .disabled(true)
                    .axLeaf("Toolbar.Transcript.MenuItem.WaitingReason")
                Divider()
            }
            if kind == .transcript {
                if let target = model.transcript?.translation?.targetLanguage {
                    Button {
                        Task { await model.readAloud(ReadAloudRequest(kind: .translation)) }
                    } label: {
                        Label("Read Translation (\(LanguageDisplay.midSentenceName(for: target) ?? target))", systemImage: DS.Symbol.translation)
                    }
                    .disabled(blocked)
                    .axLeaf("Translation.Button.ReadAloud")
                }
                Button {
                    Task { await model.readAloud(ReadAloudRequest(kind: .transcript, fromSegment: model.currentSegmentID)) }
                } label: {
                    Label("Read from Current Segment", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                .disabled(blocked || !model.hasCurrentSegment)
                .axLeaf("Toolbar.Transcript.MenuItem.ReadFromCurrentSegment")
            }
            if kind == .summary, status.action == .start {
                Button { Task { await model.readAloud(ReadAloudRequest(kind: .summary)) } } label: { Label("Read aloud", systemImage: DS.Symbol.readAloud) }
                    .disabled(blocked || !model.hasReadableContent(.summary))
                    .axLeaf("Toolbar.Transcript.MenuItem.ReadSummary")
            }
            Button { model.presentVoiceChooser(for: kind) } label: { Label("Choose Voice…", systemImage: DS.Symbol.voice) }
                .disabled(!model.hasReadableContent(kind))
                .axLeaf("Toolbar.Transcript.MenuItem.ChooseVoice")
            if !forReadingItem {
                Button { Task { await model.stopReading() } } label: { Label("Stop Reading", systemImage: "stop.circle") }
                    .disabled(model.readAloud.item == nil)
                    .axLeaf("Toolbar.Transcript.MenuItem.StopReading")
            }
        }
        .menuIcons()
    }
}
