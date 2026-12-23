import CoreTransferable
import Foundation
import ParolaCore
import UniformTypeIdentifiers

enum TranscriptShareFile {
    static func write(title: String, text: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ParolaShare-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(fileName(for: title))
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }

    static func fileName(for title: String) -> String {
        safeName(for: title) + ".txt"
    }

    /// A title carries the two characters the file system reads as separators, so every export name strips them.
    static func safeName(for title: String) -> String {
        let cleaned = title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = capped(cleaned)
        return name.isEmpty ? "Transcript" : name
    }

    /// A file name stops at 255 bytes on many disks, and past it the write fails; the rest is room for an extension.
    private static func capped(_ name: String, maxBytes: Int = 200) -> String {
        var kept = ""
        for character in name {
            guard kept.utf8.count + character.utf8.count <= maxBytes else { break }
            kept.append(character)
        }
        return kept.trimmingCharacters(in: .whitespaces)
    }
}

/// A library row's transcript as a text file, read from its bundle only once a share target asks for it.
struct LibraryEntryShareFile: Transferable {
    let title: String
    let bundleURL: URL
    /// Set while personal data is hidden in what leaves the app.
    var finder: PersonalDataFinder?
    /// Told how much was hidden, once a target has asked for the file.
    var hidden: (@MainActor @Sendable (PersonalDataCount) -> Void)?

    /// What the share sheet calls it: the title may hold someone's name.
    var previewTitle: String { finder == nil ? title : String(localized: "Transcript") }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { file in
            SentTransferredFile(try await file.write(), allowAccessingOriginalFile: false)
        }
    }

    func write() async throws -> URL {
        let outgoing = try await Self.text(title: title, bundleURL: bundleURL, finder: finder)
        let url = try TranscriptShareFile.write(title: outgoing.title, text: outgoing.text)
        if let count = outgoing.count { await hidden?(count) }
        return url
    }

    /// The text a row hands out, its title and how much is hidden in them.
    static func text(title: String, bundleURL: URL, finder: PersonalDataFinder?) async throws -> (title: String, text: String, count: PersonalDataCount?) {
        guard let finder else { return (title, try ParolaDocument.readPlainText(at: bundleURL), nil) }
        let content = PersonalDataContent(transcript: try ParolaDocument.readSpokenTranscript(at: bundleURL), title: title)
        let search = await finder.search(content)
        let hidden = search.mask().hiding(content)
        return (hidden.title ?? "", TranscriptParagraphRule.plainText(of: hidden.transcript), search.count())
    }
}
