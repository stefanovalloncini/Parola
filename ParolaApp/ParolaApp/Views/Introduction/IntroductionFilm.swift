import SwiftUI

/// The introduction's one moving picture, worked out from three clocks: the mark rises, its bars fly down and become a timeline, and a voice plays along it.
struct IntroductionFilm: Equatable {
    /// Seconds since the mark came on screen.
    var risen: Double
    /// Seconds since Begin; nil until it is pressed.
    var begun: Double?
    /// Where the voice is in its clip; nil until it speaks.
    var voice: Double?
    var size: CGSize
    /// One loudness for each bar of the timeline, 0 to 1.
    var levels: [CGFloat]
    var voiceLength: Double
    var reduceMotion = false

    static let markSide: CGFloat = 240
    static let barWidth: CGFloat = 3
    static let barPitch: CGFloat = 6
    static let waveHeight: CGFloat = 64
    /// The bars have landed and the timeline has filled in: the voice may start.
    static let voiceDelay = 1.5

    struct Bar: Equatable {
        var rect: CGRect
        /// 1 in the accent, 0 in the quiet grey of what hasn't played.
        var accent: Double
        var opacity: Double
    }

    // MARK: - Places

    /// Every line of the second half starts on the timeline's left edge.
    var column: CGFloat { min(660, max(320, size.width - 160)) }
    var columnLeft: CGFloat { ((size.width - column) / 2).rounded() }
    var barCount: Int { Int((column + Self.barPitch - Self.barWidth) / Self.barPitch) }
    var markCentre: CGPoint { CGPoint(x: size.width / 2, y: (size.height * 0.36).rounded()) }
    var waveMiddle: CGFloat { (size.height * 0.57).rounded() }

    /// How many timeline bars a stage of this size has room for.
    static func barCount(stage size: CGSize) -> Int {
        IntroductionFilm(risen: 0, begun: nil, voice: nil, size: size, levels: [], voiceLength: 0).barCount
    }

    private var mark: BrandMark.Layout { BrandMark.Layout(side: Self.markSide, mark: .pennino) }

    private func timelineBar(_ index: Int) -> CGRect {
        let level = levels.indices.contains(index) ? levels[index] : 0
        let height = max(Self.barWidth, (Self.waveHeight * level).rounded())
        return CGRect(
            x: columnLeft + CGFloat(index) * Self.barPitch, y: waveMiddle - height / 2, width: Self.barWidth, height: height
        )
    }

    /// The timeline bar each of the mark's nine lands on, evenly apart along the whole of it.
    func landing(_ index: Int) -> Int {
        let share = (Double(index) + 0.5) / Double(BrandMark.barFractions.count)
        let around = Int(share * Double(barCount))
        // The loudest of its neighbours, so a bar never flies into a pause.
        let near = (around - 2...around + 2).filter { levels.indices.contains($0) && $0 < barCount }
        return near.max { levels[$0] < levels[$1] } ?? around
    }

    // MARK: - Motion

    static func ramp(_ time: Double, from start: Double, over span: Double) -> Double {
        min(max((time - start) / span, 0), 1)
    }

    static func easeOut(_ k: Double) -> Double { 1 - pow(1 - k, 3) }

    /// A spring from 0 to 1, let go at time 0.
    static func spring(_ time: Double, response: Double, damping: Double) -> Double {
        guard time > 0 else { return 0 }
        return Spring(response: response, dampingRatio: damping).value(target: 1.0, time: time)
    }

    /// The outer bars leave first, so none crosses its neighbour on the way.
    private func delay(_ index: Int) -> Double { Double(BrandMark.centerIndex - abs(index - BrandMark.centerIndex)) * 0.03 }

    /// The name is gone before the bars cross its place.
    private static let takeOff = 0.1

    /// How far along its flight one of the mark's bars is, across and down; down leads, so the bars fall in an arc.
    private func flight(_ index: Int) -> (across: Double, down: Double) {
        guard let begun else { return (0, 0) }
        guard !reduceMotion else { return (1, 1) }
        let time = begun - Self.takeOff - delay(index)
        return (Self.spring(time, response: 0.74, damping: 0.92), Self.spring(time, response: 0.58, damping: 0.86))
    }

    private func rise(_ index: Int) -> Double {
        guard !reduceMotion else { return 1 }
        return 0.08 + 0.92 * Self.spring(risen - Double(abs(index - BrandMark.centerIndex)) * 0.06, response: 0.55, damping: 0.72)
    }

    private func breath(_ index: Int) -> Double {
        guard !reduceMotion else { return 1 }
        let settled = Self.ramp(risen, from: 0.9, over: 0.8), leaving = begun.map { 1 - Self.ramp($0, from: 0, over: 0.15) } ?? 1
        return 1 + 0.06 * settled * leaving * sin(risen * 1.4 + Double(index) * 0.5)
    }

    // MARK: - What to draw

