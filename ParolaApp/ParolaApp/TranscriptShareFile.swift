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

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { file in
            let text = try ParolaDocument.readPlainText(at: file.bundleURL)
            return SentTransferredFile(
                try TranscriptShareFile.write(title: file.title, text: text), allowAccessingOriginalFile: false
            )
        }
    }
}
