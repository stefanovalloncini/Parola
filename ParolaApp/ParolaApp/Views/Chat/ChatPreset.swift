import SwiftUI
import ParolaCore

struct ChatPreset: Identifiable {
    let prompt: Prompt
    let title: String
    let slug: String
    var id: UUID { prompt.id }

    /// The four asks the empty conversation offers first: Action items, Highlight key points, Extract questions, Generate FAQ.
    static let suggestedIDs: [UUID] = [
        UUID(uuidString: "00000000-0000-0000-0000-000000000006")!,
        UUID(uuidString: "00000000-0000-0000-0000-00000000000D")!,
        UUID(uuidString: "00000000-0000-0000-0000-00000000000E")!,
        UUID(uuidString: "00000000-0000-0000-0000-000000000010")!,
    ]

    @MainActor static let builtIns = rows(for: [])

    @MainActor init(_ prompt: Prompt, bundle: Bundle = .main) {
        self.prompt = prompt
        title = prompt.displayName(bundle: bundle)
        slug = ChatPane.identifierSlug(prompt.name)
    }

    @MainActor static func rows(for userPrompts: [Prompt], bundle: Bundle = .main) -> [ChatPreset] {
        ChatPane.presets(userPrompts: userPrompts).map { ChatPreset($0, bundle: bundle) }
    }

    static func suggested(in rows: [ChatPreset]) -> [ChatPreset] {
        suggestedIDs.compactMap { id in rows.first { $0.id == id } }
    }

    static func others(in rows: [ChatPreset]) -> [ChatPreset] {
        rows.filter { !suggestedIDs.contains($0.id) }
    }
}

/// Built-ins, then your own prompts, then the way to edit them: the plus menu and More Prompts share it.
struct ChatPromptMenuItems: View {
    @Environment(AppModel.self) private var model
    let presets: [ChatPreset]
    let isDisabled: Bool
    let onSend: (Prompt) -> Void

    var body: some View {
        let builtIns = presets.filter(\.prompt.isBuiltIn)
        let yours = presets.filter { !$0.prompt.isBuiltIn }
        ForEach(builtIns) { item($0) }
        if !yours.isEmpty {
            Divider()
            ForEach(yours) { item($0) }
        }
        Divider()
        Button("Manage Prompts…") { model.openSettings(route: .prompts) }
            .axLeaf("Chat.Button.ManagePrompts")
    }

    private func item(_ preset: ChatPreset) -> some View {
        Button(preset.title) { onSend(preset.prompt) }
            .disabled(isDisabled)
            .accessibilityIdentifier("chat.preset.\(preset.slug)")
            .axLeaf("Chat.Button.Preset.\(preset.slug)")
    }
}
