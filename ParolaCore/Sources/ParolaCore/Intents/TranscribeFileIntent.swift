import AppIntents
import Foundation

public struct TranscribeFileIntent: AppIntent {
    public static let title: LocalizedStringResource = "Transcribe File"
    public static let description = IntentDescription("Transcribes an audio or video file in Parola and returns the transcript text. The model, the language and speaker detection follow Parola's settings unless you pick them here.")
    public static let openAppWhenRun: Bool = true
    #if os(iOS)
    public static let isDiscoverable: Bool = false
    #endif

    @Parameter(title: "File", supportedTypeIdentifiers: ["public.audiovisual-content"])
    public var file: IntentFile

    @Parameter(title: "Model", description: "Leave empty for the model chosen in Parola.")
    public var model: TranscriptionModelEntity?

    @Parameter(title: "Language", description: "Leave empty for the language chosen in Parola.")
    public var language: TranscriptionLanguageEntity?

    @Parameter(title: "Speaker Detection", description: "Leave empty to follow Parola's setting.")
    public var speakers: SpeakerDetectionChoice?

    @Parameter(title: "Result", default: .saveToLibrary)
    public var result: TranscribeFileResultChoice

    public static var parameterSummary: some ParameterSummary {
        Summary("Transcribe \(\.$file)") {
            \.$model
            \.$language
            \.$speakers
            \.$result
        }
    }

    public init() {}

    public init(
        file: IntentFile, model: TranscriptionModelEntity? = nil, language: TranscriptionLanguageEntity? = nil,
        speakers: SpeakerDetectionChoice? = nil, result: TranscribeFileResultChoice = .saveToLibrary
    ) {
        self.file = file
        self.model = model
        self.language = language
        self.speakers = speakers
        self.result = result
    }

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let transcribeFile = IntentPerformers.transcribeFile else {
            throw ParolaIntentError.unavailable
        }
        let request = TranscribeFileRequest(model: model, language: language, speakers: speakers, result: result)
        let source = try await Self.materialize(file)
        defer { source.stopAccess() }
        let text = try await transcribeFile(source.url, request)
        source.removeScratch()
        return .result(value: text)
    }

    /// A file this intent wrote for a Shortcut that passed data: it goes once a run has succeeded, so nothing may keep pointing at it by then.
    public static func isIntentScratch(_ url: URL) -> Bool {
        let folder = url.deletingLastPathComponent()
        return folder.lastPathComponent.hasPrefix("parola-intent-")
            && folder.deletingLastPathComponent().resolvingSymlinksInPath().path
            == FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
    }

    struct Materialized: Sendable {
        let url: URL
        let scoped: Bool
        let scratchDirectory: URL?

        func release() {
            stopAccess()
            removeScratch()
        }

        func stopAccess() {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }

        /// Only after a run succeeds: a failed run's Retry, Reveal and player still point at the file.
        func removeScratch() {
            guard let scratchDirectory else { return }
            DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: scratchDirectory) }
        }
    }

    static func materialize(_ file: IntentFile) async throws -> Materialized {
        if let url = file.fileURL {
            return Materialized(url: url, scoped: url.startAccessingSecurityScopedResource(), scratchDirectory: nil)
        }
        let data = file.data
        let filename = file.filename
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    let dir = FileManager.default.temporaryDirectory
                        .appendingPathComponent("parola-intent-\(UUID().uuidString)", isDirectory: true)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let url = dir.appendingPathComponent(filename)
                    try data.write(to: url)
                    return Materialized(url: url, scoped: false, scratchDirectory: dir)
                })
            }
        }
    }
}
