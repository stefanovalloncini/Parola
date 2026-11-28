import SwiftUI

/// A person's initials in a circle of their colour. The name beside it is the label, so the mark is hidden from VoiceOver.
struct PersonAvatar: View {
    enum Form {
        /// The tint at 18 % with initials in the tint: sidebar rows, popovers, Settings.
        case list
        /// The light variant of the tint with white initials: a person's page.
        case header
    }

    let name: String
    let tint: ThemeColor
    var side: CGFloat = 20
    var form: Form = .list

    init(name: String, tint: ThemeColor, side: CGFloat = 20, form: Form = .list) {
        self.name = name
        self.tint = tint
        self.side = side
        self.form = form
    }

    init(name: String, colorIndex: Int?, side: CGFloat = 20, form: Form = .list) {
        self.init(name: name, tint: DS.speakerTint(for: name, colorIndex: colorIndex), side: side, form: form)
    }

    /// The first letters of the first and last word, or one letter for a one-word name.
    static func initials(for name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        guard let first = words.first else { return "" }
        guard words.count > 1, let last = words.last else { return first.prefix(1).uppercased() }
        return (first.prefix(1) + last.prefix(1)).uppercased()
    }

    var body: some View {
        Text(verbatim: Self.initials(for: name))
            .font(.system(size: side * 0.42, weight: .semibold))
            .foregroundStyle(form == .header ? Color.white : tint.color)
            .frame(width: side, height: side)
            .background(Circle().fill(form == .header ? Color(nsColor: tint.appearanceVariants.light.nsColor) : tint.color.opacity(0.18)))
            .accessibilityHidden(true)
    }
}
