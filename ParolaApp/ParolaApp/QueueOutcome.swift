import Foundation
import ParolaCore

/// What a finished job's export presets left on disk, and the formats they couldn't write.
struct BatchJobExports: Equatable, Sendable {
    var written: [URL] = []
    var failedExtensions: [String] = []
    var failure: String?

    init(written: [URL] = [], failedExtensions: [String] = [], failure: String? = nil) {
        self.written = written
        self.failedExtensions = failedExtensions
        self.failure = failure
    }

    init(_ results: [ExportJobResult]) {
        written = results.compactMap(\.written)
        failedExtensions = QueueOutcome.unique(results.filter { $0.error != nil }.map(\.job.spec.format.fileExtension))
        failure = results.lazy.compactMap(\.error).first.map { FailureText.message(for: $0) }
    }

    var writtenExtensions: [String] { QueueOutcome.unique(written.map(\.pathExtension)) }
}

/// The Finder folder a finished batch wrote into, with the files to select there.
struct QueueRevealGroup: Equatable {
    let folder: URL
    let files: [URL]
}

struct QueueSummary: Equatable {
    let text: String
    let reveal: [QueueRevealGroup]
}

/// Where a batch's transcripts go before it runs, and where they went once it is done.
enum QueueOutcome {
    /// How many of the Queue's rows are links.
    enum QueuedLinks {
        case none, some, all

        init(_ jobs: [BatchJob]) {
            let links = jobs.count { $0.url.isWebLink }
            self = links == 0 ? .none : links == jobs.count ? .all : .some
        }
    }

    /// The presets are written beside a file; a link has none, so its row promises nothing there.
    static func destination(
        extensions: [String], folderName: String?, links: QueuedLinks = .none, bundle: Bundle = .main, locale: Locale = AppFormat.locale
    ) -> String {
        let files = links == .all ? nil : formatList(extensions, locale: locale)
        if links == .some, let files {
            guard let folder = folderName else {
                return String(
                    localized: "Each transcript is saved to the Library. Files also get \(files) next to the original.", bundle: bundle, locale: locale
                )
            }
            return String(
                localized: "Each transcript is saved to \(folder). Files also get \(files) next to the original.", bundle: bundle, locale: locale
            )
        }
        switch (folderName, files) {
        case (nil, nil):
            return String(localized: "Each transcript is saved to the Library.", bundle: bundle, locale: locale)
        case (let folder?, nil):
            return String(localized: "Each transcript is saved to \(folder).", bundle: bundle, locale: locale)
        case (nil, let files?):
            return String(
                localized: "Each transcript is saved to the Library, with \(files) next to the original file.",
                bundle: bundle, locale: locale
            )
        case (let folder?, let files?):
            return String(
                localized: "Each transcript is saved to \(folder), with \(files) next to the original file.",
                bundle: bundle, locale: locale
            )
        }
    }

    /// Nil while anything is still queued or running, and when nothing finished.
    static func summary(
        jobs: [BatchJob], exports: [BatchJob.ID: BatchJobExports], folderName: String?,
        bundle: Bundle = .main, locale: Locale = AppFormat.locale
    ) -> QueueSummary? {
        guard !jobs.contains(where: { $0.status == .pending || $0.status == .transcribing }) else { return nil }
        let done = jobs.filter { $0.status == .done }
        guard !done.isEmpty else { return nil }
        let written = done.flatMap { exports[$0.id]?.written ?? [] }
        let failed = done.reduce(0) { $0 + (exports[$1.id]?.failedExtensions.count ?? 0) }
        let reveal = revealGroups(written)
        let besideOriginals = done.allSatisfy { job in
            let home = job.url.deletingLastPathComponent().standardizedFileURL
            return (exports[job.id]?.written ?? []).allSatisfy { $0.deletingLastPathComponent().standardizedFileURL == home }
        }
        var parts = [saved(done.count, folderName: folderName, bundle: bundle, locale: locale)]
        if !written.isEmpty {
            if besideOriginals {
                parts.append(written.count == 1
                    ? String(localized: "1 file next to the original", bundle: bundle, locale: locale)
                    : String(localized: "\(written.count) files next to the originals", bundle: bundle, locale: locale))
            } else if reveal.count == 1, let folder = reveal.first?.folder.lastPathComponent {
                parts.append(written.count == 1
                    ? String(localized: "1 file in \(folder)", bundle: bundle, locale: locale)
                    : String(localized: "\(written.count) files in \(folder)", bundle: bundle, locale: locale))
            } else {
                parts.append(written.count == 1
                    ? String(localized: "1 exported file", bundle: bundle, locale: locale)
                    : String(localized: "\(written.count) exported files", bundle: bundle, locale: locale))
            }
        }
        if failed > 0 {
            parts.append(failed == 1
                ? String(localized: "1 file couldn't be saved", bundle: bundle, locale: locale)
                : String(localized: "\(failed) files couldn't be saved", bundle: bundle, locale: locale))
        }
        return QueueSummary(text: parts.joined(separator: " · "), reveal: reveal)
    }

    /// A finished row whose presets failed says which files are missing; the reason goes in its help tag.
    static func exportFailure(_ exports: BatchJobExports, bundle: Bundle = .main, locale: Locale = AppFormat.locale) -> String? {
        guard let files = formatList(exports.failedExtensions, locale: locale) else { return nil }
        return String(localized: "Couldn't save \(files) next to the file", bundle: bundle, locale: locale)
    }

    /// What VoiceOver adds to a finished row's status, since the format chips are only drawn.
    static func besideFile(_ exports: BatchJobExports, bundle: Bundle = .main, locale: Locale = AppFormat.locale) -> String? {
        guard let files = formatList(exports.writtenExtensions, locale: locale) else { return nil }
        return String(localized: "\(files) next to the file", bundle: bundle, locale: locale)
    }

    static func revealGroups(_ files: [URL]) -> [QueueRevealGroup] {
        var order: [URL] = []
        var grouped: [URL: [URL]] = [:]
        for file in files {
            let folder = file.deletingLastPathComponent().standardizedFileURL
            if grouped[folder] == nil { order.append(folder) }
            grouped[folder, default: []].append(file)
        }
        return order.map { QueueRevealGroup(folder: $0, files: grouped[$0] ?? []) }
    }

    static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private static func saved(_ count: Int, folderName: String?, bundle: Bundle, locale: Locale) -> String {
        switch (count, folderName) {
        case (1, nil): String(localized: "1 transcript saved to the Library", bundle: bundle, locale: locale)
        case (_, nil): String(localized: "\(count) transcripts saved to the Library", bundle: bundle, locale: locale)
        case (1, let folder?): String(localized: "1 transcript saved to \(folder)", bundle: bundle, locale: locale)
        case (_, let folder?): String(localized: "\(count) transcripts saved to \(folder)", bundle: bundle, locale: locale)
        }
    }

    private static func formatList(_ extensions: [String], locale: Locale) -> String? {
        let dotted = unique(extensions).map { ".\($0)" }
        guard !dotted.isEmpty else { return nil }
        return dotted.formatted(.list(type: .and).locale(locale))
    }
}
