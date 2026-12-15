import Foundation
import ParolaCore
import UniformTypeIdentifiers

/// File ▸ Import Meetings from CSV… and Export Library as CSV…. Imported meetings become entries without audio, after a sheet that counts them.
@MainActor
@Observable
final class MeetingCSVController {
    /// A file read and waiting on the sheet's Import or Cancel.
    struct Preview: Identifiable, Sendable {
        let id = UUID()
        let reading: MeetingCSV.Reading
        let folderID: UUID?
    }

    private(set) var preview: Preview?
    /// A read, an import or an export is running; each waits for the one before.
    private(set) var isBusy = false
    @ObservationIgnored private weak var model: AppModel?

    init(model: AppModel) {
        self.model = model
    }

    @discardableResult
    func chooseFileToImport(into folderID: UUID?) -> Task<Void, Never>? {
        guard let model, !isBusy else { return nil }
        return Task { [weak self] in
            let picked = await model.filePicker.chooseInputFiles(allowedTypes: [.commaSeparatedText], allowsMultiple: false)
            guard let url = picked.first else { return }
            await self?.read(url, into: folderID)
        }
    }

    func read(_ url: URL, into folderID: UUID?) async {
        guard let model, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        let known = await model.library.importedIDs()
        do {
            let reading = try await OffMain.io { try MeetingCSV.read(Data(contentsOf: url), knownIDs: known) }
            preview = Preview(reading: reading, folderID: folderID)
        } catch let refusal as MeetingCSV.Refusal {
            model.warn(Self.message(for: refusal, file: url.lastPathComponent), title: .meetingsNotImported)
        } catch {
            model.warn(FailureText.message(for: error), title: .meetingsNotImported)
        }
    }

    func cancelPreview() {
        preview = nil
    }

    /// Lands each previewed meeting; a row whose id the library took since the preview is left out. The task answers how many were added.
    @discardableResult
    func importPreviewed() -> Task<Int, Never>? {
        guard let model, let preview, !isBusy else { return nil }
        self.preview = nil
        guard !preview.reading.records.isEmpty else { return nil }
        isBusy = true
        let category: EntryCategory = model.features.isEnabled(.meetings) ? .meeting : .transcription
        return Task { [weak self] in
            var known = await model.library.importedIDs()
            var added = 0
            for record in preview.reading.records where known.insert(record.id).inserted {
                var landing = RunLanding(
                    kind: .imported, transcript: record.transcript, category: category, title: record.title,
                    titleSource: .source, folderID: preview.folderID
                )
                landing.imported = record.imported
                if (try? await model.land(landing).value) != nil { added += 1 }
            }
            self?.isBusy = false
            return added
        }
    }

    /// Writes these entries, or every entry when none are given, to one CSV file the user picks.
    @discardableResult
    func exportLibrary(_ ids: [LibraryEntry.ID]) -> Task<Void, Never>? {
        guard let model, !isBusy else { return nil }
        let entries = ids.isEmpty ? model.libraryEntries : ids.compactMap { model.libraryEntry(id: $0) }
        guard !entries.isEmpty else { return nil }
        isBusy = true
        let showsAITitle = model.settings.showAITitles
        return Task { [weak self] in
            defer { self?.isBusy = false }
            guard let url = await model.filePicker.chooseSaveDestination(
                suggestedName: String(localized: "Library") + ".csv", allowedTypes: [.commaSeparatedText]
            ) else { return }
            var records: [MeetingRecord] = []
            for entry in entries {
                guard let loaded = try? await model.library.load(entry.id) else { continue }
                records.append(MeetingRecord(loaded, title: LibraryEntryDisplay.listTitle(for: loaded.entry, showsAITitle: showsAITitle)))
            }
            let written = records
            do {
                try await OffMain.io {
                    try Data(MeetingCSV.write(written).utf8).write(to: url, options: .atomic)
                    OutputMarker.mark(url)
                }
            } catch {
                ParolaLog.error(.export, "library CSV export failed", [.error: .error(error)])
                model.warn(FailureText.message(for: error), title: .csvNotExported)
            }
        }
    }

    nonisolated static func message(for refusal: MeetingCSV.Refusal, file: String, bundle: Bundle = .main) -> String {
        switch refusal {
        case .notText:
            String(localized: "\(file) isn't text Parola can read. Save it as CSV in UTF-8 and try again.", bundle: bundle)
        case .noHeader:
            String(localized: "\(file) is empty, so there are no meetings to import.", bundle: bundle)
        case .missingColumns:
            String(localized: "\(file) needs columns named id, title and created in its first row.", bundle: bundle)
        }
    }
}
