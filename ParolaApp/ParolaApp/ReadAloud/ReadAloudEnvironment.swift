import AppKit
import AVFAudio
import Foundation
import ParolaCore
import ParolaSpeech

/// Keeps the Mac from idle-sleeping while a reading generates or plays; the display may still turn off.
struct ReadAloudActivity {
    var begin: @MainActor () -> any NSObjectProtocol
    var end: @MainActor (any NSObjectProtocol) -> Void

    static let inert = ReadAloudActivity(begin: { NSObject() }, end: { _ in })

    static let processInfo = ReadAloudActivity(
        begin: { ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Reading aloud") },
        end: { ProcessInfo.processInfo.endActivity($0) }
    )
}

/// The neural voices a reading can use: what is installed, a renderer per voice, and the store behind them.
struct NeuralVoices {
    var installedPacks: @MainActor () -> Set<String>
    var renderer: @MainActor (VoiceID) -> (any SpeechRenderer)?
    var download: @MainActor (VoicePack, @escaping @Sendable (Double) -> Void) async throws -> Void = { _, _ in }
    var delete: @MainActor (VoicePack) async throws -> Void = { _ in }
    var discardUnfinished: @MainActor (VoicePack) async -> Void = { _ in }
    var sizeOnDisk: @MainActor (VoicePack) -> Int = { _ in 0 }
    var incomplete: @MainActor (VoicePack) -> IncompleteModel? = { _ in nil }
    var prewarm: @MainActor (VoiceID, String) async -> Void = { _, _ in }
    var speed: @MainActor (VoiceID, String) async -> Double? = { _, _ in nil }

    static let none = NeuralVoices(installedPacks: { [] }, renderer: { _ in nil })
}

/// Everything the controller reaches outside itself, so a test or a sandbox swaps the sound for silence.
@MainActor
struct ReadAloudEnvironment {
    var renderer: @MainActor () -> any SpeechRenderer
    var sink: @MainActor () throws -> any ReadAloudOutputSink
    var nowPlaying: @MainActor () -> any NowPlayingPublishing
    var refreshVoices: @MainActor () -> Void
    var systemNotifications: @MainActor () -> NotificationCenter
    var appNotifications: NotificationCenter
    var clock: any Clock<Duration>
    var mockVoice: MockVoiceSettings?
    var appleVoices: @MainActor () -> AppleVoiceInventory = { AppleVoiceInventory() }
    var previewRenderer: (@MainActor () -> any SpeechRenderer)?
    var personalVoiceStatus: @MainActor () -> PersonalVoiceStatus = { .unsupported }
    var requestPersonalVoice: @MainActor () async -> PersonalVoiceStatus = { .unsupported }
    var openURL: @MainActor (URL) -> Bool = { _ in false }
    var activity: ReadAloudActivity = .inert
    var neuralVoices: NeuralVoices = .none

    static func make(for bootstrap: AppBootstrap) -> ReadAloudEnvironment {
        let underTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if bootstrap.mode == .normal, bootstrap.sideEffects.contains(.readAloudSystem), !underTest {
            return live()
        }
        if bootstrap.mode == .test, bootstrap.readsWithRealVoices, !underTest {
            return realVoicesSilently()
        }
        return silent()
    }

    /// A sandbox that renders with the Mac's voices and its own models folder's voices, into the offline output and the Now Playing fake.
    static func realVoicesSilently(clock: any Clock<Duration> = ContinuousClock()) -> ReadAloudEnvironment {
        var environment = live()
        let systemNotifications = NotificationCenter()
        environment.sink = { PumpedOfflineSink(output: try ReadAloudOutput(offline: true, monitor: nil), clock: clock) }
        environment.nowPlaying = { RecordingNowPlaying() }
        environment.systemNotifications = { systemNotifications }
        environment.clock = clock
        environment.personalVoiceStatus = { .unsupported }
        environment.requestPersonalVoice = { .unsupported }
        environment.openURL = { _ in true }
        environment.activity = .inert
        return environment
    }

