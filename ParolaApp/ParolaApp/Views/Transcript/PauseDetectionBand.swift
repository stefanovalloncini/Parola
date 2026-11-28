import SwiftUI

struct LongPauseDivider: View {
    let seconds: Double
    /// Unread: the divider paints with DS colours, so a theme change reaches it as a changed input.
    let themeRevision: Int

    @Environment(\.displayScale) private var displayScale

    static func label(seconds: Double) -> String {
        let duration = Duration.seconds(seconds.rounded())
        let text = duration.formatted(.units(allowed: [.minutes, .seconds], width: .narrow))
        return String(localized: "\(text) of silence")
    }

    var body: some View {
        HStack(spacing: DS.Spacing.small) {
            line
            Text(Self.label(seconds: seconds))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(DS.Color.secondaryText)
                .lineLimit(1)
            line
        }
        .padding(.vertical, DS.Spacing.small)
        .accessibilityElement(children: .combine)
    }

    private var line: some View {
        DS.Palette.divider
            .frame(height: 1 / displayScale)
    }
}
