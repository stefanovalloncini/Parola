import SwiftUI
import AppKit
import ParolaCore

struct DiagnosticsSection: View {
    @Environment(AppModel.self) private var model
    var directory: URL = AppModel.diagnosticsDirectory
    @State private var hasDiagnostics = false
    @State private var diagnosticsFailure: String?

    var body: some View {
        SettingsSection("When something goes wrong") {
            LabeledContent {
                HStack(spacing: 8) {
                    Button("Export…") { exportDiagnostics() }
                        .accessibilityLabel("Export Diagnostics…")
                        .axLeaf("Advanced.Button.ExportDiagnostics")
                    Button("Reveal in Finder") {
                        Task { await model.revealDiagnostics(directory: directory) }
                    }
                    .axLeaf("Advanced.Button.RevealDiagnostics")
                    Button("Delete", role: .destructive) {
                        Task {
                            await model.deleteDiagnostics(directory: directory)
                            hasDiagnostics = await model.diagnosticsRecordsExist(directory: directory)
                        }
                    }
                    .accessibilityLabel("Delete Diagnostics")
                    .axLeaf("Advanced.Button.DeleteDiagnostics")
                    .disabled(!hasDiagnostics)
                }
            } label: {
                Text("Diagnostics log")
                Text("What Parola did in the last 7 days, to send with a problem report. It holds no transcripts and no file names. Export adds crash reports, which hold file paths.")
                    .axLeaf("Advanced.Text.DiagnosticsRetention")
                    .help("Up to 10 MB. The crash reports are from the last 14 days and also name the Mac's model. They hold no transcript text.")
            }
            .alert(
                Text("Couldn't export diagnostics"),
                isPresented: Binding(
                    get: { diagnosticsFailure != nil },
                    set: { if !$0 { diagnosticsFailure = nil } }
                ),
                presenting: diagnosticsFailure
            ) { _ in
                Button("OK") {}
            } message: { message in
                Text(message)
            }
        }
        .task {
            hasDiagnostics = await model.diagnosticsRecordsExist(directory: directory)
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                hasDiagnostics = await model.diagnosticsRecordsExist(directory: directory)
            }
        }
    }

    private func exportDiagnostics() {
        Task {
            do {
                try await model.exportDiagnostics(directory: directory)
            } catch {
                diagnosticsFailure = FailureText.message(for: error)
            }
            hasDiagnostics = await model.diagnosticsRecordsExist(directory: directory)
        }
    }
}
