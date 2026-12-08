import Foundation
import ParolaCore

/// Says once on stderr when the app this `parola` belongs with is a newer build; never where a client reads stderr.
enum NewerAppNote {
    static func isDue(arguments: [String]) -> Bool {
        !arguments.contains("--mcp") && arguments.first != "mcp"
    }

    static func printIfDue(arguments: [String]) {
        guard isDue(arguments: arguments), let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return }
        let app = CommandLineVersion.comparedApp(executable: executable)
        guard let note = buildStamp.newerAppNote(appBuild: CommandLineVersion.build(ofApp: app), app: app, toolName: "parola") else { return }
        stderr(note)
    }
}
