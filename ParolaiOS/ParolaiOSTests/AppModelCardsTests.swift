import Foundation
import os
import Testing
@testable import Parola
import ParolaCore

@Suite("Card metadata on iPhone")
@MainActor
struct AppModelCardsTests {
    private func makeModel() throws -> AppModel {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-cards-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return AppModel(libraryURL: folder, defaults: temporaryDefaults())
    }

    private func addEntry(to model: AppModel, title: String? = nil, titleSource: TitleSource? = nil) async throws -> LibraryEntry {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: "We talked about the launch plan for the spring release.")],
            language: "en", modelName: "base"
        )
        return try await model.library.add(transcript: transcript, audioSource: nil, title: title, titleSource: titleSource)
    }

    @Test("Nothing is generated when the on-device model is unavailable", .timeLimit(.minutes(1)))
    func unavailableModelSkips() async throws {
        let model = try makeModel()
        let calls = OSAllocatedUnfairLock(initialState: 0)
        model.cardModelIsAvailable = { false }
        model.generateCardMetadata = { _ in
            calls.withLock { $0 += 1 }
            return CardMetadata(title: "Launch plan", summary: "The spring release.")
        }
        let entry = try await addEntry(to: model)

        await model.queueCardMetadata(for: entry.id).value

        #expect(calls.withLock { $0 } == 0)
        #expect(try await model.library.load(entry.id).entry.aiTitle == nil)
    }

    @Test("A title the user typed stays, and the card gets its own title and summary", .timeLimit(.minutes(1)))
    func typedTitleStays() async throws {
        let model = try makeModel()
        model.cardModelIsAvailable = { true }
        model.generateCardMetadata = { _ in CardMetadata(title: "Launch plan", summary: "The spring release.") }
        let entry = try await addEntry(to: model, title: "Monday notes", titleSource: .user)

        await model.queueCardMetadata(for: entry.id).value

        let saved = try await model.library.load(entry.id).entry
        #expect(saved.manifest.title == "Monday notes")
        #expect(saved.manifest.titleSource == .user)
        #expect(saved.aiTitle == "Launch plan")
        #expect(saved.shortSummary == "The spring release.")
    }

    @Test("Turning the setting off skips the step", .timeLimit(.minutes(1)))
    func settingOffSkips() async throws {
        let model = try makeModel()
        model.settings.generatesCardMetadata = false
        let calls = OSAllocatedUnfairLock(initialState: 0)
        model.cardModelIsAvailable = { true }
        model.generateCardMetadata = { _ in
            calls.withLock { $0 += 1 }
            return CardMetadata(title: "Launch plan", summary: "The spring release.")
        }
        let entry = try await addEntry(to: model)

        await model.queueCardMetadata(for: entry.id).value

        #expect(calls.withLock { $0 } == 0)
    }

    @Test("An interrupted card is retried for entries with no title of their own, a few at a time", .timeLimit(.minutes(1)))
    func retriesMissingCards() async throws {
        let model = try makeModel()
        model.cardModelIsAvailable = { true }
        model.generateCardMetadata = { _ in CardMetadata(title: "Launch plan", summary: "The spring release.") }
        let typed = try await addEntry(to: model, title: "Monday notes", titleSource: .user)
        var plain: [LibraryEntry] = []
        for _ in 0..<5 { plain.append(try await addEntry(to: model)) }
        await model.saveDictation("Remember to call the plumber about the kitchen sink on Tuesday.", heard: Fixtures.makeTranscript())
        let dictated = try #require(await model.library.list().first { $0.category == .dictation })

        let retried = await model.retryMissingCardMetadata()
        await model.cardMetadataTail?.value

        #expect(retried.count == AppModel.cardRetriesPerActivation)
        #expect(!retried.contains(typed.id))
        #expect(!retried.contains(dictated.id))
        #expect(try await model.library.load(dictated.id).document.transcript.text == "Remember to call the plumber about the kitchen sink on Tuesday.")
        #expect(try await model.library.load(typed.id).entry.aiTitle == nil)
        for id in retried { #expect(try await model.library.load(id).entry.aiTitle == "Launch plan") }

        let again = await model.retryMissingCardMetadata()
        #expect(Set(again).isDisjoint(with: retried))
    }
}
