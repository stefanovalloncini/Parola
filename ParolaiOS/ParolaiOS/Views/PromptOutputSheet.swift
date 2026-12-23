import SwiftUI
import ParolaCore

struct PromptOutputSheet: View {
    let output: AppModel.PromptOutput
    let transcriptTitle: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied: Bool = false
    @State private var isSharing = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(output.promptName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button(action: copy) {
                            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .disabled(shownText.isEmpty)
                        Button { isSharing = true } label: {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                        .disabled(shownText.isEmpty)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .close) { dismiss() }
                    }
                }
                .sheet(isPresented: $isSharing) {
                    ActivityView(items: [SharedPromptOutput(text: shownText, title: transcriptTitle)])
                        .presentationDetents([.medium, .large])
                }
                .onDisappear {
                    resetTask?.cancel()
                    resetTask = nil
                }
        }
    }

    @ViewBuilder private var content: some View {
        if shownText.isEmpty {
            ContentUnavailableView(
                "No Output",
                systemImage: "sparkles",
                description: Text("The model didn’t return any text.")
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ReplyText(blocks: ChatMarkdown.blocks(shownText))
                    if !output.unsaid.isEmpty {
                        Text("Not in the transcript: \(output.unsaid.joined(separator: ", "))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding()
            }
        }
    }

    private var shownText: String { Self.displayText(output.text) }

    static func displayText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func copy() {
        UIPasteboard.general.string = shownText
        copied = true
        resetTask?.cancel()
        resetTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}

/// Mail gets a result's subject line as its subject; any other app gets the whole text, that line included.
final class SharedPromptOutput: NSObject, UIActivityItemSource {
    private let text: String
    private let email: EmailDraft

    init(text: String, title: String) {
        self.text = text
        email = EmailDraft(from: text, title: title)
    }

    func item(for activity: UIActivity.ActivityType?) -> String {
        activity == .mail ? email.body : text
    }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { text }

    func activityViewController(_ controller: UIActivityViewController, itemForActivityType activity: UIActivity.ActivityType?) -> Any? {
        item(for: activity)
    }

    func activityViewController(_ controller: UIActivityViewController, subjectForActivityType activity: UIActivity.ActivityType?) -> String {
        email.subject
    }
}
