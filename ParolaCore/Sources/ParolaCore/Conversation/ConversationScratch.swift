import Foundation

/// The folders a conversation's mix is written in while it runs, and the sweep for the ones a quit or a crash left behind.
public enum ConversationScratch {
    /// How long a folder sits untouched before a sweep may take it.
    public static let quiet: TimeInterval = 10 * 60

    /// Each front end names its folders apart, so none sweeps another's.
    public static let appPrefix = "parola-conversation-"
    public static let commandLinePrefix = "parola-cli-conversation-"
    public static let mcpPrefix = "parola-mcp-conversation-"

    /// A run's lock on its folder, which a sweep in any process respects; it ends with the run, or with the process.
    struct Hold: Sendable {
        let descriptor: Int32

        func release() {
            close(descriptor)
        }
    }

    /// Nil when the folder can't be opened or another run holds it; the run goes on without a hold.
    static func hold(_ folder: URL) -> Hold? {
        let descriptor = open(folder.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return nil
        }
        return Hold(descriptor: descriptor)
    }

    /// Removes the folders in `temp` named with `prefix` that sat untouched for `quiet`, other than those `keeping` names
    /// and those a run holds. On GCD, and each folder held while it goes, so no run can take it up meanwhile.
    public static func sweep(
        in temp: URL = FileManager.default.temporaryDirectory, prefix: String, now: Date = Date(), keeping: Set<String> = []
    ) async {
        await offActorIO(qos: .utility) {
            for folder in quietFolders(in: temp, prefix: prefix, now: now, keeping: keeping) {
                guard let hold = hold(folder) else { continue }
                try? FileManager.default.removeItem(at: folder)
                hold.release()
            }
        }
    }

    private static func quietFolders(in temp: URL, prefix: String, now: Date, keeping: Set<String>) -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey]
        let listed = (try? FileManager.default.contentsOfDirectory(at: temp, includingPropertiesForKeys: keys)) ?? []
        return listed.filter { folder in
            guard folder.lastPathComponent.hasPrefix(prefix), !keeping.contains(folder.lastPathComponent),
                  let values = try? folder.resourceValues(forKeys: Set(keys)), values.isDirectory == true else { return false }
            let contents = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
            let dates = contents.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
            return (dates + [values.contentModificationDate ?? .distantPast]).max() ?? .distantPast < now.addingTimeInterval(-quiet)
        }
    }
}
