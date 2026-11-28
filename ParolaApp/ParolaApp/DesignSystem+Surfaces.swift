import SwiftUI

extension DS.Palette {
    /// The colour of every page in the detail column.
    static let page = ThemePalette.sharedNeutrals.page.color
    /// The header band, the media band and the transcript bands: one step above the page in dark.
    static let band = ThemePalette.sharedNeutrals.band.color
    @MainActor static var raisedCard: SwiftUI.Color { DS.resolved.raisedCard }
}

extension DS {
    enum Elevation {
        struct Shadow {
            let color: SwiftUI.Color
            let radius: CGFloat
            let y: CGFloat
        }

        private static func light(_ opacity: Double) -> SwiftUI.Color {
            ThemeColor.dynamic(light: RGBA(0, 0, 0, opacity), dark: RGBA(0, 0, 0, 0)).color
        }

        static let card = Shadow(color: light(0.04), radius: 3, y: 1)
        static let cardHover = Shadow(color: light(0.12), radius: 8, y: 3)
        static let raised = Shadow(color: light(0.05), radius: 12, y: 4)
    }
}

extension View {
    func cardBackground(
        radius: CGFloat = DS.Radius.regular,
        bordered: Bool = true
    ) -> some View {
        background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(DS.Palette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(DS.Palette.divider, lineWidth: bordered ? 1 : 0)
        )
    }

    /// A container, not something you open: the elevated fill with no border, which Increase Contrast adds back.
    func wellBackground(radius: CGFloat = DS.Radius.regular) -> some View {
        modifier(WellBackground(radius: radius))
    }

    /// A card on a tinted stage, where a well would disappear: lifted by a light-mode shadow and a hairline.
    func raisedCard(radius: CGFloat = DS.Radius.regular) -> some View {
        modifier(RaisedCard(radius: radius))
    }
}

private struct WellBackground: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(DS.Palette.surfaceElevated))
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(DS.Palette.divider, lineWidth: 1)
                }
            }
    }
}

private struct RaisedCard: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let shadow = DS.Elevation.raised
        content
            .background(shape.fill(DS.Palette.raisedCard).shadow(color: contrast == .increased ? .clear : shadow.color, radius: shadow.radius, y: shadow.y))
            .overlay(shape.strokeBorder(DS.Palette.divider, lineWidth: 1))
    }
}
