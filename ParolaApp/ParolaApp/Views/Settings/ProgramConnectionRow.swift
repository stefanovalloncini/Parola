import AppKit
import ParolaCore
import SwiftUI

/// Whether the picked program is connected to Parola, with the one button that changes it.
struct ProgramConnectionRow: View {
    let programs: ProgramConnections
    let program: MCPProgram

    var body: some View {
        SettingRow(titleVerbatim: title, descriptionVerbatim: note) {
            HStack(spacing: 8) {
                if programs.changing == program { DSSpinner() }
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
        if let failure = programs.failure(of: program) { return text(for: failure) }
        switch programs.status(of: program) {
        case .checking:
            return nil
        case .failed(let failure):
            return text(for: failure)
        case .known(.notFound):
            return String(localized: "Parola didn't find \(program.name). You can still paste the block below by hand.")
        case .known(.notConnected):
            let offer = String(localized: "Connect adds Parola to \(file) and keeps a copy of the file. \(program.name) can then transcribe files and read your transcripts.")
            return offer + startAgain
        case .known(.connected):
            return String(localized: "\(program.name) can transcribe files and read your transcripts.") + startAgain
        case .known(.other(let entry)):
            let started = entry.hasExtras ? String(localized: "\(shortened(entry)), with more settings") : shortened(entry)
            return String(localized: "\(file) already has a different parola entry: \(started). Replace swaps it for Parola's own and keeps a copy of the file.")
        }
    }

    private var startAgain: String {
        programs.wasChanged(program) ? " " + String(localized: "Start \(program.name) again if it's open.") : ""
    }

    private var file: String { "~/" + program.settingsPath }

    private func shortened(_ entry: MCPServerEntry) -> String {
        entry.summary.count > 120 ? String(entry.summary.prefix(119)) + "…" : entry.summary
    }

    private func text(for failure: ProgramConnectionFailure) -> String {
        switch failure {
        case .unreadable:
            String(localized: "Parola can't read \(file), so it left the file alone. Correct the file, or paste the block below by hand.")
        case .link:
            String(localized: "\(file) is a link to another file, so Parola left it alone. Paste the block below by hand.")
        case .changed:
            String(localized: "Another program just changed \(file), so Parola left it alone. Try again.")
        case .cannotWrite:
            String(localized: "Parola couldn't write \(file). Check that the file isn't locked and the disk isn't full, then try again.")
        case .timedOut:
            String(localized: "\(program.name) didn't answer within 10 seconds. Quit it, then try again.")
        case .refused:
            String(localized: "\(program.name) didn't make the change. Try again, or paste the block below by hand.")
        }
    }
}
