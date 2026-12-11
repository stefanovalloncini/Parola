import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Closed lid microphone")
struct ClosedLidMicrophoneTests {
    nonisolated static let builtIn = AudioInputDevice(uid: "built-in", name: "MacBook Pro Microphone", isDefault: true, isBuiltIn: true)
    nonisolated static let usb = AudioInputDevice(uid: "usb", name: "Shure MV7", isDefault: false)

    private func makeModel() -> AppModel {
        AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("closed-lid"))
    }

    @Test("only the built-in microphone under a closed lid is flagged", arguments: [
        (true, [], [builtIn, usb], true),
        (true, ["usb"], [builtIn, usb], false),
        (true, ["usb", "built-in"], [builtIn], true),
        (true, ["usb"], [builtIn], true),
        (false, [], [builtIn, usb], false),
        (true, [], [AudioInputDevice(uid: "usb", name: "Shure MV7", isDefault: true)], false),
    ] as [(Bool, [String], [AudioInputDevice], Bool)])
    func flagsBuiltInUnderLid(_ lidClosed: Bool, _ order: [String], _ connected: [AudioInputDevice], _ expected: Bool) async {
        let model = makeModel()
        model.settings.inputDeviceOrder = order.map { PreferredMicrophone(uid: $0, name: $0) }
        model.lidIsClosed = { lidClosed }
        model.inputDevicesLookup = { connected }
        let flagged = await model.takeInputIsUnderClosedLid()
        #expect(flagged == expected)
    }

    @Test("with the lid open CoreAudio is asked nothing")
    func openLidSkipsTheScan() async {
        let model = makeModel()
        let calls = OSAllocatedUnfairLock(initialState: 0)
        model.lidIsClosed = { false }
        model.inputDevicesLookup = { calls.withLock { $0 += 1 }; return [Self.builtIn] }
        _ = await model.takeInputIsUnderClosedLid()
        #expect(calls.withLock { $0 } == 0)
    }

    @Test("a test host never reads the lid")
    func testHostReadsNoLid() {
        #expect(!makeModel().lidIsClosed())
    }

    @Test("the warning reads in Italian")
    func italian() throws {
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        let it = try #require(Bundle(path: path))
        #expect(AppModel.closedLidMicrophoneMessage(bundle: it)
            == "Il microfono integrato è sotto il coperchio chiuso e non sente quasi nulla. Scegli un altro microfono o apri il coperchio.")
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Closed lid takes", .serialized)
    struct ClosedLidTakeTests {
        @Test("a microphone take on the built-in microphone under a closed lid says so at the start and records on")
        func micTakeWarns() async throws {
            try await withMocksCleared(.audioSource) {
                let model = makeRecordingModel("closed-lid-take")
                model.settings.useStreaming = false
                let audio = try makeTakeWAV("closed-lid-take")
                defer { try? FileManager.default.removeItem(at: audio) }
                model.takeCaptureOverride = { _ in StubSource(url: audio) }
                model.lidIsClosed = { true }
                model.inputDevicesLookup = { [ClosedLidMicrophoneTests.builtIn] }

                model.startRecording(source: .microphone)

                let warned = await waitUntil { model.exportNotice?.message == AppModel.closedLidMicrophoneMessage() }
                #expect(warned)
                #expect(model.exportNotice?.whileTakeRuns == true)
                #expect(model.exportNotice?.takeID == model.recording?.takeID)
                #expect(model.recordingActive)
                await model.discardTake()
            }
        }

        @Test("with the lid open a take reads the lid once and says nothing")
        func openLidSaysNothing() async throws {
            try await withMocksCleared(.audioSource) {
                let model = makeRecordingModel("open-lid-take")
                model.settings.useStreaming = false
                let audio = try makeTakeWAV("open-lid-take")
                defer { try? FileManager.default.removeItem(at: audio) }
                model.takeCaptureOverride = { _ in StubSource(url: audio) }
                let reads = OSAllocatedUnfairLock(initialState: 0)
                model.lidIsClosed = { reads.withLock { $0 += 1 }; return false }
                model.inputDevicesLookup = { [ClosedLidMicrophoneTests.builtIn] }

                model.startRecording(source: .microphone)
                let running = await waitUntil { model.recording?.state == .recording }
                #expect(running)

                let readCount = reads.withLock { $0 }
                #expect(readCount == 1)
                #expect(model.exportNotice == nil)
                await model.discardTake()
            }
        }
    }
}
