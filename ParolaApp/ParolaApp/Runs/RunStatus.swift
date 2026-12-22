import Foundation
import ParolaCore

/// What the line under a running file's name says: the step, how far along it is, and what is left.
struct RunStatus: Equatable {
    var step: String
    var fraction: Double?
    /// Nothing to count: a light crosses the words instead.
    var isWaiting: Bool { fraction == nil }

    /// `finishing` stands for a wait at the end that outlasts the run's own pace.
    static func of(
        phase: AppModel.Phase, stage: TranscribeStage?, preparing: Double?, fraction: Double?, finishing: Bool, captions: Bool,
        bundle: Bundle = .main
    ) -> RunStatus? {
        switch phase {
        case .downloadingModel(let name, let progress):
            return RunStatus(step: String(localized: "Downloading \(AppModel.modelLabel(name))", bundle: bundle), fraction: progress)
        case .loadingModel(let name):
            return RunStatus(step: String(localized: "Loading \(AppModel.modelLabel(name))…", bundle: bundle))
        case .fetchingLink(_, let progress, let converting):
            if captions { return RunStatus(step: String(localized: "Fetching captions…", bundle: bundle)) }
            if converting { return RunStatus(step: String(localized: "Preparing…", bundle: bundle)) }
            guard let progress else { return RunStatus(step: String(localized: "Downloading audio…", bundle: bundle)) }
            return RunStatus(step: String(localized: "Downloading audio", bundle: bundle), fraction: progress)
        case .transcribing:
            return transcribing(stage: stage, preparing: preparing, fraction: fraction, finishing: finishing, bundle: bundle)
        case .idle, .ready, .failed:
            return nil
        }
    }

    private static func transcribing(
        stage: TranscribeStage?, preparing: Double?, fraction: Double?, finishing: Bool, bundle: Bundle
    ) -> RunStatus {
        switch stage {
        case .preparingAudio:
            let step = preparing == nil ? String(localized: "Preparing…", bundle: bundle) : String(localized: "Preparing", bundle: bundle)
            return RunStatus(step: step, fraction: preparing)
        case .checkingSignOffs: return RunStatus(step: String(localized: "Checking the endings…", bundle: bundle))
        case .checkingLanguages: return RunStatus(step: String(localized: "Checking for other languages…", bundle: bundle))
        case .detectingSpeakers: return RunStatus(step: String(localized: "Detecting speakers…", bundle: bundle))
        case .transcribing, .mixingTracks, nil:
            if finishing { return RunStatus(step: String(localized: "Finishing…", bundle: bundle)) }
            guard let fraction else { return RunStatus(step: String(localized: "Transcribing…", bundle: bundle)) }
            return RunStatus(step: String(localized: "Transcribing", bundle: bundle), fraction: fraction)
        }
    }

    /// A long file takes several seconds for each percent, so a wait means the end only when it outlasts that file's own pace.
    static func finishingStall(elapsed: TimeInterval, progress: Double) -> TimeInterval {
        max(3, 4 * elapsed / (progress * 100))
    }
}

extension AppModel.Phase {
    /// A file, a link or a Transcribe Again on its way to its text.
    var isRun: Bool {
        switch self {
        case .downloadingModel, .loadingModel, .fetchingLink, .transcribing: true
        case .idle, .ready, .failed: false
        }
    }
}
