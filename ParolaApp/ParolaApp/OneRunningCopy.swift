import AppKit
import ParolaCore
import Security

/// A second launch hands over to the Parola already open and quits, so two copies never work on one library.
enum OneRunningCopy {

    struct Copy: Equatable, Sendable {
        let pid: pid_t
        let startedAt: Date?
        let isTerminated: Bool
        let matchesThisBuild: Bool
    }

    /// Release builds only. A Debug build, and the Xcode test host that runs under Parola's bundle id, never take part.
    static let isReleaseBuild: Bool = {
        #if DEBUG
        return false
        #else
        return true
        #endif
    }()

    /// The oldest copy to hand over to, or nil when this launch is the one that stays. Equal start times go to the lower pid, so two copies started together never both quit.
    nonisolated static func copyToHandOverTo(startedAt: Date?, pid: pid_t, among copies: [Copy]) -> Copy? {
        guard let startedAt else { return nil }
        let older = copies.filter { copy in
            guard copy.pid != pid, !copy.isTerminated, copy.matchesThisBuild, let theirs = copy.startedAt else { return false }
            return theirs < startedAt || (theirs == startedAt && copy.pid < pid)
        }
        return older.min { ($0.startedAt ?? .distantFuture, $0.pid) < ($1.startedAt ?? .distantFuture, $1.pid) }
    }

    @MainActor
    static func handOverIfAnotherCopyRuns(bootstrap: AppBootstrap) {
        guard isReleaseBuild, bootstrap.mode == .normal, let bundleID = Bundle.main.bundleIdentifier else { return }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != getpid() }
        guard !others.isEmpty else { return }
        let requirement = designatedRequirement()
        let copies = others.map { app in
            Copy(
                pid: app.processIdentifier,
                startedAt: startDate(of: app.processIdentifier),
                isTerminated: app.isTerminated,
                matchesThisBuild: requirement.map { satisfies($0, pid: app.processIdentifier) } ?? false
            )
        }
        guard let older = copyToHandOverTo(startedAt: startDate(of: getpid()), pid: getpid(), among: copies),
              let url = others.first(where: { $0.processIdentifier == older.pid })?.bundleURL else { return }
        let reopened = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in
            reopened.signal()
        }
        _ = reopened.wait(timeout: .now() + 2)
        ParolaLog.info(.appLifecycle, "another copy of Parola is running; handed over to it")
        exit(0)
    }

    /// When the kernel started the process: both copies are read the same way, whether or not LaunchServices has registered them yet.
    nonisolated static func startDate(of pid: pid_t) -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let started = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: TimeInterval(started.tv_sec) + TimeInterval(started.tv_usec) / 1_000_000)
    }

    nonisolated private static func designatedRequirement() -> SecRequirement? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }

    nonisolated private static func satisfies(_ requirement: SecRequirement, pid: pid_t) -> Bool {
        var guest: SecCode?
        let attributes = [kSecGuestAttributePid as String: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess, let guest else { return false }
        return SecCodeCheckValidity(guest, [], requirement) == errSecSuccess
    }
}
