import SwiftUI

/// Keeps the newest line of a run in view under its heading until the person scrolls away from it, and gives them the way back.
struct RunFollow: ViewModifier {
    let host: TranscriptHost
    @Binding var position: ScrollPosition
    /// The lines' column, which the heading stands over.
    let width: CGFloat
    let inset: CGFloat

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var follows = true
    @State private var isTurningBack = false
    /// The heading outlives the run by the blink in which the page turns back.
    @State private var holdsHeading = false
    @State private var place = Place()
    /// The person's own hand moved the page; the app's scrolls and a window settling don't count.
    @State private var wasDragged = false

    /// Not observed: only the end of a run reads it, and a scroll must not draw the page again.
    private final class Place {
        var isAtTop = true
    }

    /// This close to the end still counts as reading along.
    private static let reach: CGFloat = 60

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, new, context in
                if new == .interacting || new == .tracking { wasDragged = true }
                guard host.isRunning, new == .idle, wasDragged else { return }
                wasDragged = false
                let geometry = context.geometry
                follows = geometry.visibleRect.maxY >= geometry.contentSize.height - Self.reach
            }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top < 1 } action: { _, atTop in place.isAtTop = atTop }
            .onChange(of: host.version) { _, _ in
                guard host.isRunning, follows, !wasDragged else { return }
                withAnimation(reduceMotion ? nil : .linear(duration: 0.25)) { position.scrollTo(edge: .bottom) }
            }
            .onChange(of: host.isRunning, initial: true) { was, running in
                if running {
                    position.scrollTo(edge: .bottom)
                } else if was, model.runRowName == nil, follows, !wasDragged, !place.isAtTop {
                    turnBack()
                }
                follows = true
                wasDragged = false
            }
            .opacity(isTurningBack ? 0 : 1)
            .overlay(alignment: .top) {
                if host.isRunning || holdsHeading {
                    RunHeading()
                        .frame(maxWidth: width)
                        .padding(.horizontal, inset)
                        .frame(maxWidth: .infinity)
                        .compositingGroup()
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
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

    /// The finished text goes back to its first line in a blink: scrolling there would build every row on the way.
    private func turnBack() {
        holdsHeading = true
        withAnimation(.easeIn(duration: 0.12)) {
            isTurningBack = true
        } completion: {
            position.scrollTo(edge: .top)
            withAnimation(.easeOut(duration: 0.28)) {
                isTurningBack = false
            } completion: {
                withAnimation(.easeOut(duration: 0.2)) { holdsHeading = false }
            }
        }
    }
}

/// A line fades in as it arrives; once the run is over the rows are plain.
struct RunArrival: ViewModifier {
    let isRunning: Bool

    @State private var isHere = false

    func body(content: Content) -> some View {
        content
            .opacity(isHere || !isRunning ? 1 : 0)
            .onAppear {
                guard isRunning else { return isHere = true }
                withAnimation(.easeOut(duration: 0.45)) { isHere = true }
            }
    }
}
