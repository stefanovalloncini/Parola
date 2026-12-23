import SwiftUI
import ParolaCore

struct LiveCaptionsView: View {
    @Bindable var controller: LiveCaptionsController
    @AppStorage(SettingKey.liveCaptionsOpacity.rawValue, store: DefaultsStore.current) private var opacity: Double = SettingKey.liveCaptionsOpacity.defaultDouble
    // Fixed pt by design: the caption overlay has its own user size control (Caption Size in the panel's menus).
    @AppStorage(SettingKey.liveCaptionsFontSize.rawValue, store: DefaultsStore.current) private var fontSize: Double = SettingKey.liveCaptionsFontSize.defaultDouble
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var controlsShown = false
    @State private var hiding: Task<Void, Never>?

    private static let shape = RoundedRectangle(cornerRadius: DS.Radius.floating, style: .continuous)

    var body: some View {
        content
            .padding(.horizontal, DS.Spacing.large)
            .padding(.vertical, DS.Spacing.medium)
            .frame(minWidth: 480, maxWidth: .infinity, minHeight: captionHeight + 2 * DS.Spacing.medium, maxHeight: .infinity)
            .background { surface.contentShape(Self.shape).gesture(WindowDragGesture()) }
            .contentShape(Self.shape)
            .overlay {
                if contrast == .increased { Self.shape.strokeBorder(.white.opacity(0.35), lineWidth: 1) }
            }
            .overlay(alignment: .top) { controls }
            .overlay(alignment: .topTrailing) { translateIndicator }
            .onHover(perform: hoverChanged)
            .onChange(of: controller.state.error) { _, error in
                if let error { announce(error, priority: .high) }
            }
            .contextMenu { CaptionAppearanceItems() }
            .axBranch("LiveCaptions")
    }

    @ViewBuilder
    private var surface: some View {
        if reduceTransparency {
            Self.shape.fill(Color.black.opacity(0.88))
        } else {
            Self.shape.fill(DS.Floating.pressFloor).glassEffect(.regular.tint(.black.opacity(backingTint)), in: Self.shape)
        }
    }

    /// 0.45 at half opacity up to 0.80 at full, so the backing fades while the words stay white.
    private var backingTint: Double {
        0.45 + 0.35 * (min(1, max(0.5, opacity)) - 0.5) / 0.5
    }

    /// VoiceOver has no pointer to bring the controls in with, so for it they stay.
    private var showsControls: Bool { controlsShown || controller.model?.voiceOverIsRunning == true }

    @ViewBuilder
    private var controls: some View {
        if let model = controller.model {
            LiveCaptionsControls(controller: controller, model: model)
                .opacity(showsControls ? 1 : 0)
                .allowsHitTesting(showsControls)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: showsControls)
        }
    }

    @ViewBuilder
    private var translateIndicator: some View {
        if controller.translateTarget != .off || controller.translationNote != nil || controller.inputNote != nil {
            HStack(spacing: DS.Spacing.snug) {
                if let note = controller.inputNote {
                    Text(note)
                        .font(DS.Font.caption)
                        .lineLimit(1)
                        .axLeaf("Label.InputNote")
                } else if let note = controller.translationNote {
                    Text(note)
                        .font(DS.Font.caption)
                        .lineLimit(1)
                        .axLeaf("Label.TranslationNote")
                }
                Image(systemName: controller.inputNote == nil ? DS.Symbol.translation : DS.Symbol.microphone)
                    .font(.system(size: 12))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.white.opacity(0.55))
            .padding(10)
            .opacity(showsControls ? 0 : 1)
        }
    }

    private func hoverChanged(_ inside: Bool) {
        hiding?.cancel()
        if inside {
            controlsShown = true
        } else {
            hiding = Task {
                try? await Task.sleep(for: .seconds(DS.Floating.hoverHide))
                guard !Task.isCancelled else { return }
                controlsShown = false
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let error = controller.state.error {
            VStack(spacing: DS.Spacing.small) {
                HStack(spacing: DS.Spacing.small) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(DS.Color.dangerOnDark)
                    Text(error)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
                if !controller.state.isActive {
                    HStack(spacing: DS.Spacing.small) {
                        if let permission = controller.failurePermission {
                            Button("Open Settings") { controller.openPermission(permission) }
                                .buttonStyle(CaptionCapsuleStyle(prominent: true))
                                .axLeaf("Button.OpenSettings")
                        }
                        Button("Retry") { Task { await controller.tryAgain() } }
                            .buttonStyle(CaptionCapsuleStyle(prominent: controller.failurePermission == nil))
                            .axLeaf("Button.Retry")
                        Button("Close") { controller.closeFailure() }
                            .buttonStyle(CaptionCapsuleStyle(prominent: false))
                            .axLeaf("Button.Close")
                    }
                }
            }
        } else if caption.isEmpty {
            HStack(spacing: DS.Spacing.small) {
                status
                Text(statusText)
            }
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.white.opacity(controller.state.isLoading ? 0.7 : 0.6))
        } else {
            Text(caption)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: captionHeight, maxHeight: .infinity, alignment: .bottom)
                .clipped()
                .mask(rollUpFade)
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.22), value: controller.state.history.count)
                .accessibilityLabel(caption)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }

    @ViewBuilder
    private var status: some View {
        if let fraction = controller.state.downloadFraction, controller.state.isLoading {
            DSSpinner(fraction: fraction, size: .small)
        } else if controller.state.isLoading {
            DSSpinner(size: .small)
        } else {
            Image(systemName: "waveform")
                .symbolEffect(.variableColor.iterative, isActive: controller.state.isActive)
                .accessibilityHidden(true)
        }
    }

    private var statusText: LocalizedStringKey {
        guard controller.state.isLoading else { return "Listening" }
        guard let fraction = controller.state.downloadFraction else { return "Loading model" }
        return "Downloading model \(Int((fraction * 100).rounded())) %"
    }

    /// Two lines tall, newest words at the bottom: older ones scroll off the top.
    private var captionHeight: CGFloat {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        return (NSLayoutManager().defaultLineHeight(for: font) * 2).rounded(.up)
    }

    private var rollUpFade: some View {
        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.3)], startPoint: .top, endPoint: .bottom)
    }

    private var caption: String { controller.state.captionText }
}

enum LiveCaptionStylePreset {
    case cinema
    case compact
    case subtle

    var opacity: Double {
        switch self {
        case .cinema: return 1.0
        case .compact: return 0.95
        case .subtle: return 0.7
        }
    }

    var fontSize: Double {
        switch self {
        case .cinema: return 32
        case .compact: return 20
        case .subtle: return 22
        }
    }
}

/// A plain capsule on the captions' dark glass: white 16 %, or the accent when it is the one the panel wants pressed.
struct CaptionCapsuleStyle: ButtonStyle {
    var prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(prominent ? DS.Color.onAccent : .white)
            .padding(.horizontal, DS.Spacing.regular)
            .frame(height: 28)
            .background(Capsule().fill(prominent ? DS.Color.accentFill : Color.white.opacity(0.16)))
            .opacity(configuration.isPressed ? 0.85 : 1)
            .modifier(HoverWash(tinted: true))
    }
}
