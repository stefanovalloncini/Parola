import Foundation

/// An email as a prompt writes it: its subject and the message under it.
public struct EmailDraft: Equatable, Sendable {
    public let subject: String
    public let body: String

    private static let subjectLabels: Set<String> = ["subject", "oggetto", "betreff", "asunto", "objet"]

    public init(subject: String, body: String) {
        self.subject = subject
        self.body = body
    }

    /// A text that opens with a subject line gives the draft that subject and loses the line; any other goes whole, under `title`.
    public init(from text: String, title: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = text.split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let first = lines.first, let subject = Self.subject(in: first) else {
            self.init(subject: title, body: text)
            return
        }
        self.init(subject: subject, body: lines.dropFirst().joined().trimmingCharacters(in: .whitespacesAndNewlines))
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
}
