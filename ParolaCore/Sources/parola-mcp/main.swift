import Foundation
import ParolaCore
import ParolaMCP

// Backward-compat shim for MCP-client configs that still point at the standalone binary.
if CommandLine.arguments.dropFirst().contains("--version") {
    print(buildStamp.line)
    exit(0)
}
let diagnostics = DiagnosticsBootstrap(periodicFlush: true)
await StdioRunner.run(server: MCPServer(libraryStore: .shared, peopleURL: PeopleStore.defaultStorageURL))
diagnostics.stopPeriodicFlush()
