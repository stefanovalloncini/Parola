import AppKit
import Foundation

/// A take's controls from outside the window, as the menu bar item and the pill offer them: the calls the Stage makes.
@MainActor
enum TakeRemote {
    /// The take's light: red while it records, amber while it pauses, grey while it starts or finishes, amber once it failed.
    enum Lamp: Equatable {
        case recording
        case paused
        case waiting
        case stopped

        @MainActor var tint: ThemeColor {
            switch self {
            case .recording: DS.Color.recordingFillTheme
            case .paused, .stopped: DS.theme.warningText
            case .waiting: DS.theme.textSecondary
            }
        }
    }

    nonisolated static func lamp(for take: RecordingSession) -> Lamp {
        switch take.state {
        case .recording: .recording
        case .paused: .paused
        case .failed: .stopped
        default: .waiting
        }
    }

    /// The take's time; while it arms, what it waits on: a model's download as a percentage, else "…", never a 0:00 that reads as recording.
    nonisolated static func clock(for take: RecordingSession, now: Date) -> String {
        switch take.state {
        case .arming(.preparingModel(_, let download?)): AppFormat.percent(download)
        case .arming: "…"
        default: StageClock.text(seconds: Int(take.elapsed(at: now)))
        }
    }

    /// What a take that failed out of sight says where its time was.
    nonisolated static func stoppedTitle(bundle: Bundle = .main) -> String {
        String(localized: "Take.Stopped", defaultValue: "Stopped", bundle: bundle)
    }

    /// What VoiceOver hears for a failed take, worded as its banner is: a recording that couldn't start or stopped, or only the reason once its transcription failed.
    nonisolated static func failureStatus(_ message: String, failedWhile: RecordingSession.FailedWhile?, bundle: Bundle = .main) -> String {
        switch failedWhile {
        case .starting: String(localized: "Couldn't start the recording: \(message)", bundle: bundle)
        case .transcribing: message
        case .recording, nil: String(localized: "Recording stopped: \(message)", bundle: bundle)
        }
    }

    /// Why a take the pill and the menu bar item hold as stopped ended, and what VoiceOver hears for it.
    struct Ending: Equatable {
        let reason: String
        let spoken: String
    }

    /// A failure of the recording itself, worded as its banner; else what it recorded ending by itself, in its notice's words, once the take stops; else its transcription's failure.
    nonisolated static func ending(of take: RecordingSession, stopReason: String?, bundle: Bundle = .main) -> Ending? {
        if case .failed(let message) = take.state, take.failedWhile != .transcribing || stopReason == nil {
            return Ending(reason: message, spoken: failureStatus(message, failedWhile: take.failedWhile, bundle: bundle))
        }
        guard let stopReason, !take.isRunning else { return nil }
        return Ending(reason: stopReason, spoken: stopReason)
    }

    /// What needs the user's eye while a take runs, on the Stage and on the surfaces outside the window.
    struct Warning: Equatable {
        let message: String
        let symbol: String
    }

    /// Low disk space first, as it ends the take; then a pause the Mac's sleep caused, or one left for `AppModel.stillPausedAfter`; then a Mac capture that stopped while your microphone records on, or an app not playing yet; then a microphone switch under way, or one that didn't go through; then a track that sends nothing, or only zeros; then silence.
    static func warning(for take: RecordingSession, in model: AppModel) -> Warning? {
        guard take.isRunning else { return nil }
        if model.recordingDiskSpaceLow {
            return Warning(message: String(localized: "Low disk space — recording stops automatically below 200 MB."), symbol: "internaldrive")
        }
        if take.isPaused, let id = model.sleepNoticeID, model.exportNotice?.id == id {
            return Warning(message: AppModel.sleepPausedMessage(), symbol: "moon.zzz")
        }
        if take.isPaused, model.stillPausedTake?.takeID == take.takeID {
            return Warning(message: AppModel.stillPausedMessage(), symbol: "pause.circle")
        }
        if let end = model.takeMacAudioEnd, take.isCapturing {
            return Warning(message: end.shortNote(), symbol: StageBand.stoppedMacSymbol)
        }
        if let app = model.takeWaitingForApp, take.isCapturing {
            return Warning(message: AppModel.waitingForAppMessage(app), symbol: "hourglass")
        }
        if let switching = model.takeMicSwitch, switching.takeID == take.takeID, take.isCapturing {
            return Warning(message: AppModel.micSwitchingMessage(switching.target), symbol: "mic")
        }
        if let note = model.takeMicSwitchNote, note.takeID == take.takeID, take.isCapturing {
            return Warning(message: note.message, symbol: "mic.badge.xmark")
        }
        if let alert = model.recordingTrackAlert, take.state == .recording {
            return Warning(message: alert.message(), symbol: alert.symbol)
        }
        guard model.recordingIsSilent else { return nil }
        return Warning(
            message: StageFacts.silenceWarning(source: take.source, micTrack: model.takeMicMuted ? nil : model.takeMicTrackState),
            symbol: "speaker.slash"
        )
    }

