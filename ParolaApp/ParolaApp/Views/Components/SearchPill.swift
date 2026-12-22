import SwiftUI

struct SearchPill: View {
    @Binding var text: String
    var placeholder: LocalizedStringKey
    var prompt: String?
    var clearsOnEscape: Bool
    /// The ax segment under the screen's branch; the clear button hangs off it.
    var leaf: String
    /// A field the user reached by opening something takes the keyboard; one that is just there does not.
    var focusesOnAppear: Bool
    /// An input rather than a read of DS, so a parent redrawn for a theme change repaints the icons and the field keeps its focus.
    var iconColor: Color

    @FocusState private var focused: Bool

    init(
        text: Binding<String>,
        placeholder: LocalizedStringKey = "Search",
        prompt: String? = nil,
        clearsOnEscape: Bool = false,
        leaf: String = "TextField.Search",
        focusesOnAppear: Bool = false,
        iconColor: Color = DS.Color.secondaryText
    ) {
        self._text = text
        self.placeholder = placeholder
        self.prompt = prompt
        self.clearsOnEscape = clearsOnEscape
        self.leaf = leaf
        self.focusesOnAppear = focusesOnAppear
        self.iconColor = iconColor
    }

    /// Esc has to keep reaching the sheet or window unless a screen asked for it and has text.
    enum EscapeOutcome: Equatable {
        case clear
        case ignore
    }

    static func escapeOutcome(clearsOnEscape: Bool, isEmpty: Bool) -> EscapeOutcome {
        clearsOnEscape && !isEmpty ? .clear : .ignore
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(DS.Font.secondary)
                .foregroundStyle(iconColor)
            TextField(placeholder, text: $text, prompt: prompt.map(Text.init) ?? Text(placeholder))
                .labelsHidden()
                .accessibilityLabel(placeholder)
                .textFieldStyle(.plain)
                .font(DS.Font.secondary)
                .focused($focused)
                .axLeaf(leaf)
                .onKeyPress(.escape) {
                    guard Self.escapeOutcome(clearsOnEscape: clearsOnEscape, isEmpty: text.isEmpty) == .clear
                    else { return .ignored }
                    text = ""
                    return .handled
                }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(DS.Font.secondary)
                        .foregroundStyle(iconColor)
                        .contentShape(Rectangle())
                }
                .buttonStyle(QuietButtonStyle(reach: CGSize(width: 3, height: 3)))
                .help("Clear search")
                .accessibilityLabel("Clear search")
                .axLeaf("\(leaf).Clear")
            }
        }
        .padding(.horizontal, DS.Spacing.small)
        .padding(.vertical, DS.Spacing.snug)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                .fill(DS.Palette.subtleFill)
        )
        // A popover's field is not first responder on the frame it appears in, so the ask waits a runloop turn.
        .onAppear {
            guard focusesOnAppear else { return }
            DispatchQueue.main.async { focused = true }
        }
    }
}
