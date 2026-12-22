import AppKit
import SwiftUI
import ParolaCore

/// A search field whose finished `key:value` words sit in front of the caret as chips. The palette uses it; the toolbar field can too.
struct SearchTokenField: View {
    @Binding var chips: [LibrarySearchQuery.Token]
    @Binding var text: String
    var prompt: String
    var fontSize: CGFloat = 17
    var onKey: (PaletteKey) -> Bool = { _ in false }

    var body: some View {
        HStack(spacing: DS.Spacing.small) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: fontSize, weight: .regular))
                .foregroundStyle(DS.Color.secondaryText)
                .accessibilityHidden(true)
            ForEach(chips, id: \.self) { token in
                TokenChip(token: token) { chips.removeAll { $0 == token } }
            }
            SearchTokenTextField(text: $text, prompt: prompt, fontSize: fontSize, onKey: onKey)
        }
    }
}

struct TokenChip: View {
    let token: LibrarySearchQuery.Token
    let remove: () -> Void

    var body: some View {
        HStack(spacing: DS.Spacing.tight) {
            Text(verbatim: token.kind.rawValue).fontWeight(.semibold).opacity(0.75)
            Text(verbatim: token.value)
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).opacity(0.6)
            }
            .buttonStyle(QuietButtonStyle(reach: CGSize(width: 3, height: 3)))
            .accessibilityLabel(Text("Remove \(token.text)"))
        }
        .font(.system(size: 13))
        .foregroundStyle(DS.Color.accentInk)
        .padding(.horizontal, DS.Spacing.small)
        .frame(height: 24)
        .background(Capsule().fill(DS.Color.accentWash))
        .overlay(Capsule().strokeBorder(DS.Color.accent.opacity(0.4), lineWidth: 1))
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: token.text))
    }
}

/// An `NSTextField` rather than a `TextField`: the arrow keys, Tab, Return with a modifier and Delete on an empty field all arrive as editing commands here.
struct SearchTokenTextField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    var fontSize: CGFloat
    let onKey: (PaletteKey) -> Bool

    func makeNSView(context: Context) -> KeyField {
        let field = KeyField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: fontSize)
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.lineBreakMode = .byClipping
        field.placeholderString = prompt
        field.delegate = context.coordinator
        field.keyHandler = { [coordinator = context.coordinator] key in coordinator.parent.onKey(key) }
        return field
    }

    func updateNSView(_ field: KeyField, context: Context) {
        context.coordinator.parent = self
        field.placeholderString = prompt
        guard field.stringValue != text else { return }
        if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
        field.stringValue = text
        (field.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: KeyField, context: Context) -> CGSize? {
        CGSize(width: max(proposal.width ?? 160, 120), height: nsView.intrinsicContentSize.height)
    }

    static func dismantleNSView(_ field: KeyField, coordinator: Coordinator) {
        field.restoreFocus()
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchTokenTextField

        init(_ parent: SearchTokenTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): return parent.onKey(.up)
            case #selector(NSResponder.moveDown(_:)): return parent.onKey(.down)
            case #selector(NSResponder.insertTab(_:)): return parent.onKey(.tab)
            case #selector(NSResponder.insertBacktab(_:)): return parent.onKey(.backtab)
            case #selector(NSResponder.cancelOperation(_:)): return parent.onKey(.escape)
            case #selector(NSResponder.deleteBackward(_:)):
                return textView.string.isEmpty ? parent.onKey(.deleteBackward) : false
            case #selector(NSResponder.insertNewline(_:)):
                let command = NSApp.currentEvent?.modifierFlags.contains(.command) == true
                return parent.onKey(.open(command ? .newWindow : .here))
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): return parent.onKey(.open(.reveal))
            default: return false
            }
        }
    }

    final class KeyField: NSTextField {
        var keyHandler: ((PaletteKey) -> Bool)?
        private weak var previousResponder: NSResponder?
        private weak var hostWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            hostWindow = window
            previousResponder = window.firstResponder
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                window.makeFirstResponder(self)
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { restoreFocus() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let isReturn = event.keyCode == 36 || event.keyCode == 76
            if isReturn, flags == .command, window?.firstResponder === currentEditor() {
                return keyHandler?(.open(.newWindow)) ?? false
            }
            if isReturn, flags == .option, window?.firstResponder === currentEditor() {
                return keyHandler?(.open(.reveal)) ?? false
            }
            return super.performKeyEquivalent(with: event)
        }

        func restoreFocus() {
            guard let window = hostWindow, let view = previousResponder as? NSView, view.window === window else { return }
            window.makeFirstResponder(view)
            previousResponder = nil
        }
    }
}
