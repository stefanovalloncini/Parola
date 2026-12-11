import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

private let failure = "The speech model stopped."

@MainActor
@Suite("Try Again on a failed dictation")
struct DictationRetryRowTests {
    private let noop = DictationHistoryRowActions(
        copy: {}, copyOriginal: {}, insertAgain: {}, transcribeAgain: {}, cleanUpAgain: {}, saveToLibrary: {}, showInLibrary: {},
        playAudio: {}, exportAudio: {}, delete: {}
    )

    private func actions(_ record: DictationRecord) -> [String]? {
        let row = DictationHistoryRow(
            record: record, isSelected: false, isExpanded: false, hasAudio: true, isTranscribing: false, canInsert: false,
            now: Date(), actions: noop
        )
        let hosted = HostedWindow(row, width: 700, height: 120)
        defer { hosted.close() }
        return HostedAccessibility.elements(in: hosted.host).first { $0.actions.contains("Delete") }?.actions
    }

    @Test("a failed take that kept its audio offers Try Again where Transcribe Again sits")
    func failedRowOffersTryAgain() {
        let failed = DictationRecord(date: Date(), duration: 3, appName: "Notes", rawText: "", finalText: "", outcome: .notInserted(reason: failure))
        #expect(actions(failed) == ["Copy", "Play Audio", "Try Again", "Export Audio…", "Delete"])
        let landed = DictationRecord(date: Date(), duration: 3, appName: "Notes", rawText: "hi", finalText: "Hi.", outcome: .inserted)
        #expect(actions(landed)?.contains("Transcribe Again") == true)
        #expect(actions(landed)?.contains("Try Again") == false)
    }

    @Test("the failure card shows Try Again only when it is offered")
    func faceShowsTryAgain() {
        func leaves(tryAgain: (() -> Void)?) -> [String] {
            let face = DictationHUDFace(style: .overlay, phase: .failed(failure), onDismiss: {}, onShowHistory: {}, onTryAgain: tryAgain)
            let hosted = HostedWindow(face.frame(width: 380, height: 84), width: 400, height: 100)
            defer { hosted.close() }
            return HostedAccessibility.elements(in: hosted.host).compactMap(\.identifier)
        }
        #expect(leaves(tryAgain: {}).contains { $0.hasSuffix("HUD.Button.TryAgain") })
        #expect(!leaves(tryAgain: nil).contains { $0.hasSuffix("HUD.Button.TryAgain") })
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Try Again runs a failed take's audio again", .serialized)
    struct DictationRetryTests {
        private func failedTake(_ model: AppModel) async throws -> UUID {
            let wav = try makeTakeWAV("retry")
            let report = DictationTakeReport(
                endedAt: Date(), duration: 1, target: DictationTarget(processID: 7, bundleID: "com.example.Notes", appName: "Notes"),
                rawText: "", finalText: "", outcome: .notInserted(reason: failure), details: DictationTakeDetails(audioURL: wav)
            )
            let controller = model.dictationController
            controller.takeFinished(report)
            controller.handleStateChange(.failed(failure), generation: controller.coordinatorGeneration)
            return try #require(controller.lastRecordID)
        }

        @Test("from the HUD, the take's audio is transcribed again and its text goes in", .timeLimit(.minutes(1)))
        func hudTryAgainInserts() async throws {
            try await withMocksCleared([.transcriber]) {
                await MockTranscriberRegistry.shared.install(
                    engineID: nil, response: MockTranscriberResponse(segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "hello again")])
                )
                let model = makeRecordingModel("dictation-retry")
                let controller = model.dictationController
                let id = try await failedTake(model)
                #expect(controller.canTryAgain)

                controller.tryAgain()
                #expect(controller.retrying)
                await waitUntil { controller.state == .idle }

                let record = model.dictationHistory.record(id: id)
                #expect(record?.finalText == "hello again")
                #expect(record?.outcome == .inserted)
                #expect(CapturedInsertionStore.shared.all().contains("hello again"))
                #expect(!controller.retrying)
            }
        }

        @Test("a take whose audio wasn't kept offers no Try Again")
        func noAudioNoTryAgain() async {
            let model = makeRecordingModel("dictation-retry-no-audio")
            model.settings.dictationHistoryKeepsAudio = false
            let report = DictationTakeReport(
                endedAt: Date(), duration: 1, target: nil, rawText: "", finalText: "", outcome: .notInserted(reason: failure),
                details: DictationTakeDetails()
            )
            let controller = model.dictationController
            controller.takeFinished(report)
            controller.handleStateChange(.failed(failure), generation: controller.coordinatorGeneration)
            await model.dictationHistory.settle()
            #expect(!controller.canTryAgain)
        }
    }
}