    static func live() -> ReadAloudEnvironment {
        let system = LiveReadAloudSystem()
        return ReadAloudEnvironment(
            renderer: { system.renderer() },
            sink: { try system.sink() },
            nowPlaying: { ReadAloudNowPlaying() },
            refreshVoices: { system.refreshVoices() },
            systemNotifications: { NSWorkspace.shared.notificationCenter },
            appNotifications: .default,
            clock: ContinuousClock(),
            mockVoice: nil,
            appleVoices: { system.inventory() },
            previewRenderer: { system.previewRenderer() },
            personalVoiceStatus: { PersonalVoiceStatus(AVSpeechSynthesizer.personalVoiceAuthorizationStatus) },
            requestPersonalVoice: { PersonalVoiceStatus(await AVSpeechSynthesizer.requestPersonalVoiceAuthorization()) },
            openURL: { NSWorkspace.shared.open($0) },
            activity: .processInfo,
            neuralVoices: NeuralVoices(
                installedPacks: { system.neuralVoices.installedPacks() },
                renderer: { system.neuralVoices.renderer(for: $0) },
                download: { pack, progress in try await system.neuralVoices.store.download(pack, progress: progress) },
                delete: { pack in try await system.neuralVoices.store.delete(pack) },
                discardUnfinished: { pack in try? await system.neuralVoices.store.discardUnfinishedDownload(pack) },
                sizeOnDisk: { system.neuralVoices.store.sizeOnDisk($0) },
                incomplete: { system.neuralVoices.store.incomplete($0) },
                prewarm: { voice, language in await system.neuralVoices.prewarm(voice, language: language) },
                speed: { voice, language in await system.neuralVoices.measureSpeed(voice, language: language) }
            )
        )
    }

    static func silent(
        voice: MockVoiceSettings = MockVoiceSettings(),
        systemNotifications: NotificationCenter = NotificationCenter(),
        appNotifications: NotificationCenter = NotificationCenter(),
        clock: any Clock<Duration> = ContinuousClock()
    ) -> ReadAloudEnvironment {
        ReadAloudEnvironment(
            renderer: { voice.makeRenderer() },
            sink: { PumpedOfflineSink(output: try ReadAloudOutput(offline: true, monitor: nil), clock: clock) },
            nowPlaying: { RecordingNowPlaying() },
            refreshVoices: {},
            systemNotifications: { systemNotifications },
            appNotifications: appNotifications,
            clock: clock,
            mockVoice: voice,
            appleVoices: { voice.inventory },
            previewRenderer: { voice.makeRenderer() },
            personalVoiceStatus: { voice.personalVoiceStatus },
            requestPersonalVoice: { voice.personalVoiceStatus },
            openURL: { voice.record($0) },
            neuralVoices: NeuralVoices(
                installedPacks: { voice.installedPacks },
                renderer: { voice.makeNeuralRenderer(for: $0) },
                download: { pack, progress in try await voice.download(pack, clock: clock, progress: progress) },
                delete: { try await voice.remove($0) },
                sizeOnDisk: { voice.installedPacks.contains($0.id) ? Int($0.sizeBytes) : 0 },
                prewarm: { _, _ in try? await clock.sleep(for: .milliseconds(voice.downloadMs / 3)) },
                speed: { _, _ in voice.speedFactor }
            )
        )
    }
}

@MainActor
final class LiveReadAloudSystem {
    let neuralVoices = LiveNeuralVoices()
    private var apple: AppleSpeechRenderer?
    private var output: ReadAloudOutput?
    private let voices = StaleVoiceInventory()

    func renderer() -> any SpeechRenderer {
        if let apple {
            voices.refreshIfStale(apple.refreshVoices)
            return apple
        }
        let made = AppleSpeechRenderer()
        apple = made
        voices.markFresh()
        return made
    }

    func inventory() -> AppleVoiceInventory {
        guard let renderer = renderer() as? AppleSpeechRenderer else { return AppleVoiceInventory() }
        return AppleVoiceInventory(voices: renderer.knownVoices, unusable: renderer.unusableIdentifiers)
    }

    func previewRenderer() -> any SpeechRenderer {
        guard let main = renderer() as? AppleSpeechRenderer else { return AppleSpeechRenderer() }
        return AppleSpeechRenderer(inventory: main.knownVoices, unusable: main.unusableIdentifiers)
    }

    func sink() throws -> any ReadAloudOutputSink {
        if let output { return output }
        let made = try ReadAloudOutput()
        output = made
        return made
    }

    func refreshVoices() {
        voices.markStale()
    }
}

/// The voice store and the engine host, built with the live system; each neural renderer is built on first use.
@MainActor
final class LiveNeuralVoices {
    let host = SpeechEngineHost()
    let store: VoiceStore
    private var supertonic: SupertonicRenderer?
    private var pocket: [String: PocketRenderer] = [:]

    init(modelStore: ModelStore = .shared) {
        let host = host
        let store = VoiceStore(
            modelStore: modelStore,
            isLicenceAcknowledged: { _ in DefaultsStore.current.bool(forKey: "readAloudSupertonicAcknowledged") },
            evict: { await host.evict($0) }
        )
        self.store = store
        Task.detached(priority: .utility) { await store.removeSupersededFiles() }
    }

    func installedPacks() -> Set<String> {
        Set(store.installedPacks().map(\.id))
    }

