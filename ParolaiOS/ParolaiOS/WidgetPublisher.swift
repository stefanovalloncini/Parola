import Foundation
import Observation
import ParolaCore
import WidgetKit

@MainActor
@Observable
final class WidgetPublisher {
    var liveCaptionsOpen = false {
        didSet { if oldValue != liveCaptionsOpen { schedule() } }
    }

    @ObservationIgnored var isLibraryLoaded = false
    @ObservationIgnored var source: @MainActor () -> @Sendable () -> WidgetSnapshot = { { .empty } }
    @ObservationIgnored var write: @Sendable (WidgetSnapshot) -> Bool = { WidgetSnapshotStore.write($0) }
    @ObservationIgnored var readStored: @Sendable () -> WidgetSnapshot? = { WidgetSnapshotStore.read() }
    @ObservationIgnored var reload: @MainActor () -> Void = {
        WidgetCenter.shared.reloadAllTimelines()
        ControlCenter.shared.reloadAllControls()
    }
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var lastWritten: WidgetSnapshot?

    func start(source: @escaping @MainActor () -> @Sendable () -> WidgetSnapshot) {
        self.source = source
        isRunning = true
    }

    /// The first publish waits for this: until the library has loaded, an empty list would wipe what the widgets show.
    func libraryLoaded() {
        guard isRunning else { return }
        isLibraryLoaded = true
        schedule()
    }

    func schedule() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await self?.publish()
        }
    }

    func publish() async {
        await serialized { await self.publishNow() }
    }

    /// Writes the control's new state before the system reloads it, so the toggle doesn't flip back for half a second.
    func setLiveCaptions(_ on: Bool) async {
        liveCaptionsOpen = on
        if isLibraryLoaded {
            await publish()
        } else {
            await serialized { await self.patchStoredFlag(on) }
        }
    }

    private func serialized(_ body: @escaping @MainActor () async -> Void) async {
        let previous = tail
        let task = Task {
            await previous?.value
            await body()
        }
        tail = task
        await task.value
    }

    private func publishNow() async {
        guard isLibraryLoaded else { return }
        let build = source()
        let write = write
        let last = lastWritten
        let written = await Task.detached(priority: .utility) { () -> WidgetSnapshot? in
            let current = build()
            guard current != last, write(current) else { return nil }
            return current
        }.value
        guard let written else { return }
        lastWritten = written
        reload()
    }

    private func patchStoredFlag(_ on: Bool) async {
        let read = readStored
        let write = write
        let patched = await Task.detached(priority: .utility) { () -> Bool in
            var stored = read() ?? .empty
            guard stored.liveCaptionsOn != on else { return false }
            stored.liveCaptionsOn = on
            return write(stored)
        }.value
        if patched { reload() }
    }
}
