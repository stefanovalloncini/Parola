import AppKit
import Carbon.HIToolbox
import Foundation
import os
import ParolaCore
import ParolaDictation
import SwiftUI

@MainActor
@Observable
final class DictationController {
    private(set) var state: DictationCoordinator.State = .idle
    /// The meter the listening take writes; the HUD reads it when it draws.
    private(set) var levelMeter: LevelMeter?
    private(set) var partialText: String = "" {
        didSet {
            recentDictation = Self.capped(partialText)
            if oldValue.isEmpty != partialText.isEmpty { placeHUD(animate: true) }
        }
    }
    private(set) var recentDictation: String = ""
    /// What the capsule says from the press until the first words, when the take's microphone can hardly hear.
    private(set) var inputWarning: String? {
        didSet { if oldValue != inputWarning { placeHUD(animate: true) } }
    }
    /// Said once a take has heard nothing from the start; cleared by the first sound.
    private(set) var silenceWarning: String? {
        didSet { if oldValue != silenceWarning { placeHUD(animate: true) } }
    }
    var hudNote: String? { inputWarning ?? silenceWarning }
    /// The microphone the press records from, as `inputName` looks it up.
    @ObservationIgnored var takeInputUID: String?
    @ObservationIgnored var inputName: @MainActor (String?) async -> String? = { _ in nil }
    @ObservationIgnored private var silenceTask: Task<Void, Never>?
    private(set) var hudIsUp = false
    private(set) var lastOutcome: DictationOutcome?
    private(set) var lastRecordID: UUID?
    private(set) var lastCleanupFailure: DictationCleanupFailure?
    /// The text of a take that ended without typing, kept until its HUD goes so Copy can still reach it.
    private(set) var heldText: String?
    /// The model the failed take couldn't load; the HUD offers to download it again.
    private(set) var brokenModel: String?
    /// The failure card's Try Again is running the take's audio through transcription again.
    private(set) var retrying = false {
        didSet { if oldValue != retrying { placeHUD(animate: true) } }
    }
    @ObservationIgnored private var retryBeat: DictationBeat?
    private(set) var beat: DictationBeat?
    @ObservationIgnored private var beatTask: Task<Void, Never>?
    /// The instruction of the edit running now; the HUD says Editing… with it.
    private(set) var editInstruction: String? {
        didSet { if (oldValue == nil) != (editInstruction == nil) { placeHUD(animate: true) } }
    }
    /// What the HUD shows once the take ends instead of its outcome: an edit's result or why it changed nothing.
    @ObservationIgnored private var pendingBeat: DictationBeat?
    @ObservationIgnored private var nextTake = DictationPress.dictation
    /// The take listening now is a question; the HUD says so in place of Listening.
    private(set) var takeAsks = false
    /// The language the take listening now goes into, by name, when its words are to be translated.
    private(set) var takeTranslatesInto: String?
    /// The question asked by voice, whose answer the HUD shows once its take is over.
    @ObservationIgnored let question = SpokenQuestionController()
    @ObservationIgnored let translation = DictationTranslationController()
    @ObservationIgnored private var insertingAnswer = false
    /// Where the recording pill is while it is up, which an answer keeps clear of.
    @ObservationIgnored var recordingPillFrame: @MainActor () -> NSRect? = { nil }
    @ObservationIgnored private var selectionEdit: Task<Void, Never>?

    var failureIsOnClipboard: Bool {
        if case .onClipboard? = lastOutcome { true } else { false }
    }

    /// Set by a cancelled download, so its last progress hops don't bring the HUD back; the next press clears it.
    @ObservationIgnored private var modelDownloadCancelled = false

    private(set) var modelDownloadProgress: Double? {
        didSet {
            guard (oldValue == nil) != (modelDownloadProgress == nil) else { return }
            placeHUD(animate: true)
        }
    }

    /// A press waiting for a warm that is still loading the model, which can take seconds after a macOS update.
    private(set) var preparingModel = false {
        didSet { if oldValue != preparingModel { placeHUD(animate: true) } }
    }

    private static let recentDictationCharLimit = 600

    private static func capped(_ text: String) -> String {
        guard text.count > recentDictationCharLimit else { return text }
        return "…" + StreamingText.tail(of: text, maxChars: recentDictationCharLimit)
    }

    var indicatorStyle: DictationIndicatorStyle = .nearField {
        didSet {
            guard oldValue != indicatorStyle, let panel = hud else { return }
            guard indicatorStyle != .hidden || showsWhileHidden else {
                concealHUD()
                return
            }
            anchorEpoch += 1
            Task { [weak self] in
                guard let self else { return }
                await refreshAnchor()
                placeHUD(animate: true)
            }
            if panel.isVisible { startRepositionLoop() }
        }
    }

    @ObservationIgnored var speak: @MainActor (String, NSAccessibilityPriorityLevel) -> Void = { announce($0, priority: $1) }
    @ObservationIgnored var transcriptionStopGrace: Duration = .seconds(3)
    /// Silences what the microphone hands the engine while a dictation sound plays.
    @ObservationIgnored let captureMute = CaptureMute()
    private static let soundMuteCap: Duration = .milliseconds(300)

    @ObservationIgnored var anchorProvider: any FieldAnchorProviding = FocusedFieldLocator()
    @ObservationIgnored private let anchorQueue = DispatchQueue(label: "app.parola.dictation.anchor", qos: .userInitiated)
    @ObservationIgnored private var anchorProbeTask: Task<Bool, Never>?
    @ObservationIgnored private var anchorReprobe = false
    @ObservationIgnored private var hudRevealTask: Task<Void, Never>?
    private static let firstAnchorWait: Duration = .milliseconds(120)
    @ObservationIgnored private var anchorEpoch = 0
    @ObservationIgnored var hotkeyFactory: ((Int, NSEvent.ModifierFlags) -> any HotkeyMonitor)?
    /// What the press being started is, as its trigger marked it.
    @ObservationIgnored let pressLatch = DictationPressLatch()
    @ObservationIgnored var recorderFactory: ((Configuration) -> any DictationRecorder)?
    @ObservationIgnored var inserterFactory: (() -> any TextInserter)?
    @ObservationIgnored var targetReader: @Sendable ([String: [DictationWorkflow]]) async -> DictationTarget? = { workflows in
        await DictationController.readTarget(workflows: workflows)
    }
    @ObservationIgnored private var pasteGate = PasteGate()
    @ObservationIgnored var menuPresenter: any DictationMenuPresenting = PopUpDictationMenuPresenter()
    @ObservationIgnored var menuApp: @MainActor () -> DictationMenuApp? = { DictationMenuApp.frontmost() }
    /// The page in front of a browser, read only when a site's rule or Fits the app can use it.
    @ObservationIgnored var menuURL: @Sendable (String) async -> URL? = { await BrowserURLResolver.shared.currentURLIfAllowed(for: $0) }
    /// The status item's menu, which takes the keyboard while open as the overlay's does.
    @ObservationIgnored weak var otherMenus: (any DictationOpenMenuClosing)?
    @ObservationIgnored var menuCloseWait: Duration = .milliseconds(500)
    @ObservationIgnored var menuClipboard: NSPasteboard.Name = .general
    @ObservationIgnored private(set) var openMenu: NSMenu?
    @ObservationIgnored private var menuPending = false
    /// The style in force for the app in front when the take started; the HUD's pill shows it.
    private(set) var styleName: String?
    /// Kept past the menu's close: a menu item's target is weak, and the pick can be sent as tracking ends.
    @ObservationIgnored private var menuActions: DictationMenuActions?
    @ObservationIgnored private(set) var fallbackSession = TranscriptionSession()
    private(set) var currentAnchor: FieldAnchor?

