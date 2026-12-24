import AVFoundation
import SwiftUI
import UIKit
import ParolaCore

struct LiveCaptionsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var state = LiveCaptionsState()
    @State private var tidier = LiveLineTidier(language: nil)
    @State private var session: (any StreamingTranscriber)?
    @State private var consumer: Task<Void, Never>?
    @State private var inputObservers: [any NSObjectProtocol] = []
    @State private var inputRestart: Task<Void, Never>?
    @State private var startedAt: ContinuousClock.Instant?
    @State private var translate: Bool = false
    /// How much of the model has come in, while it is being downloaded.
    @State private var download: Double?

    @ScaledMetric(relativeTo: .title2) private var captionSize: CGFloat = 24

    private var canTranslate: Bool {
        (ModelCatalog.staticCapabilities(forID: model.settings.modelName) ?? .whisperKitDefaults).supportsTranslate
    }

    private var captionLines: [String] {
        var lines = state.confirmedLines
        let partial = state.partial.trimmingCharacters(in: .whitespacesAndNewlines)
        if !partial.isEmpty { lines.append(partial) }
        return lines
    }

    var body: some View {
        NavigationStack {
            Group {
                if let error = state.error {
                    LiveCaptionsErrorCard(rawMessage: error) {
                        state.error = nil
                        Task { await start() }
                    }
                } else if captionLines.isEmpty {
                    VStack(spacing: DS.Spacing.regular) {
                        Image(systemName: state.isLoading ? "arrow.down.circle" : "waveform")
                            .font(.system(size: 48))
                            .foregroundStyle(DS.Color.brand)
                            .symbolEffect(.variableColor.iterative, options: .repeating)
                            .accessibilityHidden(true)
                        if state.isLoading, let download {
                            Text("Downloading \(AppModel.modelLabel(model.settings.modelName)) · \(AppFormat.percent(download))")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, DS.Spacing.large)
                            ProgressView(value: download)
                                .tint(DS.Color.accentFill)
                                .frame(width: 220)
                                .accessibilityHidden(true)
                        } else {
                            Text(state.isLoading ? "Loading model…" : "Listening…")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    captions
                }
            }
            .safeAreaInset(edge: .top, alignment: .trailing, spacing: 0) { sourceChip }
            .navigationTitle("Live Captions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Toggle(isOn: $translate) {
                        Label("Translate to English", systemImage: "translate")
                    }
                    .toggleStyle(.button)
                    .disabled(!canTranslate)
                    .onChange(of: translate) { _, _ in restartIfNeeded() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .cellularDownloadPrompt(model.downloadGate)
        .keepsScreenAwake(state.isActive)
        .task {
            model.liveCaptionsTeardown = { await endForTake() }
            observeInput()
            await start()
        }
        .onDisappear {
            model.liveCaptionsTeardown = nil
            inputObservers.forEach { NotificationCenter.default.removeObserver($0) }
            inputObservers = []
            stop()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                stop()
            } else if phase == .active, session == nil, state.error == nil {
                Task { await startAgain() }
            }
        }
    }

    private var sourceChip: some View {
        Label("Microphone", systemImage: "mic")
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, DS.Spacing.regular)
            .padding(.vertical, DS.Spacing.snug)
            .background(Capsule(style: .continuous).fill(Color(.secondarySystemFill)))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(DS.Layout.screenMargin)
    }

    private var captions: some View {
        let lines = captionLines
        // Scrolls so that a line never ends in dots at a large text size; the newest words stay at the bottom.
        return ScrollView {
            VStack(spacing: DS.Spacing.regular) {
                ForEach(Array(lines.suffix(3).enumerated()), id: \.offset) { index, line in
                    let isNewest = index == min(lines.count, 3) - 1
                    Text(line)
                        .font(isNewest ? .system(size: captionSize, weight: .semibold) : .title3)
                        .foregroundStyle(isNewest ? Color.primary : Color.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, DS.Spacing.large)
            .padding(.bottom, DS.Spacing.large)
        }
        .defaultScrollAnchor(.bottom)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .mask(alignment: .top) {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 24)
                Rectangle()
            }
        }
        .animation(DS.Motion.crossfade, value: lines.count)
    }

    private func restartIfNeeded() {
        guard state.isActive else { return }
        stop()
        Task { await start() }
    }

    /// Listens again with the lines shown so far.
    private func startAgain() async {
        var earlier = state
        earlier.keepPartialAsLine()
        await start()
        if session != nil { state.continuing(after: earlier) }
    }

    private func start() async {
        guard session == nil else { return }
        guard !model.coordinator.hasTake else {
            model.lastError = String(localized: "Live captions can't run while you're recording.")
            dismiss()
            return
        }
        guard !model.dictation.blocksCaptions else {
            model.lastError = String(localized: "Live captions can't run while you're dictating.")
            dismiss()
            return
        }
        await model.dictation.endAndWait()
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard !Task.isCancelled, session == nil, !model.coordinator.hasTake else { return }
        guard allowed else {
            state.error = "Microphone access is off. Turn it on in Settings to use live captions."
            state.isActive = false
            state.isLoading = false
            return
        }
        state.reset()
        state.isActive = true
        state.isLoading = true

        let options = TranscriptionOptions(
            model: model.settings.modelName,
            language: model.settings.runLanguage,
            task: translate ? .translate : .transcribe
        )
        let started = StreamingTranscriberFactory.make(purpose: .captions, model: options.model)
        session = started
        startedAt = .now
        tidier = LiveLineTidier(language: options.language, postProcessor: model.coordinator.postProcessor?() ?? .orthographyOnly)
        consumer = Task {
            do {
                guard await model.downloadGate.allowsDownload(of: options.model ?? "") else {
                    fail(FailureText.message(for: ParolaError.modelNotFound(AppModel.modelLabel(options.model ?? ""))))
                    return
                }
                guard !Task.isCancelled else { return }
                try RecordingAudioSession().activate()
                let events = try await started.start(options: options, speakerLabeler: nil, downloadProgress: { fraction in
                    Task { @MainActor in if session != nil { download = fraction < 1 ? fraction : nil } }
                })
                await MainActor.run { state.isLoading = false }
                for await event in events {
                    await MainActor.run {
                        switch event {
                        case .partial(let text) where tidier.dropsWholeLine(text):
                            state.apply(.partial(text: ""))
                        case .confirmed(let segment):
                            state.confirm(segment, printing: tidier.tidy(segment))
                        case .failed(let text):
                            fail(text)
                        default:
                            state.apply(event)
                        }
                    }
                }
            } catch {
                fail(FailureText.message(for: error))
            }
        }
    }

    /// A call or a change of microphone stops the capture, and nothing brings it back by itself.
    private func observeInput() {
        guard inputObservers.isEmpty else { return }
        let center = NotificationCenter.default
        let restart: @MainActor @Sendable () -> Void = { restartOnNewInput() }
        inputObservers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
                let ended = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue
                guard ended else { return }
                MainActor.assumeIsolated { restart() }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
                let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
                guard reason == .newDeviceAvailable || reason == .oldDeviceUnavailable else { return }
                MainActor.assumeIsolated { restart() }
            },
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    // The engine's own start can post one, which must not start it over and over.
                    guard let startedAt, startedAt.duration(to: .now) > .seconds(2) else { return }
                    restart()
                }
            },
        ]
    }

    /// One change is told more than once, so it starts again once they settle, with the lines shown so far.
    private func restartOnNewInput() {
        guard session != nil else { return }
        inputRestart?.cancel()
        inputRestart = Task {
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil, let ending = detach() else { return }
            await finish(ending, releasingAudio: false, discarding: true)
            await startAgain()
            if session == nil, Task.isCancelled, !model.coordinator.hasTake {
                // Closed while the microphone was away: nobody else lets go of the audio session.
                RecordingAudioSession().deactivate(keepingPlayback: model.playback.isOutputActive)
            }
        }
    }

    /// Lets go of the session too, or Try Again would find it and start nothing.
    private func fail(_ message: String) {
        guard !Task.isCancelled, let ending = detach() else { return }
        state.error = message
        Task { await finish(ending, releasingAudio: !model.coordinator.hasTake, discarding: true) }
    }

    private func stop() {
        inputRestart?.cancel()
        guard let ending = detach() else { return }
        Task { await finish(ending, releasingAudio: !model.coordinator.hasTake, discarding: false) }
    }

    private func endForTake() async {
        inputRestart?.cancel()
        guard let ending = detach() else { return }
        await finish(ending, releasingAudio: true, discarding: true)
    }

    private func detach() -> (any StreamingTranscriber)? {
        consumer?.cancel()
        consumer = nil
        let ending = session
        session = nil
        download = nil
        state.isActive = false
        state.isLoading = false
        return ending
    }

    private func finish(_ ending: any StreamingTranscriber, releasingAudio: Bool, discarding: Bool) async {
        if discarding { await ending.cancel() } else { await ending.stop() }
        if session == nil, releasingAudio {
            RecordingAudioSession().deactivate(keepingPlayback: model.playback.isOutputActive)
        }
    }
}

