import SwiftUI
import AVFoundation

struct MicrophoneScreen: View {
    var isActive: Bool = true
    let onContinue: () -> Void

    @State private var requesting = false
    @State private var showsSettingsNote = OnboardingPreview.current == .microphoneOff
    @State private var noteShownAt = ContinuousClock.now

    var body: some View {
        OnboardingScreen(primaryTitle: "onboarding.cta.continue", primaryAction: { Task { await next() } }) {
            OnboardingHeader(
                headline: "onboarding.mic.headline",
                lines: ["onboarding.mic.body", "onboarding.mic.privacy"],
                isActive: isActive
            )
            if showsSettingsNote {
                Label("onboarding.mic.denied", systemImage: "mic.slash")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(DS.Color.accentInk)
                    .padding(.top, 16)
                    .transition(.opacity)
            }
            MicRippleView(isActive: isActive)
                .frame(maxWidth: .infinity)
                .frame(height: 240)
                .padding(.top, 20)
                .onboardingEntrance(order: 2, isActive: isActive)
        }
        .animation(.smooth, value: showsSettingsNote)
    }

    /// Continue leads to the system prompt while access is undecided; once it is refused, the first tap shows where to turn it on and the next one moves on.
    private func next() async {
        guard !requesting else { return }
        if showsSettingsNote {
            // A double tap would otherwise show the note and leave in the same breath.
            if noteShownAt.duration(to: .now) > .milliseconds(500) { onContinue() }
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            onContinue()
        case .denied, .restricted:
            showSettingsNote()
        case .notDetermined:
            requesting = true
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            requesting = false
            if granted {
                try? await Task.sleep(for: .milliseconds(200))
                onContinue()
            } else {
                showSettingsNote()
            }
        @unknown default:
            onContinue()
        }
    }

    private func showSettingsNote() {
        noteShownAt = .now
        showsSettingsNote = true
    }
}