    var configuration: Configuration?
    weak var appModel: AppModel?

    struct Configuration {
        var pipeline: DictationPipelineConfiguration
        var pipelineProvider: (@Sendable () async -> DictationPipelineConfiguration)? = nil
        var hotkeyKeyCode: Int
        var hotkeyModifiers: NSEvent.ModifierFlags = []
        var mouseButton = DictationMouseButton.none
        var cancelKeyCode = Int(kVK_Escape)
        var cancelKeyModifiers: NSEvent.ModifierFlags = []
        var editKeyCode = DictationEditTrigger.noKey
        var editKeyModifiers: NSEvent.ModifierFlags = []
        var questionKeyCode = DictationEditTrigger.noKey
        var questionKeyModifiers: NSEvent.ModifierFlags = []
        var translateKeyCode = DictationEditTrigger.noKey
        var translateKeyModifiers: NSEvent.ModifierFlags = []
        /// Off unless the launch owns the dictation hotkey: a test sandbox must not hear keys pressed in other apps.
        var listensForHotkey = false
        var mode: DictationMode
        var mediaSession: MediaSession? = nil
        var mediaConfigProvider: (@Sendable () async -> MediaSessionConfig)? = nil
        var willListen: (@Sendable () async -> Void)? = nil
    }

    private var coordinator: DictationCoordinator?
    /// Bumped whenever the live coordinator is replaced or dropped, so a replaced
    /// coordinator's trailing state callbacks can't overwrite the live session's state.
    @ObservationIgnored private(set) var coordinatorGeneration = 0
    private var hud: FloatingPanel?
    @ObservationIgnored private var copiedDismissTask: Task<Void, Never>?
    private var hudPositioner: DictationHUDPositioner?
    private var levelTask: Task<Void, Never>?
    private var partialTask: Task<Void, Never>?
    private var repositionTask: Task<Void, Never>?
    @ObservationIgnored private var escapeMonitors: [Any] = []
    @ObservationIgnored private(set) var monitorWork: Task<Void, Never>?

    /// The coordinator actor is reentrant, so an unordered stop can complete while a
    /// startMonitoring is still mid-install and orphan a live hotkey registration. Chaining
    /// every monitor operation behind the previous one keeps teardown and install ordered.
    private func enqueueMonitorWork(_ op: @escaping @Sendable () async -> Void) {
        let previous = monitorWork
        monitorWork = Task {
            await previous?.value
            await op()
        }
    }

    isolated deinit {
        levelTask?.cancel()
        partialTask?.cancel()
        silenceTask?.cancel()
        repositionTask?.cancel()
        stopWatchingEscape()
    }

    func afterTeardown(_ work: @escaping @Sendable () async -> Void) {
        enqueueMonitorWork(work)
    }

    func start(configuration: Configuration) {
        guard coordinator == nil else { return }
        self.configuration = configuration
        let pipeline = configuration.pipeline
        let hotkey = hotkeyFactory?(configuration.hotkeyKeyCode, configuration.hotkeyModifiers)
            ?? Self.hotkeyMonitor(for: configuration, latch: pressLatch) { [weak self] in self?.pressRefused($0) }
        let reader: @Sendable ([String: [DictationWorkflow]]) async -> DictationTarget? = { [weak self] workflows in
            guard let current = await self?.targetReader else { return nil }
            return await current(workflows)
        }
        // Own session so a stop never queues behind a file job; it outlives restarts.
        let recorder = recorderFactory?(configuration) ?? MicDictationRecorder(
            model: pipeline.modelName,
            language: pipeline.language,
            initialPrompt: pipeline.initialPrompt,
            deviceUID: pipeline.deviceUID,
            streamingEnabled: pipeline.streamingEnabled,
            workflows: pipeline.workflows,
            session: fallbackSession,
            onRunEnded: { [weak self] in
                Task { @MainActor in self?.appModel?.modelResidency.retryPendingUnloads() }
            },
            onModelBroken: { [weak self] name in
                Task { @MainActor in self?.brokenModel = name }
            },
            workflowResolver: { @Sendable workflows in
                guard let target = await reader(workflows) else { return nil }
                return DictationWorkflowMap.resolve(in: workflows, bundleID: target.bundleID, url: target.url)
            },
            downloadProgress: { [weak self] fraction in
                Task { @MainActor in self?.noteModelDownloadProgress(fraction) }
            },
            captureMute: captureMute
        )
        let override: (any TextInserter)?
        if let inserterFactory {
            override = inserterFactory()
        } else if appModel?.mode == .test {
            override = CapturingTextInserter()
        } else {
            override = nil
        }
        let gate = pasteGate
        let closeMenu: @Sendable () async -> Bool = { [weak self] in await self?.closeMenu() ?? true }
        let clipboard = menuClipboard
        let finished: @Sendable () async -> Void = { [weak self] in
            await MainActor.run { self?.playSound(.finish) }
        }
        let baseInserter = SoundingTextInserter(
            base: override ?? ClipboardPasteInserter(preDelayMs: pipeline.pasteDelayMs), inserted: finished
        )
        let provider: (@Sendable () async -> DictationPipelineConfiguration)?
        if let source = configuration.pipelineProvider {
            provider = {
                var next = await source()
                if let handover = next.handover {
                    next.handover = { target in
                        var taking = handover(target)
                        let words = taking.words
                        taking.words = { if gate.isOpen { await words($0) } }
                        return taking
                    }
                }
                if let bind = next.bind {
                    next.bind = { target in
                        var binding = bind(target)
                        binding.inserter = MenuClosingTextInserter(
                            base: GatedTextInserter(base: SoundingTextInserter(base: binding.inserter is InAppTextInserter ? binding.inserter : (override ?? binding.inserter), inserted: finished), gate: gate),
                            closeMenu: closeMenu, pasteboardName: clipboard
                        )
                        return binding
                    }
                }
                return next
            }
        } else {
            provider = nil
        }
        coordinatorGeneration += 1
        let generation = coordinatorGeneration
        let willListen = configuration.willListen
        let coord = DictationCoordinator(
            hotkey: hotkey,
            recorder: recorder,
            inserter: MenuClosingTextInserter(base: GatedTextInserter(base: baseInserter, gate: gate), closeMenu: closeMenu, pasteboardName: clipboard),
            postProcessor: pipeline.postProcessor,
            mode: configuration.mode,
            mediaSession: configuration.mediaSession,
            mediaConfigProvider: configuration.mediaConfigProvider,
            configurationProvider: provider,
            targetProvider: { [weak self] in await self?.withPage(await reader($0.workflows)) },
            willListen: { [weak self] in
                await MainActor.run { self?.modelDownloadCancelled = false }
                await willListen?()
            },
            onTakeFinished: { [weak self] report in
                await MainActor.run { self?.takeFinished(report) }
            }
        ) { [weak self] state in
            await MainActor.run { self?.handleStateChange(state, generation: generation) }
        }
        coordinator = coord
        enqueueMonitorWork { await coord.startMonitoring() }
    }

