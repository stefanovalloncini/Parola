import AppKit
import Foundation
import ParolaCore
import SwiftUI

@MainActor
@Observable
final class LiveCaptionsController {
    @ObservationIgnored private static let timestampFormatter = ISO8601DateFormatter()
    private static let frameName = "LiveCaptions"

    var state: LiveCaptionsState = LiveCaptionsState() {
        didSet {
            if isActive != state.isActive {
                isActive = state.isActive
                model?.liveCaptionsActiveChanged(isActive)
            }
            let history = !(state.history.isEmpty && state.partial.isEmpty)
            if hasHistory != history { hasHistory = history }
        }
    }
    /// Mirrors of `state` the Captions menu reads, so a streaming partial doesn't rebuild the command tree.
    private(set) var isActive: Bool = false
    private(set) var hasHistory: Bool = false
    private(set) var isPanelShown = false
    /// What the captions are translated into. Whisper's own translate restarts the session; any other language is applied to the lines as they confirm.
    private(set) var translateTarget: CaptionTranslateTarget = .off
    /// One quiet line for the panel when a line couldn't be translated; the next one that is clears it.
    private(set) var translationNote: String?
    /// One quiet line for a few seconds when the microphone came back on another input or after a stall.
    private(set) var inputNote: String?
    @ObservationIgnored private var inputNoteExpiry: Task<Void, Never>?
    /// What the panel's chip names: the session's source, or the one picked since while captions are off.
    private(set) var source: CaptionSource = .microphone(deviceUID: nil)
    /// The privacy pane a failed session needs opened, when its reason is a missing permission.
    private(set) var failurePermission: RecordingSession.Permission?
    /// What the panel's permission pill does; the app routes Screen Recording to the same request as its Allow… button.
    @ObservationIgnored var openPermission: @MainActor (RecordingSession.Permission) -> Void = { $0.openSettings() }
    @ObservationIgnored var appName: (String) -> String = { CaptionAppList.installedName(forBundleID: $0) ?? $0 }

    private(set) var panel: FloatingPanel?
    /// What the panel's Listen To and Translate menus read and set; the app wires it, so a test controller has none and the panel omits them.
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var panelCloseObserver: (any NSObjectProtocol)?
    /// Off in tests, which drive a session without putting a floating panel on screen.
    private let showsPanel: Bool
    private var presenterWindow: NSWindow?
    private var session: (any StreamingTranscriber)?
    private var consumer: Task<Void, Never>?
    private(set) var lastOptions: TranscriptionOptions?
    /// What Retry starts with: the app's current model and language, so a fix made since the failure takes effect.
    @ObservationIgnored var optionsProvider: (@MainActor () -> TranscriptionOptions)?
    @ObservationIgnored var postProcessorProvider: (@MainActor () -> TranscriptPostProcessor)?
    @ObservationIgnored private var tidier = LiveLineTidier(language: nil)
    @ObservationIgnored var unavailableReason: (@MainActor () -> String?)?
    /// The translator for a source and target language, or nil when this Mac can't run that pair.
    @ObservationIgnored var translatorProvider: (@Sendable (_ source: String, _ target: String) async -> (any TranscriptTranslating)?)?
    @ObservationIgnored private var lineTranslator: CaptionLineTranslator?
    /// The language the confirmed lines are in when the session was started on Auto-detect, which reports none of its own.
    private(set) var detectedLanguage: String?
    @ObservationIgnored var languageDetected: (@MainActor () -> Void)?
    private static let detectionMinimumLength = 40

    init(showsPanel: Bool = true) {
        self.showsPanel = showsPanel
    }

    isolated deinit {
        consumer?.cancel()
        if let panelCloseObserver { NotificationCenter.default.removeObserver(panelCloseObserver) }
    }

    var isPresenterOpen: Bool { presenterWindow != nil }

    func toggle(options: TranscriptionOptions, source: CaptionSource = .microphone(deviceUID: nil)) async {
        if state.isActive {
            await stop()
        } else {
            detectedLanguage = nil
            await start(options: optionsWithTranslate(options), source: source)
        }
    }

    /// A running session restarts on the new source and keeps its lines; a stopped or failed one just remembers it, so Retry uses it.
    func setSource(_ newSource: CaptionSource) async {
        guard newSource != source else { return }
        source = newSource
        guard state.isActive else { return }
        await restart {}
    }

    /// A running session restarts in the new spoken language and keeps its lines; a stopped one starts in it next time. Nil is Auto-detect.
    func setLanguage(_ language: String?) async {
        guard var options = lastOptions, options.language != language else { return }
        options.language = language
        lastOptions = options
        detectedLanguage = nil
        guard state.isActive else { return }
        await restart {}
    }

