import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("File run handler coalescing")
struct FileHandlerCoalescingTests {

    private func makeModel() -> AppModel {
        AppModel(
            skipBootstrap: true,
            defaults: temporaryDefaults(),
            libraryURL: makeTempLibraryURL("coalescing")
        )
    }

    private func settle(
        _ hops: () -> Int,
        past mark: Int,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        for _ in 0..<200 {
            if hops() > mark { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(hops() > mark, "no hop past \(mark) within a second", sourceLocation: sourceLocation)
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    @Test("after a cancel, the abandoned run's late partial, progress and stage change nothing")
    func cancelledRunCallbacksAreDropped() async {
        let model = makeModel()
        model.mediaDurationSeconds = 100
        let token = model.nextFileRunToken()
        let file = URL(fileURLWithPath: "/tmp/FileHandlerCoalescingTests/cancelled.wav")
        let partials = model.makeFilePartialCoalescer(runToken: token)
        let progress = model.makeFileProgressCoalescer(runToken: token)
        let stage = model.makeFileStageHandler(fileURL: file, runToken: token)
        model.phase = .loadingModel(name: "openai_whisper-tiny")
        partials.send("before the cancel")
        stage(.preparingAudio)
        let transcribingWithPartialText = await waitUntil { model.phase == .transcribing(file: file) && !model.liveRun.partial.isEmpty }
        #expect(transcribingWithPartialText)

        model.cancelCurrentWork()
        #expect(model.liveRun.partial.isEmpty)
        model.phase = .downloadingModel(name: "openai_whisper-tiny", progress: 0.2)

        partials.send("after the cancel")
        progress.send(50)
        stage(.transcribing)
        await settle({ partials.hopCount }, past: 1)
        await settle({ progress.hopCount }, past: 0)
        try? await Task.sleep(for: .milliseconds(50))

        #expect(model.liveRun.partial.isEmpty)
        #expect(model.fileTranscribeFraction == nil)
        #expect(model.fileTranscribeStage == nil)
        #expect(model.phase == .downloadingModel(name: "openai_whisper-tiny", progress: 0.2))
    }

    @Test("a burst of partials costs one hop and lands the newest text")
    func partialBurstTakesOneHop() async {
        let model = makeModel()
        let coalescer = model.makeFilePartialCoalescer(runToken: model.fileRunGeneration)

        for index in 0..<20 { coalescer.send("partial \(index)") }
        #expect(coalescer.hopCount == 0)

        await settle({ coalescer.hopCount }, past: 0)
        #expect(coalescer.hopCount == 1)
        #expect(model.liveRun.partial == "partial 19")
    }

    @Test("partials spaced a hop apart each reach the pane")
    func spacedPartialsAllLand() async {
        let model = makeModel()
        let coalescer = model.makeFilePartialCoalescer(runToken: model.fileRunGeneration)
        var seen: [String] = []

        for index in 0..<3 {
            coalescer.send("partial \(index)")
            await settle({ coalescer.hopCount }, past: index)
            seen.append(model.liveRun.partial)
        }

        #expect(seen == ["partial 0", "partial 1", "partial 2"])
        #expect(coalescer.hopCount == 3)
    }

    @Test("a burst of progress costs one hop and lands the newest fraction")
    func progressBurstTakesOneHop() async {
        let model = makeModel()
        model.mediaDurationSeconds = 100
        let coalescer = model.makeFileProgressCoalescer(runToken: model.fileRunGeneration)

        for second in 1...50 { coalescer.send(Double(second)) }
        #expect(coalescer.hopCount == 0)

        await settle({ coalescer.hopCount }, past: 0)
        #expect(coalescer.hopCount == 1)
        #expect(model.fileTranscribeFraction == 0.5)
    }

    @Test("the whole-percent throttle still hides invisible progress")
    func progressThrottleSurvives() async {
        let model = makeModel()
        model.mediaDurationSeconds = 100
        let coalescer = model.makeFileProgressCoalescer(runToken: model.fileRunGeneration)

        coalescer.send(50)
        await settle({ coalescer.hopCount }, past: 0)
        #expect(model.fileTranscribeFraction == 0.5)

        coalescer.send(50.4)
        await settle({ coalescer.hopCount }, past: 1)
        #expect(coalescer.hopCount == 2)
        #expect(model.fileTranscribeFraction == 0.5)

        coalescer.send(60)
        await settle({ coalescer.hopCount }, past: 2)
        #expect(model.fileTranscribeFraction == 0.6)
    }

    @Test("the language check's progress counts from zero again")
    func languageCheckRestartsTheFraction() async {
        let model = makeModel()
        model.mediaDurationSeconds = 100
        let coalescer = model.makeFileProgressCoalescer(runToken: model.fileRunGeneration)

        coalescer.send(100)
        await settle({ coalescer.hopCount }, past: 0)
        #expect(model.fileTranscribeFraction == 1)

        coalescer.send(20)
        await settle({ coalescer.hopCount }, past: 1)
        #expect(model.fileTranscribeFraction == 1, "a late reading never moves the transcription back")

        model.fileTranscribeStage = .checkingLanguages
        coalescer.send(20)
        await settle({ coalescer.hopCount }, past: 2)
        #expect(model.fileTranscribeFraction == 0.2)
    }

    @Test("a run that starts over counts from zero and drops the lines it had shown")
    func startingOverClearsTheRun() async {
        let model = makeModel()
        model.mediaDurationSeconds = 100
        let token = model.fileRunGeneration
        let progress = model.makeFileProgressCoalescer(runToken: token)
        let stage = model.makeFileStageHandler(fileURL: URL(fileURLWithPath: "/tmp/FileHandlerCoalescingTests/again.wav"), runToken: token)
        stage(.transcribing)
        model.makeFileLinesHandler(runToken: token)((0..<5).map { LiveLine(start: Double($0), text: "Hello") })
        progress.send(70)
        #expect(await waitUntil { model.fileTranscribeFraction == 0.7 && !model.liveRun.transcript.segments.isEmpty })

        stage(.preparingAudio)
        #expect(await waitUntil { model.fileTranscribeFraction == nil && model.liveRun.transcript.segments.isEmpty })
        stage(.transcribing)
        progress.send(20)
        #expect(await waitUntil { model.fileTranscribeFraction == 0.2 })
    }

    @Test("the endings' check counts from zero again, and the language check after it does too")
    func signOffCheckRestartsTheFraction() async {
        let model = makeModel()
        model.mediaDurationSeconds = 100
        let coalescer = model.makeFileProgressCoalescer(runToken: model.fileRunGeneration)

        coalescer.send(100)
        await settle({ coalescer.hopCount }, past: 0)
        model.fileTranscribeStage = .checkingSignOffs
        coalescer.send(30)
        await settle({ coalescer.hopCount }, past: 1)
        #expect(model.fileTranscribeFraction == 0.3)

        model.fileTranscribeStage = .checkingLanguages
        coalescer.send(10)
        await settle({ coalescer.hopCount }, past: 2)
        #expect(model.fileTranscribeFraction == 0.1)
    }

    @Test("the countdown reads the progress weighed by the voiced audio, until a check takes over")
    func etaFractionWeighsByVoice() {
        let profile = VoicedProfile(samples: [Float](repeating: 0, count: 16_000 * 50) + (0..<(16_000 * 50)).map { Float(sin(Double($0) * 0.05)) * 0.3 }, sampleRate: 16_000)
        let weighed = AppModel.etaFraction(0.5, seconds: 50, profile: profile, stage: .transcribing)
        #expect(weighed < 0.5)
        #expect(AppModel.etaFraction(0.5, seconds: 50, profile: profile, stage: .checkingSignOffs) == 0.5)
        #expect(AppModel.etaFraction(0.5, seconds: 50, profile: nil, stage: .transcribing) == 0.5)
    }

    @Test("a burst from an abandoned run never reaches the pane")
    func staleRunBurstIsDropped() async {
        let model = makeModel()
        model.mediaDurationSeconds = 100
        let stale = model.fileRunGeneration - 1
        let partials = model.makeFilePartialCoalescer(runToken: stale)
        let progress = model.makeFileProgressCoalescer(runToken: stale)

        for index in 0..<10 {
            partials.send("partial \(index)")
            progress.send(Double(index))
        }

        await settle({ partials.hopCount }, past: 0)
        await settle({ progress.hopCount }, past: 0)
        #expect(model.liveRun.partial == "")
        #expect(model.fileTranscribeFraction == nil)
    }

    @Test("the handlers the engine gets are the coalescers")
    func handlersGoThroughTheCoalescer() async {
        let model = makeModel()
        model.mediaDurationSeconds = 100
        let partial = model.makeFilePartialHandler(runToken: model.fileRunGeneration)
        let progress = model.makeFileProgressHandler(runToken: model.fileRunGeneration)

        for index in 0..<10 {
            partial("partial \(index)")
            progress(Double(index) + 1)
        }

        for _ in 0..<200 {
            if model.liveRun.partial == "partial 9" && model.fileTranscribeFraction == 0.1 { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.liveRun.partial == "partial 9")
        #expect(model.fileTranscribeFraction == 0.1)
    }
}

@MainActor
@Suite("Spaced coalescer")
struct SpacedCoalescerTests {
    @Test("a burst inside the gap lands as its newest value, after the gap")
    func newestValueLandsAfterTheGap() async throws {
        let seen = OSAllocatedUnfairLock(initialState: [Int]())
        let coalescer = MainActorCoalescer<Int>(minimumInterval: .milliseconds(150)) { value in
            seen.withLock { $0.append(value) }
        }
        coalescer.send(1)
        try await Task.sleep(for: .milliseconds(30))
        for value in 2...6 { coalescer.send(value) }
        try await Task.sleep(for: .milliseconds(60))
        #expect(seen.withLock { $0 } == [1])
        try await Task.sleep(for: .milliseconds(250))
        #expect(seen.withLock { $0 } == [1, 6])
    }
}