    /// Where a take ends, with the page when only Fits the app needs it. The press doesn't read it: a style can't change what the microphone starts with.
    private func withPage(_ target: DictationTarget?) async -> DictationTarget? {
        guard var target, target.url == nil, let bundleID = target.bundleID, let model = appModel,
              model.urlDictationRules(for: bundleID).isEmpty, model.dictationReadsPage(of: bundleID) else { return target }
        target.url = await menuURL(bundleID)
        return target
    }

    /// Without the hotkey the coordinator still arms, so `simulatePress()` and `simulateRelease()` keep working.
    /// Each trigger marks on `latch` what its press is: an edit with Shift held or the Edit by Voice key, a question with the Ask by Voice key, a translation with the Dictate and Translate key.
    static func hotkeyMonitor(
        for configuration: Configuration, latch: DictationPressLatch = DictationPressLatch(),
        refused: @escaping @MainActor (DictationKeyRefusal) -> Void = { _ in }
    ) -> any HotkeyMonitor {
        guard configuration.listensForHotkey else { return SilentHotkeyMonitor() }
        let code = configuration.hotkeyKeyCode, modifiers = configuration.hotkeyModifiers
        let shiftEdits = DictationEditTrigger.shiftEdits(dictationModifiers: modifiers)
        let heldShift: @Sendable () -> DictationPress = { shiftEdits && DictationEditTrigger.shiftIsDown() ? .edit : .dictation }
        var monitors: [any HotkeyMonitor] = []
        if let key = LoneModifierKey(keyCode: code, modifiers: modifiers) {
            let lone = LoneModifierMonitor(key: key, mode: configuration.mode, allowsShift: shiftEdits, refused: refused)
            monitors.append(PressMarkingHotkeyMonitor(lone, latch: latch, press: heldShift))
        } else {
            monitors.append(PressMarkingHotkeyMonitor(GlobalHotkeyMonitor(keyCode: code, modifiers: modifiers), latch: latch) { .dictation })
            if let shifted = DictationEditTrigger.shiftedCombination(keyCode: code, modifiers: modifiers) {
                monitors.append(PressMarkingHotkeyMonitor(GlobalHotkeyMonitor(keyCode: code, modifiers: shifted), latch: latch) { .edit })
            }
        }
        if DictationMouseButton.isUsable(configuration.mouseButton) {
            monitors.append(PressMarkingHotkeyMonitor(MouseButtonMonitor(button: configuration.mouseButton), latch: latch, press: heldShift))
        }
        if configuration.editKeyCode != DictationEditTrigger.noKey {
            let editKey = GlobalHotkeyMonitor(keyCode: configuration.editKeyCode, modifiers: configuration.editKeyModifiers)
            monitors.append(PressMarkingHotkeyMonitor(editKey, latch: latch) { .edit })
        }
        if configuration.questionKeyCode != DictationEditTrigger.noKey {
            let questionKey = GlobalHotkeyMonitor(keyCode: configuration.questionKeyCode, modifiers: configuration.questionKeyModifiers)
            monitors.append(PressMarkingHotkeyMonitor(questionKey, latch: latch) { .question })
        }
        if configuration.translateKeyCode != DictationEditTrigger.noKey {
            let translateKey = GlobalHotkeyMonitor(keyCode: configuration.translateKeyCode, modifiers: configuration.translateKeyModifiers)
            monitors.append(PressMarkingHotkeyMonitor(translateKey, latch: latch) { .translation })
        }
        return CombinedHotkeyMonitor(monitors)
    }

    func stop() {
        coordinatorGeneration += 1
        guard let coord = coordinator else {
            state = .idle
            appModel?.dictationState = .idle
            modelDownloadProgress = nil
            preparingModel = false
            hideHUD()
            return
        }
        coordinator = nil
        // A last utterance still lands and is inserted, but nothing waits for it: a stuck take never holds up the next install.
        enqueueMonitorWork { await coord.stopMonitoring(waitingForTakes: false) }
        stopPartialStream()
        stopWatchingEscape()
        modelDownloadProgress = nil
        preparingModel = false
        hideHUD()
        state = .idle
        appModel?.dictationState = .idle
    }

    /// A take being recorded or transcribed; quitting now would drop it.
    var hasTakeInFlight: Bool {
        switch state {
        case .listening, .transcribing: true
        case .idle, .failed: false
        }
    }

    /// A quit's stop: the take being recorded is transcribed and inserted as a release would, and this returns once every take has been reported. A question is dropped.
    func finishTakesForQuit() async {
        guard let coord = coordinator else { return }
        enqueueMonitorWork {
            await coord.dropHandedOverTakes()
            await coord.stopMonitoring(waitingForTakes: true)
        }
        await monitorWork?.value
    }

    /// Tears dictation down and DISCARDS any in-flight recording without transcribing
    /// or inserting it. Unlike `stop()` (which flushes the pending utterance) this is the
    /// teardown for a hard reset, so a leaked listening session can't bleed — coordinator,
    /// HUD, and state — into the next test.
    /// Turning dictation off drops what it would still paste, from this session or one a restart left finishing.
    func discardAndStop() {
        pasteGate.close()
        pasteGate = PasteGate()
        abort()
    }

    func abort() {
        coordinatorGeneration += 1
        guard let coord = coordinator else {
            state = .idle
            appModel?.dictationState = .idle
            modelDownloadProgress = nil
            preparingModel = false
            hideHUD()
            return
        }
        coordinator = nil
        enqueueMonitorWork { await coord.abortMonitoring() }
        stopPartialStream()
        stopWatchingEscape()
        modelDownloadProgress = nil
        preparingModel = false
        hideHUD()
        state = .idle
        appModel?.dictationState = .idle
    }

    func simulatePress() {
        guard let coord = coordinator else { return }
        Task { await coord.simulatePress() }
    }

    @discardableResult
    func simulateRelease() -> Task<Void, Never>? {
        guard let coord = coordinator else { return nil }
        return Task { await coord.simulateRelease() }
    }

    /// Drops a press whose start is still under way, before its recorder opens.
    func dropStartingTake() async {
        await coordinator?.cancelListening()
    }

    /// Stops in every mode, unlike a simulated release. A final already under way lands and is inserted, unless `giveUpAfter` runs out first.
    func requestStop(giveUpAfter grace: Duration? = nil) {
        guard let coord = coordinator else { return }
        guard case .transcribing = state, let grace else {
            Task { await coord.stopListening() }
            return
        }
        Task { _ = await coord.giveUpOnTranscription(after: grace) }
    }

    /// Ends the take being recorded without typing it. One already being transcribed is left to land as usual.
    @discardableResult
    func holdTake() -> Task<Void, Never>? {
        guard let coord = coordinator else { return nil }
        return Task { await coord.stopListeningWithoutInserting() }
    }

    /// Never a clipboard write of its own: only the HUD's Copy puts a held take there.
    func copyHeldText() {
        guard let text = heldText else { return }
        appModel?.copyDictationText(text)
        dismissFailure()
    }

    /// The HUD's Cancel: the take being processed is dropped at once and nothing is pasted; queued takes keep running.
    func cancelTranscription() {
        if selectionEdit != nil, state != .transcribing {
            cancelSelectionEdit()
            return
        }
        if modelDownloadProgress != nil {
            cancelModelDownload()
            return
        }
        if preparingModel {
            cancelPreparing()
            return
        }
        guard let coord = coordinator, case .transcribing = state else { return }
        Task { _ = await coord.abandonTranscription() }
    }

