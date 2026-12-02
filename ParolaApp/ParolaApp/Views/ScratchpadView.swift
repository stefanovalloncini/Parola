import SwiftUI

struct ScratchpadView: View {
    @Bindable var controller: ScratchpadController
    @FocusState private var editorFocused: Bool

    var body: some View {
        TextEditor(text: $controller.text)
            .font(DS.Font.transcriptCompact)
            .lineSpacing(DS.Spacing.transcriptLeadingCompact)
            .foregroundStyle(.primary)
            .writingToolsBehavior(.complete)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, DS.Spacing.medium - 5)
            .padding(.top, DS.Spacing.regular)
            .background(DS.Palette.surface.ignoresSafeArea())
            .overlay(alignment: .topLeading) {
                if controller.text.isEmpty {
                    Text("Type or dictate here")
                        .font(DS.Font.transcriptCompact)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, DS.Spacing.medium)
                        .padding(.top, DS.Spacing.regular)
                        .allowsHitTesting(false)
                }
            }
            .opacity(controller.isFading ? 0 : 1)
            .animation(.easeOut(duration: 0.15), value: controller.isFading)
            .focused($editorFocused)
            .onAppear { editorFocused = true }
            .frame(minWidth: 300, minHeight: 200)
            .axBranch("Scratchpad")
    }
}

/// Keep on Top, Clear and Copy All, in the Scratchpad's title bar.
struct ScratchpadTitleControls: View {
    @Bindable var controller: ScratchpadController

    var body: some View {
        HStack(spacing: DS.Spacing.small) {
            Button { controller.toggleKeepOnTop() } label: {
                Image(systemName: controller.keepsOnTop ? "pin.fill" : "pin")
                    .font(.system(size: 12))
                    .foregroundStyle(controller.keepsOnTop ? DS.Color.accentInk : .primary)
            }
            .buttonStyle(GlyphButtonStyle())
            .help("Keep on Top")
            .accessibilityLabel("Keep on Top")
            .accessibilityValue(controller.keepsOnTop ? "On" : "Off")
            .axLeaf("Scratchpad.Button.KeepOnTop")
            textControls
        }
        .padding(.trailing, DS.Spacing.regular)
    }

    private var textControls: some View {
        HStack(spacing: DS.Spacing.small) {
            Button { controller.clear() } label: {
                Image(systemName: "trash").font(.system(size: 12))
            }
            .buttonStyle(GlyphButtonStyle())
            .help("Clear")
            .accessibilityLabel("Clear")
            .axLeaf("Scratchpad.Button.Clear")
            Button { controller.copyToPasteboard() } label: {
                Image(systemName: controller.justCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12))
                    .foregroundStyle(controller.justCopied ? DS.Color.accentInk : .primary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(GlyphButtonStyle())
            .help("Copy All")
            .accessibilityLabel("Copy All")
            .axLeaf("Scratchpad.Button.Copy")
        }
        .disabled(controller.text.isEmpty)
        .opacity(controller.text.isEmpty ? DS.Opacity.disabled : 1)
    }
}
