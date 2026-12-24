import Foundation
import Observation
import ParolaCore

/// Whether this device can write summaries, prompts and chat answers, for the pages that offer them.
@MainActor
@Observable
final class AppleIntelligence {
    private(set) var obstacle: LanguageModelFactory.OnDeviceUnavailability?
    @ObservationIgnored private let read: @MainActor () -> LanguageModelFactory.OnDeviceUnavailability?

    init(read: @escaping @MainActor () -> LanguageModelFactory.OnDeviceUnavailability? = { LanguageModelFactory.onDeviceObstacle() }) {
        self.read = read
        obstacle = read()
    }

    /// False on a device that will never have it, where nothing offers it. One where it is off or still coming does, and says what to do.
    var isOffered: Bool {
        switch obstacle {
        case .deviceNotEligible, .osTooOld: false
        case nil, .notEnabled, .modelNotReady, .unknown: true
        }
    }

    /// What stands in the way where it is offered, as one line; nil when nothing does.
    var note: String? {
        switch obstacle {
        case nil, .deviceNotEligible, .osTooOld: nil
        case .notEnabled: FailureText.reason(FixedFailureText.appleIntelligenceOff)
        case .modelNotReady: FailureText.reason(FixedFailureText.appleIntelligencePreparing)
        case .unknown: FailureText.reason(FixedFailureText.appleIntelligenceUnavailable)
        }
    }

    /// Reads it again: it can be switched on, or finish arriving, while Parola is in the background.
    func refresh() {
        let now = read()
        if now != obstacle { obstacle = now }
    }
}
