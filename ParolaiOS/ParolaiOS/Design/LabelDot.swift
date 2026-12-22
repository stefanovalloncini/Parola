import SwiftUI
import UIKit
import ParolaCore

extension LibraryTint {
    var color: Color { DS.Color.dynamic(pair) }
}

/// A label's colour as a small disc; a label with no colour draws as a ring, so every label shows.
struct LabelDot: View {
    let tint: LibraryTint?
    var scale: CGFloat = 1
    @ScaledMetric(relativeTo: .footnote) private var side: CGFloat = 9

    var body: some View {
        Group {
            if let tint {
                Circle().fill(tint.color)
            } else {
                Circle().strokeBorder(Color.secondary, lineWidth: 1.5)
            }
        }
        .frame(width: side * scale, height: side * scale)
        .accessibilityHidden(true)
    }
}

/// An entry's first labels, each a dot and a name, and how many more there are.
struct LabelNames: View {
    static let limit = 2

    let names: [String]
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let names = LibraryLabel.distinct(names)
        FlowLayout(spacing: DS.Spacing.small) {
            ForEach(names.prefix(Self.limit), id: \.self) { name in
                HStack(spacing: DS.Spacing.tight) {
                    LabelDot(tint: model.labels.tint(of: name))
                    Text(verbatim: name)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                }
            }
            if names.count > Self.limit {
                Text(verbatim: "+\(names.count - Self.limit)")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Labels: \(names.joined(separator: ", "))"))
    }
}

/// A label or a colour in a menu, where only an image drawn in its own colour keeps it.
struct TintMenuLabel: View {
    let title: Text
    let tint: LibraryTint?

    var body: some View {
        Label { title } icon: {
            if let image { Image(uiImage: image) }
        }
    }

    private var image: UIImage? {
        UIImage(systemName: tint == nil ? "circle" : "circle.fill")?
            .withTintColor(tint.map { UIColor($0.color) } ?? .secondaryLabel, renderingMode: .alwaysOriginal)
    }
}
