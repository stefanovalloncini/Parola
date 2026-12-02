import Foundation
import IOKit
import ParolaCore

/// Whether a laptop's lid is closed, as the power manager's clamshell state reports it; a Mac without a lid reads open.
enum LidState {
    static func isClosed() -> Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(root) }
        let state = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        return (state as? Bool) ?? false
    }

    /// A test host never reads the real lid, so a test run on a closed laptop behaves like any other.
    static func reader(environment: [String: String] = ProcessInfo.processInfo.environment) -> @Sendable () -> Bool {
        if TestHostSandbox.isTestHost(environment) { return { false } }
        return { isClosed() }
    }
}

extension AppModel {
    /// Whether the input a take opens is the built-in microphone under a closed lid; CoreAudio is asked only while the lid is closed.
    func takeInputIsUnderClosedLid() async -> Bool {
        guard lidIsClosed() else { return false }
        return await inputIsBuiltIn(takeInputDeviceUID())
    }

    /// Whether a take on `uid`, or on the default input when it is nil or gone, records from the built-in microphone.
    func inputIsBuiltIn(_ uid: String?) async -> Bool {
        let lookup = inputDevicesLookup
        let devices = await Self.askCoreAudio { lookup() }
        return MicrophoneOrder.device(order: uid.map { [$0] } ?? [], connected: devices)?.isBuiltIn == true
    }

    /// Said once as the take starts, where it shows its other notes; the take records on.
    func warnIfInputIsUnderClosedLid(take takeID: Int) {
        guard lidIsClosed() else { return }
        Task { [weak self] in
            guard let self, await inputIsBuiltIn(takeInputDeviceUID()) else { return }
            guard activeTake?.id == takeID, let session = recording, session.takeID == takeID, session.isRunning else { return }
            let covered = exportNotice
            exportNotice = ExportNotice(
                message: Self.closedLidMicrophoneMessage(), failures: [], folder: nil, tone: .info, forTake: takeID, whileTakeRuns: true
            )
            keepCovered(covered, take: takeID)
        }
    }

    nonisolated static func closedLidMicrophoneMessage(bundle: Bundle = .main) -> String {
        String(localized: "The built-in microphone is under the closed lid, so it hears almost nothing. Choose another microphone or open the lid.", bundle: bundle)
    }
}
