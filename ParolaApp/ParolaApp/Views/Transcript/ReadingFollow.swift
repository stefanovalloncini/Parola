import SwiftUI

enum ReadingFollowRules {
    static let bandTop = 0.2
    static let bandBottom = 0.7
    static let restingPoint = 0.3

    enum Side {
        case above, below
    }

    static func needsScroll(sentence: CGRect?, viewport: CGSize, topInset: CGFloat = 0) -> Bool {
        guard let sentence, viewport.height > 0 else { return true }
        let usable = viewport.height - topInset
        let top = topInset + usable * bandTop
        let bottom = topInset + usable * bandBottom
        if sentence.height > bottom - top { return sentence.minY < top || sentence.minY > bottom }
        return sentence.minY < top || sentence.maxY > bottom
    }

    static func offset(placing sentence: CGRect, viewport: CGSize, visibleTop: CGFloat, topInset: CGFloat = 0) -> CGFloat {
        let usable = viewport.height - topInset
        return max(0, visibleTop + sentence.minY - (topInset + usable * restingPoint))
    }

    /// Closer than this to where a follow is already gliding counts as the same place.
    static let samePlace: CGFloat = 8

    /// A follow already gliding to the same place is left to land; asking again restarts its glide from wherever it got to.
    static func asksAgain(for offset: CGFloat, inFlight: CGFloat?) -> Bool {
        guard let inFlight else { return true }
        return abs(offset - inFlight) >= samePlace
    }

    static func isVisible(_ sentence: CGRect?, viewport: CGSize, topInset: CGFloat = 0) -> Bool {
        guard let sentence, viewport.height > 0 else { return false }
        return sentence.maxY > topInset && sentence.minY < viewport.height
    }

    static func pillShows(readsHere: Bool, isFollowing: Bool, sentence: CGRect?, viewport: CGSize, topInset: CGFloat = 0) -> Bool {
        readsHere && !isFollowing && !isVisible(sentence, viewport: viewport, topInset: topInset)
    }

    /// With no frame to read, the side the card was last seen leaving on.
    static func pointsUp(sentence: CGRect?, lastSide: Side = .below, topInset: CGFloat = 0) -> Bool {
        sentence.map { $0.maxY <= topInset } ?? (lastSide == .above)
    }
}

/// Where the sentence being read sits in a transcript scroll view, as the scroll view's own views report it.
@MainActor
@Observable
final class ReadingFollowMetrics {
    struct Anchor: Equatable {
        let key: Int
        let frame: CGRect
    }

    /// The view holding the sentence and the share of it the sentence covers, top to bottom.
    struct Target: Equatable {
        let key: Int
        let span: ClosedRange<Double>
    }

    /// One follow pass: `force` places the sentence whatever the band says.
    struct Settle {
        let id = UUID()
        var force: Bool
    }

    var viewport: CGSize = .zero
    private(set) var anchor: Anchor?
    private(set) var target: Target?
    private(set) var lastSide: ReadingFollowRules.Side = .below
    @ObservationIgnored var visibleTop: CGFloat = 0
    @ObservationIgnored private var contentMaxY: CGFloat?
    @ObservationIgnored var topInset: CGFloat = 0
    @ObservationIgnored var settle: Settle?
    @ObservationIgnored var userScrolling = false
    /// Where an animated follow is headed until the scroll view settles.
    @ObservationIgnored var followInFlight: CGFloat?
    /// Set by the layout when the next target is a move the follow should place, not a click's or a search's.
    @ObservationIgnored var followNext = false

    var sentence: CGRect? {
        guard let anchor, let target, anchor.key == target.key else { return nil }
        let height = anchor.frame.height
        return CGRect(
            x: anchor.frame.minX,
            y: anchor.frame.minY + height * target.span.lowerBound,
            width: anchor.frame.width,
            height: max(height * (target.span.upperBound - target.span.lowerBound), 1)
        )
    }

    var pointsUp: Bool { ReadingFollowRules.pointsUp(sentence: sentence, lastSide: lastSide, topInset: topInset) }

