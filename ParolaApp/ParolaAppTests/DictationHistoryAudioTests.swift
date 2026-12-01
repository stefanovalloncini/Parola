import Foundation
import ParolaCore
import ParolaDictation
import ParolaSpeech
import SwiftUI
import Testing
@testable import Parola
import ParolaTestSupport

@MainActor
private final class ClipLog {
    final class Clip: DictationClip {
        var onFinish: (@MainActor () -> Void)?
        let url: URL
        private(set) var stopped = false
        init(url: URL) { self.url = url }
        func play() -> Bool { true }
        func stop() { stopped = true }
    }

    private(set) var clips: [Clip] = []

    func make(_ url: URL) -> any DictationClip {
        let clip = Clip(url: url)
        clips.append(clip)
        return clip
    }
}

@MainActor
@Suite("Dictation history audio", .serialized)
struct DictationHistoryAudioTests {
    private struct Rig {
        let model: AppModel
        let log: ClipLog
        let picker: TestFilePicker
        let withAudio: DictationRecord
        let other: DictationRecord
        let withoutAudio: DictationRecord
    }

    private static func endedAt(hour: Int, minute: Int) -> Date {
        let now = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return Calendar.current.date(from: DateComponents(year: now.year, month: now.month, day: now.day, hour: hour, minute: minute)) ?? Date()
    }

