import Foundation

/// The folders `--allow` keeps a server's file arguments inside. A server with such limits also keeps its tools from changing the library or
/// the word lists, unless `--allow-edits` lets them.
public struct AllowedFolders: Sendable {
    private let folders: [String]
    let allowsEdits: Bool

    public init(_ paths: [String], allowsEdits: Bool = false) throws {
        self.allowsEdits = allowsEdits
        folders = try paths.map { path in
            guard let folder = Self.realPath(path), Self.isDirectory(folder) else {
                throw MCPToolError("--allow \"\(path)\": there is no such folder.")
            }
            return folder
        }
    }

    var list: String { folders.joined(separator: ", ") }

    /// `path` with its links resolved; throws when that lands outside the folders. Use the returned path, not `path`, from then on.
    func resolve(_ path: String) throws -> String {
        guard path.hasPrefix("/") else { throw MCPToolError("\"\(path)\" must be an absolute path.") }
        let refusal = MCPToolError("\"\(path)\" is outside the folders this server may use: \(list)")
        // Split by byte, as the file system does: a combining mark after a slash hides that slash from Character.
        var parts = path.utf8.split(separator: UInt8(ascii: "/")).map { String(decoding: $0, as: UTF8.self) }
        var missing = ""
        while true {
            let existing = "/" + parts.joined(separator: "/")
            if let real = Self.realPath(existing) {
                let resolved = real + missing
                guard folders.contains(where: { Self.isInside(resolved, $0) }) else { throw refusal }
                return resolved
            }
            // Something is there but leads nowhere: a dangling link, a loop, a folder closed to us.
            var info = stat()
            guard lstat(existing, &info) != 0, errno == ENOENT, let last = parts.popLast(), last != ".." else { throw refusal }
            missing = "/" + last + missing
        }
    }

    /// Throws unless the server's tools may edit; `target` is what the tool would change, as in "the library".
    func requireEdits(for tool: String, of target: String) throws {
        guard !allowsEdits else { return }
        throw MCPToolError("\(tool) is off while the server runs with --allow: it changes \(target). To turn on the tools that edit entries and words, add --allow-edits to the server's command.")
    }

    /// `resolve` for a file to read. A folder is refused: the app queues what is in it, links that lead out included.
    func resolveFile(_ path: String) throws -> String {
        let resolved = try resolve(path)
        guard !Self.isDirectory(resolved) else {
            throw MCPToolError("\"\(path)\" is a folder. With --allow, name each file.")
        }
        return resolved
    }

    /// Both sides come from realpath, which spells names as the disk does, so bytes compare right on any volume.
    private static func isInside(_ path: String, _ folder: String) -> Bool {
        folder == "/" || (path + "/").utf8.starts(with: (folder + "/").utf8)
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
