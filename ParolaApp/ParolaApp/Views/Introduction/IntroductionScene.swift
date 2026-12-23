import SwiftUI

/// The film with its words: the name under the mark, then the sentence the voice reads, in large type on the timeline's left edge.
struct IntroductionScene<Controls: View>: View {
    let film: IntroductionFilm
    let words: [String]
    let spoken: [ClosedRange<Double>]
    @ViewBuilder let controls: Controls

    private static var sentenceGap: CGFloat { 40 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            IntroductionFilmCanvas(film: film, accent: DS.Color.accent, quiet: DS.Color.secondaryText.opacity(0.35))
            name
            if film.begun != nil {
                sentence
                controls
                    .frame(width: film.column)
                    .offset(x: film.columnLeft, y: film.waveMiddle + IntroductionFilm.waveHeight / 2 + DS.Spacing.medium)
                    .opacity(film.controls)
            }
        }
        .frame(width: film.size.width, height: film.size.height, alignment: .topLeading)
    }

    private var name: some View {
        VStack(spacing: DS.Spacing.small) {
            Text(verbatim: "Parola")
                .font(DS.Font.wordmark)
                .tracking(DS.Tracking.wordmark)
                .foregroundStyle(DS.Color.primaryText)
            Text("Audio, written down.")
                .font(DS.Font.title)
                .foregroundStyle(DS.Color.secondaryText)
        }
        .frame(width: film.size.width)
        .offset(y: film.markCentre.y + IntroductionFilm.markSide * 0.36 + DS.Spacing.large + film.title.lift)
        .opacity(film.title.opacity)
        .accessibilityHidden(true, isEnabled: film.begun != nil)
    }

    /// The whole sentence is laid out from the start and only its ink changes, so no word moves once it is there.
    private var sentence: some View {
        Text(inked)
            .font(DS.Font.introductionSentence)
            .tracking(-0.4)
            .lineSpacing(6)
            .frame(width: film.column, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(height: film.waveMiddle - IntroductionFilm.waveHeight / 2 - Self.sentenceGap, alignment: .bottomLeading)
            .offset(x: film.columnLeft)
            .accessibilityLabel(words.joined(separator: " "))
    }

    private var inked: AttributedString {
        var text = AttributedString()
        for index in words.indices {
            var word = AttributedString(words[index] + (index == words.count - 1 ? "" : " "))
            let ink = spoken.indices.contains(index) ? IntroductionFilm.ink(of: index, in: spoken, at: film.voice) : 1
            word.foregroundColor = DS.Color.primaryText.opacity(ink)
            text += word
        }
        return text
    }
}
