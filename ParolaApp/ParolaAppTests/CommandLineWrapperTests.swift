import Foundation
import Testing
@testable import Parola

@Suite("The parola command Settings installs")
struct CommandLineWrapperTests {
    private final class Folder {
        let url = FileManager.default.temporaryDirectory.appending(path: "parola-wrapper-\(UUID().uuidString)", directoryHint: .isDirectory)
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    private func wrapper(in folder: Folder, helper: String = "/Applications/Parola.app/Contents/Helpers/parola") -> CommandLineWrapper {
        CommandLineWrapper(folder: folder.url.appending(path: "home/.local/bin", directoryHint: .isDirectory), helper: URL(fileURLWithPath: helper))
    }

    @Test("the script runs the app's own parola with every argument, its path quoted for the shell")
    func scriptContent() {
        let folder = Folder()
        #expect(wrapper(in: folder).contents == """
        #!/bin/sh
        \(CommandLineWrapper.marker)
        exec '/Applications/Parola.app/Contents/Helpers/parola' "$@"

        """)
        let quoted = wrapper(in: folder, helper: "/Users/o'neil/My Apps/Parola.app/Contents/Helpers/parola").contents
        #expect(quoted.contains(#"exec '/Users/o'\''neil/My Apps/Parola.app/Contents/Helpers/parola' "$@""#))
    }

    @Test("install makes the folder and an executable script that passes its arguments on; remove takes it away")
    func installAndRemove() throws {
        let folder = Folder()
        let helper = folder.url.appending(path: "Parola.app/Contents/Helpers/parola")
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nprintf '%s|' \"$@\"\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let wrapper = CommandLineWrapper(folder: folder.url.appending(path: "home/.local/bin", directoryHint: .isDirectory), helper: helper)
        #expect(wrapper.state() == .absent)

        try wrapper.install()
        #expect(wrapper.state() == .installed)
        let mode = try FileManager.default.attributesOfItem(atPath: wrapper.script.path)[.posixPermissions] as? Int
        #expect(mode == 0o755)
        let run = Process()
        run.executableURL = wrapper.script
        run.arguments = ["transcribe", "my talk.m4a", "--mcp"]
        let pipe = Pipe()
        run.standardOutput = pipe
        try run.run()
        run.waitUntilExit()
        let printed = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(printed == "transcribe|my talk.m4a|--mcp|")

        try wrapper.remove()
        #expect(wrapper.state() == .absent)
        #expect(FileManager.default.fileExists(atPath: wrapper.folder.path))
    }

    @Test("a parola that Parola didn't write is neither replaced nor removed")
    func leavesAForeignFileAlone() throws {
        let folder = Folder()
        let wrapper = wrapper(in: folder)
        try FileManager.default.createDirectory(at: wrapper.folder, withIntermediateDirectories: true)
        let mine = "#!/bin/sh\necho mine\n"
        try Data(mine.utf8).write(to: wrapper.script)
        #expect(wrapper.state() == .foreign)
        #expect(throws: CommandLineWrapper.Failure.self) { try wrapper.install() }
        #expect(throws: CommandLineWrapper.Failure.self) { try wrapper.remove() }
        #expect(try String(contentsOf: wrapper.script, encoding: .utf8) == mine)
    }

    @Test("a script for another copy of the app is told apart, and installing points it at this one")
    func replacesAnotherCopysScript() throws {
        let folder = Folder()
        try wrapper(in: folder, helper: "/Users/someone/Downloads/Parola.app/Contents/Helpers/parola").install()
        let this = wrapper(in: folder)
        #expect(this.state() == .runsOtherCopy)
        try this.install()
        #expect(this.state() == .installed)
    }

    @Test("the folder counts as on the PATH written in full, with ~ or with $HOME, and only as a whole entry")
    func pathEntries() {
        let folder = URL(fileURLWithPath: "/Users/someone/.local/bin", isDirectory: true)
        let home = "/Users/someone"
        #expect(CommandLineWrapper.isOnPath(folder, path: "/usr/bin:/Users/someone/.local/bin", home: home))
        #expect(CommandLineWrapper.isOnPath(folder, path: "~/.local/bin:/usr/bin", home: home))
        #expect(CommandLineWrapper.isOnPath(folder, path: "/bin:$HOME/.local/bin/", home: home))
        #expect(!CommandLineWrapper.isOnPath(folder, path: "/usr/bin:/Users/someone/.local/bin2", home: home))
        #expect(!CommandLineWrapper.isOnPath(folder, path: "", home: home))
        #expect(CommandLineWrapper.displayPath(folder, home: home) == "~/.local/bin")
    }

    @Test("the login shell's PATH is the last whole marker line, whatever the startup files print")
    func loginShellOutput() {
        #expect(LoginShellPath.parse("Welcome back\n\nPAROLA_LOGIN_PATH=/opt/homebrew/bin:/usr/bin\n") == "/opt/homebrew/bin:/usr/bin")
        #expect(LoginShellPath.parse("PAROLA_LOGIN_PATH=/usr/bin") == nil)
        #expect(LoginShellPath.parse("no marker here\n") == nil)
        #expect(LoginShellPath.parse("PAROLA_LOGIN_PATH=\n") == nil)
    }
}
