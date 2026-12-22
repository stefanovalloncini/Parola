import Foundation
import ParolaCore

/// A bundled sample of one neural voice. `isEnglishFallback` is true when the voice has no clip in the
/// language asked for and plays its English one.
public struct VoicePreviewClip: Equatable, Sendable {
    public let url: URL
    public let language: String
    public let isEnglishFallback: Bool
}

/// The clips a neural card plays before its pack is downloaded: one digit-free sentence per language,
/// recorded once per voice with the pack's gain applied. `scripts/build-voice-previews.sh` makes them.
public enum VoicePreviews {
    public static let languages = ["en", "it", "es", "de", "fr", "pt"]

    public static let sentences: [String: String] = [
        "en": "This is how I will read your transcript.",
        "it": "Così leggerò la tua trascrizione.",
        "es": "Así leeré tu transcripción.",
        "de": "So werde ich Ihr Transkript vorlesen.",
        "fr": "Voici comment je lirai votre transcription.",
        "pt": "É assim que vou ler a sua transcrição.",
    ]

    /// Pocket TTS names no licence for the recordings behind these voices, so the app ships no clip of them.
    public static let voicesWithoutClip: Set<String> = ["juergen", "rafael"]

    public static func fileName(engine: SpeechEngineKind, voice: String, language: String) -> String {
        "\(engine.rawValue)-\(voice)-\(language).m4a"
    }

    /// Every (voice, language) pair a pack needs a clip for, from the catalog.
    public static func clipNames(for pack: VoicePack) -> [String] {
        languages.flatMap { language in
            (pack.voicesByLanguage[language] ?? []).compactMap { option -> String? in
                guard case .neural(_, let voice) = option.id.kind, !voicesWithoutClip.contains(voice) else { return nil }
                return fileName(engine: pack.engine, voice: voice, language: language)
            }
        }
    }

    public static func clip(for voice: VoiceID, language: String, in bundle: Bundle? = nil) -> VoicePreviewClip? {
        let bundle = bundle ?? .module
        guard case .neural(_, let name) = voice.kind, let pack = VoiceCatalog.pack(for: voice) else { return nil }
        let base = SpokenLanguage.baseCode(language)
        let own = languages.contains(base) ? base : "en"
        for code in own == "en" ? ["en"] : [own, "en"] {
            let file = fileName(engine: pack.engine, voice: name, language: code)
            if let url = bundle.url(forResource: (file as NSString).deletingPathExtension, withExtension: "m4a", subdirectory: "Previews") {
                return VoicePreviewClip(url: url, language: code, isEnglishFallback: code != base)
            }
        }
        return nil
    }
}
