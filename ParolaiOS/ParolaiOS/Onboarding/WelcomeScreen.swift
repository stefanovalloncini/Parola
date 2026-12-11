import SwiftUI

struct WelcomeScreen: View {
    var isActive: Bool = true
    let onContinue: () -> Void

    @State private var titleShown = false
    @AccessibilityFocusState private var titleFocused: Bool

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        OnboardingScreen(primaryTitle: "onboarding.welcome.cta", primaryAction: onContinue, placement: .centred) {
            Spacer(minLength: 24)
            BrandMarkView(side: isPad ? 300 : 210)
            VStack(spacing: 4) {
                Text(verbatim: "Parola")
                    .font(.system(size: isPad ? 72 : 56, weight: .bold))
                    .tracking(-1.5)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)
                Text("onboarding.welcome.headline")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, isPad ? 36 : 26)
            .appearing(titleShown, delay: 0.45)
            promises
                .padding(.top, isPad ? 56 : 44)
                .appearing(titleShown, delay: 0.6)
            Spacer(minLength: 24)
        }
        .onAppear { titleShown = true }
        .onChange(of: isActive) { _, active in
            if active { titleFocused = true }
        }
    }

    private var promises: some View {
        VStack(alignment: .leading, spacing: 14) {
            promise("waveform", "onboarding.welcome.body.1")
            promise("text.alignleft", "onboarding.welcome.body.2")
            promise("lock", Self.staysOnDevice(for: UIDevice.current.userInterfaceIdiom))
        }
    }

    private func promise(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .center, spacing: 12) {
            OnboardingIconChip(symbol: symbol, side: 32)
            Text(text)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    static func staysOnDevice(for idiom: UIUserInterfaceIdiom) -> LocalizedStringKey {
        idiom == .phone ? "onboarding.welcome.body.3" : "onboarding.welcome.body.3.ipad"
    }
}

private extension View {
    func appearing(_ shown: Bool, delay: Double) -> some View {
        modifier(Appearing(shown: shown, delay: delay))
    }
}

private struct Appearing: ViewModifier {
    let shown: Bool
    let delay: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 8)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.35).delay(delay), value: shown)
    }
}
