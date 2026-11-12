import AVFAudio
import AppKit
import Foundation
import MediaPlayer
import Observation
import ParolaCore
import ParolaSpeech

@MainActor
@Observable
final class ReadAloudController {
    enum PauseReason: String, Sendable, Hashable, CaseIterable {
        case user, take, dictation, captions, media, sleep, sessionInactive, outputChanged

        /// Paused for another sound: Now Playing goes back to whoever else had it until the user resumes.
        var yieldsNowPlaying: Bool {
            switch self {
            case .take, .dictation, .captions, .media: true
            case .user, .sleep, .sessionInactive, .outputChanged: false
            }
        }
    }

    enum WaitReason: Sendable, Hashable {
        case slow
    }

    enum State: Equatable, Sendable {
        case idle
        case preparing
        case reading
        case paused(PauseReason)
        case waiting(WaitReason)
        case failed(String)
        case noVoice(String)
    }

    enum BlockedReason: String, Sendable, Hashable {
        case take, dictation, captions

        var pauseReason: PauseReason {
            switch self {
            case .take: .take
            case .dictation: .dictation
            case .captions: .captions
            }
        }

        var message: String {
            switch self {
            case .take: String(localized: "Reading waits until the recording ends.")
            case .dictation: String(localized: "Reading waits until dictation ends.")
            case .captions: String(localized: "Reading waits until live captions stop.")
            }
        }
    }

    struct Identity: Equatable, Sendable {
        var entryID: String
        var source: ReadingSource
        var title: String
        var voiceName: String

        init(_ item: Item) {
            (entryID, source, title, voiceName) = (item.entryID, item.source, item.title, item.voiceName)
        }
    }

    struct Item: Equatable, Sendable {
        var entryID: String
        var source: ReadingSource
        var title: String
        var language: String
        var voice: VoiceID
        var voiceName = ""
        var unitIndex: Int
        var unitCount: Int
    }

    private struct QueuedVoice {
        var voice: VoiceID
        var name: String
        var engine: SpeechEngineKind
        var fromUnit: Int
    }

    struct Plan: Sendable {
        var entryID: String
        var source: ReadingSource
        var title: String
        var language: String
        var units: [ReadingUnit]
        var voice: VoiceID = .appleAutomatic
    }

    struct VoicePrompt: Identifiable, Equatable {
        enum Origin: Equatable {
            case main
            case entryWindow(String)
        }

        enum Mode: String, Equatable {
            case choose
            case noVoice
        }

        let id = UUID()
        var language: String
        var mode: Mode
        var request: ReadAloudRequest?
        var origin: Origin
        var switchesReading = false
    }

    static let refusalWindow: Duration = .seconds(2)
    static let speeds: [Double] = [0.75, 1, 1.25, 1.5, 2]

    private(set) var state: State = .idle {
        didSet { if oldValue != state { stateChanged() } }
    }
    private(set) var item: Item? {
        didSet {
            let next = item.map(Identity.init)
            if next != identity { identity = next }
        }
    }
    /// What stays put through a reading, so the toolbar can follow it without re-running on every sentence.
    private(set) var identity: Identity?
    private(set) var readingAnchors: [ReadingUnit.Anchored] = [] {
        didSet { if oldValue != readingAnchors { publishHighlight() } }
    }
    private(set) var isFollowing = false
    private(set) var revealPending = false
    private(set) var revealToken = 0
    /// The speed in use: the saved one, or the highest the voice can keep up with below it.
    private(set) var speed: Double = 1
    private(set) var savedSpeed: Double = 1
    private(set) var sentenceStarted = false
    var voicePrompt: VoicePrompt?
    private(set) var activeEngine: SpeechEngineKind?
    private(set) var previewing: VoiceID?
    /// A download in flight for a language: reading in it stays on Apple until the voice lands. Never saved.
    private(set) var pendingVoices: [String: VoiceID] = [:]

