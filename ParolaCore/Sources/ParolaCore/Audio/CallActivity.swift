#if os(macOS)
import Foundation

/// One audio process as Core Audio reports it.
public struct AudioProcessInfo: Sendable, Equatable {
    public var pid: Int32
    public var bundleID: String?
    public var runsInput: Bool
    public var runsOutput: Bool
    /// The process macOS holds answerable for this one; read only for a process that runs input or output.
    public var responsiblePID: Int32?

    public init(pid: Int32, bundleID: String?, runsInput: Bool, runsOutput: Bool, responsiblePID: Int32? = nil) {
        self.pid = pid
        self.bundleID = bundleID
        self.runsInput = runsInput
        self.runsOutput = runsOutput
        self.responsiblePID = responsiblePID
    }
}

/// A call is an app that holds the microphone and plays sound. These are the rules that read one off the processes Core Audio lists.
public enum CallActivity {
    /// How long an app holds the microphone and plays before it is in a call.
    public static let settle: Duration = .seconds(3)
    /// How long an app goes without the microphone before its call is over.
    public static let grace: Duration = .seconds(10)
    /// How long an app that let go of the microphone must also have played nothing before its call is over; a call app can close its input while muted.
    public static let silence: Duration = .seconds(60)

    /// The app a process belongs to: the watched ID that covers it, else the bundle ID it was found under.
    public struct Owner: Sendable, Equatable {
        public var bundleID: String
        public var isWatched: Bool

        public init(bundleID: String, isWatched: Bool) {
            self.bundleID = bundleID
            self.isWatched = isWatched
        }
    }

    /// Daemons that hold a watched app's call audio in their own process, by the ID of the app they carry it for.
    static let callDaemons: [String: String] = ["com.apple.avconferenced": "com.apple.FaceTime"]

    /// The watched ID that covers `bundleID`: the ID itself or a helper under it, as the taps match, the most specific one if several do. A call daemon counts as the app it carries.
    public static func watchedID(covering bundleID: String, in watched: Set<String>) -> String? {
        let bundleID = callDaemons[bundleID].flatMap { watched.contains($0) ? $0 : nil } ?? bundleID
        return watched.filter { bundleID == $0 || bundleID.hasPrefix($0 + ".") }.max { $0.count < $1.count }
    }

    /// What a tap must match to hear these apps' calls: the apps and the daemons that carry their audio.
    public static func captureIDs(for apps: Set<String>) -> Set<String> {
        apps.union(callDaemons.filter { apps.contains($0.value) }.keys)
    }

    /// The process's own bundle ID decides first; else the app macOS holds responsible for it, which covers the helpers whose IDs name no app (WebKit's, Firefox's). Parola's own processes belong to no one.
    public static func owner(
        of process: AudioProcessInfo, watched: Set<String>, ownPID: Int32, bundleIDOfPID: (Int32) -> String?
    ) -> Owner? {
        if process.pid == ownPID || process.responsiblePID == ownPID { return nil }
        if let own = process.bundleID, let match = watchedID(covering: own, in: watched) {
            return Owner(bundleID: match, isWatched: true)
        }
        let responsible = process.responsiblePID.flatMap(bundleIDOfPID)
        if let responsible, let match = watchedID(covering: responsible, in: watched) {
            return Owner(bundleID: match, isWatched: true)
        }
        guard let bundleID = responsible ?? process.bundleID else { return nil }
        return Owner(bundleID: bundleID, isWatched: false)
    }

    /// What the processes say about the apps: the watched ones that hold the microphone, the watched ones that play, and every app holding the microphone, one entry each.
    public struct Reading: Sendable, Equatable {
        public var micHolders: Set<String> = []
        public var players: Set<String> = []
        public var micUsers: [Owner] = []

        public init(micHolders: Set<String> = [], players: Set<String> = [], micUsers: [Owner] = []) {
            self.micHolders = micHolders
            self.players = players
            self.micUsers = micUsers
        }
    }

    public static func reading(
        of processes: [AudioProcessInfo], watched: Set<String>, ownPID: Int32, bundleIDOfPID: (Int32) -> String?
    ) -> Reading {
        var reading = Reading()
        var users: [String: Owner] = [:]
        for process in processes where process.runsInput || process.runsOutput {
            guard let owner = owner(of: process, watched: watched, ownPID: ownPID, bundleIDOfPID: bundleIDOfPID) else { continue }
            if process.runsInput {
                users[owner.bundleID] = owner
                if owner.isWatched { reading.micHolders.insert(owner.bundleID) }
            }
            if process.runsOutput, owner.isWatched { reading.players.insert(owner.bundleID) }
        }
        reading.micUsers = users.values.sorted { $0.bundleID < $1.bundleID }
        return reading
    }

