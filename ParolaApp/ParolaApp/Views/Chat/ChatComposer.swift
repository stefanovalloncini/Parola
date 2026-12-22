import SwiftUI
import ParolaCore

/// The question field at the column's foot: what the page puts before the words, then the send button inside the field.
struct ChatComposer<Leading: View>: View {
    @Binding var input: String
    let isReplying: Bool
    let isSendDisabled: Bool
    let focused: FocusState<Bool>.Binding
    let onSend: () -> Void
    let onStop: () -> Void
    /// Nil on a page whose questions take no files.
    var onDrop: (([URL]) -> Bool)?
    @ViewBuilder let leading: Leading

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.transcriptTextStep) private var textStep

    var body: some View {
        HStack(alignment: .bottom, spacing: DS.Spacing.small) {
            leading
            TextField("Ask a question", text: $input, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.plain)
                .focused(focused)
                .axLeaf("Composer.TextField.Input")
                .padding(.vertical, 6)
                .onSubmit(onSend)
            sendButton
        }
        .padding(.leading, DS.Spacing.small)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .frame(minHeight: 36)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.bubble, style: .continuous)
                .fill(DS.Color.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.bubble, style: .continuous)
                .strokeBorder(DS.Palette.divider, lineWidth: 1 / displayScale)
        )
        .shadow(color: colorScheme == .light ? .black.opacity(0.06) : .clear, radius: 8, y: 2)
        .modifier(ComposerDrop(onDrop: onDrop))
        .readingColumnFrame(textStep)
        .padding(.top, DS.Spacing.small)
        .padding(.bottom, DS.Spacing.medium)
    }

    @ViewBuilder
    private var sendButton: some View {
        if isReplying {
            Button(action: onStop) { sendGlyph("stop.fill", dimmed: false) }
                .buttonStyle(.plain)
                .help("Stop the reply")
                .accessibilityLabel("Stop the reply")
                .axLeaf("Composer.Button.Stop")
        } else {
            Button(action: onSend) { sendGlyph("arrow.up", dimmed: isSendDisabled) }
                .buttonStyle(.plain)
                .disabled(isSendDisabled)
                .modifier(ChatSendShortcut(composerFocused: focused.wrappedValue))
                .help("Send (⌘↩)")
                .accessibilityLabel("Send")
                .axLeaf("Composer.Button.Send")
        }
    }

    private func sendGlyph(_ symbol: String, dimmed: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(DS.Color.onAccent)
            .frame(width: 28, height: 28)
            .background(
                Circle().fill(dimmed ? DS.Color.secondaryText.opacity(0.4) : DS.Color.accentFill)
            )
    }
}

/// The prompts behind a plus.
struct ComposerPromptsMenu: View {
    let presets: [ChatPreset]
    let isDisabled: Bool
    let onSend: (Prompt) -> Void

    var body: some View {
        Menu {
            ChatPromptMenuItems(presets: presets, isDisabled: isDisabled, onSend: onSend)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(DS.Color.secondaryText)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(GlyphButtonStyle(side: 28, form: .circle))
        .fixedSize()
        .help("Prompts")
        .accessibilityLabel("Prompts")
        .axLeaf("Composer.Menu.Prompts")
    }
}

private struct ComposerDrop: ViewModifier {
    let onDrop: (([URL]) -> Bool)?
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        if let onDrop {
            content.dropDestination(for: URL.self) { urls, _ in
                onDrop(urls)
            } isTargeted: { targeted in
                model.dragOverComposer = targeted
            }
        } else {
            content
        }
    }
}

/// ⌘⏎ sends, unless a take is running and the keyboard is elsewhere: then the Recording menu's Stop has it.
private struct ChatSendShortcut: ViewModifier {
    let composerFocused: Bool
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        let stops = CommandReturn.stops(takeCanStop: TakeRemote.canEnd(model.recording), composerFocused: composerFocused)
        content.keyboardShortcut(stops ? nil : CommandReturn.shortcut)
    }
}
