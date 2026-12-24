@preconcurrency import ActivityKit // Activity isn't Sendable in the SDK
import Foundation
import ParolaCore
import WidgetKit

enum RecordingActivityEvent: Equatable {
    typealias State = RecordingActivityAttributes.ContentState

    case state(take: Int, State)
    case end(take: Int, State, immediately: Bool)
}

enum RecordingActivityPlan {
    typealias State = RecordingActivityAttributes.ContentState

    enum Stage { case starting, recording, saving }
    enum Outcome { case saved, stopped, discarded }

    static func state(stage: Stage, isPaused: Bool, elapsed: Double, note: String?, now: Date) -> State {
        let started = now.addingTimeInterval(-elapsed)
        switch stage {
        case .starting:
            return State(phase: isPaused ? .paused : .starting, timerStart: now, elapsed: 0, note: isPaused ? note : nil)
        case .recording:
            return State(
                phase: isPaused ? .paused : .recording, timerStart: started, elapsed: elapsed, note: isPaused ? note : nil
            )
        case .saving:
            return State(phase: .saving, timerStart: started, elapsed: elapsed, note: nil)
        }
    }

    /// A running take updates its card every two seconds, so one this quiet lost its app. Nothing updates a paused take or one still starting.
    static func staleDate(for state: State, now: Date) -> Date? {
        state.phase == .recording ? now.addingTimeInterval(60) : nil
    }

    static func final(outcome: Outcome, elapsed: Double, now: Date) -> (state: State, immediately: Bool) {
        let phase: State.Phase = outcome == .saved ? .saved : .stopped
        let state = State(phase: phase, timerStart: now.addingTimeInterval(-elapsed), elapsed: elapsed, note: nil)
        return (state, outcome == .discarded)
    }
}

/// What the Lock Screen card shows of a take beside its clock: the last finished line and a strip of recent levels.
enum RecordingActivityPayload {
    static let lineCharacters = 90
    static let levelCount = 40
    static let samplesPerSecond = 4.0

    static func line(_ text: String?) -> String? {
        let words = (text ?? "").split(whereSeparator: \.isWhitespace)
        guard let last = words.last else { return nil }
        let whole = words.joined(separator: " ")
        if whole.count <= lineCharacters { return whole }
        let budget = lineCharacters - 1
        var kept: [Substring] = []
        var length = 0
        for word in words.reversed() {
            let added = kept.isEmpty ? word.count : word.count + 1
            if length + added > budget { break }
            kept.append(word)
            length += added
        }
        if kept.isEmpty { return "…" + last.suffix(budget) }
        return "…" + kept.reversed().joined(separator: " ")
    }

    static func levels(_ samples: [Float]) -> [UInt8] {
        let buckets: [Float]
        if samples.count > levelCount {
            buckets = (0..<levelCount).map { index in
                let start = index * samples.count / levelCount
                let end = (index + 1) * samples.count / levelCount
                return samples[start..<end].max() ?? 0
            }
        } else {
            buckets = Array(repeating: 0, count: levelCount - samples.count) + samples
        }
        return buckets.map { UInt8((LevelBars.fraction(for: $0) * 255).rounded()) }
    }
}

@MainActor
protocol RecordingActivityHandle: AnyObject {
    var id: String { get }
    func update(_ state: RecordingActivityPlan.State) async
    func end(_ state: RecordingActivityPlan.State, immediately: Bool) async
}

@MainActor
protocol RecordingActivityBackend {
    var isEnabled: Bool { get }
    func request(_ state: RecordingActivityPlan.State) throws -> any RecordingActivityHandle
    func running() -> [any RecordingActivityHandle]
    func publish(_ snapshot: RecordingShared.Snapshot)
}

@MainActor
final class RecordingActivityOwner {
    private struct Live {
        let take: Int
        let handle: (any RecordingActivityHandle)?
    }

