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
            (action, symbol, key) = (.pause, "speaker.wave.2.fill", "Pause reading")
        case .paused:
            (action, symbol, key) = (.resume, "speaker.wave.2.fill", "Resume reading")
        case .waiting:
            (action, symbol, key) = (.resume, "speaker.wave.2.fill", "Resume reading")
            waiting = String(localized: "This voice can't keep up at this speed.")
        case .preparing:
            (action, symbol, key) = (.none, "speaker.wave.2.fill", "Preparing…")
        case .failed(let message):
            (action, symbol, key) = (.retry, "speaker.wave.2", "Try again")
            failure = message
        case .idle, .noVoice:
            (action, symbol, key) = (.start, "speaker.wave.2", "Read aloud")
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
            Menu {
                ReadAloudMenuItems(kind: kind)
            } label: {
                Label(LocalizedStringKey(status.titleKey), systemImage: status.symbol)
            } primaryAction: {
                if status.isEnabled { perform(status.action, kind: kind) }
            }
            .disabled(!status.isEnabled && status.action != .none && model.readAloud.item == nil)
            .help((status.blockedMessage ?? status.failureMessage ?? status.waitingMessage).map { Text($0) } ?? Text(LocalizedStringKey(status.titleKey)))
            .axLeaf("Toolbar.Transcript.Button.ReadAloud")
        }
    }

    private var kind: ReadAloudRequest.Kind? {
        source.readKind
    }

    private func perform(_ action: ReadAloudButtonStatus.Action, kind: ReadAloudRequest.Kind) {
        switch action {
        case .start: Task { await model.readAloud(ReadAloudRequest(kind: kind)) }
        case .pause: Task { await model.pauseReading() }
        case .resume: Task { await model.resumeReading() }
        case .retry: Task { await model.retryReading() }
        case .none: break
        }
    }
}

extension AppModel.TranscriptPaneMode {
    var readKind: ReadAloudRequest.Kind? {
        switch self {
        case .transcript: .transcript
        case .summary: .summary
        case .chat: nil
        }
    }
}

/// The read button's menu, shared with the Now Reading item that takes its place while the shown entry is read.
struct ReadAloudMenuItems: View {
    let kind: ReadAloudRequest.Kind
    var forReadingItem = false

    @Environment(AppModel.self) private var model

    var body: some View {
        let blocked = model.readingBlockedReason != nil
        let status = model.readButtonStatus(for: kind)
        if !forReadingItem, let failure = status.failureMessage {
            Button(failure) {}
                .disabled(true)
                .axLeaf("Toolbar.Transcript.MenuItem.FailureReason")
            Button("Try Again") { Task { await model.retryReading() } }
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
                Button("Read Translation (\(LanguageDisplay.midSentenceName(for: target) ?? target))") {
                    Task { await model.readAloud(ReadAloudRequest(kind: .translation)) }
                }
                .disabled(blocked)
                .axLeaf("Translation.Button.ReadAloud")
            }
            Button("Read from Current Segment") {
                Task { await model.readAloud(ReadAloudRequest(kind: .transcript, fromSegment: model.currentSegmentID)) }
            }
            .disabled(blocked || model.currentSegmentID == nil)
            .axLeaf("Toolbar.Transcript.MenuItem.ReadFromCurrentSegment")
        }
        if kind == .summary, status.action == .start {
            Button("Read aloud") { Task { await model.readAloud(ReadAloudRequest(kind: .summary)) } }
                .disabled(blocked || !model.hasReadableContent(.summary))
                .axLeaf("Toolbar.Transcript.MenuItem.ReadSummary")
        }
        Button("Choose Voice…") { model.presentVoiceChooser(for: kind) }
            .disabled(!model.hasReadableContent(kind))
            .axLeaf("Toolbar.Transcript.MenuItem.ChooseVoice")
        if !forReadingItem {
            Button("Stop Reading") { Task { await model.stopReading() } }
                .disabled(model.readAloud.item == nil)
                .axLeaf("Toolbar.Transcript.MenuItem.StopReading")
        }
    }
}
