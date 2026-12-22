import Foundation

extension AppModel {
    /// The question a launch puts on screen, for the bridge or for a link. A model with no side effects, and the unit-test host, answers Don't Allow without showing anything.
    func askAutomationConsent(
        _ reason: AutomationConsent.Reason,
        answer: @escaping @MainActor (AutomationConsent.Answer) -> Void
    ) -> AutomationConsent.Dismiss {
        guard !activeSideEffects.isEmpty,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        else {
            answer(.deny)
            return {}
        }
        let alert = AutomationConsentAlert(reason: reason, answer: answer)
        alert.show(for: self)
        return { alert.close() }
    }
}
