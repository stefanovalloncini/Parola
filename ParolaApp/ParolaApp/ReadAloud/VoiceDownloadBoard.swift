import Foundation
import Observation
import ParolaCore
import ParolaSpeech

struct VoicesDiskSummary: Equatable {
    let count: Int
    let bytes: Int64

    var usageText: String {
        String(localized: "\(count) voice packs") + " · " + AppFormat.byteSize(bytes)
    }
}

/// The voice being fetched or made ready, plus the licence question, the card failures and the installed packs. Its bytes come down in the download lane.
@MainActor
@Observable
final class VoiceDownloadBoard {
    struct Job: Equatable, Sendable {
        let pack: String
        let voice: VoiceID
        let language: String
    }

    enum Failure: Equatable, Sendable {
        case notEnoughSpace(neededBytes: Int64)
        case cancelled
        case failed
    }

    struct Acknowledgement: Identifiable, Equatable {
        let id = UUID()
        let voice: VoiceID
        let language: String
    }

    struct Installed: Identifiable, Equatable {
        let pack: VoicePack
        let bytes: Int
        var id: String { pack.id }
    }

    struct Parked: Equatable {
        let promptID: UUID
        let request: ReadAloudRequest
        let origin: ReadAloudController.VoicePrompt.Origin
    }

    private(set) var job: Job?
    private(set) var failures: [String: Failure] = [:]
    private(set) var installed: [Installed] = []
    /// What an earlier download left of a pack that isn't whole.
    private(set) var incomplete: [String: IncompleteModel] = [:]
    private(set) var deleting: Set<String> = []
    private(set) var deleteFailure: String?
    private(set) var speeds: [String: Double] = [:]
    private(set) var testing: Set<String> = []
    var acknowledgement: Acknowledgement?

    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var parked: Parked?

    var isBusy: Bool { job != nil }

    var summary: VoicesDiskSummary? {
        installed.isEmpty ? nil : VoicesDiskSummary(count: installed.count, bytes: installed.reduce(Int64(0)) { $0 + Int64($1.bytes) })
    }

    func isDownloading(_ pack: String) -> Bool {
        job?.pack == pack
    }

    func begin(_ job: Job) {
        self.job = job
        failures[job.pack] = nil
    }

    func finish() {
        if let job { failures[job.pack] = nil }
        job = nil
        task = nil
    }

    func fail(_ failure: Failure) {
        if let job { failures[job.pack] = failure }
        job = nil
        task = nil
    }

    func setSpeeds(_ speeds: [String: Double]) {
        self.speeds = speeds
    }

    func record(speed: Double?, for pack: String) {
        speeds[pack] = speed
    }

    func setTesting(_ pack: String, to isTesting: Bool) {
        if isTesting { testing.insert(pack) } else { testing.remove(pack) }
    }

    func isTooSlow(_ pack: VoicePack) -> Bool {
        guard let limit = pack.maxRealTimeFactor, let speed = speeds[pack.id] else { return false }
        return speed > limit
    }

    func setInstalled(_ packs: [Installed], incomplete: [String: IncompleteModel] = [:]) {
        installed = packs
        self.incomplete = incomplete
    }

    /// The packs on this Mac only in part, and not on their way.
    var stopped: [VoicePack] {
        VoiceCatalog.readablePacks.filter { incomplete[$0.id]?.isComing == false && !isDownloading($0.id) && !deleting.contains($0.id) }
    }

    func beginDeleting(_ pack: String) {
        deleting.insert(pack)
        deleteFailure = nil
    }

    func endDeleting(_ pack: String, failure: String? = nil) {
        deleting.remove(pack)
        deleteFailure = failure
    }
}
