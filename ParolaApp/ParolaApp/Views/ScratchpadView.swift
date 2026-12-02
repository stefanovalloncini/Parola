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

/// Record and Copy, Keep on Top, Save to History, Clear and Copy All, in the Scratchpad's title bar.
struct ScratchpadTitleControls: View {
    @Bindable var controller: ScratchpadController

    /// Another take holds the microphone, or this one is past listening and can no longer be stopped.
    private var recordUnavailable: Bool {
        guard let model = controller.model else { return true }
        return controller.isRecording ? model.dictationState != .listening : model.dictationController.hasTakeInFlight
    }

    var body: some View {
        HStack(spacing: DS.Spacing.small) {
            Button { controller.toggleRecording() } label: {
                Image(systemName: controller.isRecording ? "stop.fill" : "mic")
                    .font(.system(size: 12))
                    .foregroundStyle(controller.isRecording ? DS.Color.recordingFill : .primary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(GlyphButtonStyle())
            .disabled(recordUnavailable)
            .help(controller.isRecording ? "Stop dictation" : "Record and Copy")
            .accessibilityLabel(controller.isRecording ? "Stop dictation" : "Record and Copy")
            .axLeaf("Scratchpad.Button.Record")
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
            Button { controller.saveToHistory() } label: {
                Image(systemName: controller.justSaved ? "checkmark" : "tray.and.arrow.down")
                    .font(.system(size: 12))
                    .foregroundStyle(controller.justSaved ? DS.Color.accentInk : .primary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(GlyphButtonStyle())
            .disabled(controller.model?.canSaveScratchpadToHistory != true)
            .help("Save to History")
            .accessibilityLabel("Save to History")
            .axLeaf("Scratchpad.Button.SaveToHistory")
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