    func expect(_ target: Target?) {
        guard self.target != target else { return }
        if anchor?.key != target?.key { anchor = nil }
        self.target = target
    }

    func report(key: Int, frame: CGRect) {
        let next = Anchor(key: key, frame: frame)
        if anchor != next { anchor = next }
        contentMaxY = frame.maxY + visibleTop
    }

    func clear(key: Int) {
        guard let anchor, anchor.key == key else { return }
        self.anchor = nil
        scrolled(to: visibleTop)
    }

    /// With the sentence's card gone, the scroll position says which side it is on.
    func scrolled(to visibleTop: CGFloat) {
        self.visibleTop = visibleTop
        guard anchor == nil, let contentMaxY else { return }
        let side: ReadingFollowRules.Side = contentMaxY <= visibleTop ? .above : .below
        if side != lastSide { lastSide = side }
    }
}

/// Reports the frame of the card or chunk that holds the sentence, in the scroll view's own space.
struct ReadingAnchorProbe: View {
    let key: Int

    @Environment(ReadingFollowMetrics.self) private var metrics: ReadingFollowMetrics?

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

struct ScrollSample: Equatable {
    var viewport: CGSize
    var visibleTop: CGFloat
    var topInset: CGFloat
}

extension View {
    /// `scrollNear` brings a target that isn't laid out yet into view.
    func readingFollow(
        metrics: ReadingFollowMetrics,
        position: Binding<ScrollPosition>,
        isEnabled: Bool,
        scrollNear: @escaping (ReadingFollowMetrics.Target) -> Void
    ) -> some View {
        modifier(ReadingFollowModifier(metrics: metrics, position: position, isEnabled: isEnabled, scrollNear: scrollNear))
    }
}

private struct ReadingFollowModifier: ViewModifier {
    let metrics: ReadingFollowMetrics
    @Binding var position: ScrollPosition
    let isEnabled: Bool
    let scrollNear: (ReadingFollowMetrics.Target) -> Void

    @Environment(AppModel.self) private var model

    /// Never a branch around `content`: a run's page turns this on as its text lands, and must stay the same page.
    func body(content: Content) -> some View {
        content
            .environment(isEnabled ? metrics : nil)
            .onScrollPhaseChange { _, phase in
                guard isEnabled else { return }
                switch phase {
                case .tracking, .interacting, .decelerating: model.readingScrolledByUser()
                case .idle, .animating: break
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
            .background { if isEnabled { ReadingFollower(metrics: metrics, position: $position, scrollNear: scrollNear) } }
            .overlay(alignment: .bottom) { if isEnabled { ReadingPill(metrics: metrics) } }
    }
}

/// Reads the reading's state so the scroll view's own body doesn't; brings the sentence into the middle band while following.
private struct ReadingFollower: View {
    struct RevealKey: Equatable {
        let token: Int
        let target: Int?
    }

    let metrics: ReadingFollowMetrics
    @Binding var position: ScrollPosition
    let scrollNear: (ReadingFollowMetrics.Target) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: metrics.target, initial: true) { _, target in targetChanged(target) }
            .onChange(of: metrics.sentence) { _, _ in attempt() }
            .onChange(of: metrics.viewport) { _, _ in
                if model.readAloud.isFollowing { begin(force: false) }
            }
            .task(id: RevealKey(token: model.readAloud.revealToken, target: metrics.target?.key)) {
                if model.readAloud.revealPending { begin(force: true) }
            }
            .onChange(of: model.readingViewKey, initial: true) { _, _ in model.readingViewShown() }
            .onChange(of: model.readAloud.scrollRequest) { _, request in
                guard let request else { return }
                if request.asUser { model.readingScrolledByUser() }
                withAnimation(request.asUser ? nil : DS.Motion.follow(reduceMotion: reduceMotion)) {
                    switch request.destination {
                    case .top: position.scrollTo(edge: .top)
                    case .bottom: position.scrollTo(edge: .bottom)
                    }
                }
            }
            .onDisappear { model.readingViewHidden() }
    }

