import Foundation
import Testing
import ParolaCore
@testable import parola

@Suite("parola --version and the newer-app note")
struct VersionStampTests {
    private let app = URL(fileURLWithPath: "/Applications/Parola.app", isDirectory: true)

    @Test("the line holds the marketing version, the build number and the commit with its date")
    func lineShape() {
        let known = CommandLineVersion(version: "1.0.0", build: "370", commit: "05b916d", commitDate: "2026-12-08")
        #expect(known.line == "1.0.0 (build 370, commit 05b916d, 2026-12-08)")
        let noGit = CommandLineVersion(version: "1.0.0", build: "370", commit: nil, commitDate: nil)
        #expect(noGit.line == "1.0.0 (build 370, commit unknown)")
        let nothing = CommandLineVersion(version: "1.0.0", build: nil, commit: nil, commitDate: nil)
        #expect(nothing.line == "1.0.0 (build unknown, commit unknown)")
    }

    @Test("this build's stamp has that shape")
    func stampedLine() throws {
        let line = buildStamp.line
        let shape = try Regex(#"^\d+\.\d+\.\d+ \(build (\d+|unknown), commit ([0-9a-f]{7,}, \d{4}-\d{2}-\d{2}|unknown)\)$"#)
        #expect(line.wholeMatch(of: shape) != nil, "\(line)")
        #expect(line.hasPrefix(Parola.version + " "))
    }

    @Test("a newer app build gets one line naming both builds and the app's own parola")
    func newerAppNote() throws {
        let tool = CommandLineVersion(version: "1.0.0", build: "370", commit: "05b916d", commitDate: "2026-12-08")
        let note = try #require(tool.newerAppNote(appBuild: "372", app: app, toolName: "parola"))
        #expect(note == "note: /Applications/Parola.app is build 372, newer than this parola (build 370). Its own parola is /Applications/Parola.app/Contents/Helpers/parola.")
        #expect(!note.contains("\n"))
    }

    @Test("the same build, an older app, no app or an unknown build say nothing")
    func noNote() {
        let tool = CommandLineVersion(version: "1.0.0", build: "370", commit: nil, commitDate: nil)
        #expect(tool.newerAppNote(appBuild: "370", app: app, toolName: "parola") == nil)
        #expect(tool.newerAppNote(appBuild: "369", app: app, toolName: "parola") == nil)
        #expect(tool.newerAppNote(appBuild: nil, app: app, toolName: "parola") == nil)
        #expect(tool.newerAppNote(appBuild: "beta", app: app, toolName: "parola") == nil)
        let unstamped = CommandLineVersion(version: "1.0.0", build: nil, commit: nil, commitDate: nil)
        #expect(unstamped.newerAppNote(appBuild: "372", app: app, toolName: "parola") == nil)
    }

    @Test("a tool inside an app is compared with that app, any other with the one in Applications")
    func comparedApp() {
        let inside = URL(fileURLWithPath: "/Users/someone/Apps/Parola.app/Contents/Helpers/parola")
        #expect(CommandLineVersion.comparedApp(executable: inside).path == "/Users/someone/Apps/Parola.app")
        let built = URL(fileURLWithPath: "/Users/someone/Parola/ParolaCore/.build/release/parola")
        #expect(CommandLineVersion.comparedApp(executable: built).path == "/Applications/Parola.app")
    }

    @Test("an app's build number comes from its Info.plist, and a missing app has none")
    func appBuild() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-cli-app-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appendingPathComponent("Parola.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": "372"], format: .xml, options: 0)
        try info.write(to: contents.appendingPathComponent("Info.plist"))
        #expect(CommandLineVersion.build(ofApp: app) == "372")
        #expect(CommandLineVersion.build(ofApp: folder.appendingPathComponent("Missing.app")) == nil)
    }

    @Test("the note stays off whenever stderr carries NDJSON or a client reads it")
    func noteStaysOffInMCPModes() {
        #expect(NewerAppNote.isDue(arguments: ["transcribe", "talk.m4a"]))
        #expect(NewerAppNote.isDue(arguments: []))
        #expect(!NewerAppNote.isDue(arguments: ["transcribe", "talk.m4a", "--mcp"]))
        #expect(!NewerAppNote.isDue(arguments: ["talk.m4a", "--mcp"]))
        #expect(!NewerAppNote.isDue(arguments: ["mcp"]))
    }
}
