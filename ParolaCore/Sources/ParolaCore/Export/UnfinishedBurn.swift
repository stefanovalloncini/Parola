import Foundation

/// The hidden file a burn writes to, beside the video it will become, named after the process that writes it.
enum UnfinishedBurn {
    static let prefix = ".parola-burn-"
    /// Another Mac may be burning into a shared folder, and its process can't be asked for from here.
    static let sharedFolderAge: TimeInterval = 24 * 3600

    static func file(beside output: URL, process: pid_t = getpid()) -> URL {
        output.deletingLastPathComponent().appendingPathComponent("\(prefix)\(process)-\(UUID().uuidString).mp4")
    }

    /// Removes what burns that a crash or a force quit cut short left in `folder`.
    static func sweep(_ folder: URL, now: Date = Date()) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var volume = statfs()
        let isLocal = statfs(folder.path, &volume) == 0 && volume.f_flags & UInt32(MNT_LOCAL) != 0
        for name in names where name.hasPrefix(prefix) {
            guard let process = pid_t(name.dropFirst(prefix.count).prefix { $0 != "-" }), !isRunning(process) else { continue }
            let path = folder.appendingPathComponent(name).path
            let written = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date ?? now
            if isLocal || now.timeIntervalSince(written) > sharedFolderAge { try? FileManager.default.removeItem(atPath: path) }
        }
    }

    private static func isRunning(_ process: pid_t) -> Bool {
        guard process > 0 else { return true }
        return kill(process, 0) == 0 || errno != ESRCH
    }
}
