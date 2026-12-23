import Foundation
import ParolaCore
import UniformTypeIdentifiers

/// File ▸ Import Meetings from CSV… and Export Library as CSV…. Imported meetings become entries without audio, after a sheet that counts them,
/// and start no AI work of their own.
@MainActor
@Observable
final class MeetingCSVController {
    /// A file read and waiting on the sheet's Import or Cancel.
    struct Preview: Identifiable, Sendable {
        let id = UUID()
        let reading: MeetingCSV.Reading
        let folderID: UUID?
    }

    struct Outcome: Equatable, Sendable {
        var imported = 0
        var skipped = 0
        /// Rows a Cancel or a failed save left out.
        var notImported = 0
        var failure: String?
    }

    enum Stage: Equatable, Sendable {
        case reviewing
        case importing(done: Int, total: Int)
        case finished(Outcome)
    }

    /// The library list is read again after this many saved rows, and once at the end.
    static let refreshEvery = 250

    private(set) var preview: Preview?
    private(set) var stage = Stage.reviewing
    /// A read, an import or an export is running; each waits for the one before.
    private(set) var isBusy = false
    @ObservationIgnored private var stopRequested = false
    @ObservationIgnored private weak var model: AppModel?

    init(model: AppModel) {
        self.model = model
    }

    /// Two or more selected rows are exported on their own; one selected row is only where the cursor is, so the whole library goes.
    nonisolated static func exportsSelection(_ ids: [LibraryEntry.ID]) -> Bool {
        ids.count > 1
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
        let known = await model.library.knownRows()
        do {
            let reading = try await OffMain.io { try MeetingCSV.read(Data(contentsOf: url), known: known) }
            stage = .reviewing
            preview = Preview(reading: reading, folderID: folderID)
        } catch let refusal as MeetingCSV.Refusal {
            model.warn(Self.message(for: refusal, file: url.lastPathComponent), title: .meetingsNotImported)
        } catch {
            model.warn(FailureText.message(for: error), title: .meetingsNotImported)
        }
    }

    /// The sheet's Cancel or Done: an import running stops after the row it is saving, and the rows saved stay.
    func close() {
        if case .importing = stage {
            stopRequested = true
            return
        }
        preview = nil
        stage = .reviewing
    }

    /// Saves the previewed meetings one after the other, reading the library list again every few hundred rows rather than per row.
    /// A row the library took since the preview is skipped; the first save that fails stops the import.
    @discardableResult
    func importPreviewed() -> Task<Outcome, Never>? {
        guard let model, let preview, stage == .reviewing, !isBusy else { return nil }
        let records = preview.reading.records
        guard !records.isEmpty else {
            close()
            return nil
        }
        isBusy = true
        stopRequested = false
        stage = .importing(done: 0, total: records.count)
        let meetingsShown = model.features.isEnabled(.meetings)
        let folderID = model.libraryFolders.resolved(preview.folderID)
        let library = model.library
        model.labels.colorNewLabels(records.flatMap(\.labels))
        return Task { [weak self] in
            var known = await library.knownRows()
            var outcome = Outcome(skipped: preview.reading.skippedCount)
            var savedSinceRefresh = 0
            for (index, record) in records.enumerated() {
                if self?.stopRequested ?? true {
                    outcome.notImported = records.count - index
                    break
                }
                if known.contains(record) {
                    outcome.skipped += 1
                } else {
                    do {
                        _ = try await library.add(
                            transcript: record.transcript, audioSource: nil,
                            category: Self.category(of: record, meetingsShown: meetingsShown),
                            title: record.title, titleSource: .source, takeNotes: record.takeNotes, folderID: folderID,
                            imported: record.imported
                        )
                    } catch {
                        ParolaLog.error(.library, "a CSV meeting could not be saved", [.error: .error(error)])
                        outcome.failure = FailureText.message(for: error)
                        outcome.notImported = records.count - index
                        break
                    }
                    known.insert(record)
                    outcome.imported += 1
                    savedSinceRefresh += 1
                }
                self?.stage = .importing(done: index + 1, total: records.count)
                if savedSinceRefresh >= Self.refreshEvery {
                    savedSinceRefresh = 0
                    model.refreshLibrary()
                }
            }
            if outcome.imported > 0 { model.refreshLibrary() }
            self?.stage = .finished(outcome)
            self?.isBusy = false
            return outcome
        }
    }

    nonisolated static func category(of record: MeetingRecord, meetingsShown: Bool) -> EntryCategory {
        switch record.kind {
        case .transcription?: .transcription
        case .meeting?, .dictation?, nil: meetingsShown ? .meeting : .transcription
        }
    }

    /// What an export of these selected rows writes: two or more of them, or else the whole library; dictations stay out.
    func entriesToExport(_ selected: [LibraryEntry.ID]) -> [LibraryEntry] {
        guard let model else { return [] }
        let chosen = Self.exportsSelection(selected) ? selected.compactMap { model.libraryEntry(id: $0) } : model.libraryEntries
        return chosen.filter { $0.category != .dictation }
    }

    /// Writes `entriesToExport` to one CSV file the user picks.
    @discardableResult
    func exportLibrary(_ selected: [LibraryEntry.ID]) -> Task<Void, Never>? {
        guard let model, !isBusy else { return nil }
        let entries = entriesToExport(selected)
        guard !entries.isEmpty else { return nil }
        isBusy = true
        let showsAITitle = model.settings.showAITitles
        let name = Self.exportsSelection(selected) ? String(localized: "Recordings") : String(localized: "Library")
        return Task { [weak self] in
            defer { self?.isBusy = false }
            guard let url = await model.filePicker.chooseSaveDestination(
                suggestedName: name + ".csv", allowedTypes: [.commaSeparatedText]
            ) else { return }
            let job = model.sideWork.begin(String(localized: "Saving “\(url.lastPathComponent)”…"))
            defer { model.sideWork.end(job) }
            let finder = PersonalDataHider(model).finder
            var mask: PersonalDataMask?
            var hidden: PersonalDataCount?
            var records: [MeetingRecord] = []
            var failures: [ExportNotice.Failure] = []
            for (index, entry) in entries.enumerated() {
                model.sideWork.progress(job, Double(index) / Double(entries.count))
                do {
                    let loaded = try await model.library.load(entry.id)
                    var record = MeetingRecord(loaded, title: LibraryEntryDisplay.listTitle(for: loaded.entry, showsAITitle: showsAITitle))
                    if let finder {
                        let outgoing = await record.hidingPersonalData(with: finder, after: mask)
                        (record, mask) = (outgoing.record, outgoing.mask)
                        hidden = PersonalDataCount.sum(hidden, outgoing.count)
                    }
                    records.append(record)
                } catch {
                    ParolaLog.error(.export, "a transcript was left out of the library CSV", [.error: .error(error)])
                    failures.append(ExportNotice.Failure(
                        name: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: showsAITitle),
                        reason: FailureText.message(for: error)
                    ))
                }
            }
            let written = records
            do {
                try await OffMain.io {
                    try Data(MeetingCSV.write(written).utf8).write(to: url, options: .atomic)
                    OutputMarker.mark(url)
                }
                if !failures.isEmpty {
                    model.exportNotice = .bulk(exported: written.count, of: entries.count, failures: failures, folder: url)
                } else {
                    model.show(.saved(url, hiding: hidden))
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
        case .unclosedQuote(let line):
            String(localized: "\(file) has a quote that never closes, starting on line \(line).", bundle: bundle)
        }
    }
}
