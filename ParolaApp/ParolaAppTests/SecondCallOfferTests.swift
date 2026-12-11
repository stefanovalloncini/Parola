import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

extension TranscriberMockSuites {
    @MainActor
    @Suite("Second call offer", .serialized)
    struct SecondCallOfferTests {
        private static let teams = "com.microsoft.teams2"

        /// A model recording a Zoom call it was asked to record.
        private func recordingZoom(_ label: String) async throws -> AppModel {
            let model = makeRecordingModel("second-call-\(label)")
            model.settings.useStreaming = false
            model.settings.meetingRecordsMicrophone = false
            model.settings.meetingLiveTranscript = false
            model.meetingDetector.isEnabled = true
            try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
            let file = try makeTakeWAV("second-call", seconds: 1, in: model.inflightRecordingsURL, prefix: "parola-system")
            model.takeCaptureOverride = { _ in DeletingCapture(file: file) }
            model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
            model.startMeetingRecording()
            let recording = await waitUntil { model.recording?.state == .recording && model.liveSource != nil }
            #expect(recording)
            return model
        }

        @Test("a call that started during a take is offered once the take ends, once")
        func offeredWhenTheTakeEnds() async throws {
            let model = try await recordingZoom("offer")
            model.meetingDetector.simulateStart(bundleID: Self.teams, host: nil)
            #expect(model.meetingDetectedApp == nil, "nothing interrupts the take")

            await model.discardTake()
            let offered = await waitUntil(timeoutMs: 5_000) { model.meetingDetectedApp == "Microsoft Teams" }
            #expect(offered)

            model.dismissMeetingPrompt()
            await settle()
            #expect(model.meetingDetectedApp == nil)
        }

        @Test("a call that ended before the take did is not offered, and neither is the take's own call")
        func endedCallIsNotOffered() async throws {
            let model = try await recordingZoom("ended")
            model.meetingDetector.simulateStart(bundleID: Self.teams, host: nil)
            model.meetingDetector.simulateEnd(bundleID: Self.teams, playing: false)
            model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: true)
            model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)

            await model.discardTake()
            await waitUntil { !model.recordingActive }
            await settle()
            #expect(model.meetingDetectedApp == nil)
            #expect(model.callHeldByTake == nil)
        }

        @Test("a meeting recorded by hand before the call began records that call, so its end neither offers nor records it again")
        func handStartedMeetingKeepsItsCall() async throws {
            let model = makeRecordingModel("second-call-by-hand")
            model.settings.useStreaming = false
            model.settings.meetingRecordsMicrophone = false
            model.settings.meetingLiveTranscript = false
            model.settings.meetingAutoRecord = true
            model.meetingDetector.isEnabled = true
            try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
            let file = try makeTakeWAV("second-call", seconds: 1, in: model.inflightRecordingsURL, prefix: "parola-system")
            model.takeCaptureOverride = { _ in DeletingCapture(file: file) }
            model.startMeetingRecording()
            await waitUntil { model.recording?.state == .recording && model.liveSource != nil }
            let first = try #require(model.activeTake?.id)

            model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
            #expect(model.callHeldByTake == nil)

            await model.discardTake()
            await waitUntil { !model.recordingActive }
            await settle()
            #expect(model.activeTake == nil || model.activeTake?.id == first)
            #expect(model.meetingDetectedApp == nil)

            model.settings.meetingAutoRecord = false
            model.settings.meetingCaptureAppOnly = true
            model.startMeetingRecording(appName: "Microsoft Teams")
            await waitUntil { model.recording?.state == .recording && model.liveSource != nil }
            model.meetingDetector.simulateStart(bundleID: Self.teams, host: nil)
            #expect(model.callHeldByTake == nil, "the app the take records is its own call")
            model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: false)
            model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
            #expect(model.callHeldByTake == "Zoom", "a call in another app is held")
            await model.discardTake()
            await waitUntil { !model.recordingActive }
            let offered = await waitUntil { model.meetingDetectedApp == "Zoom" }
            #expect(offered)
        }

        @Test("a held call is not offered while Parola quits")
        func noOfferDuringAQuit() async throws {
            let model = try await recordingZoom("quit")
            model.meetingDetector.simulateStart(bundleID: Self.teams, host: nil)
            #expect(model.callHeldByTake == "Microsoft Teams")

            model.quitPending = true
            await model.discardTake()
            await waitUntil { !model.recordingActive }
            await settle()
            #expect(model.meetingDetectedApp == nil)
        }

        @Test("with automatic recording, the call starts recording once the take's transcription is over")
        func autoRecordStartsAfterTheTake() async throws {
            try await withMocksCleared(.transcriber) {
                await installMockTranscriber(segments: [(0, 1, "hello")])
                let model = try await recordingZoom("auto")
                await model.pinModel("openai_whisper-tiny")
                model.settings.meetingAutoRecord = true
                model.meetingDetector.simulateStart(bundleID: Self.teams, host: nil)
                let first = try #require(model.activeTake?.id)

                model.stopRecordingAndTranscribe()
                let next = await waitUntil(timeoutMs: 10_000) {
                    model.activeTake.map { $0.id != first && $0.callApp == Self.teams } ?? false
                }
                #expect(next)
                let landed = await landedEntry(model)
                #expect(landed != nil, "the first take still lands")

                await model.discardTake()
                await waitUntil { !model.recordingActive }
            }
        }
    }
}
