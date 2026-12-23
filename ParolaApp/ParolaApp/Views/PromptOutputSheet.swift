import SwiftUI
import ParolaCore

struct PromptOutputSheet: View {
    let output: AppModel.PromptOutput
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var copied: Bool = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        SheetFrame(
            titleVerbatim: output.promptName,
            onClose: { dismiss() },
            content: { contentBody },
            footer: { footerBody }
        )
        .sheetSize(width: 560, minHeight: 280)
        .footerHasCancel(output.failure == nil)
        .onDisappear {
            resetTask?.cancel()
            resetTask = nil
        }
    }

    @ViewBuilder private var contentBody: some View {
        if let failure = output.failure {
            ContentUnavailableView {
                Label("Couldn't Run This Prompt", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: failure.message)
            } actions: {
                if failure.opensSettings {
                    OpenAISettingsButton(leaf: "PromptOutput.Button.OpenAISettings")
                        .sheetSecondaryAction()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if shownText.isEmpty {
            ContentUnavailableView(
                "No Output",
                systemImage: "sparkles",
                description: Text("The model didn't return any text.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    MarkdownText(text: shownText, style: .body)
                        .padding(DS.Spacing.regular)
                }
                if !output.unsaid.isEmpty {
                    Text("Not in the transcript: \(DictationEditText.list(output.unsaid))")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(DS.Spacing.regular)
                        .axLeaf("PromptOutput.Text.Unsaid")
                }
            }
        }
    }

    private var shownText: String { Self.displayText(output.text) }

    static func displayText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ViewBuilder private var footerBody: some View {
        if output.failure != nil {
            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .sheetPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                    .axLeaf("PromptOutput.Button.Close")
            }
        } else {
            HStack(spacing: DS.Spacing.small) {
                Spacer()

                Button("Open in Mail", action: openInMail)
                    .sheetSecondaryAction()
                    .disabled(shownText.isEmpty)
                    .help("Open a new message in Mail with this text")
                    .axLeaf("PromptOutput.Button.OpenInMail")

                Button("Close") { dismiss() }
                    .sheetSecondaryAction()
                    .keyboardShortcut(.cancelAction)
                    .axLeaf("PromptOutput.Button.Close")

                Button(action: copy) {
                    Label(copied ? "Copied" : "Copy",
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .sheetPrimaryAction()
                .keyboardShortcut(.defaultAction)
                .disabled(shownText.isEmpty)
                .axLeaf("PromptOutput.Button.Copy")
            }
        }
    }

    private func openInMail() {
        let draft = EmailDraft(from: shownText, title: model.currentTranscriptTitle)
        Task {
            let outgoing = await PersonalDataHider(model).outgoing(
                PersonalDataContent(title: draft.subject, texts: [draft.body]), within: model.transcript.map { PersonalDataContent(transcript: $0) }
            )
            model.openMailDraft(title: outgoing.title, body: outgoing.content.texts.first ?? "")
            PersonalDataHider.note(outgoing.count, on: model)
        }
    }

    private func copy() {
        let copy = PersonalDataHider.copy(shownText, of: model.transcript, from: model)
        resetTask?.cancel()
        resetTask = Task {
            guard await copy.value, !Task.isCancelled else { return }
            copied = true
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}
