import Foundation
import Network
import SwiftUI
import os
import ParolaCore

protocol DownloadPathMonitoring: AnyObject, Sendable {
    var isExpensiveOrConstrained: Bool { get async }
}

/// Answers only once the first path update has arrived, so a cold launch never reads "no network cost" by default.
final class NetworkPathMonitor: DownloadPathMonitoring {
    private struct State {
        var costly: Bool?
        var waiting: [CheckedContinuation<Bool, Never>] = []
    }

    private let monitor = NWPathMonitor()
    private let state = OSAllocatedUnfairLock(initialState: State())

    init() {
        monitor.pathUpdateHandler = { [state] path in
            let costly = path.isExpensive || path.isConstrained
            let waiting = state.withLock { state -> [CheckedContinuation<Bool, Never>] in
                state.costly = costly
                defer { state.waiting = [] }
                return state.waiting
            }
            for continuation in waiting { continuation.resume(returning: costly) }
        }
        monitor.start(queue: DispatchQueue(label: "app.parola.download-path", qos: .utility))
    }

    deinit { monitor.cancel() }

    var isExpensiveOrConstrained: Bool {
        get async {
            await withCheckedContinuation { continuation in
                let known = state.withLock { state -> Bool? in
                    if state.costly == nil { state.waiting.append(continuation) }
                    return state.costly
                }
                if let known { continuation.resume(returning: known) }
            }
        }
    }
}

@MainActor
@Observable
final class CellularDownloadGate {
    struct Request: Identifiable, Equatable {
        let id = UUID()
        let modelName: String
        let label: String
        let bytes: Int64

        var title: String {
            String(localized: "\(label) is \(AppFormat.byteSize(bytes)). Download over a limited connection?")
        }
    }

    private(set) var pending: Request?
    @ObservationIgnored private let path: any DownloadPathMonitoring
    @ObservationIgnored private let isInstalled: (String) -> Bool
    @ObservationIgnored private var waiting: [UUID: CheckedContinuation<Bool, Never>] = [:]
    /// Models the person agreed to download, until that download ends: a take started meanwhile doesn't ask again.
    @ObservationIgnored private var agreed: Set<String> = []

    init(
        path: any DownloadPathMonitoring = NetworkPathMonitor(),
        isInstalled: @escaping (String) -> Bool = { ModelStore.shared.isInstalled($0) }
    ) {
        self.path = path
        self.isInstalled = isInstalled
    }

    /// Whether a download of this model waits for the person's answer.
    func asksFirst(for modelName: String) async -> Bool {
        guard !isInstalled(modelName), !agreed.contains(modelName),
              let variant = ModelCatalog.variant(id: modelName), variant.sizeBytes > 0 else { return false }
        return await path.isExpensiveOrConstrained
    }

    func allowsDownload(of modelName: String) async -> Bool {
        guard let variant = ModelCatalog.variant(id: modelName), await asksFirst(for: modelName), !Task.isCancelled else { return true }
        if let pending, pending.modelName != modelName { return false }
        if pending == nil {
            pending = Request(modelName: modelName, label: variant.displayName, bytes: variant.sizeBytes)
        }
        let ticket = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    clearPendingIfUnwaited()
                } else {
                    waiting[ticket] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in self.withdraw(ticket) }
        }
    }

    func answer(_ allow: Bool) {
        if allow, let pending { agree(to: pending.modelName) }
        pending = nil
        let continuations = waiting.values
        waiting = [:]
        for continuation in continuations { continuation.resume(returning: allow) }
    }

    func agree(to modelName: String) {
        agreed.insert(modelName)
    }

    func hasAgreed(to modelName: String) -> Bool {
        agreed.contains(modelName)
    }

    func forgetAnswer(for modelName: String) {
        agreed.remove(modelName)
    }

    private func withdraw(_ ticket: UUID) {
        waiting.removeValue(forKey: ticket)?.resume(returning: false)
        clearPendingIfUnwaited()
    }

    private func clearPendingIfUnwaited() {
        if waiting.isEmpty { pending = nil }
    }
}

private struct CellularDownloadPrompt: ViewModifier {
    @Environment(AppModel.self) private var model
    let gate: CellularDownloadGate
    let isEnabled: Bool

    private var isShown: Bool { isEnabled && model.crashReportOffer == nil }

    func body(content: Content) -> some View {
        content.confirmationDialog(
            gate.pending?.title ?? "",
            isPresented: Binding(
                get: { isShown && gate.pending != nil },
                set: { if !$0, isShown { gate.answer(false) } }
            ),
            titleVisibility: .visible
        ) {
            Button("Download") { gate.answer(true) }
            Button("Not Now", role: .cancel) { gate.answer(false) }
        }
    }
}

extension View {
    func cellularDownloadPrompt(_ gate: CellularDownloadGate, isEnabled: Bool = true) -> some View {
        modifier(CellularDownloadPrompt(gate: gate, isEnabled: isEnabled))
    }
}
