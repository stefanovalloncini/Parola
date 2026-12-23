import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Programs Settings connects to Parola")
struct ProgramConnectionsTests {
    private static let server = "/Applications/Parola.app/Contents/Helpers/parola-mcp"

    @Test("a Debug build, a test and the test host have no way to a home folder, and a sandbox only to its own")
    func neverTheRealHome() throws {
        let host = try #require(AppBootstrap.testHost(environment: ["XCTestConfigurationFilePath": ""]))
        let plain = try #require(AppBootstrap.test(from: ["Parola", "--test-mode"]))
        for bootstrap in [host, plain, AppBootstrap.normal] {
            #expect(bootstrap.programHome == nil)
            #expect(ProgramConnections.make(for: bootstrap, server: Self.server) == nil)
        }
        let sandbox = try #require(AppBootstrap.test(from: ["Parola", "--test-mode", "--cache-dir=/tmp/parola-sandbox"]))
        #expect(sandbox.programHome?.path == "/tmp/parola-sandbox/Home")
    }

    @Test("no bridge command and no MCP tool can connect or remove a program")
    func outOfTheBridgesReach() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for folder in ["ParolaApp/ParolaApp/Bridge", "ParolaCore/Sources/ParolaMCP", "ParolaCore/Sources/parola", "ParolaCore/Sources/parola-mcp"] {
            let walker = try #require(FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil))
            var read = 0
            for case let file as URL in walker where file.pathExtension == "swift" {
                let source = try String(contentsOf: file, encoding: .utf8)
                #expect(!source.localizedCaseInsensitiveContains("programConnect"), "\(file.lastPathComponent)")
                read += 1
            }
            #expect(read > 0, "\(folder) has no sources")
        }
    }

    @Test("an entry that isn't Parola's is on show first, and Connect then replaces that one")
    func replacesTheEntryOnShow() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "parola-programs-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appending(path: MCPProgram.cursor.settingsPath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let foreign = #"{"mcpServers": {"parola": {"command": "node"}}}"#
        try Data(foreign.utf8).write(to: file)
        let programs = ProgramConnections(connector: ProgramConnector(places: .confined(to: home), server: Self.server))

        await programs.connect(.cursor)?.value
        #expect(programs.status(of: .cursor) == .known(.other(MCPServerEntry(command: "node"))))
        #expect(try String(contentsOf: file, encoding: .utf8) == foreign)
        #expect(!programs.wasChanged(.cursor))

        await programs.connect(.cursor)?.value
        #expect(programs.status(of: .cursor) == .known(.connected))
        #expect(programs.wasChanged(.cursor))
        #expect(programs.changing == nil)
    }
}
