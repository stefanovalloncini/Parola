import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Bridge state detail")
struct BridgeStateDetailTests {

    private func makeRig() throws -> (AppModel, ParolaAutomationServer) {
        let model = AppModel(
            skipBootstrap: true,
            defaults: temporaryDefaults(),
            libraryURL: makeTempLibraryURL("statedetail")
        )
        return (model, try ParolaAutomationServer(model: model))
    }

    private func object(_ value: AutomationValue, _ key: String) throws -> [String: AutomationValue] {
        guard case .object(let fields) = value, let nested = fields[key] else {
            throw AutomationError.notFound(kind: "field", id: key)
        }
        guard case .object(let out) = nested else {
            throw AutomationError.notFound(kind: "object", id: key)
        }
        return out
    }

    @Test("a run in flight reports its fraction, stage and partial-text presence")
    func transcribingDetailCarriesProgress() throws {
        let (model, server) = try makeRig()
        model.phase = .transcribing(file: URL(fileURLWithPath: "/tmp/take.wav"))
        model.fileTranscribeFraction = 0.42
        model.fileTranscribeStage = .transcribing
        model.liveRun.partial = "half a sentence"

        let detail = try object(server.snapshotState(), "phaseDetail")

        #expect(detail["file"] == .string("/tmp/take.wav"))
        #expect(detail["progress"] == .double(0.42))
        #expect(detail["stage"] == .string("transcribing"))
        #expect(detail["hasPartialText"] == .bool(true))
    }

    @Test("a run that has reported nothing yet keeps the progress keys as null")
    func transcribingDetailBeforeAnyProgress() throws {
        let (model, server) = try makeRig()
        model.phase = .transcribing(file: URL(fileURLWithPath: "/tmp/take.wav"))

        let detail = try object(server.snapshotState(), "phaseDetail")

        #expect(detail["progress"] == .null)
        #expect(detail["stage"] == .null)
        #expect(detail["hasPartialText"] == .bool(false))
    }

    @Test("audio preparation is named apart from transcribing")
    func preparingAudioStageName() throws {
        let (model, server) = try makeRig()
        model.phase = .transcribing(file: URL(fileURLWithPath: "/tmp/take.wav"))
        model.fileTranscribeStage = .preparingAudio

        let detail = try object(server.snapshotState(), "phaseDetail")

        #expect(detail["stage"] == .string("preparingAudio"))
    }

    @Test("the language check after the transcription is named for what it does")
    func checkingLanguagesStageName() throws {
        let (model, server) = try makeRig()
        model.phase = .transcribing(file: URL(fileURLWithPath: "/tmp/take.wav"))
        model.fileTranscribeStage = .checkingLanguages

        let detail = try object(server.snapshotState(), "phaseDetail")

        #expect(detail["stage"] == .string("checkingLanguages"))
    }

    @Test("the endings' check is named for what it does")
    func checkingSignOffsStageName() throws {
        let (model, server) = try makeRig()
        model.phase = .transcribing(file: URL(fileURLWithPath: "/tmp/take.wav"))
        model.fileTranscribeStage = .checkingSignOffs

        let detail = try object(server.snapshotState(), "phaseDetail")

        #expect(detail["stage"] == .string("checkingSignOffs"))
    }

    @Test("phases other than transcribing keep their own detail shape")
    func downloadDetailUnchanged() throws {
        let (model, server) = try makeRig()
        model.phase = .downloadingModel(name: "openai_whisper-tiny", progress: 0.5)

        let detail = try object(server.snapshotState(), "phaseDetail")

        #expect(detail["name"] == .string("openai_whisper-tiny"))
        #expect(detail["progress"] == .double(0.5))
        #expect(detail["hasPartialText"] == nil)
    }

