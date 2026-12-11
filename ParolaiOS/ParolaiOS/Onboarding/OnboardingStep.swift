import Foundation

enum OnboardingStep: Int, CaseIterable, Hashable, Identifiable {
    case welcome
    case language
    case model
    case microphone
    case done

    var id: Int { rawValue }

    var next: OnboardingStep? {
        OnboardingStep(rawValue: rawValue + 1)
    }

    var previous: OnboardingStep? {
        OnboardingStep(rawValue: rawValue - 1)
    }

    var showsDots: Bool { self != .welcome && self != .done }
    var showsBack: Bool { previous != nil && self != .done }
    var showsSkip: Bool { showsDots && self != .microphone }

    static var initialStep: OnboardingStep {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["PAROLA_ONBOARDING_STEP"],
           let value = Int(raw),
           let step = OnboardingStep(rawValue: value) {
            return step
        }
        #endif
        return .welcome
    }
}

/// Debug builds only: opens a sheet or sets a state at launch that otherwise needs a tap, a download or a scroll, for captures. Values combine with commas.
enum OnboardingPreview: String {
    case languageList = "languages"
    case moreModels = "models"
    case actionButton = "action"
    case controlCenter = "control"
    case lockScreen = "lock"
    case downloading
    case downloaded
    case downloadFailed = "failed"
    case downloadLater = "later"
    case microphoneOff = "micoff"
    case scrolledToEnd = "end"

    static var all: Set<OnboardingPreview> {
        #if DEBUG
        let raw = ProcessInfo.processInfo.environment["PAROLA_ONBOARDING_PREVIEW"] ?? ""
        return Set(raw.split(separator: ",").compactMap { OnboardingPreview(rawValue: String($0)) })
        #else
        []
        #endif
    }

    static func isOn(_ preview: OnboardingPreview) -> Bool {
        all.contains(preview)
    }
}