    @ObservationIgnored private let environment: ReadAloudEnvironment
    @ObservationIgnored private var system: (sink: any ReadAloudOutputSink, nowPlaying: any NowPlayingPublishing)?
    @ObservationIgnored private var session: ReadAloudSession?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var focusGeneration = 0
    @ObservationIgnored private var hasPlayed = false
    @ObservationIgnored private var plan: Plan?
    @ObservationIgnored private var previewSession: ReadAloudSession?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    @ObservationIgnored private var refusalTask: Task<Void, Never>?
    @ObservationIgnored private var wasBlocked = false
    @ObservationIgnored private var blockDelivery: Task<Void, Never>?
    @ObservationIgnored private(set) var isInRefusalWindow = false
    @ObservationIgnored private var blockedProvider: @MainActor () -> BlockedReason? = { nil }
    @ObservationIgnored private var introductionProvider: @MainActor () -> Bool = { false }
    @ObservationIgnored private var activityToken: (any NSObjectProtocol)?
    @ObservationIgnored private var playersProvider: @MainActor () -> [PlayerHandle] = { [] }
    @ObservationIgnored private var highlightSlots: [Int: ReadingHighlightSlot] = [:]
    @ObservationIgnored private var publishedParts: [Int: ReadingHighlight.Part] = [:]
    @ObservationIgnored private var viewedEntryKey: String?
    @ObservationIgnored private var layoutSwapEvents = 0
    @ObservationIgnored private var queuedVoice: QueuedVoice?
    @ObservationIgnored private var packSpeedFactor: @MainActor (String) -> Double? = { _ in nil }

    init(environment: ReadAloudEnvironment) {
        self.environment = environment
        observeVoiceChanges()
    }

    // MARK: - Wiring

    func bind(
        blocked: @escaping @MainActor () -> BlockedReason?,
        introductionShown: @escaping @MainActor () -> Bool,
        players: @escaping @MainActor () -> [PlayerHandle]
    ) {
        blockedProvider = blocked
        introductionProvider = introductionShown
        playersProvider = players
        wasBlocked = blocked() != nil
        trackFocus()
    }

    func bindSpeedFactor(_ factor: @escaping @MainActor (String) -> Double?) {
        packSpeedFactor = factor
        applySpeed()
    }

    func refocus() {
        focusChanged()
        trackFocus()
    }

