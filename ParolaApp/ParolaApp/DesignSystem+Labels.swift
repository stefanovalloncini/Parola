import SwiftUI

/// A label's colour as a small disc; a label with no colour draws as a ring, so every label shows.
struct LabelDot: View {
    let tint: LibraryTint?
    var side: CGFloat = 9
    /// True where the dot sits on the accent fill of a chosen row.
    var onAccent = false

    var body: some View {
        ZStack {
            if let tint {
                Circle().fill(tint.color)
                if onAccent { Circle().strokeBorder(DS.Color.onAccent, lineWidth: 1) }
            } else {
                Circle().strokeBorder(onAccent ? DS.Color.onAccent : DS.Color.secondaryText, lineWidth: 1.5)
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// An entry's labels on a row or a card: at most three dots, each lying over the one before it, with the names in the tooltip.
struct LabelDots: View {
    static let limit = 3

    let names: [String]
    var onAccent = false

    // Optional: AppKit can build a List cell after SwiftUI tore the List down, and a required read traps "No Observable object of type AppModel found".
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        if !names.isEmpty {
            let spoken = names.joined(separator: ", ")
            HStack(spacing: -3) {
                ForEach(Array(names.prefix(Self.limit).enumerated()), id: \.offset) { index, name in
                    LabelDot(tint: model?.labels.tint(of: name), onAccent: onAccent)
                        .background {
                            // Cuts a gap out of the dot below, whatever the row behind them is filled with.
                            if index > 0 { Circle().padding(-1.5).blendMode(.destinationOut) }
                        }
                }
            }
            .compositingGroup()
            .fixedSize()
            .help(spoken)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: spoken))
        }
    }
}

/// A label or a colour as a menu item, its dot where other items have their symbol.
struct LabelMenuTitle: View {
    let title: Text
    let tint: LibraryTint?

    init(_ name: String, tint: LibraryTint?) {
        title = Text(verbatim: name)
        self.tint = tint
    }

    init(color tint: LibraryTint?) {
        title = Text(tint?.name ?? "No Color")
        self.tint = tint
    }

    var body: some View {
        Label { title } icon: { Image(nsImage: LabelDotImage.image(for: tint)) }
            .labelStyle(.titleAndIcon)
    }
}

/// Menus draw images, not views, and a template image would lose its colour.
@MainActor
private enum LabelDotImage {
    private static var drawn: [LibraryTint?: NSImage] = [:]

    static func image(for tint: LibraryTint?) -> NSImage {
        if let image = drawn[tint] { return image }
        let color = tint?.nsColor
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            if let color {
                color.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            } else {
                NSColor.secondaryLabelColor.setStroke()
                let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 1.75, dy: 1.75))
                ring.lineWidth = 1.5
                ring.stroke()
            }
            return true
        }
        drawn[tint] = image
        return image
    }
}
