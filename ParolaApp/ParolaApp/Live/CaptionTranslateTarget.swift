import Foundation

/// What the captions are translated into, as the `liveCaptionsTranslateTarget` setting stores it.
enum CaptionTranslateTarget: Equatable, Sendable {
    case off
    case whisperEnglish
    case language(String)

    static let whisperEnglishSetting = "whisper-en"

    init(setting: String) {
        let trimmed = setting.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch trimmed {
        case "": self = .off
        case Self.whisperEnglishSetting: self = .whisperEnglish
        default: self = .language(trimmed)
        }
    }

    var setting: String {
        switch self {
        case .off: ""
        case .whisperEnglish: Self.whisperEnglishSetting
        case .language(let code): code
        }
    }

    var isWhisperTranslate: Bool { self == .whisperEnglish }

    /// The language Apple Translation is asked for; nil when the speech model translates or nothing does.
    var appleLanguage: String? {
        if case .language(let code) = self { return code }
        return nil
    }

    /// The old on/off switch's value, from before the target could be any language.
    static func migrated(from defaults: UserDefaults) -> String {
        let key = SettingKey.liveCaptionsTranslateTarget.rawValue
        if let saved = defaults.string(forKey: key) { return saved }
        let legacyKey = "liveCaptionsTranslate"
        let carried = defaults.bool(forKey: legacyKey) ? whisperEnglishSetting : ""
        defaults.set(carried, forKey: key)
        defaults.removeObject(forKey: legacyKey)
        return carried
    }
}

/// A language the captions can be translated into on this Mac, and whether its pack is installed.
struct CaptionTranslateLanguage: Equatable, Identifiable, Sendable {
    let code: String
    let installed: Bool

    var id: String { code }
}

enum CaptionTranslateMenu {
    /// The languages to list for captions spoken in `source`: installed ones first, then the ones that
    /// need a download, each group by name. The source itself and English (the speech model's own
    /// translate has its entry) are left out. No source language, no list.
    static func languages(
        from source: String?,
        offered: [CaptionTranslateLanguage],
        name: (String) -> String
    ) -> [CaptionTranslateLanguage] {
        guard let source = baseCode(source) else { return [] }
        let kept = offered.filter { baseCode($0.code) != source && baseCode($0.code) != "en" }
        return kept.sorted {
            if $0.installed != $1.installed { return $0.installed }
            return name($0.code).localizedStandardCompare(name($1.code)) == .orderedAscending
        }
    }

    /// Whether Whisper's English belongs in the list: not when the captions are already English.
    static func offersEnglish(from source: String?) -> Bool {
        baseCode(source) != "en"
    }

    static func baseCode(_ code: String?) -> String? {
        guard let code else { return nil }
        let base = code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)
        return base?.isEmpty == false ? base : nil
    }
}
