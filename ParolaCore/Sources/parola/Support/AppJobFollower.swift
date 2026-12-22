import Foundation
import ParolaCore

/// One row of the app's `getBatchJobs` reply.
struct BatchJobRow: Sendable, Equatable {
    var id: String
    var path: String
    var status: String
    var progress: Double = 0
    var stage: String?
    var error: String = ""
    var entryID: String?
    var exported: [String] = []
    var exportFailures: [String] = []
    var remainingSeconds: Int?
    var tookSeconds: Int?
    var service: String?

    init(
        id: String, path: String, status: String, progress: Double = 0, stage: String? = nil, error: String = "",
        entryID: String? = nil, exported: [String] = [], exportFailures: [String] = [],
        remainingSeconds: Int? = nil, tookSeconds: Int? = nil, service: String? = nil
    ) {
        self.id = id
        self.path = path
        self.status = status
        self.progress = progress
        self.stage = stage
        self.error = error
        self.entryID = entryID
        self.exported = exported
        self.exportFailures = exportFailures
        self.remainingSeconds = remainingSeconds
        self.tookSeconds = tookSeconds
        self.service = service
    }

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, let path = json["url"] as? String, let status = json["status"] as? String else { return nil }
        self.init(
            id: id, path: path, status: status,
            progress: (json["progress"] as? NSNumber)?.doubleValue ?? 0,
            stage: json["stage"] as? String,
            error: json["error"] as? String ?? "",
            entryID: json["entryID"] as? String,
            exported: json["exported"] as? [String] ?? [],
            exportFailures: json["exportFailures"] as? [String] ?? [],
            remainingSeconds: (json["remainingSeconds"] as? NSNumber)?.intValue,
            tookSeconds: (json["tookSeconds"] as? NSNumber)?.intValue,
            service: json["service"] as? String
        )
    }

    static func rows(from reply: Any) -> [BatchJobRow] {
        (reply as? [[String: Any]] ?? []).compactMap(BatchJobRow.init(json:))
    }
}

/// Where a file `parola app transcribe` sent ended up, as its summary on stdout reports it.
struct FollowedJob: Sendable, Equatable {
    enum Status: String, Sendable {
        case pending, transcribing, done, failed, cancelled
        /// Gone from the queue before it finished.
        case removed
        /// Never queued: the library already holds it.
        case skipped
        /// Never queued: Parola could not take the file.
        case refused
        /// Waiting outside the queue until the take or the run on screen ends.
        case held
    }

    let file: String
    var id: String?
    var status: Status
    var error: String?
    var entryID: String?
    var exported: [String] = []
    var exportFailures: [String] = []
    var tookSeconds: Int?
    var service: String?

    var didNotFinish: Bool { [.failed, .cancelled, .removed, .refused].contains(status) }

    var json: [String: Any] {
        var out: [String: Any] = ["file": file, "status": status.rawValue]
        if let id { out["id"] = id }
        if let error, !error.isEmpty { out["error"] = error }
        if let entryID { out["entryID"] = entryID }
        if status == .done { out["exported"] = exported }
        if !exportFailures.isEmpty { out["exportFailures"] = exportFailures }
        if let tookSeconds { out["tookSeconds"] = tookSeconds }
        if let service { out["service"] = service }
        return out
    }

