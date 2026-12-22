#if DEBUG
import Foundation
import os
import ParolaCore

/// What ParolaiOSUITests launch: a throwaway library and defaults with a few entries, and takes that never open the microphone.
enum UITestHarness {
    static let environmentKey = "PAROLA_UITEST"

    static var isActive: Bool { ProcessInfo.processInfo.environment[environmentKey] == "1" }

    @MainActor
    static func makeModel() -> AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: "uitest", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: root)
        let libraryURL = root.appending(path: "Library", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: libraryURL, withIntermediateDirectories: true)
        let suite = "app.parola.ParolaiOS.uitest"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        defaults.set(ProcessInfo.processInfo.environment["PAROLA_UITEST_ONBOARDING"] == nil, forKey: "onboardingComplete")
        defaults.set(false, forKey: "offerCrashReports")
        defaults.set(false, forKey: "generateCardMetadata")
        if let modelID = ProcessInfo.processInfo.environment["PAROLA_UITEST_MODEL"] {
            defaults.set(modelID, forKey: "selectedModel")
        }

        let model = AppModel(
            libraryURL: libraryURL, defaults: defaults,
            crashReportsDirectory: root.appending(path: "Crashes"), exportsURL: root.appending(path: "Exports")
        )
        let audio = root.appending(path: "audio", directoryHint: .isDirectory)
        model.coordinator.makeStreamingSession = { ScriptedTake(audioFolder: audio) }
        model.coordinator.requestMicrophonePermission = { true }
        model.coordinator.audioSession = SilentAudioSession()
        model.dictation.makeStreamingSession = { ScriptedTake(audioFolder: audio) }
        model.dictation.requestMicrophonePermission = { true }
        model.dictation.audioSession = SilentAudioSession()
        model.dictation.keepAlive = IdleKeepAlive()
        model.dictation.prewarm = { _ in }
        Task {
            await seed(model.library, audioFolder: audio)
            model.refreshLibrary()
        }
        return model
    }

    static let meetingTitle = "Weekly sync"
    static let dictationTitle = "Grocery list"
    static let memoTitle = "Voice memo"

    private static func seed(_ library: LibraryStore, audioFolder: URL) async {
        guard let meetingAudio = try? silentWAV(seconds: 30, named: "meeting.wav", in: audioFolder),
              let memoAudio = try? silentWAV(seconds: 5, named: "memo.wav", in: audioFolder) else { return }
        let lines: [(String, String)] = [
            ("Anna", "Good morning, let's look at the budget for the spring launch."),
            ("Marco", "The budget is fine but the printer quote came in high."),
            ("Anna", "Then we ask a second printer before Friday."),
            ("Marco", "I'll send the request today."),
        ]
        let segments = lines.enumerated().map { index, line in
            segment(id: index, start: Double(index) * 6, text: line.1, speaker: line.0)
        }
        _ = try? await library.add(
            transcript: Transcript(segments: segments, language: "en", modelName: "openai_whisper-tiny", durationSeconds: 30),
            audioSource: meetingAudio, category: .meeting, title: meetingTitle, titleSource: .user, source: .microphone
        )
        _ = try? await library.add(
            transcript: Transcript(
                segments: [segment(id: 0, start: 0, text: "Milk, eggs and coffee beans.", speaker: nil)],
                language: "en", modelName: "openai_whisper-tiny"
            ),
            audioSource: nil, category: .dictation, title: dictationTitle, titleSource: .user
        )
        _ = try? await library.add(
            transcript: Transcript(segments: [], language: "", modelName: ""),
            audioSource: memoAudio, title: memoTitle, titleSource: .user, source: .file
        )
    }

    static func segment(id: Int, start: Double, text: String, speaker: String?) -> TranscriptSegment {
        let tokens = text.split(separator: " ").map(String.init)
        let step = 4.0 / Double(max(tokens.count, 1))
        let words = tokens.enumerated().map { index, token in
            WordTiming(
                id: "\(id)_\(index)", word: token,
                start: start + Double(index) * step, end: start + Double(index + 1) * step,
                probability: 1, speaker: speaker
            )
        }
        return TranscriptSegment(id: id, start: start, end: start + 4, text: text, speaker: speaker, words: words)
    }

    static func silentWAV(seconds: Int, named name: String, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        let sampleRate: UInt32 = 16_000
        let bytes = UInt32(seconds) * sampleRate * 2
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append(36 + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(sampleRate); append(sampleRate * 2); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(bytes)
        data.append(Data(count: Int(bytes)))
        try data.write(to: url)
        return url
    }
}

private struct SilentAudioSession: RecordingAudioSessioning {
    func activate() throws {}
    func deactivate(keepingPlayback: Bool) {}
}

@MainActor
private struct IdleKeepAlive: DictationKeepAlive {
    func start() throws {}
    func stop() {}
}

/// Hears one line a moment after it starts and saves it, with silent audio, when stopped.
private final class ScriptedTake: StreamingTranscriber {
    static let line = "Testing the recorder from the smoke test."

    private struct State {
        var continuation: AsyncStream<StreamingEvent>.Continuation?
        var feeder: Task<Void, Never>?
        var isPaused = false
    }

    private let meter = LevelMeter()
    let backlog = LiveBacklog()
    private let audioFolder: URL
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(audioFolder: URL) {
        self.audioFolder = audioFolder
    }

    var levelMeter: LevelMeter { meter }

    func start(
        options: TranscriptionOptions,
        speakerLabeler: (any StreamingSpeakerLabeler)?,
        downloadProgress: (@Sendable (Double) -> Void)?
    ) async throws -> AsyncStream<StreamingEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: StreamingEvent.self)
        let feeder = Task { [meter, backlog, state] in
            var ticks = 0
            while !Task.isCancelled {
                if !state.withLock({ $0.isPaused }) {
                    meter.record(0.2 + Float(ticks % 5) * 0.1)
                    backlog.heard(1_600)
                }
                if ticks == 5 { continuation.yield(.confirmed(UITestHarness.segment(id: 0, start: 0, text: Self.line, speaker: nil))) }
                ticks += 1
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        state.withLock { $0 = State(continuation: continuation, feeder: feeder) }
        return stream
    }

    func setPaused(_ paused: Bool) async {
        state.withLock { $0.isPaused = paused }
    }

    func stop() async {
        let audio = try? UITestHarness.silentWAV(seconds: 3, named: "parola-recording-\(UUID().uuidString).wav", in: audioFolder)
        let transcript = Transcript(
            segments: [UITestHarness.segment(id: 0, start: 0, text: Self.line, speaker: nil)],
            language: "en", modelName: "uitest", sourceURL: audio, durationSeconds: 3
        )
        end(with: transcript)
    }

    func cancel() async {
        end(with: nil)
    }

    func currentModel() async -> String? { nil }

    func recordingAudioURL() async -> URL? { audioFolder.appendingPathComponent("parola-recording-uitest.wav") }

    private func end(with transcript: Transcript?) {
        let ended = state.withLock { current -> State in
            let ended = current
            current = State()
            return ended
        }
        ended.feeder?.cancel()
        if let transcript { ended.continuation?.yield(.finished(transcript)) }
        ended.continuation?.finish()
    }
}
#endif