    /// Escape, as with macOS Dictation: what is being said or transcribed is dropped, and nothing is pasted.
    func cancelDictation() {
        switch state {
        case .listening:
            guard let coord = coordinator else { return }
            Task { await coord.cancelListening() }
        case .transcribing:
            cancelTranscription()
        case .failed:
            dismissFailure()
            return
        case .idle:
            if selectionEdit != nil {
                cancelSelectionEdit()
            } else if modelDownloadProgress != nil {
                cancelModelDownload()
            } else if preparingModel {
                cancelPreparing()
            } else if question.isUp {
                question.end()
            } else {
                endBeat()
            }
            return
        }
        speak(String(localized: "Dictation canceled"), .medium)
    }

    /// The first press's model download, which the coordinator still counts as a start: the press is dropped with it.
    private func cancelModelDownload() {
        modelDownloadCancelled = true
        modelDownloadProgress = nil
        stopWatchingEscape()
        hideHUD()
        if let coord = coordinator { Task { await coord.cancelListening() } }
        speak(String(localized: "Download canceled"), .medium)
    }

    /// The press is dropped and its recorder let go; the warm goes on loading for the next press.
    private func cancelPreparing() {
        preparingModel = false
        stopWatchingEscape()
        hideHUD()
        if let coord = coordinator { Task { await coord.cancelListening() } }
        speak(String(localized: "Dictation canceled"), .medium)
    }

    /// News the coordinator rests on that needs no action: shown and gone without the failure sound.
    nonisolated static func isNotice(_ message: String, bundle: Bundle = .main) -> Bool {
        message == FailureText.reason(FixedFailureText.dictationModelReady, bundle: bundle)
    }

    nonisolated static func isHeldTake(_ message: String, bundle: Bundle = .main) -> Bool {
        message == FailureText.reason(FixedFailureText.dictationHeldForLock, bundle: bundle)
    }

