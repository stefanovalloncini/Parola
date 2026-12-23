import Foundation
import SwiftUI
import ParolaCore

extension AppModel {
    /// Renames in what the library holds, not in the page's copy, which can lack a summary or a chat saved since; returns the result.
    /// Labels that end up under one name are one speaker from then on.
    func applySpeakerRenames(_ renames: [String: String], on transcript: Transcript, entryID: LibraryEntry.ID) async -> Transcript {
        let labels = transcript.uniqueSpeakers
        var spelled: [String: String] = [:]
        for typed in Set(renames.values) where !typed.allSatisfy(\.isWhitespace) {
            spelled[typed] = await spelling(of: typed, among: labels)
        }
        let names = renames.compactMapValues { spelled[$0] }
        do {
            return try await library.mutateTranscript(for: entryID) { $0 = $0.renamingSpeakers(names) }
        } catch {
            lastError = FailureText.message(for: error)
            return transcript
        }
    }

    /// Names the one turn a line is part of and leaves the speaker their other turns. A line the library holds differently by now is left alone.
    func nameTurn(at line: TranscriptSegment, _ typed: String, on transcript: Transcript, entryID: LibraryEntry.ID) async -> Transcript {
        guard let label = line.speaker, !typed.allSatisfy(\.isWhitespace) else { return transcript }
        let name = await spelling(of: typed, among: transcript.uniqueSpeakers)
        do {
            let stored = try await library.mutateTranscript(for: entryID) { stored in
                guard let held = stored.segments.first(where: { $0.id == line.id }),
                      held.speaker == label, held.text == line.text, held.start == line.start else { return }
                let turn = SpeakerTurns(of: label, in: stored.segments, chapters: []).lines(at: line.id)
                stored = stored.assigningSpeaker(name, toSegments: turn)
            }
            guard stored.segments.contains(where: { $0.id == line.id && $0.text == line.text && $0.speaker == name }) else {
                throw LibraryStore.LibraryError.staleContent(entryID)
            }
            return stored
        } catch {
            lastError = FailureText.message(for: error)
            return transcript
        }
    }

    /// The name as the people list spells it, counted as a use. Another speaker of the transcript is no new person.
    private func spelling(of typed: String, among labels: [String]) async -> String {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !labels.contains(name) else { return name }
        return await peopleStore.recordUsage(name: name).name
    }
}
