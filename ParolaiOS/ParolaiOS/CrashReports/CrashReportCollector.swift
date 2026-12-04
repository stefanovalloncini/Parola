import Foundation
import MetricKit
import ParolaCore

final class CrashReportCollector: NSObject, MXMetricManagerSubscriber {
    private let store: CrashReportStore
    private let onStored: @Sendable () -> Void

    init(store: CrashReportStore, onStored: @escaping @Sendable () -> Void) {
        self.store = store
        self.onStored = onStored
        super.init()
        MXMetricManager.shared.add(self)
    }

    deinit { MXMetricManager.shared.remove(self) }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        var stored = false
        for payload in payloads where payload.crashDiagnostics?.isEmpty == false {
            stored = (try? store.add(payload: payload.jsonRepresentation())) != nil || stored
        }
        if stored { onStored() }
    }
}