    /// Only while a dictation runs, and only for a launch that owns the keyboard: the cancel key, Escape unless changed, cancels it anywhere.
    private func watchEscape() {
        guard escapeMonitors.isEmpty, let configuration, configuration.listensForHotkey else { return }
        let keyCode = configuration.cancelKeyCode, modifiers = configuration.cancelKeyModifiers
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard Self.isCancelKey(event, keyCode: keyCode, modifiers: modifiers) else { return }
            MainActor.assumeIsolated { self?.cancelDictation() }
        }) {
            escapeMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard Self.isCancelKey(event, keyCode: keyCode, modifiers: modifiers) else { return event }
            let consumed = MainActor.assumeIsolated { self?.cancelByLocalEscape() ?? false }
            return consumed ? nil : event
        }) {
            escapeMonitors.append(local)
        }
    }

    /// A failed HUD is dismissed by Escape but never consumes it, so a sheet or field in Parola's own windows still gets it.
    func cancelByLocalEscape() -> Bool {
        var passesThrough = false
        switch state {
        case .failed, .idle: passesThrough = true
        default: break
        }
        cancelDictation()
        return !passesThrough
    }

    /// Caps Lock, Fn and the keypad flag ride along on some keys without being pressed as part of the cancel key.
    static func isCancelKey(_ event: NSEvent, keyCode: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        let pressed = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .function, .numericPad])
        return Int(event.keyCode) == keyCode
            && pressed == modifiers.intersection([.command, .option, .control, .shift])
            && !event.isARepeat
    }

    private func stopWatchingEscape() {
        for monitor in escapeMonitors { NSEvent.removeMonitor(monitor) }
        escapeMonitors = []
    }

    nonisolated static func announcement(
        from old: DictationCoordinator.State, to new: DictationCoordinator.State, bundle: Bundle = .main
    ) -> (text: String, priority: NSAccessibilityPriorityLevel)? {
        guard old != new else { return nil }
        switch new {
        case .listening: return (String(localized: "Listening", bundle: bundle), .high)
        case .transcribing: return (String(localized: "Transcribing", bundle: bundle), .medium)
        case .failed(let message): return (message.isEmpty ? String(localized: "Failed", bundle: bundle) : message, .high)
        case .idle: return nil
        }
    }

    /// A failure's HUD waits for this, or for the next press, so its reason can be read. On a beat it closes the beat.
    func dismissFailure() {
        guard case .failed = state else {
            endBeat()
            return
        }
        guard let coord = coordinator else {
            state = .idle
            appModel?.dictationState = .idle
            hideHUD()
            return
        }
        Task { await coord.stopListening() }
    }

    /// A copy that stays on the clipboard is safe news, so its HUD goes by itself after `copiedHold` instead of waiting to be read away.
    private func dismissCopiedLater() {
        copiedDismissTask?.cancel()
        copiedDismissTask = Task { [weak self] in
            try? await Task.sleep(for: Self.copiedHold)
            if !Task.isCancelled { self?.dismissFailure() }
        }
    }

    private static let copiedHold: Duration = .seconds(4)

    var isRunning: Bool { coordinator != nil }

    /// The coordinator rests on Core's fixed sentences for what it words itself, as a microphone that stopped mid-take; the HUD shows them in the user's language.
    nonisolated static func worded(_ state: DictationCoordinator.State, bundle: Bundle = .main) -> DictationCoordinator.State {
        guard case .failed(let message) = state else { return state }
        return .failed(FailureText.reason(message, bundle: bundle))
    }

    /// A first-ever dictation press downloads the model while the coordinator is still `.idle`
    /// and the HUD hidden; showing it here is the only feedback the user gets during that wait.
    /// `ModelStore.download` calls it once per whole percent.
    func noteModelDownloadProgress(_ fraction: Double) {
        guard isRunning, !modelDownloadCancelled else { return }
        if fraction >= 1 {
            modelDownloadProgress = nil
            return
        }
        if modelDownloadProgress == nil, let coord = coordinator {
            Task { await coord.startIsWaitingForModel() }
            question.putAway()
        }
        modelDownloadProgress = fraction
        showHUD()
        watchEscape()
    }

    func noteInputWarning(_ message: String?) {
        inputWarning = message
        if let message { speak(message, .medium) }
    }

    /// The press started while a warm is still loading its model: the HUD says so until the press is listening.
    func noteWaitingForWarm() {
        guard isRunning, case .idle = state, modelDownloadProgress == nil, !preparingModel else { return }
        dismissBeat()
        preparingModel = true
        showHUD()
        watchEscape()
        speak(DictationHUDPhase.preparingLine(), .medium)
    }

    func handleStateChange(_ state: DictationCoordinator.State, generation: Int) {
        guard generation == coordinatorGeneration else { return }
        let state = Self.worded(state)
        let previous = self.state
        if case .idle = state {} else { dismissBeat() }
        if case .listening = state {} else { stopSilenceWatch() }
        if let line = Self.announcement(from: previous, to: state) {
            let onClipboard = failureIsOnClipboard && { if case .failed = state { true } else { false } }()
            let kind = state == .listening ? spokenKind(of: nextTake) : nil
            speak(kind.map { line.text + ", " + $0 } ?? line.text, onClipboard ? .medium : line.priority)
        }
        self.state = state
        appModel?.dictationState = state
        modelDownloadProgress = nil
        preparingModel = false
        if case .transcribing = state {} else { editInstruction = nil }
        switch state {
        case .idle:
            inputWarning = nil
            stopWatchingEscape()
            retrying = false
            let outcomeBeat = retryBeat ?? pendingBeat ?? DictationBeat(lastOutcome, cleanupFailure: lastCleanupFailure, record: lastRecordID)
            if previous != .idle, let next = outcomeBeat {
                showBeat(next)
            } else if question.isUp {
                if previous == .idle { watchEscape() } else { showAnswer() }
            } else {
                hideHUD()
            }
            retryBeat = nil
            pendingBeat = nil
            lastOutcome = nil
            lastRecordID = nil
            lastCleanupFailure = nil
            heldText = nil
        case .listening:
            brokenModel = nil
            heldText = nil
            retrying = false
            if previous != .listening {
                playSound(.start)
                noteStyleInForce()
                startSilenceWatch()
            }
            watchEscape()
            showHUD()
            startLevelStream()
            startPartialStream()
        case .transcribing:
            watchEscape()
            showHUD()
            stopLevelStream()
        case .failed(let message):
            inputWarning = nil
            let onClipboard = failureIsOnClipboard || TextInsertionError.leavesTextOnClipboard(message) || Self.isNotice(message)
            if !onClipboard, !Self.isHeldTake(message) { playSound(.failure) }
            watchEscape()
            showHUD()
            stopLevelStream()
            stopPartialStream()
            if onClipboard { dismissCopiedLater() }
        }
    }

    /// A press the key monitor turned away says why on the HUD, and once in a notification while Parola is in the background.
    func pressRefused(_ refusal: DictationKeyRefusal) {
        guard isRunning, case .idle = state, let configuration else { return }
        let key = LoneModifierKey(keyCode: configuration.hotkeyKeyCode, modifiers: configuration.hotkeyModifiers)
        let message = Self.refusalMessage(refusal, key: key?.displayName ?? String(localized: "the dictation key"))
        showBeat(.refused(message))
        appModel?.dictationKeyRefused(refusal, message: message)
    }

    nonisolated static func refusalMessage(_ refusal: DictationKeyRefusal, key: String, bundle: Bundle = .main) -> String {
        switch refusal {
        case .accessibility:
            return String(
                localized: "Parola needs Accessibility to hear \(key). Turn Parola on in System Settings → Privacy & Security → Accessibility.",
                bundle: bundle
            ) + " " + FailureText.staleGrant(bundle: bundle)
        case .secureInput(let app?):
            return String(
                localized: "\(app) has secure input on, so Parola can't hear \(key). Leave its password field or turn off its secure keyboard entry, then try again.",
                bundle: bundle
            )
        case .secureInput(nil):
            return String(
                localized: "An app has secure input on, so Parola can't hear \(key). Leave the password field you're in, then try again.",
                bundle: bundle
            )
        }
    }

    /// A take whose transcription failed, with its audio kept in History, can run through transcription again.
    var canTryAgain: Bool {
        guard case .failed = state, !retrying, brokenModel == nil, let id = lastRecordID, let model = appModel, model.dictationHistoryIsOn,
              let record = model.dictationHistory.record(id: id), !record.hasText, case .notInserted = record.outcome else { return false }
        return model.dictationHistory.audioPending.contains(id) || model.dictationHistory.hasAudio(record)
    }

    /// The failure card's Try Again: the take's audio is transcribed again, and the text goes in as a take's would, unless the card went away meanwhile.
    func tryAgain() {
        guard canTryAgain, let id = lastRecordID, let model = appModel else { return }
        retrying = true
        Task { [weak self] in
            var message: String?
            let heard = await model.transcribeDictationAgain(id, failure: { message = $0 })
            guard let self, self.retrying else { return }
            guard heard else {
                self.retrying = false
                if let message { self.speak(message, .high) }
                return
            }
            let outcome = await model.insertRetriedDictation(id)
            guard self.retrying, case .failed = self.state else { return }
            switch outcome {
            case .onClipboard(let reason)?: self.retryBeat = .copied(reason)
            case let landed?: self.lastOutcome = landed
            case nil: self.lastOutcome = .empty
            }
            self.dismissFailure()
            if case .idle = self.state { self.retrying = false }
        }
    }

    func takeFinished(_ report: DictationTakeReport) {
        if let edit = report.edit, report.outcome == .inserted, !edit.original.isEmpty {
            pendingBeat = .edited(original: edit.original, note: nil)
        }
        lastOutcome = report.outcome
        lastCleanupFailure = report.cleanupFailure
        lastRecordID = appModel?.recordDictationTake(report)
        appModel?.ruleLists.watchForFix(after: report)
        if report.outcome == .notInserted(reason: FixedFailureText.dictationHeldForLock) { heldText = report.finalText }
    }

    /// A question's take ended, with why it brought no words when it didn't. Nothing of the last dictation shows with it.
    func questionTakeEnded(_ missed: DictationOutcome?) {
        lastOutcome = missed
        lastCleanupFailure = nil
        lastRecordID = nil
    }

    /// A question's card is up. The end of its take shows it, unless a restart left that take to finish on its own.
    func answerBegan() {
        if case .idle = state { showAnswer() }
    }

    private func showAnswer() {
        beatTask?.cancel()
        beatTask = nil
        beat = nil
        // A look for the caret still under way would move the card.
        anchorEpoch += 1
        watchEscape()
        showHUD()
    }

    /// The question's card went away by Escape, its × or its own time.
    func answerEnded() {
        guard case .idle = state, beat == nil else { return }
        stopWatchingEscape()
        hideHUD()
    }

    /// An answer's Insert: it goes into the app in front now as a dictation would, and the HUD says how that went unless a dictation has begun.
    @discardableResult
    func insertAnswer(_ text: String) -> Task<Void, Never>? {
        guard case .idle = state, !insertingAnswer, let model = appModel else { return nil }
        insertingAnswer = true
        return Task {
            defer { insertingAnswer = false }
            var reason: String?
            do {
                try await answerInserter(on: model).insert(text)
            } catch is CancellationError {
                return
            } catch {
                reason = FailureText.reason(error.localizedDescription)
            }
            if reason == nil { playSound(.finish) }
            guard case .idle = state else { return }
            showBeat(reason.map(DictationBeat.copied) ?? .inserted)
        }
    }

    private func answerInserter(on model: AppModel) async -> any TextInserter {
        let workflows = model.dictationWorkflows()
        let target = await targetReader(workflows)
        let inserter: any TextInserter
        if let inserterFactory {
            inserter = inserterFactory()
        } else if model.mode == .test {
            inserter = CapturingTextInserter()
        } else {
            inserter = AppModel.dictationInserter(
                for: target, workflows: workflows, pasteDelay: max(0, min(2000, model.settings.dictationPasteDelayMs)), keepsHistory: false
            )
        }
        return MenuClosingTextInserter(
            base: GatedTextInserter(base: inserter, gate: pasteGate), closeMenu: { [weak self] in await self?.closeMenu() ?? true },
            pasteboardName: menuClipboard
        )
    }

    private func showBeat(_ next: DictationBeat) {
        question.putAway()
        beat = next
        showHUD()
        watchEscape()
        switch next {
        case .nothingHeard: speak(String(localized: "Nothing heard"), .low)
        case .refused(let message): speak(message, .high)
        case .insertedUncleaned(let note, _): speak(String(localized: "Inserted") + ". " + note, .medium)
        case .copied(let message): speak(message, .medium)
        case .edited(_, let note): speak(note ?? String(localized: "Edited"), .medium)
        case .learned(let pair, _): speak(Self.learnedLine(pair), .medium)
        case .inserted: break
        }
        beatTask?.cancel()
        beatTask = Task { [weak self] in
            try? await Task.sleep(for: next.hold)
            if !Task.isCancelled { self?.endBeat() }
        }
    }

    /// What was up gives way to what comes next: a beat, or an answer, which goes on in Ask Library.
    private func dismissBeat() {
        beatTask?.cancel()
        beatTask = nil
        beat = nil
        question.putAway()
    }

    private func endBeat() {
        guard beat != nil else { return }
        dismissBeat()
        guard case .idle = state else { return }
        stopWatchingEscape()
        hideHUD()
    }

    /// What VoiceOver adds to Listening for a take that isn't a plain dictation or an edit.
    private func spokenKind(of press: DictationPress) -> String? {
        switch press {
        case .question: String(localized: "Question")
        case .translation: translationTarget.map { String(localized: "Translates into \($0)") }
        case .dictation, .edit: nil
        }
    }

    private var translationTarget: String? {
        appModel.map { SupportedLanguages.displayName(for: $0.settings.dictationTranslateTarget) }
    }

    /// What the press being started is; the pill of an edit, a question and a translation says so.
    func notePress(_ press: DictationPress) {
        nextTake = press
    }

    /// Only while a take is being processed: a dropped take's late call never reaches the next one.
    func noteEditing(_ instruction: String) {
        guard case .transcribing = state else { return }
        editInstruction = instruction
        speak(String(localized: "Editing…"), .medium)
    }

    /// The edit changed nothing; its take ends on this message rather than Nothing heard.
    func noteEditRefused(_ message: String) {
        guard case .transcribing = state else { return }
        pendingBeat = .refused(message)
    }

    /// A word the user fixed by hand joined the word list; the HUD says so with Undo. Only while idle, so a take's own HUD is never covered.
    func noteLearned(_ pair: LearnedPair, entry: FindReplaceRule.ID) {
        guard canShowLearned else { return }
        showBeat(.learned(pair, entry: entry))
    }

    var canShowLearned: Bool {
        guard isRunning, case .idle = state else { return false }
        return editInstruction == nil && !question.isUp
    }

    func undoLearned() {
        guard case .learned(_, let entry)? = beat else { return }
        appModel?.ruleLists.undoLearnedWord(entry)
        endBeat()
    }

    nonisolated static func learnedLine(_ pair: LearnedPair, bundle: Bundle = .main) -> String {
        String(localized: "Learned: \(pair.heard) → \(pair.written)", bundle: bundle)
    }

    /// The edit's way back, as the done state offers it: the text it replaced goes on the clipboard.
    func copyEditOriginal() {
        guard case .edited(let original, _)? = beat else { return }
        appModel?.copyDictationText(original)
        endBeat()
    }

    /// Runs an edit outside any take, as a saved prompt picked in the dictation menu does: Editing… while it runs, then its outcome. The cancel key stops it.
    func runSelectionEdit(named name: String, work: @escaping @MainActor () async -> SelectionEditResult) {
        guard selectionEdit == nil, case .idle = state, !menuPending else { return }
        dismissBeat()
        editInstruction = name
        showHUD()
        watchEscape()
        speak(String(localized: "Editing…"), .medium)
        selectionEdit = Task { [weak self] in
            _ = await self?.closeMenu()
            let result = await work()
            guard let self, !Task.isCancelled else { return }
            selectionEdit = nil
            editInstruction = nil
            switch result {
            case .edited(let original, let note): showBeat(.edited(original: original, note: note))
            case .refused(let message): showBeat(.refused(message))
            case .copied(let message): showBeat(.copied(message))
            case .cancelled:
                stopWatchingEscape()
                hideHUD()
            }
        }
    }

    private func cancelSelectionEdit() {
        selectionEdit?.cancel()
        selectionEdit = nil
        editInstruction = nil
        stopWatchingEscape()
        hideHUD()
    }

    /// Every sound arms the mute, since one take's finish can play while the next take is already capturing.
    func playSound(_ sound: DictationSound) {
        guard let model = appModel, model.settings.dictationSounds, let play = model.dictationSoundPlayer else { return }
        let started = ContinuousClock.now
        let length = play(sound)
        captureMute.mute(for: min(.seconds(length), Self.soundMuteCap), from: started)
    }

    private func startLevelStream() {
        guard let coord = coordinator else { return }
        levelTask?.cancel()
        levelTask = Task { @MainActor [weak self] in
            let meter = await coord.levelMeter()
            guard let self, !Task.isCancelled else { return }
            levelMeter = meter
        }
    }

    private func stopLevelStream() {
        levelTask?.cancel()
        levelTask = nil
        if levelMeter != nil { levelMeter = nil }
    }

    private func startSilenceWatch() {
        silenceTask?.cancel()
        silenceWarning = nil
        let uid = takeInputUID
        silenceTask = Task { @MainActor [weak self] in
            var watch = DictationSilenceWatch(start: .now)
            while !Task.isCancelled {
                try? await Task.sleep(for: DictationSilenceWatch.tick)
                guard let self, !Task.isCancelled, case .listening = state else { return }
                let warns = watch.warns(lastSound: levelMeter?.lastSound, now: .now)
                if warns, silenceWarning == nil {
                    let message = microphoneIsRefused
                        ? String(localized: "Microphone access is off") : Self.silenceMessage(microphone: await inputName(uid))
                    guard !Task.isCancelled, case .listening = state else { return }
                    silenceWarning = message
                    speak(message, .medium)
                } else if !warns {
                    silenceWarning = nil
                }
                if watch.heard { return }
            }
        }
    }

    /// Read afresh, since the answer to macOS's question may have come with this very press. A test host's own permission says nothing.
    private var microphoneIsRefused: Bool {
        guard let appModel, appModel.activeSideEffects.contains(.dictationHotkey) else { return false }
        appModel.dictationPermissions.refresh()
        return appModel.dictationPermissions.microphoneRefused
    }

    private func stopSilenceWatch() {
        silenceTask?.cancel()
        silenceTask = nil
        if silenceWarning != nil { silenceWarning = nil }
    }

    nonisolated static func silenceMessage(microphone: String?, bundle: Bundle = .main) -> String {
        guard let microphone, !microphone.isEmpty else {
            return String(localized: "No sound from the microphone.", bundle: bundle)
        }
        return String(localized: "No sound from \(microphone).", bundle: bundle)
    }

    private func startPartialStream() {
        guard let coord = coordinator else { return }
        partialTask?.cancel()
        partialText = ""
        recentDictation = ""
        partialTask = Task { @MainActor [weak self] in
            let stream = await coord.partials()
            for await text in stream {
                guard let self else { return }
                if self.partialText != text {
                    self.partialText = text
                }
            }
        }
    }

    private func stopPartialStream() {
        partialTask?.cancel()
        partialTask = nil
        partialText = ""
        recentDictation = ""
    }

    /// Opens the dictation menu where the pointer is. The HUD's panel never becomes key, so the app being dictated into keeps its focus and a take in flight goes on.
    func showMenu(at screenPoint: NSPoint = NSEvent.mouseLocation) {
        guard openMenu == nil, !menuPending, let model = appModel else { return }
        guard let app = menuApp(), model.dictationReadsPage(of: app.bundleID) else {
            presentMenu(for: menuApp(), at: screenPoint)
            return
        }
        menuPending = true
        let readURL = menuURL
        Task { [weak self] in
            let url = await readURL(app.bundleID)
            var known = app
            known.url = url
            // Popped up from a run loop callout, not a main-queue job, so main-actor work keeps running while the menu tracks.
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    self?.menuPending = false
                    self?.presentMenu(for: known, at: screenPoint)
                }
            }
        }
    }

    private func presentMenu(for app: DictationMenuApp?, at screenPoint: NSPoint) {
        guard openMenu == nil, let model = appModel else { return }
        let actions = DictationMenuActions(model: model, app: app)
        let menu = DictationMenu.menu(model.dictationMenuContent(for: app), target: actions)
        menuActions = actions
        openMenu = menu
        menuPresenter.present(menu, at: screenPoint) { [weak self] in
            if self?.openMenu === menu { self?.openMenu = nil }
        }
    }

    private var menusAreOpen: Bool { openMenu != nil || otherMenus?.hasOpenMenu == true }

    /// A tracking menu takes the keyboard, so every open menu closes before a take's text goes in. False when one is still open after `menuCloseWait`.
    func closeMenu() async -> Bool {
        guard menusAreOpen else { return true }
        if let openMenu { menuPresenter.dismiss(openMenu) }
        if otherMenus?.hasOpenMenu == true { otherMenus?.cancelOpenMenu() }
        let deadline = ContinuousClock.now + menuCloseWait
        while menusAreOpen, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        return !menusAreOpen
    }

    /// Read when a take starts listening, so a pick in the menu shows on the pill from the next take, and the style's model loads while the person speaks.
    private func noteStyleInForce() {
        let press = nextTake
        nextTake = .dictation
        takeAsks = press == .question
        takeTranslatesInto = press == .translation ? translationTarget : nil
        if press == .translation, let model = appModel, model.activeSideEffects.contains(.dictationHotkey) {
            translation.warmUp(into: model.settings.dictationTranslateTarget, spokenIn: model.dictationBaseLanguage())
        }
        // A question that fails must not offer the last dictation's Try Again, which would type it.
        if takeAsks { questionTakeEnded(nil) }
        guard let model = appModel else { return }
        switch press {
        case .edit:
            styleName = String(localized: "Edit by Voice")
            DictationCleanupWarmUp.start(on: model)
            return
        case .question:
            DictationCleanupWarmUp.start(for: .libraryQuestions, on: model)
            return
        case .dictation, .translation:
            break
        }
        let app = menuApp()
        let styleID = model.dictationStyleID(for: app)
        styleName = model.dictationStyleName(id: styleID)
        if model.dictationStyleChoice(for: app) == DictationModePreset.fitsAppID { model.refreshAIAvailability() }
        guard let app, model.dictationReadsPage(of: app.bundleID) else {
            DictationCleanupWarmUp.start(styleID: styleID, appName: app?.name, on: model)
            return
        }
        let readURL = menuURL
        Task { [weak self] in
            let url = await readURL(app.bundleID)
            guard let self, case .listening = self.state, let model = self.appModel else { return }
            var known = app
            known.url = url
            let styleID = model.dictationStyleID(for: known)
            if url != nil { self.styleName = model.dictationStyleName(id: styleID) }
            DictationCleanupWarmUp.start(styleID: styleID, appName: app.name, on: model)
        }
    }

    #if DEBUG
    var hudWindow: NSWindow? { hud }
    #endif

    private var showsAnswer: Bool { question.isUp && state == .idle }

    /// What Hidden still shows: a failure, a take that heard nothing or went in without its clean-up, a refused press, a model download, an answer.
    private var showsWhileHidden: Bool {
        if modelDownloadProgress != nil || showsAnswer { return true }
        if case .failed = state { return true }
        switch beat {
        case .refused?, .nothingHeard?, .insertedUncleaned?, .copied?, .learned?: return true
        case .inserted?, .edited?, nil: return false
        }
    }

    private func showHUD() {
        guard indicatorStyle != .hidden || showsWhileHidden else {
            concealHUD()
            return
        }
        hudIsUp = true
        guard let model = appModel else { return }
        if hud == nil {
            hudPositioner = DictationHUDPositioner(defaults: model.defaults)
            let panel = FloatingPanel(kind: .hud, contentRect: NSRect(x: 0, y: 0, width: 200, height: 44))
            panel.onSecondaryClick = { [weak self] in self?.showMenu(at: $0) }
            panel.host(
                DictationView(
                    model: model,
                    controller: self,
                    onStop: { model.stopDictationFromIntent() },
                    onCancel: { self.cancelTranscription() },
                    onDismiss: { self.dismissFailure() },
                    onShowMenu: { [weak self] in self?.showMenu() }
                )
            )
            hud = panel
        }
        guard let panel = hud else { return }
        let awaitsFirstAnchor = indicatorStyle.drawn == .nearField && currentAnchor == nil && !panel.isVisible
        placeHUD(animate: panel.isVisible)
        if !awaitsFirstAnchor { panel.show() }
        startRepositionLoop()
        hudRevealTask?.cancel()
        hudRevealTask = Task { [weak self] in
            guard let self else { return }
            if awaitsFirstAnchor {
                let timer = Task { [weak self] in
                    try? await Task.sleep(for: Self.firstAnchorWait)
                    if !Task.isCancelled { self?.revealHUD() }
                }
                defer { timer.cancel() }
                if await refreshAnchor() { placeHUD() }
                revealHUD()
            } else if !showsAnswer, await refreshAnchor() {
                placeHUD(animate: true)
            }
        }
    }

    @discardableResult
    func refreshAnchor() async -> Bool {
        guard indicatorStyle.drawn == .nearField else { return setAnchor(nil) }
        if let running = anchorProbeTask {
            anchorReprobe = true
            return await running.value
        }
        let task = Task { @MainActor [weak self] () -> Bool in
            var changed = false
            repeat {
                guard let self else { return changed }
                self.anchorReprobe = false
                let epoch = self.anchorEpoch
                let geometry = ScreenGeometry.current()
                let provider = self.anchorProvider
                let queue = self.anchorQueue
                let anchor = await withCheckedContinuation { continuation in
                    queue.async { continuation.resume(returning: provider.currentAnchor(on: geometry)) }
                }
                if epoch == self.anchorEpoch, self.indicatorStyle.drawn == .nearField {
                    changed = self.setAnchor(anchor) || changed
                }
            } while self?.anchorReprobe == true
            self?.anchorProbeTask = nil
            return changed
        }
        anchorProbeTask = task
        return await task.value
    }

    private func setAnchor(_ anchor: FieldAnchor?) -> Bool {
        guard anchor != currentAnchor else { return false }
        currentAnchor = anchor
        return true
    }

    private func startRepositionLoop() {
        repositionTask?.cancel()
        repositionTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                guard let self else { return }
                guard let panel = self.hud, panel.isVisible else { continue }
                if self.showsAnswer {
                    // It holds still to be read, wherever the caret goes, and only makes way for the recording pill.
                    self.placeHUD(animate: true)
                    continue
                }
                let anchorMoved = await self.refreshAnchor()
                guard anchorMoved || self.hudPositioner?.follows(FrontWindowScreen.current()?.frame ?? .zero) == false else { continue }
                self.placeHUD(animate: true)
            }
        }
    }

    @ObservationIgnored private var outcomeHeight: CGFloat = 0

    /// The panel follows an outcome that needs more room than the card has.
    func outcomeLaidOut(height: CGFloat) {
        guard height != outcomeHeight else { return }
        outcomeHeight = height
        guard height > 0 else { return }
        // Not from inside the layout that measured it.
        Task { [weak self] in self?.placeHUD(animate: true) }
    }

    private func placeHUD(animate: Bool = false) {
        guard let panel = hud else { return }
        hudPositioner?.place(panel, hudContext(), animate: animate)
    }

    private func hudContext() -> DictationHUDPlacement.Context {
        let listeningCompact: Bool
        if case .listening = state { listeningCompact = true } else { listeningCompact = modelDownloadProgress != nil || preparingModel }
        let failedMessageVisible: Bool
        switch (state, beat) {
        case (.failed, _): failedMessageVisible = !retrying
        case (_, .refused?), (_, .insertedUncleaned?), (_, .copied?), (_, .edited?), (_, .learned?): failedMessageVisible = true
        case (.idle, nil): failedMessageVisible = question.isUp
        default: failedMessageVisible = false
        }
        let screen = FrontWindowScreen.current()
        let frame = screen?.frame ?? .zero
        return DictationHUDPlacement.Context(
            style: indicatorStyle.drawn,
            hasPartial: !(editInstruction ?? partialText).isEmpty || (hudNote != nil && state == .listening),
            failedMessageVisible: failedMessageVisible,
            listeningCompact: listeningCompact,
            anchor: currentAnchor,
            screenFrame: frame,
            screenVisibleFrame: screen?.visibleFrame ?? .zero,
            downloading: modelDownloadProgress != nil || preparingModel,
            nothingHeard: beat == .nothingHeard,
            notch: screen.flatMap {
                DictationHUDPlacement.notch(
                    safeAreaTop: $0.safeAreaInsets.top,
                    screenFrame: frame,
                    leftArea: $0.auxiliaryTopLeftArea,
                    rightArea: $0.auxiliaryTopRightArea
                )
            },
            outcomeHeight: outcomeHeight,
            answers: showsAnswer,
            recordingPill: showsAnswer ? recordingPillFrame() : nil
        )
    }

    private func revealHUD() {
        hud?.show()
    }

    /// Takes the panel down and leaves the take's state alone, so a beat still ends on its own time.
    private func concealHUD() {
        hudIsUp = false
        hudRevealTask?.cancel()
        hudRevealTask = nil
        repositionTask?.cancel()
        repositionTask = nil
        hud?.hide()
    }

    private func hideHUD() {
        question.pillWentDown()
        hudIsUp = false
        beatTask?.cancel()
        beatTask = nil
        beat = nil
        hudRevealTask?.cancel()
        hudRevealTask = nil
        copiedDismissTask?.cancel()
        copiedDismissTask = nil
        anchorEpoch += 1
        stopLevelStream()
        repositionTask?.cancel()
        repositionTask = nil
        currentAnchor = nil
        hud?.hide()
    }

    static func readTarget(
        workflows: [String: [DictationWorkflow]],
        frontmostApp: @MainActor () -> (processID: Int32, bundleID: String?, name: String?)? = {
            NSWorkspace.shared.frontmostApplication.map { ($0.processIdentifier, $0.bundleIdentifier, $0.localizedName) }
        },
        browserURL: (String) async -> URL? = { await BrowserURLResolver.shared.currentURLIfAllowed(for: $0) },
        isSecure: () async -> Bool = { await FocusedFieldLocator.focusedFieldIsSecure() }
    ) async -> DictationTarget? {
        guard let app = frontmostApp() else { return nil }
        var url: URL?
        if let bundleID = app.bundleID, DictationWorkflowMap.hasURLRules(in: workflows, for: bundleID) {
            url = await browserURL(bundleID)
        }
        return DictationTarget(
            processID: app.processID, bundleID: app.bundleID, appName: app.name, url: url, isSecure: await isSecure()
        )
    }
}

