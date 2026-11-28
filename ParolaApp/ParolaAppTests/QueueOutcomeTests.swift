import Foundation
import Testing
@testable import Parola
import ParolaCore

@MainActor
@Suite("Queue outcome")
struct QueueOutcomeTests {
    private let english = Locale(identifier: "en_US")
    private let italian = Locale(identifier: "it_IT")
    private static let folder = URL(fileURLWithPath: "/tmp/QueueOutcomeTests/Videos")

    private func italianBundle() throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    private static func job(_ name: String, _ status: BatchJob.Status = .done, in folder: URL = folder) -> BatchJob {
        BatchJob(url: folder.appendingPathComponent("\(name).mp4"), status: status)
    }

    private static func beside(_ job: BatchJob, _ extensions: [String] = ["txt", "srt"]) -> BatchJobExports {
        BatchJobExports(written: extensions.map { job.url.deletingPathExtension().appendingPathExtension($0) })
    }

    @Test("a finished batch says how many transcripts it saved and where its files went")
    func summaryCountsTranscriptsAndFiles() throws {
        let jobs = ["a", "b", "c", "d"].map { Self.job($0) }
        let exports = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, Self.beside($0)) })

        let summary = try #require(QueueOutcome.summary(jobs: jobs, exports: exports, folderName: nil, locale: english))

        #expect(summary.text == "4 transcripts saved to the Library · 8 files next to the originals")
        #expect(summary.reveal.count == 1)
        #expect(summary.reveal.first?.files.count == 8)
    }

    @Test("files in several folders get one Finder item per folder")
    func revealGroupsByFolder() throws {
        let other = URL(fileURLWithPath: "/tmp/QueueOutcomeTests/Audio")
        let jobs = [Self.job("a"), Self.job("b", in: other)]
        let exports = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, Self.beside($0, ["srt"])) })

        let summary = try #require(QueueOutcome.summary(jobs: jobs, exports: exports, folderName: "Interviews", locale: english))

        #expect(summary.text == "2 transcripts saved to Interviews · 2 files next to the originals")
        #expect(summary.reveal.map(\.folder.lastPathComponent) == ["Videos", "Audio"])
    }

    @Test("no summary while a file is still queued or running, or when nothing finished")
    func summaryWaitsForTheRun() {
        #expect(QueueOutcome.summary(jobs: [Self.job("a"), Self.job("b", .transcribing)], exports: [:], folderName: nil) == nil)
        #expect(QueueOutcome.summary(jobs: [Self.job("a"), Self.job("b", .pending)], exports: [:], folderName: nil) == nil)
        #expect(QueueOutcome.summary(jobs: [Self.job("a", .failed), Self.job("b", .cancelled)], exports: [:], folderName: nil) == nil)
    }

    @Test("files that couldn't be written are counted, and a batch without presets names only the Library")
    func summaryCountsFailures() throws {
        let saved = Self.job("a")
        let refused = Self.job("b")
        let exports = [
            saved.id: Self.beside(saved, ["srt"]),
            refused.id: BatchJobExports(failedExtensions: ["txt", "srt"], failure: "Permission denied"),
        ]

        let summary = try #require(QueueOutcome.summary(jobs: [saved, refused], exports: exports, folderName: nil, locale: english))
        #expect(summary.text == "2 transcripts saved to the Library · 1 file next to the original · 2 files couldn't be saved")

        let plain = try #require(QueueOutcome.summary(jobs: [Self.job("c")], exports: [:], folderName: nil, locale: english))
        #expect(plain.text == "1 transcript saved to the Library")
        #expect(plain.reveal.isEmpty)
    }

    @Test("before a run the Queue says where transcripts and preset files go")
    func destinationLine() {
        #expect(QueueOutcome.destination(extensions: [], folderName: nil, locale: english)
            == "Each transcript is saved to the Library.")
        #expect(QueueOutcome.destination(extensions: ["txt", "srt", "srt"], folderName: nil, locale: english)
            == "Each transcript is saved to the Library, with .txt and .srt next to the original file.")
        #expect(QueueOutcome.destination(extensions: ["srt"], folderName: "Interviews", locale: english)
            == "Each transcript is saved to Interviews, with .srt next to the original file.")
    }

    @Test("the destination and the summary read in Italian")
    func italianCopy() throws {
        let bundle = try italianBundle()
        let jobs = ["a", "b", "c", "d"].map { Self.job($0) }
        let exports = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, Self.beside($0)) })

        let summary = QueueOutcome.summary(jobs: jobs, exports: exports, folderName: nil, bundle: bundle, locale: italian)

        #expect(summary?.text == "4 trascrizioni salvate nella Libreria · 8 file accanto agli originali")
        #expect(QueueOutcome.destination(extensions: ["txt", "srt"], folderName: "Interviste", bundle: bundle, locale: italian)
            == "Ogni trascrizione viene salvata in Interviste, con .txt e .srt accanto al file originale.")
        #expect(QueueOutcome.exportFailure(BatchJobExports(failedExtensions: ["srt"]), bundle: bundle, locale: italian)
            == "Impossibile salvare .srt accanto al file")
    }

    @Test("a finished row whose files failed says which, and turns its glyph to a warning")
    func rowSaysItsExportFailed() throws {
        let failure = try #require(QueueOutcome.exportFailure(BatchJobExports(failedExtensions: ["txt", "srt"]), locale: english))

        #expect(BatchJobStatus.text(status: .done, progress: 1, error: nil, segmentCount: 12, exportFailure: failure)
            == "Completed · Couldn't save .txt and .srt next to the file")
        #expect(BatchJobStatus.symbol(for: .done, exportFailed: true) == "exclamationmark.triangle.fill")
        #expect(BatchJobStatus.symbol(for: .done) == "checkmark.circle.fill")
        #expect(QueueOutcome.exportFailure(BatchJobExports(written: [URL(fileURLWithPath: "/tmp/a.srt")])) == nil)
    }

    @Test("Reveal in Finder selects a finished file's exports, or the file when it has none")
    func revealPicksExports() {
        let exported = Self.job("a")
        let bare = Self.job("b")
        let files = Self.beside(exported)

        #expect(QueueRowMenu.revealed([exported, bare], exports: [exported.id: files]) == files.written + [bare.url])
    }
}
