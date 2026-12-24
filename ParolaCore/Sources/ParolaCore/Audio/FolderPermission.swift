import Foundation

/// The folders in the home folder that macOS keeps an app out of until the user allows it in
/// System Settings › Privacy & Security › Files & Folders.
public enum GuardedFolder: String, Sendable, CaseIterable {
    case desktop = "Desktop"
    case documents = "Documents"
    case downloads = "Downloads"
}

/// Tells a read macOS holds back for the user's permission from one that is only slow. While its question is on screen
/// macOS parks `open()` on a file in a guarded folder the way a stalled share parks it, and once refused `open()` fails
/// with EPERM, so a read that stopped there names the permission rather than the clock.
public struct FolderPermission: Sendable {
    let home: URL
    /// A cloud file whose bytes are still on the server: opening it waits on the download, not on macOS.
    let isEvicted: @Sendable (URL) -> Bool
    /// The errno `open()` fails with, 0 when the file opens.
    let openError: @Sendable (URL) -> Int32

    public static let system = FolderPermission(
        home: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        isEvicted: { FolderWatcher.FileInfo($0.path)?.isDataless == true },
        openError: { url in
            let descriptor = open(url.path, O_RDONLY)
            guard descriptor >= 0 else { return errno }
            close(descriptor)
            return 0
        }
    )

    /// Following links and opening the file again touch the disk too, and a stalled share parks them as well.
    static let lookDeadline: Duration = .seconds(2)

    private enum Look: Sendable {
        case guarded(GuardedFolder), online, elsewhere
    }

    /// The error for a read of `url` that ran out of time: one still on its way when only a cloud service has the file, refused access
    /// when it is on this Mac in a guarded folder, a read that ran out of time anywhere else.
    public func timedOutRead(of url: URL, clock: any Clock<Duration> = ContinuousClock()) async -> ParolaError {
        let name = url.lastPathComponent
        let look = await BoundedFileRead.run(deadline: Self.lookDeadline, clock: clock) { [self] () -> Look in
            let file = url.resolvingSymlinksInPath()
            if isEvicted(file) { return .online }
            return folder(of: file, under: home.resolvingSymlinksInPath()).map(Look.guarded) ?? .elsewhere
        }
        let found: Look = switch look {
        case .done(let look): look
        case .timedOut: folder(of: url, under: home).map(Look.guarded) ?? .elsewhere
        }
        return switch found {
        case .online: .unreadableFile(name: name, reason: FixedFailureText.fileStillOnline)
        case .guarded(let folder): .fileAccessNotAllowed(name: name, folder: folder)
        case .elsewhere: .fileReadTimedOut(name: name)
        }
    }

    /// The error for a file that failed to read because macOS refused its folder, nil when access is not what stopped it.
    public func refusedRead(of url: URL, clock: any Clock<Duration> = ContinuousClock()) async -> ParolaError? {
        let look = await BoundedFileRead.run(deadline: Self.lookDeadline, clock: clock) { [self] () -> GuardedFolder? in
            guard let folder = folder(of: url.resolvingSymlinksInPath(), under: home.resolvingSymlinksInPath()),
                  openError(url) == EPERM else { return nil }
            return folder
        }
        guard case .done(let folder?) = look else { return nil }
        return .fileAccessNotAllowed(name: url.lastPathComponent, folder: folder)
    }

    private func folder(of url: URL, under home: URL) -> GuardedFolder? {
        let path = url.standardizedFileURL.pathComponents
        let home = home.standardizedFileURL.pathComponents
        guard path.count > home.count + 1, Array(path.prefix(home.count)) == home else { return nil }
        return GuardedFolder(rawValue: path[home.count])
    }
}