    /// What the take's call ending asks, while the take still records; the Stage, the pill and the menu bar item all draw it.
    static func callEnd(for take: RecordingSession, in model: AppModel) -> CallEndPrompt? {
        guard let prompt = model.callEndPrompt, prompt.takeID == take.takeID, take.isCapturing else { return nil }
        return prompt
    }

    nonisolated static let countdownSeconds = TimeInterval(AppModel.callEndCountdown.components.seconds)

    /// Whole seconds left on a countdown, rounded up, never below zero.
    nonisolated static func secondsLeft(until finish: Date, at now: Date) -> Int {
        max(0, Int(finish.timeIntervalSince(now).rounded(.up)))
    }

    /// How much of the countdown's ring is left, a whole second at a time, from 1 down to 0.
    nonisolated static func countdownFraction(until finish: Date, at now: Date) -> Double {
        min(1, Double(secondsLeft(until: finish, at: now)) / countdownSeconds)
    }

    /// The question, or the countdown that has taken its place.
    nonisolated static func callEndLine(_ prompt: CallEndPrompt, at now: Date, bundle: Bundle = .main) -> String {
        guard let finish = prompt.finishes else { return String(localized: "Call ended. Finish recording?", bundle: bundle) }
        return String(localized: "Finishing in \(secondsLeft(until: finish, at: now)) s", bundle: bundle)
    }

    static func finish(_ model: AppModel) {
        model.finishRecordingAfterCall()
    }

    static func keepRecording(_ model: AppModel) {
        model.keepRecordingAfterCall()
    }

    /// From the count-in until Stop there is a take to stop or cancel; one finishing is already on its way to the library.
    nonisolated static func canEnd(_ take: RecordingSession?) -> Bool {
        guard let take else { return false }
        return take.isRunning && take.state != .finishing
    }

    /// Discard… is for audio already recorded; a take still arming has none, and its Stop already ends it quietly.
    nonisolated static func canDiscard(_ take: RecordingSession?) -> Bool {
        take?.isCapturing ?? false
    }

    /// What VoiceOver reads for the take: what it is doing, then its time in words.
    nonisolated static func spokenStatus(
        for take: RecordingSession, at now: Date, bundle: Bundle = .main, locale: Locale = AppFormat.locale
    ) -> String {
        let time = AppFormat.spokenDuration(seconds: Int(take.elapsed(at: now)), locale: locale)
        switch take.state {
        case .arming: return String(localized: "Getting ready to record", bundle: bundle)
        case .paused: return String(localized: "Paused, \(time)", bundle: bundle)
        case .finishing: return String(localized: "Finishing, \(time)", bundle: bundle)
        case .failed(let message): return failureStatus(message, failedWhile: take.failedWhile, bundle: bundle)
        default: return String(localized: "Recording, \(time)", bundle: bundle)
        }
    }

    static func stop(_ model: AppModel) {
        model.stopTake()
    }

    /// Acts on what the control drew: Stop ends the take; a Cancel drawn while it started leaves it alone once it records.
    static func stopOrCancel(_ model: AppModel, cancels: Bool) {
        guard !cancels || model.recording?.isArming == true else { return }
        stop(model)
    }

    /// What ends the take from outside the Stage says what it does: Cancel Recording while the take starts, as the Stage's own Cancel does.
    nonisolated static func endTitle(for take: RecordingSession?, bundle: Bundle = .main) -> String {
        take?.isArming == true
            ? String(localized: "Cancel Recording", bundle: bundle)
            : String(localized: "Stop Recording", bundle: bundle)
    }

    static func togglePause(_ model: AppModel) {
        StageControls.togglePause(model)
    }

    static func addMarker(_ model: AppModel, label: String? = nil) {
        guard model.addTakeMarker(label: label) != nil, label != nil else { return }
        model.noteTipUsed(.markerLabels)
    }

    /// What confirms a new marker: "Marker", or "Marker · Decision" for one with a label.
    nonisolated static func markerAdded(label: String?, bundle: Bundle = .main) -> String {
        guard let label else { return String(localized: "Marker", bundle: bundle) }
        return String(localized: "Marker · \(label)", bundle: bundle)
    }

