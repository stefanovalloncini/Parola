import Foundation
import ParolaCore

enum BatchProgress {
    /// Nothing queued or running means the batch is settled, and a frozen "3 of 3" would only add noise.
    static func counts(for jobs: [BatchJob]) -> (finished: Int, total: Int)? {
        guard jobs.contains(where: { $0.status == .pending || $0.status == .transcribing }) else { return nil }
        return (jobs.count { $0.status == .done }, jobs.count)
    }

    /// The header's caption and whether it is a live progress count, in one pass over the queue.
    static func headerLabel(
        for jobs: [BatchJob], locale: Locale = AppFormat.locale
    ) -> (text: String, isProgress: Bool)? {
        guard !jobs.isEmpty else { return nil }
        if let counts = counts(for: jobs) {
            if counts.total == 1 {
                return (String(localized: "\(counts.finished) of 1 file", locale: locale), true)
            }
            return (
                String(localized: "\(counts.finished) of \(counts.total) files", locale: locale),
                true
            )
        }
        if jobs.count == 1 { return (String(localized: "1 file", locale: locale), false) }
        return (String(localized: "\(jobs.count) files", locale: locale), false)
    }
}

enum QueueCount {
    static func count(for jobs: [BatchJob]) -> Int {
        jobs.count { $0.status == .pending || $0.status == .transcribing }
    }

    /// A settled queue still says how much it holds, and any failures; the page loses its subtitle only when it is empty.
    static func label(for jobs: [BatchJob], locale: Locale = AppFormat.locale) -> String? {
        let n = count(for: jobs)
        let lead = n > 0
            ? String(localized: "\(n) in queue", locale: locale)
            : BatchProgress.headerLabel(for: jobs, locale: locale)?.text
        guard let lead else { return nil }
        let failed = jobs.count { $0.status == .failed }
        guard failed > 0 else { return lead }
        return "\(lead) · \(failedLabel(failed, locale: locale))"
    }

    static func failedLabel(_ count: Int, locale: Locale = AppFormat.locale) -> String {
        count == 1
            ? String(localized: "1 failed", locale: locale)
            : String(localized: "\(count) failed", locale: locale)
    }
}

extension BatchJob {
    /// Same jobs, same order, same statuses: all the queue's mirrors and its saved snapshot are built from.
    /// What the Queue sorts and searches by: a file's whole name, or what a link's row is called.
    var listName: String { url.isWebLink ? displayName : url.lastPathComponent }

    static func sameQueueShape(_ lhs: [BatchJob], _ rhs: [BatchJob]) -> Bool {
        lhs.count == rhs.count
            && zip(lhs, rhs).allSatisfy { $0.id == $1.id && $0.status == $1.status && $0.url == $1.url && $0.title == $1.title }
    }
}

/// The queue's rows by status in one pass, holding only what a row draws, so a landing that changes nothing it shows is equal.
struct BatchJobBuckets: Equatable {
    private var byStatus: [BatchJob.Status: [BatchJob]] = [:]
    private(set) var allRows: [BatchJob] = []

    init(_ jobs: [BatchJob] = []) {
        allRows.reserveCapacity(jobs.count)
        for job in jobs {
            let shown = BatchJob(
                id: job.id, url: job.url, status: job.status, error: job.error,
                segmentCount: job.segmentCount ?? job.transcript?.segments.count, folderID: job.folderID, tracks: job.tracks,
                model: job.model, title: job.title
            )
            allRows.append(shown)
            byStatus[job.status, default: []].append(shown)
        }
    }

    /// In queue order.
    func rows(_ status: BatchJob.Status) -> [BatchJob] {
        byStatus[status] ?? []
    }

    var hasFinished: Bool {
        byStatus[.done] != nil || byStatus[.failed] != nil || byStatus[.cancelled] != nil
    }

    var hasInFlight: Bool {
        byStatus[.pending] != nil || byStatus[.transcribing] != nil
    }

    /// Nothing but the running job, so there is nothing a clear could take away.
    var holdsOnlyRunningJobs: Bool {
        byStatus.keys.allSatisfy { $0 == .transcribing }
    }
}
