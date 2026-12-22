import Foundation
import Observation
import os
import ParolaCore
import WidgetKit

/// Writes the desktop widgets' snapshot when what they show changes; a burst costs one build off the main actor, and an unchanged snapshot is skipped.
@MainActor
final class DesktopWidgetPublisher {
    var source: @MainActor () -> (@Sendable () -> DesktopWidgetSnapshot)? = { nil }
    var isAvailable: @Sendable () -> Bool = { DesktopWidgetStore.containerURL != nil }
    var write: @Sendable (DesktopWidgetSnapshot) -> Bool = { DesktopWidgetStore.write($0, to: DesktopWidgetStore.containerURL) }
    var reload: @MainActor () -> Void = { WidgetCenter.shared.reloadAllTimelines() }
    var delay: Duration = .milliseconds(500)
    /// macOS caps a background app's widget reloads and every dictation moves today's words, so those alone reload this seldom.
    var quietReloadInterval: Duration = .seconds(600)
    private weak var model: AppModel?
    private var titlesObserver: DefaultsKeyObserver?
    private var lastInputs: DesktopWidgetInputs?
    private var pending: Task<Void, Never>?
    private var tail: Task<Void, Never>?
    private var deferredReload: Task<Void, Never>?
    private var lastReload: ContinuousClock.Instant?
    private var isPublishing = false
    /// True once the quit's own write is done: one still under way off the main actor must not land after it.
    private let closed = OSAllocatedUnfairLock(initialState: false)
    private(set) var lastWritten: DesktopWidgetSnapshot?
    /// Set once the container turns out to be missing: a build signed to run locally never gets one.
    private(set) var isStopped = false

    func bind(_ model: AppModel) {
        self.model = model
        source = { [weak model] in model?.desktopWidgetSource() }
        titlesObserver = DefaultsKeyObserver(defaults: model.defaults, key: SettingKey.showTitlesInWidgets.rawValue) { [weak self] in
            self?.schedule()
        }
        observe()
    }

    private func observe() {
        guard let model, !isStopped else { return }
        let inputs = withObservationTracking {
            model.desktopWidgetInputs
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        guard inputs != lastInputs else { return }
        lastInputs = inputs
        schedule()
    }

    func schedule() {
        guard !isStopped else { return }
        pending?.cancel()
        let delay = delay
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            await self.publish()
        }
    }

    func publish() async {
        let previous = tail
        let task = Task { @MainActor [weak self] in
            await previous?.value
            await self?.publishNow()
        }
        tail = task
        await task.value
    }

    private enum Outcome: Sendable {
        case unavailable
        case unchanged
        case written(DesktopWidgetSnapshot)
    }

    private func publishNow() async {
        guard !isStopped, let build = source() else { return }
        let isAvailable = isAvailable
        let write = write
        let closed = closed
        let last = lastWritten
        isPublishing = true
        defer { isPublishing = false }
        let outcome = await Task.detached(priority: .utility) { () -> Outcome in
            guard isAvailable() else { return .unavailable }
            let snapshot = build()
            guard snapshot != last, closed.withLock({ $0 ? false : write(snapshot) }) else { return .unchanged }
            return .written(snapshot)
        }.value
        switch outcome {
        case .unavailable:
            isStopped = true
            pending?.cancel()
        case .unchanged:
            break
        case .written(let snapshot):
            let onlyToday = lastWritten.map { Self.differsOnlyInToday($0, snapshot) } ?? false
            lastWritten = snapshot
            if onlyToday { reloadLater() } else { reloadNow() }
        }
    }

    private func reloadNow() {
        deferredReload?.cancel()
        deferredReload = nil
        lastReload = .now
        reload()
    }

    private func reloadLater() {
        guard deferredReload == nil else { return }
        let wait = lastReload.map { quietReloadInterval - $0.duration(to: .now) } ?? .zero
        guard wait > .zero else { return reloadNow() }
        deferredReload = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.reloadNow()
        }
    }

    nonisolated static func differsOnlyInToday(_ old: DesktopWidgetSnapshot, _ new: DesktopWidgetSnapshot) -> Bool {
        var moved = old
        moved.today = new.today
        return moved == new && old.today != new.today
    }

    /// A quit can end a take after the last write, or come while a change waits out its delay; either would stay on the widgets until the next launch.
    func finishForQuit() {
        let waiting = (pending != nil || isPublishing) && !isStopped
        let publishing = isPublishing
        pending?.cancel()
        pending = nil
        guard var last = (waiting ? source()?() : nil) ?? lastWritten else { return }
        last.take = nil
        let snapshot = last
        let write = write
        let previous = lastWritten
        let written = closed.withLock { closed in
            closed = true
            return (publishing || snapshot != previous) && write(snapshot)
        }
        guard written else { return }
        lastWritten = snapshot
        reloadNow()
    }
}