/// Open while dictation stays on. A final that lands after it closes would paste into whatever app is in front by then.
private final class PasteGate: Sendable {
    private let open = OSAllocatedUnfairLock(initialState: true)

    var isOpen: Bool { open.withLock { $0 } }

    func close() { open.withLock { $0 = false } }
}

/// Reports an insertion once the text is in, so the finish sound never plays for text that didn't land.
private struct SoundingTextInserter: TextInserter {
    let base: any TextInserter
    let inserted: @Sendable () async -> Void

    func insert(_ text: String) async throws {
        try await base.insert(text)
        await inserted()
    }

    func textAsInserted(_ text: String) -> String { base.textAsInserted(text) }
}

private struct MenuClosingTextInserter: TextInserter {
    let base: any TextInserter
    let closeMenu: @Sendable () async -> Bool
    let pasteboardName: NSPasteboard.Name

    /// A menu that won't close would take the paste or the typed keys, so the text stays on the clipboard instead.
    func insert(_ text: String) async throws {
        guard await closeMenu() else {
            let name = pasteboardName, text = textAsInserted(text)
            await MainActor.run {
                let pasteboard = NSPasteboard(name: name)
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            }
            throw TextInsertionError.menuOpen
        }
        try await base.insert(text)
    }

    func textAsInserted(_ text: String) -> String { base.textAsInserted(text) }
}

