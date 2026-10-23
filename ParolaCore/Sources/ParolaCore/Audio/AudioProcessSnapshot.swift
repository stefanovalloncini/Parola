#if os(macOS)
import Foundation
import CoreAudio
import Darwin
import os

/// The process macOS holds responsible for another, which is how it ties a helper to the app in its microphone indicator.
public enum ResponsibleProcess {
    private typealias LookupFn = @convention(c) (pid_t) -> pid_t

    // libsystem SPI, loaded the way the TCC check is; acceptable for direct distribution, not Mac App Store.
    private static let lookup: LookupFn? = {
        let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        if symbol == nil { ParolaLog.notice(.audioCapture, "the responsible-process lookup is missing, so helpers are matched by bundle ID only") }
        return symbol.map { unsafeBitCast($0, to: LookupFn.self) }
    }()

    /// The pid macOS holds responsible for `pid`; nil when the lookup is missing or the process has none.
    public static func pid(for pid: Int32) -> Int32? {
        guard let lookup else { return nil }
        let responsible = lookup(pid)
        return responsible > 0 ? responsible : nil
    }
}

public enum AudioProcessSnapshot {
    /// Every process Core Audio lists, with what it runs; reads no permission and registers nothing.
    public static func current(responsiblePID: (Int32) -> Int32? = ResponsibleProcess.pid(for:)) -> [AudioProcessInfo] {
        AudioProcessObjectList.current().compactMap { object in
            guard let pid = AudioProcessObjectList.pid(of: object) else { return nil }
            let runsInput = AudioProcessObjectList.isRunningInput(object) ?? false
            let runsOutput = AudioProcessObjectList.isRunningOutput(object) ?? false
            return AudioProcessInfo(
                pid: pid,
                bundleID: AudioProcessObjectList.bundleID(of: object),
                runsInput: runsInput,
                runsOutput: runsOutput,
                responsiblePID: runsInput || runsOutput ? responsiblePID(pid) : nil
            )
        }
    }
}
#endif
