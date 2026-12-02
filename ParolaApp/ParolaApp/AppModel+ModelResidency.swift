import Foundation
import ParolaCore

/// How long a speech model stays loaded after its last use, for file runs, dictation and live text alike.
enum ModelKeepLoaded: String, CaseIterable, Identifiable {
    case afterEachUse, fiveMinutes, tenMinutes, thirtyMinutes, untilQuit

    var id: String { rawValue }

    /// Nil keeps a model until Parola quits; memory pressure still frees it.
    var idleTimeout: Duration? {
        switch self {
        case .afterEachUse: .zero
        case .fiveMinutes: .seconds(300)
        case .tenMinutes: .seconds(600)
        case .thirtyMinutes: .seconds(1_800)
        case .untilQuit: nil
        }
    }

    var sessionIdleSeconds: TimeInterval {
        idleTimeout.map { TimeInterval($0.components.seconds) } ?? .infinity
    }

    var label: String {
        switch self {
        case .afterEachUse: String(localized: "Unload after each use")
        case .fiveMinutes: String(localized: "For 5 minutes")
        case .tenMinutes: String(localized: "For 10 minutes")
        case .thirtyMinutes: String(localized: "For 30 minutes")
        case .untilQuit: String(localized: "Until Parola quits")
        }
    }
}

extension LiveComputeUnits {
    var label: String {
        switch self {
        case .neuralEngine: String(localized: "Neural Engine")
        case .graphics: String(localized: "GPU")
        case .processor: String(localized: "CPU only")
        }
    }
}

extension AppModel {
    var liveComputeUnits: LiveComputeUnits {
        get { LiveComputeUnits(rawValue: liveComputeUnitsRaw) ?? .neuralEngine }
        set { liveComputeUnitsRaw = newValue.rawValue }
    }

    /// Hands the choice to the live model cache, in the order the choices were made.
    func applyLiveComputeUnits() {
        let units = liveComputeUnits
        let residency = modelResidency
        let previous = liveComputeApplied
        liveComputeApplied = Task {
            await previous?.value
            await residency.setStreamingComputeUnits(units)
        }
    }

    var modelKeepLoaded: ModelKeepLoaded {
        get { ModelKeepLoaded(rawValue: modelKeepLoadedRaw) ?? .tenMinutes }
        set { modelKeepLoadedRaw = newValue.rawValue }
    }

    /// Hands the choice to the file and dictation sessions and the live model cache, in the order the choices were made.
    func applyModelKeepLoaded() {
        let keep = modelKeepLoaded
        let sessions = [session, dictationController.fallbackSession]
        let residency = modelResidency
        let previous = keepLoadedApplied
        keepLoadedApplied = Task {
            await previous?.value
            for session in sessions { await session.setIdleTimeout(keep.sessionIdleSeconds) }
            await residency.setStreamingIdleTimeout(keep.idleTimeout)
        }
    }

    func modelPickerAppeared() {
        refreshModelList()
    }

    func pickModel(_ id: String, isInstalled: Bool, download: (String) -> Void) {
        // Activate first: a refused or failing download corrects the selection against this pick.
        activateModel(id)
        if isInstalled {
            prewarmSelectedModel()
        } else {
            download(id)
        }
    }
}
