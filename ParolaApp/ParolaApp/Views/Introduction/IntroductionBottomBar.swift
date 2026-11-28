import SwiftUI

struct IntroductionBottomBar: View {
    enum SecondaryAction {
        case openFile
    }

    @Environment(AppModel.self) private var model

    nonisolated static func secondaryAction(for step: IntroductionStep) -> SecondaryAction? {
        step == .ready ? .openFile : nil
    }

    var body: some View {
        let introduction = model.introduction
        return HStack(spacing: DS.Spacing.small) {
            IntroductionStepDots(index: introduction.stepIndex, total: introduction.steps.count)
            Spacer(minLength: DS.Spacing.medium)
            if !introduction.isLastStep {
                Button("Skip") { introduction.skip() }
                    .buttonStyle(IntroductionSkipButtonStyle())
                    .axLeaf("Introduction.Button.Skip")
                    .transition(.opacity)
            }
            if introduction.canGoBack {
                Button("Back") { introduction.back() }
                    .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .regular))
                    .keyboardShortcut(Self.backShortcut)
                    .axLeaf("Introduction.Button.Back")
                    .transition(.opacity)
            }
            if let secondary = Self.secondaryAction(for: introduction.step) {
                secondaryButton(secondary)
                    .transition(.opacity)
            }
            Button(Self.primaryTitle(introduction.step)) {
                if introduction.isLastStep { introduction.finish() } else { model.advanceIntroduction() }
            }
            .buttonStyle(DSPillButtonStyle(kind: .primary, size: .regular))
            .keyboardShortcut(.defaultAction)
            .axLeaf("Introduction.Button.\(Self.primaryRole(introduction.step))")
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func secondaryButton(_ action: SecondaryAction) -> some View {
        switch action {
        case .openFile:
            Button("Open a File…") {
                model.introduction.finish()
                model.presentOpenPanel()
            }
            .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .regular))
            .axLeaf("Introduction.Button.OpenFile")
        }
    }

    static let backShortcut = KeyboardShortcut("[", modifiers: .command)

    nonisolated static func primaryTitle(_ step: IntroductionStep) -> LocalizedStringKey {
        switch step {
        case .hello: "Begin"
        case .ready: "Get Started"
        case .transcribe, .features, .engine: "Continue"
        }
    }

    /// The tail of the primary button's ax leaf; `Introduction.Button.Finish` has no other source.
    nonisolated static func primaryRole(_ step: IntroductionStep) -> String {
        switch step {
        case .hello: "Begin"
        case .ready: "Finish"
        case .transcribe, .features, .engine: "Continue"
        }
    }
}

struct IntroductionSkipButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration)
    }

    private struct Chrome: View {
        let configuration: Configuration

        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(DS.Font.bodyStrong)
                .foregroundStyle(hovering ? DS.Color.primaryText : DS.Color.secondaryText)
                .padding(.horizontal, DS.Spacing.small)
                .frame(height: DS.Intro.barButtonHeight)
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.85 : 1)
                .rowStateAnimation(hovering)
                .onHover { hovering = $0 }
        }
    }
}

struct IntroductionStepDots: View {
    let index: Int
    let total: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: DS.Spacing.snug) {
            ForEach(0..<total, id: \.self) { position in
                Capsule(style: .continuous)
                    .fill(position == index ? DS.Color.accent : DS.Color.secondaryText.opacity(0.25))
                    .frame(width: position == index ? 22 : 6, height: 6)
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.85), value: index)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Step \(index + 1) of \(total)"))
    }
}