    /// A line for the call's chat, so it is offered only while a call or the Mac's audio records.
    nonisolated static func offersNotice(_ take: RecordingSession?) -> Bool {
        take?.source == .systemAudio && take?.isCapturing == true
    }

    nonisolated static func participantNotice(bundle: Bundle = .main) -> String {
        String(localized: "I'm recording this call to transcribe it. Tell me if you'd rather I didn't.", bundle: bundle)
    }

    static func copyParticipantNotice(to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(participantNotice(), forType: .string)
        announce(String(localized: "Copied"), priority: .low)
    }

    static func toggleMicMute(_ model: AppModel) {
        model.toggleTakeMicMute()
    }

    /// What the mute control does from here, as the menus name it.
    nonisolated static func muteTitle(muted: Bool, bundle: Bundle = .main) -> String {
        muted ? String(localized: "Unmute Microphone", bundle: bundle) : String(localized: "Mute Microphone", bundle: bundle)
    }

    /// Where the take's microphone stands, as VoiceOver reads the mute control's value.
    nonisolated static func micState(muted: Bool, bundle: Bundle = .main) -> String {
        muted ? String(localized: "Microphone muted", bundle: bundle) : String(localized: "Microphone on", bundle: bundle)
    }

    private(set) static var askingToDiscard = false

    /// Discard… asks first, one question at a time; a take that ended or changed while it stood stays. One still arming has nothing to delete, so it ends without the question.
    @discardableResult
    static func discard(_ model: AppModel, confirm: @MainActor () async -> Bool) async -> Bool {
        guard !askingToDiscard, let take = model.recording else { return false }
        if take.isArming {
            model.cancelArmingTake()
            return true
        }
        guard canDiscard(take) else { return false }
        let takeID = take.takeID
        askingToDiscard = true
        defer { askingToDiscard = false }
        let confirmed = await confirm()
        guard confirmed else { return false }
        return await StageControls.discard(takeID, model: model)
    }

    /// The Stage comes up first, so a window opening again opens on the take.
    static func showParola(_ model: AppModel, bringForward: () -> Void) {
        model.showStage()
        bringForward()
    }

    /// The Stage's Discard question; Return keeps the take, so only a deliberate click deletes it.
    static func askToDiscard() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        return discardAlert().runModal() == .alertSecondButtonReturn
    }

    enum DiscardPresentation: Equatable {
        case sheetOnMainWindow
        case sheetOnOtherWindow
        case appModal
    }

    /// A sheet keeps the main thread free for the bridge; the app-modal alert is the last resort when no window can host one.
    static func discardPresentation(mainWindowVisible: Bool, otherWindowAvailable: Bool) -> DiscardPresentation {
        if mainWindowVisible { return .sheetOnMainWindow }
        return otherWindowAvailable ? .sheetOnOtherWindow : .appModal
    }

    /// The windows a question raised from outside any scene can hang off: the main window while it shows, else another titled window with no sheet on it.
    static func questionHosts(for model: AppModel) -> (main: NSWindow?, other: NSWindow?) {
        let main = model.mainWindow.flatMap { $0.isVisible && !$0.isMiniaturized ? $0 : nil }
        let other = NSApp.windows.first {
            $0 !== model.mainWindow && $0.isVisible && $0.styleMask.contains(.titled) && !($0 is NSPanel) && $0.attachedSheet == nil
        }
        return (main, other)
    }

    /// The Recording menu and the status item ask here; the Stage button has its own in-window alert with the same words.
    static func askToDiscard(_ model: AppModel) async -> Bool {
        let (main, other) = questionHosts(for: model)
        switch discardPresentation(mainWindowVisible: main != nil, otherWindowAvailable: other != nil) {
        case .sheetOnMainWindow:
            guard let main else { return false }
            NSApp.activate(ignoringOtherApps: true)
            return await askToDiscard(on: main)
        case .sheetOnOtherWindow:
            guard let other else { return false }
            NSApp.activate(ignoringOtherApps: true)
            return await askToDiscard(on: other)
        case .appModal:
            return askToDiscard()
        }
    }

    /// The same question as a sheet on the window it is asked from.
    static func askToDiscard(on window: NSWindow) async -> Bool {
        await discardAlert().beginSheetModal(for: window) == .alertSecondButtonReturn
    }

    private static func discardAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = String(localized: "Discard this recording?")
        alert.informativeText = String(localized: "The audio and any notes are deleted.")
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Discard")).hasDestructiveAction = true
        return alert
    }
}
