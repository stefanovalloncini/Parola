import SwiftUI

/// The HUD as a style draws it while listening, hung on a mock of the place it appears.
struct DictationHUDPreview: View {
    let style: DictationIndicatorStyle
    let modeName: String?

    private static let levels: [Float] = [0.2, 0.5, 0.8, 0.4, 0.3]

    var body: some View {
        backdrop
            .frame(maxWidth: .infinity)
            .frame(height: 92)
            .accessibilityHidden(true)
    }

    private func face(width: CGFloat, height: CGFloat) -> some View {
        DictationHUDFace(
            style: style,
            phase: .listening,
            modeName: modeName,
            samples: Self.levels,
            clock: .fixed("0:03")
        )
        .frame(width: width, height: height)
    }

    private var field: some View {
        RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
            .strokeBorder(DS.Palette.divider, lineWidth: 1)
            .frame(width: 200, height: 24)
            .overlay(alignment: .leading) {
                Text("Type here…")
                    .font(DS.Font.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, DS.Spacing.small)
            }
    }

    @ViewBuilder
    private var backdrop: some View {
        switch style {
        case .nearField:
            VStack(alignment: .leading, spacing: DS.Spacing.snug) {
                field
                face(width: 192, height: DS.Floating.capsuleHeight)
            }
        case .hidden:
            field
        case .overlay:
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                face(width: 328, height: DS.Floating.overlayHeight)
                Rectangle().fill(DS.Palette.divider).frame(height: 1).padding(.top, DS.Spacing.regular)
            }
        case .notch:
            VStack(spacing: DS.Spacing.snug) {
                UnevenRoundedRectangle(bottomLeadingRadius: DS.Radius.regular, bottomTrailingRadius: DS.Radius.regular, style: .continuous)
                    .fill(.black)
                    .frame(width: 120, height: 14)
                face(width: 192, height: DS.Floating.capsuleHeight)
            }
        case .minimal:
            face(width: 36, height: 36)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, DS.Spacing.large)
        }
    }
}
