import SwiftUI

/// Keeps the newest line of a run in view until the person scrolls away from it, and gives them the way back.
struct RunFollow: ViewModifier {
    let host: TranscriptHost
    @Binding var position: ScrollPosition

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var follows = true

    /// This close to the end still counts as reading along.
    private static let reach: CGFloat = 60

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { old, new, context in
                guard host.isRunning, new == .idle, old != .animating else { return }
                let geometry = context.geometry
                follows = geometry.visibleRect.maxY >= geometry.contentSize.height - Self.reach
            }
            .onChange(of: host.version) { _, _ in
                guard host.isRunning, follows else { return }
                withAnimation(reduceMotion ? nil : .linear(duration: 0.25)) { position.scrollTo(edge: .bottom) }
            }
            .onChange(of: host.isRunning) { _, running in
                if !running, follows { position.scrollTo(edge: .top) }
                follows = true
            }
            .overlay(alignment: .bottom) {
                if host.isRunning, !follows {
                    Button {
                        follows = true
                        withAnimation(reduceMotion ? nil : DS.Motion.route) { position.scrollTo(edge: .bottom) }
                    } label: {
                        Label("Newest Words", systemImage: "arrow.down")
                    }
                    .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                    .padding(.bottom, DS.Spacing.regular)
                    .transition(.opacity)
                    .axLeaf("Run.Button.Newest")
                }
            }
            .animation(DS.Motion.crossfade, value: follows)
    }
}
