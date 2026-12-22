import Foundation
import ParolaCore

/// What a launch after a crash finds beside a take's audio. Each write waits for the one before it, and none comes after `close`, so nothing is left behind once the take is in the library or thrown away.
@MainActor
final class TakeCheckpoint {
    private(set) var file: URL?
    private var contents: InflightRecovery.Checkpoint
    private var lastWrite: Task<Void, Never>?
    private var isClosed = false
    private let session: any StreamingTranscriber

    init(session: any StreamingTranscriber, language: String?, modelName: String) {
        self.session = session
        contents = InflightRecovery.Checkpoint(segments: [], language: language, modelName: modelName)
    }

    func save(segments: [TranscriptSegment], markers: [TimeInterval]) {
        contents.segments = segments
        contents.takeMarkers = markers.isEmpty ? nil : markers
        write()
    }

    func saveNotes(_ notes: [TakeNote]) {
        guard notes != contents.takeNotes ?? [] else { return }
        contents.takeNotes = notes.isEmpty ? nil : notes
        write()
    }

    /// Waits until the writes so far are on disk, `audio` being the take's file once its session no longer says.
    func settle(beside audio: URL?) async {
        if file == nil, let audio {
            file = audio
            write()
        }
        await lastWrite?.value
    }

    func close() async {
        isClosed = true
        await lastWrite?.value
    }

    private func write() {
        guard !isClosed else { return }
        let earlier = lastWrite
        lastWrite = Task { [contents] in
            await earlier?.value
            if file == nil { file = await session.recordingAudioURL() }
            guard let file else { return }
            await Task.detached(priority: .utility) { InflightRecovery.writeCheckpoint(contents, for: file) }.value
        }
    }
}
