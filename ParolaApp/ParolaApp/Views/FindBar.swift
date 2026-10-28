import AppKit
import SwiftUI
import ParolaCore

/// The replace row's two actions; a window that can't edit its transcript passes none and gets no replace row.
struct FindReplaceActions {
    let replaceCurrent: () -> Void
    let replaceAll: () -> Void
}

struct FindBar: View {
    @Bindable var find: TranscriptFinder
    let replace: FindReplaceActions?
    var hasTranslation = false
    @State private var showReplace = false
    @FocusState private var queryFocused: Bool
    @FocusState private var replaceFocused: Bool

    var body: some View {
        TranscriptBand(height: nil, hasTranslation: hasTranslation) {
            VStack(spacing: 0) {
                searchRow
                    .frame(height: DS.Layout.findBand)
                if showReplace, let replace {
                    replaceRow(replace)
                        .frame(height: DS.Layout.replaceRow)
                }
            }
        }
        .task(id: find.focusRequests) { await $queryFocused.request() }
        .onChange(of: find.replacementCount) { _, _ in refocusAfterReplacing() }
    }

    /// The field keeps the caret, in a fresh editing session: the old one's typing would take the first ⌘Z from the replacement.
    private func refocusAfterReplacing() {
        let inReplacement = replaceFocused
        if let window = NSApp.keyWindow, (window.firstResponder as? NSTextView)?.isFieldEditor == true,
           !window.makeFirstResponder(window.contentView) {
            window.makeFirstResponder(nil)
        }
        queryFocused = false
        replaceFocused = false
        Task {
            if inReplacement {
                await $replaceFocused.request(caretAtEnd: true)
            } else {
                await $queryFocused.request()
            }
        }
    }

    private var replaceMode: Binding<Bool> {
        Binding(
            get: { showReplace },
            set: { on in
                showReplace = on
                if on { replaceFocused = true } else { queryFocused = true }
            }
        )
    }

    private var searchRow: some View {
        HStack(spacing: DS.Spacing.small) {
            if replace != nil {
                Picker("Find or replace", selection: replaceMode) {
                    Text("Find").tag(false)
                    Text("Replace").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .axLeaf("FindBar.Picker.Mode")
            }

            BarPill {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(DS.Color.secondaryText)
                TextField("Find", text: $find.query)
                    .textFieldStyle(.plain)
                    .focused($queryFocused)
                    .onSubmit { find.next() }
                    .accessibilityIdentifier("find.query")
                    .axLeaf("FindBar.TextField.Query")
                if !find.query.isEmpty {
                    Text(matchSummary)
                        .font(DS.Font.secondaryDigits)
                        .foregroundStyle(DS.Color.secondaryText)
                        .padding(.trailing, DS.Spacing.hair)
                }
            }

            HStack(spacing: 2) {
                FindIconButton(
                    systemName: "chevron.up",
                    help: "Previous match (⇧⌘G)",
                    disabled: find.matches.isEmpty
                ) { find.previous() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                    .accessibilityIdentifier("find.prev")
                    .accessibilityLabel("Previous match")
                FindIconButton(
                    systemName: "chevron.down",
                    help: "Next match (⌘G)",
                    disabled: find.matches.isEmpty
                ) { find.next() }
                    .keyboardShortcut("g", modifiers: [.command])
                    .accessibilityIdentifier("find.next")
                    .accessibilityLabel("Next match")
            }

            FindToggleButton(
                systemName: "textformat",
                isOn: find.caseSensitive,
                help: "Case-sensitive"
            ) { find.caseSensitive.toggle() }
                .accessibilityLabel("Case sensitive")

            FindToggleButton(
                systemName: "text.word.spacing",
                isOn: find.wholeWords,
                help: "Whole words"
            ) { find.wholeWords.toggle() }
                .accessibilityLabel("Whole words")
                .accessibilityIdentifier("find.wholeWords")

            Button("Done") { find.close() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut(.escape, modifiers: [])
                .help("Close find")
                .accessibilityLabel("Close find")
                .accessibilityIdentifier("find.close")
                .axLeaf("FindBar.Button.Close")
        }
    }

    private func replaceRow(_ replace: FindReplaceActions) -> some View {
        HStack(spacing: DS.Spacing.small) {
            BarPill {
                Image(systemName: "arrow.2.squarepath")
                    .font(.system(size: 12))
                    .foregroundStyle(DS.Color.secondaryText)
                TextField("Replace", text: $find.replacement)
                    .textFieldStyle(.plain)
                    .focused($replaceFocused)
                    .accessibilityIdentifier("find.replacement")
                    .axLeaf("FindBar.TextField.Replace")
            }

            Button("Replace") { replace.replaceCurrent() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(find.matches.isEmpty)
                .accessibilityIdentifier("find.replace")
                .axLeaf("FindBar.Button.Replace")

            Button("Replace All") { replace.replaceAll() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(find.matches.isEmpty)
                .accessibilityIdentifier("find.replaceAll")
                .axLeaf("FindBar.Button.ReplaceAll")
        }
    }

    private var matchSummary: String {
        if find.matches.isEmpty { return String(localized: "No matches") }
        return String(localized: "\(find.currentMatchIndex + 1) of \(find.matches.count)")
    }
}

private struct FindIconButton: View {
    let systemName: String
    let help: LocalizedStringKey
    var disabled: Bool = false
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(DS.Font.bodyStrong)
                .foregroundStyle(disabled ? Color.secondary.opacity(0.4) : Color.primary.opacity(0.85))
                .frame(width: 24, height: 24)
                .rowChrome(selected: false, hovered: hovered && !disabled, selection: .native)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovered = $0 }
        .help(help)
    }
}

struct FindToggleButton: View {
    let systemName: String
    let isOn: Bool
    let help: LocalizedStringKey
    let action: () -> Void

    @State private var hovered = false

    /// Computed, not stored: a stored colour would freeze the palette the app launched with.
    static var selectionStyle: RowSelectionStyle { .prominent(fill: DS.Color.accentFill) }

    /// Set here, not through the chrome's foreground: an inner `foregroundStyle` wins over it.
    static func ink(isOn: Bool) -> Color {
        isOn ? DS.Color.onAccent : Color.primary.opacity(0.85)
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(DS.Font.bodyStrong)
                .foregroundStyle(Self.ink(isOn: isOn))
                .frame(width: 24, height: 24)
                .background(Circle().fill(isOn ? DS.Color.accentFill : (hovered ? DS.Palette.surfaceHover : .clear)))
                .contentShape(Circle())
                .rowStateAnimation(hovered)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }
}
