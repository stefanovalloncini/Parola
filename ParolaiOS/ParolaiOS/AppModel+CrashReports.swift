import Foundation
import ParolaCore

extension AppModel {
    func startCrashReporting() {
        guard crashCollector == nil else { return }
        crashCollector = CrashReportCollector(store: crashReports) { [weak self] in
            Task { @MainActor in self?.loadCrashReportOffer() }
        }
        loadCrashReportOffer()
    }

    /// With the offer turned off, reports are marked seen as they arrive so turning it on later doesn't surface an old one.
    func loadCrashReportOffer() {
        guard crashReportOffer == nil else { return }
        guard settings.offerCrashReports else {
            for report in crashReports.all() where !report.seen { crashReports.markSeen(report.id) }
            return
        }
        guard let report = crashReports.newestUnseen() else { return }
        crashReports.markSeen(report.id)
        crashReportOfferFile = try? crashReports.exportFile(for: report)
        crashReportOffer = report
    }
}
