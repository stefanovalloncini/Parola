import Foundation
import ParolaCore

/// One take's live transcript: the feed its captures tee into, the session that listens to it, and the lines it produced.
@MainActor
final class LiveMeetingTake {
    let takeID: Int
    let feed: LiveTakeFeed
    let model: String
    let meLabel: String
    /// A Mac take's lines become its entry at Stop; a mic take's preview only shows while it records.
    let landsLive: Bool
    var speakers: LiveMeetingSpeakers?
    var session: (any StreamingTranscriber)?
    var starter: Task<Void, Never>?
    var consumer: Task<Void, Never>?
    var labels: Task<Void, Never>?
    var labelQueue: AsyncStream<TranscriptSegment>.Continuation?
    private(set) var segments: [TranscriptSegment] = []
    /// The names given during the take, keyed by the label the take gave the speaker.
    private(set) var names: [String: LiveSpeakerName] = [:]
    /// The lines under their names, kept up as lines come in rather than remade on each partial.
    private(set) var shownSegments: [TranscriptSegment] = []
    var partial = ""
    var failed = false
    var isStopping = false
    var stopTask: Task<Void, Never>?

    init(takeID: Int, feed: LiveTakeFeed, model: String, meLabel: String, landsLive: Bool = true) {
        self.takeID = takeID
        self.feed = feed
        self.model = model
        self.meLabel = meLabel
        self.landsLive = landsLive
    }

    var engine: EngineID { ModelCatalog.variant(id: model)?.engineID ?? .whisperKit }

    var droppedAudio: Bool { feed.droppedAudio || session?.backlog.droppedAudio == true }

    func append(_ segment: TranscriptSegment) {
        segments.append(segment)
        shownSegments.append(shown(segment))
    }

    /// A late label for a line that had none.
    func label(lineAt index: Int, as label: String) {
        segments[index] = AppModel.relabelled(segments[index], as: label)
        shownSegments[index] = shown(segments[index])
    }

    /// Naming a speaker back to its own label clears the name.
    func rename(_ labels: [String], to given: LiveSpeakerName) {
        for label in labels { names[label] = given.name == label && given.personID == nil ? nil : given }
        shownSegments = segments.map(shown)
    }

    private func shown(_ segment: TranscriptSegment) -> TranscriptSegment {
        guard let label = segment.speaker, let given = names[label] else { return segment }
        return AppModel.relabelled(segment, as: given.name)
    }
}

struct LiveSpeakerName: Equatable, Sendable {
    var name: String
    var personID: UUID?
}

extension AppModel {
    static let liveBehindAfter: Double = 20
    static let liveCaughtUpBelow: Double = 5
    static let liveStopWait: Duration = .seconds(15)

    var liveTextChoice: LiveTextModelChoice {
        ModelCatalog.liveTextModel(
            picked: settings.liveTextModelRaw, transcriptionModel: settings.selectedModel, language: settings.selectedLanguage,
            translatesToEnglish: settings.liveCaptionsTranslation == .whisperEnglish, isInstalled: modelResidency.isInstalled
        )
    }

    var liveTextModel: String { liveTextChoice.model }

    func liveTextUnavailableReason(for model: String) -> String? {
        if liveTranscriberOverride != nil || MockStreamingTranscriberRegistry.shared.resolve() != nil { return nil }
        if mode == .normal, modelResidency.isInstalled(model) { return nil }
        return String(localized: "\(Self.modelLabel(model)) isn't on this Mac.")
    }

    /// Before the Mac capture starts: a Mac take gets a feed on its tee, or the reason it has no live text.
    func prepareLiveMeeting(on source: any LiveAudioSource, take: TakeContext) async {
        cancelLiveMeeting()
        if liveMeeting?.isStopping == true { liveMeeting = nil }
        guard settings.meetingLiveTranscript, !take.savesAudioOnly else { return }
        let model = liveTextModel
        if let reason = liveTextUnavailableReason(for: model) {
            updateSession(of: take.id) { $0.liveTextNote = .unavailable(reason) }
            return
        }
        let live = LiveMeetingTake(takeID: take.id, feed: LiveTakeFeed(), model: model, meLabel: meetingMeLabel)
        liveMeeting = live
        await source.setTee(live.feed.mac)
    }

