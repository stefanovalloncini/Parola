import CoreGraphics
import Testing
@testable import Parola

@Suite("Introduction film")
struct IntroductionFilmTests {
    private static let sizes = [CGSize(width: 920, height: 632), CGSize(width: 1180, height: 760), CGSize(width: 2560, height: 1400)]

    private func film(_ size: CGSize, begun: Double?, voice: Double? = nil, reduceMotion: Bool = false) -> IntroductionFilm {
        let count = IntroductionFilm.barCount(stage: size)
        let levels = (0..<count).map { CGFloat(0.2 + 0.8 * abs(sin(Double($0) * 0.7))) }
        return IntroductionFilm(
            risen: 3 + (begun ?? 0), begun: begun, voice: voice, size: size, levels: levels, voiceLength: 5.3, reduceMotion: reduceMotion
        )
    }

    @Test("the mark's bars land on nine bars of the timeline, in order", arguments: sizes)
    func barsLandInTheTimeline(size: CGSize) {
        let landed = film(size, begun: 3)
        let places = BrandMark.barFractions.indices.map(landed.landing)
        #expect(places == places.sorted())
        #expect(Set(places).count == 9)
        #expect(places.allSatisfy { (0..<landed.barCount).contains($0) })
        #expect(landed.markBars.allSatisfy { abs($0.rect.width - IntroductionFilm.barWidth) < 0.1 })
        #expect(landed.markBars.allSatisfy { abs($0.rect.midY - landed.waveMiddle) < 0.5 })
        #expect(landed.timeline.count + 9 == landed.barCount)
    }

    @Test("no bar crosses its neighbour on the way", arguments: sizes)
    func barsNeverCross(size: CGSize) {
        for step in 0...180 {
            let bars = film(size, begun: Double(step) / 60).markBars
            for (left, right) in zip(bars, bars.dropFirst()) {
                #expect(left.rect.maxX < right.rect.minX, "\(Double(step) / 60) s")
            }
        }
    }

    @Test("no word shows before the voice, and all of them stand at its end")
    func wordsFollowTheVoice() {
        let words = [0.02...0.16, 0.16...0.3, 0.3...0.72, 1.19...1.34]
        for index in words.indices {
            #expect(IntroductionFilm.ink(of: index, in: words, at: nil) == 0)
            #expect(IntroductionFilm.ink(of: index, in: words, at: 5.3) == 1)
        }
        #expect(IntroductionFilm.ink(of: 3, in: words, at: 1) == 0)
    }

    @Test("with Reduce Motion nothing flies: the timeline stands from the first moment")
    func reduceMotionFades() {
        let size = Self.sizes[1]
        #expect(film(size, begun: 0.01, reduceMotion: true).markBars.map(\.rect) == film(size, begun: 4, reduceMotion: true).markBars.map(\.rect))
    }
}
