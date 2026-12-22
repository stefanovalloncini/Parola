import SwiftUI
import ParolaCore

/// New Label… and a label's Rename…: one field, beside the dot the label has or will get.
struct LabelNameSheet: View {
    let prompt: LabelPrompt

    @Environment(AppModel.self) private var model
    @State private var name: String
    /// The label the new name is taken by, while the merge waits for a yes.
    @State private var mergeTarget: String?
    @FocusState private var fieldFocused: Bool

    init(prompt: LabelPrompt) {
        self.prompt = prompt
        _name = State(initialValue: prompt.renamedLabel ?? "")
    }

    private var labels: LabelsController { model.labels }

    var body: some View {
        SheetFrame(title: prompt.renamedLabel == nil ? "New Label" : "Rename Label", onClose: close) {
            VStack(alignment: .leading, spacing: DS.Spacing.small) {
                HStack(spacing: DS.Spacing.small) {
                    LabelDot(tint: prompt.renamedLabel.map(labels.tint(of:)) ?? labels.tintOnceAdded(name), side: 14)
                    TextField("Label", text: $name)
                        .textFieldStyle(.plain)
                        .focused($fieldFocused)
                        .fieldChrome(focused: fieldFocused)
                        .onSubmit(confirm)
                        .axLeaf("TextField.LabelName")
                }
                if case .new(let ids) = prompt.purpose, ids.count > 1 {
                    Text("It goes on every selected entry.")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                }
            }
            .padding(DS.Spacing.regular)
        } footer: {
            HStack(spacing: DS.Spacing.small) {
                Spacer(minLength: DS.Spacing.small)
                Button("Cancel", action: close)
                    .sheetSecondaryAction()
                    .keyboardShortcut(.cancelAction)
                    .axLeaf("Button.Cancel")
                Button(prompt.renamedLabel == nil ? "Add" : "Rename", action: confirm)
                    .sheetPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .axLeaf("Button.ConfirmLabel")
            }
        }
        .sheetSize(width: 380, minHeight: 0)
        .footerHasCancel()
        .onAppear { fieldFocused = true }
        .alert(
            "Merge “\(prompt.renamedLabel ?? "")” into “\(mergeTarget ?? "")”?",
            isPresented: Binding(get: { mergeTarget != nil }, set: { if !$0 { mergeTarget = nil } }),
            presenting: mergeTarget
        ) { target in
            Button("Cancel", role: .cancel) {}
                .axLeaf("Alert.Button.CancelMergeLabels")
            Button("Merge") { rename(to: target) }
                .axLeaf("Alert.Button.MergeLabels")
        } message: { target in
            Text("There is already a label named “\(target)”. Every transcript labeled “\(prompt.renamedLabel ?? "")” gets it instead.")
        }
        .axBranch("LabelName")
    }

    private func confirm() {
        switch prompt.purpose {
        case .new(let ids):
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            labels.addLabel(name, to: ids)
            close()
        case .rename(let old):
            mergeTarget = labels.labelTaking(name, from: old)
            if mergeTarget == nil { rename(to: name) }
        }
    }

    private func rename(to newName: String) {
        if let old = prompt.renamedLabel { labels.rename(old, to: newName) }
        close()
    }

    private func close() {
        if labels.prompt?.id == prompt.id { labels.prompt = nil }
    }
}

private extension LabelPrompt {
    var renamedLabel: String? {
        if case .rename(let name) = purpose { return name }
        return nil
    }
}

/// The label sheet and the question Delete Label… asks.
private struct LabelDialogs: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var labels = model.labels
        return content
            .sheet(item: $labels.prompt) { LabelNameSheet(prompt: $0) }
            .alert(
                labels.pendingDelete?.title ?? "",
                isPresented: Binding(get: { labels.pendingDelete != nil }, set: { if !$0 { labels.pendingDelete = nil } }),
                presenting: labels.pendingDelete
            ) { _ in
                Button("Cancel", role: .cancel) { labels.pendingDelete = nil }
                    .axLeaf("Alert.Button.CancelLabelDelete")
                Button("Delete", role: .destructive) { labels.confirmDelete() }
                    .axLeaf("Alert.Button.DeleteLabel")
            } message: { pending in
                Text(verbatim: pending.message)
            }
    }
}

extension View {
    func labelDialogs() -> some View { modifier(LabelDialogs()) }
}
