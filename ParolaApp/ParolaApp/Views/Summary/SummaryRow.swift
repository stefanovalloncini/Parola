import SwiftUI
import ParolaCore

extension Summary {
    /// Who wrote it and what to check, as the iPhone says it.
    var byline: String {
        let writer = provider.isEmpty ? String(localized: "AI") : provider
        return String(localized: "Written by \(writer). Check names and numbers.")
    }
}

struct SummaryRow: View {
    let summary: Summary
    @Environment(AppModel.self) private var model
    @State private var showsOptions = false

    var body: some View {
        HStack(spacing: DS.Spacing.small) {
            Text(verbatim: meta)
                .font(DS.Font.secondaryDigits)
                .foregroundStyle(DS.Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: DS.Spacing.small)
            Button(action: copy) {
                Image(systemName: "doc.on.doc")
                    .font(DS.Font.bodyStrong)
            }
            .buttonStyle(GlyphButtonStyle())
            .foregroundStyle(DS.Color.secondaryText)
            .help("Copy Summary")
            .accessibilityLabel("Copy Summary")
            .axLeaf("Summary.Button.Copy")
            regenerate
        }
        .padding(.bottom, DS.Spacing.large)
    }

    private var meta: String {
        let words = ReadingScriptBuilder.strippingMarkdown(summary.text).split { $0.isWhitespace || $0.isNewline }.count
        return "\(String(localized: "\(words) words")) · \(summary.byline)"
    }

    @ViewBuilder
    private var regenerate: some View {
        if model.isSummarising {
            Button { model.stopAIRun(.summary) } label: {
                HStack(spacing: DS.Spacing.tight) {
                    ProgressView().controlSize(.small)
                    Text("Stop")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .axLeaf("Summary.Button.Stop")
        } else {
            Menu {
                Button("Options…") { showsOptions = true }
                    .axLeaf("Summary.Menu.Options")
                Button("Clear Summary") { model.clearSummary() }
                    .axLeaf("Summary.Button.Clear")
            } label: {
                Text("Regenerate")
            } primaryAction: {
                if canRun { model.summariseTranscript() }
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(canRun ? Text("Write the summary again") : Text(verbatim: model.aiUnavailableReason ?? ""))
            .popover(isPresented: $showsOptions, arrowEdge: .bottom) { SummaryOptionsPopover() }
            .axLeaf("Summary.Button.Regenerate")
        }
    }

    private var canRun: Bool {
        model.transcript != nil && model.isAIAvailable(for: .summary)
    }

    private func copy() {
        var text = summary.text
        if !summary.actionItems.isEmpty {
            text += "\n\n" + String(localized: "Action items:") + "\n"
            text += summary.actionItems.map { "- \($0)" }.joined(separator: "\n")
        }
        PersonalDataHider.copy(text, of: model.transcript, from: model)
    }
}