private struct LiveCaptionsErrorCard: View {
    let rawMessage: String
    let onRetry: () -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            page
            ScrollView { page }
        }
    }

    private var page: some View {
        ContentUnavailableView {
            Image(systemName: humanError.symbol)
                .font(.system(size: 40))
                .foregroundStyle(.orange)
            Text(humanError.title)
        } description: {
            if let subtitle = humanError.subtitle { Text(subtitle) } else { Text(FailureText.reason(rawMessage)) }
        } actions: {
            if humanError.symbol == "mic.slash" {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            Button("Try Again", action: onRetry)
                .buttonStyle(.bordered)
        }
    }

    private var humanError: (title: LocalizedStringResource, subtitle: LocalizedStringResource?, symbol: String) {
        let lower = rawMessage.lowercased()
        if lower.contains("compile") || lower.contains("mlmodelc") || lower.contains("unable to load model") {
            return ("Speech model not ready",
                    "The model is still downloading or hasn’t finished compiling. Try again in a moment, or pick a smaller model in Settings.",
                    "arrow.down.circle")
        }
        if lower.contains("permission") || lower.contains("denied") || lower.contains("microphone") {
            return ("Microphone access needed",
                    "Live captions need microphone access. Open Settings and turn it on for Parola.",
                    "mic.slash")
        }
        if lower.contains("cancel") {
            return ("Captions stopped",
                    "The session ended before any audio was processed.",
                    "stop.circle")
        }
        if lower.contains("network") || lower.contains("offline") {
            return ("No connection", nil, "wifi.slash")
        }
        return ("Captions unavailable", nil, "exclamationmark.triangle")
    }
}