    func setTarget(_ target: CaptionTranslateTarget) async {
        guard translateTarget != target else { return }
        let restartsSession = translateTarget.isWhisperTranslate != target.isWhisperTranslate
        translateTarget = target
        translationNote = nil
        guard state.isActive else { return }
        if restartsSession {
            await restart {}
        } else {
            await settleTranslation()
            beginTranslating(options: lastOptions)
        }
    }

    /// After a short sleep: the captions start again on their last options and source, with the lines they had.
    func resumeAfterSleep() async {
        guard !state.isActive, let options = lastOptions else { return }
        let earlier = state
        await start(options: options, source: source)
        state.continuing(after: earlier)
    }

    private func restart(changing change: () -> Void) async {
        await stop()
        // After the stop: it drains the lines still in flight into `state`, and start() resets it.
        let earlier = state
        change()
        guard !state.isActive, let current = lastOptions else { return }
        await start(options: optionsWithTranslate(current), source: source)
        // start() resets state; keep what was already captioned before the restart.
        state.continuing(after: earlier)
    }

    private func optionsWithTranslate(_ options: TranscriptionOptions) -> TranscriptionOptions {
        var copy = options
        copy.task = translateTarget.isWhisperTranslate ? .translate : .transcribe
        return copy
    }

    func start(options: TranscriptionOptions, source: CaptionSource = .microphone(deviceUID: nil)) async {
        guard !state.isActive else { return }
        lastOptions = options
        self.source = source
        if SpokenLanguage.realCode(options.language) != nil { detectedLanguage = nil }
        failurePermission = nil
        state.reset()
        translationNote = nil
        tidier = LiveLineTidier(language: options.language, postProcessor: postProcessorProvider?() ?? .orthographyOnly)
        state.isActive = true
        state.isLoading = true
        beginTranslating(options: options)

        let s = StreamingTranscriberFactory.make(
            source: source, purpose: .captions, model: options.model,
            wholeMacTap: model.map { WholeMacTap.isEnabled(in: $0.defaults) } ?? false
        )
        session = s
        showWindow()

        consumer = Task { [weak self] in
            await s.whenInputChanges { [weak self] change in
                Task { @MainActor [weak self] in self?.showInputNote(change) }
            }
            do {
                let events = try await s.start(options: options, speakerLabeler: nil, downloadProgress: { fraction in
                    Task { @MainActor in
                        if self?.state.isLoading == true { self?.state.downloadFraction = fraction }
                    }
                })
                self?.state.downloadFraction = nil
                self?.state.isLoading = false
                for await event in events {
                    self?.handle(event)
                    if case .failed = event { break }
                }
            } catch is CancellationError {
                return
            } catch let failed as StreamingCaptureFailed {
                self?.handle(.failed(failed.text))
            } catch {
                self?.handleError(FailureText.message(for: error))
            }
        }
    }

    func stop() async {
        guard state.isActive else { return }
        state.isActive = false
        state.isLoading = false
        let stopping = session
        let draining = consumer
        session = nil
        consumer = nil
        await stopping?.stop()
        draining?.cancel()
        await draining?.value
        inputNoteExpiry?.cancel()
        inputNote = nil
        // A Start that landed during the awaits owns the panel and the translator now.
        guard !state.isActive else { return }
        await settleTranslation()
        guard !state.isActive else { return }
        state.partial = ""
        hideWindow()
    }

    private func handle(_ event: StreamingEvent) {
        switch event {
        case .partial(let text) where tidier.dropsWholeLine(text):
            state.apply(.partial(text: ""))
        case .confirmed(let segment):
            let before = state.history.count
            state.confirm(segment, printing: tidier.tidy(segment))
            if state.history.count > before, let line = state.history.last {
                lineTranslator?.enqueue(index: state.history.count - 1, text: line)
            }
            detectLanguageIfNeeded()
        default:
            state.apply(event)
        }
        if case .failed(let text) = event {
            failurePermission = CaptionFailure.permission(for: text)
            state.error = CaptionFailure.message(for: text, appName: appName)
            if CaptionFailure.isCaptureEnd(text) { state.partial = "" }
            session = nil
            consumer?.cancel()
            consumer = nil
        }
    }

    private func detectLanguageIfNeeded() {
        guard detectedLanguage == nil, SpokenLanguage.realCode(lastOptions?.language) == nil else { return }
        let text = state.history.joined(separator: " ")
        guard text.count >= Self.detectionMinimumLength, let code = TextLanguageGuess.dominantLanguage(of: text) else { return }
        detectedLanguage = code
        if translateTarget.appleLanguage != nil { beginTranslating(options: lastOptions) }
        languageDetected?()
    }