    @Test("a take reads as recording from its session, and the session rides along in getState")
    func recordingSessionInState() throws {
        let (model, server) = try makeRig()
        guard case .object(let before) = server.snapshotState() else {
            Issue.record("getState should return an object")
            return
        }
        #expect(before["recording"] == .null)

        let wav = try tempWAV("state-detail")
        defer { try? FileManager.default.removeItem(at: wav) }
        let startedAt = Date(timeIntervalSinceNow: -12)
        model.installTestTake(source: .systemAudio, liveSource: StubSource(url: wav), startedAt: startedAt)
        model.phase = .idle

        guard case .object(let fields) = server.snapshotState() else {
            Issue.record("getState should return an object")
            return
        }
        #expect(fields["phase"] == .string("recording"))
        #expect(try object(server.snapshotState(), "phaseDetail") == ["source": .string("systemAudio")])
        let take = try object(server.snapshotState(), "recording")
        #expect(take["state"] == .string("recording"))
        #expect(take["startedAt"] == .double(startedAt.timeIntervalSince1970))
        #expect(take["paused"] == .bool(false))
        #expect(take["markers"] == .array([]))
        #expect(take["category"] == .string("meeting"))
        #expect(take["source"] == .string("systemAudio"))
        #expect(take["isStreaming"] == .bool(false))
        #expect(take["device"] == .null)
        guard case .string(let title)? = take["title"], case .double(let elapsed)? = take["elapsed"] else {
            Issue.record("the take's title and elapsed time should be a string and a number")
            return
        }
        #expect(title.hasPrefix("Meeting "))
        #expect(elapsed >= 12 && elapsed < 15)
    }

    @Test("a failed take's bridge state carries its message and what it was doing")
    func failedTakeCarriesFailureDetail() throws {
        let (model, server) = try makeRig()
        let wav = try tempWAV("state-detail-failed")
        defer { try? FileManager.default.removeItem(at: wav) }
        model.installTestTake(source: .microphone, liveSource: StubSource(url: wav))
        model.updateSession(of: model.recording?.takeID) { session in
            session.fail("The recording stopped.")
        }

        let take = try object(server.snapshotState(), "recording")
        #expect(take["state"] == .string("failed"))
        #expect(take["failure"] == .string("The recording stopped."))
        #expect(take["failedWhile"] == .string("recording"))
    }

    @Test("a take that hasn't failed carries no failure detail")
    func runningTakeHasNoFailureDetail() throws {
        let (model, server) = try makeRig()
        let wav = try tempWAV("state-detail-running")
        defer { try? FileManager.default.removeItem(at: wav) }
        model.installTestTake(source: .microphone, liveSource: StubSource(url: wav))

        let take = try object(server.snapshotState(), "recording")
        #expect(take["failure"] == .null)
        #expect(take["failedWhile"] == .null)
    }