    func prewarm(_ voice: VoiceID, language: String) async {
        guard let renderer = renderer(for: voice) else { return }
        try? await renderer.prewarm(voice: voice, language: language)
    }

    func measureSpeed(_ voice: VoiceID, language: String) async -> Double? {
        guard let renderer = renderer(for: voice) as? PocketRenderer else { return nil }
        return try? await renderer.measureSpeed(voice: voice, language: language)
    }

    func renderer(for voice: VoiceID) -> (any SpeechRenderer)? {
        guard let pack = VoiceCatalog.pack(for: voice), store.isInstalled(pack) else { return nil }
        switch pack.engine {
        case .supertonic:
            if let supertonic { return supertonic }
            let store = store
            let made = SupertonicRenderer(host: host, voicesFolder: store.root.appendingPathComponent("FluidInference", isDirectory: true)) {
                guard let pack = VoiceCatalog.pack(id: VoiceCatalog.supertonicPackID) else { return false }
                return store.isInstalled(pack)
            }
            supertonic = made
            return made
        case .pocket:
            if let existing = pocket[pack.id] { return existing }
            let store = store
            let made = PocketRenderer(
                pack: pack, host: host, voicesFolder: store.root.appendingPathComponent("FluidInference", isDirectory: true)
            ) { store.isInstalled(pack) }
            pocket[pack.id] = made
            return made
        case .apple, .qwen:
            return nil
        }
    }
}

extension PersonalVoiceStatus {
    init(_ status: AVSpeechSynthesizer.PersonalVoiceAuthorizationStatus) {
        switch status {
        case .authorized: self = .authorized
        case .denied: self = .denied
        case .notDetermined: self = .notDetermined
        case .unsupported: self = .unsupported
        @unknown default: self = .unsupported
        }
    }
}

/// Reading the installed voices costs about 170 ms on main, so a change only marks the list stale and the next Read re-reads it.
@MainActor
final class StaleVoiceInventory {
    private var isStale = false

    func markStale() {
        isStale = true
    }

    func markFresh() {
        isStale = false
    }

    func refreshIfStale(_ refresh: () -> Void) {
        guard isStale else { return }
        isStale = false
        refresh()
    }
}

/// The silent voice a sandbox or a test reads with: a unit lasts `msPerUnit`; a language outside `languages` has no voice.
@MainActor
final class MockVoiceSettings {
    enum DownloadMode: Equatable {
        case succeed
        case failAt(Double)
        case notEnoughSpace
    }

    static let defaultMsPerUnit = 300
    static let defaultLanguages: Set<String> = ["en", "it", "fr", "de", "es", "pt", "nl", "ja", "zh"]

    private(set) var msPerUnit = MockVoiceSettings.defaultMsPerUnit
    private(set) var failAtUnit: Int?
    private(set) var isInstalled = false
    private(set) var openedURLs: [URL] = []
    private(set) var installedPacks: Set<String> = []
    private var neuralRenderers: [String: MockSpeechRenderer] = [:]
    private(set) var downloadStarts: [String] = []
    private(set) var downloadMs = 2_000
    private(set) var downloadMode = DownloadMode.succeed
    private(set) var speedFactor = 0.4
    /// Off until a test or the bridge configures the mock store, so a plain test sandbox offers Apple voices alone.
    private(set) var offersDownloads = false
    var languages = MockVoiceSettings.defaultLanguages
    var personalVoiceStatus = PersonalVoiceStatus.notDetermined
    var unusableVoices: Set<String> = []

    var inventory: AppleVoiceInventory {
        let voices = languages.sorted().flatMap { language in
            [
                VoiceDescriptor(
                    identifier: "com.parola.mock.\(language).premium", name: "Mock Premium", language: language,
                    quality: .premium, isNovelty: false, isPersonal: false, family: .standard
                ),
                VoiceDescriptor(
                    identifier: "com.parola.mock.\(language).compact", name: "Mock Compact", language: language,
                    quality: .default, isNovelty: false, isPersonal: false, family: .standard
                ),
            ]
        }
        return AppleVoiceInventory(voices: voices, unusable: unusableVoices)
    }

    func record(_ url: URL) -> Bool {
        openedURLs.append(url)
        return true
    }

    func install(msPerUnit: Int, failAtUnit: Int?) {
        self.msPerUnit = max(1, msPerUnit)
        self.failAtUnit = failAtUnit
        neuralRenderers = [:]
        isInstalled = true
    }

    func installPack(_ id: String) {
        installedPacks.insert(id)
    }

    func remove(_ pack: VoicePack) async throws {
        if let renderer = neuralRenderers[pack.id], await renderer.isHeld {
            throw VoiceStore.Failure.removalFailed(pack: pack.id, reason: "in use by a reading")
        }
        installedPacks.remove(pack.id)
        neuralRenderers[pack.id] = nil
    }