    /// An app other than Parola that records and plays at once: the process macOS holds responsible for it, and the bundle ID to name it by when one is known.
    public struct Caller: Sendable, Equatable {
        public var pid: Int32
        public var bundleID: String?

        public init(pid: Int32, bundleID: String?) {
            self.pid = pid
            self.bundleID = bundleID
        }
    }

    /// The apps other than Parola that record and play at once, each process counted with the one responsible for it, so input in one helper and sound in another make one app. Input alone is no call: a system service can keep input running all day.
    public static func callers(in processes: [AudioProcessInfo], ownPID: Int32) -> [Caller] {
        let others = processes.filter { $0.pid != ownPID && $0.responsiblePID != ownPID }
        let apps = Dictionary(grouping: others) { $0.responsiblePID ?? $0.pid }
        return apps.keys.sorted().compactMap { app in
            let members = apps[app] ?? []
            guard members.contains(where: \.runsInput), members.contains(where: \.runsOutput) else { return nil }
            let name = members.first { $0.pid == app }?.bundleID ?? members.first(where: \.runsInput)?.bundleID
            return Caller(pid: app, bundleID: name)
        }
    }
}

/// Whether another app has been in a call long enough to slow file runs: on after `CallActivity.settle` of recording and playing, off after `CallActivity.grace` without.
public struct SharedMicrophone: Sendable {
    public private(set) var inUse = false
    private var flippingSince: ContinuousClock.Instant?

    public init() {}

    private var wait: Duration { inUse ? CallActivity.grace : CallActivity.settle }

    /// When a reading with no news would flip `inUse`.
    public var nextDeadline: ContinuousClock.Instant? { flippingSince?.advanced(by: wait) }

    /// True when `inUse` flipped.
    public mutating func update(othersInCall: Bool, at now: ContinuousClock.Instant) -> Bool {
        guard othersInCall != inUse else {
            flippingSince = nil
            return false
        }
        let since = flippingSince ?? now
        guard since.duration(to: now) >= wait else {
            flippingSince = since
            return false
        }
        inUse = othersInCall
        flippingSince = nil
        return true
    }
}

/// Which watched apps are in a call, from the readings it is given and the time each came in.
public struct CallTracker: Sendable {
    public enum Event: Sendable, Equatable {
        case started(String)
        /// `quiet` when the app plays nothing as the call ends.
        case ended(String, quiet: Bool)
    }

    private struct Watch {
        var inCall = false
        var bothSince: ContinuousClock.Instant?
        var withoutInputSince: ContinuousClock.Instant?
        var silentSince: ContinuousClock.Instant?

        var isIdle: Bool { !inCall && bothSince == nil }
    }

    private var watches: [String: Watch] = [:]

    public init() {}

    public var inCall: Set<String> {
        Set(watches.filter(\.value.inCall).keys)
    }

    /// The next moment a reading could change a verdict with no news from Core Audio: a call about to start, or one about to end.
    public var nextDeadline: ContinuousClock.Instant? {
        watches.values.compactMap { watch in
            watch.inCall
                ? watch.withoutInputSince.map { since in
                    let afterGrace = since.advanced(by: CallActivity.grace)
                    return watch.silentSince.map { max(afterGrace, $0.advanced(by: CallActivity.silence)) } ?? afterGrace
                }
                : watch.bothSince.map { $0.advanced(by: CallActivity.settle) }
        }.min()
    }

    public mutating func update(micHolders: Set<String>, players: Set<String>, at now: ContinuousClock.Instant) -> [Event] {
        var events: [Event] = []
        for app in Set(watches.keys).union(micHolders).union(players).sorted() {
            var watch = watches[app] ?? Watch()
            let holds = micHolders.contains(app)
            let plays = players.contains(app)
            if watch.inCall {
                watch.silentSince = plays ? nil : (watch.silentSince ?? now)
                if holds {
                    watch.withoutInputSince = nil
                } else {
                    let since = watch.withoutInputSince ?? now
                    watch.withoutInputSince = since
                    let silent = watch.silentSince.map { $0.duration(to: now) >= CallActivity.silence } ?? false
                    if since.duration(to: now) >= CallActivity.grace, plays || silent {
                        watch = Watch()
                        events.append(.ended(app, quiet: !plays))
                    }
                }
            } else if holds && plays {
                let since = watch.bothSince ?? now
                watch.bothSince = since
                if since.duration(to: now) >= CallActivity.settle {
                    watch = Watch(inCall: true)
                    events.append(.started(app))
                }
            } else {
                watch.bothSince = nil
            }
            watches[app] = watch.isIdle ? nil : watch
        }
        return events
    }

    /// The app quit: its call ends at once, as a quiet end.
    public mutating func quit(_ app: String) -> [Event] {
        guard let watch = watches.removeValue(forKey: app), watch.inCall else { return [] }
        return [.ended(app, quiet: true)]
    }
}
#endif