    @Test("a notice reports its tone and its buttons, so an info notice no longer reads as a failure")
    func noticeCarriesToneAndButtons() throws {
        let (model, server) = try makeRig()
        let open = ExportNotice.Action(title: "Open", handler: .openEntry("entry"))
        let transcribe = ExportNotice.Action(title: "Transcribe", handler: .transcribeEntry("entry"))
        model.exportNotice = ExportNotice(
            message: "Saved the previous recording without transcribing it.", failures: [], folder: nil, tone: .info,
            actions: [open, transcribe]
        )

        let notice = try object(server.snapshotState(), "exportNotice")

        #expect(notice["tone"] == .string("info"))
        #expect(notice["succeeded"] == .bool(false))
        #expect(notice["actions"] == .array([
            .object(["id": .string(open.id.uuidString), "title": .string("Open")]),
            .object(["id": .string(transcribe.id.uuidString), "title": .string("Transcribe")]),
        ]))
        model.exportNotice = ExportNotice(message: "Exported 2 of 2", failures: [], folder: nil, tone: .success)
        let exported = try object(server.snapshotState(), "exportNotice")
        #expect(exported["tone"] == .string("success"))
        #expect(exported["actions"] == .array([]))
    }

    /// The transcript of `entryID` on screen, where the window draws that take's saved toast.
    private func show(_ entryID: LibraryEntry.ID, on model: AppModel) {
        model.transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Weekly numbers.")], language: "en", modelName: "stub"
        )
        model.selectedEntryID = entryID
        model.phase = .ready
        model.route = .transcript
    }

    @Test("the saved take's toast is in getState only where the window draws it, under its take's transcript")
    func savedToastOnlyWhereDrawn() throws {
        let (model, server) = try makeRig()
        model.takeSavedNotice = TakeSavedNotice(entryID: "entry", title: "Weekly sync", category: .meeting)
        guard case .object(let away) = server.snapshotState() else {
            Issue.record("getState should return an object")
            return
        }
        #expect(away["takeSavedNotice"] == .null)

        show("entry", on: model)
        let drawn = try object(server.snapshotState(), "takeSavedNotice")
        #expect(drawn["entryID"] == .string("entry"))

        show("other", on: model)
        guard case .object(let elsewhere) = server.snapshotState() else {
            Issue.record("getState should return an object")
            return
        }
        #expect(elsewhere["takeSavedNotice"] == .null)
    }

    @Test("the saved take's toast and a landing's toast report their words, where the take went and their buttons")
    func toastsCarryTheirWordsAndButtons() throws {
        let (model, server) = try makeRig()
        model.aiUnavailableReason = "Apple Intelligence is turned off."
        show("entry", on: model)
        let saved = TakeSavedNotice(entryID: "entry", title: "Weekly sync", category: .meeting)
        model.takeSavedNotice = saved

        let toast = try object(server.snapshotState(), "takeSavedNotice")

        #expect(toast["title"] == .string("Saved “Weekly sync” to Meetings"))
        #expect(toast["category"] == .string("meeting"))
        #expect(toast["entryID"] == .string("entry"))
        #expect(toast["actions"] == .array([
            .object(["id": .string("\(saved.id.uuidString).copy"), "title": .string("Copy")]),
            .object(["id": .string("\(saved.id.uuidString).dismiss"), "title": .string("Dismiss")]),
        ]))

        let manifest = ParolaDocument.Manifest(originalAudioName: "Budget review.wav", title: "Budget review", modelName: "stub", language: "en")
        let landed = ArrivalNotice(landed: LibraryEntry(id: "landed", bundleURL: URL(fileURLWithPath: "/tmp/landed.parola"), manifest: manifest), origin: .run)
        model.arrivalNotice = landed

        let arrival = try object(server.snapshotState(), "arrivalNotice")

        #expect(arrival["title"] == .string("Saved “Budget review” to Transcriptions"))
        #expect(arrival["state"] == .string("saved"))
        #expect(arrival["origin"] == .string("run"))
        #expect(arrival["entryID"] == .string("landed"))
        #expect(arrival["actions"] == .array([
            .object(["id": .string("\(landed.id.uuidString).open"), "title": .string("Open")]),
            .object(["id": .string("\(landed.id.uuidString).dismiss"), "title": .string("Dismiss")]),
        ]))

        model.takeSavedNotice = nil
        model.arrivalNotice = nil
        guard case .object(let state) = server.snapshotState() else {
            Issue.record("getState should return an object")
            return
        }
        #expect(state["takeSavedNotice"] == .null)
        #expect(state["arrivalNotice"] == .null)
        #expect(state["noticesWaitForStage"] == .bool(false))
    }

    @Test("batchFilesWaiting counts files being checked for duplicates and files parked behind a take or a run")
    func batchFilesWaitingInState() throws {
        let (model, server) = try makeRig()
        func waiting() -> AutomationValue? {
            guard case .object(let fields) = server.snapshotState() else { return nil }
            return fields["batchFilesWaiting"]
        }
        #expect(waiting() == .int(0))

        model.batchFilesBeingChecked = 2
        #expect(waiting() == .int(2))

        model.batchFilesBeingChecked = 0
        model.deferredArrivals = [URL(fileURLWithPath: "/tmp/parked-a.wav"), URL(fileURLWithPath: "/tmp/parked-b.wav")]
        model.deferredJobs = [BatchJob(url: URL(fileURLWithPath: "/tmp/parked-c.wav"))]
        #expect(waiting() == .int(3))
    }

    @Test("favoriteSegments and favoritesOnly reflect the selected entry and the filter")
    func favoriteSegmentsInState() throws {
        let (model, server) = try makeRig()
        model.libraryEntries = [
            LibraryEntry(
                id: "a",
                bundleURL: URL(fileURLWithPath: "/tmp/BridgeStateDetailTests/a.parola"),
                manifest: ParolaDocument.Manifest(
                    originalAudioName: "a.m4a", modelName: "stub", language: "en", favoriteSegments: [3, 1]
                )
            ),
        ]
        model.selectedEntryID = "a"
        model.favoritesOnly = true

        guard case .object(let fields) = server.snapshotState() else {
            Issue.record("getState should return an object")
            return
        }

        #expect(fields["favoriteSegments"] == .array([.int(1), .int(3)]))
        #expect(fields["favoritesOnly"] == .bool(true))
    }
}
