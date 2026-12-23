import AppKit
import SwiftUI

struct PastedList: Identifiable {
    static let lineLimit = 500
    static let characterLimit = 32_000

    let id = UUID()
    let text: String

    static func prefill(_ clipboard: String) -> String {
        var kept: [Substring] = []
        var length = 0
        for line in clipboard.split(maxSplits: lineLimit, omittingEmptySubsequences: false, whereSeparator: \.isNewline).prefix(lineLimit) {
            length += line.count + (kept.isEmpty ? 0 : 1)
            guard length <= characterLimit else { break }
            kept.append(line)
        }
        return kept.joined(separator: "\n")
    }

    static func fromClipboard() -> PastedList {
        PastedList(text: prefill(NSPasteboard.general.string(forType: .string) ?? ""))
    }
}

/// Paste a List…: the clipboard's text to check over first, one item per line.
struct PasteListSheet: View {
    let instructions: LocalizedStringKey
    let addTitle: LocalizedStringKey
    let leaf: String
    let summary: (String) -> [String]
    let canAdd: (String) -> Bool
    let accessory: AnyView?
    let add: (String) -> Void
    let cancel: () -> Void
    @State private var text: String

    init(
        text: String, instructions: LocalizedStringKey, addTitle: LocalizedStringKey, leaf: String,
        summary: @escaping (String) -> [String] = { _ in [] },
        canAdd: @escaping (String) -> Bool = { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
        accessory: AnyView? = nil,
        add: @escaping (String) -> Void, cancel: @escaping () -> Void
    ) {
        _text = State(initialValue: text)
        self.instructions = instructions
        self.addTitle = addTitle
        self.leaf = leaf
        self.summary = summary
        self.canAdd = canAdd
        self.accessory = accessory
        self.add = add
        self.cancel = cancel
    }

    var body: some View {
        SheetFrame(title: "Paste a List", onClose: cancel) {
            SettingsForm {
                Section {
                    TextEditor(text: $text)
                        .font(DS.Font.body)
                        .scrollContentBackground(.hidden)
                        .frame(height: 180)
                        .accessibilityLabel("Paste a List")
                        .axLeaf("TextEditor.\(leaf)")
                    if let accessory { accessory }
                } footer: {
                    let lines = summary(text)
                    if !lines.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(lines, id: \.self) { Text(verbatim: $0) }
                        }
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .axLeaf("PasteList.Text.Summary")
                    }
                }
            }
            .sheetForm()
        } footer: {
            HStack(spacing: DS.Spacing.small) {
                Spacer(minLength: DS.Spacing.small)
                Button("Cancel", action: cancel)
                    .sheetSecondaryAction()
                    .keyboardShortcut(.cancelAction)
                    .axLeaf("Button.Cancel")
                Button(addTitle) { add(text) }
                    .sheetPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canAdd(text))
                    .axLeaf("Button.Add\(leaf)")
            }
        }
        .sheetDescription(Text(instructions))
        .sheetSize(width: 420, minHeight: 0)
        .footerHasCancel()
        .axBranch("PasteList")
    }
}
