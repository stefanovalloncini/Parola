import Foundation

/// Transcribes a file on the online service its options name: the audio goes up in parts, one at a time, and comes
/// back as one transcript in file time. Nothing is kept unless every part answers.
struct CloudTranscriber: Transcriber {
    static let engineID = EngineID.cloud
    static let capabilities = EngineCapabilities.cloudDefaults

    let transport: any CloudHTTPTransport
    let clock: any Clock<Duration>

    init(transport: any CloudHTTPTransport = URLSessionCloudTransport(), clock: any Clock<Duration> = ContinuousClock()) {
        self.transport = transport
        self.clock = clock
    }

    func load(model: String) async throws {}
    func unload() async {}
    func loadedModelName() async -> String? { nil }

    func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
        guard let target = options.cloud else {
            throw ParolaError.transcriptionFailed("No online service was named for this run.")
        }
        let service = target.service
        handlers.onStage?(.preparingAudio)
        let key = try await target.key()
        if key == nil, !service.isCustomEndpoint {
            ParolaLog.notice(.models, "online transcription has no key", [.engine: .safe(Self.engineID)])
            throw CloudTranscriptionError.missingKey(service: service.name)
        }
        let folder = try ConvertScratch.make()
        defer { try? FileManager.default.removeItem(at: folder) }
        let parts: [CloudAudioParts.Part]
        do {
            parts = try CloudAudioParts.write(
                url, longestSeconds: CloudAudioParts.longestPart(uploadLimitBytes: service.uploadLimitBytes),
                uploadLimitBytes: service.uploadLimitBytes, into: folder
            )
        } catch CloudAudioPartsError.tooLarge {
            throw CloudTranscriptionError.partTooLarge(service: service.name)
        }
        handlers.onPreparing?(1)
        handlers.onStage?(.transcribing)
        ParolaLog.info(.models, "online transcription sends the audio in parts", [.count: .int(parts.count)])

        let client = CloudTranscriptionClient(service: service, apiKey: key, transport: transport, clock: clock)
        let asked = CloudTranscriptionClient.Asked(
            language: options.task == .translate ? nil : options.language,
            prompt: options.initialPrompt,
            translates: options.task == .translate,
            wantsWords: options.wordTimestamps
        )
        var segments: [TranscriptSegment] = []
        var heard: [String: Double] = [:]
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            let answer = try await client.transcribe(part.url, seconds: part.seconds, asked, part: index + 1, of: parts.count)
            try Task.checkCancellation()
            let before = segments.count
            for segment in answer.segments {
                segments.append(Self.shifted(segment, by: part.start, id: segments.count))
            }
            handlers.onLines?(segments[before...].map { LiveLine(start: $0.start, text: $0.text) })
            if let language = answer.language { heard[language, default: 0] += part.seconds }
            handlers.onProgress?(part.start + part.seconds)
            if let onPartial = handlers.onPartial {
                onPartial(StreamingText.tail(of: ScriptSpacing.joined(segments.map(\.text)), maxChars: 2000))
            }
        }
        let language: String
        let detection: LanguageDetection?
        if options.task == .translate {
            language = "en"
            detection = nil
        } else if let asked = options.language {
            language = asked
            detection = nil
        } else if let most = heard.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) })?.key {
            language = most
            detection = .detected(most)
        } else {
            language = "en"
            detection = .assumed("en")
        }
        var transcript = Transcript(
            segments: segments,
            language: language,
            modelName: service.transcriptModelName,
            sourceURL: url,
            languageDetection: detection
        )
        // A service told the language answers with it, whatever was spoken.
        if options.language != nil { transcript.isLanguageConfirmed = false }
        return transcript
    }

    private static func shifted(_ segment: TranscriptSegment, by offset: Double, id: Int) -> TranscriptSegment {
        var moved = segment
        moved.id = id
        moved.start += offset
        moved.end += offset
        moved.words = segment.words?.enumerated().map { index, word in
            var shifted = word
            shifted.id = "\(id)-\(index)"
            shifted.start += offset
            shifted.end += offset
            return shifted
        }
        return moved
    }
}