    /// Plays a download out in ten steps of `downloadMs / 10`, or fails the way the mode says; nothing touches the disk.
    func download(_ pack: VoicePack, clock: any Clock<Duration>, progress: @escaping @Sendable (Double) -> Void) async throws {
        downloadStarts.append(pack.id)
        switch downloadMode {
        case .notEnoughSpace:
            throw VoiceStore.Failure.notEnoughSpace(needed: pack.sizeBytes + pack.sizeBytes / 10, available: 1_000_000)
        case .succeed, .failAt:
            break
        }
        let steps = 10
        for step in 1...steps {
            try await clock.sleep(for: .milliseconds(max(1, downloadMs / steps)))
            if case .failAt(let limit) = downloadMode, Double(step) / Double(steps) >= limit {
                throw VoiceStore.Failure.downloadFailed(pack: pack.id, reason: "mock")
            }
            progress(Double(step) / Double(steps))
        }
        installedPacks.insert(pack.id)
    }

    func configureDownload(durationMs: Int, mode: DownloadMode, speedFactor: Double = 0.4) {
        downloadMs = max(10, durationMs)
        downloadMode = mode
        self.speedFactor = speedFactor
        offersDownloads = true
    }

    func makeNeuralRenderer(for voice: VoiceID) -> (any SpeechRenderer)? {
        guard let pack = VoiceCatalog.pack(for: voice), installedPacks.contains(pack.id) else { return nil }
        if let cached = neuralRenderers[pack.id] { return cached }
        let made = MockSpeechRenderer(
            engine: pack.engine,
            capabilities: SpeechRendererCapabilities(
                languages: Set(pack.voicesByLanguage.keys), expandsNumbers: false, usesNeuralEngine: true,
                nominalRTF: 0, maxUnitChars: 400
            ),
            secondsPerUnit: Double(msPerUnit) / 1000,
            failAtUnit: failAtUnit
        )
        neuralRenderers[pack.id] = made
        return made
    }

    func clear() {
        installedPacks = []
        neuralRenderers = [:]
        downloadStarts = []
        downloadMs = 2_000
        downloadMode = .succeed
        speedFactor = 0.4
        offersDownloads = false
        msPerUnit = Self.defaultMsPerUnit
        failAtUnit = nil
        isInstalled = false
        languages = Self.defaultLanguages
        unusableVoices = []
    }

    func makeRenderer() -> any SpeechRenderer {
        MockSpeechRenderer(
            capabilities: SpeechRendererCapabilities(
                languages: languages, expandsNumbers: true, usesNeuralEngine: false, nominalRTF: 0, maxUnitChars: 400
            ),
            secondsPerUnit: Double(msPerUnit) / 1000,
            failAtUnit: failAtUnit
        )
    }
}

/// An offline output that renders itself in real time while it plays, so a sandbox reading advances with no audio device.
@MainActor
final class PumpedOfflineSink: ReadAloudOutputSink {
    static let slice: AVAudioFrameCount = 2_400
    static let interval: Duration = .milliseconds(50)

    private let output: ReadAloudOutput
    private let clock: any Clock<Duration>
    private var pump: Task<Void, Never>?

    init(output: ReadAloudOutput, clock: any Clock<Duration>) {
        self.output = output
        self.clock = clock
    }

    deinit {
        pump?.cancel()
    }

    var speed: Double { output.speed }

    func setSpeed(_ speed: Double) {
        output.setSpeed(speed)
    }

    func unitFinishedEvents() -> AsyncStream<UnitFinished> {
        output.unitFinishedEvents()
    }

    func schedule(_ chunk: PCMChunk, epoch: Int, gainDB: Double) {
        output.schedule(chunk, epoch: epoch, gainDB: gainDB)
    }

    func finishUnit(_ unitID: Int, epoch: Int, pauseAfter: Double) {
        output.finishUnit(unitID, epoch: epoch, pauseAfter: pauseAfter)
    }

    func pause(fade: Bool) {
        output.pause(fade: false)
        stopPump()
    }

    func resume() throws {
        try output.resume()
        startPump()
    }

    func stop() {
        stopPump()
        output.stop()
    }

    private func startPump() {
        guard pump == nil else { return }
        pump = Task { [weak self, clock] in
            while !Task.isCancelled {
                try? await clock.sleep(for: Self.interval)
                guard !Task.isCancelled, let self, self.output.state == .playing else { continue }
                _ = try? self.output.renderOffline(frames: Self.slice)
            }
        }
    }

    private func stopPump() {
        pump?.cancel()
        pump = nil
    }
}
