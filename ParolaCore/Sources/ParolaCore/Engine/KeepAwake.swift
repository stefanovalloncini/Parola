import Foundation

/// Holds off idle sleep while long work runs. A closed lid still sleeps the Mac, so the watchdogs count on a suspending clock.
public struct KeepAwake: Sendable {
    public struct Hold: Sendable {
        private let release: @Sendable () -> Void

        fileprivate init(release: @escaping @Sendable () -> Void) {
            self.release = release
        }

        public func end() {
            release()
        }
    }

    private let begin: @Sendable (_ reason: String) -> @Sendable () -> Void

    /// `begin` takes the hold and returns what lets it go.
    public init(begin: @escaping @Sendable (_ reason: String) -> @Sendable () -> Void) {
        self.begin = begin
    }

    public func hold(_ reason: String) -> Hold {
        Hold(release: begin(reason))
    }

    public static let system = KeepAwake { reason in
        let token = ActivityToken(
            ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: reason)
        )
        return { ProcessInfo.processInfo.endActivity(token.value) }
    }
}

/// `beginActivity` hands back an untyped object that is only ever passed to `endActivity`, which takes it on any thread.
private struct ActivityToken: @unchecked Sendable {
    let value: any NSObjectProtocol

    init(_ value: any NSObjectProtocol) {
        self.value = value
    }
}
