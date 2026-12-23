#if os(macOS)
import Foundation

/// Where programs and their settings are. The home folder is always handed in, so a test or a sandbox never reaches the real one.
public struct ProgramPlaces: Sendable {
    let home: URL
    let sharedCommandFolders: [String]
    let applicationFolders: [URL]

    /// A whole Mac: `home`, and the folders all its accounts share.
    public static func mac(home: URL) -> ProgramPlaces {
        // A relative entry would mean a different folder, and a different program, wherever Parola was started from.
        let onPath = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        return ProgramPlaces(
            home: home,
            sharedCommandFolders: ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"] + onPath,
            applicationFolders: [URL(fileURLWithPath: "/Applications", isDirectory: true), applications(in: home)]
        )
    }

    /// Only what is inside `home`.
    public static func confined(to home: URL) -> ProgramPlaces {
        ProgramPlaces(home: home, sharedCommandFolders: [], applicationFolders: [applications(in: home)])
    }

    private static func applications(in home: URL) -> URL {
        home.appending(path: "Applications", directoryHint: .isDirectory)
    }

    func settingsFile(of program: MCPProgram) -> ProgramSettingsFile {
        ProgramSettingsFile(
            url: home.appending(path: program.settingsPath, directoryHint: .notDirectory),
            largest: program == .cursor ? 1 << 20 : 1 << 25
        )
    }

    /// The command that changes a program's settings, or for Cursor, which has none, a sign that it is installed.
    func find(_ program: MCPProgram) -> String? {
        switch program {
        case .claudeCode: command("claude")
        case .codex: command("codex")
        case .cursor:
            (applicationFolders.map { $0.appending(path: "Cursor.app") } + [home.appending(path: ".cursor")])
                .map(\.path).first(where: isFolder)
        }
    }

    /// What a program's command runs with. Settings folders set for one shell are dropped, so the command
    /// works on the file inside `home` that Parola reads and copies.
    func environment(running command: String) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["CLAUDE_CONFIG_DIR"] = nil
        environment["CODEX_HOME"] = nil
        environment["DISABLE_AUTOUPDATER"] = "1"
        environment["HOME"] = home.path
        let folders = [URL(fileURLWithPath: command).deletingLastPathComponent().path] + commandFolders
        environment["PATH"] = (folders + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")
        return environment
    }

    private func command(_ name: String) -> String? {
        commandFolders.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) && !isFolder($0) }
    }

    /// The installers' own folders first, then those of the package managers.
    private var commandFolders: [String] {
        let own = [".local/bin", ".claude/local", ".npm-global/bin", ".bun/bin", ".volta/bin"].map { home.appending(path: $0).path }
        return own + sharedCommandFolders + nodeFolders
    }

    private var nodeFolders: [String] {
        let versions = home.appending(path: ".nvm/versions/node")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: versions.path)) ?? []
        return names.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { versions.appending(path: $0).appending(path: "bin").path }
    }

    private func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
#endif
