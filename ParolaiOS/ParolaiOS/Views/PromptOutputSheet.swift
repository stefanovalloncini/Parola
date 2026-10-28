import SwiftUI
import ParolaCore

struct PromptOutputSheet: View {
    let output: AppModel.PromptOutput
    @Environment(\.dismiss) private var dismiss
    @State private var copied: Bool = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(output.promptName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: copy) {
                            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .disabled(shownText.isEmpty)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .close) { dismiss() }
                    }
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
                VStack(alignment: .leading, spacing: DS.Spacing.regular) {
                    ForEach(Array(Self.blocks(of: shownText).enumerated()), id: \.offset) { _, block in
                        Text(Self.rendered(block))
                            .font(.body)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
        }
    }

    private var shownText: String { Self.displayText(output.text) }

    static func blocks(of text: String) -> [String] {
        text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func rendered(_ block: String) -> AttributedString {
        var result = AttributedString()
        for (index, line) in block.components(separatedBy: "\n").enumerated() {
            if index > 0 { result.append(AttributedString("\n")) }
            result.append(renderedLine(line))
        }
        return result
    }

    private static func renderedLine(_ line: String) -> AttributedString {
        var content = line
        var prefix = ""
        var heading = false
        if let range = content.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
            content.removeSubrange(range)
            heading = true
        } else if let range = content.range(of: #"^\s*[-*]\s+"#, options: .regularExpression) {
            content.removeSubrange(range)
            prefix = "\u{2022}  "
        }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var attributed = (try? AttributedString(markdown: content, options: options)) ?? AttributedString(content)
        if heading { attributed.font = .body.bold() }
        return AttributedString(prefix) + attributed
    }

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
