import Foundation
import Sparkle

@MainActor
final class SparkleUpdater: NSObject {
    static let shared = SparkleUpdater()

    private let controller = SPUStandardUpdaterController(
        startingUpdater: false,
        updaterDelegate: nil,
        userDriverDelegate: nil
    )

    func start() {
        guard feedURLConfigured else { return }
        controller.startUpdater()
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }

    var automaticallyChecks: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    var feedURLConfigured: Bool { Self.feedURLConfigured }

    nonisolated static var feedURLConfigured: Bool {
        let bundle = Bundle.main
        guard let raw = bundle.infoDictionary?["SUFeedURL"] as? String else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard let key = bundle.infoDictionary?["SUPublicEDKey"] as? String else { return false }
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
