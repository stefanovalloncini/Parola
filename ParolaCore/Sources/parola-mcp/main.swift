import Foundation
import ParolaCore
import ParolaMCP

// Backward-compat shim for MCP-client configs that still point at the standalone binary.
if CommandLine.arguments.dropFirst().contains("--version") {
    print(buildStamp.line)
    exit(0)
}
// Nothing else is parsed here, and a folder limit passed over in silence would look like one that holds.
if CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--allow") }) {
    FileHandle.standardError.write(Data("parola-mcp doesn't take --allow. Run `parola mcp --allow <folder>` instead.\n".utf8))
    exit(64)
}
let diagnostics = DiagnosticsBootstrap(periodicFlush: true)
await StdioRunner.run(server: MCPServer(
    libraryStore: .shared, peopleURL: PeopleStore.defaultStorageURL,
    keepsTranscripts: { ToolTranscripts.keptInLibrary(from: TranscriptRules.appDomain()) }
))
diagnostics.stopPeriodicFlush()