    /// The jobs as the JSON array `parola app transcribe` prints.
    static func summary(_ jobs: [FollowedJob]) -> String {
        let data = (try? JSONSerialization.data(
            withJSONObject: jobs.map(\.json), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

/// Matches the app's queue rows to the files one call sent: a row that wasn't there before the call, for one of its files.
struct QueuedFiles: Sendable {
    let files: [String]
    let before: Set<String>

    func file(of row: BatchJobRow) -> String? {
        guard !before.contains(row.id) else { return nil }
        let path = Self.resolved(row.path)
        return files.first { Self.resolved($0) == path }
    }

    static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Each file's row in `rows`, the files left without one, and how many of those Parola holds rather than skipped.
    func match(_ rows: [BatchJobRow], duplicatesSkipped: Int) -> (rows: [String: BatchJobRow], held: Int) {
        var byFile: [String: BatchJobRow] = [:]
        for row in rows {
            guard let file = file(of: row), byFile[file] == nil else { continue }
            byFile[file] = row
        }
        let unmatched = files.count - byFile.count
        return (byFile, max(0, unmatched - duplicatesSkipped))
    }
}

/// What following prints: the bars and lines on stderr, or the NDJSON events under `--mcp`.
struct FollowOutput: Sendable {
    let bars: ProgressOutput?
    let emitter: MCPProgressEmitter
    let line: @Sendable (String) -> Void

    static func standard(mcp: Bool) -> FollowOutput {
        guard !mcp else { return FollowOutput(bars: nil, emitter: MCPProgressEmitter(enabled: true), line: { _ in }) }
        return FollowOutput(bars: .standardError, emitter: MCPProgressEmitter(enabled: false), line: { text in stderr(text) })
    }
}

/// Follows the jobs one `parola app transcribe` queued until each is done, failed, cancelled or gone, with the bars the
/// CLI's own transcribe draws. A done job is reported once its library entry and exports have landed, which comes after
/// the app marks it done; past `settleLimit` it is reported with what there is.
struct AppJobFollower: Sendable {
    let queued: QueuedFiles
    /// Files Parola holds until the take or the run on screen ends; following waits for their rows.
    let held: Int
    /// The formats asked for, when the call named them: a done job's exports are complete once this many have landed or failed.
    let expectedExports: Int?
    let poll: @Sendable () async throws -> [BatchJobRow]
    /// True when Parola has no take and no run going. Files still without a row then are not coming.
    let isIdle: @Sendable () async throws -> Bool
    let output: FollowOutput
    var interval: Duration = .seconds(1)
    var settleLimit: Duration = .seconds(60)
    var exportGrace: Duration = .seconds(3)

    private struct Tracking {
        let file: String
        var row: BatchJobRow
        var started = false
        var stages: StageProgress?
        var doneAt: ContinuousClock.Instant?
        var entryAt: ContinuousClock.Instant?
        var result: FollowedJob?

        var name: String { URL(fileURLWithPath: file).lastPathComponent }
    }

    /// `rows` is the queue as it stood right after the files were sent.
    func follow(from rows: [BatchJobRow]) async throws -> [FollowedJob] {
        var tracked: [String: Tracking] = [:]
        var late = 0
        defer { tracked.values.forEach { $0.stages?.entered(nil) } }
        var current = rows
        var first = true
        var idleChecks = 0
        while true {
            for row in current where tracked[row.id] == nil {
                guard let file = queued.file(of: row), !tracked.values.contains(where: { $0.file == file }) else { continue }
                tracked[row.id] = Tracking(file: file, row: row)
                if !first { late += 1 }
            }
            first = false
            let byID = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            let order = tracked.values.sorted { queued.files.firstIndex(of: $0.file) ?? 0 < queued.files.firstIndex(of: $1.file) ?? 0 }
            for id in order.map(\.row.id) {
                guard var job = tracked[id], job.result == nil else { continue }
                step(&job, row: byID[id])
                tracked[id] = job
            }
            if tracked.values.allSatisfy({ $0.result != nil }) {
                if late >= held { break }
                idleChecks = try await isIdle() ? idleChecks + 1 : 0
                if idleChecks >= 2 { break }
            } else {
                idleChecks = 0
            }
            try await Task.sleep(for: interval, clock: ContinuousClock())
            current = try await poll()
        }
        return queued.files.map { file in
            tracked.values.first { $0.file == file }?.result ?? FollowedJob(file: file, status: .skipped)
        }
    }

    private func step(_ job: inout Tracking, row: BatchJobRow?) {
        guard let row else {
            job.stages?.entered(nil)
            job.result = FollowedJob(file: job.file, id: job.row.id, status: .removed, error: "removed from Parola's queue")
            output.line("⨯ \(job.name): removed from the queue")
            return
        }
        job.row = row
        if row.status != "pending", !job.started {
            job.started = true
            output.line(row.service.map { "▶ \(job.name) · \($0)" } ?? "▶ \(job.name)")
            output.emitter.progress(.transcribing, detail: job.name)
            if row.status == "transcribing" {
                job.stages = StageProgress(duration: nil, bars: output.bars, emitter: output.emitter)
            }
        }
        let now = ContinuousClock.now
        switch row.status {
        case "transcribing":
            let stage = TranscribeStage(bridgeName: row.stage) ?? (row.progress > 0 ? .transcribing : nil)
            job.stages?.entered(stage)
            job.stages?.advanced(to: row.progress, note: row.remainingSeconds.map { "about \(TranscriptionSpeed.duration(seconds: Double($0))) left" })
            return
        case "done":
            job.doneAt = job.doneAt ?? now
            if row.entryID != nil { job.entryAt = job.entryAt ?? now }
            guard settled(row, doneAt: job.doneAt ?? now, entryAt: job.entryAt, now: now) else { return }
            job.result = FollowedJob(
                file: job.file, id: row.id, status: .done, entryID: row.entryID, exported: row.exported,
                exportFailures: row.exportFailures, tookSeconds: row.tookSeconds, service: row.service
            )
        case "failed":
            job.result = FollowedJob(
                file: job.file, id: row.id, status: .failed, error: row.error, tookSeconds: row.tookSeconds, service: row.service
            )
        case "cancelled":
            job.result = FollowedJob(file: job.file, id: row.id, status: .cancelled, service: row.service)
        default:
            return
        }
        job.stages?.entered(nil)
        if let result = job.result { report(result, name: job.name) }
    }

    private func settled(_ row: BatchJobRow, doneAt: ContinuousClock.Instant, entryAt: ContinuousClock.Instant?, now: ContinuousClock.Instant) -> Bool {
        if now - doneAt >= settleLimit { return true }
        guard let entryAt else { return false }
        let landed = row.exported.count + row.exportFailures.count
        if let expectedExports { return landed >= expectedExports }
        return landed > 0 || now - entryAt >= exportGrace
    }

    private func report(_ report: FollowedJob, name: String) {
        switch report.status {
        case .done:
            output.line(report.exported.isEmpty ? "✓ \(name)" : "✓ \(name) → \(report.exported.joined(separator: ", "))")
            if let took = report.tookSeconds {
                output.line(TranscriptionSpeed.runSummary(seconds: Double(took), audioSeconds: nil))
            }
            if !report.exportFailures.isEmpty {
                output.line("warning: \(name): couldn't write \(report.exportFailures.joined(separator: ", "))")
            }
            output.emitter.progress(.finished, fraction: 1, detail: name)
        case .failed:
            output.line("✘ \(name): \(report.error ?? "failed")")
        case .cancelled:
            output.line("⨯ \(name): cancelled")
        default:
            break
        }
    }
}

extension TranscribeStage {
    /// The names `getBatchJobs` gives a running job's stage.
    init?(bridgeName: String?) {
        switch bridgeName {
        case "preparingAudio": self = .preparingAudio
        case "transcribing": self = .transcribing
        case "checkingSignOffs": self = .checkingSignOffs
        case "checkingLanguages": self = .checkingLanguages
        case "detectingSpeakers": self = .detectingSpeakers
        case "mixingTracks": self = .mixingTracks
        default: return nil
        }
    }
}
