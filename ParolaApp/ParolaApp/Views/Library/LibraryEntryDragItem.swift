import AppKit
import CoreTransferable
import Foundation
import ParolaCore
import UniformTypeIdentifiers

extension UTType {
    static let parolaDocument = UTType(exportedAs: "app.parola.document")
    /// Rows the window lists put it on their drags, so the window never offers to open its own rows.
    static let parolaRowDrag = UTType(exportedAs: "app.parola.row-drag")
}

enum RowDrag {
    static func isFromThisApp(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.types?.contains(NSPasteboard.PasteboardType(UTType.parolaRowDrag.identifier)) ?? false
    }

    static func mark(_ provider: NSItemProvider) {
        provider.registerDataRepresentation(for: .parolaRowDrag) { load in
            load(Data(), nil)
            return nil
        }
    }

    /// Only the small data type the row put on its drag; the file representation that copies the bundle is never asked for.
    @MainActor static func strings(from providers: [NSItemProvider], type: UTType) async -> [String] {
        var found: [String] = []
        for provider in providers {
            let data: Data? = await withCheckedContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in continuation.resume(returning: data) }
            }
            if let data, let text = String(data: data, encoding: .utf8), !text.isEmpty { found.append(text) }
        }
        return found
    }
}

/// A library row dragged out of the window: a copy of its document under its title, or its text for a text target. While personal data is
/// hidden only the text goes, since the document holds the whole transcript and its audio.
struct LibraryEntryDragItem: Transferable, Identifiable {
    let id: LibraryEntry.ID
    let title: String
    let bundleURL: URL
    var finder: PersonalDataFinder?
    /// Told how much was hidden, once a target has taken the text.
    var hidden: (@MainActor @Sendable (PersonalDataCount) -> Void)?

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .parolaDocument) { item in
            SentTransferredFile(try item.writeCopy(), allowAccessingOriginalFile: false)
        }
        // The name goes with the text too, and the title may hold someone's.
        .suggestedFileName { $0.finder == nil ? $0.fileName : nil }
        .exportingCondition { $0.finder == nil }
        DataRepresentation(exportedContentType: .utf8PlainText) { item in
            let outgoing = try await LibraryEntryShareFile.text(title: item.title, bundleURL: item.bundleURL, finder: item.finder)
            if let count = outgoing.count { await item.hidden?(count) }
            return Data(outgoing.text.utf8)
        }
        DataRepresentation(exportedContentType: .parolaRowDrag) { item in Data(item.id.utf8) }
    }

    init(
        id: LibraryEntry.ID, title: String, bundleURL: URL, finder: PersonalDataFinder? = nil,
        hidden: (@MainActor @Sendable (PersonalDataCount) -> Void)? = nil
    ) {
        self.id = id
        self.title = title
        self.bundleURL = bundleURL
        self.finder = finder
        self.hidden = hidden
    }

    init(
        entry: LibraryEntry, showsAITitle: AITitles, finder: PersonalDataFinder? = nil,
        hidden: (@MainActor @Sendable (PersonalDataCount) -> Void)? = nil
    ) {
        self.init(
            id: entry.id,
            title: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: showsAITitle),
            bundleURL: entry.bundleURL,
            finder: finder,
            hidden: hidden
        )
    }

    var fileName: String {
        TranscriptShareFile.safeName(for: title) + ".parola"
    }

    private static let copyFolderPrefix = "ParolaDrag-"

    /// The receiver got its own copy at the drop, so a copy an hour old is read by nothing.
    static func sweepStaleCopies(in folder: URL = FileManager.default.temporaryDirectory, now: Date = .now) {
        let files = FileManager.default
        guard let items = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) else { return }
        for item in items where item.lastPathComponent.hasPrefix(copyFolderPrefix) {
            guard let created = try? item.resourceValues(forKeys: [.creationDateKey]).creationDate,
                  now.timeIntervalSince(created) > 3_600 else { continue }
            try? files.removeItem(at: item)
        }
    }

    func writeCopy() throws -> URL {
        Self.sweepStaleCopies()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(Self.copyFolderPrefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let copy = dir.appendingPathComponent(fileName, isDirectory: true)
        try FileManager.default.copyItem(at: bundleURL, to: copy)
        _ = try ParolaDocument.updateManifestIfChanged(at: copy) { manifest in
            manifest.speakerCandidates = nil
            manifest.speakerNameSuggestions = nil
        }
        try ParolaDocument.dropPreviousTranscript(at: copy)
        try ParolaDocument.dropReplacedContent(at: copy)
        return copy
    }
}
