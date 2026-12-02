import AppIntents
import Foundation
import Testing
@testable import ParolaCore

@MainActor
@Suite("Transcribe File options", .serialized)
struct TranscribeFileOptionsTests {
    struct Row: Sendable, CustomTestStringConvertible {
        var model: String?
        var language: String?
        var speakers: SpeakerDetectionChoice?
        var result: TranscribeFileResultChoice = .saveToLibrary
        var settings = TranscribeFileRequest.Settings(model: "openai_whisper-large-v3_turbo", language: "it", detectsSpeakers: false)
        var expected: TranscribeFileRequest.Settings
        var saves = true
        var testDescription: String { "model \(model ?? "-") language \(language ?? "-") speakers \(speakers?.rawValue ?? "-") \(result.rawValue)" }
    }

    nonisolated static let rows: [Row] = [
        Row(expected: .init(model: "openai_whisper-large-v3_turbo", language: "it", detectsSpeakers: false)),
        Row(model: "openai_whisper-base", expected: .init(model: "openai_whisper-base", language: "it", detectsSpeakers: false)),
        Row(language: TranscriptionLanguageEntity.automaticID, expected: .init(model: "openai_whisper-large-v3_turbo", language: nil, detectsSpeakers: false)),
        Row(language: "fr", expected: .init(model: "openai_whisper-large-v3_turbo", language: "fr", detectsSpeakers: false)),
        Row(speakers: .on, expected: .init(model: "openai_whisper-large-v3_turbo", language: "it", detectsSpeakers: true)),
        Row(speakers: .off, settings: .init(model: "openai_whisper-tiny", language: nil, detectsSpeakers: true),
            expected: .init(model: "openai_whisper-tiny", language: nil, detectsSpeakers: false)),
        Row(settings: .init(model: "openai_whisper-tiny", language: nil, detectsSpeakers: true),
            expected: .init(model: "openai_whisper-tiny", language: nil, detectsSpeakers: true)),
        Row(result: .textOnly, expected: .init(model: "openai_whisper-large-v3_turbo", language: "it", detectsSpeakers: false), saves: false),
    ]

    @Test("a choice the action leaves empty follows Parola's setting", arguments: rows)
    func mapping(_ row: Row) {
        let request = TranscribeFileRequest(
            model: row.model.map { TranscriptionModelEntity(id: $0) },
            language: row.language.map { TranscriptionLanguageEntity(id: $0) },
            speakers: row.speakers,
            result: row.result
        )

        #expect(request.applied(to: row.settings) == row.expected)
        #expect(request.savesToLibrary == row.saves)
        #expect(request.namesModel == (row.model != nil))
    }

    @Test("the action hands its choices to the app with the file")
    func performHandsTheChoices() async throws {
        defer { IntentPerformers.transcribeFile = nil }
        let src = FileManager.default.temporaryDirectory.appendingPathComponent("parola-intent-options-\(UUID().uuidString).wav")
        try Data("RIFFfake".utf8).write(to: src)
        defer { try? FileManager.default.removeItem(at: src) }
        let seen = RequestBox()
        IntentPerformers.transcribeFile = { url, request in
            seen.url = url
            seen.request = request
            return "words"
        }

        _ = try await TranscribeFileIntent(
            file: IntentFile(fileURL: src),
            model: TranscriptionModelEntity(id: "openai_whisper-base"),
            language: TranscriptionLanguageEntity(id: "fr"),
            speakers: .on,
            result: .textOnly
        ).perform()

        #expect(seen.url == src)
        let request = try #require(seen.request)
        #expect(request.applied(to: .init(model: "openai_whisper-tiny", language: nil, detectsSpeakers: false))
            == .init(model: "openai_whisper-base", language: "fr", detectsSpeakers: true))
        #expect(!request.savesToLibrary)
    }

    @Test("the editor offers the models this Mac holds and every language by name, Auto-detect first")
    func plainNames() async throws {
        defer { IntentPerformers.installedModels = nil }
        IntentPerformers.installedModels = { ["openai_whisper-base", "nvidia_parakeet-tdt-0.6b-v3", "my-own-model"] }

        let models = try await TranscriptionModelQuery().suggestedEntities()
        #expect(models.map(\.name) == ["Whisper Base", "Parakeet TDT 0.6B v3", "my-own-model"])
        #expect(try await TranscriptionModelQuery().entities(for: ["openai_whisper-small"]).map(\.name) == ["Whisper Small"])

        let languages = try await TranscriptionLanguageQuery().suggestedEntities()
        #expect(languages.first?.id == TranscriptionLanguageEntity.automaticID)
        #expect(languages.count == WhisperLanguages.codes.count + 1)
        let italian = try await TranscriptionLanguageQuery().entities(matching: "ital")
        #expect(italian.map(\.id).contains("it"))
        #expect(try await TranscriptionLanguageQuery().entities(for: ["xx", "de"]).map(\.id) == ["de"])
    }
}

@MainActor
private final class RequestBox {
    var url: URL?
    var request: TranscribeFileRequest?
}