    private func trackFocus() {
        focusGeneration += 1
        let mine = focusGeneration
        withObservationTracking {
            _ = blockedProvider()
            _ = introductionProvider()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, mine == self.focusGeneration else { return }
                self.focusChanged()
                self.trackFocus()
            }
        }
    }

    /// The returned task ends once the session knows about the block or its end.
    @discardableResult
    func focusChanged() -> Task<Void, Never>? {
        if introductionProvider() {
            Task { await stop() }
            return nil
        }
        if let blocked = blockedProvider() {
            wasBlocked = true
            refusalTask?.cancel()
            isInRefusalWindow = false
            yieldNow(to: blocked.pauseReason)
            return deliverBlock(true)
        } else if wasBlocked {
            wasBlocked = false
            openRefusalWindow()
            return deliverBlock(false)
        }
        return nil
    }

    private func deliverBlock(_ blocked: Bool) -> Task<Void, Never> {
        let session = session
        let previous = blockDelivery
        let delivery = Task {
            await previous?.value
            await session?.setBlocked(blocked)
        }
        blockDelivery = delivery
        return delivery
    }

    private func openRefusalWindow() {
        isInRefusalWindow = true
        refusalTask?.cancel()
        refusalTask = Task { [weak self, clock = environment.clock] in
            try? await clock.sleep(for: Self.refusalWindow)
            guard !Task.isCancelled else { return }
            self?.isInRefusalWindow = false
        }
    }

    // MARK: - What the surfaces read

    var readingBlockedReason: BlockedReason? { blockedProvider() }

    var currentGeneration: Int { generation }

    var canUseBuiltInVoice: Bool {
        _ = voicesRevision
        guard let item, item.voice != .appleAutomatic else { return false }
        return ReadAloudVoices.hasAppleVoice(for: item.language, in: environment.appleVoices())
    }

    /// A reading in progress, whatever it waits for.
    var isInProgress: Bool {
        switch state {
        case .preparing, .reading, .waiting, .paused: true
        case .idle, .failed, .noVoice: false
        }
    }

    var readingOwnsKeys: Bool {
        switch state {
        case .preparing, .reading, .waiting: true
        case .paused(let reason): reason != .media
        case .idle, .failed, .noVoice: false
        }
    }

    func usesPack(_ id: String) -> Bool {
        [item?.voice, queuedVoice?.voice].contains { voice in
            guard case .neural(let owner, _)? = voice?.kind else { return false }
            return owner == id
        }
    }

    func reads(entryID: String, source: ReadingSource) -> Bool {
        guard let item, item.entryID == entryID else { return false }
        switch (item.source, source) {
        case (.transcript, .transcript), (.summary, .summary): return true
        case (.translation(let lhs), .translation(let rhs)): return lhs == rhs
        default: return false
        }
    }

    func reads(entryID: String, inPane kind: ReadAloudRequest.Kind) -> Bool {
        guard let item, item.entryID == entryID else { return false }
        switch (item.source, kind) {
        case (.transcript, .transcript), (.translation, .transcript), (.summary, .summary): return true
        default: return false
        }
    }

    // MARK: - Reading

    func start(_ plan: Plan, startAt: Int = 0) async {
        guard blockedProvider() == nil else { return }
        await stopPreview()
        generation += 1
        let mine = generation
        self.plan = plan
        queuedVoice = nil
        tearDownSession()
        readingAnchors = []
        isFollowing = true
        revealPending = false
        let voice = plan.voice
        let voiceName = ReadAloudVoices.spokenName(of: voice, language: plan.language, in: environment.appleVoices())
        item = Item(
            entryID: plan.entryID, source: plan.source, title: plan.title, language: plan.language, voice: voice,
            voiceName: voiceName, unitIndex: min(startAt, max(plan.units.count - 1, 0)), unitCount: plan.units.count
        )
        sentenceStarted = false
        applySpeed()
        state = .preparing
        pausePlayers()
        let previous = session
        session = nil
        await previous?.stop()
        guard mine == generation else { return }

        let base = SpokenLanguage.baseCode(plan.language)
        activeEngine = nil
        guard let renderer = renderer(for: voice) else {
            state = .noVoice(plan.language)
            return
        }
        activeEngine = renderer.engine
        let languages = renderer.capabilities.languages
        guard languages.isEmpty || languages.contains(base) else {
            state = .noVoice(plan.language)
            return
        }
        let sink: any ReadAloudOutputSink
        do {
            sink = try ensureSystem().sink
            refreshNowPlaying()
        } catch {
            ParolaLog.error(.readAloud, "the read-aloud output could not be created", [.error: .error(error)])
            state = .failed(String(localized: "Couldn't open the audio output."))
            return
        }
        let created = ReadAloudSession(
            units: plan.units, renderer: renderer, voice: voice, language: plan.language, sink: sink,
            clock: environment.clock, startAt: startAt, gainDB: VoiceCatalog.gainDB(for: voice)
        )
        session = created
        hasPlayed = false
        consume(created.events, generation: mine)
        await created.setSpeed(speed)
        await created.setBlocked(blockedProvider() != nil)
        do {
            try await created.prewarm()
        } catch is CancellationError {
            return
        } catch let failure as SupertonicRenderer.Failure {
            guard mine == generation else { return }
            switch failure {
            case .notInstalled, .unsupportedLanguage, .notASupertonicVoice: state = .noVoice(plan.language)
            }
            await tearDown(created)
            return
        } catch is PocketRenderer.Failure {
            guard mine == generation else { return }
            state = .noVoice(plan.language)
            await tearDown(created)
            return
        } catch let failure as AppleSpeechRenderer.Failure {
            guard mine == generation else { return }
            if case .noVoice = failure {
                state = .noVoice(plan.language)
            } else {
                state = .failed(failureMessage(named: voiceName))
            }
            await tearDown(created)
            return
        } catch {
            guard mine == generation else { return }
            ParolaLog.error(.readAloud, "the voice could not be prepared", [.error: .error(error)])
            state = .failed(failureMessage(named: voiceName))
            await tearDown(created)
            return
        }
        guard mine == generation else { return }
        if case .paused = state { return }
        hasPlayed = true
        ParolaLog.info(.readAloud, "reading started", [.count: .int(plan.units.count)])
        await created.play()
    }

    /// Switches the language's reading to `voice` at the end of the sentence playing now.
    func switchVoice(to voice: VoiceID) async {
        guard let session, let item, item.voice != voice else { return }
        switch state {
        case .preparing, .reading, .waiting, .paused: break
        case .idle, .failed, .noVoice: return
        }
        guard let renderer = renderer(for: voice) else { return }
        let languages = renderer.capabilities.languages
        guard languages.isEmpty || languages.contains(SpokenLanguage.baseCode(item.language)) else { return }
        let isPlayingNow = sentenceStarted && (state == .reading || state == .waiting(.slow))
        let next = min(item.unitIndex + (isPlayingNow ? 1 : 0), item.unitCount)
        queuedVoice = QueuedVoice(
            voice: voice,
            name: ReadAloudVoices.spokenName(of: voice, language: item.language, in: environment.appleVoices()),
            engine: renderer.engine,
            fromUnit: next
        )
        await session.switchRenderer(renderer, voice: voice, fromUnit: next, gainDB: VoiceCatalog.gainDB(for: voice))
    }

    func retry(using voice: VoiceID? = nil) async {
        guard case .failed = state, var plan, let item else { return }
        if let voice { plan.voice = voice }
        await start(plan, startAt: item.unitIndex)
    }

    func pause() async {
        switch state {
        case .preparing, .reading, .waiting:
            await yield(to: .user, fade: true)
        default:
            return
        }
    }

    @discardableResult
    func resume() async -> Bool {
        guard blockedProvider() == nil else { return false }
        await stopPreview()
        switch state {
        case .waiting:
            state = .reading
            await session?.continueReading()
            return true
        case .paused:
            guard let session else { return false }
            pausePlayers()
            await session.setBlocked(false)
            guard case .paused = state, blockedProvider() == nil else { return false }
            if hasPlayed {
                state = .reading
                await session.resume()
            } else {
                state = .preparing
                hasPlayed = true
                await session.play()
            }
            return true
        default:
            return false
        }
    }

    func skip(by direction: Int) async {
        guard blockedProvider() == nil, hasPlayed, let session, direction != 0 else { return }
        switch state {
        case .reading, .waiting, .paused:
            if direction > 0 { await session.next() } else { await session.previous() }
        default:
            return
        }
    }

    func stop() async {
        await stopPreview()
        generation += 1
        let ending = session
        tearDownSession()
        queuedVoice = nil
        state = .idle
        item = nil
        plan = nil
        activeEngine = nil
        readingAnchors = []
        endFollowing()
        sentenceStarted = false
        applySpeed()
        await ending?.stop()
    }

    func setSpeed(_ value: Double) {
        savedSpeed = Self.speeds.contains(value) ? value : 1
        applySpeed()
        guard let session else { return }
        let inUse = speed
        Task { await session.setSpeed(inUse) }
    }

    /// The speeds the voice in use keeps up with; the rest are off in the menus.
    var allowedSpeeds: [Double] {
        ReadAloudVoices.allowedSpeeds(for: item?.voice ?? .appleAutomatic, factor: speedFactor(of: item?.voice))
    }

    private func speedFactor(of voice: VoiceID?) -> Double? {
        voice.flatMap(VoiceCatalog.pack(for:)).flatMap { packSpeedFactor($0.id) }
    }

    private func applySpeed() {
        let allowed = allowedSpeeds
        let next = allowed.last { $0 <= savedSpeed } ?? allowed[0]
        if speed != next { speed = next }
    }

    /// Withdraws Now Playing and marks the reading paused before the first suspension; the task ends once the output has paused.
    @discardableResult
    func yieldNow(to reason: PauseReason, fade: Bool = false) -> Task<Void, Never>? {
        endPreviewNow()
        guard beginYield(to: reason) else { return nil }
        guard hasPlayed, let session else { return nil }
        return Task { await session.pause(fade: fade) }
    }

    func yield(to reason: PauseReason, fade: Bool = false) async {
        await yieldNow(to: reason, fade: fade)?.value
    }

    private func beginYield(to reason: PauseReason) -> Bool {
        switch state {
        case .idle, .failed, .noVoice:
            return false
        case .paused(let current):
            // A sleep during a take keeps the take's reason, so Now Playing stays with the app the take paused.
            if !current.yieldsNowPlaying || reason.yieldsNowPlaying { state = .paused(reason) }
            return false
        case .preparing, .reading, .waiting:
            state = .paused(reason)
            return true
        }
    }

    func mediaStartedPlaying() {
        endPreviewNow()
        switch state {
        case .paused:
            state = .paused(.media)
        case .preparing, .reading, .waiting:
            yieldNow(to: .media)
        case .idle, .failed, .noVoice:
            return
        }
    }

    func entryRemoved(_ entryID: String) {
        guard item?.entryID == entryID else { return }
        Task { await stop() }
    }

    func terminate() {
        previewTask?.cancel()
        previewTask = nil
        previewSession = nil
        previewing = nil
        generation += 1
        eventsTask?.cancel()
        eventsTask = nil
        system?.nowPlaying.withdraw()
        system?.sink.stop()
        session = nil
        state = .idle
        item = nil
        plan = nil
        readingAnchors = []
        endFollowing()
        sentenceStarted = false
    }

    func refreshVoices() {
        environment.refreshVoices()
        voicesRevision += 1
    }

    // MARK: - Highlight and following

    func highlights(entryID: String, paneMode: AppModel.TranscriptPaneMode) -> ReadingHighlight? {
        guard paneMode == .transcript, let item, item.entryID == entryID else { return nil }
        switch item.source {
        case .transcript, .translation: break
        case .summary: return nil
        }
        return ReadingHighlight(entryID: entryID, anchors: readingAnchors)
    }

    /// One observable cell per segment, so a sentence change wakes the cards that gain or lose the highlight and no others.
    func highlightSlot(forSegment id: Int) -> ReadingHighlightSlot {
        if let slot = highlightSlots[id] { return slot }
        let slot = ReadingHighlightSlot(part: publishedParts[id])
        highlightSlots[id] = slot
        return slot
    }

    private func publishHighlight() {
        var next: [Int: ReadingHighlight.Part] = [:]
        if let item, item.source != .summary, let highlight = ReadingHighlight(entryID: item.entryID, anchors: readingAnchors) {
            next = highlight.parts
        }
        let changed = Set(publishedParts.keys).union(next.keys)
        publishedParts = next
        for id in changed {
            guard let slot = highlightSlots[id], slot.part != next[id] else { continue }
            slot.part = next[id]
        }
    }

    func userScrolled() {
        guard item != nil, isFollowing else { return }
        isFollowing = false
    }

    func requestReveal() {
        guard item != nil else { return }
        isFollowing = true
        revealPending = true
        revealToken += 1
    }

    func consumeReveal() {
        revealPending = false
    }

    /// Test mode: scrolls the transcript on request, as the user or as the app would.
    struct ScrollRequest: Equatable {
        enum Destination: Equatable { case top, bottom }
        let id: Int
        let destination: Destination
        let asUser: Bool
    }

    private(set) var scrollRequest: ScrollRequest?

    func requestScroll(to destination: ScrollRequest.Destination, asUser: Bool) {
        scrollRequest = ScrollRequest(id: (scrollRequest?.id ?? 0) + 1, destination: destination, asUser: asUser)
    }

    var currentHighlight: ReadingHighlight? {
        guard let item, item.source != .summary else { return nil }
        return ReadingHighlight(entryID: item.entryID, anchors: readingAnchors)
    }

    /// A display-mode swap replaces the scroll view in place: its hide and its replacement's show leave following alone, in either order.
    func layoutWillSwap() {
        guard viewedEntryKey != nil else { return }
        layoutSwapEvents = 2
    }

    /// Arriving at an entry the user was not watching leaves following off, so coming back never jumps; an Open in flight keeps it.
    func transcriptViewShown(entryKey: String) {
        if layoutSwapEvents > 0 {
            if viewedEntryKey == entryKey {
                layoutSwapEvents -= 1
                return
            }
            layoutSwapEvents = 0
        }
        guard viewedEntryKey != entryKey else { return }
        viewedEntryKey = entryKey
        if !revealPending, isFollowing { isFollowing = false }
    }

    func transcriptViewHidden() {
        if layoutSwapEvents > 0 {
            layoutSwapEvents -= 1
            return
        }
        viewedEntryKey = nil
    }

    private func endFollowing() {
        isFollowing = false
        revealPending = false
    }

    // MARK: - Voices

    private(set) var voicesRevision = 0

    var appleInventory: AppleVoiceInventory {
        _ = voicesRevision
        var inventory = environment.appleVoices()
        inventory.installedPacks = environment.neuralVoices.installedPacks()
        return inventory
    }

    private func renderer(for voice: VoiceID, preview: Bool = false) -> (any SpeechRenderer)? {
        if case .neural = voice.kind { return environment.neuralVoices.renderer(voice) }
        return preview ? (environment.previewRenderer ?? environment.renderer)() : environment.renderer()
    }
    var personalVoiceStatus: PersonalVoiceStatus { environment.personalVoiceStatus() }

    func requestPersonalVoice() async -> PersonalVoiceStatus {
        await environment.requestPersonalVoice()
    }

    func openURL(_ url: URL) -> Bool {
        environment.openURL(url)
    }

    func present(_ prompt: VoicePrompt) {
        voicePrompt = prompt
    }

    func dismissVoicePrompt() {
        voicePrompt = nil
        guard case .noVoice = state else { return }
        state = .idle
        item = nil
        plan = nil
    }

    func declareNoVoice(_ plan: Plan, prompt: VoicePrompt) async {
        await stop()
        item = Item(
            entryID: plan.entryID, source: plan.source, title: plan.title, language: plan.language,
            voice: plan.voice, unitIndex: 0, unitCount: plan.units.count
        )
        state = .noVoice(plan.language)
        voicePrompt = prompt
    }

    func failureMessage(named name: String) -> String {
        let shown = name.isEmpty ? String(localized: "the built-in voice") : name
        return String(localized: "Couldn't continue with \(shown).")
    }

    func failedSegmentID() -> Int? {
        guard case .failed = state, let plan, let item, plan.units.indices.contains(item.unitIndex) else { return nil }
        return plan.units[item.unitIndex].anchors.lazy.compactMap { anchored -> Int? in
            switch anchored.anchor {
            case .segment(let id), .translation(let id): id
            default: nil
            }
        }.first
    }

    private func endPreviewNow() {
        previewTask?.cancel()
        previewTask = nil
        previewing = nil
        guard let ending = previewSession else { return }
        previewSession = nil
        system?.sink.pause(fade: false)
        Task { await ending.stop() }
    }

    /// Pauses a running reading, then plays one fixed sentence in `voice` on the shared output.
    @discardableResult
    func preview(_ voice: VoiceID, language: String, text: String? = nil) async -> Bool {
        guard blockedProvider() == nil else { return false }
        await stopPreview()
        switch state {
        case .preparing, .reading, .waiting: await yield(to: .user, fade: true)
        default: break
        }
        if case .neural = voice.kind { await session?.yieldEngine(toPreviewOf: voice) }
        guard blockedProvider() == nil else { return false }
        pausePlayers()
        let sink: any ReadAloudOutputSink
        do {
            sink = try ensureSystem().sink
        } catch {
            ParolaLog.error(.readAloud, "the preview output could not be created", [.error: .error(error)])
            return false
        }
        let unit = ReadingUnit(
            id: 0, text: text ?? ReadAloudVoices.sampleSentence(for: language), anchors: [], language: language, pauseAfter: 0
        )
        let previewRenderer: any SpeechRenderer
        var gainDB = VoiceCatalog.gainDB(for: voice)
        if let live = renderer(for: voice, preview: true) {
            previewRenderer = live
        } else if case .neural = voice.kind,
                  let pack = VoiceCatalog.pack(for: voice), pack.hasRenderer,
                  let clip = VoicePreviews.clip(for: voice, language: language) {
            previewRenderer = PreviewClipRenderer(url: clip.url, engine: pack.engine)
            gainDB = 0
        } else {
            return false
        }
        let made = ReadAloudSession(
            units: [unit], renderer: previewRenderer, voice: voice,
            language: language, sink: sink, clock: environment.clock, gainDB: gainDB
        )
        previewSession = made
        previewing = voice
        let events = made.events
        previewTask = Task { [weak self] in
            for await event in events {
                switch event {
                case .finished, .failed, .interrupted:
                    guard let self, self.previewSession === made else { return }
                    self.previewSession = nil
                    self.previewing = nil
                    if case .interrupted = event { await made.stop() }
                    return
                default:
                    continue
                }
            }
        }
        await made.setSpeed(speed)
        await made.play()
        return true
    }

    func stopPreview() async {
        previewTask?.cancel()
        previewTask = nil
        previewing = nil
        guard let ending = previewSession else { return }
        previewSession = nil
        await ending.stop()
    }

    var neuralVoices: NeuralVoices { environment.neuralVoices }

    func setPending(_ voice: VoiceID, forLanguage key: String) {
        pendingVoices[key] = voice
    }

    func clearPending(_ key: String) {
        pendingVoices[key] = nil
    }

    var mockVoice: MockVoiceSettings? { environment.mockVoice }
    var nowPlayingPublisher: (any NowPlayingPublishing)? { system?.nowPlaying }
    var outputSink: (any ReadAloudOutputSink)? { system?.sink }

    /// Test mode: tells a sandbox's reader what the Mac told it, on the reader's own centre; never on the real workspace one.
    func postSystemEvent(_ name: Notification.Name) {
        let center = environment.systemNotifications()
        guard center !== NSWorkspace.shared.notificationCenter else { return }
        center.post(name: name, object: nil)
    }

    // MARK: - Session

    private func ensureSystem() throws -> (sink: any ReadAloudOutputSink, nowPlaying: any NowPlayingPublishing) {
        if let system { return system }
        let sink = try environment.sink()
        let nowPlaying = environment.nowPlaying()
        nowPlaying.onCommand = { [weak self] command in
            self?.handle(command) ?? .noActionableNowPlayingItem
        }
        let made = (sink: sink, nowPlaying: nowPlaying)
        system = made
        observeSystemEvents()
        return made
    }

    private func consume(_ events: AsyncStream<ReadAloudSessionEvent>, generation mine: Int) {
        eventsTask?.cancel()
        eventsTask = Task { [weak self] in
            for await event in events {
                guard !Task.isCancelled else { return }
                self?.handle(event, generation: mine)
            }
        }
    }

    func handle(_ event: ReadAloudSessionEvent, generation mine: Int) {
        guard mine == generation else { return }
        switch event {
        case .unitStarted(let index, let anchors):
            sentenceStarted = true
            item?.unitIndex = index
            if let queued = queuedVoice, index >= queued.fromUnit {
                queuedVoice = nil
                item?.voice = queued.voice
                item?.voiceName = queued.name
                activeEngine = queued.engine
                plan?.voice = queued.voice
                adoptSpeed()
            }
            readingAnchors = anchors
            switch state {
            case .preparing, .waiting: state = .reading
            default: refreshNowPlaying()
            }
        case .waiting:
            if isRunning { state = .waiting(.slow) }
        case .interrupted:
            if isRunning { state = .paused(.outputChanged) }
        case .finished:
            ParolaLog.info(.readAloud, "reading finished")
            finishReading()
        case .failed(_, let unit):
            ParolaLog.error(.readAloud, "the reading failed")
            item?.unitIndex = unit
            readingAnchors = []
            session = nil
            hasPlayed = false
            sentenceStarted = false
            state = .failed(failureMessage(named: item?.voiceName ?? ""))
        }
    }

    private func adoptSpeed() {
        applySpeed()
        guard let session else { return }
        let inUse = speed
        Task { await session.setSpeed(inUse) }
    }

    private var isRunning: Bool {
        switch state {
        case .preparing, .reading, .waiting: true
        default: false
        }
    }

    private func finishReading() {
        generation += 1
        eventsTask?.cancel()
        eventsTask = nil
        session = nil
        hasPlayed = false
        plan = nil
        item = nil
        readingAnchors = []
        endFollowing()
        sentenceStarted = false
        state = .idle
        applySpeed()
    }

    private func tearDownSession() {
        eventsTask?.cancel()
        eventsTask = nil
        hasPlayed = false
    }

    private func tearDown(_ ended: ReadAloudSession) async {
        if session === ended { session = nil }
        hasPlayed = false
        await ended.stop()
    }

    private func pausePlayers() {
        for player in playersProvider() where player.isPlaying() {
            player.pause()
        }
    }

    // MARK: - Now Playing

    private func stateChanged() {
        refreshNowPlaying()
        updateActivity()
    }

    var activityHeld: Bool { activityToken != nil }

    private func updateActivity() {
        let wanted = state.holdsActivity
        if wanted, activityToken == nil {
            activityToken = environment.activity.begin()
        } else if !wanted, let token = activityToken {
            activityToken = nil
            environment.activity.end(token)
        }
    }

    private func refreshNowPlaying() {
        guard let nowPlaying = system?.nowPlaying else { return }
        guard let item, publishes else {
            nowPlaying.withdraw()
            return
        }
        let playing: Bool
        switch state {
        case .preparing, .reading: playing = true
        default: playing = false
        }
        nowPlaying.publish(
            title: "\(Self.label(of: item.source)) · \(item.title)",
            unitIndex: item.unitIndex,
            unitCount: item.unitCount,
            isPlaying: playing
        )
    }

    private var publishes: Bool {
        switch state {
        case .preparing, .reading, .waiting: true
        case .paused(let reason): !reason.yieldsNowPlaying
        case .idle, .failed, .noVoice: false
        }
    }

    static func label(of source: ReadingSource) -> String {
        switch source {
        case .transcript: String(localized: "Transcript")
        case .summary: String(localized: "Summary")
        case .translation: String(localized: "Translation")
        }
    }

    var nowPlayingRefused: Bool { blockedProvider() != nil || isInRefusalWindow }

    func handle(_ command: NowPlayingCommand) -> MPRemoteCommandHandlerStatus {
        guard item != nil else { return .noActionableNowPlayingItem }
        switch command {
        case .pause:
            Task { await pause() }
            return .success
        case .play:
            switch state {
            case .preparing, .reading: return .success
            default: return startRemote { await self.resume() }
            }
        case .toggle:
            switch state {
            case .preparing, .reading:
                Task { await pause() }
                return .success
            default:
                return startRemote { await self.resume() }
            }
        case .next:
            return startRemote { await self.skip(by: 1) }
        case .previous:
            return startRemote { await self.skip(by: -1) }
        }
    }

    private func startRemote(_ action: @escaping @MainActor () async -> some Any) -> MPRemoteCommandHandlerStatus {
        guard !nowPlayingRefused else { return .commandFailed }
        Task { _ = await action() }
        return .success
    }

    // MARK: - System events

    private func observeSystemEvents() {
        let center = environment.systemNotifications()
        add(NSWorkspace.willSleepNotification, on: center) { [weak self] in self?.yieldNow(to: .sleep) }
        add(NSWorkspace.sessionDidResignActiveNotification, on: center) { [weak self] in
            self?.yieldNow(to: .sessionInactive)
        }
    }

    private func observeVoiceChanges() {
        let center = environment.appNotifications
        add(AVSpeechSynthesizer.availableVoicesDidChangeNotification, on: center) { [weak self] in
            self?.refreshVoices()
        }
        add(NSApplication.didBecomeActiveNotification, on: center) { [weak self] in self?.refreshVoices() }
    }

    private func add(_ name: Notification.Name, on center: NotificationCenter, _ action: @escaping @MainActor () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        }
        observers.append((center, token))
    }
}

extension ReadAloudController.State {
    var name: String {
        switch self {
        case .idle: "idle"
        case .preparing: "preparing"
        case .reading: "reading"
        case .paused: "paused"
        case .waiting: "waiting"
        case .failed: "failed"
        case .noVoice: "noVoice"
        }
    }

    var holdsActivity: Bool {
        switch self {
        case .preparing, .reading: true
        default: false
        }
    }

    var pauseReason: ReadAloudController.PauseReason? {
        if case .paused(let reason) = self { return reason }
        return nil
    }
}
