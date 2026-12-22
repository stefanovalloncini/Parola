import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("What a run says it is doing")
struct RunStatusTests {
    private static let file = URL(fileURLWithPath: "/tmp/talk.m4a")

    private func status(
        _ phase: AppModel.Phase, stage: TranscribeStage? = nil, preparing: Double? = nil, fraction: Double? = nil, finishing: Bool = false
    ) -> RunStatus? {
        RunStatus.of(phase: phase, stage: stage, preparing: preparing, fraction: fraction, finishing: finishing, captions: false)
    }

    @Test("every step of a run has its word, and a number only when there is one to count")
    func everyStep() {
        let model = "openai_whisper-tiny", label = AppModel.modelLabel("openai_whisper-tiny")
        #expect(status(.downloadingModel(name: model, progress: 0.4)) == RunStatus(step: "Downloading \(label)", fraction: 0.4))
        #expect(status(.loadingModel(name: model)) == RunStatus(step: "Loading \(label)…"))
        #expect(status(.fetchingLink(title: nil, progress: nil)) == RunStatus(step: "Downloading audio…"))
        #expect(status(.fetchingLink(title: "A talk", progress: 0.5)) == RunStatus(step: "Downloading audio", fraction: 0.5))
        #expect(status(.fetchingLink(title: "A talk", progress: nil, converting: true)) == RunStatus(step: "Preparing…"))
        let run = AppModel.Phase.transcribing(file: Self.file)
        #expect(status(run, stage: .preparingAudio) == RunStatus(step: "Preparing…"))
        #expect(status(run, stage: .preparingAudio, preparing: 0.3) == RunStatus(step: "Preparing", fraction: 0.3))
        #expect(status(run, stage: .transcribing) == RunStatus(step: "Transcribing…"))
        #expect(status(run, stage: .transcribing, fraction: 0.42) == RunStatus(step: "Transcribing", fraction: 0.42))
        #expect(status(run, stage: .transcribing, fraction: 0.98, finishing: true) == RunStatus(step: "Finishing…"))
        #expect(status(run, stage: .checkingSignOffs, fraction: 0.1) == RunStatus(step: "Checking the endings…"))
        #expect(status(run, stage: .checkingLanguages, fraction: 0.1) == RunStatus(step: "Checking for other languages…"))
        #expect(status(run, stage: .detectingSpeakers, fraction: 1) == RunStatus(step: "Detecting speakers…"))
        #expect(status(.ready) == nil)
    }

    @Test("a long file's slow percents don't count as finishing")
    func finishingWaitsLongerOnALongFile() {
        #expect(RunStatus.finishingStall(elapsed: 20, progress: 0.95) == 3)
        // Three hours of audio at about nine seconds a percent.
        #expect(RunStatus.finishingStall(elapsed: 855, progress: 0.95) == 36)
    }

    @Test("lines come in anywhere and stand in spoken order, each lasting until the next")
    func linesStandInOrder() async {
        let run = LiveRun()
        run.begin(Self.file)
        run.add([LiveLine(start: 8, text: "Third one."), LiveLine(start: 0, text: "First."), LiveLine(start: 4, text: "The second.")])
        await waitUntil { run.transcript.segments.count == 3 }
        #expect(run.transcript.segments.map(\.text) == ["First.", "The second.", "Third one."])
        #expect(run.transcript.segments.dropLast().map(\.end) == [4, 8])
        #expect(Set(run.transcript.segments.map(\.id)).count == 3)
        #expect(run.wordCount == 5)
        run.end()
        #expect(run.transcript.segments.isEmpty)
        #expect(run.file == nil)
    }

    @Test("the Library takes the page of a running file, and its row brings the run back to end in front of the person")
    func asideAndBack() async {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("run-aside"))
        model.liveRun.begin(Self.file)
        model.phase = .transcribing(file: Self.file)
        #expect(model.runIsOnScreen)
        #expect(model.runRowName == "talk")

        model.goHome()
        #expect(model.isBrowsingLibrary)
        #expect(!model.runIsOnScreen)
        #expect(model.phase == .transcribing(file: Self.file))

        await model.showRun()?.value
        #expect(model.runIsOnScreen)
        #expect(!model.isBrowsingLibrary)
        #expect(model.sourceFileURL == Self.file)

        model.search("harbour")
        #expect(!model.runIsOnScreen, "results take the page of a run too")
    }

    @Test("back from an entry opened over a run, the page and the player are the run's, and its lines are the ones that play")
    func backOverAnEntry() async {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("run-over-entry"))
        model.liveRun.begin(Self.file)
        model.phase = .transcribing(file: Self.file)
        model.liveRun.seconds = 3600
        model.transcript = Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: "Another entry.")], language: "en", modelName: "m")
        model.sourceFileURL = URL(fileURLWithPath: "/tmp/other.wav")
        model.phase = .ready
        #expect(model.runRowName == "talk")

        await model.showRun()?.value
        #expect(model.phase == .transcribing(file: Self.file))
        #expect(model.transcript == nil)
        #expect(model.sourceFileURL == Self.file)
        #expect(model.playback.durationSeconds == 3600)
        model.liveRun.add([LiveLine(start: 2, text: "A line of the run.")])
        await waitUntil { !model.playback.segments.isEmpty }
        #expect(model.playback.segments.map(\.text) == ["A line of the run."])
    }

    @Test("a new run starts on its own page, whatever became of the one before it")
    func newRunIsNotAside() {
        let run = LiveRun()
        run.begin(Self.file)
        run.isAside = true
        run.end()
        run.begin(Self.file)
        #expect(!run.isAside)
    }

    @Test("the outline opens a new stretch about eight times over the recording")
    func outlineStretches() {
        let segments = (0..<200).map { TranscriptSegment(id: $0, start: Double($0) * 4, end: Double($0) * 4 + 4, text: "Line number \($0), which goes on for longer than six words.") }
        let entries = RunOutline.entries(of: segments, seconds: 800)
        #expect(entries.map(\.start) == [0, 100, 200, 300, 400, 500, 600, 700])
        #expect(entries.first?.title == "Line number 0, which goes on…")
        #expect(RunOutline.entries(of: Array(segments.prefix(10)), seconds: 800).count == 1)
    }
}
