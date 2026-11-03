import Foundation
import Testing
@testable import Parola
import ParolaCore

@Suite("Crash report offer")
@MainActor
struct CrashReportOfferTests {
    private func makeModel(offer: Bool) throws -> AppModel {
        let defaults = UserDefaults(suiteName: "test-\(UUID().uuidString)")!
        defaults.set(offer, forKey: "offerCrashReports")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("parola-crash-\(UUID().uuidString)")
        let model = AppModel(
            libraryURL: root.appendingPathComponent("library"),
            defaults: defaults,
            crashReportsDirectory: root.appendingPathComponent("reports")
        )
        try model.crashReports.add(payload: Data("{}".utf8))
        return model
    }

    @Test("an unseen report is offered once")
    func offeredOnce() throws {
        let model = try makeModel(offer: true)
        model.loadCrashReportOffer()
        #expect(model.crashReportOffer != nil)
        model.crashReportOffer = nil
        model.loadCrashReportOffer()
        #expect(model.crashReportOffer == nil)
    }

    @Test("with the toggle off nothing is offered")
    func toggleOffOffersNothing() throws {
        let model = try makeModel(offer: false)
        model.loadCrashReportOffer()
        #expect(model.crashReportOffer == nil)
    }

    @Test("a report that arrived while the toggle was off is not offered after turning it on")
    func oldReportStaysQuiet() throws {
        let model = try makeModel(offer: false)
        model.loadCrashReportOffer()
        model.settings.offerCrashReports = true
        model.loadCrashReportOffer()
        #expect(model.crashReportOffer == nil)
    }
}
