import Foundation
import ParolaCore
import ParolaSpeech

/// Precomputed transcript of the introduction's demo clip, written by scripts/build-intro-clip.sh.
struct DemoScript: Codable, Equatable {
    struct Word: Codable, Equatable {
        var text: String
        var start: Double
        var end: Double
    }

    var text: String
    var speaker: String
    var duration: Double
    var levelRate: Double
    var levels: [Float]
    var words: [Word]
    var voice: VoiceID?

    /// The credit the voice's licence asks for; nil for a recording and for the placeholder.
    var voiceCredit: String? {
        voice.flatMap { VoiceCatalog.pack(for: $0) }?.licence?.attribution
    }

    var spokenWords: [String] { words.isEmpty ? text.split(separator: " ").map(String.init) : words.map(\.text) }

    /// The clip's loudness as `count` bars, each the loudest moment of its share.
    func bars(_ count: Int) -> [CGFloat] {
        guard count > 0, !levels.isEmpty else { return Array(repeating: 0, count: max(0, count)) }
        return (0..<count).map { index in
            let from = index * levels.count / count, to = max(from + 1, (index + 1) * levels.count / count)
            return CGFloat(levels[from..<min(to, levels.count)].max() ?? 0)
        }
    }

    /// Stands in when the bundled clip is missing, so the page still reads instead of going blank.
    static let placeholder = DemoScript(
        text: """
        This is Parola. It listens to a recording and writes down every word, right here on your Mac.
        """,
        speaker: "Speaker 1",
        duration: 0,
        levelRate: 20,
        levels: [],
        words: []
    )
}

struct DemoClip {
    let script: DemoScript
    let audioURL: URL

    static func bundled(
        preferredLanguages: [String] = Bundle.main.preferredLocalizations,
        bundle: Bundle = .main
    ) -> DemoClip? {
        let code = preferredLanguages.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier }
        let name = code == "it" ? "demo-it" : "demo-en"
        guard let audioURL = bundle.url(forResource: name, withExtension: "m4a"),
              let scriptURL = bundle.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: scriptURL),
              let script = try? JSONDecoder().decode(DemoScript.self, from: data)
        else { return nil }
        return DemoClip(script: script, audioURL: audioURL)
    }
}