    /// Once the take's capture is adopted: the session starts on its own task and never holds up, fails or cancels the take.
    func startLiveText(take: TakeContext) {
        guard let live = liveMeeting, live.takeID == take.id else { return }
        beginLiveText()
        updateSession(of: take.id) {
            if live.landsLive { $0.hasLiveText = true } else { $0.livePreview = true }
            $0.liveTextNote = .loading
        }
        let options = makeOptions(task: .transcribe, model: live.model, language: settings.selectedLanguage, source: take.source.entrySource)
        let source: CaptionSource = take.source == .microphone
            ? .microphone(deviceUID: nil)
            : take.captureTargets.sorted().first.map { .app(bundleID: $0) } ?? .systemAudio
        let labeler = live.landsLive ? liveSpeakerLabeler() : nil
        live.starter = Task { [weak self] in
            guard let self else { return }
            let session = liveTranscriberOverride?(live.feed)
                ?? StreamingTranscriberFactory.make(feed: live.feed, source: source, model: live.model)
            live.session = session
            if live.landsLive { live.speakers = LiveMeetingSpeakers(feed: live.feed, meLabel: live.meLabel, labeler: labeler) }
            do {
                let events = try await session.start(options: options, speakerLabeler: nil, downloadProgress: nil)
                guard liveMeeting === live, !Task.isCancelled else {
                    await session.cancel()
                    return
                }
                updateSession(of: take.id) { if $0.liveTextNote == .loading { $0.liveTextNote = nil } }
                startLabeling(live)
                live.consumer = Task { @MainActor [weak self] in
                    for await event in events { self?.handleLiveMeetingEvent(event, live) }
                }
            } catch {
                ParolaLog.error(.streaming, "a take's live text did not start", [.error: .error(error)])
                guard liveMeeting === live, !live.isStopping else { return }
                live.failed = true
                live.feed.detach()
                updateSession(of: take.id) {
                    $0.liveBehind = false
                    guard live.landsLive else {
                        $0.liveTextNote = .stopped
                        return
                    }
                    $0.hasLiveText = false
                    $0.liveTextNote = .unavailable(String(localized: "Live text stopped."))
                }
            }
        }
    }

    private func liveSpeakerLabeler() -> (any StreamingSpeakerLabeler)? {
        guard detectsSpeakers(for: .systemAudio), IncrementalSpeakerLabeler.modelsInstalled() else { return nil }
        return IncrementalSpeakerLabeler.sharedInstalled()
    }

    private func startLabeling(_ live: LiveMeetingTake) {
        guard let speakers = live.speakers, speakers.labelsOthers else { return }
        let (queue, continuation) = AsyncStream<TranscriptSegment>.makeStream()
        live.labelQueue = continuation
        live.labels = Task { @MainActor [weak self] in
            for await segment in queue {
                guard let name = await speakers.laterLabel(for: segment) else { continue }
                self?.applyLiveLabel(name, toSegment: segment.id, in: live)
            }
        }
    }

    func handleLiveMeetingEvent(_ event: StreamingEvent, _ live: LiveMeetingTake) {
        switch event {
        case .partial(let text):
            live.partial = liveLineTidier.dropsWholeLine(text) ? "" : text
        case .confirmed(var segment):
            if let label = live.speakers?.firstLabel(for: segment) { segment = Self.relabelled(segment, as: label) }
            if liveLineTidier.tidy(segment) != nil {
                live.append(segment)
                if segment.speaker == nil { live.labelQueue?.yield(segment) }
            }
            live.partial = ""
        case .failed:
            live.failed = true
            if liveMeeting === live {
                updateSession(of: live.takeID) {
                    $0.liveTextNote = .stopped
                    $0.liveBehind = false
                }
            }
        case .voiceActivity, .warning, .finished:
            break
        }
        mirrorLiveMeeting(live)
    }

    private func applyLiveLabel(_ name: String, toSegment id: Int, in live: LiveMeetingTake) {
        guard let index = live.segments.firstIndex(where: { $0.id == id }), live.segments[index].speaker == nil else { return }
        live.label(lineAt: index, as: name)
        mirrorLiveMeeting(live)
    }

    func mirrorLiveMeeting(_ live: LiveMeetingTake) {
        guard liveMeeting === live else { return }
        let shown = live.shownSegments
        if liveSegments != shown { liveSegments = shown }
        if livePartialText != live.partial { livePartialText = live.partial }
    }

