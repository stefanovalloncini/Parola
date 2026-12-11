import SwiftUI

struct WelcomeScreen: View {
    var isActive: Bool = true
    let onContinue: () -> Void

    var body: some View {
        OnboardingScreen(primaryTitle: "onboarding.welcome.cta", primaryAction: onContinue, placement: .centred) {
            Spacer(minLength: 24)
            AnimatedWaveformView(isActive: isActive)
                .frame(height: 200)
            VStack(alignment: .leading, spacing: 12) {
                Text("onboarding.welcome.headline")
                    .font(.largeTitle.bold())
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(lines.indices, id: \.self) { index in
                    Text(lines[index])
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 32)
            Spacer(minLength: 24)
        }
    }

    private var lines: [LocalizedStringKey] {
        ["onboarding.welcome.body.1", "onboarding.welcome.body.2", Self.staysOnDevice(for: UIDevice.current.userInterfaceIdiom)]
    }

    static func staysOnDevice(for idiom: UIUserInterfaceIdiom) -> LocalizedStringKey {
        idiom == .phone ? "onboarding.welcome.body.3" : "onboarding.welcome.body.3.ipad"
    }
}