    /// Lines are translated once each, in order, as they confirm; a session already running keeps the lines it has.
    private func beginTranslating(options: TranscriptionOptions?) {
        lineTranslator?.cancel()
        lineTranslator = nil
        guard let code = translateTarget.appleLanguage, let provider = translatorProvider,
              let source = SpokenLanguage.realCode(options?.language)?.lowercased() ?? detectedLanguage else { return }
        lineTranslator = CaptionLineTranslator(
            source: source,
            target: code,
            makeTranslator: { await provider(source, code) },
            report: { [weak self] outcome in self?.landTranslation(outcome, target: code) }
        )
    }

    private func landTranslation(_ outcome: CaptionLineTranslator.Outcome, target: String) {
        switch outcome {
        case .translated(let line, let text):
            state.applyTranslation(text, toLine: line.index)
            translationNote = nil
        case .failed:
            translationNote = String(localized: "Couldn't translate a line.")
        case .unavailable:
            translationNote = String(localized: "\(SupportedLanguages.displayName(for: target)) isn't installed on this Mac.")
        }
    }

    /// Gives the lines still being translated a moment to land, so a stop doesn't drop the last ones.
    private func settleTranslation() async {
        guard let translator = lineTranslator else { return }
        lineTranslator = nil
        let finished: Void? = await AsyncTimeout.run(.seconds(2)) { await translator.finish() }
        if finished == nil { translator.cancel() }
    }

    private func showInputNote(_ change: MicInputChange) {
        guard state.isActive else { return }
        inputNote = AppModel.micInputMessage(for: change)
        inputNoteExpiry?.cancel()
        inputNoteExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.inputNote = nil
        }
    }

    private func handleError(_ message: String) {
        state.error = message
        state.isActive = false
        state.isLoading = false
        session = nil
    }

    /// A failed session stays on its panel with the reason; Retry starts it again with the current settings.
    func tryAgain() async {
        guard !state.isActive else { return }
        if let reason = unavailableReason?() {
            failurePermission = nil
            state.error = reason
            return
        }
        guard let options = optionsProvider?() ?? lastOptions else { return }
        var earlier = state
        earlier.keepPartialAsLine()
        await start(options: optionsWithTranslate(options), source: source)
        state.continuing(after: earlier)
    }

    func closeFailure() {
        guard !state.isActive else { return }
        hideWindow()
    }

    private func showWindow() {
        isPanelShown = true
        let panel = panel ?? makePanel()
        guard showsPanel else { return }
        panel.show()
    }

    func makePanel() -> FloatingPanel {
        let made = LiveCaptionsWindow.make { [weak self] in
            if let self {
                LiveCaptionsView(controller: self)
            } else {
                EmptyView()
            }
        }
        panelCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: made, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isPanelShown = false
                Task { await self.stop() }
            }
        }
        if showsPanel {
            if !WindowFrameMemory.restoreAndKeep(made, as: Self.frameName) { made.center() }
        }
        panel = made
        return made
    }

    private func hideWindow() {
        isPanelShown = false
        panel?.hide()
    }

    func togglePresenter() {
        if presenterWindow != nil {
            closePresenter()
        } else {
            openPresenter()
        }
    }

    func saveCaptionsHistory(using picker: any FilePicker) async {
        guard hasHistory else { return }
        let stamp = Self.timestampFormatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        guard let url = await picker.chooseSaveDestination(suggestedName: "captions-\(stamp).txt", allowedTypes: [.plainText]) else { return }
        var outgoing: (text: String, count: PersonalDataCount?) = (state.historyText, nil)
        if let model { outgoing = await PersonalDataHider(model).outgoing(text: outgoing.text) }
        do {
            try Data(outgoing.text.utf8).write(to: url, options: .atomic)
            if let model { PersonalDataHider.note(outgoing.count, on: model) }
        } catch {
            ParolaLog.error(.export, "saving captions failed", [.error: .error(error)])
            model?.exportNotice = .failed(error)
        }
    }

    private func openPresenter() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.level = .mainMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.backgroundColor = .black
        window.isOpaque = true
        window.hasShadow = false
        window.contentView = NSHostingView(rootView: PresenterCaptionsView(controller: self) { [weak self] in
            self?.closePresenter()
        })
        presenterWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    private func closePresenter() {
        presenterWindow?.orderOut(nil)
        presenterWindow = nil
    }
}