private struct GatedTextInserter: TextInserter {
    let base: any TextInserter
    let gate: PasteGate

    func insert(_ text: String) async throws {
        guard gate.isOpen else { throw CancellationError() }
        try await base.insert(text)
    }

    func textAsInserted(_ text: String) -> String { base.textAsInserted(text) }
}

/// What the HUD shows for a moment once a take has landed and nothing else is going on.
enum DictationBeat: Equatable {
    case inserted
    /// The text went in as spoken because its clean-up failed: the note says why, and the record it was kept as.
    case insertedUncleaned(note: String, record: UUID?)
    case nothingHeard
    /// A press the key monitor turned away, with the reason.
    case refused(String)
    /// A take run again from its failure card whose text could only go on the clipboard, with why.
    case copied(String)
    /// An edit replaced the selection; the HUD offers the text it replaced, and says what to look at when something is in doubt.
    case edited(original: String, note: String?)
    /// A word fixed by hand after a take joined the word list as `entry`; the HUD offers Undo.
    case learned(LearnedPair, entry: UUID)

    init?(_ outcome: DictationOutcome?, cleanupFailure: DictationCleanupFailure? = nil, record: UUID? = nil) {
        switch outcome {
        case .inserted?:
            if let cleanupFailure {
                self = .insertedUncleaned(note: cleanupFailure.note(), record: record)
            } else {
                self = .inserted
            }
        case .empty?: self = .nothingHeard
        default: return nil
        }
    }

    var hold: Duration {
        switch self {
        case .inserted: .milliseconds(500)
        case .insertedUncleaned: .seconds(4)
        case .nothingHeard: .milliseconds(1_200)
        case .refused: .seconds(6)
        case .copied: .seconds(4)
        case .edited(_, let note): .seconds(note == nil ? 5 : 8)
        case .learned: .seconds(6)
        }
    }
}
