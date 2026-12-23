import SwiftUI

/// Keeps the newest line of a run in view under its heading until the person scrolls away from it, and gives them the way back.
/// The page stands still while lines fill it and moves up once they reach its foot: a page that moves with every line can't be read.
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
    /// The page keeps its room under the text for the blink in which it turns back.
    @State private var holdsRoom = false
    /// The heading outlives the run while it says that the text is whole.
    @State private var isDone = false
    @State private var headingIsCompact = false
    /// The count of the open transcript's changes as the run began, which only a text that landed moves.
    @State private var versionBefore = 0
    @State private var pageHeight: CGFloat = 0
    @State private var place = Place()
    /// The person's own hand moved the page; the app's scrolls and a window settling don't count.
    @State private var wasDragged = false

    /// Not observed: a scroll must not draw the page again.
    private final class Place {
        var now = Sample()
        /// A movement's completion comes before it has begun, so its end is the scroll view's own rest, or this at the latest.
        var movesUntil: ContinuousClock.Instant?
        /// The page has been at the newest line, so from here on it moves there.
        var hasArrived = true
        /// How far the text moves before nothing of it hides under a heading that gives way.
        var giveWay: CGFloat = 0
    }

    private struct Sample: Equatable {
        var offset: CGFloat
        /// How far the text has moved up from its first line.
        var moved: CGFloat
        /// How much of the text is under the foot of the page; negative while there is room left.
        var below: CGFloat
        var page: CGFloat
        var isAtTop: Bool { moved < 1 }

        init() {
            (offset, moved, below, page) = (0, 0, 0, 0)
        }

        /// The container is what the insets leave: the toolbar takes the top one and the room under the newest line the bottom one.
        init(_ geometry: ScrollGeometry) {
            offset = geometry.contentOffset.y
            page = geometry.containerSize.height + geometry.contentInsets.bottom
            below = geometry.contentSize.height - offset - geometry.contentInsets.top - page
            moved = offset + geometry.contentInsets.top
        }
    }

    /// The share of the page left free under the newest line each time it moves up; what was read last stays in sight above it.
    private static let room: CGFloat = 0.35

    /// Long enough to be seen by someone who looks up when the page changes.
    private static let doneShows: Duration = .seconds(4)

    /// This close to the end still counts as reading along.
    private static let reach: CGFloat = 60

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, new, context in
                if new == .interacting || new == .tracking {
                    wasDragged = true
                    letGoOfHeading()
                }
                guard host.isRunning, new == .idle else { return }
                place.movesUntil = nil
                if wasDragged {
                    wasDragged = false
                    follows = Sample(context.geometry).below <= Self.reach
                }
                keepUp()
            }
            .contentMargins(.bottom, host.isRunning || holdsRoom ? pageHeight * Self.room : 0, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
            .onScrollGeometryChange(for: Sample.self) { geometry in
                Sample(geometry)
            } action: { _, sample in
                place.now = sample
                placeHeading()
                keepUp()
            }
            .onChange(of: host.isRunning, initial: true) { was, running in
                if running {
                    versionBefore = model.transcriptVersion
                    isDone = false
                } else if was, model.runRowName == nil {
                    // A run that was cancelled or failed over an open transcript leaves that one's text as it was.
                    isDone = model.transcriptVersion != versionBefore && model.retranscribeRequest == nil
                    if follows, !wasDragged, !place.now.isAtTop { turnBack() }
                }
                follows = true
                wasDragged = false
                // Back on a run under way, the page opens at its newest line.
                place.hasArrived = host.transcript?.segments.isEmpty ?? true
                placeHeading()
            }
            .task(id: isDone) {
                guard isDone else { return }
                try? await Task.sleep(for: Self.doneShows)
                if !Task.isCancelled { letGoOfHeading() }
            }
            .opacity(isTurningBack ? 0 : 1)
            .overlay(alignment: .top) {
                if host.isRunning || holdsRoom || isDone {
                    RunHeading(isCompact: headingIsCompact, isDone: isDone)
                        .frame(maxWidth: width)
                        .padding(.horizontal, inset)
                        .frame(maxWidth: .infinity)
                        .compositingGroup()
                        .background(alignment: .top) { fullHeading }
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: headingIsCompact)
                        // The finished page's own name is under it: a click brings it out.
                        .onTapGesture { letGoOfHeading() }
                        .accessibilityHidden(true, isEnabled: !host.isRunning)
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
            }
            .overlay(alignment: .bottom) {
                if host.isRunning, !follows {
                    Button {
                        follows = true
                        keepUp()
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

    /// Out of sight, for the height the heading has at the top of the page.
    private var fullHeading: some View {
        RunHeadingSpace()
            .frame(maxWidth: width)
            .padding(.horizontal, inset)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                // After the run its name is gone from here, and with it the height.
                guard host.isRunning else { return }
                place.giveWay = max(DS.Spacing.small, height - RunHeading.compactHeight)
                placeHeading()
            }
            .accessibilityHidden(true)
    }

    /// The heading gives way only once the text has moved past what it uncovers, or a gap would open between the two.
    private func placeHeading() {
        let isCompact = place.now.moved > place.giveWay
        if headingIsCompact != isCompact { headingIsCompact = isCompact }
    }

    private func letGoOfHeading() {
        guard isDone else { return }
        withAnimation(.easeOut(duration: 0.25)) { isDone = false }
    }

    private func keepUp() {
        let now = place.now
        // Before its first layout the page has next to no height.
        guard host.isRunning, follows, !wasDragged, now.below > 0, now.page > Self.reach,
              place.movesUntil.map({ $0 < .now }) ?? true else { return }
        // Far from the newest line a movement would build every row on the way.
        let moves = !reduceMotion && place.hasArrived && now.below < now.page
        place.hasArrived = true
        if moves { place.movesUntil = .now + .milliseconds(700) }
        withAnimation(moves ? .easeInOut(duration: 0.4) : nil) {
            position.scrollTo(y: now.offset + now.below + now.page * Self.room)
        }
    }

    /// The finished text goes back to its first line in a blink: scrolling there would build every row on the way.
    private func turnBack() {
        holdsRoom = true
        withAnimation(.easeIn(duration: 0.12)) {
            isTurningBack = true
        } completion: {
            position.scrollTo(edge: .top)
            withAnimation(.easeOut(duration: 0.28)) {
                isTurningBack = false
            } completion: {
                withAnimation(.easeOut(duration: 0.2)) { holdsRoom = false }
            }
        }
    }
}
