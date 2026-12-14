import SwiftUI
import ParolaCore

/// What the full-screen video says when a key or a button did something there that its faded controls don't show.
struct VideoBadge: Equatable, Identifiable {
    enum Kind: Equatable {
        case flagAdded
        case copied
    }

    let id = UUID()
    let kind: Kind
    let time: Double

    func text(bundle: Bundle = .main) -> String {
        let stamp = Timecode.format(time)
        switch kind {
        case .flagAdded: return String(localized: "Flag added · \(stamp)", bundle: bundle)
        case .copied: return String(localized: "Copied \(stamp)", bundle: bundle)
        }
    }
}

/// A small capsule over the video that fades in and, a moment later, out again.
struct VideoBadgeView: View {
    let badge: VideoBadge?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let badge {
                Text(verbatim: badge.text())
                    .font(DS.Font.bodyStrong.monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, DS.Spacing.regular)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(.black.opacity(0.62)))
                    .id(badge.id)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .animation(reduceMotion ? nil : DS.Motion.toastOut, value: badge?.id)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .axLeaf("FullscreenVideo.Badge")
    }
}
