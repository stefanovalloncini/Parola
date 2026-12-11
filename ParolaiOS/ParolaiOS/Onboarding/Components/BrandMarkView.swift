import SwiftUI

/// The app icon's mark without its tile: nine bars in the accent and the gold nib, rising once from the centre when it appears.
struct BrandMarkView: View {
    let side: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var risen = false

    private static let nibGold = BrandPalette.Shade(0.91, 0.72, 0.38)

    var body: some View {
        let layout = BrandMark.Layout(side: side, mark: .pennino)
        HStack(spacing: layout.spacing) {
            ForEach(BrandMark.barFractions.indices, id: \.self) { index in
                if index == BrandMark.centerIndex {
                    nib(layout.nibFrame)
                } else {
                    Capsule(style: .continuous)
                        .fill(DS.Color.brand)
                        .frame(
                            width: layout.barWidth,
                            height: layout.barHeight(BrandMark.barFractions[index]) * (risen || reduceMotion ? 1 : 0.08)
                        )
                        .animation(rise(index: index), value: risen)
                }
            }
        }
        .frame(width: layout.width, height: layout.height)
        .onAppear { risen = true }
        .accessibilityHidden(true)
    }

    private func nib(_ frame: CGRect) -> some View {
        NibShape()
            .fill(LinearGradient(
                stops: [
                    .init(color: Self.color(Self.nibGold, towards: 1, by: 0.28), location: 0),
                    .init(color: Self.color(Self.nibGold), location: 0.35),
                    .init(color: Self.color(Self.nibGold), location: 0.6),
                    .init(color: Self.color(Self.nibGold, towards: 0, by: 0.16), location: 1)
                ],
                startPoint: .leading,
                endPoint: .trailing
            ))
            .frame(width: frame.width, height: frame.height)
            .scaleEffect(y: risen || reduceMotion ? 1 : 0.08, anchor: .center)
            .animation(rise(index: BrandMark.centerIndex), value: risen)
            .offset(y: frame.midY)
    }

    private func rise(index: Int) -> Animation? {
        guard !reduceMotion else { return nil }
        return .spring(response: 0.55, dampingFraction: 0.72).delay(Double(abs(index - BrandMark.centerIndex)) * 0.06)
    }

    /// The icon lights and shades its nib by mixing toward white and black, which this repeats.
    private static func color(_ shade: BrandPalette.Shade, towards target: Double = 0, by amount: Double = 0) -> Color {
        func mix(_ value: Double) -> Double { value + (target - value) * amount }
        return Color(.sRGB, red: mix(shade.r), green: mix(shade.g), blue: mix(shade.b))
    }
}

private struct NibShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path(BrandMark.nibPath(in: rect))
    }
}
