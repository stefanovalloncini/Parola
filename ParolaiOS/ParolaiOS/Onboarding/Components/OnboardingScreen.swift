import SwiftUI

struct OnboardingScreen<Hero: View, Footer: View>: View {
    let headline: LocalizedStringKey
    let bodyLines: [LocalizedStringKey]
    let primaryTitle: LocalizedStringKey
    let primaryAction: () -> Void
    let secondaryTitle: LocalizedStringKey?
    let secondaryAction: (() -> Void)?
    let compactHero: Bool
    @ViewBuilder let hero: () -> Hero
    @ViewBuilder let footer: () -> Footer
    @State private var overflows = false

    init(
        headline: LocalizedStringKey,
        body: [LocalizedStringKey],
        primaryTitle: LocalizedStringKey,
        primaryAction: @escaping () -> Void,
        secondaryTitle: LocalizedStringKey? = nil,
        secondaryAction: (() -> Void)? = nil,
        compactHero: Bool = false,
        @ViewBuilder hero: @escaping () -> Hero,
        @ViewBuilder footer: @escaping () -> Footer = { EmptyView() }
    ) {
        self.headline = headline
        self.bodyLines = body
        self.primaryTitle = primaryTitle
        self.primaryAction = primaryAction
        self.secondaryTitle = secondaryTitle
        self.secondaryAction = secondaryAction
        self.compactHero = compactHero
        self.hero = hero
        self.footer = footer
    }

    var body: some View {
        GeometryReader { page in
            VStack(spacing: 0) {
                GeometryReader { viewport in
                    ScrollView(.vertical) {
                        content(pageHeight: page.size.height)
                            .frame(minHeight: viewport.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .onScrollGeometryChange(for: Bool.self) { geometry in
                        geometry.contentSize.height > geometry.containerSize.height
                    } action: { _, taller in
                        overflows = taller
                    }
                    .mask {
                        VStack(spacing: 0) {
                            Rectangle()
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: overflows ? 24 : 0)
                        }
                        .padding(.top, overflows ? OnboardingTopBar.clearance : 0)
                    }
                }

                ctaStack
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func content(pageHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: compactHero ? 44 : 60)

            hero()
                .frame(maxWidth: 480)
                .frame(height: heroHeight(for: pageHeight))
                .padding(.horizontal, 24)

            Spacer(minLength: 24)

            VStack(alignment: .leading, spacing: 16) {
                Text(headline)
                    .font(.system(.largeTitle, design: .default, weight: .bold))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 12) {
                    ForEach(bodyLines.indices, id: \.self) { i in
                        Text(bodyLines[i])
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                footer()
                    .padding(.top, 4)
            }
            .frame(maxWidth: 540, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 28)

            Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity)
    }

    private var ctaStack: some View {
        VStack(spacing: 12) {
            Button(action: primaryAction) {
                Text(primaryTitle)
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .frame(maxWidth: 540)

            if let secondaryTitle, let secondaryAction {
                Button(action: secondaryAction) {
                    Text(secondaryTitle)
                        .font(.body.weight(.medium))
                        .foregroundStyle(DS.Color.accentInk)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func heroHeight(for total: CGFloat) -> CGFloat {
        if compactHero { return min(max(total * 0.2, 120), 220) }
        let target = total * 0.32
        return min(max(target, 200), 320)
    }
}
