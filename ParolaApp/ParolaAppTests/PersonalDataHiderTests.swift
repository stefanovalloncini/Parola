import AppKit
import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// The app's ways out with hiding on: each whole result is searched for each hidden word. The people and numbers are made up.
@MainActor
@Suite("Hiding personal data", .serialized)
struct PersonalDataHiderTests {
    private static let secrets = ["Giulia", "Ferri", "Tunde", "Oyelaran", "347 555", "0123", "example.com", "Falcon"]

    private static let transcript: Transcript = {
        var transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 4, text: "Ciao Tunde, chiamami al 347 555 0123.", speaker: "Giulia Ferri"),
                TranscriptSegment(id: 1, start: 4, end: 8, text: "Va bene Giulia, scrivo a giulia.ferri@example.com di Falcon.", speaker: "Tunde Oyelaran"),
            ],
            language: "it", modelName: "stub"
        )
        transcript.summary = Summary(text: "Giulia Ferri e Tunde parlano di Falcon.", actionItems: ["Tunde: chiamare il 347 555 0123"])
        return transcript
    }()

    private func makeModel(_ label: String, hides: Bool = true, picker: TestFilePicker = TestFilePicker(), managed: [String: Any] = [:]) -> AppModel {
        let defaults = temporaryDefaults()
        if !managed.isEmpty { defaults.set(managed, forKey: "com.apple.configuration.managed") }
        let model = AppModel(
            skipBootstrap: true, defaults: defaults, filePicker: picker, libraryURL: makeTempLibraryURL(label), features: Set(ParolaFeature.allCases)
        )
        model.settings.hidesPersonalData = hides
        model.settings.personalDataWords = "Falcon"
        return model
    }

    private func addEntry(to model: AppModel) async throws -> LibraryEntry {
        let entry = try await model.library.add(
            transcript: Self.transcript, audioSource: nil, title: "Giulia Ferri e Falcon", takeNotes: [TakeNote(time: 1, text: "Sentire Giulia")]
        )
        await model.refreshLibraryAndWait()
        return entry
    }

    private func leaks(in text: String) -> [String] { Self.secrets.filter { text.localizedCaseInsensitiveContains($0) } }

    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hider-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func copied(_ copy: (NSPasteboard) async -> Void) async -> String {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        await copy(pasteboard)
        await waitUntil { pasteboard.string(forType: .string) != nil }
        return pasteboard.string(forType: .string) ?? ""
    }

    @Test("every copy command hides, says how much, and leaves the open transcript alone")
    func copies() async throws {
        let model = makeModel("hider-copies")
        let entry = try await addEntry(to: model)
        try await model.openEntry(entry.id)
        let texts = [
            await copied { await model.copyTranscript(to: $0) },
            await copied { model.copyTranscriptToPasteboard(withTimestamps: true, pasteboard: $0) },
            await copied { model.copyTranscriptToPasteboard(withTimestamps: false, pasteboard: $0) },
            await copied { model.copyTranscriptAsFormat(.md, pasteboard: $0) },
            await copied { model.copyTranscriptAsFormat(.srt, pasteboard: $0) },
            await copied { await model.copySavedTake(entry.id, to: $0) },
            await copied { _ = await model.copyExportToPasteboard(pasteboard: $0)?.value },
            await copied { PersonalDataHider.copy(Self.transcript.summary?.page() ?? "", from: model, to: $0) },
            await model.outgoingAnswer("Tunde Oyelaran calls Giulia Ferri on 347 555 0123 about Falcon."),
        ]
        for text in texts {
            #expect(!text.isEmpty)
            #expect(leaks(in: text) == [], "\(text)")
        }
        #expect(model.exportNotice?.message.isEmpty == false)
        #expect(model.transcript == Self.transcript)
        #expect(try await model.library.load(entry.id).document.transcript.text == Self.transcript.text)
    }

    private static let halves = Transcript(
        segments: [
            TranscriptSegment(id: 0, start: 0, end: 4, text: "Mi chiamo Dario Pautasso, il mio cellulare è 347 55"),
            TranscriptSegment(id: 1, start: 4, end: 8, text: "50 123, chiamami."),
        ],
        language: "it", modelName: "stub"
    )

    @Test("part of the open transcript is hidden with what the rest of it says, by Copy, by ⌘C, by a drag and in a question about it")
    func parts() async throws {
        let model = makeModel("hider-parts")
        model.transcript = Self.halves
        model.settings.hidesPersonalDataOnline = true
        #expect(await copied { PersonalDataHider.copy("50 123, chiamami.", of: model.transcript, from: model, to: $0) } == "[PHONE], chiamami.")

        let view = TranscriptNSTextView.make()
        view.string = "Pautasso richiama"
        view.handlers.copying = .hiding(of: { [model] in model.transcript }, from: model)
        view.setSelectedRange(NSRange(location: 0, length: 17))
        #expect(await copied { view.copySelection(to: $0) } == "[NAME 1] richiama")
        #expect(view.validRequestor(forSendType: .string, returnType: nil) == nil)
        #expect(await PersonalDataHider.drag("50 123", of: model.transcript, from: model).hiding?() == "[PHONE]")

        let exchange = try #require(await PersonalDataHider(model).onlineExchange(about: model.transcript))
        #expect(await exchange.hiding(["Cosa dice pautasso?"]) == ["Cosa dice [NAME 1]?"])

        model.settings.hidesPersonalData = false
        #expect(await copied { view.copySelection(to: $0) } == "Pautasso richiama")
        #expect(PersonalDataHider.drag("50 123", of: model.transcript, from: model).hiding == nil)
    }

    @Test("a copy that took its time never replaces a newer one, and a paste before it is ready gets nothing")
    func newerCopyWins() async {
        let model = makeModel("hider-newer")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        TranscriptPasteboard.write("before", to: pasteboard)
        let slow = PersonalDataHider.copy("Giulia Ferri", from: model, to: pasteboard)
        #expect(pasteboard.string(forType: .string) == nil)
        TranscriptPasteboard.write("newer", to: pasteboard)
        #expect(await slow.value == false)
        #expect(pasteboard.string(forType: .string) == "newer")
    }

    @Test("saved captions are hidden, and the notice says so")
    func captions() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let picker = TestFilePicker()
        let model = makeModel("hider-captions", picker: picker)
        let file = folder.appendingPathComponent("captions.txt")
        await picker.queueSaveResponse(file)
        let controller = LiveCaptionsController(showsPanel: false)
        controller.model = model
        controller.state = LiveCaptionsState(confirmedLines: Self.transcript.segments.map(\.text))
        await controller.saveCaptionsHistory(using: picker)
        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(saved.contains("chiamami al [PHONE]") && leaks(in: saved) == [], "\(saved)")
        #expect(model.exportNotice?.tone == .info)
    }

    @Test("with hiding off a copy is what it always was, and nothing is said")
    func offChangesNothing() async throws {
        let model = makeModel("hider-off", hides: false)
        let entry = try await addEntry(to: model)
        try await model.openEntry(entry.id)
        let text = await copied { await model.copyTranscript(to: $0) }
        #expect(text == TranscriptParagraphRule.plainText(of: Self.transcript))
        #expect(model.exportNotice == nil)
    }

    @Test("an export hides the file's name and its heading, and what the review leaves is left in that export alone")
    func exports() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let picker = TestFilePicker()
        let model = makeModel("hider-export", picker: picker)
        let entry = try await addEntry(to: model)
        try await model.openEntry(entry.id)
        model.setExportSpec(.standard(for: .md))

        let whole = folder.appendingPathComponent("whole.md")
        await picker.queueSaveResponse(whole)
        model.performExport(model.exportSheetSpec)
        await waitUntil { FileManager.default.fileExists(atPath: whole.path) }
        #expect(leaks(in: try String(contentsOf: whole, encoding: .utf8)) == [])
        let name = await picker.saveRequests.last?.suggestedName ?? ""
        #expect(name.hasSuffix(".md") && leaks(in: name) == [], "\(name)")

        let finder = try #require(PersonalDataHider(model).finder)
        let phone = await finder.search(PersonalDataContent(transcript: Self.transcript)).findings.first { $0.kind == .phone }
        model.exportFromSheet(leaving: [try #require(phone).id])
        let left = folder.appendingPathComponent("left.md")
        _ = try await model.exportTranscript(spec: try #require(model.pendingExport), to: left)
        #expect(leaks(in: try String(contentsOf: left, encoding: .utf8)) == ["347 555", "0123"])
        #expect(model.exportSheetSpec.options.leavesFindings.isEmpty)
    }

    @Test("a bulk export, the exported summary and a shared row hide their text and their files' names")
    func files() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = makeModel("hider-files")
        let entry = try await addEntry(to: model)
        model.settings.autoExportSummary = true
        #expect(model.setAutoExportFolder(folder))

        let notice = await model.exportEntries([entry], format: .txt, to: folder)
        await model.exportSummary(try #require(Self.transcript.summary), of: entry.id)?.value
        let shared = LibraryEntryShareFile(title: entry.title, bundleURL: entry.bundleURL, finder: PersonalDataHider(model).finder)
        #expect(leaks(in: shared.previewTitle) == [])
        let sharedFile = try await shared.write()

        let written = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(written.count == 2)
        for file in written + [sharedFile] {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(text.contains("[") && leaks(in: file.lastPathComponent + (OutputMarker.owner(of: file) ?? "") + text) == [], "\(file.lastPathComponent)")
        }
        #expect(notice.succeeded && notice.detail != nil)
    }

    @Test("Send To hides what it sends and says so")
    func sends() async throws {
        let model = makeModel("hider-send")
        let entry = try await addEntry(to: model)
        let recorder = MockDeliveryRecorder()
        let mock = MockDestination(name: "Mock vault", recorder: recorder)
        model.delivery.setDestinations([.mock(mock)])
        let outcome = await model.delivery.sendEntry(entry.id, to: mock.id)

        #expect(outcome?.isDelivered == true)
        let sent = try #require(await recorder.recorded().first)
        #expect(leaks(in: String(decoding: try JSONEncoder().encode(sent), as: UTF8.self)) == [])
        #expect(model.delivery.deliveryNotice?.hidden?.byKind[.name] == 2)
    }

    @Test("an online service gets placeholders and its answer comes back in words; a model on this Mac gets the text as it is")
    func onlineAI() async throws {
        let model = makeModel("hider-ai", hides: false)
        model.settings.hidesPersonalDataOnline = true
        let online = LanguageModelProviderChoice.custom(baseURL: URL(string: "https://llm.example.org/v1")!, model: "m")
        let local = LanguageModelProviderChoice.ollama(endpoint: URL(string: "http://127.0.0.1:11434")!, model: "m")
        try await MockLanguageModelStore.shared.withLease {
            await MockLanguageModelStore.shared.clear()
            for provider in [MockLanguageModelStore.Provider.custom, .ollama] {
                await MockLanguageModelStore.shared.install(provider: provider, response: MockLanguageModelResponse(text: "Call [NAME 1] on [phone 1]."))
            }
            let prompt = "Giulia Ferri: 347 555 0123"
            let answer = try await model.makeLanguageModel(choice: online, task: .summary, instructions: nil).respond(to: prompt)
            let sent = await MockLanguageModelStore.shared.lastPrompt(for: .custom) ?? ""
            _ = try await model.makeLanguageModel(choice: local, task: .summary, instructions: nil).respond(to: prompt)
            let sentLocally = await MockLanguageModelStore.shared.lastPrompt(for: .ollama)
            await MockLanguageModelStore.shared.clear()

            #expect(sent == "[NAME 1]: [PHONE 1]")
            #expect(answer == "Call Giulia Ferri on 347 555 0123.")
            #expect(sentLocally == prompt)
        }
    }

    @Test("an administrator's policy hides everything whatever the person switched off")
    func managed() async throws {
        let model = makeModel("hider-managed", hides: false, managed: ["hidePersonalData": true, "hidePersonalDataFromOnlineAI": true])
        model.settings.personalDataLeftKinds = Set(PersonalDataKind.choices)
        let hider = PersonalDataHider(model)
        #expect(hider.isOn && hider.hidesOnline)
        let text = await hider.outgoing(Self.transcript).transcript
        #expect(leaks(in: text.promptText) == [])
    }
}
