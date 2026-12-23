import AppKit
import ParolaCore

enum MoveToApplications {
    /// State tied to this Mac, so it stays out of the settings table and its backups.
    static let declinedDefaultsKey = "didDeclineMoveToApplications"

    nonisolated static func isInsideApplications(_ bundle: URL, folders: [URL] = MoveToApplications.applicationFolders) -> Bool {
        let path = bundle.resolvingSymlinksInPath().standardizedFileURL.path
        return folders.contains { folder in
            let prefix = folder.resolvingSymlinksInPath().standardizedFileURL.path
            return path.hasPrefix(prefix.hasSuffix("/") ? prefix : prefix + "/")
        }
    }

    nonisolated static var applicationFolders: [URL] {
        [FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask),
         FileManager.default.urls(for: .applicationDirectory, in: .userDomainMask)].flatMap { $0 }
    }

    nonisolated static func destinationFolder() -> URL {
        let shared = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if FileManager.default.isWritableFile(atPath: shared.path) { return shared }
        let own = FileManager.default.urls(for: .applicationDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        return own
    }

    @MainActor
    static func offerIfWanted(model: AppModel, defaults: UserDefaults = DefaultsStore.current) {
        guard OneRunningCopy.isReleaseBuild, model.mode == .normal, !CommandLine.arguments.contains("--headless"),
              !defaults.bool(forKey: declinedDefaultsKey), model.isIdleForMove else { return }
        let running = Bundle.main.bundleURL
        let original = Translocation.originalURL(of: running) ?? running
        guard !isInsideApplications(original) else { return }
        let folder = destinationFolder()
        let installed = folder.appendingPathComponent(ApplicationMover.installedName)
        guard !NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.standardizedFileURL == installed.standardizedFileURL }) else { return }

        let alert = NSAlert()
        alert.messageText = String(localized: "Move Parola to your Applications folder?")
        var detail = String(localized: "Parola is running from outside Applications. If you move it there, it keeps the permissions you give it and can install updates.")
        if FileManager.default.fileExists(atPath: installed.path) {
            detail += " " + String(localized: "The copy already in Applications goes to the Trash.")
        }
        alert.informativeText = detail
        alert.addButton(withTitle: String(localized: "Move to Applications"))
        alert.addButton(withTitle: String(localized: "Do Not Move"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Don't ask again")
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if alert.suppressionButton?.state == .on { defaults.set(true, forKey: declinedDefaultsKey) }
        guard response == .alertFirstButtonReturn else { return }
        Task { @MainActor in await move(original, into: folder) }
    }

    @MainActor
    private static func move(_ original: URL, into folder: URL) async {
        do {
            let mover = ApplicationMover.system
            let installed = try await OffMain.io(qos: .userInitiated) {
                let installed = try mover.install(original, into: folder)
                mover.trashOriginal(original)
                return installed
            }
            relaunch(installed)
            AppQuit.request()
        } catch {
            ParolaLog.error(.appLifecycle, "Parola could not move itself to Applications", [.error: .error(error)])
            let alert = NSAlert()
            alert.messageText = String(localized: "Parola couldn't move itself to Applications")
            alert.informativeText = [FailureText.known(error), String(localized: "Parola keeps running from where it is.")]
                .compactMap { $0 }.joined(separator: " ")
            MainRunLoopTurn.perform { _ = alert.runModal() }
        }
    }

    /// A waiter outlives this process and opens the new copy once this one has gone; opening it sooner would hand straight back to this one.
    @MainActor
    static func relaunch(_ bundle: URL) {
        let script = #"""
        i=0
        while kill -0 "$1" 2>/dev/null && [ "$i" -lt 600 ]; do sleep 0.2; i=$((i+1)); done
        kill -0 "$1" 2>/dev/null || exec open "$2"
        """#
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", script, "sh", String(getpid()), bundle.path]
        waiter.standardInput = FileHandle.nullDevice
        waiter.standardOutput = FileHandle.nullDevice
        waiter.standardError = FileHandle.nullDevice
        try? waiter.run()
    }
}

extension AppModel {
    /// Nothing is recording, transcribing, queued to run or waiting on a recovery answer, so a relaunch loses nothing.
    var isIdleForMove: Bool {
        !recordingActive && !hasPendingTakeWork && !transcribeTaskRunning && !batchIsRunning
            && pendingRecovery == nil && watchedLaneIsIdle
    }
}

/// No public API returns the original path of a translocated app, so Security's own functions are looked up by name.
enum Translocation {
    private typealias IsTranslocated = @convention(c) (CFURL, UnsafeMutablePointer<Bool>, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Bool
    private typealias OriginalPath = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?

    /// Nil when the URL is not translocated, or when the functions are not there.
    static func originalURL(of url: URL) -> URL? {
        guard let library = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY),
              let isSymbol = dlsym(library, "SecTranslocateIsTranslocatedURL"),
              let originalSymbol = dlsym(library, "SecTranslocateCreateOriginalPathForURL") else { return nil }
        let isTranslocated = unsafeBitCast(isSymbol, to: IsTranslocated.self)
        let originalPath = unsafeBitCast(originalSymbol, to: OriginalPath.self)
        var translocated = false
        guard isTranslocated(url as CFURL, &translocated, nil), translocated,
              let original = originalPath(url as CFURL, nil)?.takeRetainedValue() else { return nil }
        return original as URL
    }
}
