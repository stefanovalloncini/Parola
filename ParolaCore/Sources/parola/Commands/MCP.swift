import ArgumentParser
import Foundation
import ParolaCore
import ParolaMCP

struct MCP: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Run the Model Context Protocol stdio server."
    )

    @Option(help: ArgumentHelp("Keep the files the tools read and write inside this folder. Repeat it for more folders; without it, any path goes.", valueName: "folder"))
    var allow: [String] = []

    func run() async throws {
        let allowed = allow.isEmpty ? nil : try AllowedFolders(allow)
        CLIDiagnostics.installIfWanted(alwaysOn: true)
        await StdioRunner.run(server: MCPServer(libraryStore: .shared, peopleURL: PeopleStore.defaultStorageURL, allowed: allowed))
        await CLIDiagnostics.flush()
    }
}
