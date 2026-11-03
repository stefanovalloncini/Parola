import Foundation
import Testing
@testable import ParolaCore

@Suite("Crash report store")
struct CrashReportStoreTests {
    private func makeStore(limit: Int = 5) -> CrashReportStore {
        CrashReportStore(
            directory: FileManager.default.temporaryDirectory.appending(path: "crash-\(UUID().uuidString)"),
            limit: limit
        )
    }

    @Test("only the newest five are kept")
    func capsAtFive() throws {
        let store = makeStore()
        for index in 0..<8 {
            try store.add(payload: Data("{\"n\":\(index)}".utf8), receivedAt: Date(timeIntervalSince1970: Double(index) * 100))
        }
        let kept = store.all()
        #expect(kept.count == 5)
        #expect(kept.first?.payload == "{\"n\":7}")
        #expect(kept.last?.payload == "{\"n\":3}")
    }

    @Test("a seen report is not offered again")
    func seenIsNotOfferedAgain() throws {
        let store = makeStore()
        let report = try store.add(payload: Data("{}".utf8))
        #expect(store.newestUnseen()?.id == report.id)
        store.markSeen(report.id)
        #expect(store.newestUnseen() == nil)
        #expect(store.all().count == 1)
    }
}
