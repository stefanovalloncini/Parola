import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Jump to the next unnamed speaker")
struct UnnamedSpeakerJumpTests {
    private static func transcript(_ speakers: [String]) -> Transcript {
        Transcript(
            segments: speakers.enumerated().map { index, speaker in
                TranscriptSegment(id: index, start: Double(index * 10), end: Double(index * 10 + 9), text: "line \(index)", speaker: speaker)
            },
            language: "en",
            modelName: "stub",
            durationSeconds: Double(speakers.count * 10)
        )
    }

    private func openEntry(_ speakers: [String], label: String) async throws -> AppModel {
        let model = PeopleTestSupport.makeModel("unnamed-\(label)")
        let entry = try await model.library.add(transcript: Self.transcript(speakers), audioSource: nil, source: .file)
        await model.refreshLibraryAndWait()
        try await PeopleTestSupport.open(model, entry: entry)
        return model
    }

    @Test("each press selects the first line of the next speaker without a person, in order, and wraps at the end")
    func walksTheUnnamedSpeakers() async throws {
        let model = try await openEntry(
            ["Speaker 1", "Anna", "Speaker 2", "Speaker 1", "Speaker 3", "Speaker 4", "Speaker 5", "Speaker 2"], label: "walk"
        )
        await model.peopleController.assignSpeaker(label: "Speaker 3", toNewPersonNamed: "Bruno")
        await model.peopleController.assignSpeaker(label: "Speaker 4", toNewPersonNamed: "Speaker 4")

        model.peopleController.jumpToNextUnnamedSpeaker()
        #expect(model.currentSegmentID == 0)
        #expect(model.pendingRevealSegmentID == 0)
        model.peopleController.jumpToNextUnnamedSpeaker()
        #expect(model.currentSegmentID == 2)
        #expect(model.currentTimeSeconds == 20)
        model.peopleController.jumpToNextUnnamedSpeaker()
        #expect(model.currentSegmentID == 6)
        model.peopleController.jumpToNextUnnamedSpeaker()
        #expect(model.currentSegmentID == 0)
        #expect(model.exportNotice == nil)
    }

    @Test("with every speaker named, nothing moves and the window says so")
    func saysWhenEverySpeakerHasAName() async throws {
        let model = try await openEntry(["Speaker 1", "Anna", "Speaker 1"], label: "none")
        await model.peopleController.assignSpeaker(label: "Speaker 1", toNewPersonNamed: "Bruno")
        model.currentSegmentID = 1

        model.peopleController.jumpToNextUnnamedSpeaker()

        #expect(model.currentSegmentID == 1)
        #expect(model.exportNotice?.message == "Every speaker has a name.")
    }

    private func source(_ name: String) throws -> String {
        let path = #filePath.replacingOccurrences(
            of: "ParolaAppTests/UnnamedSpeakerJumpTests.swift",
            with: "ParolaApp/\(name).swift"
        )
        return try String(contentsOfFile: path, encoding: .utf8).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @Test("the Transcript menu has it after Jump to Next Speaker, on ⌥⌘J, and the shortcut list names it")
    func menuItemAndKey() throws {
        let commands = try source("Views/AppCommands")
        let next = try #require(commands.range(of: #"Button("Jump to Next Speaker")"#))
        let unnamed = try #require(commands.range(
            of: #"Button("Jump to Next Unnamed Speaker") { model.peopleController.jumpToNextUnnamedSpeaker() } .keyboardShortcut("j", modifiers: [.command, .option])"#
        ))
        let time = try #require(commands.range(of: #"Button("Jump to Time…")"#))
        #expect(next.upperBound < unnamed.lowerBound && unnamed.upperBound < time.lowerBound)
        let entries = ShortcutCatalog.sections(features: .all).flatMap(\.entries)
        let listed = entries.first { $0.keys == "⌘ ⌥ J" }
        #expect(listed?.label == "Jump to Next Unnamed Speaker")
    }
}
