import SwiftUI
import ParolaCore
import ParolaDictation

struct DictationView: View {
    let model: AppModel
    @Bindable var controller: DictationController
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onShowMenu: (() -> Void)?

    @State private var startedAt: Date = Date()
    @State private var cancelOffered = false

    private var state: DictationCoordinator.State { controller.state }

    var body: some View {
        DictationHUDFace(
            style: model.settings.dictationIndicatorStyle.drawn,
            phase: phase,
            words: phase == .editing ? controller.editInstruction ?? "" : controller.recentDictation,
            note: controller.hudNote,
            modeName: controller.takeAsks ? nil : controller.styleName ?? model.dictationStyleName(id: model.dictationStyleID(for: nil)),
            asks: controller.takeAsks,
            translatesInto: controller.takeTranslatesInto,
            answer: DictationAnswerCard(question: controller.question),
            meter: controller.levelMeter,
            clock: .running(since: startedAt),
            opacity: model.settings.dictationHudOpacity,
            onStop: onStop,
            onCancel: cancelOffered || controller.modelDownloadProgress != nil || controller.preparingModel || phase == .editing ? onCancel : nil,
            onDismiss: onDismiss,
            onShowHistory: showInHistory,
            onTryAgain: controller.canTryAgain ? { controller.tryAgain() } : nil,
            onCopy: copyHeld,
            onCopyOriginal: isEdited ? { controller.copyEditOriginal() } : nil,
            onUndo: { controller.undoLearned() },
            onDownloadAgain: downloadAgain,
            onShowMenu: onShowMenu,
            onOutcomeHeight: { controller.outcomeLaidOut(height: $0) }
        )
        .padding(DS.Spacing.tight)
        .floatingFace(anchor: growthEdge)
        .onHover { controller.question.pointer(isOver: $0) }
        .onChange(of: state) { _, newValue in
            if case .listening = newValue { startedAt = Date() }
        }
        .task(id: state) { await offerCancel() }
        .axBranch("Dictation")
    }

    private var isEdited: Bool {
        if case .edited = phase { true } else { false }
    }

    private var phase: DictationHUDPhase {
        if let progress = controller.modelDownloadProgress { return .downloading(progress) }
        if controller.preparingModel { return .preparing }
        if controller.retrying { return .transcribing }
        if controller.editInstruction != nil, state == .transcribing || state == .idle { return .editing }
        switch state {
        case .idle:
            switch controller.beat {
            case .inserted?: return .inserted
            case .edited(_, let note)?: return .edited(note)
            case .learned(let pair, _)?: return .learned(DictationController.learnedLine(pair))
            case .insertedUncleaned(let note, _)?: return .insertedUncleaned(note)
            case .nothingHeard?: return .nothingHeard
            case .refused(let message)?: return .failed(message)
            case .copied(let message)?: return .copied(message)
            case nil: return controller.question.card == nil ? .ready : .answer
            }
        case .listening: return .listening
        case .transcribing: return .transcribing
        case .failed(let message):
            if controller.failureIsOnClipboard || TextInsertionError.leavesTextOnClipboard(message) { return .copied(message) }
            if DictationController.isNotice(message) { return .notice(message) }
            return .failed(message.isEmpty ? String(localized: "Failed") : message)
        }
    }

    /// Offered on the failure of a take whose model didn't load.
    private var downloadAgain: (() -> Void)? {
        guard case .failed = state, case .failed = phase, let name = controller.brokenModel else { return nil }
        return {
            model.downloadModelAgain(name)
            onDismiss?()
        }
    }

    /// Offered on the clipboard face, on a take that ended without typing, on a failure whose take kept its audio, and on text that went in without its clean-up.
    private var showInHistory: (() -> Void)? {
        let uncleaned: UUID? = if case .insertedUncleaned(_, let record)? = controller.beat { record } else { nil }
        guard model.dictationHistoryIsOn, let id = controller.lastRecordID ?? uncleaned else { return nil }
        switch phase {
        case .copied, .insertedUncleaned: break
        case .failed:
            let history = model.dictationHistory
            guard controller.heldText != nil || history.audioPending.contains(id) || history.record(id: id)?.audioFileName != nil else { return nil }
        default: return nil
        }
        return {
            model.openDictationHistory(selecting: id)
            model.bringMainWindowForward()
        }
    }

    /// A take that ended without typing and never reached History keeps its text here, so it doesn't vanish.
    private var copyHeld: (() -> Void)? {
        guard case .failed = phase, controller.heldText != nil, controller.lastRecordID == nil else { return nil }
        return { controller.copyHeldText() }
    }

    /// The edge each style grows from, so the face scales in from it.
    private var growthEdge: UnitPoint {
        switch model.settings.dictationIndicatorStyle.drawn {
        case .nearField, .notch, .hidden: .top
        case .overlay: .bottom
        case .minimal: .bottomTrailing
        }
    }

    /// Cancel shows up only after a second of transcribing, so the second click of a double-click on Stop finds nothing there.
    private func offerCancel() async {
        cancelOffered = false
        guard case .transcribing = state else { return }
        try? await Task.sleep(for: .seconds(1))
        if !Task.isCancelled { cancelOffered = true }
    }
}
