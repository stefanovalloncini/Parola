import Foundation
import ParolaCore

enum TranscriptMail {
    static let bodyLimit = 20_000

    struct Draft: Equatable {
        let subject: String
        let body: String
    }

    private static let subjectLabels: Set<String> = ["subject", "oggetto", "betreff", "asunto", "objet"]

    /// A text that opens with a subject line gives the draft that subject and loses the line; any other goes whole, under `title`.
    static func draft(from text: String, title: String) -> Draft {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = text.split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let first = lines.first, let subject = subject(in: first) else { return Draft(subject: title, body: text) }
        return Draft(subject: subject, body: lines.dropFirst().joined().trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func subjectLineCount(in text: String) -> Int {
        text.split(whereSeparator: \.isNewline).count { subject(in: $0) != nil }
    }

    /// Models set the label in bold now and then, so Markdown's marks around either half go too.
    private static func subject(in line: Substring) -> String? {
        let marks = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "*"))
        guard let colon = line.firstIndex(of: ":"),
              subjectLabels.contains(line[..<colon].trimmingCharacters(in: marks).lowercased()) else { return nil }
        let subject = line[line.index(after: colon)...].trimmingCharacters(in: marks)
        return subject.isEmpty ? nil : subject
    }

    static func fitsInBody(_ text: String) -> Bool {
        text.count <= bodyLimit
    }

    static func body(of transcript: Transcript) async -> String {
        guard transcript.segments.count > TranscriptDerive.synchronousCap else {
            return TranscriptTimestampedText.render(transcript)
        }
        return await Task.detached(priority: .userInitiated) { TranscriptTimestampedText.render(transcript) }.value
    }

    static func mailtoURL(title: String, transcript: Transcript) -> URL? {
        mailtoURL(title: title, body: TranscriptTimestampedText.render(transcript))
    }

    static func mailtoURL(title: String, body: String) -> URL? {
        var components = URLComponents(string: "mailto:")
        components?.queryItems = [
            URLQueryItem(name: "subject", value: title),
            URLQueryItem(name: "body", value: body),
        ]
        return components?.url
    }
}
