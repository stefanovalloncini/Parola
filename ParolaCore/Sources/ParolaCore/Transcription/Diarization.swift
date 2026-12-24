import Foundation
import os
@preconcurrency import WhisperKit
@preconcurrency import SpeakerKit

/// Brings the models for a finished file's speakers to disk, or returns at once when they are there. `onActivity` is called as bytes land.
public typealias SpeakerModelFetch = @Sendable (_ onActivity: @escaping @Sendable () -> Void) async throws -> Void

/// Loads SpeakerKit, runs diarization on an audio file, and labels a transcript's segments
/// with speaker IDs. Invoked by ``TranscriptionSession`` when diarization is requested.
actor DiarizationService {
    /// Builds SpeakerKit on the models folder, calling `onActivity` as the models come down.
    typealias KitLoader = @Sendable (_ downloadBase: URL, _ onActivity: @escaping @Sendable () -> Void) async throws -> SpeakerKit

    private let store: ModelStore
    private let loadKit: KitLoader
    private var fetchModels: SpeakerModelFetch
    private var fetchesAhead = false
    private var speakerKit: SpeakerKit?
    private var kitLoad: Task<SpeakerKit, any Error>?
    private let loadActivity = LoadActivity()
    private(set) var running = 0
    private var unloadsWhenIdle = false
    private(set) var unloadCount = 0

    init(store: ModelStore = .shared) {
        self.init(store: store, fetchModels: Self.fetch(into: store), loadKit: Self.loadSpeakerKit)
    }

    private static func fetch(into store: ModelStore, report: @escaping @Sendable (Double) -> Void = { _ in }) -> SpeakerModelFetch {
        { onActivity in
            guard !store.isInstalled(.file) else { return }
            try await store.download(.file) { fraction in
                onActivity()
                report(fraction)
            }
        }
    }

    func reportDownload(to report: @escaping @Sendable (Double) -> Void) {
        fetchModels = Self.fetch(into: store, report: report)
    }

    init(store: ModelStore, fetchModels: @escaping SpeakerModelFetch = { _ in }, loadKit: @escaping KitLoader) {
        self.store = store
        self.fetchModels = fetchModels
        self.loadKit = loadKit
    }

    func useFetch(ahead: Bool, _ fetch: @escaping SpeakerModelFetch) {
        fetchesAhead = ahead
        fetchModels = fetch
    }

    /// Starts bringing the models down for a run that needs them at its end. Nil when they are here, may not be fetched, or nobody
    /// asked for it. A run that is cancelled leaves the download to finish.
    func fetchAhead() -> Task<Void, any Error>? {
        guard fetchesAhead, !store.isInstalled(.file), (try? store.checkDownload(of: .file)) != nil else { return nil }
        let fetchModels = fetchModels, activity = loadActivity
        return Task { try await fetchModels { activity.fire() } }
    }

    /// `onActivity` fires whenever the step moves on: a download, the decode, each stretch the diarizer finishes. `models` is what
    /// `fetchAhead` began for this run.
    func diarize(
        transcript: Transcript,
        audioURL: URL,
        numberOfSpeakers: Int? = nil,
        models: Task<Void, any Error>? = nil,
        onActivity: @escaping @Sendable () -> Void = {}
    ) async throws -> Transcript {
        guard !transcript.segments.isEmpty else { return transcript }
        running += 1
        let result: Result<Transcript, any Error>
        do {
            if let models { try await wait(for: models, onActivity: onActivity) }
            result = .success(try await labelled(
                transcript, audioURL: audioURL, numberOfSpeakers: numberOfSpeakers, onActivity: onActivity
            ))
        } catch {
            result = .failure(error)
        }
        running -= 1
        if running == 0, unloadsWhenIdle { await unload() }
        return try result.get()
    }

    private func wait(for models: Task<Void, any Error>, onActivity: @escaping @Sendable () -> Void) async throws {
        let listener = loadActivity.add(onActivity)
        defer { loadActivity.remove(listener) }
        try await models.valueUnlessCancelled()
    }

    private func labelled(
        _ transcript: Transcript,
        audioURL: URL,
        numberOfSpeakers: Int?,
        onActivity: @escaping @Sendable () -> Void
    ) async throws -> Transcript {
        let kit = try await residentKit(onActivity: onActivity)
        onActivity()

        let audioArray: [Float]
        do {
            // Detached: the synchronous decode would otherwise pin a cooperative-pool thread for the whole file.
            let path = audioURL.path
            audioArray = try await Task.detached(priority: .userInitiated) {
                try AudioProcessor.loadAudioAsFloatArray(fromPath: path)
            }.value
        } catch {
            throw ParolaError.audioLoadFailed(audioURL, underlying: error.localizedDescription)
        }
        onActivity()

        let result: DiarizationResult
        do {
            result = try await kit.diarize(
                audioArray: audioArray,
                options: PyannoteDiarizationOptions(numberOfSpeakers: numberOfSpeakers),
                progressCallback: { _ in onActivity() }
            )
        } catch {
            if isCancellation(error) { throw CancellationError() }
            ParolaLog.error(.models, "speaker detection gave up", [.error: .error(error)])
            throw EngineFailure.wrapping(error, engine: ModelStore.speakerDetectionName, step: .detectingSpeakers)
        }

        return Self.merge(transcript: transcript, diarization: result, isCountGiven: numberOfSpeakers != nil)
    }

    /// One load at a time: a diarization that starts while SpeakerKit loads waits on that load and hears it move on.
    private func residentKit(onActivity: @escaping @Sendable () -> Void) async throws -> SpeakerKit {
        if let speakerKit { return speakerKit }
        let listener = loadActivity.add(onActivity)
        defer { loadActivity.remove(listener) }
        while true {
            if let speakerKit { return speakerKit }
            let load = try kitLoad ?? startKitLoad()
            do {
                let kit = try await withTaskCancellationHandler { try await load.value } onCancel: { load.cancel() }
                if kitLoad == load {
                    kitLoad = nil
                    speakerKit = kit
                }
                return kit
            } catch {
                if kitLoad == load { kitLoad = nil }
                // Another waiter's cancel stopped the load; this one still wants the kit.
                if load.isCancelled, !Task.isCancelled { continue }
                if isCancellation(error) { throw CancellationError() }
                ParolaLog.error(.models, "the speaker models failed to load", [.error: .error(error)])
                // A file that went bad since the download is marked, so the next run fetches it again.
                if !(error is ParolaError) { try? store.recheck(.file) }
                throw Self.loadFailure(error)
            }
        }
    }

    /// The models are fetched by the first run that needs them, so a load can also fail for want of a network or of room.
    static func loadFailure(_ error: any Error) -> any Error {
        if case ParolaError.modelDownloadFailed(_, let underlying) = error {
            return ParolaError.modelDownloadFailed(ModelStore.speakerDetectionName, underlying: underlying)
        }
        let reason = ModelDownloadFailure.reason(for: error)
        if [FixedFailureText.downloadOffline, FixedFailureText.downloadDiskFull, FixedFailureText.downloadIntercepted].contains(reason) {
            return ParolaError.modelDownloadFailed(ModelStore.speakerDetectionName, underlying: reason)
        }
        return EngineFailure.wrapping(error, engine: ModelStore.speakerDetectionName, step: .loadingSpeakers)
    }

    private func startKitLoad() throws -> Task<SpeakerKit, any Error> {
        try store.checkDownload(of: .file)
        let fetchModels = fetchModels, loadKit = loadKit, directory = store.directory, activity = loadActivity
        let load = Task {
            try await fetchModels { activity.fire() }
            return try await loadKit(directory) { activity.fire() }
        }
        kitLoad = load
        return load
    }

    /// With no download base SpeakerKit's Hub falls back to ~/Documents/huggingface, and reading it raises the Documents privacy prompt.
    /// Its files are there by now, so it never fetches one itself.
    static func speakerKitConfig(downloadBase: URL, diarizer: SpeakerKitDiarizer? = nil) -> PyannoteConfig {
        PyannoteConfig(
            downloadBase: downloadBase.path,
            download: false,
            verbose: false,
            logLevel: .none,
            diarizer: diarizer
        )
    }

    static func loadSpeakerKit(downloadBase: URL, onActivity: @escaping @Sendable () -> Void) async throws -> SpeakerKit {
        let diarizer = SpeakerKitDiarizer.pyannote(config: speakerKitConfig(downloadBase: downloadBase))
        // Not @Sendable: SpeakerKitDiarizer and its ModelManager base both declare this download, one per closure kind.
        let onProgress: (Progress) -> Void = { _ in onActivity() }
        try await diarizer.downloadModels(progressCallback: onProgress)
        return try await SpeakerKit(speakerKitConfig(downloadBase: downloadBase, diarizer: diarizer))
    }

    /// Put off while a diarization runs, since SpeakerKit unloaded under one breaks it, and done as the last one ends.
    func unload() async {
        guard running == 0 else {
            unloadsWhenIdle = true
            return
        }
        unloadsWhenIdle = false
        unloadCount += 1
        let kit = speakerKit
        speakerKit = nil
        await kit?.unloadModels()
    }

    /// Puts the voices SpeakerKit heard on the transcript's lines, cutting a line where the voice changes. A line's first part keeps
    /// its id. With `isCountGiven`, somebody heard for a moment is a speaker too.
    static func merge(transcript: Transcript, diarization: DiarizationResult, isCountGiven: Bool = false) -> Transcript {
        var out = transcript
        out.speakerModelName = ModelStore.speakerKitModelName
        let voices = HeardVoices(diarization.segments, foldsBrief: !isCountGiven)
        guard !voices.isEmpty else { return out }
        let lines = transcript.segments.map { CuttableLine($0, near: voices) }
        let named = SpeakerNaming.voices(of: lines.flatMap(\.units), among: voices)
        var nextID = (transcript.segments.map(\.id).max() ?? -1) + 1
        var parts: [TranscriptSegment] = []
        parts.reserveCapacity(lines.count)
        var place = 0
        for line in lines {
            let labels = named[place..<(place + line.units.count)].map { label(for: voices.numbers[$0]) }
            place += line.units.count
            parts.append(contentsOf: line.parts(labels: labels, nextID: &nextID))
        }
        out.segments = numberedByAppearance(parts)
        return out
    }

    /// The first voice of the transcript is Speaker 1: the diarizer also numbers voices that no line went to.
    static func numberedByAppearance(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        var numbers: [String: String] = [:]
        func number(_ label: String?) -> String? {
            guard let label, label != unknownSpeaker else { return label }
            if let known = numbers[label] { return known }
            let next = "Speaker \(numbers.count + 1)"
            numbers[label] = next
            return next
        }
        return segments.map { segment in
            var segment = segment
            segment.speaker = number(segment.speaker)
            segment.words = segment.words?.map { word in
                var word = word
                word.speaker = number(word.speaker)
                return word
            }
            return segment
        }
    }

    private static let unknownSpeaker = "Unknown"

    /// Space-joins word tokens but keeps a leading-apostrophe elision tail attached: WhisperKit splits "l'altro" into ["l", "'altro"], which a plain join would space out to "l 'altro".
    static func joinWordTexts(_ words: [String]) -> String {
        var text = ""
        for word in words {
            if text.isEmpty || word.first == "'" || word.first == "\u{2019}" {
                text += word
            } else {
                text += " " + word
            }
        }
        return text
    }

    private static func label(for number: Int?) -> String {
        number.map { "Speaker \($0 + 1)" } ?? unknownSpeaker
    }
}

/// Every diarization waiting on a SpeakerKit load, told each time the load moves on.
private final class LoadActivity: Sendable {
    private let listeners = OSAllocatedUnfairLock(initialState: [UUID: @Sendable () -> Void]())

    func add(_ listener: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        listeners.withLock { $0[id] = listener }
        return id
    }

    func remove(_ id: UUID) {
        listeners.withLock { $0[id] = nil }
    }

    func fire() {
        for listener in listeners.withLock({ Array($0.values) }) { listener() }
    }
}
