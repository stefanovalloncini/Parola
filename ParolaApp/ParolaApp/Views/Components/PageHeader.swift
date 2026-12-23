import SwiftUI

/// Ax ids for anything inside `leading`/`trailing` are the caller's own — this view adds no branch of its own.
struct PageHeader<Icon: View, Leading: View, Trailing: View>: View {
    let title: Text
    let subtitle: String?
    let subtitleHelp: String?
    let subtitleAxID: String?
    let iconView: Icon
    let leading: Leading
    let trailing: Trailing

    fileprivate init(
        title: Text,
        subtitle: String?,
        subtitleHelp: String?,
        subtitleAxID: String?,
        iconView: Icon,
        leading: Leading,
        trailing: Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.subtitleHelp = subtitleHelp
        self.subtitleAxID = subtitleAxID
        self.iconView = iconView
        self.leading = leading
        self.trailing = trailing
    }

    /// A mark before the title, 12 pt off it: a person's avatar, a folder's glyph.
    func icon<NewIcon: View>(@ViewBuilder _ icon: () -> NewIcon) -> PageHeader<NewIcon, Leading, Trailing> {
        PageHeader<NewIcon, Leading, Trailing>(
            title: title, subtitle: subtitle, subtitleHelp: subtitleHelp, subtitleAxID: subtitleAxID,
            iconView: icon(), leading: leading, trailing: trailing
        )
    }

    var body: some View {
        HStack(spacing: DS.Spacing.regular) {
            iconView
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                titleLine
                if let subtitle {
                    subtitleLine(subtitle)
                }
            }
        }
        .padding(.horizontal, DS.Spacing.large)
        .padding(.vertical, DS.Spacing.regular)
    }

    /// Without a subtitle the controls ride the title's line, as the only line there is.
    private var titleLine: some View {
        HStack(spacing: DS.Spacing.regular) {
            // A locale that runs long truncates the title rather than growing the header to two lines.
            title
                .font(DS.Font.display)
                .tracking(DS.Tracking.display)
                .foregroundStyle(DS.Color.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityAddTraits(.isHeader)
            leading
            if subtitle == nil {
                Spacer(minLength: 0)
                HStack(spacing: DS.Spacing.small) { trailing }
            }
        }
    }

    /// The controls sit at this line's trailing edge; when a narrow page leaves them no room they take rows of their own.
    /// The height controls give the subtitle line, kept when there are none so the subtitle never sits higher.
    private static var controlLineHeight: CGFloat { 22 }

    private func subtitleLine(_ subtitle: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .lastTextBaseline, spacing: DS.Spacing.regular) {
                subtitleText(subtitle)
                Spacer(minLength: DS.Spacing.regular)
                HStack(spacing: DS.Spacing.small) { trailing }
            }
            .frame(minHeight: Self.controlLineHeight)
            VStack(alignment: .leading, spacing: DS.Spacing.small) {
                subtitleText(subtitle)
                LeadingFlow(spacing: DS.Spacing.small) { trailing }
            }
        }
    }

    @ViewBuilder
    private func subtitleText(_ subtitle: String) -> some View {
        let text = Text(subtitle)
            .font(DS.Font.secondaryDigits)
            .foregroundStyle(DS.Color.secondaryText)
            .lineLimit(1)
            .modifier(OptionalHelp(help: subtitleHelp))
        if let subtitleAxID {
            text.axLeaf(subtitleAxID)
        } else {
            text
        }
    }
}

extension PageHeader where Icon == EmptyView {
    init(
        title: LocalizedStringKey,
        subtitle: String? = nil,
        subtitleHelp: String? = nil,
        subtitleAxID: String? = nil,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(
            title: Text(title), subtitle: subtitle, subtitleHelp: subtitleHelp, subtitleAxID: subtitleAxID,
            iconView: EmptyView(), leading: leading(), trailing: trailing()
        )
    }

    /// For a runtime title (a document name, say) that must render verbatim, not be looked up as a catalog key.
    @_disfavoredOverload
    init(
        title: String,
        subtitle: String? = nil,
        subtitleHelp: String? = nil,
        subtitleAxID: String? = nil,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(
            title: Text(verbatim: title), subtitle: subtitle, subtitleHelp: subtitleHelp, subtitleAxID: subtitleAxID,
            iconView: EmptyView(), leading: leading(), trailing: trailing()
        )
    }
}

extension PageHeader where Icon == EmptyView, Leading == EmptyView {
    init(
        title: LocalizedStringKey,
        subtitle: String? = nil,
        subtitleHelp: String? = nil,
        subtitleAxID: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            subtitleHelp: subtitleHelp,
            subtitleAxID: subtitleAxID,
            leading: { EmptyView() },
            trailing: trailing
        )
    }

    @_disfavoredOverload
    init(
        title: String,
        subtitle: String? = nil,
        subtitleHelp: String? = nil,
        subtitleAxID: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            subtitleHelp: subtitleHelp,
            subtitleAxID: subtitleAxID,
            leading: { EmptyView() },
            trailing: trailing
        )
    }
}
