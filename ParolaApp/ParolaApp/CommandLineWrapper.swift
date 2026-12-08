import Darwin
import Foundation

/// The `parola` script Settings ▸ MCP & Automation puts in a bin folder: it runs the tool inside the app, so the
/// command updates with the app. A file there that Parola didn't write is never changed or removed.
struct CommandLineWrapper: Sendable {
    enum State: Equatable, Sendable {
        case absent
        case installed
        case runsOtherCopy
        case foreign
    }

    enum Failure: Error {
        case notOurs
    }

    static let marker = "# Installed by Parola: runs the parola tool inside the app. Parola's Settings > MCP & Automation removes it."
    static let defaultFolder = URL.homeDirectory.appending(path: ".local/bin", directoryHint: .isDirectory)

    let folder: URL
    let helper: URL

    var script: URL { folder.appending(path: "parola", directoryHint: .notDirectory) }

    var contents: String {
        "#!/bin/sh\n\(Self.marker)\nexec \(Self.shellQuoted(helper.path)) \"$@\"\n"
    }

    /// A path as the pane shows it, with the home folder as `~`.
    static func displayPath(_ url: URL, home: String = NSHomeDirectory()) -> String {
        let path = url.standardizedFileURL.path
        guard path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }

    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    func state() -> State {
        guard (try? FileManager.default.attributesOfItem(atPath: script.path)) != nil else { return .absent }
        guard let text = try? String(contentsOf: script, encoding: .utf8),
              text.hasPrefix("#!/bin/sh\n\(Self.marker)\n")
        else { return .foreign }
        return text == contents ? .installed : .runsOtherCopy
    }

    func install() throws {
        guard state() != .foreign else { throw Failure.notOurs }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: script, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }

    func remove() throws {
        switch state() {
        case .absent: return
        case .foreign: throw Failure.notOurs
        case .installed, .runsOtherCopy: try FileManager.default.removeItem(at: script)
        }
    }

    /// Whether `folder` is an entry of `path`, written as a full path, with `~` or with `$HOME`.
    static func isOnPath(_ folder: URL, path: String, home: String = NSHomeDirectory()) -> Bool {
        let wanted = folder.standardizedFileURL.path
        return path.split(separator: ":").contains { entry in
            var entry = String(entry)
            for prefix in ["~", "$HOME", "${HOME}"] where entry == prefix || entry.hasPrefix(prefix + "/") {
                entry = home + entry.dropFirst(prefix.count)
                break
            }
            return URL(fileURLWithPath: entry).standardizedFileURL.path == wanted
        }
    }
}

/// The PATH a new Terminal window gets: what the user's login shell sets up, which an app opened from the Dock never sees.
enum LoginShellPath {
    static let marker = "PAROLA_LOGIN_PATH="

    /// The PATH on the last whole line that starts with the marker, whatever the shell's startup files print before it.
    static func parse(_ output: String) -> String? {
        let complete = output.split(separator: "\n", omittingEmptySubsequences: false).dropLast()
        guard let line = complete.last(where: { $0.hasPrefix(marker) }) else { return nil }
        let path = String(line.dropFirst(marker.count))
        return path.isEmpty ? nil : path
    }

    static var userShell: String {
        if let shell = ProcessInfo.processInfo.environment["SHELL"], !shell.isEmpty { return shell }
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell { return String(cString: shell) }
        return "/bin/zsh"
    }

    /// Runs the shell as Terminal does, interactive and login, with no input; nil when it fails or takes too long.
    static func read(shell: String = LoginShellPath.userShell, timeout: Duration = .seconds(5)) async -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-ilc", "printf '\\n%s%s\\n' '\(marker)' \"$PATH\""]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let (chunks, feed) = AsyncStream<Data>.makeStream()
        // Read as it comes rather than to the end: a job the startup files leave running can hold the pipe open.
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { feed.finish() } else { feed.yield(data) }
        }
        defer {
            pipe.fileHandleForReading.readabilityHandler = nil
            if process.isRunning { process.terminate() }
        }
        do { try process.run() } catch { return nil }
        let watchdog = Task {
            try? await Task.sleep(for: timeout)
            feed.finish()
        }
        defer { watchdog.cancel() }
        var output = Data()
        for await chunk in chunks {
            output.append(chunk)
            if let path = parse(String(decoding: output, as: UTF8.self)) { return path }
        }
        return nil
    }
}
