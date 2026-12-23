import SwiftUI
import ParolaCore
import ParolaDictation
import UniformTypeIdentifiers

struct SnippetSettings: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var showingImporter = false

    private var showsControls: Bool { model.snippets.count >= RuleList.controlsThreshold }

    private var visibleIDs: Set<Snippet.ID> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return Set(
            model.snippets
                .filter {
                    trimmed.isEmpty
                        || $0.trigger.localizedCaseInsensitiveContains(trimmed)
                        || $0.replacement.localizedCaseInsensitiveContains(trimmed)
                }
                .map(\.id)
        )
    }

    var body: some View {
        @Bindable var model = model
        let visible = visibleIDs
        return List {
            Section {
                if visible.isEmpty && !model.snippets.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach($model.snippets) { $snippet in
                        let id = snippet.id
                        if visible.contains(id) {
                            NavigationLink {
                                SnippetEditor(snippet: RuleList.binding(to: snippet, in: $model.snippets)) {
                                    model.snippets.removeAll { $0.id == id }
                                }
                            } label: {
                                SnippetSummary(snippet: $snippet)
                            }
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { model.snippets[$0].id }
                        model.snippets.removeAll { ids.contains($0.id) }
                    }
                }
                Button {
                    model.snippets.append(Snippet(trigger: "", replacement: ""))
                } label: {
                    Label("Add Snippet", systemImage: "plus.circle.fill")
                        .foregroundStyle(DS.Color.accentInk)
                }
                Button {
                    showingImporter = true
                } label: {
                    Label("Import from File", systemImage: "square.and.arrow.down")
                        .foregroundStyle(DS.Color.accentInk)
                }
            } header: {
                Text("Trigger phrases")
            } footer: {
                Text("Say the trigger while dictating and Parola types the text instead.")
            }
        }
        .tint(DS.Color.accentFill)
        .searchable(when: showsControls, text: $query, prompt: "Search snippets")
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url): importFile(url)
            case .failure(let error): model.lastError = FailureText.message(for: error)
            }
        }
    }

    private func importFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try model.importSnippets(from: Data(contentsOf: url))
        } catch {
            model.lastError = String(localized: "Import failed: \(FailureText.message(for: error))")
        }
    }
}

private extension Snippet {
    var canEnable: Bool { !trigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

private struct SnippetSummary: View {
    @Binding var snippet: Snippet

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { snippet.enabled && snippet.canEnable },
            set: { if snippet.canEnable { snippet.enabled = $0 } }
        )
    }

    var body: some View {
        HStack(spacing: DS.Spacing.regular) {
            Text(snippet.canEnable ? "\(snippet.trigger) → \(snippet.replacement)" : String(localized: "New snippet"))
                .font(.body)
                .foregroundStyle(enabledBinding.wrappedValue ? Color.primary : Color.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Toggle("Use this snippet", isOn: enabledBinding)
                .labelsHidden()
                .disabled(!snippet.canEnable)
        }
    }
}

private struct SnippetEditor: View {
    @Binding var snippet: Snippet
    let onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: TextSelection?

    var body: some View {
        Form {
            Section {
                TextField("trigger", text: $snippet.trigger)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                TextField("text", text: $snippet.replacement, selection: $selection, axis: .vertical)
                    .lineLimit(1...8)
                insertMenu
            } footer: {
                Text("The text can hold {{DATE}}, {{TIME}} and {{ISODATE}}.")
            }
            Section {
                Button("Delete Snippet", role: .destructive) {
                    onDelete()
                    dismiss()
                }
            }
        }
        .tint(DS.Color.accentFill)
        .navigationTitle("Snippet")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var insertMenu: some View {
        Menu {
            ForEach(SnippetVariable.allCases.filter(\.isFilledOnIPhone), id: \.self) { variable in
                Button(variable.title) { insert(variable.token) }
            }
        } label: {
            Label("Insert", systemImage: "text.insert")
                .foregroundStyle(DS.Color.accentInk)
        }
        .accessibilityHint(Text("Insert text that is filled in as you dictate, such as the date"))
    }

    /// At the cursor, or at the end when the text was never edited.
    private func insert(_ token: String) {
        var text = snippet.replacement
        guard case .selection(let range)? = selection?.indices, range.upperBound <= text.endIndex else {
            snippet.replacement += token
            return
        }
        let start = text.distance(from: text.startIndex, to: range.lowerBound)
        text.replaceSubrange(range, with: token)
        snippet.replacement = text
        selection = TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: start + token.count))
    }
}
