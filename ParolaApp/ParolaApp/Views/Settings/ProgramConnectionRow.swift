import AppKit
import ParolaCore
import SwiftUI

/// Whether the picked program is connected to Parola, with the one button that changes it.
struct ProgramConnectionRow: View {
    let programs: ProgramConnections
    let program: MCPProgram
    let bridgeIsOn: Bool
    /// Hiding is on somewhere in the app, and this is where it doesn't reach.
    var hidesPersonalData = false

    var body: some View {
        SettingRow(titleVerbatim: title, descriptionVerbatim: note) {
            HStack(spacing: 8) {
                if programs.changing == program { DSSpinner() }
                if case .oldEntryMayBeGone(let copy)? = programs.failure(of: program) {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([copy]) }
                        .help("Reveal the copy of the settings file in Finder")
                        .axLeaf("Automation.Button.ShowProgramCopy")
                }
                button
                    .disabled(programs.changing != nil)
            }
        }
        .task(id: program) { programs.refresh(program) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            programs.refresh(program)
        }
    }

    @ViewBuilder
    private var button: some View {
        switch programs.status(of: program) {
        case .known(.notConnected):
            Button("Connect") { programs.connect(program) }
                .help("Connect \(program.name)")
                .accessibilityLabel("Connect \(program.name)")
                .axLeaf("Automation.Button.ConnectProgram")
        case .known(.connected):
            Button("Remove") { programs.disconnect(program) }
                .help("Remove Parola from \(program.name)")
                .accessibilityLabel("Remove Parola from \(program.name)")
                .axLeaf("Automation.Button.RemoveProgram")
        case .known(.other):
            Button("Replace") { programs.connect(program) }
                .help("Replace the parola entry in \(program.name)")
                .accessibilityLabel("Replace the parola entry in \(program.name)")
                .axLeaf("Automation.Button.ReplaceProgram")
        case .failed:
            Button("Try Again") { programs.refresh(program) }
                .axLeaf("Automation.Button.CheckProgram")
        case .checking, .known(.notFound):
            EmptyView()
        }
    }

    private var title: String {
        switch programs.status(of: program) {
        case .checking: String(localized: "Checking…")
        case .failed: String(localized: "Couldn't check")
        case .known(.notFound): String(localized: "Not found on this Mac")
        case .known(.notConnected): String(localized: "Not connected")
        case .known(.connected): String(localized: "Connected")
        case .known(.other): String(localized: "Another parola entry")
        }
    }

    private var note: String? {
        let status = programs.status(of: program)
        let main = programs.failure(of: program).map(explanation(of:)) ?? text(for: status)
        // It has to be read before Replace is pressed, so it stands beside a failure too.
        guard case .known(.other(let entry)) = status, entry.isLimitedToFolders, let main else { return main }
        return main + " " + String(localized: "Replace also removes its limit to chosen folders.")
    }

    private func text(for status: ProgramConnections.Status) -> String? {
        switch status {
        case .checking:
            return nil
        case .failed(let failure):
            return explanation(of: failure)
        case .known(.notFound):
            return String(localized: "Parola didn't find \(program.name). You can still paste the block below by hand.")
        case .known(.notConnected):
            let offer = String(localized: "Connect adds Parola to \(file) and keeps a copy of the file. \(program.name) can then transcribe files and read your transcripts.")
            return offer + readingNote + bridgeNote + startAgain
        case .known(.connected(let hasTimeLimit)):
            let use = String(localized: "\(program.name) can transcribe files and read your transcripts.")
            return use + readingNote + bridgeNote + startAgain + timeLimit(isSet: hasTimeLimit)
        case .known(.other(let entry)):
            let started = entry.hasExtras ? String(localized: "\(shortened(entry)), with settings of its own") : shortened(entry)
            return String(localized: "\(file) already has a different parola entry: \(started). Replace swaps it for Parola's own and keeps a copy of the file.")
        }
    }

    private var readingNote: String {
        hidesPersonalData ? " " + String(localized: "It reads them as they are: personal data isn't hidden from it.") : ""
    }

    private var bridgeNote: String {
        bridgeIsOn ? " " + String(localized: "While the bridge is on, it can also change and delete entries and change settings.") : ""
    }

    private var startAgain: String {
        programs.wasChanged(program) ? " " + String(localized: "Start \(program.name) again if it's open.") : ""
    }

    private func timeLimit(isSet: Bool) -> String {
        guard program == .codex else { return "" }
        return "\n" + (isSet
            ? String(localized: "Remove also takes out the time limit you set.")
            : String(localized: "Codex stops a tool after 60 seconds. For long recordings, set a higher tool_timeout_sec under [mcp_servers.parola] in \(file)."))
    }

    private var file: String { "~/" + program.settingsPath }

    private func shortened(_ entry: MCPServerEntry) -> String {
        entry.summary.count > 120 ? String(entry.summary.prefix(119)) + "…" : entry.summary
    }

    private func explanation(of failure: ProgramConnectionFailure) -> String {
        switch failure {
        case .unreadable:
            String(localized: "Parola can't read \(file). Correct the file, or paste the block below by hand.")
        case .link:
            String(localized: "\(file) is a link to another file, so Parola left it alone. Paste the block below by hand.")
        case .changed:
            String(localized: "Another program just changed \(file), so Parola left it alone. Try again.")
        case .cannotWrite:
            String(localized: "Parola couldn't write \(file). Check that the file isn't locked and the disk isn't full, then try again.")
        case .timedOut:
            String(localized: "\(program.name) didn't answer within 10 seconds. Quit it, then try again.")
        case .unanswered:
            String(localized: "\(program.name) couldn't read its settings. Open it to see why, or paste the block below by hand.")
        case .refused:
            String(localized: "Parola couldn't confirm the change in \(program.name). Try again, or paste the block below by hand.")
        case .oldEntryMayBeGone(let copy):
            String(localized: "The old parola entry in \(file) may be gone. The file as it was is in \(CommandLineWrapper.displayPath(copy)).")
        }
    }
}