    private func makeRig() async throws -> Rig {
        let picker = TestFilePicker()
        let library = makeTempLibraryURL("history-audio")
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), filePicker: picker, libraryURL: library)
        let log = ClipLog()
        model.dictationAudio.makeClip = { log.make($0) }
        let folder = library.appendingPathComponent("Dictation History/audio", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func record(_ text: String, audio: Bool, hour: Int) throws -> DictationRecord {
            let id = UUID()
            let name = "\(id.uuidString).m4a"
            if audio { try Data("audio of \(text)".utf8).write(to: folder.appendingPathComponent(name)) }
            return DictationRecord(
                id: id, date: Self.endedAt(hour: hour, minute: 5), duration: 2, appName: "Notes", rawText: text, finalText: text,
                outcome: .inserted, audioFileName: audio ? name : nil
            )
        }
        let rig = Rig(
            model: model, log: log, picker: picker,
            withAudio: try record("Send the report to Marco by Friday, please.", audio: true, hour: 14),
            other: try record("Second one", audio: true, hour: 13),
            withoutAudio: try record("No audio kept", audio: false, hour: 12)
        )
        await model.dictationHistory.settle()
        model.dictationHistory.seed([rig.withAudio, rig.other, rig.withoutAudio])
        await model.dictationHistory.settle()
        return rig
    }

    @Test("a row's audio plays through the seam, one row at a time, and a second press stops it; a row without audio plays nothing")
    func playsOneAtATime() async throws {
        let rig = try await makeRig()
        let model = rig.model
        let system = try #require(model.nowPlayingOwner.system as? RecordingNowPlaying)

        await model.toggleDictationAudio(rig.withAudio.id)
        #expect(model.dictationAudio.playingID == rig.withAudio.id)
        #expect(rig.log.clips.last?.url.lastPathComponent == rig.withAudio.audioFileName)
        #expect(!system.isPublished, "the media keys stay where they were")

        await model.toggleDictationAudio(rig.other.id)
        #expect(rig.log.clips.first?.stopped == true)
        #expect(model.dictationAudio.playingID == rig.other.id)

        await model.toggleDictationAudio(rig.other.id)
        #expect(rig.log.clips.last?.stopped == true)
        #expect(model.dictationAudio.playingID == nil)

        await model.toggleDictationAudio(rig.withoutAudio.id)
        #expect(model.dictationAudio.playingID == nil)
        #expect(rig.log.clips.count == 2)

        await model.toggleDictationAudio(rig.withAudio.id)
        rig.log.clips.last?.onFinish?()
        #expect(model.dictationAudio.playingID == nil)
    }

    @Test("playing stops when the row is deleted, when a dictation or a take starts, and none starts during a take")
    func stopsWhenSomethingElseStarts() async throws {
        let rig = try await makeRig()
        let model = rig.model

        await model.toggleDictationAudio(rig.withAudio.id)
        model.dictationState = .listening
        #expect(model.dictationAudio.playingID == nil)
        #expect(rig.log.clips.last?.stopped == true)
        model.dictationState = .idle

        await model.toggleDictationAudio(rig.withAudio.id)
        model.installTestTake(source: .microphone, liveSource: StubSource())
        #expect(model.dictationAudio.playingID == nil)
        await model.toggleDictationAudio(rig.withAudio.id)
        #expect(model.dictationAudio.playingID == nil)
        model.endTestTake()

        await model.toggleDictationAudio(rig.withAudio.id)
        model.deleteDictations([rig.withAudio.id])
        #expect(model.dictationAudio.playingID == nil)
    }

    @Test("Read Aloud starting stops the dictation that plays")
    func readAloudStopsIt() async throws {
        let rig = try await makeRig()
        let model = rig.model
        model.transcript = Transcript(
            segments: (0..<3).map { TranscriptSegment(id: $0, start: Double($0), end: Double($0) + 1, text: "Segment number \($0) says something.") },
            language: "en",
            modelName: "stub"
        )
        model.phase = .ready

        await model.toggleDictationAudio(rig.withAudio.id)
        await model.readAloud(ReadAloudRequest(kind: .transcript))
        await waitUntil { model.readAloud.state == .reading }
        #expect(model.dictationAudio.playingID == nil)
        #expect(rig.log.clips.last?.stopped == true)
        await model.stopReading()
    }

    @Test("Export Audio… saves a copy under the date, the time and the first words")
    func exportsACopy() async throws {
        let rig = try await makeRig()
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-export-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: destination) }
        await rig.picker.queueSaveResponse(destination)

        await rig.model.exportDictationAudio(rig.withAudio.id)

        let day = Calendar.current.dateComponents([.year, .month, .day], from: rig.withAudio.date)
        let stamp = String(format: "%04ld-%02ld-%02ld", day.year ?? 0, day.month ?? 0, day.day ?? 0)
        let request = await rig.picker.saveRequests.first
        #expect(request?.suggestedName == "\(stamp) 14.05 Send the report to Marco by.m4a")
        #expect(try Data(contentsOf: destination) == Data("audio of \(rig.withAudio.finalText)".utf8))

        await rig.model.exportDictationAudio(rig.withoutAudio.id)
        #expect(await rig.picker.saveRequests.count == 1)
    }

    @Test("the exported name keeps six words, swaps characters a file name can't hold and falls back to Dictation")
    func exportName() {
        let utc = TimeZone(identifier: "UTC") ?? .current
        let date = Date(timeIntervalSince1970: 1_796_133_900)
        func name(_ text: String, ext: String = "m4a") -> String {
            AppModel.dictationAudioName(
                for: DictationRecord(date: date, duration: 1, rawText: text, finalText: text, outcome: .inserted), fileExtension: ext, timeZone: utc
            )
        }
        #expect(name("one two three four five six seven") == "2026-12-01 14.05 one two three four five six.m4a")
        #expect(name("“Notes: 1/2 done.”") == "2026-12-01 14.05 Notes- 1-2 done.m4a")
        #expect(name("") == "2026-12-01 14.05 Dictation.m4a")
        #expect(name("Hi", ext: "") == "2026-12-01 14.05 Hi")
    }

    @Test("Play Audio and Export Audio… are on a row with audio, in its menu's order, and not on one without")
    func rowOffersAudioOnlyWithAudio() {
        let record = DictationRecord(date: Date(), duration: 3, appName: "Notes", rawText: "hello", finalText: "Hello.", outcome: .inserted)
        func actions(hasAudio: Bool, playing: Bool = false) -> [String]? {
            let noop = DictationHistoryRowActions(
                copy: {}, copyOriginal: {}, insertAgain: {}, transcribeAgain: {}, cleanUpAgain: {}, saveToLibrary: {}, showInLibrary: {},
                playAudio: {}, exportAudio: {}, delete: {}
            )
            let row = DictationHistoryRow(
                record: record, isSelected: false, isExpanded: false, hasAudio: hasAudio, isTranscribing: false,
                isPlayingAudio: playing, canInsert: false, now: Date(), actions: noop
            )
            let hosted = HostedWindow(row, width: 700, height: 120)
            defer { hosted.close() }
            return HostedAccessibility.elements(in: hosted.host).first { $0.actions.contains("Delete") }?.actions
        }
        #expect(actions(hasAudio: true) == ["Copy", "Play Audio", "Copy Original", "Transcribe Again", "Export Audio…", "Save to Library", "Delete"])
        #expect(actions(hasAudio: true, playing: true)?.contains("Stop Audio") == true)
        #expect(actions(hasAudio: false) == ["Copy", "Copy Original", "Save to Library", "Delete"])
    }

    private struct StubSource: AudioSource {
        func prepare() async throws -> URL { URL(fileURLWithPath: "/tmp/stub-\(UUID()).wav") }
        func cancel() async {}
        func estimatedDuration() async -> Double? { nil }
    }
}