    nonisolated static func relabelled(_ segment: TranscriptSegment, as label: String) -> TranscriptSegment {
        var labelled = segment
        labelled.speaker = label
        labelled.words = segment.words?.map { word in
            var relabelled = word
            if relabelled.speaker != nil { relabelled.speaker = label }
            return relabelled
        }
        return labelled
    }

    /// Read at the take's tick, so the Stage says "behind" only past 20 s undecoded and clears it under 5.
    var activeTakeHasLiveText: Bool {
        guard let live = liveMeeting, let take = activeTake else { return false }
        return live.takeID == take.id
    }

    func sampleLiveBehind(take: TakeContext) {
        guard let live = liveMeeting, live.takeID == take.id, !live.failed, !live.isStopping, let session = live.session,
              let current = recording, current.takeID == take.id else { return }
        let undecoded = session.backlog.undecodedSeconds
        let behind = current.liveBehind ? undecoded >= Self.liveCaughtUpBelow : undecoded > Self.liveBehindAfter
        if behind != current.liveBehind { updateSession(of: take.id) { $0.liveBehind = behind } }
    }

    /// Stop: the session's own stop starts now, beside the take's prepare and fold, which never wait for it; a preview's is cancelled, leaving the Mac to the full pass.
    func beginLiveMeetingStop(of takeID: Int?) -> LiveMeetingTake? {
        guard let live = liveMeeting, live.takeID == takeID, !live.isStopping else { return nil }
        live.isStopping = true
        endLiveNaming()
        updateSession(of: takeID) {
            if $0.liveTextNote == .loading { $0.liveTextNote = nil }
            $0.liveBehind = false
        }
        guard live.landsLive else {
            cancelSession(of: live)
            return live
        }
        live.stopTask = Task { @MainActor in
            await live.starter?.value
            await live.session?.stop()
            await live.consumer?.value
            live.labelQueue?.finish()
            await live.labels?.value
        }
        return live
    }

    /// Waits for the session's final lines for at most 15 s on the model's clock; a session that is slower is cancelled and its text dropped.
    func finishLiveMeeting(_ live: LiveMeetingTake) async -> [TranscriptSegment]? {
        let stopTask = live.stopTask
        let finished = await AsyncTimeout.run(Self.liveStopWait, clock: clock) { await stopTask?.value; return true } ?? false
        if !finished {
            live.failed = true
            live.consumer?.cancel()
            live.labels?.cancel()
            let session = live.session
            Task { await session?.cancel() }
        }
        live.feed.detach()
        let usable = live.landsLive && finished && !live.failed && !live.droppedAudio && !live.segments.isEmpty
        evictLiveModelIfNeeded(live)
        return usable ? live.segments : nil
    }

    /// The take ended some way other than a live landing: its session stops without a wait and its words go.
    func abandonLiveMeeting(_ live: LiveMeetingTake) {
        cancelSession(of: live)
        releaseLiveMeeting(live)
    }

    private func cancelSession(of live: LiveMeetingTake) {
        live.starter?.cancel()
        live.consumer?.cancel()
        live.labels?.cancel()
        live.labelQueue?.finish()
        live.feed.detach()
        let session = live.session
        Task { await session?.cancel() }
    }

    func releaseLiveMeeting(_ live: LiveMeetingTake) {
        guard liveMeeting === live else { return }
        liveMeeting = nil
        endLiveNaming()
        liveSegments = []
        livePartialText = ""
    }

    /// Discard, Cancel and every other end without Stop: nothing waits for the session.
    func cancelLiveMeeting(includingStopping: Bool = false) {
        guard let live = liveMeeting, includingStopping || !live.isStopping else { return }
        liveMeeting = nil
        endLiveNaming()
        cancelSession(of: live)
        liveSegments = []
        livePartialText = ""
    }

    private func dictationUsesModel(_ id: String) -> Bool {
        settings.dictationEnabled && ModelCatalog.dictationModel(picked: dictationPickedModel, language: settings.selectedLanguage).model == id
    }

    /// A Whisper live model, or a preview's, is dropped once the session ends, since the full pass loads its own copy; dictation and Live Captions keep theirs.
    private func evictLiveModelIfNeeded(_ live: LiveMeetingTake) {
        guard live.engine == .whisperKit || !live.landsLive, !(liveCaptions?.isActive ?? false), !dictationUsesModel(live.model) else { return }
        let model = live.model
        Task { await StreamingTranscriberFactory.evict(modelName: model) }
    }
}
