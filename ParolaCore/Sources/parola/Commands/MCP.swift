import ArgumentParser
import Foundation
import ParolaCore
import ParolaMCP

struct MCP: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Run the Model Context Protocol stdio server."
    )

    @Option(help: ArgumentHelp("Keep the files the tools read and write inside this folder, and the library and its words as they are. Repeat it for more folders; without it, any path goes.", valueName: "folder"))
    var allow: [String] = []

    @Flag(help: "With --allow, also let the tools change library entries and words.")
    var allowEdits: Bool = false

    func run() async throws {
        let allowed = allow.isEmpty ? nil : try AllowedFolders(allow, allowsEdits: allowEdits)
        CLIDiagnostics.installIfWanted(alwaysOn: true)
        await StdioRunner.run(server: MCPServer(
            libraryStore: .shared, peopleURL: PeopleStore.defaultStorageURL, allowed: allowed,
            keepsTranscripts: { ToolTranscripts.keptInLibrary(from: TranscriptRules.appDomain()) }
        ))
        await CLIDiagnostics.flush()
    }
}
