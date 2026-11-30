import SwiftUI

extension EnvironmentValues {
    /// Where the playing segment sits in the transcript scroll view; nil outside one.
    @Entry var playheadMetrics: ReadingFollowMetrics?
}

/// Reports the frame of the one row or chunk that holds the playing segment, in the scroll view's own space.
struct PlayheadAnchorProbe: View {
    let key: Int

    @Environment(\.playheadMetrics) private var metrics

    var body: some View {
        Color.clear
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { frame in
                metrics?.report(key: key, frame: frame)
            }
            .onDisappear { metrics?.clear(key: key) }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

extension View {
    /// Follows the playing segment while the user lets it, and offers the way back once they have scrolled off.
    func playheadFollow(
        metrics: ReadingFollowMetrics,
        position: Binding<ScrollPosition>,
        host: TranscriptHost,
        scrollNear: @escaping (ReadingFollowMetrics.Target) -> Void
    ) -> some View {
        modifier(PlayheadFollowModifier(metrics: metrics, position: position, host: host, scrollNear: scrollNear))
    }
}

private struct PlayheadFollowModifier: ViewModifier {
    let metrics: ReadingFollowMetrics
    @Binding var position: ScrollPosition
    let host: TranscriptHost
    let scrollNear: (ReadingFollowMetrics.Target) -> Void

    func body(content: Content) -> some View {
        content
            .environment(\.playheadMetrics, metrics)
            .onScrollPhaseChange { _, phase in
                switch phase {
                case .tracking, .interacting, .decelerating:
                    metrics.userScrolling = true
                    metrics.followInFlight = nil
                    host.playback.suspendFollowing()
                case .idle:
                    metrics.userScrolling = false
                    metrics.followInFlight = nil
                case .animating:
                    metrics.userScrolling = false
                @unknown default: break
                }
            }
            .onScrollGeometryChange(for: ScrollSample.self) { geometry in
                ScrollSample(
                    viewport: geometry.containerSize, visibleTop: geometry.visibleRect.minY, topInset: geometry.contentInsets.top
                )
            } action: { _, sample in
                if metrics.viewport != sample.viewport { metrics.viewport = sample.viewport }
                metrics.scrolled(to: sample.visibleTop)
                metrics.topInset = sample.topInset
            }
            .background { PlayheadFollower(metrics: metrics, position: $position, host: host, scrollNear: scrollNear) }
            .overlay(alignment: .bottom) { PlaybackPill(metrics: metrics, host: host) }
    }
}

/// Reads the playhead's state so the scroll view's own body doesn't; brings the playing segment to a third of the way down while it follows.
private struct PlayheadFollower: View {
    let metrics: ReadingFollowMetrics
    @Binding var position: ScrollPosition
    let host: TranscriptHost
    let scrollNear: (ReadingFollowMetrics.Target) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let playback = host.playback
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: metrics.target) { _, target in
                guard target != nil else { return }
                if metrics.followNext {
                    metrics.followNext = false
                    begin(force: false)
                } else {
                    driftBack()
                }
            }
            .onChange(of: metrics.sentence) { _, _ in
                attempt(force: false)
                driftBack()
            }
            .onChange(of: playback.following) { _, following in
                if following { begin(force: true) }
            }
            .onChange(of: playback.isPlaying) { _, playing in
                if playing, playback.following { begin(force: true) }
            }
    }

    private var readsHere: Bool {
        host.readingKey != nil && model.readingHighlights() != nil
    }

    private func driftBack() {
        let playback = host.playback
        guard playback.isPlaying, !playback.following, !metrics.userScrolling, let rect = metrics.sentence else { return }
        if !ReadingFollowRules.needsScroll(sentence: rect, viewport: metrics.viewport, topInset: metrics.topInset) {
            playback.resumeFollowing()
        }
    }

    private func begin(force: Bool) {
        let playback = host.playback
        guard playback.isPlaying, playback.following, !readsHere, let target = metrics.target else { return }
        attempt(force: force)
        guard metrics.sentence == nil else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(90))
            guard metrics.target == target, metrics.sentence == nil, playback.following else { return }
            scrollNear(target)
        }
    }

    private func attempt(force: Bool) {
        let playback = host.playback
        guard playback.isPlaying, playback.following, !readsHere, !metrics.userScrolling, let rect = metrics.sentence else { return }
        guard force || ReadingFollowRules.needsScroll(sentence: rect, viewport: metrics.viewport, topInset: metrics.topInset) else { return }
        let offset = ReadingFollowRules.offset(
            placing: rect, viewport: metrics.viewport, visibleTop: metrics.visibleTop, topInset: metrics.topInset
        )
        guard force || ReadingFollowRules.asksAgain(for: offset, inFlight: metrics.followInFlight) else { return }
        host.readingScrolledByUser()
        metrics.followInFlight = reduceMotion ? nil : offset
        withAnimation(reduceMotion ? nil : DS.Motion.follow) {
            position.scrollTo(y: offset)
        }
    }
}

private struct PlaybackPill: View {
    let metrics: ReadingFollowMetrics
    let host: TranscriptHost

    @Environment(AppModel.self) private var model

    var body: some View {
        let playback = host.playback
        let readsHere = host.readingKey != nil && model.readingHighlights() != nil
        let shows = !readsHere && ReadingFollowRules.pillShows(
            readsHere: playback.isPlaying,
            isFollowing: playback.following,
            sentence: metrics.sentence,
            viewport: metrics.viewport,
            topInset: metrics.topInset
        )
        FollowPillSlot(shows: shows) {
            FollowPill(kind: .playback, pointsUp: metrics.pointsUp) { playback.resumeFollowing() }
        }
    }
}
