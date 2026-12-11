import SwiftUI
import ParolaCore

struct OnboardingFlow: View {
    let onFinish: () -> Void
    @Environment(AppModel.self) private var model
    @State private var step: OnboardingStep = .initialStep
    @State private var firstRun = FirstRunDownload()
    @State private var finishToken = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let isWide = OnboardingLayout.isWide(width: geometry.size.width)
            ZStack(alignment: .top) {
                pages(width: geometry.size.width)

                OnboardingTopBar(step: $step)
                    .frame(width: OnboardingLayout.columnWidth(for: geometry.size.width))
                    .padding(.top, OnboardingTopBar.topPadding)
            }
            .transformEnvironment(\.dynamicTypeSize) { size in
                if isWide { size = size.oneStepLarger }
            }
        }
        .background { OnboardingBackground().ignoresSafeArea() }
        .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.85), value: step)
        .cellularDownloadPrompt(model.downloadGate)
        .sensoryFeedback(.success, trigger: finishToken)
        .onAppear(perform: showPreview)
    }

    /// Pages move only by Continue, Back and Skip: the model page's question and the microphone prompt can't be swiped past.
    private func pages(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(OnboardingStep.allCases) { page in
                screen(for: page)
                    .frame(width: width)
                    .allowsHitTesting(page == step)
                    .accessibilityHidden(page != step)
            }
        }
        .frame(width: width, alignment: .leading)
        .offset(x: -CGFloat(step.rawValue) * width)
        .clipped()
    }

    @ViewBuilder
    private func screen(for page: OnboardingStep) -> some View {
        switch page {
        case .welcome:
            WelcomeScreen(isActive: step == .welcome, onContinue: { advance(from: .welcome) })
        case .language:
            LanguagePickScreen(isActive: step == .language, onContinue: { advance(from: .language) })
        case .model:
            ModelPickScreen(isActive: step == .model, firstRun: firstRun, onContinue: { advance(from: .model) })
        case .microphone:
            MicrophoneScreen(isActive: step == .microphone, onContinue: { advance(from: .microphone) })
        case .done:
            DoneScreen(isActive: step == .done, firstRun: firstRun, onFinish: finish, onTryIt: tryRecording)
        }
    }

    /// The model page and the microphone page call this after an await, by which time Back or Skip may have moved on.
    private func advance(from current: OnboardingStep) {
        guard step == current else { return }
        if let next = current.next {
            step = next
        } else {
            finish()
        }
    }

    private func tryRecording() {
        finish()
        model.coordinator.startRecording()
    }

    private func finish() {
        finishToken &+= 1
        model.settings.onboardingComplete = true
        onFinish()
    }

    private func showPreview() {
        #if DEBUG
        let id = model.settings.modelName
        for preview in OnboardingPreview.all {
            switch preview {
            case .downloading: firstRun.preview(.downloading(0.42), for: id)
            case .downloaded: firstRun.preview(.finished, for: id)
            case .downloadFailed:
                let offline = ParolaError.modelDownloadFailed(id, underlying: FixedFailureText.downloadOffline)
                firstRun.preview(.failed(FailureText.message(for: offline)), for: id)
            case .downloadLater: firstRun.preview(.declined, for: id)
            default: break
            }
        }
        #endif
    }
}

/// A still wash of the accent from the top, strong enough to read on black.
private struct OnboardingBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        LinearGradient(
            colors: [DS.Color.brand.opacity(colorScheme == .dark ? 0.24 : 0.12), DS.Color.brand.opacity(0)],
            startPoint: .top,
            endPoint: .center
        )
        .background(Color(.systemBackground))
    }
}