    private func targetChanged(_ target: ReadingFollowMetrics.Target?) {
        guard target != nil else {
            metrics.settle = nil
            return
        }
        if model.readAloud.revealPending {
            begin(force: true)
        } else if model.readAloud.isFollowing {
            begin(force: false)
        }
    }

    private func begin(force: Bool) {
        guard metrics.target != nil else { return }
        let started = ReadingFollowMetrics.Settle(force: force)
        metrics.settle = started
        attempt()
        guard metrics.settle?.id == started.id else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(90))
            nearIfStillUnplaced(started.id)
        }
    }

    private func attempt() {
        guard let current = metrics.settle, let rect = metrics.sentence else { return }
        if current.force || ReadingFollowRules.needsScroll(sentence: rect, viewport: metrics.viewport, topInset: metrics.topInset) {
            place(rect)
        }
        metrics.settle = nil
        if model.readAloud.revealPending { model.readingRevealConsumed() }
    }

    private func place(_ rect: CGRect) {
        let offset = ReadingFollowRules.offset(
            placing: rect, viewport: metrics.viewport, visibleTop: metrics.visibleTop, topInset: metrics.topInset
        )
        withAnimation(DS.Motion.follow(reduceMotion: reduceMotion)) {
            position.scrollTo(y: offset)
        }
    }

    private func nearIfStillUnplaced(_ id: UUID) {
        guard metrics.settle?.id == id, metrics.sentence == nil, let target = metrics.target else { return }
        metrics.settle?.force = false
        scrollNear(target)
        Task { @MainActor in
            let deadline = ContinuousClock.now + .seconds(30)
            while metrics.settle?.id == id, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(700))
                guard metrics.settle?.id == id, metrics.sentence == nil, model.readAloud.isFollowing, let target = metrics.target else { break }
                scrollNear(target)
            }
            guard metrics.settle?.id == id else { return }
            metrics.settle = nil
            if model.readAloud.revealPending { model.readingRevealConsumed() }
        }
    }
}

private struct ReadingPill: View {
    let metrics: ReadingFollowMetrics

    @Environment(AppModel.self) private var model

    var body: some View {
        let shows = ReadingFollowRules.pillShows(
            readsHere: model.readingHighlights() != nil,
            isFollowing: model.readAloud.isFollowing,
            sentence: metrics.sentence,
            viewport: metrics.viewport,
            topInset: metrics.topInset
        )
        FollowPillSlot(shows: shows) {
            FollowPill(kind: .reading, pointsUp: metrics.pointsUp) { model.followReading() }
        }
    }
}

enum FollowKind {
    case playback
    case reading

    var title: LocalizedStringKey {
        switch self {
        case .playback: "Back to playback"
        case .reading: "Back to reading"
        }
    }

    var leaf: String {
        switch self {
        case .playback: "Playback.Button.BackToPlayback"
        case .reading: "Reading.Button.BackToReading"
        }
    }
}

/// The way back to the playhead or the reading, 12 pt above the band under the text.
struct FollowPill: View {
    let kind: FollowKind
    let pointsUp: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: pointsUp ? "arrow.up" : "arrow.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DS.Color.accentInk)
                Text(kind.title)
                    .font(DS.Font.bodyStrong)
            }
        }
        .buttonStyle(GlassCapsuleButtonStyle(height: 32, horizontalPadding: DS.Spacing.medium))
        .padding(.bottom, DS.Spacing.regular)
        .accessibilityLabel(Text(kind.title))
        .axLeaf(kind.leaf)
    }
}

/// Holds the pill's place in the overlay and moves it in with opacity, a small scale and a lift, out with opacity alone.
struct FollowPillSlot<Pill: View>: View {
    let shows: Bool
    @ViewBuilder var pill: Pill

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if shows {
                pill.transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.96)).combined(with: .offset(y: 8)),
                            removal: .opacity
                        )
                )
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: shows)
    }
}
