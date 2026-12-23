#if os(macOS)
import Darwin
import Foundation

/// Another program's settings file. It is replaced whole and in one step, never through a link and never over a change
/// Parola hasn't read, and what it held before is kept in a dated copy beside it.
struct ProgramSettingsFile: Sendable {
    static let copiesKept = 3

    let url: URL
    let largest: Int

    private var folder: URL { url.deletingLastPathComponent() }

    /// The bytes, or nil when there is no file.
    func read(followingLinks: Bool = false) throws -> Data? {
        var info = stat()
        let answer = followingLinks ? stat(url.path, &info) : lstat(url.path, &info)
        guard answer == 0 else {
            guard errno == ENOENT else { throw ProgramConnectionFailure.unreadable }
            return nil
        }
        guard info.st_mode & S_IFMT == S_IFREG, followingLinks || info.st_nlink == 1 else { throw ProgramConnectionFailure.link }
        guard info.st_size <= largest, let data = try? Data(contentsOf: url) else { throw ProgramConnectionFailure.unreadable }
        return data
    }

    func makeFolder() throws {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw ProgramConnectionFailure.cannotWrite
        }
    }

    /// Swaps `new` in if the file still holds `old`; nil stands for no file on either side. A file made read-only stays.
    func replace(_ old: Data?, with new: Data?) throws {
        guard old == nil || access(url.path, W_OK) == 0 else { throw ProgramConnectionFailure.cannotWrite }
        clearStaged()
        guard let new else {
            guard try read() == old else { throw ProgramConnectionFailure.changed }
            guard unlink(url.path) == 0 else { throw ProgramConnectionFailure.cannotWrite }
            return
        }
        let staged = folder.appending(path: stagedPrefix + UUID().uuidString, directoryHint: .notDirectory)
        var info = stat()
        try write(new, to: staged, permissions: stat(url.path, &info) == 0 ? info.st_mode & 0o777 : 0o600)
        defer { unlink(staged.path) }
        guard try read() == old else { throw ProgramConnectionFailure.changed }
        let onlyIfAbsent = old == nil ? UInt32(RENAME_EXCL) : 0
        guard renamex_np(staged.path, url.path, onlyIfAbsent) == 0 else {
            throw errno == EEXIST ? ProgramConnectionFailure.changed : ProgramConnectionFailure.cannotWrite
        }
    }

    private var stagedPrefix: String { ".\(url.lastPathComponent).parola-" }

    /// Removes what a change that was cut off left behind, told by the exact name Parola gives such a file.
    private func clearStaged() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix(stagedPrefix) {
            let id = String(name.dropFirst(stagedPrefix.count))
            if UUID(uuidString: id)?.uuidString == id { unlink(folder.appending(path: name, directoryHint: .notDirectory).path) }
        }
    }

    // MARK: - Copies

    /// Ends the name of a copy that holds the entry Replace was about to take out.
    private static let replacedMark = "-replaced"

    /// The dated copies beside the file, newest first.
    func copies() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter(isCopy).sorted(by: >).map { folder.appending(path: $0, directoryHint: .notDirectory) }
    }

    /// Puts `data` in a dated copy unless the newest one already holds it, and lets go of all but the last three.
    /// With `holdsForeignEntry` the copy may be all that is left of someone else's entry, so it is never let go of.
    @discardableResult
    func keepCopy(of data: Data, holdsForeignEntry: Bool = false) throws -> URL {
        let earlier = copies()
        if let newest = earlier.first, !holdsForeignEntry || isKeptForGood(newest), (try? Data(contentsOf: newest)) == data { return newest }
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let name = copyPrefix + date.string(from: Date()) + (holdsForeignEntry ? Self.replacedMark : "")
        let copy = folder.appending(path: name, directoryHint: .notDirectory)
        // Never more open than this, whatever the file is: a copy outlives the keys someone takes out of the file.
        try write(data, to: copy, permissions: 0o600)
        let passing = earlier.filter { !isKeptForGood($0) }
        for old in passing.dropFirst(holdsForeignEntry ? Self.copiesKept : Self.copiesKept - 1) { unlink(old.path) }
        return copy
    }

    private func isKeptForGood(_ copy: URL) -> Bool { copy.lastPathComponent.hasSuffix(Self.replacedMark) }

    private var copyPrefix: String { url.lastPathComponent + ".parola-" }

    /// Only names Parola gives its copies, so a file someone else keeps there is never counted or deleted.
    private func isCopy(_ name: String) -> Bool {
        name.hasPrefix(copyPrefix)
            && name.dropFirst(copyPrefix.count).range(of: "^[0-9]{8}-[0-9]{6}-[0-9]{3}(-replaced)?$", options: .regularExpression) != nil
    }

    // MARK: - Writing

    /// Writes a file that isn't there yet and flushes it to the disk.
    private func write(_ data: Data, to target: URL, permissions: mode_t) throws {
        let descriptor = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw ProgramConnectionFailure.cannotWrite }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            guard fchmod(descriptor, permissions) == 0 else { throw ProgramConnectionFailure.cannotWrite }
            try handle.close()
            try DiskFlush.flush(target)
        } catch {
            unlink(target.path)
            throw ProgramConnectionFailure.cannotWrite
        }
    }
}
#endif
