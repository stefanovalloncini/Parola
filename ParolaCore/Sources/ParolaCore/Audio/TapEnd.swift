import Foundation

/// A source that can tell its watched processes are gone; system-audio sources don't, so their `whenCaptureEnds` stays as it was.
public protocol TargetsGoneReporting: LiveAudioSource {
    func whenTargetsGone(_ handler: @escaping @Sendable () -> Void) async
    /// The process objects watched now.
    func watchedProcessObjects() async -> [UInt32]
    /// Watches only `survivors` from here on, reporting the next departure to `handler`.
    func rewatchTargets(_ survivors: [UInt32], _ handler: @escaping @Sendable () -> Void) async
    /// Points the running capture at `objects`, rebuilding the tap on them when it can't follow in place; false when the source can't follow them.
    func retarget(to objects: [UInt32]) async -> Bool
    /// From here on a watch also reports an object `targets` lists that it hadn't seen, such as a helper the app started again.
    func followArrivals(from targets: @escaping @Sendable () -> [UInt32]) async
    /// Returns once no rebuild of the capture is under way, so an end is never judged on a tap that is being built again.
    func untilRebuilt() async
}

public extension TargetsGoneReporting {
    func watchedProcessObjects() async -> [UInt32] { [] }
    func rewatchTargets(_ survivors: [UInt32], _ handler: @escaping @Sendable () -> Void) async {
        await whenTargetsGone(handler)
    }
    func retarget(to objects: [UInt32]) async -> Bool { false }
    func followArrivals(from targets: @escaping @Sendable () -> [UInt32]) async {}
    func untilRebuilt() async {}
}

/// How an app-only capture ended: the app quit, or it is still running but its audio went away.
public enum TapEnd: Sendable, Equatable {
    case quit
    case stoppedSending

    /// What the process list says now: the bundle's objects, and whether one is playing.
    public struct Probe: Sendable {
        public var objects: @Sendable () -> [UInt32]
        public var isRunningOutput: @Sendable (UInt32) -> Bool

        public init(objects: @escaping @Sendable () -> [UInt32], isRunningOutput: @escaping @Sendable (UInt32) -> Bool) {
            self.objects = objects
            self.isRunningOutput = isRunningOutput
        }
    }

    enum Verdict: Sendable, Equatable {
        case ended(TapEnd)
        case alive(survivors: [UInt32])
    }

    /// A process that still plays keeps the tap fed, so only an end with no one outputting counts.
    static func verdict(watched: [UInt32], probe: Probe) -> Verdict {
        verdict(watched: watched, current: probe.objects(), probe: probe)
    }

    static func verdict(watched: [UInt32], current: [UInt32], probe: Probe) -> Verdict {
        guard !current.isEmpty else { return .ended(.quit) }
        let survivors = watched.filter(current.contains)
        if survivors.contains(where: probe.isRunningOutput) { return .alive(survivors: survivors) }
        if current.contains(where: { !watched.contains($0) }) { return .ended(.stoppedSending) }
        return .alive(survivors: survivors)
    }

    /// Waits out `settle`, then reads the verdict; nil if cancelled meanwhile.
    static func settled(after settle: Duration, on clock: any Clock<Duration>, watched: [UInt32], probe: Probe) async -> Verdict? {
        guard (try? await clock.sleep(for: settle)) != nil else { return nil }
        return verdict(watched: watched, probe: probe)
    }

    /// The end once settled. A tap that is still alive, or that can follow the app's new audio process, is watched again through `rearm` and gives nil;
    /// `followed` hears that it followed. One that stopped sending is watched too, so a helper that comes back later is still followed.
    public static func resolve(
        _ tap: any TargetsGoneReporting, after settle: Duration, on clock: any Clock<Duration>, probe: Probe,
        followed: @escaping @Sendable () -> Void = {}, rearm: @escaping @Sendable () -> Void
    ) async -> TapEnd? {
        let watched = await tap.watchedProcessObjects()
        // A tap still waiting for the app's first audio process has nothing to settle, and every moment waited is audio lost.
        if !watched.isEmpty {
            guard (try? await clock.sleep(for: settle)) != nil else { return nil }
        }
        // A restarted audio system renumbers the app's processes while the tap's reconnect rebuilds it.
        await tap.untilRebuilt()
        let current = probe.objects()
        if current.contains(where: { !watched.contains($0) }), await tap.retarget(to: current) {
            await tap.rewatchTargets(current, rearm)
            followed()
            return nil
        }
        switch verdict(watched: watched, current: current, probe: probe) {
        case .ended(.stoppedSending):
            await tap.rewatchTargets(current, rearm)
            return .stoppedSending
        case .ended(let end): return end
        case .alive(let survivors):
            await tap.rewatchTargets(survivors, rearm)
            return nil
        }
    }
}