    /// The mark's bars, on the mark, on their way, or standing in the timeline.
    var markBars: [Bar] {
        BrandMark.barFractions.indices.map { index in
            let layout = mark, landed = timelineBar(landing(index)), (across, down) = flight(index)
            let isNib = index == BrandMark.centerIndex
            let height = layout.barHeight(BrandMark.barFractions[index]) * rise(index) * breath(index)
            let width = Self.mix(layout.barWidth, landed.width, across)
            let tall = Self.mix(isNib ? landed.height : height, landed.height, across)
            let x = Self.mix(markCentre.x + layout.centerOffset(of: index), landed.midX, across)
            let y = Self.mix(markCentre.y, landed.midY, down)
            let entering = reduceMotion ? fadeIn : 1
            return Bar(
                rect: CGRect(x: x - width / 2, y: y - tall / 2, width: width, height: tall),
                accent: accent(of: landing(index)),
                opacity: entering * (isNib ? Self.ramp(across, from: 0.3, over: 0.35) : 1)
            )
        }
    }

    /// The nib flies with the middle bar and gives way to it.
    var nib: (rect: CGRect, opacity: Double) {
        let index = BrandMark.centerIndex, frame = mark.nibFrame, (across, down) = flight(index)
        let landed = timelineBar(landing(index)), scale = Self.mix(1, landed.height / frame.height, across)
        let centre = CGPoint(
            x: Self.mix(markCentre.x, landed.midX, across), y: Self.mix(markCentre.y + frame.midY, landed.midY, down)
        )
        let height = frame.height * scale * rise(index), width = frame.width * scale
        return (
            CGRect(x: centre.x - width / 2, y: centre.y - height / 2, width: width, height: height),
            reduceMotion ? 1 - fadeIn : 1 - Self.ramp(across, from: 0.3, over: 0.35)
        )
    }

    /// The bars the mark doesn't bring, growing outwards from the nine that landed.
    var timeline: [Bar] {
        guard let begun else { return [] }
        let landings = BrandMark.barFractions.indices.map(landing)
        return (0..<barCount).compactMap { index in
            guard !landings.contains(index) else { return nil }
            let distance = Double(landings.map { abs($0 - index) }.min() ?? 0)
            let time = begun - Self.touchdown - distance * 0.035
            let grown = reduceMotion ? 1 : Self.spring(time, response: 0.42, damping: 0.78)
            let full = timelineBar(index), height = max(Self.barWidth, full.height * grown)
            return Bar(
                rect: CGRect(x: full.minX, y: waveMiddle - height / 2, width: full.width, height: height),
                accent: accent(of: index), opacity: reduceMotion ? fadeIn : Self.ramp(time, from: 0, over: 0.12)
            )
        }
    }

    /// When the first of the nine reaches the timeline.
    private static let touchdown = 0.6

    /// The green the mark brought spreads into its neighbours and dries to grey; what has played is green again.
    private func accent(of index: Int) -> Double {
        guard let begun else { return 1 }
        let dries = reduceMotion ? 0 : 1 - Self.ramp(begun, from: Self.touchdown + 0.42, over: 0.45)
        guard let voice, voiceLength > 0, barCount > 0 else { return dries }
        let played = voice / voiceLength * Double(barCount) - Double(index)
        return max(dries, Self.ramp(played, from: 0, over: 1))
    }

    private var fadeIn: Double { Self.ramp(begun ?? 0, from: 0, over: 0.3) }

    /// The name and its line, under the mark.
    var title: (opacity: Double, lift: CGFloat) {
        let shown = Self.easeOut(Self.ramp(risen, from: 0.45, over: 0.4)), gone = Self.easeOut(Self.ramp(begun ?? 0, from: 0, over: 0.2))
        return (shown * (1 - gone), reduceMotion ? 0 : 8 * (1 - shown))
    }

    /// What stands beside the timeline once it is there.
    var controls: Double { Self.ramp(begun ?? 0, from: reduceMotion ? 0 : 1.05, over: 0.35) }

    /// How present a word is: it lands at half strength as it is said and fills in while the next two follow.
    static func ink(of index: Int, in words: [ClosedRange<Double>], at voice: Double?) -> Double {
        guard let voice else { return 0 }
        let word = words[index], settles = index + 2 < words.count ? words[index + 2].lowerBound : words[words.count - 1].upperBound
        return 0.45 * easeOut(ramp(voice, from: word.lowerBound, over: 0.14)) + 0.55 * ramp(voice, from: settles, over: 0.25)
    }

    private static func mix(_ from: CGFloat, _ to: CGFloat, _ k: Double) -> CGFloat { from + (to - from) * k }
}

/// Draws the film's bars; the words are text, laid over it.
struct IntroductionFilmCanvas: View {
    let film: IntroductionFilm
    let accent: Color
    let quiet: Color

    var body: some View {
        Canvas { context, _ in
            for bar in film.timeline + film.markBars where bar.opacity > 0 {
                let path = Path(roundedRect: bar.rect, cornerRadius: min(bar.rect.width, bar.rect.height) / 2)
                context.opacity = bar.opacity
                if bar.accent < 1 { context.fill(path, with: .color(quiet)) }
                if bar.accent > 0 {
                    context.opacity = bar.opacity * bar.accent
                    context.fill(path, with: .color(accent))
                }
            }
            let nib = film.nib
            if nib.opacity > 0 {
                context.opacity = nib.opacity
                context.fill(Path(BrandMark.nibPath(in: nib.rect)), with: .color(accent))
            }
        }
        .accessibilityHidden(true)
    }
}
