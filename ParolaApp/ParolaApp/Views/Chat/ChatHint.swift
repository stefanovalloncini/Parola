import SwiftUI
import ParolaCore

struct ChatEmptyState: View {
    let presets: [ChatPreset]
    let isDisabled: Bool
    let onSend: (Prompt) -> Void

    var body: some View {
        OpticalCentre {
            VStack(spacing: DS.Spacing.regular) {
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(DS.Color.secondaryText)
                    .accessibilityHidden(true)
                Text("Ask about this transcript")
                    .font(DS.Font.heading)
                    .foregroundStyle(DS.Color.primaryText)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DS.Spacing.small) { chips }
                    VStack(spacing: DS.Spacing.small) {
                        HStack(spacing: DS.Spacing.small) { ForEach(Array(suggestions.prefix(2))) { suggestion($0) } }
                        HStack(spacing: DS.Spacing.small) {
                            ForEach(Array(suggestions.dropFirst(2))) { suggestion($0) }
                            morePrompts
                        }
                    }
                }
                .padding(.top, DS.Spacing.small)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var suggestions: [ChatPreset] { ChatPreset.suggested(in: presets) }

    @ViewBuilder
    private var chips: some View {
        ForEach(suggestions) { suggestion($0) }
        morePrompts
    }

    private func suggestion(_ preset: ChatPreset) -> some View {
        Chip(
            verbatimTitle: preset.title,
            isSelected: false,
            size: .prominent,
            style: .subtle,
            identifier: "chat.suggestion.\(preset.slug)",
            action: { if !isDisabled { onSend(preset.prompt) } }
        )
        .disabled(isDisabled)
        .axLeaf("Chat.Button.Suggestion.\(preset.slug)")
    }

    private var morePrompts: some View {
        Menu {
            ChatPromptMenuItems(presets: ChatPreset.others(in: presets), isDisabled: isDisabled, onSend: onSend)
        } label: {
            HStack(spacing: DS.Spacing.tight) {
                Text("More Prompts")
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .accessibilityHidden(true)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(ChipButtonStyle(isSelected: false, size: .prominent, style: .subtle))
        .fixedSize()
        .axLeaf("Chat.Menu.MorePrompts")
    }
}

struct ChatUnavailable: View {
    let message: String

    var body: some View {
        ContentUnavailableView {
            Label("Chat Unavailable", systemImage: "bubble.left.and.exclamationmark.bubble.right")
        } description: {
            Text(message)
        } actions: {
            OpenAISettingsButton(leaf: "Chat.Button.OpenAISettings")
                .buttonStyle(DSPillButtonStyle(kind: .secondary))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A turn that got no answer, shown under the conversation instead of in place of it.
struct ChatTurnFailure: View {
    let failure: AIFailure

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            Label {
                Text(verbatim: failure.message)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DS.Color.warningText)
            }
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.secondaryText)
            .accessibilityElement(children: .combine)
            .axLeaf("Chat.Label.TurnFailure")
            if failure.opensSettings {
                OpenAISettingsButton(leaf: "Chat.Button.OpenAISettings")
                    .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
            }
        }
        .padding(.vertical, DS.Spacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ChatEmpty: View {
    var body: some View {
        EmptyStateView(
            systemImage: "bubble.left.and.text.bubble.right",
            title: "No Transcript",
            message: "Open a transcript to start chatting."
        )
    }
}