    private let backend: any RecordingActivityBackend
    private var live: Live?
    private var published: RecordingShared.Snapshot?
    private var nextRefresh = Date.distantFuture
    private var tail: Task<Void, Never>?

    init(backend: any RecordingActivityBackend = ActivityKitBackend()) {
        self.backend = backend
    }

    var isEnabled: Bool { backend.isEnabled }

    func handle(_ event: RecordingActivityEvent) {
        switch event {
        case .state(let take, let state):
            if live?.take == take {
                if let handle = live?.handle { enqueue { await handle.update(state) } }
            } else {
                begin(take: take, state)
            }
            publish(RecordingShared.Snapshot(state))
        case .end(let take, let state, let immediately):
            guard live?.take == take else { return }
            let handle = live?.handle
            live = nil
            publish(.idle)
            if let handle { enqueue { await handle.end(state, immediately: immediately) } }
        }
    }

    /// Ends every activity that isn't this process's current take, and clears the shared state when no take is live.
    func endStale() {
        let keeping = live?.handle?.id
        let stale = backend.running().filter { $0.id != keeping }
        if live == nil { publish(.idle) }
        let state = Self.leftover
        for handle in stale { enqueue { await handle.end(state, immediately: true) } }
    }

    /// Publishing reloads every widget, and a running clock counts by itself, so only a change they show goes out, and now and then a sign that the take still runs.
    private func publish(_ snapshot: RecordingShared.Snapshot) {
        if let published, published.looksLike(snapshot), Date.now < nextRefresh { return }
        published = snapshot
        nextRefresh = snapshot.timerStart == nil ? .distantFuture : Date.now.addingTimeInterval(RecordingShared.refreshInterval)
        backend.publish(snapshot)
    }

    private static var leftover: RecordingActivityPlan.State {
        RecordingActivityPlan.final(outcome: .discarded, elapsed: 0, now: .now).state
    }

    private func begin(take: Int, _ state: RecordingActivityPlan.State) {
        if let previous = live?.handle {
            let leftover = Self.leftover
            enqueue { await previous.end(leftover, immediately: true) }
        }
        var handle: (any RecordingActivityHandle)?
        if backend.isEnabled {
            do {
                handle = try backend.request(state)
            } catch {
                ParolaLog.error(.appLifecycle, "could not start the recording Live Activity", [.error: .error(error)])
            }
        }
        live = Live(take: take, handle: handle)
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task {
            await previous?.value
            await operation()
        }
    }
}

@MainActor
private final class ActivityKitHandle: RecordingActivityHandle {
    private let activity: Activity<RecordingActivityAttributes>
    var id: String { activity.id }

    init(_ activity: Activity<RecordingActivityAttributes>) {
        self.activity = activity
    }

    func update(_ state: RecordingActivityPlan.State) async {
        await activity.update(ActivityContent(state: state, staleDate: RecordingActivityPlan.staleDate(for: state, now: .now)))
    }

    func end(_ state: RecordingActivityPlan.State, immediately: Bool) async {
        await activity.end(
            ActivityContent(state: state, staleDate: nil),
            dismissalPolicy: immediately ? .immediate : .after(Date().addingTimeInterval(5))
        )
    }
}

struct ActivityKitBackend: RecordingActivityBackend {
    var isEnabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    func request(_ state: RecordingActivityPlan.State) throws -> any RecordingActivityHandle {
        ActivityKitHandle(try Activity.request(
            attributes: RecordingActivityAttributes(),
            content: ActivityContent(state: state, staleDate: RecordingActivityPlan.staleDate(for: state, now: .now))
        ))
    }

    func running() -> [any RecordingActivityHandle] {
        Activity<RecordingActivityAttributes>.activities
            .filter { $0.activityState == .active || $0.activityState == .stale }
            .map { ActivityKitHandle($0) }
    }

    func publish(_ snapshot: RecordingShared.Snapshot) {
        RecordingShared.write(snapshot)
        ControlCenter.shared.reloadControls(ofKind: RecordingShared.controlKind)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
